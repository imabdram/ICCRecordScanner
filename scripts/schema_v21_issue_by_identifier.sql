-- =============================================================================
-- v21: issue specific cards by ICCID (or IMSI)
--
-- The count-based issue_stock() picks cards for you. This one takes the exact
-- identifiers typed on the website, verifies each is held by the caller, and
-- reports any that were not found or not theirs.
--
-- Run after v20. Safe to re-run.
-- =============================================================================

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

    -- Cards you already registered, or that someone else holds, are not yours
    -- to hand on.
    if unit.status <> 'issued'
       or (me.role <> 'admin' and unit.holder_user_id is distinct from me.id) then
      wrong := wrong || v_id;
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
    'not_yours', to_jsonb(wrong)
  );
end;
$$;

grant execute on function public.issue_stock_by_identifier(uuid, text[], text) to authenticated;

do $$
begin
  if to_regprocedure('public.issue_stock_by_identifier(uuid,text[],text)') is null then
    raise exception 'v21 incomplete: issue_stock_by_identifier() missing';
  end if;
  raise notice 'v21 OK: issue by ICCID/IMSI.';
end $$;
