-- =============================================================================
-- v77: counts that describe the present, and a Given that only grows
--
-- The old view derived Given from the current state:
--     given = held + damaged + returned
-- so a card that was damaged, restored and reissued was counted twice, and a
-- return that came back counted as new history.
--
-- Now:
--   given     - distinct cards ever issued to him (movements with to_user_id)
--   held      - cards he has now (issued + registered)
--   damaged   - cards that are damaged *now* and came from him
--   returned  - cards written off as returned *now* and came from him
--   last_issue- unchanged (the newest stock_issues row)
--
-- Given therefore no longer equals the sum of the others; it is a lifetime figure,
-- and that is the point.
--
-- Run after v76. Safe to re-run.
-- =============================================================================

drop view if exists public.v_rep_stock_stats;
create view public.v_rep_stock_stats
with (security_invoker = true)
as
with held as (
  select holder_user_id,
         count(*)                                      as held,
         count(*) filter (where status = 'issued')      as remaining,
         count(*) filter (where status = 'registered')  as registered
    from public.stock_units
   where holder_user_id is not null
   group by holder_user_id
),
ever_issued as (
  select to_user_id,
         count(distinct unit_id) as given
    from public.stock_movements
   where to_user_id is not null
   group by to_user_id
),
damaged_now as (
  select m.from_user_id,
         count(distinct s.id) as damaged
    from public.stock_units s
    join public.stock_movements m on m.unit_id = s.id
   where s.status = 'damaged'
     and m.to_status = 'damaged'
     and m.from_user_id is not null
   group by m.from_user_id
),
returned_now as (
  select m.from_user_id,
         count(distinct s.id) as returned
    from public.stock_units s
    join public.stock_movements m on m.unit_id = s.id
   where s.status = 'returned'
     and m.to_status = 'returned'
     and m.from_user_id is not null
   group by m.from_user_id
)
select
  u.id                        as user_id,
  u.full_name,
  u.username,
  u.role::text                as role,
  u.active,
  o.name                      as outlet_name,
  r.name                      as region_name,
  u.team_leader_id,
  coalesce(h.held, 0)         as held,
  coalesce(h.remaining, 0)    as remaining,
  coalesce(h.registered, 0)   as registered,
  coalesce(d.damaged, 0)      as damaged,
  coalesce(b.returned, 0)     as returned,
  coalesce(e.given, 0)        as given,
  li.quantity                 as last_issue
from public.users u
left join held h on h.holder_user_id = u.id
left join ever_issued e on e.to_user_id = u.id
left join damaged_now d on d.from_user_id = u.id
left join returned_now b on b.from_user_id = u.id
left join lateral (
  select i.quantity
    from public.stock_issues i
   where i.to_user = u.id
   order by i.created_at desc
   limit 1
) li on true
left join public.outlets o on o.id = u.outlet_id
left join public.regions r on r.id = u.region_id
where u.role in ('sales_rep', 'team_leader')
  and u.active;

grant select on public.v_rep_stock_stats to authenticated;
revoke all on public.v_rep_stock_stats from anon;

do $$
begin
  raise notice 'v77 OK: Given is a lifetime figure; the rest describe now.';
end $$;
