-- =============================================================================
-- v68: a supervisor's region comes from his outlet when his row has none
--
-- can_manage_unit() compared the card's region with users.region_id. When that
-- column is empty (the outlet carries the region), every check failed and the
-- assignment came back as "not yours" instead of an error.
--
-- Both can_manage_unit() and outlet_stock_list() now resolve the region as
-- coalesce(users.region_id, outlets.region_id of his outlet).
--
-- Run after v67. Safe to re-run.
-- =============================================================================

-- 0. Fill the gap that caused it: a user with an outlet but no region of his own.
update public.users u
   set region_id = o.region_id
  from public.outlets o
 where o.id = u.outlet_id
   and u.region_id is null;
create or replace function public.my_region() returns uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    u.region_id,
    (select o.region_id from public.outlets o where o.id = u.outlet_id)
  )
    from public.users u
   where u.auth_user_id = auth.uid() and u.active
   limit 1;
$$;

grant execute on function public.my_region() to authenticated;

create or replace function public.can_manage_unit(p_unit public.stock_units, p_me public.users)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select
    p_me.role = 'admin'
    -- supervisor: anything in his region, taken from his row or his outlet
    or (
      p_me.role = 'supervisor'
      and (
        p_unit.region_id = coalesce(
          p_me.region_id,
          (select o.region_id from public.outlets o where o.id = p_me.outlet_id)
        )
        or p_unit.holder_outlet_id in (
          select o.id
            from public.outlets o
           where o.region_id = coalesce(
             p_me.region_id,
             (select o2.region_id from public.outlets o2 where o2.id = p_me.outlet_id)
           )
        )
      )
    )
    or p_unit.holder_user_id = p_me.id
    or (
      p_me.role = 'team_leader'
      and p_unit.holder_user_id is null
      and p_unit.holder_outlet_id = p_me.outlet_id
    )
    or (
      p_me.role = 'team_leader'
      and p_unit.holder_outlet_id = p_me.outlet_id
      and exists (select 1 from public.users h
                   where h.id = p_unit.holder_user_id and h.role = 'team_leader')
    )
    or (
      p_me.role = 'team_leader'
      and exists (select 1 from public.users h
                   where h.id = p_unit.holder_user_id and h.team_leader_id = p_me.id)
    );
$$;

grant execute on function public.can_manage_unit(public.stock_units, public.users) to authenticated;

create or replace function public.outlet_stock_list(
  p_term text default null,
  p_limit integer default 50,
  p_offset integer default 0
)
returns table (iccid text, imsi text, batch_code text, created_at timestamptz, total bigint)
language plpgsql
security definer
set search_path = public, pg_temp
stable
as $$
declare
  me     public.users;
  my_reg uuid;
  scope  uuid[];
  q      text := nullif(regexp_replace(coalesce(p_term, ''), '\D', '', 'g'), '');
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  my_reg := coalesce(
    me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id)
  );

  if me.role = 'admin' then
    scope := null;
  elsif me.role = 'supervisor' then
    scope := array(select id from public.outlets where region_id = my_reg);
  else
    scope := array[me.outlet_id];
  end if;

  return query
  with pool as (
    select s.iccid, s.imsi, b.code as batch_code, s.updated_at as created_at
      from public.stock_units s
      left join public.stock_batches b on b.id = s.batch_id
     where s.holder_user_id is null
       and s.status = 'issued'
       and (scope is null or s.holder_outlet_id = any (scope))
       and (q is null or s.iccid like '%' || q || '%' or s.imsi like '%' || q || '%')
  )
  select p.iccid,
         p.imsi,
         p.batch_code,
         p.created_at,
         count(*) over () as total
    from pool p
   order by p.created_at desc nulls last, p.iccid
   limit greatest(least(p_limit, 200), 1)
  offset greatest(p_offset, 0);
end;
$$;

grant execute on function public.outlet_stock_list(text, integer, integer) to authenticated;

do $$
begin
  raise notice 'v68 OK: a supervisor''s region falls back to his outlet.';
end $$;
