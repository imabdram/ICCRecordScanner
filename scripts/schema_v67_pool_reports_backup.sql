-- =============================================================================
-- v67: three things the screens need from the server
--
--   1. outlet_stock_list()      the pool as a list, not just a number
--   2. my_scanned_by_others()   "someone scanned a card that is yours"
--   3. backup_stock()           a snapshot of stock_units before bulk SQL
--
-- Run after v66. Safe to re-run.
-- =============================================================================

-- ---------------------------------------------------------- the pool list ---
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
  scope  uuid[];
  q      text := nullif(regexp_replace(coalesce(p_term, ''), '\D', '', 'g'), '');
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  if me.role = 'admin' then
    scope := null;
  elsif me.role = 'supervisor' then
    scope := array(select id from public.outlets where region_id = me.region_id);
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

-- ------------------------------------------------- who scanned my card? -----
create or replace function public.my_scanned_by_others()
returns table (
  iccid text,
  customer_name text,
  scanned_by text,
  scanned_at timestamptz,
  primary_number text
)
language plpgsql
security definer
set search_path = public, pg_temp
stable
as $$
declare
  me public.users;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  return query
  select s.iccid,
         s.customer_name,
         coalesce(u.full_name, u.username) as scanned_by,
         s.created_at,
         s.primary_number
    from public.scans s
    join public.stock_units su on su.iccid = s.iccid
    join public.users u on u.id = s.sales_rep_id
   where su.holder_user_id = me.id
     and s.sales_rep_id <> me.id
   order by s.created_at desc
   limit 50;
end;
$$;

grant execute on function public.my_scanned_by_others() to authenticated;

-- ------------------------------------------------------------- snapshots ----
create table if not exists public.stock_backups (
  id        bigserial primary key,
  taken_at  timestamptz not null default now(),
  taken_by  uuid references public.users(id) on delete set null,
  rows      jsonb not null,
  count     integer not null
);

alter table public.stock_backups enable row level security;

drop policy if exists stock_backups_read on public.stock_backups;
create policy stock_backups_read on public.stock_backups
  for select to authenticated using (public.is_admin());

grant select on public.stock_backups to authenticated;

create or replace function public.backup_stock(p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  payload jsonb;
  n       integer;
  new_id  bigint;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role <> 'admin' then
    raise exception 'Only an admin may take a backup' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb), count(*)::integer
    into payload, n
    from public.stock_units s;

  insert into public.stock_backups (taken_by, rows, count)
  values (me.id, payload, n)
  returning id into new_id;

  return jsonb_build_object('id', new_id, 'cards', n, 'note', p_note);
end;
$$;

grant execute on function public.backup_stock(text) to authenticated;

create or replace function public.stock_backup_list()
returns table (id bigint, taken_at timestamptz, taken_by text, cards integer)
language plpgsql
security definer
set search_path = public, pg_temp
stable
as $$
begin
  if not public.is_admin() then
    raise exception 'Only an admin may read backups' using errcode = '42501';
  end if;

  return query
  select b.id,
         b.taken_at,
         coalesce(u.full_name, u.username, 'unknown'),
         b.count
    from public.stock_backups b
    left join public.users u on u.id = b.taken_by
   order by b.taken_at desc
   limit 50;
end;
$$;

grant execute on function public.stock_backup_list() to authenticated;

do $$
begin
  if to_regprocedure('public.outlet_stock_list(text,integer,integer)') is null
     or to_regprocedure('public.my_scanned_by_others()') is null
     or to_regprocedure('public.backup_stock(text)') is null then
    raise exception 'v67 incomplete';
  end if;
  raise notice 'v67 OK: pool list, mismatch notices and snapshots.';
end $$;
