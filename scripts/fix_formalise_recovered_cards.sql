-- =============================================================================
-- One-off: formalise the cards that were created from scans by hand
--
-- A past repair inserted stock_units rows straight from scans. They carry no
-- batch and no movement, so:
--   * they belong to no delivery (batch reports miss them)
--   * Given does not count them, while Scanned does
--
-- This gives them a batch, writes the movement that says "this card was registered
-- from a scan", and leaves everything else untouched. Safe to run twice.
-- =============================================================================

-- 1. What we are dealing with.
select count(*)                                    as cards_without_batch,
       count(*) filter (where s.status = 'registered') as of_which_registered
  from public.stock_units s
 where s.batch_id is null;

-- 2. One batch to hold them ("Recovered from scans").
insert into public.stock_batches (code, iccid_from, iccid_to, quantity, note, created_by)
select 'Recovered-from-scans-' || to_char(now(), 'YYYY-MM-DD'),
       min(s.iccid), max(s.iccid), count(*),
       'cards created from scans that were never loaded',
       null
  from public.stock_units s
 where s.batch_id is null
having count(*) > 0
on conflict do nothing;

-- 3. Attach them to it.
update public.stock_units s
   set batch_id = b.id
  from public.stock_batches b
 where b.code = 'Recovered-from-scans-' || to_char(now(), 'YYYY-MM-DD')
   and s.batch_id is null;

-- 4. Write the movement each card is missing, so Given counts it.
insert into public.stock_movements (
  unit_id, iccid, imsi, from_status, to_status,
  from_user_id, to_user_id, from_outlet_id, to_outlet_id,
  actor_id, actor_name, reason
)
select s.id,
       s.iccid,
       s.imsi,
       'issued'::public.stock_status,
       s.status,
       null,
       s.holder_user_id,
       null,
       s.holder_outlet_id,
       null,
       'recovered from scan',
       'card created from a scan instead of a delivery'
  from public.stock_units s
 where s.holder_user_id is not null
   and not exists (select 1 from public.stock_movements m where m.unit_id = s.id);

-- 5. Result.
select (select count(*) from public.stock_units where batch_id is null)          as still_without_batch,
       (select count(*) from public.stock_units s
         where not exists (select 1 from public.stock_movements m where m.unit_id = s.id))
                                                                                 as still_without_movement;

-- 6. What each rep now reads.
select u.full_name, v.given, v.registered, v.remaining
  from public.v_rep_stock_stats v
  join public.users u on u.id = v.user_id
 where v.registered > 0
 order by v.registered desc;
