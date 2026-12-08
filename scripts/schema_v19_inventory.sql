-- =============================================================================
-- v19: SIM-card inventory
--
-- One row per card (ICCID), not quantities: a card's location is always knowable
-- and a registration can only consume the card it names.
--
--   stock_batches   a delivery from Amtel (ICCID range)
--   stock_units     one row per card, with its holder and status
--   stock_movements append-only log of every change
--
-- Issuing happens on the website. The app only registers cards, which flips the
-- unit to 'registered' through a trigger on public.scans.
--
-- Run after v18. Safe to re-run.
-- =============================================================================

-- ---------------------------------------------------------------- batches ---
create table if not exists public.stock_batches (
  id           uuid primary key default gen_random_uuid(),
  code         text not null unique,          -- e.g. 'AMT-2026-11-001'
  iccid_from   text not null,
  iccid_to     text not null,
  quantity     integer not null check (quantity > 0),
  received_at  date not null default current_date,
  note         text,
  created_by   uuid references public.users(id) on delete set null,
  created_at   timestamptz not null default now()
);

-- ------------------------------------------------------------------ units ---
do $$
begin
  if not exists (select 1 from pg_type where typname = 'stock_status') then
    create type public.stock_status as enum ('in_stock', 'issued', 'registered', 'returned', 'damaged');
  end if;
end $$;

create table if not exists public.stock_units (
  id               uuid primary key default gen_random_uuid(),
  -- A card is identified by its ICCID or by its IMSI; either is enough.
  iccid            text unique,
  imsi             text unique,
  batch_id         uuid not null references public.stock_batches(id) on delete restrict,
  status           public.stock_status not null default 'in_stock',
  holder_user_id   uuid references public.users(id) on delete set null,
  holder_outlet_id uuid references public.outlets(id) on delete set null,
  region_id        uuid references public.regions(id) on delete set null,
  scan_id          uuid references public.scans(id) on delete set null,
  updated_at       timestamptz not null default now(),
  -- A registered card must name its registration; an unregistered one must not.
  constraint stock_needs_identifier
    check (iccid is not null or imsi is not null),
  constraint stock_registered_needs_scan
    check ((status = 'registered') = (scan_id is not null))
);

create index if not exists stock_units_holder_idx on public.stock_units (holder_user_id, status);
create index if not exists stock_units_outlet_idx on public.stock_units (holder_outlet_id, status);
create index if not exists stock_units_region_idx on public.stock_units (region_id, status);

-- -------------------------------------------------------------- movements ---
create table if not exists public.stock_movements (
  id             bigserial primary key,
  unit_id        uuid not null references public.stock_units(id) on delete cascade,
  iccid          text,
  imsi           text,
  from_status    public.stock_status,
  to_status      public.stock_status not null,
  from_user_id   uuid,
  to_user_id     uuid,
  from_outlet_id uuid,
  to_outlet_id   uuid,
  actor_id       uuid,
  actor_name     text,
  reason         text,
  created_at     timestamptz not null default now()
);

create index if not exists stock_movements_unit_idx on public.stock_movements (unit_id, created_at desc);
create index if not exists stock_movements_created_idx on public.stock_movements (created_at desc);

-- Log every change on a unit. SECURITY DEFINER so the log cannot be skipped by a
-- caller who can write the unit.
create or replace function public.stock_units_audit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me public.users;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;

  if tg_op = 'INSERT' then
    insert into public.stock_movements (
      unit_id, iccid, imsi, from_status, to_status, to_user_id, to_outlet_id, actor_id, actor_name, reason
    ) values (
      new.id, new.iccid, new.imsi, null, new.status, new.holder_user_id, new.holder_outlet_id,
      me.id, me.full_name, 'received'
    );
    return new;
  end if;

  if new.status = old.status
     and new.holder_user_id is not distinct from old.holder_user_id
     and new.holder_outlet_id is not distinct from old.holder_outlet_id then
    return new;
  end if;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status, from_user_id, to_user_id,
    from_outlet_id, to_outlet_id, actor_id, actor_name
  ) values (
    new.id, new.iccid, new.imsi, old.status, new.status, old.holder_user_id, new.holder_user_id,
    old.holder_outlet_id, new.holder_outlet_id, me.id, me.full_name
  );

  return new;
end;
$$;

drop trigger if exists stock_units_audit on public.stock_units;
create trigger stock_units_audit
  after insert or update on public.stock_units
  for each row execute function public.stock_units_audit();

