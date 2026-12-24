-- =============================================================================
-- Fix: column "to_status" is of type stock_status but expression is of type text
--
-- That message comes from an older copy of report_card / resolve_return (v88) whose
-- CASE returned text and was inserted into stock_movements.to_status, an enum.
-- v91 replaced those bodies, v96 widened report_card's scope and v98 changed the
-- Returns query.
--
-- This one file installs the correct bodies regardless of what is currently in the
-- database: it drops every overload first, then recreates them with the enum casts.
-- Run it once; safe to run again. Nothing else is touched.
-- =============================================================================

-- ---------------------------------------------------------------- report_card
drop function if exists public.report_card(text, text, text);
drop function if exists public.report_card(text, text, text, text);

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
  allowed   boolean := false;
  v_reason  text := btrim(coalesce(p_reason, ''));
  v_note    text := nullif(btrim(coalesce(p_note, '')), '');
  v_stored  text;
  v_to      public.stock_status;
begin
  select * into me from public.users
   where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if p_status not in ('damaged', 'returned') then
    raise exception 'Status must be damaged or returned' using errcode = '22023';
  end if;
  if v_reason not in ('Damaged', 'Normal return', 'Other') then
    raise exception 'Choose Damaged, Normal return, or Other' using errcode = '22023';
  end if;

  select * into unit from public.stock_units
   where iccid = btrim(p_identifier) or imsi = btrim(p_identifier)
   limit 1
   for update;
  if unit.id is null then
    raise exception 'That card is not in inventory' using errcode = '22023';
  end if;

  allowed := unit.holder_user_id = me.id
    or (me.role = 'team_leader' and unit.holder_outlet_id = me.outlet_id)
    or (me.role = 'supervisor' and unit.region_id = me.region_id)
    or me.role = 'admin';
  if not allowed then
    raise exception 'That card is outside your permitted scope' using errcode = '42501';
  end if;
  if unit.status not in ('issued', 'registered') then
    raise exception 'That card is already %', unit.status using errcode = '22023';
  end if;

  if p_status = 'returned' then
    if v_reason = 'Other' and v_note is null then
      raise exception 'Other requires an explanation' using errcode = '22023';
    end if;
    v_stored := case when v_reason = 'Other' then 'Other: ' || v_note else v_reason end;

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
    v_to := 'returned'::public.stock_status;
  else
    v_stored := v_reason;
    v_to := 'damaged'::public.stock_status;
  end if;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status, from_user_id,
    from_outlet_id, to_outlet_id, actor_id, actor_name, reason
  ) values (
    unit.id, unit.iccid, unit.imsi, unit.status, v_to,
    unit.holder_user_id, unit.holder_outlet_id, unit.holder_outlet_id,
    me.id, coalesce(me.full_name, me.username), v_stored
  );

  update public.stock_units set
    status = v_to,
    holder_user_id = null,
    holder_outlet_id = unit.holder_outlet_id,
    region_id = unit.region_id
  where id = unit.id;

  return jsonb_build_object('ok', true, 'status', v_to::text);
end;
$$;

grant execute on function public.report_card(text, text, text, text) to authenticated;

-- --------------------------------------------------------------- report_cards
drop function if exists public.report_cards(text[], text, text);
drop function if exists public.report_cards(text[], text, text, text);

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
  v_id    text;
  done_n  integer := 0;
  failed  text[] := '{}';
  errors  jsonb := '{}'::jsonb;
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
  return jsonb_build_object('reported', done_n, 'failed', to_jsonb(failed), 'errors', errors);
end;
$$;

grant execute on function public.report_cards(text[], text, text, text) to authenticated;

-- --------------------------------------------------------------- resolve_return
drop function if exists public.resolve_return(text, text, text);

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
  me      public.users;
  unit    public.stock_units;
  reg     uuid;
  v_to    public.stock_status;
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

  v_to := case when p_outcome = 'fixed'
    then 'issued'::public.stock_status else 'damaged'::public.stock_status end;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status, from_outlet_id,
    to_outlet_id, actor_id, actor_name, reason
  ) values (
    unit.id, unit.iccid, unit.imsi, 'returned'::public.stock_status, v_to,
    unit.holder_outlet_id, unit.holder_outlet_id, me.id,
    coalesce(me.full_name, me.username),
    coalesce(nullif(btrim(p_reason), ''), p_outcome)
  );

  update public.stock_units set
    status = v_to,
    holder_user_id = null,
    holder_outlet_id = unit.holder_outlet_id
  where id = unit.id;

  return jsonb_build_object('ok', true, 'status', p_outcome);
end;
$$;

grant execute on function public.resolve_return(text, text, text) to authenticated;

do $$
begin
  raise notice 'return types fixed: report_card / report_cards / resolve_return use stock_status casts';
end $$;
