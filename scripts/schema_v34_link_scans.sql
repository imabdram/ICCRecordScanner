-- =============================================================================
-- v34: link a loaded batch to scans that already exist
--
-- Cards scanned before inventory existed had no stock row. When those ICCIDs are
-- loaded now, the old scan should claim the card instead of leaving it 'issued'
-- forever.
--
-- link_scans_to_stock() takes the identifiers just loaded (or null for every
-- issued card) and settles them against the newest matching scan.
--
-- Run after v33. Safe to re-run.
-- =============================================================================

create or replace function public.link_scans_to_stock(p_identifiers text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me        public.users;
  unit      public.stock_units;
  scan      public.scans;
  linked_n  integer := 0;
  already   integer := 0;
  unmatched integer := 0;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot reconcile stock' using errcode = '42501';
  end if;

  for unit in
    select s.* from public.stock_units s
     where (p_identifiers is null or s.iccid = any (p_identifiers) or s.imsi = any (p_identifiers))
       and (me.role = 'admin' or s.holder_user_id = me.id or s.holder_user_id is null)
     for update
  loop
    if unit.scan_id is not null then
      already := already + 1;
      continue;
    end if;

    select * into scan from public.scans
     where iccid = unit.iccid
     order by created_at desc
     limit 1;

    if scan.id is null then
      unmatched := unmatched + 1;
      continue;
    end if;

    update public.stock_units
       set status = 'registered',
           scan_id = scan.id,
           scanned_by = coalesce(scan.sales_rep_id, scanned_by),
           scanned_at = coalesce(scan.created_at, now()),
           holder_user_id = coalesce(holder_user_id, scan.sales_rep_id)
     where id = unit.id;

    linked_n := linked_n + 1;
  end loop;

  return jsonb_build_object(
    'linked', linked_n,
    'already', already,
    'unmatched', unmatched
  );
end;
$$;

grant execute on function public.link_scans_to_stock(text[]) to authenticated;

do $$
begin
  if to_regprocedure('public.link_scans_to_stock(text[])') is null then
    raise exception 'v34 incomplete: link_scans_to_stock() missing';
  end if;
  raise notice 'v34 OK: loaded batches reconcile against existing scans.';
end $$;