-- ------------------------------------------------- registering a card ------
-- A scan of an ICCID that is in an issued unit claims it for the scanning rep.
-- A card that was never issued is left alone (reported as 'unassigned' by
-- v_stock_unassigned rather than silently accepted).
create or replace function public.scans_claim_stock_unit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  update public.stock_units
     set status = 'registered', scan_id = new.id
   where iccid = new.iccid
     and status = 'issued'
     and (new.sales_rep_id is null or holder_user_id = new.sales_rep_id or public.is_admin());

  return new;
end;
$$;

drop trigger if exists scans_claim_stock_unit on public.scans;
create trigger scans_claim_stock_unit
  after insert on public.scans
  for each row execute function public.scans_claim_stock_unit();

-- ------------------------------------------------------- issuing (RPC) ------
-- Issue N cards to a person, taken from the caller's own holding (or the
-- warehouse when the caller is an admin). Returns how many were issued.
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
  me        public.users;
  target    public.users;
  target_out public.outlets;
  picked    uuid[];
  n         integer;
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

  -- Scope: a supervisor issues inside their region, a team leader inside their
  -- outlet, an admin anywhere.
  if me.role = 'supervisor' and target_out.region_id is distinct from me.region_id then
    raise exception 'That person is outside your region' using errcode = '42501';
  end if;
  if me.role = 'team_leader' and target.outlet_id is distinct from me.outlet_id then
    raise exception 'That person is outside your outlet' using errcode = '42501';
  end if;

  -- Where the cards come from: the caller's own issued stock, else the warehouse.
  select array_agg(id) into picked from (
    select id from public.stock_units
     where status = 'issued'
       and (case when me.role = 'admin' then true else holder_user_id = me.id end)
     order by iccid
     limit p_quantity
     for update
  ) s;

  n := coalesce(array_length(picked, 1), 0);

  if n = 0 then
    raise exception 'You have no cards to issue. Ask an administrator to allocate stock to you.'
      using errcode = '22023';
  end if;

  update public.stock_units
     set holder_user_id = target.id,
         holder_outlet_id = target.outlet_id,
         region_id = target_out.region_id,
         status = 'issued'
   where id = any (picked);

  if n < p_quantity then
    -- Not an error: issue what is available and let the caller see the shortfall.
    raise notice 'Only % of % cards were available', n, p_quantity;
  end if;

  return n;
end;
$$;

grant execute on function public.issue_stock(uuid, integer, text) to authenticated;

