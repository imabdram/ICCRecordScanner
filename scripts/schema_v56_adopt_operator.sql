-- =============================================================================
-- v56: an operator variant that the SQL editor can run
--
-- adopt_orphan_scans() checks auth.uid(), and the Supabase SQL editor has no
-- session, so it answers 42501 "No active profile". This version is for the
-- database owner only (postgres / service_role) and skips the profile check.
--
-- Run after v55. Safe to re-run.
-- =============================================================================

create or replace function public.adopt_orphan_scans_operator()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  adopted integer := 0;
begin
  insert into public.stock_units (
    iccid, imsi, batch_id, status, scan_id, scanned_by, scanned_at,
    holder_user_id, holder_outlet_id, region_id
  )
  select distinct on (sc.iccid)
         sc.iccid,
         null,  -- no derived IMSI: two ICCIDs can map to the same one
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
     and sc.sales_rep_id is not null
   order by sc.iccid, sc.created_at desc
  on conflict (iccid) do nothing;

  get diagnostics adopted = row_count;

  return jsonb_build_object(
    'adopted', adopted,
    'remaining', (
      select count(*) from public.scans sc
       where not exists (select 1 from public.stock_units su where su.iccid = sc.iccid)
    )
  );
end;
$$;

-- Only the owner may call it: no anon/authenticated grant.
revoke all on function public.adopt_orphan_scans_operator() from public;
revoke all on function public.adopt_orphan_scans_operator() from anon, authenticated;
grant execute on function public.adopt_orphan_scans_operator() to postgres, service_role;

do $$
begin
  raise notice 'v56 OK: run select public.adopt_orphan_scans_operator(); in the editor.';
end $$;
