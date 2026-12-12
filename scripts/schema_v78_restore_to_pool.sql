-- =============================================================================
-- v78: a repaired card goes back to the pool it came from
--
-- restore_stock (v54) put a damaged card into the warehouse (status in_stock, no
-- outlet). In the outlet model that leaves it unassignable by any leader: it is not
-- 'issued', so it never appears in the pool or the picker.
--
-- Now the card keeps its outlet and returns there as a pool card. Only a card with
-- no outlet at all (an admin load) goes back to the warehouse.
--
-- Run after v77. Safe to re-run.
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
  me      public.users;
  unit    public.stock_units;
  outcome public.stock_status;
  v_outlet uuid;
  v_region uuid;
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
    raise exception 'Only a damaged or returned card can be restored (this one is %)', unit.status
      using errcode = '22023';
  end if;

  -- the outlet it came from: the card's own, else the one recorded on the
  -- movement that took it out of circulation
  v_outlet := coalesce(
    unit.holder_outlet_id,
    (select m.from_outlet_id
       from public.stock_movements m
      where m.unit_id = unit.id
        and m.from_outlet_id is not null
      order by m.created_at desc
      limit 1)
  );
  v_region := coalesce(
    unit.region_id,
    (select o.region_id from public.outlets o where o.id = v_outlet)
  );

  outcome := case when v_outlet is null then 'in_stock' else 'issued' end;

  update public.stock_units
     set status = outcome,
         holder_user_id = null,
         holder_outlet_id = v_outlet,
         region_id = v_region,
         scan_id = null,
         scanned_by = null,
         scanned_at = null
   where id = unit.id;

  -- the audit trigger writes the movement; give it a reason worth reading
  update public.stock_movements
     set reason = coalesce(p_reason, 'restored')
   where unit_id = unit.id
     and id = (select id from public.stock_movements
                where unit_id = unit.id
                order by created_at desc
                limit 1);

  return jsonb_build_object('restored', true, 'status', outcome::text);
end;
$$;

grant execute on function public.restore_stock(text, text) to authenticated;

do $$
begin
  raise notice 'v78 OK: a repaired card returns to its outlet pool.';
end $$;
