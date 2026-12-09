-- =============================================================================
-- v25: bulk pairing, write-offs, and per-card history
--
-- Run after v24. Safe to re-run.
-- =============================================================================

-- --------------------------------------------------- bulk IMSI -> ICCID -----
-- A delivery arrives by IMSI; the printed ICCID is known from the packing list.
-- Pairing one card at a time is not workable, so this takes a list.
create or replace function public.pair_stock_units(p_pairs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me        public.users;
  pair      jsonb;
  v_imsi    text;
  v_iccid   text;
  unit      public.stock_units;
  paired_n  integer := 0;
  missing   text[] := '{}';
  conflict  text[] := '{}';
  invalid   text[] := '{}';
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  if p_pairs is null or jsonb_typeof(p_pairs) <> 'array' or jsonb_array_length(p_pairs) = 0 then
    raise exception 'Give at least one IMSI/ICCID pair' using errcode = '22023';
  end if;
  if jsonb_array_length(p_pairs) > 2000 then
    raise exception 'At most 2,000 pairs at once' using errcode = '22023';
  end if;

  for pair in select * from jsonb_array_elements(p_pairs) loop
    v_imsi  := nullif(btrim(pair->>'imsi'), '');
    v_iccid := nullif(btrim(pair->>'iccid'), '');

    if v_imsi is null or v_iccid is null
       or v_imsi !~ '^[0-9]{10,20}$' or v_iccid !~ '^[0-9]{18,22}$' then
      invalid := invalid || coalesce(v_imsi, v_iccid, '?');
      continue;
    end if;

    select * into unit from public.stock_units where imsi = v_imsi for update;
    if unit.id is null then
      missing := missing || v_imsi;
      continue;
    end if;

    if me.role <> 'admin' and unit.holder_user_id is distinct from me.id then
      conflict := conflict || v_imsi;
      continue;
    end if;
    if unit.status = 'registered' then
      conflict := conflict || v_imsi;
      continue;
    end if;
    if exists (select 1 from public.stock_units where iccid = v_iccid and id <> unit.id) then
      conflict := conflict || v_iccid;
      continue;
    end if;

    update public.stock_units set iccid = v_iccid where id = unit.id;
    paired_n := paired_n + 1;
  end loop;

  return jsonb_build_object(
    'paired', paired_n,
    'missing', to_jsonb(missing),
    'conflict', to_jsonb(conflict),
    'invalid', to_jsonb(invalid)
  );
end;
$$;

grant execute on function public.pair_stock_units(jsonb) to authenticated;

-- --------------------------------------------------------- write-offs -------
-- A lost, damaged or returned card leaves circulation. Recorded with a reason so
-- the movement history explains why the number stopped.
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

  foreach v_id in array p_identifiers loop
    v_id := btrim(v_id);
    if v_id = '' then
      continue;
    end if;

    select * into unit from public.stock_units where iccid = v_id or imsi = v_id limit 1;
    if unit.id is null then
      missing := missing || v_id;
      continue;
    end if;
    if me.role <> 'admin' and unit.holder_user_id is distinct from me.id then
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

-- ------------------------------------------------------- card history -------
drop view if exists public.v_stock_unit_history;
create view public.v_stock_unit_history
with (security_invoker = true)
as
select
  m.id             as movement_id,
  m.unit_id,
  coalesce(m.iccid, u.iccid) as iccid,
  coalesce(m.imsi, u.imsi)   as imsi,
  m.from_status,
  m.to_status,
  from_u.full_name as from_name,
  to_u.full_name   as to_name,
  m.actor_name,
  m.reason,
  m.created_at
from public.stock_movements m
join public.stock_units u on u.id = m.unit_id
left join public.users from_u on from_u.id = m.from_user_id
left join public.users to_u   on to_u.id = m.to_user_id;

grant select on public.v_stock_unit_history to authenticated;
revoke all on public.v_stock_unit_history from anon;

do $$
begin
  if to_regprocedure('public.pair_stock_units(jsonb)') is null then
    raise exception 'v25 incomplete: pair_stock_units() missing';
  end if;
  if to_regprocedure('public.write_off_stock(text[],text,text)') is null then
    raise exception 'v25 incomplete: write_off_stock() missing';
  end if;
  if to_regclass('public.v_stock_unit_history') is null then
    raise exception 'v25 incomplete: v_stock_unit_history missing';
  end if;
  raise notice 'v25 OK: bulk pairing, write-offs, card history.';
end $$;
