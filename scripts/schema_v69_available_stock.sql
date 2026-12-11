-- =============================================================================
-- v69: one call for "cards I may hand out"
--
-- The Assign picker asked for holder_user_id = me OR the pool of *my outlet*.
-- A supervisor's pool spans his region, and a leader's colleagues may sit in other
-- outlets of it, so the picker came back empty ("not holding any cards yet").
--
-- available_stock() returns what can_manage_unit() would accept, paged:
--   my own cards, my outlet's pool (leaders), my region's pool (supervisors),
--   pool cards held by leaders, and cards with my own reps.
--
-- Run after v68. Safe to re-run.
-- =============================================================================

create or replace function public.available_stock(
  p_term text default null,
  p_limit integer default 50,
  p_offset integer default 0
)
returns table (iccid text, imsi text, holder_name text, total bigint)
language plpgsql
security definer
set search_path = public, pg_temp
stable
as $$
declare
  me     public.users;
  my_reg uuid;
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

  return query
  with allowed as (
    select s.iccid, s.imsi, s.holder_user_id, s.status
      from public.stock_units s
     where s.status in ('issued', 'in_stock')
       and public.can_manage_unit(s, me)
       -- a card already with a rep is not available to hand out again
       and not exists (
         select 1 from public.users h
          where h.id = s.holder_user_id and h.role = 'sales_rep'
       )
       and (q is null or s.iccid like '%' || q || '%' or s.imsi like '%' || q || '%')
  )
  select a.iccid,
         a.imsi,
         coalesce(u.full_name, u.username) as holder_name,
         count(*) over () as total
    from allowed a
    left join public.users u on u.id = a.holder_user_id
   order by (a.holder_user_id = me.id) desc, a.iccid
   limit greatest(least(p_limit, 200), 1)
  offset greatest(p_offset, 0);
end;
$$;

grant execute on function public.available_stock(text, integer, integer) to authenticated;

do $$
begin
  raise notice 'v69 OK: the assign picker asks for what the caller may hand out.';
end $$;
