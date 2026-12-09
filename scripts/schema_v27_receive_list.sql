-- =============================================================================
-- v27: receive an arbitrary list of identifiers
--
-- A range covers most deliveries, but packing lists arrive as loose ICCIDs too.
-- This takes the list as-is, one batch per call.
--
-- Run after v26. Safe to re-run.
-- =============================================================================

create or replace function public.receive_stock_list(
  p_code text,
  p_kind text,
  p_ids text[]
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  my_out  public.outlets;
  batch   uuid;
  made    integer;
  v_id    text;
  ids     text[] := '{}';
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'team_leader', 'supervisor') then
    raise exception 'Your role cannot receive stock' using errcode = '42501';
  end if;
  if me.role <> 'admin' and me.outlet_id is null then
    raise exception 'Your account has no outlet assigned' using errcode = '42501';
  end if;
  if p_kind not in ('iccid', 'imsi') then
    raise exception 'Kind must be iccid or imsi' using errcode = '22023';
  end if;
  if p_ids is null or array_length(p_ids, 1) is null then
    raise exception 'Give at least one identifier' using errcode = '22023';
  end if;
  if array_length(p_ids, 1) > 20000 then
    raise exception 'At most 20,000 cards per delivery' using errcode = '22023';
  end if;

  select * into my_out from public.outlets where id = me.outlet_id;

  -- Normalise and drop duplicates inside the batch.
  foreach v_id in array p_ids loop
    v_id := btrim(v_id);
    if v_id = '' then continue; end if;
    if v_id !~ '^[0-9]+$' then
      raise exception '% is not numeric', v_id using errcode = '22023';
    end if;
    if not (v_id = any (ids)) then
      ids := ids || v_id;
    end if;
  end loop;

  if array_length(ids, 1) is null then
    raise exception 'No valid identifiers in the list' using errcode = '22023';
  end if;

  insert into public.stock_batches (code, iccid_from, iccid_to, quantity, note, created_by)
  values (p_code, ids[1], ids[array_length(ids, 1)], array_length(ids, 1), 'list', me.id)
  returning id into batch;

  if p_kind = 'iccid' then
    insert into public.stock_units (iccid, batch_id, status, holder_user_id, holder_outlet_id, region_id)
    select v, batch,
           case when me.role = 'admin' then 'in_stock'::public.stock_status else 'issued'::public.stock_status end,
           case when me.role = 'admin' then null else me.id end,
           case when me.role = 'admin' then null else me.outlet_id end,
           case when me.role = 'admin' then null else coalesce(me.region_id, my_out.region_id) end
      from unnest(ids) v
    on conflict (iccid) do nothing;
  else
    insert into public.stock_units (imsi, batch_id, status, holder_user_id, holder_outlet_id, region_id)
    select v, batch,
           case when me.role = 'admin' then 'in_stock'::public.stock_status else 'issued'::public.stock_status end,
           case when me.role = 'admin' then null else me.id end,
           case when me.role = 'admin' then null else me.outlet_id end,
           case when me.role = 'admin' then null else coalesce(me.region_id, my_out.region_id) end
      from unnest(ids) v
    on conflict (imsi) do nothing;
  end if;

  select count(*) into made from public.stock_units where batch_id = batch;
  return made;
end;
$$;

grant execute on function public.receive_stock_list(text, text, text[]) to authenticated;

do $$
begin
  if to_regprocedure('public.receive_stock_list(text,text,text[])') is null then
    raise exception 'v27 incomplete: receive_stock_list() missing';
  end if;
  raise notice 'v27 OK: receive a pasted list of identifiers.';
end $$;
