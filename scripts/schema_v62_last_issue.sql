-- =============================================================================
-- v62: remember the size of the last issue
--
-- "In hand" duplicated Remaining and confused everyone. What you actually want to
-- see is the last assignment: how many cards he was given the last time.
--
-- stock_issues records one row per assign action; the view exposes the newest one
-- per person as last_issue. Historical assignments show NULL — that data was never
-- recorded and cannot be reconstructed.
--
-- Run after v61. Safe to re-run.
-- =============================================================================

create table if not exists public.stock_issues (
  id         bigserial primary key,
  to_user    uuid not null references public.users(id) on delete cascade,
  actor_id   uuid references public.users(id) on delete set null,
  quantity   integer not null,
  created_at timestamptz not null default now()
);

create index if not exists stock_issues_to_user_idx
  on public.stock_issues (to_user, created_at desc);

alter table public.stock_issues enable row level security;

drop policy if exists stock_issues_read on public.stock_issues;
create policy stock_issues_read on public.stock_issues
  for select to authenticated using (
    public.is_admin()
    or to_user = (select id from public.current_app_user())
    or (public.my_role() = 'team_leader'
        and to_user in (select id from public.users
                         where team_leader_id = (select id from public.current_app_user())))
  );

grant select on public.stock_issues to authenticated;

