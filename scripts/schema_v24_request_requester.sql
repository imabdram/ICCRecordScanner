-- =============================================================================
-- v24: requests with the requester's name
--
-- The admin dashboard listed REQ-… with no idea who asked. This view carries the
-- team leader, his outlet and region, so the review list is answerable.
--
-- Run after v23. Safe to re-run.
-- =============================================================================

drop view if exists public.v_stock_requests;
create view public.v_stock_requests
with (security_invoker = true)
as
select
  r.id,
  r.ref,
  r.status,
  r.item_count,
  r.note,
  r.reject_reason,
  r.created_at,
  r.reviewed_at,
  r.requested_by,
  ru.full_name            as requester_name,
  ru.username             as requester_username,
  o.name                  as outlet_name,
  reg.name                as region_name
from public.stock_requests r
join public.users ru  on ru.id = r.requested_by
left join public.outlets o   on o.id = r.outlet_id
left join public.regions reg on reg.id = r.region_id;

grant select on public.v_stock_requests to authenticated;
revoke all on public.v_stock_requests from anon;

do $$
begin
  if to_regclass('public.v_stock_requests') is null then
    raise exception 'v24 incomplete: v_stock_requests missing';
  end if;
  raise notice 'v24 OK: requests carry the requester.';
end $$;
