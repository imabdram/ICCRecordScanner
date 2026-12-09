-- =============================================================================
-- v23: automatic stock-in and transfer hardening
--
-- What already worked (v20/v21) and is kept as is:
--   * approving a request creates the cards held by the requesting team leader
--   * issuing moves the holder in one UPDATE (a single statement, so the
--     deduction and the addition cannot half-apply)
--   * iccid and imsi are unique, so one card cannot sit in two inventories
--
-- What this adds:
--   1. a card already assigned to an employee is locked to him: only an admin may
--      move it again, so a team leader cannot hand the same card to a second rep
--   2. v_stock_by_rep also lists team leaders, so a leader can see his own stock-in
--   3. v_stock_assignments: the assignment history (leader, employee, identifiers,
--      quantity, time)
--
-- Run after v22. Safe to re-run.
-- =============================================================================

-- ---------------------------------------------------------------- views ----
drop view if exists public.v_stock_by_rep;
create view public.v_stock_by_rep
with (security_invoker = true)
as
select
  u.id                          as user_id,
  u.full_name,
  u.username,
  u.role,
  o.name                        as outlet_name,
  r.name                        as region_name,
  count(*) filter (where s.status = 'issued')     as issued,
  count(*) filter (where s.status = 'registered') as registered,
  count(*) filter (where s.status = 'issued')     as remaining
from public.users u
left join public.outlets o on o.id = u.outlet_id
left join public.regions r on r.id = u.region_id
left join public.stock_units s on s.holder_user_id = u.id
where u.role in ('sales_rep', 'team_leader')
group by u.id, u.full_name, u.username, u.role, o.name, r.name;

drop view if exists public.v_stock_assignments;
create view public.v_stock_assignments
with (security_invoker = true)
as
select
  m.id                                   as movement_id,
  m.iccid,
  m.imsi,
  1                                      as quantity,
  m.from_user_id                         as team_leader_id,
  leader.full_name                       as team_leader_name,
  m.to_user_id                           as employee_id,
  employee.full_name                     as employee_name,
  employee.role                          as employee_role,
  m.to_outlet_id                         as outlet_id,
  m.created_at
from public.stock_movements m
left join public.users leader   on leader.id = m.from_user_id
left join public.users employee on employee.id = m.to_user_id
where m.from_user_id is not null
  and m.to_user_id is not null
  and m.from_user_id <> m.to_user_id;

grant select on public.v_stock_by_rep, public.v_stock_assignments to authenticated;

-- ------------------------------------------------------- locked transfers --
-- Recreated with one extra rule: a card already issued to a sales rep belongs to
-- that rep until he registers it. Only an admin may move it on.
create or replace function public.stock_is_employee_locked(p_unit public.stock_units, p_caller_role text)
returns boolean
language sql
stable
as $$
  select p_caller_role <> 'admin'
     and p_unit.status = 'issued'
     and p_unit.holder_user_id is not null
     and exists (
       select 1 from public.users h
        where h.id = p_unit.holder_user_id and h.role = 'sales_rep'
     );
$$;

grant execute on function public.stock_is_employee_locked(public.stock_units, text) to authenticated;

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

  if me.role = 'supervisor' and target_out.region_id is distinct from me.region_id then
    raise exception 'That person is outside your region' using errcode = '42501';
  end if;
  if me.role = 'team_leader' and target.team_leader_id is distinct from me.id then
    raise exception 'You can only issue to sales reps in your own team' using errcode = '42501';
  end if;

  select array_agg(id) into picked from (
    select id from public.stock_units
     where status = 'issued'
       and (case when me.role = 'admin' then true else holder_user_id = me.id end)
     order by coalesce(iccid, imsi)
     limit p_quantity
     for update
  ) s;

  n := coalesce(array_length(picked, 1), 0);
  if n = 0 then
    raise exception 'You have no cards to issue. Request stock and wait for approval.'
      using errcode = '22023';
  end if;

  -- One UPDATE: the deduction and the addition are the same row change.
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
    raise exception 'Give at least one ICCID' using errcode = '22023';
  end if;
  if array_length(p_identifiers, 1) > 2000 then
    raise exception 'At most 2,000 cards per issue' using errcode = '22023';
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

    -- Held by someone else, or already registered.
    if unit.status <> 'issued'
       or (me.role <> 'admin' and unit.holder_user_id is distinct from me.id) then
      wrong := wrong || v_id;
      continue;
    end if;

    -- Already handed to a rep: locked to him.
    if public.stock_is_employee_locked(unit, me.role) then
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

do $$
begin
  if to_regclass('public.v_stock_assignments') is null then
    raise exception 'v23 incomplete: v_stock_assignments missing';
  end if;
  if to_regprocedure('public.stock_is_employee_locked(public.stock_units,text)') is null then
    raise exception 'v23 incomplete: stock_is_employee_locked() missing';
  end if;
  raise notice 'v23 OK: assigned cards are locked, assignment history available.';
end $$;
