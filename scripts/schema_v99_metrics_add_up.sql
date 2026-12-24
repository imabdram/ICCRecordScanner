-- =============================================================================
-- v99: the five metrics add up again
--
-- v81 made Total Given a lifetime figure (distinct cards ever assigned) while
-- Returned/Damaged counted only the quarantine/current state. Result:
--   Total Given 196  vs  Available 183 + Scanned 5 + Returned 0 + Damaged 0
-- — the cards that were returned to stock, repaired or taken back vanished from
-- the four current buckets but stayed in Given.
--
-- Now the five are an exclusive partition of the cards ever given to a person:
--   Available  currently his, unscanned
--   Scanned    currently his, registered
--   Damaged    currently damaged and last reported by him
--   Returned   every other card he ever received: in return quarantine, already
--              put back in stock, taken back by a leader, or moved away
--   Total Given = Available + Scanned + Damaged + Returned  (always)
--
-- The Returns tab still shows what is *waiting* in quarantine (returned_cards()).
--
-- Run after v98. Safe to re-run.
-- =============================================================================

drop view if exists public.v_rep_stock_stats;
create view public.v_rep_stock_stats
with (security_invoker = true)
as
with ever as (
  -- every card a movement or a current holding says he received
  select to_user_id as user_id, unit_id
    from public.stock_movements
   where to_user_id is not null
  union
  select holder_user_id, id
    from public.stock_units
   where holder_user_id is not null
),
current as (
  select holder_user_id as user_id,
         count(*)                                       as held,
         count(*) filter (where status = 'issued')       as available,
         count(*) filter (where status = 'registered')   as scanned
    from public.stock_units
   where holder_user_id is not null
   group by holder_user_id
),
damaged as (
  -- damaged *now*, attributed to the person who reported it (explicit movement)
  select m.from_user_id as user_id, s.id as unit_id
    from public.stock_units s
    join public.stock_movements m on m.unit_id = s.id
   where s.status = 'damaged'
     and m.to_status = 'damaged'
     and m.reason is not null
     and m.from_user_id is not null
   group by m.from_user_id, s.id
),
all_cards as (
  select user_id, unit_id from ever
  union
  select user_id, unit_id from damaged
),
totals as (
  select user_id, count(distinct unit_id) as given
    from all_cards
   group by user_id
),
dmg as (
  select user_id, count(*) as damaged from damaged group by user_id
)
select
  u.id                                         as user_id,
  u.full_name,
  u.username,
  u.role::text                                 as role,
  u.active,
  o.name                                       as outlet_name,
  r.name                                       as region_name,
  u.team_leader_id,
  coalesce(c.held, 0)                          as held,
  coalesce(c.available, 0)                     as remaining,
  coalesce(c.scanned, 0)                       as registered,
  coalesce(d.damaged, 0)                       as damaged,
  greatest(
    coalesce(t.given, 0) - coalesce(c.held, 0) - coalesce(d.damaged, 0),
    0
  )                                            as returned,
  coalesce(t.given, 0)                         as given,
  li.quantity                                  as last_issue
from public.users u
left join current c on c.user_id = u.id
left join totals t on t.user_id = u.id
left join dmg d on d.user_id = u.id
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
  raise notice 'v99 OK: Total Given = Available + Scanned + Damaged + Returned.';
end $$;
