-- =============================================================================
-- v83: two things the app needs from the leader's side
--
-- 1. leader_add_to_stock(ids)  a leader holding cards that inventory has never seen
--    can add them to his outlet stock by scanning them (one call for many).
-- 2. last_issue_cards()        the cards of the most recent assignment, for the
--    "Last issue" tile to open a list.
--
-- Run after v82. Safe to re-run.
-- =============================================================================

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
  len     integer;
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

    if v_id !~ '^[0-9]+$' then
      bad := bad || v_id;
      continue;
    end if;
    len := length(v_id);
    if len < 19 or len > 22 then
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

create or replace function public.last_issue_cards()
returns table (iccid text, imsi text, status text, assigned_at timestamptz)
language plpgsql
security definer
set search_path = public, pg_temp
stable
as $$
declare
  me       public.users;
  qty      integer;
  at       timestamptz;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  select i.quantity, i.created_at into qty, at
    from public.stock_issues i
   where i.to_user = me.id
   order by i.created_at desc
   limit 1;

  if at is null then
    return;
  end if;

  -- the cards that arrived in that window and are still his
  return query
  select s.iccid, s.imsi, s.status::text, m.created_at
    from public.stock_units s
    join lateral (
      select m2.created_at
        from public.stock_movements m2
       where m2.unit_id = s.id
         and m2.to_user_id = me.id
       order by m2.created_at desc
       limit 1
    ) m on true
   where s.holder_user_id = me.id
     and m.created_at between at - interval '10 minutes' and at + interval '10 minutes'
   order by s.iccid
   limit greatest(qty, 1);
end;
$$;

grant execute on function public.last_issue_cards() to authenticated;

-- the reps a leader may give cards to
create or replace function public.my_team_reps()
returns table (user_id uuid, full_name text, username text)
language plpgsql
security definer
set search_path = public, pg_temp
stable
as $$
declare
  me public.users;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  return query
  select u.id, u.full_name, u.username
    from public.users u
   where u.active
     and u.role = 'sales_rep'
     and (me.role = 'supervisor' or u.team_leader_id = me.id)
   order by u.full_name nulls last, u.username;
end;
$$;

grant execute on function public.my_team_reps() to authenticated;

do $$
begin
  raise notice 'v83 OK: a leader can add scanned stock; last issue has a list.';
end $$;
