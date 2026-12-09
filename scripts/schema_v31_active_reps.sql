-- =============================================================================
-- v31: the Assign list shows active reps only
--
-- A disabled rep was still listed with zero counts, which invites assigning cards
-- to an account that cannot scan them.
--
-- Run after v30. Safe to re-run.
-- =============================================================================

drop view if exists public.v_rep_stock_stats;
create view public.v_rep_stock_stats
with (security_invoker = true)
as
select
  u.id                                    as user_id,
  u.full_name,
  u.username,
  u.active,
  o.name                                  as outlet_name,
  r.name                                  as region_name,
  u.team_leader_id,
  (select count(*) from public.stock_units s where s.holder_user_id = u.id)          as held,
  (select count(*) from public.stock_units s
    where s.holder_user_id = u.id and s.status = 'issued')                            as remaining,
  (select count(*) from public.stock_units s
    where s.holder_user_id = u.id and s.status = 'registered')                        as registered,
  (select count(distinct m.unit_id) from public.stock_movements m
    where m.from_user_id = u.id and m.to_status = 'damaged')                          as damaged,
  (select count(distinct m.unit_id) from public.stock_movements m
    where m.from_user_id = u.id and m.to_status = 'returned')                         as returned,
  (select count(*) from public.stock_units s where s.holder_user_id = u.id)
    + (select count(distinct m.unit_id) from public.stock_movements m
        where m.from_user_id = u.id and m.to_status = 'damaged')
    + (select count(distinct m.unit_id) from public.stock_movements m
        where m.from_user_id = u.id and m.to_status = 'returned')                       as given
from public.users u
left join public.outlets o on o.id = u.outlet_id
left join public.regions r on r.id = u.region_id
where u.role = 'sales_rep'
  and u.active;

grant select on public.v_rep_stock_stats to authenticated;
revoke all on public.v_rep_stock_stats from anon;

do $$
begin
  raise notice 'v31 OK: disabled reps are excluded from the assign list.';
end $$;
