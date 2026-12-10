-- =============================================================================
-- v53: make the inventory figures cheap
--
-- v_rep_stock_stats computed five correlated subqueries per rep, and every page
-- load ran it again. This version aggregates once, and the indexes make the scan
-- and request lookups cheap.
--
-- Run after v52. Safe to re-run.
-- =============================================================================

create index if not exists scans_iccid_idx on public.scans (iccid);
create index if not exists scans_rep_idx on public.scans (sales_rep_id, created_at desc);
create index if not exists card_requests_status_idx on public.card_requests (status, created_at desc);
create index if not exists card_requests_requester_idx on public.card_requests (requested_by, status);
create index if not exists scan_delete_requests_status_idx on public.scan_delete_requests (status);

drop view if exists public.v_rep_stock_stats;
create view public.v_rep_stock_stats
with (security_invoker = true)
as
with held as (
  select holder_user_id,
         count(*)                                        as held,
         count(*) filter (where status = 'issued')        as remaining,
         count(*) filter (where status = 'registered')    as registered
    from public.stock_units
   where holder_user_id is not null
   group by holder_user_id
),
lost as (
  select from_user_id,
         count(distinct unit_id) filter (where to_status = 'damaged')  as damaged,
         count(distinct unit_id) filter (where to_status = 'returned') as returned
    from public.stock_movements
   where from_user_id is not null
   group by from_user_id
)
select
  u.id                                    as user_id,
  u.full_name,
  u.username,
  u.active,
  o.name                                  as outlet_name,
  r.name                                  as region_name,
  u.team_leader_id,
  coalesce(h.held, 0)                     as held,
  coalesce(h.remaining, 0)                as remaining,
  coalesce(h.registered, 0)               as registered,
  coalesce(l.damaged, 0)                  as damaged,
  coalesce(l.returned, 0)                 as returned,
  coalesce(h.held, 0) + coalesce(l.damaged, 0) + coalesce(l.returned, 0) as given
from public.users u
left join held h on h.holder_user_id = u.id
left join lost l on l.from_user_id = u.id
left join public.outlets o on o.id = u.outlet_id
left join public.regions r on r.id = u.region_id
where u.role = 'sales_rep'
  and u.active;

grant select on public.v_rep_stock_stats to authenticated;
revoke all on public.v_rep_stock_stats from anon;

do $$
begin
  raise notice 'v53 OK: inventory figures aggregate once, with indexes.';
end $$;
