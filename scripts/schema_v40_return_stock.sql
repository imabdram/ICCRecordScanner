-- =============================================================================
-- v40: return cards to the team leader, and leave a trail
--
-- A card handed to the wrong rep (or not needed) could only be written off, which
-- loses it. return_stock() moves unscanned cards back to the caller and records the
-- movement, so both histories explain it.
--
-- Run after v39. Safe to re-run.
-- =============================================================================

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

    -- only cards this rep still holds, and only before they are scanned
    if me.role <> 'admin'
       and unit.holder_user_id is distinct from p_from_user then
      not_yours := not_yours || v_id;
      continue;
    end if;
    if unit.status <> 'issued' then
      scanned := scanned || v_id;
      continue;
    end if;

    update public.stock_units
       set holder_user_id = me.id,
           holder_outlet_id = me.outlet_id,
           region_id = me.region_id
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

-- Take every unscanned card back from one rep in a single call.
create or replace function public.return_all_from(p_from_user uuid, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me  public.users;
  ids text[];
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot take cards back' using errcode = '42501';
  end if;

  -- every card the rep holds, so return_stock() can report the scanned ones
  select array_agg(coalesce(iccid, imsi))
    into ids
    from public.stock_units
   where holder_user_id = p_from_user;

  if ids is null then
    return jsonb_build_object('returned', 0, 'missing', '[]'::jsonb,
                              'not_yours', '[]'::jsonb, 'already_scanned', '[]'::jsonb);
  end if;

  return public.return_stock(p_from_user, ids, p_reason);
end;
$$;

grant execute on function public.return_all_from(uuid, text) to authenticated;

do $$
begin
  if to_regprocedure('public.return_stock(uuid,text[],text)') is null then
    raise exception 'v40 incomplete: return_stock() missing';
  end if;
  raise notice 'v40 OK: cards can be returned to the leader.';
end $$;
