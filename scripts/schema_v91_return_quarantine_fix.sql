-- =============================================================================
-- v91: return-quarantine corrections
--
-- v88 created the quarantine, but:
--   * a scanned card is `registered` (v87), so report_card refused the 24-hour
--     return before it ever checked the scan time;
--   * the final report_card did not require an explanation for "Other";
--   * returned_cards exposed every returned card to every signed-in user and
--     did not carry the original rep, the reason, or the scan status;
--   * pairing could still change the ICCID of a returned or damaged card.
--
-- This file replaces those functions without touching v88-v90.
-- Run after schema_v90_assignment_status_guard.sql. Safe to re-run.
-- =============================================================================

-- ------------------------------------------------ rep return / damage ------
-- The 3-argument form is replaced by one with an optional explanation so
-- "Other" can be stored and shown.
drop function if exists public.report_card(text, text, text);

create or replace function public.report_card(
  p_identifier text,
  p_status text,
  p_reason text,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me        public.users;
  unit      public.stock_units;
  scan_time timestamptz;
  v_reason  text := btrim(coalesce(p_reason, ''));
  v_note    text := nullif(btrim(coalesce(p_note, '')), '');
  v_stored  text;
begin
  select * into me from public.users
   where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if p_status not in ('damaged', 'returned') then
    raise exception 'Status must be damaged or returned' using errcode = '22023';
  end if;

  select * into unit from public.stock_units
   where iccid = btrim(p_identifier) or imsi = btrim(p_identifier)
   limit 1
   for update;
  if unit.id is null then
    raise exception 'That card is not in inventory' using errcode = '22023';
  end if;
  if unit.holder_user_id is distinct from me.id then
    raise exception 'That card is not yours' using errcode = '42501';
  end if;
  -- A scanned card that is still held is `registered`; both states may return.
  if unit.status not in ('issued', 'registered') then
    raise exception 'That card is already %', unit.status using errcode = '22023';
  end if;

  if p_status = 'returned' then
    if v_reason not in ('Damaged', 'Normal return', 'Other') then
      raise exception 'Choose Damaged, Normal return, or Other'
        using errcode = '22023';
    end if;
    if v_reason = 'Other' and v_note is null then
      raise exception 'Other requires an explanation' using errcode = '22023';
    end if;
    v_stored := case when v_reason = 'Other' then 'Other: ' || v_note else v_reason end;

    -- The scan record is the clock, not scanned_at (which is "now" even when a
    -- historical scan is imported).
    if unit.scan_id is not null then
      select created_at into scan_time from public.scans where id = unit.scan_id;
    end if;
    scan_time := coalesce(scan_time, unit.scanned_at);

    if unit.status = 'registered' and scan_time is null then
      raise exception 'That card has no scan time; ask your team leader to check it'
        using errcode = '22023';
    end if;
    if scan_time is not null and now() - scan_time >= interval '24 hours' then
      raise exception 'A scanned card can only be returned within 24 hours'
        using errcode = '22023';
    end if;
  else
    if v_reason = '' then
      raise exception 'A reason is required for a damaged card'
        using errcode = '22023';
    end if;
    v_stored := v_reason;
  end if;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status, from_user_id,
    from_outlet_id, to_outlet_id, actor_id, actor_name, reason
  ) values (
    unit.id, unit.iccid, unit.imsi, unit.status,
    case when p_status = 'returned'
      then 'returned'::public.stock_status else 'damaged'::public.stock_status end,
    unit.holder_user_id, unit.holder_outlet_id, unit.holder_outlet_id,
    me.id, coalesce(me.full_name, me.username), v_stored
  );

  -- The outlet and region stay as they were: a fixed card goes back there.
  update public.stock_units set
    status = case when p_status = 'returned'
      then 'returned'::public.stock_status else 'damaged'::public.stock_status end,
    holder_user_id = null,
    holder_outlet_id = unit.holder_outlet_id,
    region_id = unit.region_id
  where id = unit.id;

  return jsonb_build_object(
    'ok', true,
    'status', case when p_status = 'returned' then 'returned' else 'damaged' end
  );
end;
$$;

grant execute on function public.report_card(text, text, text, text) to authenticated;

-- Batch wrapper: same optional explanation, still reports per-card failures.
drop function if exists public.report_cards(text[], text, text);

