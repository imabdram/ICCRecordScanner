-- =============================================================================
-- v39: match scans to cards by the IMSI's significant digits
--
-- Some cards were entered as IMSIs that differ in prefix or length from the
-- canonical 63790… form, so an exact imsi comparison missed them. The last ten
-- digits are the part that identifies the card, and they are exactly the ten
-- digits inside the ICCID.
--
-- Matching now tries: exact ICCID, exact derived IMSI, then the last ten digits.
--
-- Run after v38. Safe to re-run.
-- =============================================================================

-- The ten identifying digits of an ICCID (892526379 + these + check digit).
create or replace function public.iccid_core(p_iccid text)
returns text
language sql
immutable
as $$
  select case
    when p_iccid ~ '^892526379[0-9]{11}$' then substr(p_iccid, 10, 10)
    when p_iccid ~ '^[0-9]{19,22}$'       then substr(p_iccid, length(p_iccid) - 10, 10)
    else null
  end;
$$;

grant execute on function public.iccid_core(text) to authenticated;

create index if not exists stock_units_imsi_core_idx
  on public.stock_units (right(imsi, 10));

-- ------------------------------------------------------------ claim ---------
create or replace function public.scans_claim_stock_unit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  unit    public.stock_units;
  scanner public.users;
  core    text := public.iccid_core(new.iccid);
begin
  select * into unit from public.stock_units where iccid = new.iccid for update;

  if unit.id is null then
    select * into unit
      from public.stock_units
     where imsi = public.iccid_to_imsi(new.iccid)
     for update;
  end if;

  if unit.id is null and core is not null then
    select * into unit
      from public.stock_units
     where right(imsi, 10) = core
     order by updated_at desc
     limit 1
     for update;
  end if;

  if unit.id is null then
    return new;
  end if;
  if unit.status <> 'issued' then
    return new;
  end if;

  select * into scanner from public.users where id = new.sales_rep_id;

  update public.stock_units
     set status = 'registered',
         scan_id = new.id,
         iccid = coalesce(iccid, new.iccid),
         scanned_by = new.sales_rep_id,
         scanned_at = now(),
         holder_user_id = coalesce(new.sales_rep_id, holder_user_id),
         holder_outlet_id = coalesce(scanner.outlet_id, holder_outlet_id)
   where id = unit.id;

  return new;
end;
$$;

-- ------------------------------------------------------- reconcile ----------
create or replace function public.link_scans_to_stock(p_identifiers text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me        public.users;
  unit      public.stock_units;
  scan      public.scans;
  linked_n  integer := 0;
  already   integer := 0;
  unmatched integer := 0;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot reconcile stock' using errcode = '42501';
  end if;

  for unit in
    select s.* from public.stock_units s
     where (p_identifiers is null
            or s.iccid = any (p_identifiers)
            or s.imsi = any (p_identifiers)
            or right(s.imsi, 10) in (select public.iccid_core(v) from unnest(p_identifiers) v)
            or exists (select 1 from unnest(p_identifiers) v
                        where s.imsi = public.iccid_to_imsi(v)))
       and (me.role = 'admin' or s.holder_user_id = me.id or s.holder_user_id is null)
     for update
  loop
    if unit.scan_id is not null then
      already := already + 1;
      continue;
    end if;

    select * into scan
      from public.scans sc
     where sc.iccid = unit.iccid
        or public.iccid_to_imsi(sc.iccid) = unit.imsi
        or public.iccid_core(sc.iccid) = right(unit.imsi, 10)
     order by sc.created_at desc
     limit 1;

    if scan.id is null then
      unmatched := unmatched + 1;
      continue;
    end if;

    update public.stock_units
       set status = 'registered',
           scan_id = scan.id,
           iccid = coalesce(iccid, scan.iccid),
           scanned_by = coalesce(scan.sales_rep_id, scanned_by),
           scanned_at = coalesce(scan.created_at, now()),
           holder_user_id = coalesce(holder_user_id, scan.sales_rep_id)
     where id = unit.id;

    linked_n := linked_n + 1;
  end loop;

  return jsonb_build_object('linked', linked_n, 'already', already, 'unmatched', unmatched);
end;
$$;

grant execute on function public.link_scans_to_stock(text[]) to authenticated;

-- ---------------------------------------------------------- history ---------
drop view if exists public.v_rep_history;
create view public.v_rep_history
with (security_invoker = true)
as
select
  m.to_user_id                                      as rep_id,
  coalesce(m.iccid, u.iccid)                        as iccid,
  coalesce(m.imsi, u.imsi)                          as imsi,
  m.created_at                                      as occurred_at,
  case when m.to_status = 'registered' then 'scanned' else 'assigned' end as action,
  from_u.full_name                                  as other_name,
  m.actor_name                                      as by_name
from public.stock_movements m
join public.stock_units u on u.id = m.unit_id
left join public.users from_u on from_u.id = m.from_user_id
where m.to_user_id is not null

union all

select
  m.from_user_id,
  coalesce(m.iccid, u.iccid),
  coalesce(m.imsi, u.imsi),
  m.created_at,
  case
    when m.to_status = 'registered' then 'scanned by another rep'
    when m.to_status = 'damaged'    then 'damaged'
    when m.to_status = 'returned'   then 'returned'
    else 'assigned out'
  end,
  to_u.full_name,
  m.actor_name
from public.stock_movements m
join public.stock_units u on u.id = m.unit_id
left join public.users to_u on to_u.id = m.to_user_id
where m.from_user_id is not null

union all

select
  sc.sales_rep_id,
  sc.iccid,
  null::text,
  sc.created_at,
  'scanned (card not in stock)',
  null::text,
  scanner.full_name
from public.scans sc
left join public.users scanner on scanner.id = sc.sales_rep_id
where sc.sales_rep_id is not null
  and not exists (
    select 1 from public.stock_units su
     where su.iccid = sc.iccid
        or su.imsi = public.iccid_to_imsi(sc.iccid)
        or (public.iccid_core(sc.iccid) is not null
            and right(su.imsi, 10) = public.iccid_core(sc.iccid))
  );

grant select on public.v_rep_history to authenticated;
revoke all on public.v_rep_history from anon;

do $$
begin
  raise notice 'v39 OK: scans match cards by the IMSI''s last ten digits too.';
end $$;
