-- =============================================================================
-- v97: who returned the card — the rep, and the person who pressed the button
--
-- returned_cards() took the name from the 'returned' movement's from_user_id. When
-- a team leader returns a card that was already in the outlet stock (no holder),
-- or when that column is empty on an older movement, the Returns tab showed nobody.
--
-- Now:
--   rep_name    the rep the card was with: from the returned movement, else the
--               last movement that assigned it to somebody
--   actor_name  the person who actually recorded the return (leader or rep)
--
-- Run after v96. Safe to re-run.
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
  select s.id,
         s.iccid,
         s.imsi,
         s.holder_outlet_id,
         o.name,
         s.region_id,
         coalesce(m.from_user_id, r.user_id),
         coalesce(u.full_name, u.username, ru.full_name, ru.username),
         m.actor_name,
         s.scan_id,
         (s.scan_id is not null or s.scanned_at is not null),
         m.reason,
         m.created_at
    from public.stock_units s
    left join public.outlets o on o.id = s.holder_outlet_id
    left join lateral (
      select x.from_user_id, x.actor_name, x.reason, x.created_at
        from public.stock_movements x
       where x.unit_id = s.id and x.to_status = 'returned'
       order by x.created_at desc
       limit 1
    ) m on true
    -- fallback: the last person the card was assigned to
    left join lateral (
      select x.to_user_id as user_id
        from public.stock_movements x
       where x.unit_id = s.id
         and x.to_user_id is not null
         and x.to_status <> 'returned'
       order by x.created_at desc
       limit 1
    ) r on true
    left join public.users u on u.id = m.from_user_id
    left join public.users ru on ru.id = r.user_id
   where s.status = 'returned'
     and (
       me.role = 'admin'
       or (me.role = 'team_leader' and s.holder_outlet_id = me.outlet_id)
       or (me.role = 'supervisor' and s.region_id = my_reg)
       or (me.role = 'sales_rep' and coalesce(m.from_user_id, r.user_id) = me.id)
     )
   order by m.created_at desc nulls last, s.iccid
   limit greatest(least(p_limit, 500), 1);
end;
$$;

grant execute on function public.returned_cards(integer) to authenticated;

do $$
begin
  raise notice 'v97 OK: returned cards carry the rep and the person who returned them.';
end $$;
