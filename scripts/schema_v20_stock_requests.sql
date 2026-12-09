-- =============================================================================
-- v20: Team Leader inventory requests with Admin approval
--
--   team leader submits (IMSI and/or ICCID records)   -> pending
--   admin approves all / some / rejects              -> approved|partial|rejected
--   approved records become stock_units held by the requester (issued)
--   team leader allocates to his own reps
--   rep registers a card                             -> registered
--
-- Pending and rejected records never become stock_units.
-- Run after v19. Safe to re-run.
-- =============================================================================

do $$
begin
  if not exists (select 1 from pg_type where typname = 'stock_request_status') then
    create type public.stock_request_status as enum ('pending', 'approved', 'partial', 'rejected');
  end if;
end $$;

-- Cards created by an approved request have no supplier batch.
alter table public.stock_units alter column batch_id drop not null;

create table if not exists public.stock_requests (
  id             uuid primary key default gen_random_uuid(),
  ref            text not null unique,
  requested_by   uuid not null references public.users(id) on delete cascade,
  outlet_id      uuid references public.outlets(id) on delete set null,
  region_id      uuid references public.regions(id) on delete set null,
  status         public.stock_request_status not null default 'pending',
  note           text,
  item_count     integer not null default 0,
  reviewed_by    uuid references public.users(id) on delete set null,
  reviewed_at    timestamptz,
  reject_reason  text,
  created_at     timestamptz not null default now()
);

create index if not exists stock_requests_status_idx on public.stock_requests (status, created_at desc);
create index if not exists stock_requests_requester_idx on public.stock_requests (requested_by, created_at desc);

create table if not exists public.stock_request_items (
  id          bigserial primary key,
  request_id  uuid not null references public.stock_requests(id) on delete cascade,
  imsi        text,
  iccid       text,
  status      public.stock_request_status not null default 'pending',
  unit_id     uuid references public.stock_units(id) on delete set null,
  reason      text,
  constraint stock_request_item_needs_identifier check (imsi is not null or iccid is not null)
);

create unique index if not exists stock_request_items_unique
  on public.stock_request_items (request_id, coalesce(imsi, iccid));
create index if not exists stock_request_items_request_idx on public.stock_request_items (request_id, status);

create table if not exists public.stock_request_events (
  id          bigserial primary key,
  request_id  uuid not null references public.stock_requests(id) on delete cascade,
  actor_id    uuid,
  actor_name  text,
  actor_role  text,
  action      text not null,
  detail      text,
  created_at  timestamptz not null default now()
);
create index if not exists stock_request_events_request_idx on public.stock_request_events (request_id, created_at);

-- ------------------------------------------------------------- submit ------
create or replace function public.submit_stock_request(
  p_note text,
  p_items jsonb
)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me        public.users;
  my_outlet public.outlets;
  new_id    uuid;
  new_ref   text;
  seq       integer;
  item      jsonb;
  v_imsi    text;
  v_iccid   text;
  inserted  integer := 0;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role <> 'team_leader' then
    raise exception 'Only a team leader can submit an inventory request' using errcode = '42501';
  end if;

  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'A request needs at least one record' using errcode = '22023';
  end if;
  if jsonb_array_length(p_items) > 5000 then
    raise exception 'A single request cannot exceed 5,000 records' using errcode = '22023';
  end if;

  select * into my_outlet from public.outlets where id = me.outlet_id;

  select count(*) + 1 into seq from public.stock_requests
   where date_trunc('year', created_at) = date_trunc('year', now());
  new_ref := 'REQ-' || to_char(now(), 'YYYY') || '-' || lpad(seq::text, 4, '0');

  insert into public.stock_requests (ref, requested_by, outlet_id, region_id, note, item_count)
  values (new_ref, me.id, me.outlet_id, coalesce(me.region_id, my_outlet.region_id), p_note, 0)
  returning id into new_id;

  for item in select * from jsonb_array_elements(p_items) loop
    v_imsi  := nullif(btrim(item->>'imsi'), '');
    v_iccid := nullif(btrim(item->>'iccid'), '');
    if v_imsi is null and v_iccid is null then
      continue;
    end if;
    if v_imsi is not null and v_imsi !~ '^[0-9]{10,20}$' then
      raise exception 'IMSI % is not 10-20 digits', v_imsi using errcode = '22023';
    end if;
    if v_iccid is not null and v_iccid !~ '^[0-9]{18,22}$' then
      raise exception 'ICCID % is not 18-22 digits', v_iccid using errcode = '22023';
    end if;
    if exists (
      select 1 from public.stock_units u
       where (v_imsi is not null and u.imsi = v_imsi)
          or (v_iccid is not null and u.iccid = v_iccid)
    ) then
      raise exception 'A card with one of these identifiers is already in stock (%)',
        coalesce(v_imsi, v_iccid) using errcode = '23505';
    end if;

    begin
      insert into public.stock_request_items (request_id, imsi, iccid)
      values (new_id, v_imsi, v_iccid);
      inserted := inserted + 1;
    exception when unique_violation then
      raise exception 'Duplicate record in the request: %', coalesce(v_imsi, v_iccid)
        using errcode = '23505';
    end;
  end loop;

  update public.stock_requests set item_count = inserted where id = new_id;

  insert into public.stock_request_events (request_id, actor_id, actor_name, actor_role, action, detail)
  values (new_id, me.id, me.full_name, me.role, 'submitted', inserted || ' record(s)');

  return new_ref;
