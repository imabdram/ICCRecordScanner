-- =============================================================================
-- v33: who each scanned card was assigned to
--
-- Scan Records needs "Assigned to" beside "Recorded by", so a scan of someone
-- else's card reads at a glance.
--
-- Run after v32. Safe to re-run.
-- =============================================================================

drop view if exists public.v_scan_assignments;
create view public.v_scan_assignments
with (security_invoker = true)
as
select
  sc.id                                as scan_id,
  sc.iccid,
  sc.sales_rep_id                      as scanned_by_id,
  scanner.full_name                    as scanned_by_name,
  coalesce(assigner.id, holder.id)     as assigned_to_id,
  coalesce(assigner.full_name, holder.full_name) as assigned_to_name
from public.scans sc
left join public.users scanner on scanner.id = sc.sales_rep_id
left join public.stock_units su on su.iccid = sc.iccid
left join public.users holder on holder.id = su.holder_user_id
left join lateral (
  -- who held the card immediately before it was registered
  select m.from_user_id
    from public.stock_movements m
   where m.unit_id = su.id
     and m.to_status = 'registered'
   order by m.id desc
   limit 1
) mv on true
left join public.users assigner on assigner.id = mv.from_user_id;

grant select on public.v_scan_assignments to authenticated;
revoke all on public.v_scan_assignments from anon;

do $$
begin
  if to_regclass('public.v_scan_assignments') is null then
    raise exception 'v33 incomplete: v_scan_assignments missing';
  end if;
  raise notice 'v33 OK: scans carry the rep the card was assigned to.';
end $$;
