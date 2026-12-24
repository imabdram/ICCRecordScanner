-- =============================================================================
-- v86: one strict ICCID rule in every database path
--
-- An ICCID is now ONLY 20 digits, starting with 89, with a valid Luhn check
-- digit. The operator's real cards all have this shape (19 payload digits +
-- check digit), and the IMSI -> ICCID derivation already produces it.
--
-- IMSI validation is deliberately separate and unchanged: an IMSI is exactly
-- 15 digits wherever an IMSI is required. Nothing here changes derivation
-- (imsi_to_iccid / iccid_to_imsi) or IMSI-to-ICCID conversion.
--
-- This migration adds constraints with NOT VALID: existing rows are neither
-- validated nor rewritten, so production data is left alone. Every new write
-- is checked from the moment this migration is applied.
--
-- Run after v85. Safe to re-run.
-- =============================================================================

-- ------------------------------------------------------- shared rule ---------
create or replace function public.iccid_is_valid(p_iccid text)
returns boolean
language plpgsql
immutable
as $$
declare
  v       text := btrim(coalesce(p_iccid, ''));
  payload text;
  total   integer := 0;
  digit   integer;
  double  boolean := true;
  i       integer;
begin
  if v !~ '^89[0-9]{18}$' then
    return false;
  end if;

  payload := left(v, 19);
  for i in reverse 19..1 loop
    digit := substr(payload, i, 1)::integer;
    if double then
      digit := digit * 2;
      if digit > 9 then digit := digit - 9; end if;
    end if;
    total := total + digit;
    double := not double;
  end loop;

  return ((10 - (total % 10)) % 10)::text = right(v, 1);
end;
$$;

-- IMSIs stay their own shape: exactly 15 digits, no prefix or Luhn rule here.
create or replace function public.imsi_is_valid(p_imsi text)
returns boolean
language sql
immutable
as $$
  select coalesce(btrim(p_imsi), '') ~ '^[0-9]{15}$';
$$;

grant execute on function public.iccid_is_valid(text) to anon, authenticated, service_role;
grant execute on function public.imsi_is_valid(text) to anon, authenticated, service_role;

-- ------------------------------------------- storage backstop (new rows) -----
do $$
begin
  if not exists (
    select 1 from pg_constraint
     where conrelid = 'public.scans'::regclass
       and conname = 'scans_iccid_strict'
  ) then
    alter table public.scans
      add constraint scans_iccid_strict
      check (iccid is null or public.iccid_is_valid(iccid))
      not valid;
  end if;

  if not exists (
    select 1 from pg_constraint
     where conrelid = 'public.stock_units'::regclass
       and conname = 'stock_units_iccid_strict'
  ) then
    alter table public.stock_units
      add constraint stock_units_iccid_strict
      check (iccid is null or public.iccid_is_valid(iccid))
      not valid;
  end if;
end $$;

-- --------------------------------------------- list load (inventory) ---------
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

    if p_kind = 'iccid' and not public.iccid_is_valid(v_id) then
      raise exception 'ICCID % is not a 20-digit number starting 89 with a valid check digit',
        v_id using errcode = '22023';
    end if;
    if p_kind = 'imsi' and not public.imsi_is_valid(v_id) then
      raise exception 'IMSI % has % digits; it must be exactly 15.',
        v_id, length(v_id) using errcode = '22023';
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