-- ------------------------------------------------------- record the action --
create or replace function public.issue_stock_by_identifier(
  p_to_user uuid,
  p_identifiers text[],
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me         public.users;
  target     public.users;
  target_out public.outlets;
  v_id       text;
  unit       public.stock_units;
  issued_n   integer := 0;
  missing    text[] := '{}';
  wrong      text[] := '{}';
  locked     text[] := '{}';
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot issue cards' using errcode = '42501';
  end if;
  if p_identifiers is null or array_length(p_identifiers, 1) is null then
    raise exception 'Give at least one card' using errcode = '22023';
  end if;

  select * into target from public.users where id = p_to_user and active;
  if target.id is null then
    raise exception 'That person does not exist or is disabled' using errcode = '22023';
  end if;
  select * into target_out from public.outlets where id = target.outlet_id;

  if me.role = 'supervisor' and target_out.region_id is distinct from me.region_id then
    raise exception 'That person is outside your region' using errcode = '42501';
  end if;
  if me.role = 'team_leader' and target.team_leader_id is distinct from me.id then
    raise exception 'You can only issue to sales reps in your own team' using errcode = '42501';
  end if;

  foreach v_id in array p_identifiers loop
    v_id := btrim(v_id);
    if v_id = '' then continue; end if;

    select * into unit from public.stock_units
     where iccid = v_id or imsi = v_id limit 1;

    if unit.id is null then
      missing := missing || v_id;
      continue;
    end if;
    if unit.status <> 'issued' then
      wrong := wrong || v_id;
      continue;
    end if;
    if not public.can_manage_unit(unit, me) then
      wrong := wrong || v_id;
      continue;
    end if;
    if exists (select 1 from public.users h
                where h.id = unit.holder_user_id and h.role = 'sales_rep')
       and me.role <> 'admin' then
      locked := locked || v_id;
      continue;
    end if;

    update public.stock_units
       set holder_user_id = target.id,
           holder_outlet_id = target.outlet_id,
           region_id = target_out.region_id
     where id = unit.id;

    issued_n := issued_n + 1;
  end loop;

  if issued_n > 0 then
    insert into public.stock_issues (to_user, actor_id, quantity)
    values (target.id, me.id, issued_n);
  end if;

  return jsonb_build_object(
    'issued', issued_n,
    'missing', to_jsonb(missing),
    'not_yours', to_jsonb(wrong),
    'locked', to_jsonb(locked)
  );
end;
$$;

grant execute on function public.issue_stock_by_identifier(uuid, text[], text) to authenticated;

create or replace function public.issue_stock(
  p_to_user uuid,
  p_quantity integer,
  p_reason text default null
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me         public.users;
  target     public.users;
  target_out public.outlets;
  picked     uuid[];
  n          integer;
begin
  if p_quantity is null or p_quantity <= 0 then
    raise exception 'Quantity must be at least 1' using errcode = '22023';
  end if;

  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot issue cards' using errcode = '42501';
  end if;

  select * into target from public.users where id = p_to_user and active;
  if target.id is null then
    raise exception 'That person does not exist or is disabled' using errcode = '22023';
  end if;
  select * into target_out from public.outlets where id = target.outlet_id;

  if me.role = 'team_leader' and target.team_leader_id is distinct from me.id then
    raise exception 'You can only issue to sales reps in your own team' using errcode = '42501';
  end if;

  select array_agg(id) into picked from (
    select s.id from public.stock_units s
     where s.status = 'issued'
       and public.can_manage_unit(s, me)
       and coalesce(s.holder_user_id, '00000000-0000-0000-0000-000000000000'::uuid)
           not in (select id from public.users where role = 'sales_rep')
     order by (s.holder_user_id = me.id) desc, s.iccid
     limit p_quantity
     for update
  ) x;

  n := coalesce(array_length(picked, 1), 0);
  if n = 0 then
    raise exception 'No cards available. Load a batch or ask a colleague in your outlet.'
      using errcode = '22023';
  end if;

  update public.stock_units
     set holder_user_id = target.id,
         holder_outlet_id = target.outlet_id,
         region_id = target_out.region_id,
         status = 'issued'
   where id = any (picked);

  insert into public.stock_issues (to_user, actor_id, quantity)
  values (target.id, me.id, n);

  return n;
end;
$$;

grant execute on function public.issue_stock(uuid, integer, text) to authenticated;

-- ------------------------------------------------------ the view gains it ---
drop view if exists public.v_rep_stock_stats;
create view public.v_rep_stock_stats
with (security_invoker = true)
as
with held as (
  select holder_user_id,
         count(*)                                     as held,
         count(*) filter (where status = 'issued')     as remaining,
         count(*) filter (where status = 'registered') as registered
    from public.stock_units
   where holder_user_id is not null
   group by holder_user_id
),
lost as (
  select from_user_id,
         count(distinct unit_id) filter (where to_status = 'damaged')  as damaged,
         count(distinct unit_id) filter (where to_status = 'returned') as returned
    from public.stock_movements
   where from_user_id is not null
   group by from_user_id
)
select
  u.id                                    as user_id,
  u.full_name,
  u.username,
  u.role::text                            as role,
  u.active,
  o.name                                  as outlet_name,
  r.name                                  as region_name,
  u.team_leader_id,
  coalesce(h.held, 0)                     as held,
  coalesce(h.remaining, 0)                as remaining,
  coalesce(h.registered, 0)               as registered,
  coalesce(l.damaged, 0)                  as damaged,
  coalesce(l.returned, 0)                 as returned,
  coalesce(h.held, 0) + coalesce(l.damaged, 0) + coalesce(l.returned, 0) as given,
  li.quantity                             as last_issue
from public.users u
left join held h on h.holder_user_id = u.id
left join lost l on l.from_user_id = u.id
left join lateral (
  select i.quantity
    from public.stock_issues i
   where i.to_user = u.id
   order by i.created_at desc
   limit 1
) li on true
left join public.outlets o on o.id = u.outlet_id
left join public.regions r on r.id = u.region_id
where u.role in ('sales_rep', 'team_leader')
  and u.active;

grant select on public.v_rep_stock_stats to authenticated;
revoke all on public.v_rep_stock_stats from anon;

do $$
begin
  if to_regclass('public.stock_issues') is null then
    raise exception 'v62 incomplete: stock_issues missing';
  end if;
  raise notice 'v62 OK: the last issue is recorded and exposed.';
end $$;
