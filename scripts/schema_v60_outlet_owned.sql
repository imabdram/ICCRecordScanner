-- =============================================================================
-- v60: the outlet holds the stock, not the person who loaded it
--
-- v57 let a colleague assign the pool, but the rows still named one leader as
-- holder. Now a load by a leader (or supervisor) creates cards with NO holder and
-- the outlet attached, so:
--
--   * the outlet owns them
--   * any team leader of that outlet can assign them
--   * a supervisor of that region can assign them
--   * a rep scanning one takes it (v58 already claims unassigned cards)
--
-- A warehouse load by an admin is unchanged: no holder, no outlet.
--
-- Run after v59. Safe to re-run.
-- =============================================================================

-- --------------------------------------------------------------- receiving --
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
  if array_length(p_ids, 1) > 200 then
    raise exception 'A single load is limited to 200 cards (you gave %). Split the batch.', array_length(p_ids, 1)
      using errcode = '22023';
  end if;

  select * into my_out from public.outlets where id = me.outlet_id;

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

  -- The card belongs to the outlet, so no holder is recorded.
  if p_kind = 'iccid' then
    insert into public.stock_units (iccid, batch_id, status, holder_user_id, holder_outlet_id, region_id)
    select v, batch, 'issued'::public.stock_status,
           null,
           case when me.role = 'admin' then null else me.outlet_id end,
           case when me.role = 'admin' then null else coalesce(me.region_id, my_out.region_id) end
      from unnest(ids) v
    on conflict (iccid) do nothing;
  else
    insert into public.stock_units (imsi, batch_id, status, holder_user_id, holder_outlet_id, region_id)
    select v, batch, 'issued'::public.stock_status,
           null,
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

-- ----------------------------------------------------------- may I use it? --
create or replace function public.can_manage_unit(p_unit public.stock_units, p_me public.users)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select
    p_me.role = 'admin'
    -- supervisor: anything in his region
    or (p_me.role = 'supervisor'
        and (p_unit.region_id = p_me.region_id
             or p_unit.holder_outlet_id in (
               select id from public.outlets where region_id = p_me.region_id)))
    -- my own card
    or p_unit.holder_user_id = p_me.id
    -- my outlet's pool: no holder, tagged with my outlet
    or (p_me.role = 'team_leader'
        and p_unit.holder_user_id is null
        and p_unit.holder_outlet_id = p_me.outlet_id)
    -- a card held by a leader of my outlet (older rows)
    or (p_me.role = 'team_leader'
        and p_unit.holder_outlet_id = p_me.outlet_id
        and exists (select 1 from public.users h
                     where h.id = p_unit.holder_user_id and h.role = 'team_leader'))
    -- a card with one of my reps
    or (p_me.role = 'team_leader'
        and exists (select 1 from public.users h
                     where h.id = p_unit.holder_user_id and h.team_leader_id = p_me.id));
$$;

grant execute on function public.can_manage_unit(public.stock_units, public.users) to authenticated;

-- ------------------------------------------------------------- issue forms --
create or replace function public.issue_stock(
  p_to_user uuid,
  p_quantity integer,
  p_reason text default null
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me         public.users;
  target     public.users;
  target_out public.outlets;
  picked     uuid[];
  n          integer;
begin
  if p_quantity is null or p_quantity <= 0 then
    raise exception 'Quantity must be at least 1' using errcode = '22023';
  end if;

  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot issue cards' using errcode = '42501';
  end if;

  select * into target from public.users where id = p_to_user and active;
  if target.id is null then
    raise exception 'That person does not exist or is disabled' using errcode = '22023';
  end if;
  select * into target_out from public.outlets where id = target.outlet_id;

  if me.role = 'team_leader' and target.team_leader_id is distinct from me.id then
    raise exception 'You can only issue to sales reps in your own team' using errcode = '42501';
  end if;

  select array_agg(id) into picked from (
    select s.id
      from public.stock_units s
     where s.status in ('issued', 'in_stock')
       and public.can_manage_unit(s, me)
       and coalesce(s.holder_user_id, '00000000-0000-0000-0000-000000000000'::uuid)
           not in (select id from public.users where role = 'sales_rep')
     order by (s.holder_user_id = me.id) desc, s.iccid
     limit p_quantity
     for update
  ) x;

  n := coalesce(array_length(picked, 1), 0);
  if n = 0 then
    raise exception 'No cards available. Load a batch or ask a colleague in your outlet.'
      using errcode = '22023';
  end if;

  update public.stock_units
     set holder_user_id = target.id,
         holder_outlet_id = target.outlet_id,
         region_id = target_out.region_id,
         status = 'issued'
   where id = any (picked);

  return n;
end;
$$;

grant execute on function public.issue_stock(uuid, integer, text) to authenticated;

-- --------------------------------------------------- outlet pool numbers ----
create or replace function public.my_outlet_pool()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me  public.users;
  n   integer;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  select count(*) into n
    from public.stock_units
   where holder_user_id is null
     and status = 'issued'
     and (
       (me.role = 'team_leader' and holder_outlet_id = me.outlet_id)
       or (me.role = 'supervisor'
           and holder_outlet_id in (select id from public.outlets where region_id = me.region_id))
       or me.role = 'admin'
     );

  return jsonb_build_object('cards', n);
end;
$$;

grant execute on function public.my_outlet_pool() to authenticated;

do $$
begin
  if to_regprocedure('public.my_outlet_pool()') is null then
    raise exception 'v60 incomplete: my_outlet_pool() missing';
  end if;
  raise notice 'v60 OK: the outlet holds the stock.';
end $$;
