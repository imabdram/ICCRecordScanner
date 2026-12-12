-- =============================================================================
-- Audit: the seven checks that tell you whether the data still adds up
--
-- Run it after a busy day, or before a bulk change. Every row is a count; the
-- "verdict" column says pass or look. Nothing here changes data.
--
-- Usage: run the whole file in the Supabase SQL editor. It ends with one summary
-- table, so the last thing on screen is the answer.
-- =============================================================================

with
held_no_outlet as (
  select count(*) as n from public.stock_units
   where holder_user_id is not null and holder_outlet_id is null
),
pool_no_outlet as (
  select count(*) as n from public.stock_units
   where holder_user_id is null and status = 'issued' and holder_outlet_id is null
),
scan_wrong_iccid as (
  select count(*) as n
    from public.stock_units s
    join public.scans sc on sc.id = s.scan_id
   where sc.iccid <> s.iccid
),
orphan_scans as (
  select count(*) as n from public.scans sc
   where not exists (select 1 from public.stock_units s where s.iccid = sc.iccid)
),
damaged_still_counted as (
  select count(*) as n
    from public.stock_units s
   where s.status = 'in_stock'
     and exists (select 1 from public.stock_movements m
                  where m.unit_id = s.id and m.to_status = 'damaged')
),
movement_orphans as (
  select count(*) as n from public.stock_movements m
   where (m.from_user_id is not null
          and not exists (select 1 from public.users u where u.id = m.from_user_id))
      or (m.to_user_id is not null
          and not exists (select 1 from public.users u where u.id = m.to_user_id))
),
approved_nothing as (
  select count(*) as n from public.card_requests
   where status = 'approved' and kind in ('wait','scan')
     and reviewed_at < now() - interval '1 day'
),
registered_no_scan as (
  select count(*) as n from public.stock_units
   where status = 'registered' and scan_id is null
)
select * from (
  select 'cards held with no outlet'         as check_name, (select n from held_no_outlet)          as n
  union all
  select 'pool cards with no outlet',            (select n from pool_no_outlet)                    as n
  union all
  select 'registered card, different scan',      (select n from scan_wrong_iccid)                  as n
  union all
  select 'scans whose card was deleted',         (select n from orphan_scans)                      as n
  union all
  select 'damaged card back in stock',           (select n from damaged_still_counted)             as n
  union all
  select 'movements with a missing user',        (select n from movement_orphans)                  as n
  union all
  select 'approved requests older than a day',   (select n from approved_nothing)                  as n
  union all
  select 'registered with no scan (impossible)', (select n from registered_no_scan)                as n
) t
order by n desc, check_name;
