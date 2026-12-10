-- =============================================================================
-- v57: the outlet owns the stock, not an individual leader
--
-- Until now a card loaded by leader A could only be assigned by A. In one outlet
-- with two leaders that means two invisible piles.
--
-- Rule from here: cards held by a team leader (or held by nobody) belong to that
-- outlet's pool, and any team leader of the outlet may assign them. Cards that
-- are already with a sales rep stay his: a leader can only take them back if the
-- rep reports to him.
--
-- Run after v54. Safe to re-run.
-- =============================================================================

-- Is this card available to me (as a leader)?
create or replace function public.can_manage_unit(p_unit public.stock_units, p_me public.users)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select
    -- an admin handles anything
    p_me.role = 'admin'
    -- a supervisor handles his region
    or (p_me.role = 'supervisor' and p_unit.region_id = p_me.region_id)
    -- my own holding
    or p_unit.holder_user_id = p_me.id
    -- the outlet pool: held by a team leader of my outlet, or by nobody there
    or (
      p_me.role = 'team_leader'
      and p_unit.holder_outlet_id = p_me.outlet_id
      and exists (
        select 1 from public.users h
         where h.id = p_unit.holder_user_id
           and h.role = 'team_leader'
      )
    )
    -- a card with one of my reps
    or (
      p_me.role = 'team_leader'
      and exists (
        select 1 from public.users h
         where h.id = p_unit.holder_user_id
           and h.team_leader_id = p_me.id
      )
    );
$$;

grant execute on function public.can_manage_unit(public.stock_units, public.users) to authenticated;

-- ------------------------------------------------------------ issue by id ---
create or replace function public.issue_stock_by_identifier(
  p_to_user uuid,
  p_identifiers text[],
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me         public.users;
  target     public.users;
  target_out public.outlets;
  v_id       text;
  unit       public.stock_units;
  issued_n   integer := 0;
  missing    text[] := '{}';
  wrong      text[] := '{}';
  locked     text[] := '{}';
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot issue cards' using errcode = '42501';
  end if;

  if p_identifiers is null or array_length(p_identifiers, 1) is null then
    raise exception 'Give at least one card' using errcode = '22023';
  end if;

  select * into target from public.users where id = p_to_user and active;
  if target.id is null then
    raise exception 'That person does not exist or is disabled' using errcode = '22023';
  end if;
  select * into target_out from public.outlets where id = target.outlet_id;

  if me.role = 'supervisor' and target_out.region_id is distinct from me.region_id then
    raise exception 'That person is outside your region' using errcode = '42501';
  end if;
  if me.role = 'team_leader' and target.team_leader_id is distinct from me.id then
    raise exception 'You can only issue to sales reps in your own team' using errcode = '42501';
  end if;

  foreach v_id in array p_identifiers loop
    v_id := btrim(v_id);
    if v_id = '' then
      continue;
    end if;

    select * into unit from public.stock_units
     where iccid = v_id or imsi = v_id
     limit 1;

    if unit.id is null then
      missing := missing || v_id;
      continue;
    end if;

    if unit.status <> 'issued' then
      wrong := wrong || v_id;
      continue;
    end if;

    -- available to me? my holding, or my outlet's pool
    if not public.can_manage_unit(unit, me) then
      wrong := wrong || v_id;
      continue;
    end if;

    -- already with a rep: only an admin may move it
    if exists (
      select 1 from public.users h
       where h.id = unit.holder_user_id and h.role = 'sales_rep'
    ) and me.role <> 'admin' then
      locked := locked || v_id;
      continue;
    end if;

    update public.stock_units
       set holder_user_id = target.id,
           holder_outlet_id = target.outlet_id,
           region_id = target_out.region_id
     where id = unit.id;

    issued_n := issued_n + 1;
  end loop;

  return jsonb_build_object(
    'issued', issued_n,
    'missing', to_jsonb(missing),
    'not_yours', to_jsonb(wrong),
    'locked', to_jsonb(locked)
  );
end;
$$;

grant execute on function public.issue_stock_by_identifier(uuid, text[], text) to authenticated;

-- ------------------------------------------------------------ count form ----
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

  -- my own cards first, then the rest of my outlet's pool
  select array_agg(id) into picked from (
    select s.id
      from public.stock_units s
     where s.status = 'issued'
       and public.can_manage_unit(s, me)
       and not exists (
         select 1 from public.users h
          where h.id = s.holder_user_id and h.role = 'sales_rep'
       )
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

do $$
begin
  if to_regprocedure('public.can_manage_unit(public.stock_units,public.users)') is null then
    raise exception 'v57 incomplete: can_manage_unit() missing';
  end if;
  raise notice 'v57 OK: an outlet''s leaders share its stock.';
end $$;

-- ------------------------------------------------ write-offs use the pool ----
create or replace function public.write_off_stock(
  p_identifiers text[],
  p_status text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me        public.users;
  v_id      text;
  unit      public.stock_units;
  done_n    integer := 0;
  missing   text[] := '{}';
  not_yours text[] := '{}';
  bad       text[] := '{}';
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'team_leader', 'supervisor') then
    raise exception 'Your role cannot write off stock' using errcode = '42501';
  end if;
  if p_status not in ('returned', 'damaged') then
    raise exception 'Status must be returned or damaged' using errcode = '22023';
  end if;
  if p_reason is null or btrim(p_reason) = '' then
    raise exception 'A reason is required' using errcode = '22023';
  end if;

  foreach v_id in array coalesce(p_identifiers, array[]::text[]) loop
    v_id := btrim(v_id);
    if v_id = '' then
      continue;
    end if;

    select * into unit from public.stock_units where iccid = v_id or imsi = v_id limit 1;
    if unit.id is null then
      missing := missing || v_id;
      continue;
    end if;
    if not public.can_manage_unit(unit, me) then
      not_yours := not_yours || v_id;
      continue;
    end if;
    if unit.status = 'registered' or unit.status in ('returned', 'damaged') then
      bad := bad || v_id;
      continue;
    end if;

    update public.stock_units
       set status = p_status::public.stock_status,
           holder_user_id = null,
           holder_outlet_id = null
     where id = unit.id;

    done_n := done_n + 1;
  end loop;

  return jsonb_build_object(
    'written_off', done_n,
    'missing', to_jsonb(missing),
    'not_yours', to_jsonb(not_yours),
    'not_allowed', to_jsonb(bad)
  );
end;
$$;

grant execute on function public.write_off_stock(text[], text, text) to authenticated;
