-- =============================================================================
-- Close the mess: one pass over the cards that were loaded badly
--
-- Run after v63, v65 and v66 (those change what the server accepts; this cleans
-- what is already stored).
--
-- Order matters:
--   1  delete cards whose stored value is not a card at all
--   2  give IMSI-only cards their derived ICCID (when free)
--   3  report what is left
--   4  optionally: adopt the scans that are still unassigned
--
-- Safe to run twice.
-- =============================================================================

-- 1. Cards with an impossible identifier (truncated numbers, e.g. 14 digits).
delete from public.stock_units s
 where s.iccid is not null
   and s.iccid !~ '^[0-9]{19,22}$'
   and s.status = 'issued'
   and s.scan_id is null
   and s.holder_user_id is null;

-- Anything with a bad value that is NOT untouched is left alone on purpose; list it.
select iccid, imsi, status, holder_user_id, scan_id
  from public.stock_units
 where iccid is not null and iccid !~ '^[0-9]{19,22}$';

-- 2. IMSI-only cards: attach the derived ICCID when it is free.
update public.stock_units s
   set iccid = public.imsi_to_iccid(s.imsi)
 where s.iccid is null
   and s.imsi ~ '^[0-9]{15}$'
   and public.imsi_to_iccid(s.imsi) is not null
   and not exists (
     select 1 from public.stock_units x
      where x.iccid = public.imsi_to_iccid(s.imsi) and x.id <> s.id
   );

-- 3. What is left.
select count(*) filter (where iccid is null)                          as without_iccid,
       count(*) filter (where iccid !~ '^[0-9]{19,22}$')              as still_bad,
       count(*) filter (where holder_user_id is null and status = 'issued') as pool_cards
  from public.stock_units;

-- 4. Optional: give the still-unassigned scans their card, so the counter is 0.
--    This creates cards for ICCIDs that were never loaded. Uncomment to run.
-- update public.stock_units su
--    set holder_user_id   = sc.sales_rep_id,
--        holder_outlet_id = u.outlet_id,
--        region_id        = coalesce(u.region_id, o.region_id),
--        scan_id = sc.id, scanned_by = sc.sales_rep_id, scanned_at = sc.created_at,
--        status = 'registered'
--   from public.scans sc
--   join public.users u on u.id = sc.sales_rep_id
--   left join public.outlets o on o.id = u.outlet_id
--  where su.iccid = sc.iccid
--    and su.holder_user_id is distinct from sc.sales_rep_id;
