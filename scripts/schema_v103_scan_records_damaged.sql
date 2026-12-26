-- =============================================================================
-- v103: v_scan_records knows when the card is damaged
--
-- A scan whose card was reported damaged stays in Scan Records (marked damaged)
-- but is excluded from exports and customer reports. Adds to the view:
--   card_status   'issued' | 'registered' | 'damaged' | 'returned' | null
--   card_damaged  true while the card is damaged
--
-- Run after v102. Safe to re-run.
-- =============================================================================

drop view if exists public.v_scan_records;
create view public.v_scan_records
with (security_invoker = true)
as
select
  s.id,
  s.iccid,
  s.customer_name,
  s.primary_number,
  s.secondary_number,
  s.created_at,
  s.updated_at,
  u.id            as sales_rep_id,
  u.full_name     as sales_rep_name,
  o.id            as outlet_id,
  o.name          as outlet_name,
  r.id            as region_id,
  r.name          as region_name,
  z.id            as zone_id,
  z.name          as zone_name,
  su.status::text as card_status,
  coalesce(su.status = 'damaged', false) as card_damaged
from public.scans s
join public.users   u on u.id = s.sales_rep_id
join public.outlets o on o.id = s.outlet_id
join public.regions r on r.id = s.region_id
join public.zones   z on z.id = s.zone_id
left join lateral (
  select x.status
    from public.stock_units x
   where x.scan_id = s.id
   order by x.updated_at desc
   limit 1
) su on true;

grant select on public.v_scan_records to authenticated;
revoke all on public.v_scan_records from anon;

do $$
begin
  raise notice 'v103 OK: scans carry card_status and card_damaged.';
end $$;
