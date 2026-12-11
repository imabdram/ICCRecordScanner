-- =============================================================================
-- v72: a returned card goes back into the outlet pool
--
-- Before this, returning did two different wrong things:
--   * the app (report_card 'returned')  -> status = 'returned', holder cleared, so
--     the card left inventory and could never be assigned again
--   * the website (return_stock)        -> the card became the leader's personally
--     instead of returning to the outlet
--
-- Now an unscanned card that comes back is in the outlet pool: status = issued,
-- no holder, the rep's outlet kept, ready to be assigned again.
-- A card already scanned keeps the old behaviour (it cannot be reissued).
-- Damaged is unchanged: it leaves circulation.
--
-- Run after v71. Safe to re-run.
-- =============================================================================

-- ------------------------------------------------------- the app's report ----
create or replace function public.report_card(
  p_identifier text,
  p_status text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me   public.users;
  unit public.stock_units;
  rep  public.users;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if p_status not in ('damaged', 'returned') then
    raise exception 'Status must be damaged or returned' using errcode = '22023';
  end if;
  if p_reason is null or btrim(p_reason) = '' then
    raise exception 'A reason is required' using errcode = '22023';
  end if;

  select * into unit from public.stock_units
   where iccid = p_identifier or imsi = p_identifier
   limit 1;

  if unit.id is null then
    raise exception 'That card is not in inventory' using errcode = '22023';
  end if;
  if unit.holder_user_id is distinct from me.id then
    raise exception 'That card is not yours' using errcode = '42501';
  end if;
  if unit.status <> 'issued' then
    raise exception 'That card is already %', unit.status using errcode = '22023';
  end if;

  if p_status = 'returned' then
    -- back to the outlet it came from, so a leader can hand it out again
    update public.stock_units
       set status = 'issued',
           holder_user_id = null,
           holder_outlet_id = coalesce(holder_outlet_id, me.outlet_id),
           region_id = coalesce(region_id, me.region_id),
           scan_id = null,
           scanned_by = null,
           scanned_at = null
     where id = unit.id;

    return jsonb_build_object('ok', true, 'status', 'in the pool');
  end if;

  update public.stock_units
     set status = 'damaged',
         holder_user_id = null,
         holder_outlet_id = null
   where id = unit.id;

  return jsonb_build_object('ok', true, 'status', p_status);
end;
$$;

grant execute on function public.report_card(text, text, text) to authenticated;

-- --------------------------------------------------- a leader taking back ----
create or replace function public.return_stock(
  p_from_user uuid,
  p_identifiers text[],
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me        public.users;
  from_user public.users;
  v_id      text;
  unit      public.stock_units;
  moved     integer := 0;
  missing   text[] := '{}';
  not_yours text[] := '{}';
  scanned   text[] := '{}';
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot take cards back' using errcode = '42501';
  end if;

  select * into from_user from public.users where id = p_from_user;

  foreach v_id in array coalesce(p_identifiers, array[]::text[]) loop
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
    if unit.holder_user_id is distinct from p_from_user then
      not_yours := not_yours || v_id;
      continue;
    end if;
    if unit.status <> 'issued' then
      scanned := scanned || v_id;
      continue;
    end if;

    -- into the pool, not into the leader's pocket
    update public.stock_units
       set holder_user_id = null,
           holder_outlet_id = coalesce(unit.holder_outlet_id, from_user.outlet_id, me.outlet_id),
           region_id = coalesce(unit.region_id, from_user.region_id, me.region_id)
     where id = unit.id;

    moved := moved + 1;
  end loop;

  return jsonb_build_object(
    'returned', moved,
    'missing', to_jsonb(missing),
    'not_yours', to_jsonb(not_yours),
    'already_scanned', to_jsonb(scanned)
  );
end;
$$;

grant execute on function public.return_stock(uuid, text[], text) to authenticated;

drop function if exists public.return_all_from(uuid, text);

create or replace function public.return_all_from(p_from_user uuid, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  from_user public.users;
  made    integer;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot take cards back' using errcode = '42501';
  end if;

  select * into from_user from public.users where id = p_from_user;

  -- every unscanned card he still holds goes straight into the pool
  update public.stock_units
     set holder_user_id = null,
         holder_outlet_id = coalesce(holder_outlet_id, from_user.outlet_id, me.outlet_id),
         region_id = coalesce(region_id, from_user.region_id, me.region_id)
   where holder_user_id = p_from_user
     and status = 'issued';

  get diagnostics made = row_count;

  return jsonb_build_object(
    'returned', made,
    'missing', '[]'::jsonb,
    'not_yours', '[]'::jsonb,
    'already_scanned', '[]'::jsonb
  );
end;
$$;

grant execute on function public.return_all_from(uuid, text) to authenticated;

do $$
begin
  raise notice 'v72 OK: a returned card is back in the outlet pool.';
end $$;