-- ------------------------------- direct receive (legacy numeric range) ------
create or replace function public.receive_stock(
  p_code text,
  p_from text,
  p_to text,
  p_quantity integer,
  p_note text default null,
  p_kind text default 'iccid'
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
  width   integer;
  start_n numeric;
  end_n   numeric;
  span    numeric;
  made    integer;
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

  select * into my_out from public.outlets where id = me.outlet_id;

  if p_kind not in ('iccid', 'imsi') then
    raise exception 'Kind must be iccid or imsi' using errcode = '22023';
  end if;
  if p_from !~ '^[0-9]+$' or p_to !~ '^[0-9]+$' then
    raise exception 'The range must be digits' using errcode = '22023';
  end if;
  if length(p_from) <> length(p_to) then
    raise exception 'Start and end must have the same number of digits' using errcode = '22023';
  end if;

  width   := length(p_from);
  start_n := p_from::numeric;
  end_n   := p_to::numeric;
  span    := end_n - start_n + 1;

  if span <= 0 then
    raise exception 'The end value is before the start' using errcode = '22023';
  end if;
  if span > 100000 then
    raise exception 'A single delivery cannot exceed 100,000 cards' using errcode = '22023';
  end if;

  -- Consecutive numbers rarely pass Luhn. Refuse the whole range rather than
  -- storing numbers that the rest of the system would reject.
  if p_kind = 'iccid' and exists (
    select 1
      from generate_series(0, (span - 1)::int) g
     where not public.iccid_is_valid(lpad((start_n + g)::text, width, '0'))
  ) then
    raise exception 'An ICCID range cannot satisfy the Luhn check; load a list of valid 20-digit ICCIDs starting 89'
      using errcode = '22023';
  end if;

  insert into public.stock_batches (code, iccid_from, iccid_to, quantity, note, created_by)
  values (p_code, p_from, p_to, span::int, p_note, me.id)
  returning id into batch;

  if p_kind = 'iccid' then
    insert into public.stock_units (iccid, batch_id, status, holder_user_id, holder_outlet_id, region_id)
    select lpad((start_n + g)::text, width, '0'), batch,
           case when me.role = 'admin' then 'in_stock'::public.stock_status else 'issued'::public.stock_status end,
           case when me.role = 'admin' then null else me.id end,
           case when me.role = 'admin' then null else me.outlet_id end,
           case when me.role = 'admin' then null else coalesce(me.region_id, my_out.region_id) end
      from generate_series(0, (span - 1)::int) g
    on conflict (iccid) do nothing;
  else
    insert into public.stock_units (imsi, batch_id, status, holder_user_id, holder_outlet_id, region_id)
    select lpad((start_n + g)::text, width, '0'), batch,
           case when me.role = 'admin' then 'in_stock'::public.stock_status else 'issued'::public.stock_status end,
           case when me.role = 'admin' then null else me.id end,
           case when me.role = 'admin' then null else me.outlet_id end,
           case when me.role = 'admin' then null else coalesce(me.region_id, my_out.region_id) end
      from generate_series(0, (span - 1)::int) g
    on conflict (imsi) do nothing;
  end if;

  select count(*) into made from public.stock_units where batch_id = batch;
  return made;
end;
$$;

grant execute on function public.receive_stock(text, text, text, integer, text, text) to authenticated;

-- -------------------------------------- leader adds scanned-in stock --------
create or replace function public.leader_add_to_stock(p_identifiers text[])
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  my_out  public.outlets;
  v_id    text;
  added   integer := 0;
  skipped text[] := '{}';
  bad     text[] := '{}';
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('team_leader', 'supervisor') then
    raise exception 'Only a leader adds stock' using errcode = '42501';
  end if;
  if me.outlet_id is null then
    raise exception 'Your account has no outlet' using errcode = '42501';
  end if;
  if coalesce(array_length(p_identifiers, 1), 0) = 0 then
    raise exception 'Scan at least one card' using errcode = '22023';
  end if;

  select * into my_out from public.outlets where id = me.outlet_id;

  foreach v_id in array p_identifiers loop
    v_id := btrim(v_id);
    if v_id = '' then continue; end if;

    if not public.iccid_is_valid(v_id) then
      bad := bad || v_id;
      continue;
    end if;

    if exists (select 1 from public.stock_units s where s.iccid = v_id) then
      skipped := skipped || v_id;
      continue;
    end if;

    insert into public.stock_units (iccid, imsi, batch_id, status, holder_outlet_id, region_id)
    values (
      v_id,
      public.iccid_to_imsi(v_id),
      null,
      'issued'::public.stock_status,
      me.outlet_id,
      coalesce(me.region_id, my_out.region_id)
    )
    on conflict (iccid) do nothing;

    added := added + 1;
  end loop;

  return jsonb_build_object(
    'added', added,
    'already', to_jsonb(skipped),
    'invalid', to_jsonb(bad)
  );
end;
$$;

grant execute on function public.leader_add_to_stock(text[]) to authenticated;

-- ----------------------------------------------- IMSI -> ICCID pairing ------
create or replace function public.pair_stock_unit(
  p_imsi text,
  p_iccid text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me    public.users;
  unit  public.stock_units;
  v_iccid text := btrim(p_iccid);
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  if not public.iccid_is_valid(v_iccid) then
    raise exception 'The ICCID must be 20 digits, start with 89 and pass the Luhn check'
      using errcode = '22023';
  end if;

  select * into unit from public.stock_units where imsi = btrim(p_imsi) for update;
  if unit.id is null then
    raise exception 'No card with that IMSI' using errcode = '22023';
  end if;

  if me.role <> 'admin' and unit.holder_user_id is distinct from me.id then
    raise exception 'That card is not yours' using errcode = '42501';
  end if;
  if unit.status = 'registered' then
    raise exception 'That card is already registered' using errcode = '22023';
  end if;
  if exists (select 1 from public.stock_units where iccid = v_iccid and id <> unit.id) then
    raise exception 'That ICCID belongs to another card' using errcode = '23505';
  end if;

  update public.stock_units set iccid = v_iccid where id = unit.id;
  return unit.id;
end;
$$;

grant execute on function public.pair_stock_unit(text, text) to authenticated;

-- ---------------------------------- bulk pairing, including outlet pool ----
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

    -- Both halves use the same shape as the rest of the app: an IMSI is
    -- exactly 15 digits, and the ICCID follows the strict rule above.
    if v_imsi is null or v_iccid is null
      or not public.imsi_is_valid(v_imsi)
      or not public.iccid_is_valid(v_iccid) then
      invalid := invalid || coalesce(v_imsi, v_iccid, '?');
      continue;
    end if;

    select * into unit from public.stock_units where imsi = v_imsi for update;
    if unit.id is null then
      missing := missing || v_imsi;
      continue;
    end if;

    if me.role <> 'admin'
      and unit.holder_user_id is distinct from me.id
      and not (unit.holder_user_id is null and unit.holder_outlet_id = me.outlet_id) then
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

-- ------------------------------------------ card requests carry identifiers -
create or replace function public.request_cards(
  p_kind text,
  p_quantity integer,
  p_identifiers text[] default '{}',
  p_note text default null,
  p_purpose text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me    public.users;
  v_id  uuid;
  bad   text[];
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role <> 'sales_rep' then
    raise exception 'Only a sales rep asks for cards' using errcode = '42501';
  end if;
  if p_kind not in ('wait', 'scan', 'return') then
    raise exception 'Kind must be wait, scan or return' using errcode = '22023';
  end if;
  if p_kind in ('scan', 'return') and coalesce(array_length(p_identifiers, 1), 0) = 0 then
    raise exception 'Pick at least one card' using errcode = '22023';
  end if;

  if p_kind in ('scan', 'return') then
    select array_agg(v) into bad
      from unnest(coalesce(p_identifiers, '{}')) v
     where not (public.imsi_is_valid(v) or public.iccid_is_valid(v));
    if bad is not null then
      raise exception 'Invalid identifier(s): %. Use a 15-digit IMSI or a 20-digit ICCID starting 89 with a valid check digit.',
        array_to_string(bad, ', ') using errcode = '22023';
    end if;
  end if;

  if p_kind = 'return' then
    select array_agg(v) into bad
      from unnest(p_identifiers) v
     where not exists (
        select 1 from public.stock_units s
         where (s.iccid = v or s.imsi = v)
           and s.holder_user_id = me.id
           and s.status = 'issued'
      );
    if bad is not null then
      raise exception 'Not yours to return (or already scanned): %', array_to_string(bad, ', ')
        using errcode = '22023';
    end if;
  end if;

  if exists (
    select 1 from public.card_requests
     where requested_by = me.id and status = 'pending' and kind = p_kind
  ) then
    raise exception 'You already have a % request waiting for your team leader',
      case p_kind when 'return' then 'return' when 'scan' then 'approval' else 'card' end
      using errcode = '22023';
  end if;

  insert into public.card_requests (requested_by, outlet_id, kind, quantity, identifiers, note, purpose)
  values (me.id, me.outlet_id, p_kind, greatest(coalesce(p_quantity, 1), 1),
          coalesce(p_identifiers, '{}'), p_note, p_purpose)
  returning id into v_id;

  return v_id;
end;
$$;

grant execute on function public.request_cards(text, integer, text[], text, text) to authenticated;

do $$
begin
  raise notice 'v86 OK: only 20-digit 89-prefixed Luhn-valid ICCIDs are accepted; IMSIs stay at 15 digits.';
end $$;
