-- =============================================================================
-- Adopt scanned-but-unknown cards, safely (second attempt)
--
-- The first version tried to insert every ICCID. Some of those cards already
-- exist under their IMSI (a batch loaded by IMSI, never paired), so
-- stock_units_imsi_key rejected the row.
--
-- This does it in two steps:
--   1. a card that exists by IMSI gets the ICCID attached (no new row)
--   2. only genuinely unknown cards are inserted, and only with an IMSI that is
--      still free
-- =============================================================================

-- 0. What we are dealing with.
select count(*) filter (where su.id is null)                        as cards_missing,
       count(*) filter (where su.id is not null and su.iccid is null) as cards_to_pair
  from public.scans sc
  left join public.stock_units su on su.iccid = sc.iccid
 where not exists (select 1 from public.stock_units x where x.iccid = sc.iccid)
    or true;

-- 1. Attach ICCIDs to cards that already exist by their IMSI.
update public.stock_units su
   set iccid = s.iccid,
       scan_id = coalesce(su.scan_id, s.scan_id),
       scanned_by = coalesce(su.scanned_by, s.sales_rep_id),
       scanned_at = coalesce(su.scanned_at, s.scanned_at),
       status = case when su.status = 'issued' then 'registered' else su.status end,
       holder_user_id = coalesce(su.holder_user_id, s.sales_rep_id)
  from (
    select distinct on (sc.iccid)
           sc.iccid,
           sc.id          as scan_id,
           sc.sales_rep_id,
           sc.created_at  as scanned_at,
           public.iccid_to_imsi(sc.iccid) as imsi
      from public.scans sc
     where not exists (select 1 from public.stock_units x where x.iccid = sc.iccid)
       and sc.sales_rep_id is not null
     order by sc.iccid, sc.created_at desc
  ) s
 where su.imsi = s.imsi
   and su.iccid is null
   and not exists (select 1 from public.stock_units y where y.iccid = s.iccid);

-- 2. Create the cards that exist nowhere, giving an IMSI only when it is free.
insert into public.stock_units (
  iccid, imsi, batch_id, status, scan_id, scanned_by, scanned_at,
  holder_user_id, holder_outlet_id, region_id
)
select distinct on (sc.iccid)
       sc.iccid,
       case
         when public.iccid_to_imsi(sc.iccid) is null then null
         when exists (
           select 1 from public.stock_units s2
            where s2.imsi = public.iccid_to_imsi(sc.iccid)
         ) then null
         else public.iccid_to_imsi(sc.iccid)
       end,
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
 where not exists (select 1 from public.stock_units su where su.iccid = sc.iccid)
   and sc.sales_rep_id is not null
 order by sc.iccid, sc.created_at desc
on conflict (iccid) do nothing;

-- 3. Result.
select count(*) as scans_still_without_card
  from public.scans sc
 where not exists (select 1 from public.stock_units su where su.iccid = sc.iccid);