end;
$$;

grant execute on function public.submit_stock_request(text, jsonb) to authenticated;

-- ------------------------------------------------------------- review ------
create or replace function public.review_stock_request(
  p_request uuid,
  p_approve bigint[],
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me          public.users;
  req         public.stock_requests;
  approved_n  integer := 0;
  rejected_n  integer := 0;
  rec         record;
  new_unit    uuid;
  new_status  public.stock_request_status;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.role <> 'admin' then
    raise exception 'Only an administrator can review inventory requests' using errcode = '42501';
  end if;

  select * into req from public.stock_requests where id = p_request for update;
  if req.id is null then
    raise exception 'Request not found' using errcode = '22023';
  end if;
  if req.status <> 'pending' then
    raise exception 'This request was already reviewed' using errcode = '22023';
  end if;

  for rec in select * from public.stock_request_items where request_id = p_request loop
    if rec.id = any (coalesce(p_approve, '{}')) then
      insert into public.stock_units (iccid, imsi, batch_id, status, holder_user_id, holder_outlet_id, region_id)
      values (rec.iccid, rec.imsi, null, 'issued', req.requested_by, req.outlet_id, req.region_id)
      returning id into new_unit;

      update public.stock_request_items set status = 'approved', unit_id = new_unit where id = rec.id;
      approved_n := approved_n + 1;
    else
      update public.stock_request_items
         set status = 'rejected', reason = coalesce(p_reason, 'not approved')
       where id = rec.id;
      rejected_n := rejected_n + 1;
    end if;
  end loop;

  new_status := case
    when approved_n = 0 then 'rejected'
    when rejected_n = 0 then 'approved'
    else 'partial'
  end::public.stock_request_status;

  update public.stock_requests
     set status = new_status,
         reviewed_by = me.id,
         reviewed_at = now(),
         reject_reason = case when approved_n = 0 then coalesce(p_reason, 'rejected') else p_reason end
   where id = p_request;

  insert into public.stock_request_events (request_id, actor_id, actor_name, actor_role, action, detail)
  values (p_request, me.id, me.full_name, me.role, new_status::text,
          approved_n || ' approved, ' || rejected_n || ' rejected');

  return jsonb_build_object('status', new_status, 'approved', approved_n, 'rejected', rejected_n);
end;
$$;

grant execute on function public.review_stock_request(uuid, bigint[], text) to authenticated;

-- ------------------------------------------------- team leader allocation --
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

  if me.role = 'supervisor' and target_out.region_id is distinct from me.region_id then
    raise exception 'That person is outside your region' using errcode = '42501';
  end if;
  if me.role = 'team_leader' and target.team_leader_id is distinct from me.id then
    raise exception 'You can only issue to sales reps in your own team' using errcode = '42501';
  end if;

  select array_agg(id) into picked from (
    select id from public.stock_units
     where status = 'issued'
       and (case when me.role = 'admin' then true else holder_user_id = me.id end)
     order by coalesce(iccid, imsi)
     limit p_quantity
     for update
  ) s;

  n := coalesce(array_length(picked, 1), 0);
  if n = 0 then
    raise exception 'You have no cards to issue. Request stock and wait for approval.'
      using errcode = '22023';
  end if;

  update public.stock_units
     set holder_user_id = target.id,
         holder_outlet_id = target.outlet_id,
         region_id = target_out.region_id,
         status = 'issued'
   where id = any (picked);

  return n;
end;
$$;

grant execute on function public.issue_stock(uuid, integer, text) to authenticated;

-- --------------------------------------------------- IMSI -> ICCID pairing --
-- A card received by IMSI can be paired with its printed ICCID later, so a rep
-- scanning the ICCID still matches the card assigned to him.
create or replace function public.pair_stock_unit(
  p_imsi text,
  p_iccid text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me   public.users;
  unit public.stock_units;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  if p_iccid !~ '^[0-9]{18,22}$' then
    raise exception 'The ICCID must be 18-22 digits' using errcode = '22023';
  end if;

  select * into unit from public.stock_units where imsi = btrim(p_imsi) for update;
  if unit.id is null then
    raise exception 'No card with that IMSI' using errcode = '22023';
  end if;

  if me.role <> 'admin' and unit.holder_user_id is distinct from me.id then
    raise exception 'That card is not yours' using errcode = '42501';
  end if;
  if unit.status = 'registered' then
    raise exception 'That card is already registered' using errcode = '22023';
  end if;
  if exists (select 1 from public.stock_units where iccid = btrim(p_iccid) and id <> unit.id) then
    raise exception 'That ICCID belongs to another card' using errcode = '23505';
  end if;

  update public.stock_units set iccid = btrim(p_iccid) where id = unit.id;
  return unit.id;
end;
$$;

grant execute on function public.pair_stock_unit(text, text) to authenticated;

-- ------------------------------------------------------------------- RLS ---
alter table public.stock_requests enable row level security;
alter table public.stock_request_items enable row level security;
alter table public.stock_request_events enable row level security;

drop policy if exists stock_requests_read on public.stock_requests;
create policy stock_requests_read on public.stock_requests
  for select to authenticated using (
    public.is_admin()
    or requested_by = (select id from public.current_app_user())
  );

drop policy if exists stock_request_items_read on public.stock_request_items;
create policy stock_request_items_read on public.stock_request_items
  for select to authenticated using (
    public.is_admin()
    or exists (
      select 1 from public.stock_requests r
       where r.id = request_id
         and r.requested_by = (select id from public.current_app_user())
    )
  );

drop policy if exists stock_request_events_read on public.stock_request_events;
create policy stock_request_events_read on public.stock_request_events
  for select to authenticated using (
    public.is_admin()
    or exists (
      select 1 from public.stock_requests r
       where r.id = request_id
         and r.requested_by = (select id from public.current_app_user())
    )
  );

drop policy if exists stock_requests_write on public.stock_requests;
create policy stock_requests_write on public.stock_requests
  for all to authenticated using (false) with check (false);

grant select on public.stock_requests, public.stock_request_items, public.stock_request_events to authenticated;
revoke all on public.stock_requests, public.stock_request_items, public.stock_request_events from anon;

do $$
begin
  if to_regclass('public.stock_requests') is null then
    raise exception 'v20 incomplete: stock_requests missing';
  end if;
  if to_regprocedure('public.submit_stock_request(text,jsonb)') is null then
    raise exception 'v20 incomplete: submit_stock_request() missing';
  end if;
  if to_regprocedure('public.review_stock_request(uuid,bigint[],text)') is null then
    raise exception 'v20 incomplete: review_stock_request() missing';
  end if;
  raise notice 'v20 OK: team-leader requests, admin approval, automatic receipt.';
end $$;
