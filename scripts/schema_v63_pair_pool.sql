  -- =============================================================================
  -- v63: pairing works for outlet-pool cards
  --
  -- v60 made a load create cards with no holder (owned by the outlet). pair_stock_units
  -- still required "the card is yours", so an IMSI batch loaded by a team leader could
  -- never receive its ICCID — the cards stayed IMSI-only, which is why the Assign
  -- picker showed no ICCID.
  --
  -- A card is now pair-able when it is yours, in your outlet's pool, or you are an
  -- admin.
  --
  -- Run after v62. Safe to re-run.
  -- =============================================================================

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
        or v_imsi !~ '^[0-9]{10,17}$' or v_iccid !~ '^[0-9]{18,22}$' then
        invalid := invalid || coalesce(v_imsi, v_iccid, '?');
        continue;
      end if;

      select * into unit from public.stock_units where imsi = v_imsi for update;
      if unit.id is null then
        missing := missing || v_imsi;
        continue;
      end if;

      -- allowed: mine, my outlet's pool, or an admin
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

  do $$
  begin
    raise notice 'v63 OK: pool cards can receive their ICCID.';
  end $$;
