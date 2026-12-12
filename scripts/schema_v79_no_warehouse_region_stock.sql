-- =============================================================================
-- v79: no warehouse; a region's stock is a view for the supervisor
--
-- 1. in_stock disappears as a place cards can be loaded into. Every load lands in
--    the outlet pool.
-- 2. Existing in_stock cards move to the outlet of the batch's loader; if that
--    loader has no outlet, the card keeps its region only and is reachable through
--    the region stock view below.
-- 3. region_stock() lists every pool card in the caller's region, per outlet — read
--    only, for the supervisor.
-- 4. move_pool_card() lets a supervisor move a pool card to another outlet of his
--    region, which is the only way a cross-outlet scan can be resolved.
--
-- Run after v78. Safe to re-run.
-- =============================================================================

-- ------------------------------------------------- 1. migrate the warehouse ---
update public.stock_units s
   set status = 'issued',
       holder_outlet_id = coalesce(s.holder_outlet_id, u.outlet_id),
       region_id = coalesce(s.region_id, u.region_id, o.region_id)
  from public.stock_batches b
  left join public.users u on u.id = b.created_by
  left join public.outlets o on o.id = u.outlet_id
 where b.id = s.batch_id
   and s.status = 'in_stock'
   and s.holder_user_id is null;

-- the leftovers: no outlet anywhere, but still in circulation and visible by region
update public.stock_units
   set status = 'issued'
 where status = 'in_stock' and holder_user_id is null;

-- ---------------------------------------------- 2. loads never use it again ---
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
  len     integer;
  ids     text[] := '{}';
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('team_leader', 'supervisor') then
    raise exception 'Only a team leader or a supervisor receives stock' using errcode = '42501';
  end if;
  if me.outlet_id is null then
    raise exception 'Your account has no outlet assigned' using errcode = '42501';
  end if;
  if p_kind not in ('iccid', 'imsi') then
    raise exception 'Kind must be iccid or imsi' using errcode = '22023';
  end if;
  if p_ids is null or array_length(p_ids, 1) is null then
    raise exception 'Give at least one identifier' using errcode = '22023';
  end if;
  if array_length(p_ids, 1) > 200 then
    raise exception 'A single load is limited to 200 cards (you gave %). Split the batch.',
      array_length(p_ids, 1) using errcode = '22023';
  end if;

  select * into my_out from public.outlets where id = me.outlet_id;

  foreach v_id in array p_ids loop
    v_id := btrim(v_id);
    if v_id = '' then continue; end if;
    if v_id !~ '^[0-9]+$' then
      raise exception '% is not a number', v_id using errcode = '22023';
    end if;

    len := length(v_id);
    if p_kind = 'iccid' and (len < 19 or len > 22) then
      raise exception 'ICCID % has % digits. An ICCID is 19 or 20 digits.', v_id, len
        using errcode = '22023';
    end if;
    if p_kind = 'imsi' and len <> 15 then
      raise exception 'IMSI % has % digits; it must be exactly 15.', v_id, len
        using errcode = '22023';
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

  -- always the outlet's pool
  if p_kind = 'iccid' then
    insert into public.stock_units (iccid, batch_id, status, holder_outlet_id, region_id)
    select v, batch, 'issued'::public.stock_status, me.outlet_id,
           coalesce(me.region_id, my_out.region_id)
      from unnest(ids) v
    on conflict (iccid) do nothing;
  else
    insert into public.stock_units (imsi, batch_id, status, holder_outlet_id, region_id)
    select v, batch, 'issued'::public.stock_status, me.outlet_id,
           coalesce(me.region_id, my_out.region_id)
      from unnest(ids) v
    on conflict (imsi) do nothing;
  end if;

  select count(*) into made from public.stock_units where batch_id = batch;
  return made;
end;
$$;

grant execute on function public.receive_stock_list(text, text, text[]) to authenticated;

-- ------------------------------------------------ 3. the region stock view ----
create or replace function public.region_stock(p_limit integer default 200)
returns table (
  outlet_name text,
  iccid text,
  imsi text,
  batch_code text,
  updated_at timestamptz,
  total bigint
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me     public.users;
  my_reg uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role <> 'supervisor' then
    raise exception 'Only a supervisor sees the region stock' using errcode = '42501';
  end if;

  my_reg := coalesce(
    me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id)
  );

  return query
  with pool as (
    select coalesce(o.name, 'Region · no outlet') as outlet_name,
           s.iccid, s.imsi, b.code as batch_code, s.updated_at
      from public.stock_units s
      left join public.outlets o on o.id = s.holder_outlet_id
      left join public.stock_batches b on b.id = s.batch_id
     where s.holder_user_id is null
       and s.status = 'issued'
       and coalesce(o.region_id, s.region_id) = my_reg
  )
  select p.outlet_name, p.iccid, p.imsi, p.batch_code, p.updated_at,
         count(*) over () as total
    from pool p
   order by p.outlet_name, p.iccid
   limit greatest(least(p_limit, 500), 1);
end;
$$;

grant execute on function public.region_stock(integer) to authenticated;

-- ------------------------------------- 4. moving a card between outlets ------
create or replace function public.move_pool_card(p_identifier text, p_outlet uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  unit    public.stock_units;
  target  public.outlets;
  my_reg  uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role <> 'supervisor' then
    raise exception 'Only a supervisor moves cards between outlets' using errcode = '42501';
  end if;

  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  select * into target from public.outlets where id = p_outlet;
  if target.id is null or target.region_id is distinct from my_reg then
    raise exception 'That outlet is not in your region' using errcode = '42501';
  end if;

  select * into unit from public.stock_units
   where iccid = p_identifier or imsi = p_identifier
   limit 1;

  if unit.id is null then
    raise exception 'That card is not in inventory' using errcode = '22023';
  end if;
  if unit.holder_user_id is not null or unit.status <> 'issued' then
    raise exception 'Only a card in a pool can move (this one is % with a holder %)',
      unit.status, case when unit.holder_user_id is null then 'no' else 'a' end
      using errcode = '22023';
  end if;

  update public.stock_units
     set holder_outlet_id = target.id,
         region_id = target.region_id
   where id = unit.id;

  return jsonb_build_object('moved', true, 'outlet', target.name);
end;
$$;

grant execute on function public.move_pool_card(text, uuid) to authenticated;

do $$
begin
  if exists (select 1 from public.stock_units where status = 'in_stock') then
    raise notice 'v79: % card(s) are still in_stock — check the log', (
      select count(*) from public.stock_units where status = 'in_stock');
  end if;
  raise notice 'v79 OK: no warehouse; region stock is visible to the supervisor.';
end $$;
