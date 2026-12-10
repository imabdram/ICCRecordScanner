-- =============================================================================
-- v47: card requests that a leader can actually act on
--
-- Adds a purpose, one-pending-per-rep, cancellation, reviewer names, a batch
-- report for damaged/returned cards, and a view the website can list.
--
-- Run after v46. Safe to re-run.
-- =============================================================================

alter table public.card_requests add column if not exists purpose text;

-- ---------------------------------------------------------- ask (revised) ---
create or replace function public.request_cards(
  p_kind text,
  p_quantity integer,
  p_identifiers text[] default '{}',
  p_note text default null,
  p_purpose text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me   public.users;
  id   uuid;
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
    raise exception 'Scan or pick at least one card' using errcode = '22023';
  end if;

  if exists (
    select 1 from public.card_requests
     where requested_by = me.id and status = 'pending'
  ) then
    raise exception 'You already have a request waiting for your team leader'
      using errcode = '22023';
  end if;

  insert into public.card_requests (requested_by, outlet_id, kind, quantity, identifiers, note, purpose)
  values (
    me.id, me.outlet_id, p_kind,
    greatest(coalesce(p_quantity, 1), 1),
    coalesce(p_identifiers, '{}'),
    p_note,
    p_purpose
  )
  returning id into id;

  return id;
end;
$$;

grant execute on function public.request_cards(text, integer, text[], text, text) to authenticated;

-- a rep withdraws a request that is still pending
create or replace function public.cancel_card_request(p_request uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me  public.users;
  req public.card_requests;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  select * into req from public.card_requests where id = p_request;
  if req.id is null then
    raise exception 'That request does not exist' using errcode = '22023';
  end if;
  if req.requested_by is distinct from me.id then
    raise exception 'That request is not yours' using errcode = '42501';
  end if;
  if req.status <> 'pending' then
    raise exception 'That request was already %', req.status using errcode = '22023';
  end if;

  update public.card_requests
     set status = 'rejected',
         reviewed_at = now(),
         reject_reason = 'withdrawn by the rep'
   where id = req.id;

  return jsonb_build_object('ok', true);
end;
$$;

grant execute on function public.cancel_card_request(uuid) to authenticated;

-- ---------------------------------------------- my requests, with names ----
drop function if exists public.my_card_requests();
create function public.my_card_requests()
returns table (
  id uuid,
  kind text,
  quantity integer,
  identifiers text[],
  note text,
  purpose text,
  status text,
  reject_reason text,
  created_at timestamptz,
  reviewed_at timestamptz,
  reviewer_name text
)
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select r.id, r.kind, r.quantity, r.identifiers, r.note, r.purpose, r.status,
         r.reject_reason, r.created_at, r.reviewed_at,
         coalesce(u.full_name, u.username)
    from public.card_requests r
    left join public.users u on u.id = r.reviewed_by
   where r.requested_by = (select id from public.current_app_user())
   order by r.created_at desc
   limit 20;
$$;

grant execute on function public.my_card_requests() to authenticated;

-- ------------------------------------------------- batch damage / return ----
create or replace function public.report_cards(
  p_identifiers text[],
  p_status text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_id    text;
  done_n  integer := 0;
  failed  text[] := '{}';
begin
  if coalesce(array_length(p_identifiers, 1), 0) = 0 then
    raise exception 'Pick at least one card' using errcode = '22023';
  end if;

  foreach v_id in array p_identifiers loop
    begin
      perform public.report_card(btrim(v_id), p_status, p_reason);
      done_n := done_n + 1;
    exception when others then
      failed := failed || v_id;
    end;
  end loop;

  return jsonb_build_object('reported', done_n, 'failed', to_jsonb(failed));
end;
$$;

grant execute on function public.report_cards(text[], text, text) to authenticated;

-- ---------------------------------------------------- website list ---------
drop view if exists public.v_card_requests;
create view public.v_card_requests
with (security_invoker = true)
as
select
  r.id,
  r.kind,
  r.quantity,
  r.identifiers,
  r.note,
  r.purpose,
  r.status,
  r.created_at,
  r.reviewed_at,
  r.reject_reason,
  r.requested_by,
  coalesce(rep.full_name, rep.username) as requester_name,
  rep.username                         as requester_username,
  o.name                               as outlet_name,
  u.full_name                          as reviewer_name
from public.card_requests r
join public.users rep on rep.id = r.requested_by
left join public.outlets o on o.id = r.outlet_id
left join public.users u on u.id = r.reviewed_by;

grant select on public.v_card_requests to authenticated;

do $$
begin
  if to_regclass('public.v_card_requests') is null then
    raise exception 'v47 incomplete: v_card_requests missing';
  end if;
  raise notice 'v47 OK: requests carry purpose, reviewer and a website view.';
end $$;
