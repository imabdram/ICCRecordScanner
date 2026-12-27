-- =============================================================================
-- v111: Counter Managers can read the team of another outlet in their region
--
-- v101's v_rep_stock_stats is security_invoker, so a team_leader can only read his
-- own outlet's people (users RLS). The Inventory people table can now pick another
-- outlet; this one read-only RPC returns that outlet's per-person stock summary.
--
-- Allowed:  counter manager -> any outlet in his region (own outlet is the default)
--           supervisor      -> any outlet in his region
--           admin           -> any outlet
-- Rows: the same active sales_rep + team_leader people counted in v_rep_stock_stats
-- for that outlet, plus the users.phone column. No write access is added.
--
-- Run after v110. Safe to re-run.
-- =============================================================================

create or replace function public.outlet_team_stats(p_outlet uuid default null)
returns jsonb
language plpgsql
security definer
stable
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  my_reg  uuid;
  v_outlet uuid := coalesce(p_outlet, me.outlet_id);
  out_json jsonb;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('team_leader', 'supervisor', 'admin') then
    raise exception 'Only a Counter Manager, supervisor or admin can view an outlet team'
      using errcode = '42501';
  end if;

  v_outlet := coalesce(p_outlet, me.outlet_id);
  if v_outlet is null then
    raise exception 'Choose an outlet' using errcode = '22023';
  end if;

  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  if me.role in ('team_leader', 'supervisor')
     and not exists (select 1 from public.outlets o where o.id = v_outlet and o.region_id = my_reg) then
    raise exception 'That outlet is outside your region' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.full_name), '[]'::jsonb)
    into out_json
    from (
      select v.user_id,
             v.full_name,
             v.username,
             u.phone,
             v.role::text as role,
             v.active,
             o.id          as outlet_id,
             o.name        as outlet_name,
             r.name        as region_name,
             v.given,
             v.held,
             v.remaining,
             v.registered,
             v.damaged,
             v.returned,
             v.last_issue
        from public.v_rep_stock_stats v
        join public.users u on u.id = v.user_id
        left join public.outlets o on o.id = u.outlet_id
        left join public.regions r on r.id = u.region_id
       where u.outlet_id = v_outlet
         and u.active
    ) x;

  return out_json;
end;
$$;

grant execute on function public.outlet_team_stats(uuid) to authenticated;

do $$
begin
  raise notice 'v111 OK: outlet_team_stats returns another outlet''s team for a Counter Manager in the same region.';
end $$;