-- ------------------------------------------------------- receiving (RPC) ----
-- Records a delivery and creates one unit per ICCID in the range. Admin only.
create or replace function public.receive_stock(
  p_code text,
  p_from text,
  p_to text,
  p_quantity integer,
  p_note text default null,
  p_kind text default 'iccid'      -- 'iccid' or 'imsi'
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me     public.users;
  batch  uuid;
  width  integer;
  start_n numeric;
  end_n   numeric;
  span    numeric;
  made    integer;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.role <> 'admin' then
    raise exception 'Only an administrator can receive stock' using errcode = '42501';
  end if;

  if p_kind not in ('iccid', 'imsi') then
    raise exception 'Kind must be iccid or imsi' using errcode = '22023';
  end if;
  if p_from !~ '^[0-9]+$' or p_to !~ '^[0-9]+$' then
    raise exception 'The range must be digits' using errcode = '22023';
  end if;
  if length(p_from) <> length(p_to) then
    raise exception 'Start and end must have the same number of digits' using errcode = '22023';
  end if;

  width   := length(p_from);
  start_n := p_from::numeric;
  end_n   := p_to::numeric;
  span    := end_n - start_n + 1;

  if span <= 0 then
    raise exception 'The end value is before the start' using errcode = '22023';
  end if;
  -- numeric handles 14-20 digit identifiers, unlike bigint.
  if span > 100000 then
    raise exception 'A single delivery cannot exceed 100,000 cards' using errcode = '22023';
  end if;

  insert into public.stock_batches (code, iccid_from, iccid_to, quantity, note, created_by)
  values (p_code, p_from, p_to, span::int, p_note, me.id)
  returning id into batch;

  if p_kind = 'iccid' then
    insert into public.stock_units (iccid, batch_id, status)
    select lpad((start_n + g)::text, width, '0'), batch, 'in_stock'
      from generate_series(0, (span - 1)::int) g
    on conflict (iccid) do nothing;
  else
    insert into public.stock_units (imsi, batch_id, status)
    select lpad((start_n + g)::text, width, '0'), batch, 'in_stock'
      from generate_series(0, (span - 1)::int) g
    on conflict (imsi) do nothing;
  end if;

  select count(*) into made from public.stock_units where batch_id = batch;
  return made;
end;
$$;
grant execute on function public.receive_stock(text, text, text, integer, text, text) to authenticated;

-- ------------------------------------------------------------------- RLS ---
alter table public.stock_batches enable row level security;
alter table public.stock_units   enable row level security;
alter table public.stock_movements enable row level security;

drop policy if exists stock_batches_read on public.stock_batches;
create policy stock_batches_read on public.stock_batches
  for select to authenticated using (public.is_admin() or public.my_role() in ('supervisor', 'team_leader'));

drop policy if exists stock_batches_write on public.stock_batches;
create policy stock_batches_write on public.stock_batches
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists stock_units_read on public.stock_units;
create policy stock_units_read on public.stock_units
  for select to authenticated using (
    public.is_admin()
    or (public.my_role() = 'supervisor' and region_id = public.my_region_id())
    or (public.my_role() = 'team_leader' and holder_outlet_id = public.my_outlet_id())
    or holder_user_id = (select id from public.current_app_user())
  );

-- Writes go through issue_stock(); nothing else may touch the rows directly.
drop policy if exists stock_units_write on public.stock_units;
create policy stock_units_write on public.stock_units
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists stock_movements_read on public.stock_movements;
create policy stock_movements_read on public.stock_movements
  for select to authenticated using (
    public.is_admin()
    or (public.my_role() = 'supervisor' and to_outlet_id in (
        select id from public.outlets where region_id = public.my_region_id()))
    or (public.my_role() = 'team_leader' and to_outlet_id = public.my_outlet_id())
    or to_user_id = (select id from public.current_app_user())
  );

grant select on public.stock_batches, public.stock_units, public.stock_movements to authenticated;
revoke all on public.stock_batches, public.stock_units, public.stock_movements from anon;

-- ---------------------------------------------------------------- reports ---
drop view if exists public.v_stock_by_rep;
create view public.v_stock_by_rep
with (security_invoker = true)
as
select
  u.id                          as user_id,
  u.full_name,
  u.username,
  o.name                        as outlet_name,
  r.name                        as region_name,
  count(*) filter (where s.status = 'issued')     as issued,
  count(*) filter (where s.status = 'registered') as registered,
  count(*) filter (where s.status = 'issued')     as remaining
from public.users u
left join public.outlets o on o.id = u.outlet_id
left join public.regions r on r.id = o.region_id
left join public.stock_units s on s.holder_user_id = u.id
where u.role = 'sales_rep'
group by u.id, u.full_name, u.username, o.name, r.name;

drop view if exists public.v_stock_by_outlet;
create view public.v_stock_by_outlet
with (security_invoker = true)
as
select
  o.id    as outlet_id,
  o.name  as outlet_name,
  r.name  as region_name,
  count(*) filter (where s.status = 'in_stock')   as in_stock,
  count(*) filter (where s.status = 'issued')     as issued,
  count(*) filter (where s.status = 'registered') as registered,
  count(*) filter (where s.status in ('returned', 'damaged')) as written_off
from public.outlets o
join public.regions r on r.id = o.region_id
left join public.stock_units s on s.holder_outlet_id = o.id
group by o.id, o.name, r.name;

-- Registered cards that were never issued to the scanning rep: the reconciliation
-- signal. Empty is the healthy state.
drop view if exists public.v_stock_unassigned;
create view public.v_stock_unassigned
with (security_invoker = true)
as
select
  sc.id            as scan_id,
  sc.iccid,
  sc.sales_rep_id,
  u.full_name      as sales_rep_name,
  sc.created_at,
  su.status        as unit_status,
  su.holder_user_id
from public.scans sc
join public.users u on u.id = sc.sales_rep_id
left join public.stock_units su on su.iccid = sc.iccid
where su.id is null or su.holder_user_id is distinct from sc.sales_rep_id;

grant select on public.v_stock_by_rep, public.v_stock_by_outlet, public.v_stock_unassigned to authenticated;

do $$
begin
  if to_regclass('public.stock_units') is null then
    raise exception 'v19 incomplete: stock_units missing';
  end if;
  if to_regprocedure('public.issue_stock(uuid,integer,text)') is null then
    raise exception 'v19 incomplete: issue_stock() missing';
  end if;
  raise notice 'v19 OK: SIM inventory (batches, units, movements, balances).';
end $$;
