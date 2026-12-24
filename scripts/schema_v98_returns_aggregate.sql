-- =============================================================================
-- v98: Returns reads the whole return, not just the last movement row
--
-- Every status change writes two movements: the function's own row (with the
-- reason and the actor) and the audit trigger's row (statuses only). The newest
-- row is often the trigger's, which carries no reason and no names — so the
-- Returns tab showed "—" for who, why and handled-by.
--
-- returned_cards() now aggregates the 'returned' movements of the card:
--   returned_at  newest
--   rep          first non-null from_user_id of a return, else the last assignee
--   actor        first non-null actor of a return, else the audit row's actor
--   reason       first non-null reason of a return
--
-- Run after v97. Safe to re-run.
-- =============================================================================

drop function if exists public.returned_cards(integer);

create or replace function public.returned_cards(p_limit integer default 500)
returns table (
  unit_id uuid,
  iccid text,
  imsi text,
  outlet_id uuid,
  outlet_name text,
  region_id uuid,
  rep_id uuid,
  rep_name text,
  actor_name text,
  scan_id uuid,
  scanned boolean,
  reason text,
  returned_at timestamptz
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me     public.users;
  my_reg uuid;
begin
  select * into me from public.users
   where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  return query
  with returns as (
    select x.unit_id,
           max(x.created_at) as returned_at,
           (array_agg(x.from_user_id order by x.created_at, x.id)
              filter (where x.from_user_id is not null))[1] as from_user_id,
           (array_agg(x.actor_id order by x.created_at, x.id)
              filter (where x.actor_id is not null))[1] as actor_id,
           (array_agg(x.actor_name order by x.created_at, x.id)
              filter (where nullif(btrim(x.actor_name), '') is not null))[1] as actor_name,
           (array_agg(x.reason order by x.created_at, x.id)
              filter (where nullif(btrim(x.reason), '') is not null))[1] as reason
      from public.stock_movements x
     where x.to_status = 'returned'
     group by x.unit_id
  ),
  last_holder as (
    select distinct on (x.unit_id) x.unit_id, x.to_user_id
      from public.stock_movements x
     where x.to_user_id is not null
       and x.to_status <> 'returned'
     order by x.unit_id, x.created_at desc
  )
  select s.id,
         s.iccid,
         s.imsi,
         s.holder_outlet_id,
         o.name,
         s.region_id,
         coalesce(rt.from_user_id, lh.to_user_id),
         coalesce(u.full_name, u.username, hu.full_name, hu.username),
         coalesce(rt.actor_name, au.full_name, au.username),
         s.scan_id,
         (s.scan_id is not null or s.scanned_at is not null),
         rt.reason,
         rt.returned_at
    from public.stock_units s
    left join public.outlets o on o.id = s.holder_outlet_id
    left join returns rt on rt.unit_id = s.id
    left join last_holder lh on lh.unit_id = s.id
    left join public.users u on u.id = rt.from_user_id
    left join public.users hu on hu.id = lh.to_user_id
    left join public.users au on au.id = rt.actor_id
   where s.status = 'returned'
     and (
       me.role = 'admin'
       or (me.role = 'team_leader' and s.holder_outlet_id = me.outlet_id)
       or (me.role = 'supervisor' and s.region_id = my_reg)
       or (me.role = 'sales_rep' and coalesce(rt.from_user_id, lh.to_user_id) = me.id)
     )
   order by rt.returned_at desc nulls last, s.iccid
   limit greatest(least(p_limit, 500), 1);
end;
$$;

grant execute on function public.returned_cards(integer) to authenticated;

do $$
begin
  raise notice 'v98 OK: Returns read who, why and when across all return movements.';
end $$;
