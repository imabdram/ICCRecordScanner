-- =============================================================================
-- Adopt scanned-but-unknown cards (final): never write a derived IMSI
--
-- Repeated ICCIDs derive to the same IMSI, so stock_units_imsi_key kept rejecting
-- the second card. Adoption now stores the ICCID only; the IMSI is paired later by
-- the normal rule if it is needed.
--
-- Run after v56. Safe to run more than once.
-- =============================================================================

-- 1. Cards that already exist by IMSI: attach the scanned ICCID.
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

-- 2. The rest: ICCID only, held by the rep who scanned it.
insert into public.stock_units (
  iccid, imsi, batch_id, status, scan_id, scanned_by, scanned_at,
  holder_user_id, holder_outlet_id, region_id
)
select distinct on (sc.iccid)
       sc.iccid, null, null,
       'registered'::public.stock_status,
       sc.id, sc.sales_rep_id, sc.created_at,
       u.id, u.outlet_id, coalesce(u.region_id, o.region_id)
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
