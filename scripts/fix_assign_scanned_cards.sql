-- =============================================================================
-- One-off: give every scanned card to the rep who scanned it
--
-- Goal: "Unassigned scans" becomes 0. Three cases, handled in order:
--   1. the card exists and is already his        -> nothing to do
--   2. the card exists, held by nobody/others    -> move it to the scanner, register
--   3. the card does not exist                   -> create it for the scanner
--
-- Safe to run twice: after the first run every scanned ICCID matches a card held
-- by its scanner, so the statements touch nothing.
--
-- An IMSI is never written, because several ICCIDs can derive the same one and
-- stock_units_imsi_key would reject the row.
-- =============================================================================

-- 0. Where we stand.
select count(*) as scans_without_their_card
  from public.scans sc
  join public.users u on u.id = sc.sales_rep_id
  left join public.stock_units su on su.iccid = sc.iccid
 where su.id is null
    or su.holder_user_id is distinct from sc.sales_rep_id;

-- 1. Cards that exist but are not his: move and register them.
update public.stock_units su
   set holder_user_id   = sc.sales_rep_id,
       holder_outlet_id = u.outlet_id,
       region_id        = coalesce(u.region_id, o.region_id),
       scan_id          = sc.id,
       scanned_by       = sc.sales_rep_id,
       scanned_at       = sc.created_at,
       status           = 'registered'
  from public.scans sc
  join public.users u on u.id = sc.sales_rep_id
  left join public.outlets o on o.id = u.outlet_id
 where su.iccid = sc.iccid
   and su.holder_user_id is distinct from sc.sales_rep_id;

-- 2. Cards that do not exist: create them for the scanner.
insert into public.stock_units (
  iccid, imsi, batch_id, status, scan_id, scanned_by, scanned_at,
  holder_user_id, holder_outlet_id, region_id
)
select distinct on (sc.iccid)
       sc.iccid,
       null,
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
 order by sc.iccid, sc.created_at desc
on conflict (iccid) do nothing;

-- 3. Result: should print 0.
select count(*) as scans_without_their_card_after
  from public.scans sc
  join public.users u on u.id = sc.sales_rep_id
  left join public.stock_units su on su.iccid = sc.iccid
 where su.id is null
    or su.holder_user_id is distinct from sc.sales_rep_id;

-- 4. Per rep, for the record.
select coalesce(u.full_name, u.username) as rep, count(*) as cards
  from public.scans sc
  join public.users u on u.id = sc.sales_rep_id
  join public.stock_units su on su.iccid = sc.iccid and su.holder_user_id = sc.sales_rep_id
 group by u.full_name, u.username
 order by cards desc;
