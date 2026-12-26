-- =============================================================================
-- v102: return is instant; damage waits for a fix; both are history/logs
--
-- Agreed model:
--   return  = reverse of assign. Unscanned card only. No approval, no quarantine:
--             it goes straight back to the outlet stock. Optional free-text reason.
--             Shown in Returns as an info log only.
--   damage  = faulty card reported by the rep (or a leader in scope). Reason is
--             optional free text. Unscanned or scanned (24-hour limit for a scanned
--             card). The card leaves the rep and waits in the Damaged list; a leader
--             marks it fixed (back to outlet stock) or leaves it damaged.
--   Records: a damaged card keeps its scan link, so the record page can show it was
--             damaged; exports/reports exclude it. The replacement card is a normal
--             new scan.
--
-- Functions changed: report_card, resolve_return, returned_cards (now the return
-- history), damaged_cards (new: current damaged list for the Damaged tab).
--
-- Run after v101 (and after fix_return_types if v88 was ever re-run). Safe to re-run.
-- =============================================================================

drop function if exists public.report_card(text, text, text);
drop function if exists public.report_card(text, text, text, text);

create or replace function public.report_card(
  p_identifier text,
  p_status text,
  p_reason text default null,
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
  if unit.holder_user_id is null then
    raise exception 'That card is in outlet stock, not with a rep' using errcode = '22023';
  end if;

  v_stored := coalesce(nullif(btrim(coalesce(p_note, '')), ''),
                       nullif(btrim(coalesce(p_reason, '')), ''));

  if p_status = 'returned' then
    -- Return = reverse of assign. Only an unscanned card can be returned.
    if unit.status <> 'issued' then
      raise exception 'Only an unscanned card can be returned (this one is %). Report it as damaged instead.',
        unit.status using errcode = '22023';
    end if;
    v_to := 'returned'::public.stock_status;

    insert into public.stock_movements (
      unit_id, iccid, imsi, from_status, to_status, from_user_id,
      from_outlet_id, to_outlet_id, actor_id, actor_name, reason
    ) values (
      unit.id, unit.iccid, unit.imsi, unit.status, v_to,
      unit.holder_user_id, unit.holder_outlet_id, unit.holder_outlet_id,
      me.id, coalesce(me.full_name, me.username),
      coalesce(v_stored, 'Returned')
    );

    -- straight back to the outlet stock: available to assign again
    update public.stock_units set
      status = 'issued',
      holder_user_id = null,
      scan_id = null, scanned_by = null, scanned_at = null
    where id = unit.id;

    return jsonb_build_object('ok', true, 'status', 'in the outlet stock');
  end if;

  -- damaged: unscanned or scanned (24-hour limit for a scanned card)
  if unit.status not in ('issued', 'registered') then
    raise exception 'That card is already %', unit.status using errcode = '22023';
  end if;
  if unit.status = 'registered' then
    if unit.scan_id is not null then
      select created_at into scan_time from public.scans where id = unit.scan_id;
    end if;
    scan_time := coalesce(scan_time, unit.scanned_at);
    if scan_time is not null and now() - scan_time >= interval '24 hours' then
      raise exception 'A scanned card can only be reported damaged within 24 hours'
        using errcode = '22023';
    end if;
  end if;
  v_to := 'damaged'::public.stock_status;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status, from_user_id,
    from_outlet_id, to_outlet_id, actor_id, actor_name, reason
  ) values (
    unit.id, unit.iccid, unit.imsi, unit.status, v_to,
    unit.holder_user_id, unit.holder_outlet_id, unit.holder_outlet_id,
    me.id, coalesce(me.full_name, me.username),
    coalesce(v_stored, 'Damaged')
  );

  -- keeps scan_id (the old record shows "damaged"); outlet kept for a later fix
  update public.stock_units set
    status = 'damaged',
    holder_user_id = null
  where id = unit.id;

  return jsonb_build_object('ok', true, 'status', 'damaged');
end;
$$;

grant execute on function public.report_card(text, text, text, text) to authenticated;

drop function if exists public.report_cards(text[], text, text);
drop function if exists public.report_cards(text[], text, text, text);

