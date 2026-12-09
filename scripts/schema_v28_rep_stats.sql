-- =============================================================================
-- v28: per-rep stock statistics and history
--
-- The Assign screen needs, per rep: given, remaining, scanned, damaged, returned,
-- and the history behind those numbers. Damaged/returned cards no longer have a
-- holder, so they are counted from the movement log.
--
-- Run after v27. Safe to re-run.
-- =============================================================================

drop view if exists public.v_rep_stock_stats;
create view public.v_rep_stock_stats
with (security_invoker = true)
as
select
  u.id                                    as user_id,
  u.full_name,
  u.username,
  o.name                                  as outlet_name,
  r.name                                  as region_name,
  u.team_leader_id,
  -- held = everything that left the leader's hands for this rep
  (select count(*) from public.stock_units s where s.holder_user_id = u.id)          as held,
  (select count(*) from public.stock_units s
    where s.holder_user_id = u.id and s.status = 'issued')                            as remaining,
  (select count(*) from public.stock_units s
    where s.holder_user_id = u.id and s.status = 'registered')                        as registered,
  (select count(distinct m.unit_id) from public.stock_movements m
    where m.from_user_id = u.id and m.to_status = 'damaged')                          as damaged,
  (select count(distinct m.unit_id) from public.stock_movements m
    where m.from_user_id = u.id and m.to_status = 'returned')                         as returned,
  -- Everything ever handed to this rep: still held, plus what was written off.
  (select count(*) from public.stock_units s where s.holder_user_id = u.id)
    + (select count(distinct m.unit_id) from public.stock_movements m
        where m.from_user_id = u.id and m.to_status = 'damaged')
    + (select count(distinct m.unit_id) from public.stock_movements m
        where m.from_user_id = u.id and m.to_status = 'returned')                       as given
from public.users u
left join public.outlets o on o.id = u.outlet_id
left join public.regions r on r.id = u.region_id
where u.role = 'sales_rep';

drop view if exists public.v_rep_stock_history;
create view public.v_rep_stock_history
with (security_invoker = true)
as
select
  m.id                     as movement_id,
  coalesce(m.iccid, u.iccid) as iccid,
  coalesce(m.imsi, u.imsi)   as imsi,
  m.from_user_id,
  m.to_user_id,
  -- the rep the movement is about, whichever side he is on
  coalesce(m.to_user_id, m.from_user_id) as rep_id,
  m.from_status,
  m.to_status,
  m.actor_name,
  m.reason,
  m.created_at
from public.stock_movements m
join public.stock_units u on u.id = m.unit_id
where m.to_user_id is not null or m.from_user_id is not null;

grant select on public.v_rep_stock_stats, public.v_rep_stock_history to authenticated;
revoke all on public.v_rep_stock_stats, public.v_rep_stock_history from anon;

do $$
begin
  if to_regclass('public.v_rep_stock_stats') is null then
    raise exception 'v28 incomplete: v_rep_stock_stats missing';
  end if;
  if to_regclass('public.v_rep_stock_history') is null then
    raise exception 'v28 incomplete: v_rep_stock_history missing';
  end if;
  raise notice 'v28 OK: per-rep stock statistics and history.';
end $$;
