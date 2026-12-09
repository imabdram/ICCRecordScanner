-- =============================================================================
-- v35: batches, so a load can be inspected later
--
-- Run after v34. Safe to re-run.
-- =============================================================================

drop view if exists public.v_stock_batches;
create view public.v_stock_batches
with (security_invoker = true)
as
select
  b.id,
  b.code,
  b.iccid_from,
  b.iccid_to,
  b.quantity,
  b.received_at,
  b.note,
  b.created_by,
  creator.full_name                                   as created_by_name,
  (select count(*) from public.stock_units s where s.batch_id = b.id)                     as units,
  (select count(*) from public.stock_units s where s.batch_id = b.id and s.status = 'issued')     as remaining,
  (select count(*) from public.stock_units s where s.batch_id = b.id and s.status = 'registered') as registered
from public.stock_batches b
left join public.users creator on creator.id = b.created_by;

grant select on public.v_stock_batches to authenticated;
revoke all on public.v_stock_batches from anon;

do $$
begin
  if to_regclass('public.v_stock_batches') is null then
    raise exception 'v35 incomplete: v_stock_batches missing';
  end if;
  raise notice 'v35 OK: batches are inspectable.';
end $$;
