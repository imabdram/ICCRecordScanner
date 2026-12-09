-- =============================================================================
-- v32 (revised): every movement appears in BOTH reps' histories
--
-- A scan of someone else's card is one movement from Y to X. Attributing it to the
-- new holder alone hid it from Y, who is the one whose stock lost a card. The view
-- now emits one row per side.
--
-- Run after v31. Safe to re-run.
-- =============================================================================

drop view if exists public.v_rep_history;
create view public.v_rep_history
with (security_invoker = true)
as
-- the receiving side
select
  m.to_user_id                                      as rep_id,
  coalesce(m.iccid, u.iccid)                        as iccid,
  coalesce(m.imsi, u.imsi)                          as imsi,
  m.created_at                                      as occurred_at,
  case
    when m.to_status = 'registered' then 'scanned'
    else 'assigned'
  end                                               as action,
  from_u.full_name                                  as other_name,
  m.actor_name                                      as by_name
from public.stock_movements m
join public.stock_units u on u.id = m.unit_id
left join public.users from_u on from_u.id = m.from_user_id
where m.to_user_id is not null

union all

-- the giving side, which is where a card leaving shows up
select
  m.from_user_id                                    as rep_id,
  coalesce(m.iccid, u.iccid)                        as iccid,
  coalesce(m.imsi, u.imsi)                          as imsi,
  m.created_at,
  case
    when m.to_status = 'registered' then 'scanned by another rep'
    when m.to_status = 'damaged'    then 'damaged'
    when m.to_status = 'returned'   then 'returned'
    else 'assigned out'
  end                                               as action,
  to_u.full_name                                    as other_name,
  m.actor_name                                      as by_name
from public.stock_movements m
join public.stock_units u on u.id = m.unit_id
left join public.users to_u on to_u.id = m.to_user_id
where m.from_user_id is not null

union all

-- scans of a card that is not in inventory at all
select
  sc.sales_rep_id                                   as rep_id,
  sc.iccid,
  null::text                                        as imsi,
  sc.created_at,
  'scanned (card not in stock)'                     as action,
  null::text                                        as other_name,
  scanner.full_name                                 as by_name
from public.scans sc
left join public.users scanner on scanner.id = sc.sales_rep_id
where sc.sales_rep_id is not null
  and not exists (select 1 from public.stock_units su where su.iccid = sc.iccid);

grant select on public.v_rep_history to authenticated;
revoke all on public.v_rep_history from anon;

do $$
begin
  if to_regclass('public.v_rep_history') is null then
    raise exception 'v32 incomplete: v_rep_history missing';
  end if;
  raise notice 'v32 OK: movements appear on both sides, unassigned scans included.';
end $$;
