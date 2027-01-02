-- =============================================================================
-- v114: the list behind each of the five metric tiles (app)
--
-- Tapping Remain used to call my_return_cards(), which returned every card the
-- rep holds (issued + registered) — e.g. 78 ICCIDs for someone with Remain 1,
-- Scanned 70, Assigned 71. Same list appeared when returning a card.
--
-- stat_cards(p_kind) returns exactly the cards counted by v_rep_stock_stats /
-- scope_stock_stats for the caller's scope:
--   assigned  cards the scope's people hold now (issued + registered)
--   remain    issued cards they hold
--   scanned   registered cards they hold
--   returned  cards they returned to the office that are still in outlet stock
--   damaged   cards reported damaged by them that are still damaged (not fixed)
-- Scope: sales rep = self; team leader = himself + reps with team_leader_id = him;
-- supervisor = his region; admin = everyone.
--
-- Run after v113. Safe to re-run.
-- =============================================================================

drop function if exists public.stat_cards(text);

create or replace function public.stat_cards(p_kind text)
returns table (
  iccid text,
  imsi text,
  status text,
  holder_name text,
  outlet_name text,
  reason text,
  moved_at timestamptz
)
language plpgsql
security definer
set search_path = public, pg_temp
stable
as $$
declare
  me   public.users;
  my_reg uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if p_kind not in ('assigned', 'remain', 'scanned', 'returned', 'damaged') then
    raise exception 'Unknown list (use assigned, remain, scanned, returned or damaged)' using errcode = '22023';
  end if;
  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  if p_kind in ('assigned', 'remain', 'scanned') then
    return query
    with scope as (
      select u.id, u.full_name, u.username
        from public.users u
        left join public.outlets o on o.id = u.outlet_id
       where u.active
         and (
           (me.role = 'sales_rep' and u.id = me.id)
           or (me.role = 'team_leader' and (u.id = me.id or u.team_leader_id = me.id))
           or (me.role = 'supervisor' and (u.id = me.id or coalesce(u.region_id, o.region_id) = my_reg))
           or me.role = 'admin'
         )
    )
    select s.iccid, s.imsi, s.status::text,
           coalesce(sc.full_name, sc.username),
           o.name,
           null::text,
           s.updated_at
      from public.stock_units s
      join scope sc on sc.id = s.holder_user_id
      left join public.outlets o on o.id = s.holder_outlet_id
     where s.status in ('issued', 'registered')
       and (p_kind = 'assigned'
            or (p_kind = 'remain' and s.status = 'issued')
            or (p_kind = 'scanned' and s.status = 'registered'))
     order by s.iccid
     limit 1000;
    return;
  end if;

  if p_kind = 'returned' then
    return query
    with scope as (
      select u.id, u.full_name, u.username
        from public.users u
        left join public.outlets o on o.id = u.outlet_id
       where u.active
         and (
           (me.role = 'sales_rep' and u.id = me.id)
           or (me.role = 'team_leader' and (u.id = me.id or u.team_leader_id = me.id))
           or (me.role = 'supervisor' and (u.id = me.id or coalesce(u.region_id, o.region_id) = my_reg))
           or me.role = 'admin'
         )
    ),
    ret as (
      select distinct on (x.unit_id) x.unit_id, x.from_user_id, x.reason, x.created_at
        from public.stock_movements x
       where x.to_status = 'returned'
         and x.from_user_id is not null
         and x.reason is not null
       order by x.unit_id, x.created_at desc, x.id desc
    )
    select s.iccid, s.imsi, s.status::text,
           coalesce(sc.full_name, sc.username),
           o.name, rt.reason, rt.created_at
      from ret rt
      join scope sc on sc.id = rt.from_user_id
      join public.stock_units s on s.id = rt.unit_id
      left join public.outlets o on o.id = s.holder_outlet_id
     where s.status = 'issued' and s.holder_user_id is null
     order by rt.created_at desc
     limit 1000;
    return;
  end if;

  -- damaged now, attributed to the newest explicit damage reporter
  return query
  with scope as (
    select u.id, u.full_name, u.username
      from public.users u
      left join public.outlets o on o.id = u.outlet_id
     where u.active
       and (
         (me.role = 'sales_rep' and u.id = me.id)
         or (me.role = 'team_leader' and (u.id = me.id or u.team_leader_id = me.id))
         or (me.role = 'supervisor' and (u.id = me.id or coalesce(u.region_id, o.region_id) = my_reg))
         or me.role = 'admin'
       )
  ),
  dmg as (
    select distinct on (x.unit_id) x.unit_id, x.from_user_id, x.reason, x.created_at
      from public.stock_movements x
     where x.to_status = 'damaged'
       and x.from_user_id is not null
       and x.reason is not null
     order by x.unit_id, x.created_at desc, x.id desc
  )
  select s.iccid, s.imsi, s.status::text,
         coalesce(sc.full_name, sc.username),
         o.name, dg.reason, dg.created_at
    from dmg dg
    join scope sc on sc.id = dg.from_user_id
    join public.stock_units s on s.id = dg.unit_id
    left join public.outlets o on o.id = s.holder_outlet_id
   where s.status = 'damaged'
   order by dg.created_at desc
   limit 1000;
end;
$$;

grant execute on function public.stat_cards(text) to authenticated;

do $$
begin
  raise notice 'v114 OK: stat_cards gives the exact list behind each metric tile.';
end $$;
