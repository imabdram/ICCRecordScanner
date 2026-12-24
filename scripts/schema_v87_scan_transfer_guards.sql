-- v87: protect scan identity and handle cross-rep scans
-- Run after schema_v86_strict_iccid.sql.

create or replace function public.scans_guard_update()
returns trigger language plpgsql security definer
set search_path = public, pg_temp as $$
begin
  if (new.iccid is distinct from old.iccid
      and (now() - old.created_at) >= interval '24 hours')
     or new.sales_rep_id is distinct from old.sales_rep_id
     or new.outlet_id is distinct from old.outlet_id
     or new.region_id is distinct from old.region_id
     or new.zone_id is distinct from old.zone_id
     or new.created_at is distinct from old.created_at then
    raise exception 'This scan is locked: only customer details and ICCID may change during the first 24 hours'
      using errcode = '42501';
  end if;
  if new.iccid is distinct from old.iccid then
    if exists (select 1 from public.stock_units where iccid = new.iccid
               and scan_id is distinct from old.id) then
      raise exception 'That ICCID is already registered' using errcode = '23505';
    end if;
    update public.stock_units set iccid = new.iccid where scan_id = old.id;
  end if;
  return new;
end;
$$;

drop trigger if exists scans_guard_update on public.scans;
create trigger scans_guard_update before update on public.scans
for each row execute function public.scans_guard_update();

create or replace function public.scans_claim_stock_unit()
returns trigger language plpgsql security definer
set search_path = public, pg_temp as $$
declare
  unit public.stock_units;
  scanner public.users;
  scanner_region uuid;
  card_region uuid;
begin
  select * into scanner from public.users
   where id = new.sales_rep_id and active;
  if scanner.id is null then
    raise exception 'The scanning user is not active' using errcode = '42501';
  end if;

  scanner_region := coalesce(scanner.region_id,
    (select o.region_id from public.outlets o where o.id = scanner.outlet_id));

  select * into unit from public.stock_units where iccid = new.iccid for update;
  if unit.id is null then
    select * into unit from public.stock_units
     where imsi = public.iccid_to_imsi(new.iccid) for update;
  end if;
  if unit.id is null then return new; end if;

  card_region := coalesce(unit.region_id,
    (select o.region_id from public.outlets o where o.id = unit.holder_outlet_id));
  if card_region is not null and card_region is distinct from scanner_region then
    raise exception 'This card belongs to another region and cannot be scanned here'
      using errcode = '42501';
  end if;

  -- Damaged, returned and registered cards cannot be registered again.
  if unit.status not in ('issued', 'in_stock') then
    raise exception 'This card is already % and cannot be scanned again', unit.status
      using errcode = '22023';
  end if;

  -- A wrong-rep scan is recorded under the scanner while the stock holder
  -- remains unchanged. This reduces the holder's unscanned balance and keeps
  -- the mismatch visible to reconciliation.
  if unit.holder_user_id is not null then
    update public.stock_units
       set status = 'registered', scan_id = new.id,
           scanned_by = new.sales_rep_id, scanned_at = now()
     where id = unit.id;
  else
    -- Pool cards remain unassigned until reconciliation/approval.
    update public.stock_units
       set scanned_by = new.sales_rep_id, scanned_at = now()
     where id = unit.id;
  end if;
  return new;
end;
$$;

drop trigger if exists scans_claim_stock_unit on public.scans;
create trigger scans_claim_stock_unit after insert on public.scans
for each row execute function public.scans_claim_stock_unit();

-- A deleted registered scan returns its card to the outlet pool, not to the
-- previous rep. The deletion remains visible in stock movement history.
create or replace function public.delete_scan(p_scan uuid, p_reason text default null)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp as $$
declare
  me public.users; scan public.scans; unit public.stock_units; rep public.users;
  my_reg uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then raise exception 'No active profile' using errcode = '42501'; end if;
  if me.role not in ('admin', 'team_leader', 'supervisor') then
    raise exception 'Your role cannot delete a record' using errcode = '42501';
  end if;
  select * into scan from public.scans where id = p_scan for update;
  if scan.id is null then raise exception 'That record does not exist' using errcode = '22023'; end if;
  select * into rep from public.users where id = scan.sales_rep_id;
  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));
  if me.role = 'team_leader' and rep.team_leader_id is distinct from me.id then
    raise exception 'That record is not from your team' using errcode = '42501';
  end if;
  if me.role = 'supervisor'
     and coalesce(rep.region_id, (select o.region_id from public.outlets o where o.id = rep.outlet_id))
         is distinct from my_reg then
    raise exception 'That record is outside your region' using errcode = '42501';
  end if;

  select * into unit from public.stock_units where scan_id = p_scan limit 1;
  if unit.id is not null then
    insert into public.stock_movements (
      unit_id, iccid, imsi, from_status, to_status, from_user_id,
      from_outlet_id, to_outlet_id, actor_id, actor_name, reason
    ) values (
      unit.id, unit.iccid, unit.imsi, unit.status, 'issued', unit.holder_user_id,
      unit.holder_outlet_id, unit.holder_outlet_id, me.id,
      coalesce(me.full_name, me.username), coalesce(p_reason, 'scan deleted; returned to outlet pool')
    );
    update public.stock_units set status = 'issued', scan_id = null,
      scanned_by = null, scanned_at = null, holder_user_id = null
    where id = unit.id;
  end if;
  delete from public.scans where id = p_scan;
  return jsonb_build_object('deleted', true, 'cardReleased', unit.id is not null);
