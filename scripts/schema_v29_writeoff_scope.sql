-- =============================================================================
-- v29: a team leader may write off a card held by his own rep
--
-- v25 only allowed the holder (or an admin). In practice a leader collects the
-- damaged card from the rep, so he must be able to record it.
--
-- Run after v28. Safe to re-run.
-- =============================================================================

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
  holder    public.users;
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

    if me.role <> 'admin' then
      select * into holder from public.users where id = unit.holder_user_id;
      -- your own card, or a card held by a rep who reports to you
      if unit.holder_user_id is distinct from me.id
         and holder.team_leader_id is distinct from me.id then
        not_yours := not_yours || v_id;
        continue;
      end if;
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

do $$
begin
  raise notice 'v29 OK: a leader can write off his reps'' cards.';
end $$;
