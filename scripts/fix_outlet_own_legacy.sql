-- =============================================================================
-- One-off: move legacy leader-held cards into the outlet pool
--
-- Before v60 a load recorded the team leader as holder, so those cards belong to
-- him in the data even though the rule is now "the outlet owns it". Cards he has
-- already scanned stay his (they are registered and carry his scan).
--
-- Run in the SQL editor. Safe to run twice — after the first run there are no
-- leader-held issued cards left to move.
-- =============================================================================

-- 1. What will move.
select o.name                                   as outlet,
       coalesce(u.full_name, u.username)        as leader,
       count(*)                                 as cards
  from public.stock_units s
  join public.users u on u.id = s.holder_user_id
  left join public.outlets o on o.id = coalesce(s.holder_outlet_id, u.outlet_id)
 where u.role = 'team_leader'
   and s.status = 'issued'
 group by o.name, u.full_name, u.username
 order by cards desc;

-- 2. Move them: no holder, keep the outlet and region.
update public.stock_units s
   set holder_outlet_id = coalesce(s.holder_outlet_id, u.outlet_id),
       region_id = coalesce(s.region_id, u.region_id, o.region_id),
       holder_user_id = null
  from public.users u
  left join public.outlets o on o.id = u.outlet_id
 where u.id = s.holder_user_id
   and u.role = 'team_leader'
   and s.status = 'issued';

-- 3. Check: leaders should now hold nothing unscanned.
select coalesce(u.full_name, u.username) as leader,
       count(s.id) filter (where s.status = 'issued') as still_held
  from public.users u
  left join public.stock_units s on s.holder_user_id = u.id
 where u.role = 'team_leader' and u.active
 group by u.full_name, u.username
 order by still_held desc;

-- 4. And the pool should now show the cards.
select o.name as outlet, count(*) as outlet_cards
  from public.stock_units s
  join public.outlets o on o.id = s.holder_outlet_id
 where s.holder_user_id is null
   and s.status = 'issued'
 group by o.name
 order by outlet_cards desc;

-- Undo is not meaningful here (the previous holder is not stored), so take a
-- snapshot first if you want one:
--   create table stock_units_backup_before_pool as select * from public.stock_units;
