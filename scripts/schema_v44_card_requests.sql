-- =============================================================================
-- v44: a rep asks for cards, his team leader answers
--
-- Two ways, as the field needs them:
--   wait  — "I need N cards", the leader assigns them from his stock
--   scan  — "I already have these ICCIDs, approve them for me"
--
-- Run after v43. Safe to re-run.
-- =============================================================================

create table if not exists public.card_requests (
  id            uuid primary key default gen_random_uuid(),
  requested_by  uuid not null references public.users(id) on delete cascade,
  outlet_id     uuid references public.outlets(id) on delete set null,
  kind          text not null check (kind in ('wait', 'scan')),
  quantity      integer not null default 1,
  identifiers   text[] not null default '{}',
  note          text,
  status        text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  reviewed_by   uuid references public.users(id) on delete set null,
  reviewed_at   timestamptz,
  reject_reason text,
  created_at    timestamptz not null default now()
);

alter table public.card_requests enable row level security;

drop policy if exists card_requests_read on public.card_requests;
create policy card_requests_read on public.card_requests
  for select to authenticated using (
    public.is_admin()
    or requested_by = (select id from public.current_app_user())
    or (public.my_role() = 'team_leader'
        and requested_by in (select id from public.users where team_leader_id = (select id from public.current_app_user())))
  );

grant select on public.card_requests to authenticated;

-- ------------------------------------------------------------------ ask ----
create or replace function public.request_cards(
  p_kind text,
  p_quantity integer,
  p_identifiers text[] default '{}',
  p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me public.users;
  id uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role <> 'sales_rep' then
    raise exception 'Only a sales rep asks for cards' using errcode = '42501';
  end if;
  if p_kind not in ('wait', 'scan') then
    raise exception 'Kind must be wait or scan' using errcode = '22023';
  end if;
  if p_kind = 'scan' and coalesce(array_length(p_identifiers, 1), 0) = 0 then
    raise exception 'Scan at least one card' using errcode = '22023';
  end if;

  insert into public.card_requests (requested_by, outlet_id, kind, quantity, identifiers, note)
  values (
    me.id,
    me.outlet_id,
    p_kind,
    greatest(coalesce(p_quantity, 1), 1),
    coalesce(p_identifiers, '{}'),
    p_note
  )
  returning id into id;

  return id;
end;
$$;

grant execute on function public.request_cards(text, integer, text[], text) to authenticated;

-- -------------------------------------------------------------- answer ----
create or replace function public.review_card_request(
  p_request uuid,
  p_approve boolean,
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  req     public.card_requests;
  requester public.users;
  v_id    text;
  moved   integer := 0;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'team_leader') then
    raise exception 'Your role cannot review requests' using errcode = '42501';
  end if;

  select * into req from public.card_requests where id = p_request for update;
  if req.id is null then
    raise exception 'That request does not exist' using errcode = '22023';
  end if;
  if req.status <> 'pending' then
    raise exception 'That request was already %', req.status using errcode = '22023';
  end if;
  if me.role = 'team_leader' and req.requested_by not in (
    select id from public.users where team_leader_id = me.id
  ) then
    raise exception 'That rep is not in your team' using errcode = '42501';
  end if;

  select * into requester from public.users where id = req.requested_by;

  if p_approve and req.kind = 'scan' then
    -- the scanned cards become his
    foreach v_id in array req.identifiers loop
      update public.stock_units
         set holder_user_id = requester.id,
             holder_outlet_id = requester.outlet_id,
             region_id = requester.region_id
       where (iccid = v_id or imsi = v_id)
         and status in ('in_stock', 'issued');
      if found then
        moved := moved + 1;
      end if;
    end loop;
  end if;

  update public.card_requests
     set status = case when p_approve then 'approved' else 'rejected' end,
         reviewed_by = me.id,
         reviewed_at = now(),
         reject_reason = case when p_approve then null else p_reason end
   where id = req.id;

  return jsonb_build_object('status', case when p_approve then 'approved' else 'rejected' end, 'assigned', moved);
end;
$$;

grant execute on function public.review_card_request(uuid, boolean, text) to authenticated;

-- The rep's own list, for the Me screen.
create or replace function public.my_card_requests()
returns table (
  id uuid,
  kind text,
  quantity integer,
  identifiers text[],
  note text,
  status text,
  reject_reason text,
  created_at timestamptz,
  reviewed_at timestamptz
)
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select r.id, r.kind, r.quantity, r.identifiers, r.note, r.status,
         r.reject_reason, r.created_at, r.reviewed_at
    from public.card_requests r
   where r.requested_by = (select id from public.current_app_user())
   order by r.created_at desc
   limit 20;
$$;

grant execute on function public.my_card_requests() to authenticated;

do $$
begin
  if to_regclass('public.card_requests') is null then
    raise exception 'v44 incomplete: card_requests missing';
  end if;
  raise notice 'v44 OK: reps can ask for cards, leaders can answer.';
end $$;
