-- =============================================================================
-- Backfill: settle existing scans against inventory, without a login
--
-- link_scans_to_stock() needs auth.uid(), which the Supabase SQL editor does not
-- have ("No active profile"). This is the same work as plain SQL, so it can be
-- pasted straight into the editor.
--
-- Safe to run more than once: cards that already have a scan_id are skipped.
-- =============================================================================

-- 1. How many scans currently look unassigned?
select count(*) as scans_without_card
  from public.scans sc
 where not exists (
   select 1 from public.stock_units su
    where su.iccid is not null
      and (su.iccid = sc.iccid or su.imsi = public.iccid_to_imsi(sc.iccid))
 );

-- 2. Attach each issued card to its newest matching scan.
update public.stock_units su
   set status = 'registered',
       scan_id = m.scan_id,
       iccid = coalesce(su.iccid, m.scan_iccid),
       scanned_by = m.sales_rep_id,
       scanned_at = m.scan_at,
       holder_user_id = coalesce(su.holder_user_id, m.sales_rep_id)
  from (
    select distinct on (su2.id)
           su2.id          as unit_id,
           sc.id           as scan_id,
           sc.iccid        as scan_iccid,
           sc.sales_rep_id,
           sc.created_at   as scan_at
      from public.stock_units su2
      join public.scans sc
        on sc.iccid = su2.iccid
        or public.iccid_to_imsi(sc.iccid) = su2.imsi
        or (public.iccid_core(sc.iccid) is not null
            and right(su2.imsi, 10) = public.iccid_core(sc.iccid))
        or (su2.iccid is not null
            and public.iccid_core(su2.iccid) = public.iccid_core(sc.iccid))
     where su2.status = 'issued'
       and su2.scan_id is null
     order by su2.id, sc.created_at desc
  ) m
 where su.id = m.unit_id;

-- 3. Confirm: issued cards still missing a scan (should be small)
select count(*) as cards_still_unscanned
  from public.stock_units
 where status = 'issued' and scan_id is null;

-- 4. The history view settles as soon as step 2 runs; this just proves it.
select action, count(*)
  from public.v_rep_history
 group by action
 order by count(*) desc;
