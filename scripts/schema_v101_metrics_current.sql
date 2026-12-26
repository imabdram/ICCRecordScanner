-- =============================================================================
-- v101: Assigned counts what the rep holds now; Returned and Damaged are current
--
-- New definitions agreed with the owner:
--   Assigned  = Available + Scanned            (the cards with him now)
--   Available = issued and held by him
--   Scanned   = registered and held by him
--   Returned  = cards he returned to the office that are still sitting in the
--               outlet stock (holder empty, status issued). Once the card is
--               assigned to somebody else it leaves his Returned.
--   Damaged   = cards he reported damaged that are still damaged (not repaired).
--               Marked fixed -> back to the outlet stock -> leaves his Damaged.
--
-- Returned and Damaged no longer add into Assigned. A card assigned, returned and
-- given to another rep counts once for the rep holding it, not twice.
--
-- Run after v100. Safe to re-run.
-- =============================================================================

drop view if exists public.v_rep_stock_stats;
create view public.v_rep_stock_stats
with (security_invoker = true)
as
with current as (
  select holder_user_id as user_id,
         count(*)                                      as held,
         count(*) filter (where status = 'issued')      as available,
         count(*) filter (where status = 'registered')  as scanned
    from public.stock_units
   where holder_user_id is not null
   group by holder_user_id
),
last_damage as (
  -- one row per damaged card: who reported it (the newest explicit damage row)
  select distinct on (s.id) s.id as unit_id, m.from_user_id
    from public.stock_units s
    join public.stock_movements m on m.unit_id = s.id
   where s.status = 'damaged'
     and m.to_status = 'damaged'
     and m.from_user_id is not null
     and m.reason is not null
   order by s.id, m.created_at desc
),
damaged_now as (
  select from_user_id as user_id, count(*) as damaged
    from last_damage
   group by from_user_id
),
last_return as (
  -- one row per card returned: who handed it back (the newest explicit return row)
  select distinct on (s.id) s.id as unit_id, m.from_user_id
    from public.stock_units s
    join public.stock_movements m on m.unit_id = s.id
   where m.to_status = 'returned'
     and m.from_user_id is not null
     and m.reason is not null
   order by s.id, m.created_at desc
),
returned_now as (
  -- returned to the office AND still in the outlet stock (not reassigned, not damaged)
  select lr.from_user_id as user_id, count(*) as returned
    from last_return lr
    join public.stock_units s on s.id = lr.unit_id
   where s.status = 'issued'
     and s.holder_user_id is null
   group by lr.from_user_id
)
select
  u.id                                  as user_id,
  u.full_name,
  u.username,
  u.role::text                          as role,
  u.active,
  o.name                                as outlet_name,
  r.name                                as region_name,
  u.team_leader_id,
  coalesce(c.held, 0)                   as held,
  coalesce(c.available, 0)              as remaining,
  coalesce(c.scanned, 0)                as registered,
  coalesce(dg.damaged, 0)               as damaged,
  coalesce(rt.returned, 0)              as returned,
  coalesce(c.held, 0)                   as given,
  li.quantity                           as last_issue
from public.users u
left join current c on c.user_id = u.id
left join damaged_now dg on dg.user_id = u.id
left join returned_now rt on rt.user_id = u.id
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
  raise notice 'v101 OK: Assigned = Available + Scanned; Returned and Damaged are current.';
end $$;
