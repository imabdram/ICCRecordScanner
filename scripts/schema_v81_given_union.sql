-- =============================================================================
-- v81: Given counts the cards that exist, not only the ones with a movement
--
-- Some cards were created from scans by hand. They are real — the customer has the
-- SIM — but they carry no movement, so Given ignored them while Scanned counted
-- them ("Given 0 · Scanned 34").
--
-- Given is now the union of:
--   * cards a movement ever assigned to that person, and
--   * cards he holds right now
-- so no existing card is invisible to the figure, without editing the cards.
--
-- Run after v80. Safe to re-run.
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
ever as (
  -- cards this person was ever given: by movement, or by holding them now
  select to_user_id as user_id, unit_id
    from public.stock_movements
   where to_user_id is not null
  union
  select holder_user_id as user_id, id as unit_id
    from public.stock_units
   where holder_user_id is not null
),
given as (
  select user_id, count(distinct unit_id) as given
    from ever
   group by user_id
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
  coalesce(g.given, 0)        as given,
  li.quantity                 as last_issue
from public.users u
left join held h on h.holder_user_id = u.id
left join given g on g.user_id = u.id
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
declare
  n integer;
begin
  select count(*) into n from public.stock_units s
   where s.holder_user_id is not null
     and not exists (select 1 from public.stock_movements m where m.unit_id = s.id);
  if n > 0 then
    raise notice 'v81: % held card(s) have no movement but now count in Given', n;
  end if;
  raise notice 'v81 OK: Given includes every card that exists.';
end $$;
