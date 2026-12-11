-- =============================================================================
-- One-off: give outlet-less pool cards the outlet of whoever loaded them
--
-- Cards created before v60 (or by a load that ran as an admin) carry no outlet, so
-- the assign picker shows "—" and only an admin can tell where they belong. The
-- batch records who loaded it, so the outlet is recoverable.
--
-- Safe to run twice: after the first pass nothing is left with a null outlet.
-- =============================================================================

-- 1. How many are affected, and from which batches.
select b.code                        as batch,
       coalesce(u.full_name, u.username) as loaded_by,
       o.name                        as outlet,
       count(*)                      as cards
  from public.stock_units s
  join public.stock_batches b on b.id = s.batch_id
  left join public.users u on u.id = b.created_by
  left join public.outlets o on o.id = u.outlet_id
 where s.holder_user_id is null
   and s.holder_outlet_id is null
   and s.status = 'issued'
 group by b.code, u.full_name, u.username, o.name
 order by cards desc;

-- 2. Fill the outlet and region from the loader.
update public.stock_units s
   set holder_outlet_id = u.outlet_id,
       region_id = coalesce(u.region_id, o.region_id)
  from public.stock_batches b
  join public.users u on u.id = b.created_by
  left join public.outlets o on o.id = u.outlet_id
 where b.id = s.batch_id
   and s.holder_user_id is null
   and s.holder_outlet_id is null
   and s.status = 'issued'
   and u.outlet_id is not null;

-- 3. Result: should be 0 for cards whose loader had an outlet.
select count(*) as pool_cards_without_outlet
  from public.stock_units
 where holder_user_id is null
   and holder_outlet_id is null
   and status = 'issued';

-- 4. What each outlet now holds in the pool.
select o.name as outlet, count(*) as cards
  from public.stock_units s
  join public.outlets o on o.id = s.holder_outlet_id
 where s.holder_user_id is null and s.status = 'issued'
 group by o.name
 order by cards desc;
