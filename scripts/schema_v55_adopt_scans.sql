-- =============================================================================
-- v55: adopt the scans that have no card, in one call
--
-- Each scan records its scanner, so a card that was never loaded can be created
-- and given to the rep who scanned it, already registered. Run from the website
-- with the "Adopt scans" button, or directly:
--
--   select public.adopt_orphan_scans();
--
-- Safe to repeat: cards that already exist are skipped.
--
-- Run after v54. Safe to re-run.
-- =============================================================================

create or replace function public.adopt_orphan_scans()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me       public.users;
  adopted  integer := 0;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot adopt scans' using errcode = '42501';
  end if;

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
   where not exists (
     select 1 from public.stock_units su where su.iccid = sc.iccid
   )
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

grant execute on function public.adopt_orphan_scans() to authenticated;

do $$
begin
  if to_regprocedure('public.adopt_orphan_scans()') is null then
    raise exception 'v55 incomplete: adopt_orphan_scans() missing';
  end if;
  raise notice 'v55 OK: unassigned scans can be adopted in one call.';
end $$;
