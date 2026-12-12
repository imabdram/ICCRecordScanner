-- =============================================================================
-- v80: resolving a scan that has no card
--
-- Reconciliation listed scans whose ICCID is not in inventory, and there was
-- nothing to do about them. Two endings now:
--
--   adopt_scan(iccid)          the card is real, just never loaded: create it from
--                              the scan, give it to the scanner, register it
--   dismiss_scan(scan_id, why) the scan is not ours (test, typo, duplicate): flag it
--                              so it leaves Reconciliation but stays in the history
--
-- Both are decisions of the team leader (or the supervisor of the region).
--
-- Run after v79. Safe to re-run.
-- =============================================================================

alter table public.scans add column if not exists dismissed_at timestamptz;
alter table public.scans add column if not exists dismissed_by uuid references public.users(id) on delete set null;
alter table public.scans add column if not exists dismiss_reason text;

-- ------------------------------------------------ not ours --------------
create or replace function public.dismiss_scan(p_scan uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me     public.users;
  scan   public.scans;
  rep    public.users;
  my_reg uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('team_leader', 'supervisor') then
    raise exception 'Only a leader or supervisor decides a scan is not ours'
      using errcode = '42501';
  end if;
  if p_reason is null or btrim(p_reason) = '' then
    raise exception 'Say why it is not ours' using errcode = '22023';
  end if;

  select * into scan from public.scans where id = p_scan;
  if scan.id is null then
    raise exception 'That scan does not exist' using errcode = '22023';
  end if;

  select * into rep from public.users where id = scan.sales_rep_id;

  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  if me.role = 'team_leader' and rep.team_leader_id is distinct from me.id then
    raise exception 'That scan is not from your team' using errcode = '42501';
  end if;
  if me.role = 'supervisor'
     and coalesce(rep.region_id,
                  (select o.region_id from public.outlets o where o.id = rep.outlet_id))
         is distinct from my_reg then
    raise exception 'That scan is outside your region' using errcode = '42501';
  end if;

  -- only a scan with no card can be dismissed; a real card is inventory
  if exists (select 1 from public.stock_units s where s.iccid = scan.iccid) then
    raise exception 'That card is in inventory — adopt or fix it instead'
      using errcode = '22023';
  end if;

  update public.scans
     set dismissed_at = now(),
         dismissed_by = me.id,
         dismiss_reason = p_reason
   where id = p_scan;

  return jsonb_build_object('dismissed', true);
end;
$$;

grant execute on function public.dismiss_scan(uuid, text) to authenticated;

-- ------------------------------------------------ add to stock ----------
create or replace function public.adopt_scan(p_iccid text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  scan    public.scans;
  rep     public.users;
  unit    public.stock_units;
  my_reg  uuid;
  made    boolean := false;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('team_leader', 'supervisor') then
    raise exception 'Only a leader or supervisor adds a card to stock'
      using errcode = '42501';
  end if;

  select * into scan from public.scans
   where iccid = p_iccid
   order by created_at desc limit 1;

  if scan.id is null then
    raise exception 'No scan with that ICCID' using errcode = '22023';
  end if;

  select * into rep from public.users where id = scan.sales_rep_id;

  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  if me.role = 'team_leader' and rep.team_leader_id is distinct from me.id then
    raise exception 'That scan is not from your team' using errcode = '42501';
  end if;
  if me.role = 'supervisor'
     and coalesce(rep.region_id,
                  (select o.region_id from public.outlets o where o.id = rep.outlet_id))
         is distinct from my_reg then
    raise exception 'That scan is outside your region' using errcode = '42501';
  end if;

  select * into unit from public.stock_units where iccid = scan.iccid;

  if unit.id is null then
    -- the card never existed: create it from the scan itself
    insert into public.stock_units (
      iccid, imsi, batch_id, status, scan_id, scanned_by, scanned_at,
      holder_user_id, holder_outlet_id, region_id
    )
    values (
      scan.iccid,
      public.iccid_to_imsi(scan.iccid),
      null,
      'registered'::public.stock_status,
      scan.id,
      rep.id,
      scan.created_at,
      rep.id,
      rep.outlet_id,
      coalesce(rep.region_id, (select o.region_id from public.outlets o where o.id = rep.outlet_id))
    );
    made := true;
  elsif unit.holder_user_id is distinct from rep.id then
    -- it exists but is not his: give it and register it
    update public.stock_units
       set holder_user_id = rep.id,
           holder_outlet_id = rep.outlet_id,
           region_id = coalesce(rep.region_id, region_id),
           scan_id = scan.id,
           scanned_by = rep.id,
           scanned_at = coalesce(scan.created_at, scanned_at),
           status = 'registered'
     where id = unit.id;
    made := true;
  end if;

  if not made then
    return jsonb_build_object('adopted', false, 'reason', 'already his card');
  end if;

  update public.scans
     set dismissed_at = null, dismissed_by = null, dismiss_reason = null
   where id = scan.id;

  return jsonb_build_object(
    'adopted', true,
    'iccid', scan.iccid,
    'imsi', public.iccid_to_imsi(scan.iccid),
    'rep', coalesce(rep.full_name, rep.username)
  );
end;
$$;

grant execute on function public.adopt_scan(text) to authenticated;

-- the reconciliation list hides what has been decided
drop view if exists public.v_stock_unassigned;
create view public.v_stock_unassigned
with (security_invoker = true)
as
select
  sc.id            as scan_id,
  sc.iccid,
  sc.sales_rep_id,
  u.full_name      as sales_rep_name,
  sc.created_at,
  su.status        as unit_status,
  su.holder_user_id
from public.scans sc
join public.users u on u.id = sc.sales_rep_id
left join public.stock_units su on su.iccid = sc.iccid
where sc.dismissed_at is null
  and (su.id is null or su.holder_user_id is distinct from sc.sales_rep_id);

grant select on public.v_stock_unassigned to authenticated;

do $$
begin
  raise notice 'v80 OK: a scan without a card can be adopted or dismissed.';
end $$;
