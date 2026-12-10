-- =============================================================================
-- v45: a rep may ask to delete a scan for 24 hours; his leader decides
--
-- The wait is deliberate: after a day the record belongs to the office. The
-- request itself is the trail, and the card returns to the rep's stock.
--
-- Run after v44. Safe to re-run.
-- =============================================================================

create table if not exists public.scan_delete_requests (
  id            uuid primary key default gen_random_uuid(),
  scan_id       uuid not null references public.scans(id) on delete cascade,
  requested_by  uuid not null references public.users(id) on delete cascade,
  status        text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  reviewed_by   uuid references public.users(id) on delete set null,
  reviewed_at   timestamptz,
  reject_reason text,
  created_at    timestamptz not null default now(),
  unique (scan_id)
);

alter table public.scan_delete_requests enable row level security;

drop policy if exists scan_delete_requests_read on public.scan_delete_requests;
create policy scan_delete_requests_read on public.scan_delete_requests
  for select to authenticated using (
    public.is_admin()
    or requested_by = (select id from public.current_app_user())
    or (public.my_role() = 'team_leader'
        and requested_by in (
          select id from public.users where team_leader_id = (select id from public.current_app_user())
        ))
  );

grant select on public.scan_delete_requests to authenticated;

-- --------------------------------------------------------------- ask ------
create or replace function public.request_scan_delete(p_scan_id uuid, p_reason text default null)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me   public.users;
  scan public.scans;
  id   uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  select * into scan from public.scans where id = p_scan_id;
  if scan.id is null then
    raise exception 'That record does not exist' using errcode = '22023';
  end if;
  if scan.sales_rep_id is distinct from me.id and me.role <> 'admin' then
    raise exception 'That record is not yours' using errcode = '42501';
  end if;
  if scan.created_at < now() - interval '24 hours' and me.role <> 'admin' then
    raise exception 'A record can only be deleted within 24 hours; ask the office instead'
      using errcode = '22023';
  end if;
  if exists (select 1 from public.scan_delete_requests where scan_id = p_scan_id and status = 'pending') then
    raise exception 'A delete request for that record is already waiting' using errcode = '22023';
  end if;

  insert into public.scan_delete_requests (scan_id, requested_by)
  values (p_scan_id, me.id)
  returning id into id;

  return id;
end;
$$;

grant execute on function public.request_scan_delete(uuid, text) to authenticated;

-- ------------------------------------------------------------- decide -----
create or replace function public.review_scan_delete(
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
  me   public.users;
  req  public.scan_delete_requests;
  scan public.scans;
  unit public.stock_units;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'team_leader') then
    raise exception 'Your role cannot review deletions' using errcode = '42501';
  end if;

  select * into req from public.scan_delete_requests where id = p_request for update;
  if req.id is null then
    raise exception 'That request does not exist' using errcode = '22023';
  end if;
  if req.status <> 'pending' then
    raise exception 'That request was already %', req.status using errcode = '22023';
  end if;

  select * into scan from public.scans where id = req.scan_id;

  if p_approve then
    -- the card goes back to the rep, ready to be scanned again
    select * into unit from public.stock_units where scan_id = req.scan_id limit 1;
    if unit.id is not null then
      update public.stock_units
         set status = 'issued',
             scan_id = null,
             scanned_by = null,
             scanned_at = null
       where id = unit.id;
    end if;

    delete from public.scans where id = req.scan_id;
  end if;

  update public.scan_delete_requests
     set status = case when p_approve then 'approved' else 'rejected' end,
         reviewed_by = me.id,
         reviewed_at = now(),
         reject_reason = case when p_approve then null else p_reason end
   where id = req.id;

  return jsonb_build_object(
    'status', case when p_approve then 'approved' else 'rejected' end,
    'iccid', scan.iccid
  );
end;
$$;

grant execute on function public.review_scan_delete(uuid, boolean, text) to authenticated;

-- -------------------------------------------------- what is waiting for me -
create or replace function public.my_pending_items()
returns table (kind text, id uuid, label text, created_at timestamptz)
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select 'card'::text, r.id,
         case when r.kind = 'scan'
              then 'Approve ' || coalesce(array_length(r.identifiers, 1), 0) || ' scanned card(s)'
              else 'Send ' || r.quantity || ' card(s)' end,
         r.created_at
    from public.card_requests r
   where r.status = 'pending'
     and r.requested_by in (
       select id from public.users
        where team_leader_id = (select id from public.current_app_user())
     )
     or (r.status = 'pending' and public.is_admin())

  union all

  select 'delete'::text, d.id,
         'Delete scan ' || coalesce(sc.iccid, ''),
         d.created_at
    from public.scan_delete_requests d
    left join public.scans sc on sc.id = d.scan_id
   where d.status = 'pending'
     and (
       public.is_admin()
       or d.requested_by in (
         select id from public.users
          where team_leader_id = (select id from public.current_app_user())
       )
     );
$$;

grant execute on function public.my_pending_items() to authenticated;

-- A rep's own delete requests, so the record page can show "waiting".
create or replace function public.my_delete_requests()
returns table (scan_id uuid, status text, created_at timestamptz)
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select scan_id, status, created_at
    from public.scan_delete_requests
   where requested_by = (select id from public.current_app_user())
   order by created_at desc
   limit 20;
$$;

grant execute on function public.my_delete_requests() to authenticated;

do $$
begin
  if to_regclass('public.scan_delete_requests') is null then
    raise exception 'v45 incomplete: scan_delete_requests missing';
  end if;
  raise notice 'v45 OK: deletions need a request and an approval.';
end $$;
