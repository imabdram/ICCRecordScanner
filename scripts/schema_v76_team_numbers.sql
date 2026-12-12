-- =============================================================================
-- v76: the outlet's two numbers in one call
--
-- my_outlet_pool() returned only the pool. The app's team box needs the pair a
-- leader actually tracks: cards in the outlet pool, and cards out with reps.
--
--   cards          - status issued, no holder, tagged to my outlet (or region)
--   issued_to_reps - cards a sales rep holds, in my team (leader) or region
--                    (supervisor), or everywhere (admin)
--
-- Run after v75. Safe to re-run.
-- =============================================================================

create or replace function public.my_outlet_pool()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me     public.users;
  my_reg uuid;
  pool   integer;
  with_reps integer;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  my_reg := coalesce(
    me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id)
  );

  select count(*) into pool
    from public.stock_units s
   where s.holder_user_id is null
     and s.status = 'issued'
     and (
       (me.role = 'team_leader' and s.holder_outlet_id = me.outlet_id)
       or (me.role = 'supervisor'
           and s.holder_outlet_id in (select id from public.outlets where region_id = my_reg))
       or me.role = 'admin'
     );

  select count(*) into with_reps
    from public.stock_units s
    join public.users h on h.id = s.holder_user_id
   where h.role = 'sales_rep'
     and s.status in ('issued', 'registered')
     and (
       me.role = 'admin'
       or (me.role = 'team_leader' and h.team_leader_id = me.id)
       or (me.role = 'supervisor'
           and coalesce(h.region_id,
                        (select o.region_id from public.outlets o where o.id = h.outlet_id)) = my_reg)
     );

  return jsonb_build_object('cards', pool, 'issued_to_reps', with_reps);
end;
$$;

grant execute on function public.my_outlet_pool() to authenticated;

do $$
begin
  raise notice 'v76 OK: the outlet pool and what the reps hold.';
end $$;