end;
$$;
grant execute on function public.delete_scan(uuid, text) to authenticated;

-- Team Leaders may assign outlet-pool cards to any active sales rep in their
-- own region, including a rep based at another outlet. Cards already held by
-- another sales rep remain locked.
create or replace function public.can_manage_unit(p_unit public.stock_units, p_me public.users)
returns boolean language sql stable security definer
set search_path = public, pg_temp as $$
  select p_me.role = 'admin'
    or (p_me.role = 'supervisor' and p_unit.region_id = coalesce(p_me.region_id,
       (select o.region_id from public.outlets o where o.id = p_me.outlet_id)))
    or p_unit.holder_user_id = p_me.id
    or (p_me.role = 'team_leader'
        and p_unit.holder_user_id is null
        and p_unit.region_id = coalesce(p_me.region_id,
          (select o.region_id from public.outlets o where o.id = p_me.outlet_id)))
    or (p_me.role = 'team_leader' and exists (
      select 1 from public.users h where h.id = p_unit.holder_user_id
        and h.team_leader_id = p_me.id));
$$;
grant execute on function public.can_manage_unit(public.stock_units, public.users) to authenticated;

create or replace function public.issue_stock_by_identifier(
  p_to_user uuid, p_identifiers text[], p_reason text default null
)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp as $$
declare
  me public.users; target public.users; target_out public.outlets; unit public.stock_units;
  v_id text; issued_n integer := 0; missing text[] := '{}'; wrong text[] := '{}'; locked text[] := '{}';
  my_reg uuid; target_reg uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then raise exception 'No active profile' using errcode = '42501'; end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot issue cards' using errcode = '42501';
  end if;
  if p_identifiers is null or array_length(p_identifiers, 1) is null then
    raise exception 'Give at least one card' using errcode = '22023';
  end if;
  select * into target from public.users where id = p_to_user and active;
  if target.id is null or target.role <> 'sales_rep' then
    raise exception 'Cards can only be assigned to an active sales representative' using errcode = '22023';
  end if;
  select * into target_out from public.outlets where id = target.outlet_id;
  my_reg := coalesce(me.region_id, (select o.region_id from public.outlets o where o.id = me.outlet_id));
  target_reg := coalesce(target.region_id, target_out.region_id);
  if target_reg is distinct from my_reg and me.role <> 'admin' then
    raise exception 'That sales representative is outside your region' using errcode = '42501';
  end if;

  foreach v_id in array p_identifiers loop
    v_id := btrim(v_id); if v_id = '' then continue; end if;
    select * into unit from public.stock_units where iccid = v_id or imsi = v_id for update;
    if unit.id is null then missing := missing || v_id; continue; end if;
    if unit.status <> 'issued' or not public.can_manage_unit(unit, me) then wrong := wrong || v_id; continue; end if;
    if exists (select 1 from public.users h where h.id = unit.holder_user_id and h.role = 'sales_rep') then
      locked := locked || v_id; continue;
    end if;
    update public.stock_units set holder_user_id = target.id,
      holder_outlet_id = target.outlet_id, region_id = target_reg where id = unit.id;
    issued_n := issued_n + 1;
  end loop;
  return jsonb_build_object('issued', issued_n, 'missing', to_jsonb(missing),
    'not_yours', to_jsonb(wrong), 'locked', to_jsonb(locked));
end;
$$;
grant execute on function public.issue_stock_by_identifier(uuid, text[], text) to authenticated;

drop view if exists public.v_assignable_sales_reps;
create view public.v_assignable_sales_reps as
select u.id as user_id, u.full_name, u.username, u.active,
       u.outlet_id, o.name as outlet_name, r.id as region_id, r.name as region_name
from public.users u
join public.outlets o on o.id = u.outlet_id
join public.regions r on r.id = o.region_id
where u.role = 'sales_rep' and u.active
  and (
    public.is_admin()
    or (public.my_role() = 'supervisor' and r.id = public.my_region_id())
    or (public.my_role() = 'team_leader' and r.id = coalesce(
      public.my_region_id(), (select x.region_id from public.outlets x where x.id = public.my_outlet_id())))
  );
grant select on public.v_assignable_sales_reps to authenticated;

do $$ begin
  raise notice 'v87 OK: scan identity is immutable and cross-region scans are rejected';
end $$;
