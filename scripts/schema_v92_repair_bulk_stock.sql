-- v92: repair cards added by bulk stock action
-- Links existing outlet-stock cards to their scan so they leave Reconciliation.

update public.stock_units s
set scan_id = x.id,
    scanned_by = x.sales_rep_id,
    scanned_at = x.created_at
from lateral (
  select sc.id, sc.sales_rep_id, sc.created_at
  from public.scans sc
  where sc.iccid = s.iccid
  order by sc.created_at desc
  limit 1
) x
where s.scan_id is null
  and s.status = 'issued'::public.stock_status;

do $$
begin
  raise notice 'v92 OK: bulk-added stock cards linked to their scans';
end $$;
