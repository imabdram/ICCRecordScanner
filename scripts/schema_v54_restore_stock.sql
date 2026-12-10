-- =============================================================================
-- v54: a damaged card can come back after repair
--
-- Damaged and returned cards left circulation for good. A repaired card should be
-- usable again, so restore_stock() puts it back into the warehouse (status
-- in_stock, no holder) and records why in the movement log.
--
-- Run after v53. Safe to re-run.
-- =============================================================================

create or replace function public.restore_stock(
  p_identifier text,
  p_reason text default 'repaired'
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me   public.users;
  unit public.stock_units;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'team_leader', 'supervisor') then
    raise exception 'Your role cannot restore stock' using errcode = '42501';
  end if;

  select * into unit from public.stock_units
   where iccid = p_identifier or imsi = p_identifier
   limit 1;

  if unit.id is null then
    raise exception 'That card is not in inventory' using errcode = '22023';
  end if;
  if unit.status not in ('damaged', 'returned') then
    raise exception 'Only a damaged or returned card can come back (this one is %)', unit.status
      using errcode = '22023';
  end if;

  update public.stock_units
     set status = 'in_stock',
         holder_user_id = null,
         holder_outlet_id = null,
         scan_id = null,
         scanned_by = null,
         scanned_at = null
   where id = unit.id;

  -- The audit trigger logs the change; give it a reason worth reading.
  update public.stock_movements
     set reason = coalesce(p_reason, 'repaired')
   where id = (select max(id) from public.stock_movements where unit_id = unit.id);

  return jsonb_build_object('ok', true, 'iccid', unit.iccid, 'status', 'in_stock');
end;
$$;

grant execute on function public.restore_stock(text, text) to authenticated;

do $$
begin
  if to_regprocedure('public.restore_stock(text,text)') is null then
    raise exception 'v54 incomplete: restore_stock() missing';
  end if;
  raise notice 'v54 OK: repaired cards can return to stock.';
end $$;
