-- =============================================================================
-- v70: say which outlet a card belongs to
--
-- A supervisor's pool spans many outlets, so "which shop is this card at" is part
-- of the decision. Both list functions now carry the outlet name.
--
-- Run after v69. Safe to re-run.
-- =============================================================================

drop function if exists public.available_stock(text, integer, integer);

create or replace function public.available_stock(
  p_term text default null,
  p_limit integer default 50,
  p_offset integer default 0
)
returns table (
  iccid text,
  imsi text,
  holder_name text,
  outlet_name text,
  total bigint
)
language plpgsql
security definer
set search_path = public, pg_temp
stable
as $$
declare
  me public.users;
  q  text := nullif(regexp_replace(coalesce(p_term, ''), '\D', '', 'g'), '');
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  return query
  with allowed as (
    select s.iccid, s.imsi, s.holder_user_id, s.holder_outlet_id
      from public.stock_units s
     where s.status in ('issued', 'in_stock')
       and public.can_manage_unit(s, me)
       and not exists (
         select 1 from public.users h
          where h.id = s.holder_user_id and h.role = 'sales_rep'
       )
       and (q is null or s.iccid like '%' || q || '%' or s.imsi like '%' || q || '%')
  )
  select a.iccid,
         a.imsi,
         coalesce(u.full_name, u.username) as holder_name,
         coalesce(o.name, 'Warehouse · no outlet') as outlet_name,
         count(*) over () as total
    from allowed a
    left join public.users u on u.id = a.holder_user_id
    left join public.outlets o on o.id = a.holder_outlet_id
   order by (a.holder_user_id = me.id) desc, o.name nulls last, a.iccid
   limit greatest(least(p_limit, 200), 1)
  offset greatest(p_offset, 0);
end;
$$;

grant execute on function public.available_stock(text, integer, integer) to authenticated;

-- the pool tab gets the same column
drop function if exists public.outlet_stock_list(text, integer, integer);

create or replace function public.outlet_stock_list(
  p_term text default null,
  p_limit integer default 50,
  p_offset integer default 0
)
returns table (
  iccid text,
  imsi text,
  outlet_name text,
  batch_code text,
  created_at timestamptz,
  total bigint
)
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
    select s.iccid, s.imsi, s.holder_outlet_id, b.code as batch_code,
           s.updated_at as created_at
      from public.stock_units s
      left join public.stock_batches b on b.id = s.batch_id
     where s.holder_user_id is null
       and s.status = 'issued'
       and (scope is null or s.holder_outlet_id = any (scope))
       and (q is null or s.iccid like '%' || q || '%' or s.imsi like '%' || q || '%')
  )
  select p.iccid,
         p.imsi,
         coalesce(o.name, 'Warehouse · no outlet') as outlet_name,
         p.batch_code,
         p.created_at,
         count(*) over () as total
    from pool p
    left join public.outlets o on o.id = p.holder_outlet_id
   order by p.created_at desc nulls last, p.iccid
   limit greatest(least(p_limit, 200), 1)
  offset greatest(p_offset, 0);
end;
$$;

grant execute on function public.outlet_stock_list(text, integer, integer) to authenticated;

do $$
begin
  raise notice 'v70 OK: cards carry their outlet.';
end $$;
