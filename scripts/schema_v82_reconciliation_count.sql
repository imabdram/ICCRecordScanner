-- =============================================================================
-- v82: how many scans are waiting in Reconciliation
--
-- A leader should know there is something to resolve without opening the tab.
-- Scoped the way the item is: his reps (team leader) or his region (supervisor).
--
-- Run after v81. Safe to re-run.
-- =============================================================================

create or replace function public.reconciliation_count()
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
stable
as $$
declare
  me     public.users;
  my_reg uuid;
  n      integer;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  select count(*) into n
    from public.v_stock_unassigned v
    join public.users r on r.id = v.sales_rep_id
   where me.role = 'supervisor'
      or (me.role = 'team_leader' and r.team_leader_id = me.id)
      or me.role not in ('team_leader', 'supervisor');

  -- supervisors only count their own region
  if me.role = 'supervisor' then
    select count(*) into n
      from public.v_stock_unassigned v
      join public.users r on r.id = v.sales_rep_id
     where coalesce(r.region_id,
                    (select o.region_id from public.outlets o where o.id = r.outlet_id)) = my_reg;
  end if;

  return n;
end;
$$;

grant execute on function public.reconciliation_count() to authenticated;

do $$
begin
  raise notice 'v82 OK: the count of scans waiting in Reconciliation.';
end $$;
