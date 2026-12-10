-- =============================================================================
-- v46: a rep can read his own team leader's name
--
-- v_my_profile joins users to get team_leader_name, but the users policy lets a
-- sales rep read only his own row, so the join produced NULL and the app (and the
-- drawer) showed no team leader at all.
--
-- The helper is security definer so the policy does not recurse into itself.
--
-- Run after v45. Safe to re-run.
-- =============================================================================

create or replace function public.my_team_leader_id()
returns uuid
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select team_leader_id
    from public.users
   where auth_user_id = auth.uid()
   limit 1;
$$;

grant execute on function public.my_team_leader_id() to authenticated;

drop policy if exists users_read_own_leader on public.users;
create policy users_read_own_leader on public.users
  for select to authenticated using (
    id = public.my_team_leader_id()
  );

do $$
begin
  raise notice 'v46 OK: a rep can read his team leader.';
end $$;