create or replace function public.report_cards(
  p_identifiers text[],
  p_status text,
  p_reason text,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_id   text;
  done_n integer := 0;
  failed text[] := '{}';
  errors jsonb := '{}'::jsonb;
begin
  if coalesce(array_length(p_identifiers, 1), 0) = 0 then
    raise exception 'Pick at least one card' using errcode = '22023';
  end if;

  foreach v_id in array p_identifiers loop
    begin
      perform public.report_card(btrim(v_id), p_status, p_reason, p_note);
      done_n := done_n + 1;
    exception when others then
      failed := failed || v_id;
      errors := errors || jsonb_build_object(v_id, sqlerrm);
    end;
  end loop;

  return jsonb_build_object(
    'reported', done_n,
    'failed', to_jsonb(failed),
    'errors', errors
  );
end;
$$;

grant execute on function public.report_cards(text[], text, text, text) to authenticated;

-- ------------------------------------------------ resolving a return ------
-- v88's movement insert passed a text CASE into the stock_status column.
create or replace function public.resolve_return(
  p_identifier text,
  p_outcome text,
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me   public.users;
  unit public.stock_units;
  reg  uuid;
begin
  select * into me from public.users
   where auth_user_id = auth.uid() and active limit 1;
  if me.id is null or me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot resolve returned cards' using errcode = '42501';
  end if;
  if p_outcome not in ('fixed', 'unfixable') then
    raise exception 'Outcome must be fixed or unfixable' using errcode = '22023';
  end if;

  select * into unit from public.stock_units
   where iccid = btrim(p_identifier) or imsi = btrim(p_identifier)
   limit 1
   for update;
  if unit.id is null or unit.status <> 'returned' then
    raise exception 'That card is not in returned quarantine' using errcode = '22023';
  end if;

  reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));
  if me.role = 'team_leader' and unit.holder_outlet_id is distinct from me.outlet_id then
    raise exception 'That returned card is outside your outlet' using errcode = '42501';
  end if;
  if me.role = 'supervisor' and unit.region_id is distinct from reg then
    raise exception 'That returned card is outside your region' using errcode = '42501';
  end if;
  if p_outcome = 'fixed' and unit.holder_outlet_id is null then
    raise exception 'That returned card has no original outlet; mark it unfixable'
      using errcode = '22023';
  end if;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status, from_outlet_id,
    to_outlet_id, actor_id, actor_name, reason
  ) values (
    unit.id, unit.iccid, unit.imsi, 'returned'::public.stock_status,
    case when p_outcome = 'fixed'
      then 'issued'::public.stock_status else 'damaged'::public.stock_status end,
    unit.holder_outlet_id, unit.holder_outlet_id, me.id,
    coalesce(me.full_name, me.username),
    coalesce(nullif(btrim(p_reason), ''), p_outcome)
  );

  update public.stock_units set
    status = case when p_outcome = 'fixed'
      then 'issued'::public.stock_status else 'damaged'::public.stock_status end,
    holder_user_id = null,
    holder_outlet_id = unit.holder_outlet_id
  where id = unit.id;

  return jsonb_build_object('ok', true, 'status', p_outcome);
end;
$$;

grant execute on function public.resolve_return(text, text, text) to authenticated;

-- ------------------------------------------ rep's own returnable cards -----
-- Scanned cards are included now; report_card still decides the 24-hour rule.
create or replace function public.my_return_cards()
returns table (iccid text, imsi text, status text)
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select s.iccid, s.imsi, s.status::text
    from public.stock_units s
   where s.holder_user_id = (select id from public.current_app_user())
     and s.status in ('issued', 'registered')
   order by s.iccid
   limit 500;
$$;

grant execute on function public.my_return_cards() to authenticated;

-- ------------------------------------------------ Returned Cards tab -------
drop function if exists public.returned_cards(integer);

create or replace function public.returned_cards(p_limit integer default 500)
returns table (
  unit_id uuid,
  iccid text,
  imsi text,
  outlet_id uuid,
  outlet_name text,
  region_id uuid,
  rep_id uuid,
  rep_name text,
  scan_id uuid,
  scanned boolean,
  reason text,
  returned_at timestamptz
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me     public.users;
  my_reg uuid;
begin
  select * into me from public.users
   where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  return query
  select s.id,
         s.iccid,
         s.imsi,
         s.holder_outlet_id,
         o.name,
         s.region_id,
         m.from_user_id,
         coalesce(u.full_name, u.username),
         s.scan_id,
         (s.scan_id is not null or s.scanned_at is not null),
         m.reason,
         m.created_at
    from public.stock_units s
    left join public.outlets o on o.id = s.holder_outlet_id
    left join lateral (
      select x.from_user_id, x.reason, x.created_at
        from public.stock_movements x
       where x.unit_id = s.id and x.to_status = 'returned'
       order by x.created_at desc
       limit 1
    ) m on true
    left join public.users u on u.id = m.from_user_id
   where s.status = 'returned'
     and (
       me.role = 'admin'
       or (me.role = 'team_leader' and s.holder_outlet_id = me.outlet_id)
       or (me.role = 'supervisor' and s.region_id = my_reg)
       or (me.role = 'sales_rep' and m.from_user_id = me.id)
     )
   order by m.created_at desc nulls last, s.iccid
   limit greatest(least(p_limit, 500), 1);
end;
$$;

grant execute on function public.returned_cards(integer) to authenticated;

-- ------------------------------------------------ pairing guards -----------
-- A returned or damaged card is out of circulation until it is resolved.
create or replace function public.stock_pair_status_guard()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.iccid is distinct from old.iccid
     and old.status in ('returned', 'damaged') then
    raise exception 'A % card cannot be paired', old.status
      using errcode = '22023';
  end if;
  return new;
end;
$$;

drop trigger if exists stock_pair_status_guard on public.stock_units;
create trigger stock_pair_status_guard
before update of iccid on public.stock_units
for each row execute function public.stock_pair_status_guard();

do $$
begin
  if to_regprocedure('public.report_card(text,text,text,text)') is null then
    raise exception 'v91 incomplete: report_card(text,text,text,text) missing';
  end if;
  if to_regprocedure('public.returned_cards(integer)') is null then
    raise exception 'v91 incomplete: returned_cards(integer) missing';
  end if;
  raise notice 'v91 OK: returns keep their scan, reason and scope; damaged/returned cards cannot be paired';
end $$;
