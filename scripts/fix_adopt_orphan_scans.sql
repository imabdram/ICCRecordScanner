-- =============================================================================
-- One-off: adopt the scanned-but-unknown cards into inventory
--
-- 81 scans exist for ICCIDs that have no stock_units row, so they show as
-- 'not in stock'. Each scan records who scanned it, so for this one time the card
-- is created and given to that rep, already registered.
--
-- Run once. Safe to run twice: cards that now exist are skipped.
-- =============================================================================

-- 1. What will be adopted, and by whom.
select sc.sales_rep_id,
       coalesce(u.full_name, u.username) as rep,
       o.name                            as outlet,
       count(*)                          as scans
  from public.scans sc
  left join public.users u on u.id = sc.sales_rep_id
  left join public.outlets o on o.id = u.outlet_id
 where not exists (
   select 1 from public.stock_units su where su.iccid = sc.iccid
 )
   and sc.sales_rep_id is not null
 group by sc.sales_rep_id, u.full_name, u.username, o.name
 order by scans desc;

-- 2. Adopt them: one card per scanned ICCID, held and registered by the scanner.
insert into public.stock_units (
  iccid, imsi, batch_id, status, scan_id, scanned_by, scanned_at,
  holder_user_id, holder_outlet_id, region_id
)
select distinct on (sc.iccid)
       sc.iccid,
       public.iccid_to_imsi(sc.iccid),
       null,
       'registered'::public.stock_status,
       sc.id,
       sc.sales_rep_id,
       sc.created_at,
       u.id,
       u.outlet_id,
       coalesce(u.region_id, o.region_id)
  from public.scans sc
  join public.users u on u.id = sc.sales_rep_id
  left join public.outlets o on o.id = u.outlet_id
 where not exists (
   select 1 from public.stock_units su where su.iccid = sc.iccid
 )
 order by sc.iccid, sc.created_at desc
on conflict (iccid) do nothing;

-- 3. Say how it went.
select count(*) as scans_still_without_card
  from public.scans sc
 where not exists (select 1 from public.stock_units su where su.iccid = sc.iccid);

select coalesce(u.full_name, u.username) as rep,
       count(*) as cards_now_his
  from public.stock_units s
  join public.users u on u.id = s.holder_user_id
 where s.batch_id is null
 group by u.full_name, u.username
 order by cards_now_his desc;

-- Undo, if it was wrong (only the adopted rows have no batch):
-- delete from public.stock_units where batch_id is null and status = 'registered';