create or replace function public.report_cards(
  p_identifiers text[],
  p_status text,
  p_reason text default null,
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

-- --------------------------------------------------------------- resolve -----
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
  me    public.users;
  unit  public.stock_units;
  reg   uuid;
  v_to  public.stock_status;
begin
  select * into me from public.users
   where auth_user_id = auth.uid() and active limit 1;
  if me.id is null or me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot resolve damaged cards' using errcode = '42501';
  end if;
  if p_outcome not in ('fixed', 'unfixable') then
    raise exception 'Outcome must be fixed or unfixable' using errcode = '22023';
  end if;

  select * into unit from public.stock_units
   where iccid = btrim(p_identifier) or imsi = btrim(p_identifier)
   limit 1
   for update;
  if unit.id is null or unit.status <> 'damaged' then
    raise exception 'That card is not in the damaged list' using errcode = '22023';
  end if;

  reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));
  if me.role = 'team_leader' and unit.holder_outlet_id is distinct from me.outlet_id then
    raise exception 'That damaged card is outside your outlet' using errcode = '42501';
  end if;
  if me.role = 'supervisor' and unit.region_id is distinct from reg then
    raise exception 'That damaged card is outside your region' using errcode = '42501';
  end if;

  if p_outcome = 'unfixable' then
    -- stays in the damaged list
    update public.stock_movements
       set reason = coalesce(nullif(btrim(p_reason), ''), reason)
     where id = (select id from public.stock_movements
                  where unit_id = unit.id and to_status = 'damaged'
                  order by created_at desc limit 1);
    return jsonb_build_object('ok', true, 'status', 'damaged');
  end if;

  if unit.holder_outlet_id is null then
    raise exception 'That damaged card has no original outlet' using errcode = '22023';
  end if;
  v_to := 'issued'::public.stock_status;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status, from_outlet_id,
    to_outlet_id, actor_id, actor_name, reason
  ) values (
    unit.id, unit.iccid, unit.imsi, 'damaged'::public.stock_status, v_to,
    unit.holder_outlet_id, unit.holder_outlet_id, me.id,
    coalesce(me.full_name, me.username),
    coalesce(nullif(btrim(p_reason), ''), 'Fixed')
  );

  update public.stock_units set
    status = v_to,
    holder_user_id = null,
    scan_id = null, scanned_by = null, scanned_at = null
  where id = unit.id;

  return jsonb_build_object('ok', true, 'status', 'fixed');
end;
$$;

grant execute on function public.resolve_return(text, text, text) to authenticated;

-- -------------------------------------------- Returns: info log only --------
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
  actor_name text,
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
  with ret as (
    select distinct on (x.unit_id) x.unit_id, x.from_user_id, x.actor_id,
           x.actor_name, x.reason, x.created_at
      from public.stock_movements x
     where x.to_status = 'returned'
     order by x.unit_id, x.created_at desc, x.id desc
  )
  select s.id, s.iccid, s.imsi, s.holder_outlet_id, o.name, s.region_id,
         rt.from_user_id,
         coalesce(u.full_name, u.username),
         coalesce(rt.actor_name, au.full_name, au.username),
         s.scan_id,
         (s.scan_id is not null or s.scanned_at is not null),
         rt.reason,
         rt.created_at
    from ret rt
    join public.stock_units s on s.id = rt.unit_id
    left join public.outlets o on o.id = s.holder_outlet_id
    left join public.users u on u.id = rt.from_user_id
    left join public.users au on au.id = rt.actor_id
   where me.role = 'admin'
      or (me.role = 'team_leader' and s.holder_outlet_id = me.outlet_id)
      or (me.role = 'supervisor' and s.region_id = my_reg)
      or (me.role = 'sales_rep' and rt.from_user_id = me.id)
   order by rt.created_at desc
   limit greatest(least(p_limit, 500), 1);
end;
$$;

grant execute on function public.returned_cards(integer) to authenticated;

-- -------------------------------------------- Damaged: current list ---------
drop function if exists public.damaged_cards(integer);

create or replace function public.damaged_cards(p_limit integer default 500)
returns table (
  unit_id uuid,
  iccid text,
  imsi text,
  outlet_id uuid,
  outlet_name text,
  rep_name text,
  actor_name text,
  scanned boolean,
  reason text,
  damaged_at timestamptz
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
  with dmg as (
    select distinct on (x.unit_id) x.unit_id, x.from_user_id, x.actor_name,
           x.reason, x.created_at
      from public.stock_movements x
     where x.to_status = 'damaged'
       and x.from_user_id is not null
     order by x.unit_id, x.created_at desc, x.id desc
  )
  select s.id, s.iccid, s.imsi, s.holder_outlet_id, o.name,
         coalesce(u.full_name, u.username),
         dg.actor_name,
         (s.scan_id is not null),
         dg.reason,
         dg.created_at
    from dmg dg
    join public.stock_units s on s.id = dg.unit_id
    left join public.outlets o on o.id = s.holder_outlet_id
    left join public.users u on u.id = dg.from_user_id
   where s.status = 'damaged'
     and me.role in ('admin', 'team_leader', 'supervisor')
     and (
       me.role = 'admin'
       or (me.role = 'team_leader' and s.holder_outlet_id = me.outlet_id)
       or (me.role = 'supervisor' and s.region_id = my_reg)
     )
   order by dg.created_at desc
   limit greatest(least(p_limit, 500), 1);
end;
$$;

grant execute on function public.damaged_cards(integer) to authenticated;

do $$
begin
  raise notice 'v102 OK: return is instant; damaged waits for fix; logs kept.';
end $$;
