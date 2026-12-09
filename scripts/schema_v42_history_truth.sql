-- =============================================================================
-- v42: "not in stock" only when the card really is absent
--
-- The history labelled a scan missing whenever no stock row matched its ICCID,
-- even when the card was in inventory under an IMSI, or had already been claimed
-- by that very scan. Now a scan counts as settled if a card carries its scan_id,
-- or matches on ICCID, derived IMSI, or the ten identifying digits.
--
-- Run after v41. Safe to re-run.
-- =============================================================================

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

-- only scans that no card has claimed, by any of the four ways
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
    select 1
      from public.stock_units su
     where su.scan_id = sc.id
        or su.iccid = sc.iccid
        or (su.iccid is not null and public.iccid_core(su.iccid) = public.iccid_core(sc.iccid))
        or su.imsi = public.iccid_to_imsi(sc.iccid)
        or (public.iccid_core(sc.iccid) is not null
            and right(su.imsi, 10) = public.iccid_core(sc.iccid))
  );

grant select on public.v_rep_history to authenticated;
revoke all on public.v_rep_history from anon;

do $$
begin
  raise notice 'v42 OK: a scan is missing only when no card matches it.';
end $$;
