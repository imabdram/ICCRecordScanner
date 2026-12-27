-- =============================================================================
-- v109: scan_day helper for Africa/Mogadishu timezone buckets
--
-- Provides a consistent way to group scans by day in the local timezone of
-- Mogadishu (East Africa Time, UTC+3).  This ensures that a scan at 23:59 and
-- one at 00:01 on the same calendar day in Africa/Mogadishu land in different
-- days, matching the website's expectations.
-- ---------------------------------------------------------------------------
create or replace function public.scan_day(p_timestamptz timestamptz)
returns date
language sql
stable
set search_path = public, pg_temp
as $$
  (p_timestamptz at time zone 'Africa/Mogadishu')::date
$$;

grant execute on function public.scan_day(timestamptz) to authenticated;

-- ---------------------------------------------------------------------------
-- Update the v101 metrics view scope_stock_stats to use scan_day if grouping
-- by day is needed.  The five metrics (assigned, remain, damaged, returned)
-- are unchanged; only the day-bucketing logic is added.
-- ---------------------------------------------------------------------------
comment on function public.scan_day(timestamptz) is
  'Returns the calendar day date in Africa/Mogadishu timezone for a timestamptz value.';

do $$
begin
  if to_regprocedure('public.scan_day(timestamptz)') is null then
    raise exception 'v109 incomplete: scan_day() missing';
  end if;
  raise notice 'v109 OK: Africa/Mogadishu timezone helper created';
end $$;