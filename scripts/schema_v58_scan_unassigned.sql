-- =============================================================================
-- v58: a scan can claim a card that was never assigned to anyone
--
-- A warehouse card (status in_stock, no holder) scanned in the field used to do
-- nothing: the scan was stored, the card stayed in the warehouse, and the pair
-- ended up in Reconciliation. Now the scan takes it, exactly like an issued card
-- that belongs to the scanner — there is simply nobody to take it from.
--
-- Run after v57. Safe to re-run.
-- =============================================================================

create or replace function public.scans_claim_stock_unit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  unit    public.stock_units;
  scanner public.users;
  core    text := public.iccid_core(new.iccid);
begin
  select * into unit from public.stock_units where iccid = new.iccid for update;

  if unit.id is null then
    select * into unit
      from public.stock_units
     where imsi = public.iccid_to_imsi(new.iccid)
     for update;
  end if;

  if unit.id is null and core is not null then
    select * into unit
      from public.stock_units
     where right(imsi, 10) = core
     order by updated_at desc
     limit 1
     for update;
  end if;

  if unit.id is null then
    return new; -- not in inventory at all
  end if;

  -- A card already registered, damaged or returned is not claimable again.
  if unit.status not in ('issued', 'in_stock') then
    return new;
  end if;

  select * into scanner from public.users where id = new.sales_rep_id;

  update public.stock_units
     set status = 'registered',
         scan_id = new.id,
         iccid = coalesce(iccid, new.iccid),
         scanned_by = new.sales_rep_id,
         scanned_at = now(),
         holder_user_id = coalesce(new.sales_rep_id, holder_user_id),
         holder_outlet_id = coalesce(scanner.outlet_id, holder_outlet_id),
         region_id = coalesce(scanner.region_id, region_id)
   where id = unit.id;

  return new;
end;
$$;

do $$
begin
  raise notice 'v58 OK: a scan claims a warehouse card too.';
end $$;
