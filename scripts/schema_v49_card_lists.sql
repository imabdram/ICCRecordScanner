-- =============================================================================
-- v49: the three card lists the app needs
--
-- 1. damaged  — cards assigned to me, scanned or not
-- 2. returned — cards assigned to me that are not scanned yet
-- 3. approvals — cards I scanned that are not assigned to me (yet)
--
-- RLS hides other reps' rows, so these are security-definer functions returning
-- only the caller's own lists.
--
-- Run after v48. Safe to re-run.
-- =============================================================================

create or replace function public.my_damage_cards()
returns table (iccid text, imsi text, status text)
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select s.iccid, s.imsi, s.status::text
    from public.stock_units s
   where s.holder_user_id = (select id from public.current_app_user())
     and s.status in ('issued', 'registered')
   order by s.iccid
   limit 500;
$$;

grant execute on function public.my_damage_cards() to authenticated;

create or replace function public.my_return_cards()
returns table (iccid text, imsi text, status text)
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select s.iccid, s.imsi, s.status::text
    from public.stock_units s
   where s.holder_user_id = (select id from public.current_app_user())
     and s.status = 'issued'
   order by s.iccid
   limit 500;
$$;

grant execute on function public.my_return_cards() to authenticated;

-- Cards I scanned that do not belong to me: nobody's, or someone else's.
create or replace function public.my_scanned_unassigned()
returns table (iccid text, imsi text, status text, holder_name text)
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select su.iccid, su.imsi, su.status::text,
         coalesce(u.full_name, u.username)
    from public.scans sc
    join public.stock_units su on su.iccid = sc.iccid
    left join public.users u on u.id = su.holder_user_id
   where sc.sales_rep_id = (select id from public.current_app_user())
     and (su.holder_user_id is null
          or su.holder_user_id <> (select id from public.current_app_user()))
   order by sc.created_at desc
   limit 500;
$$;

grant execute on function public.my_scanned_unassigned() to authenticated;

do $$
begin
  if to_regprocedure('public.my_damage_cards()') is null then
    raise exception 'v49 incomplete: my_damage_cards() missing';
  end if;
  raise notice 'v49 OK: damage, return and unassigned-scan lists available.';
end $$;
