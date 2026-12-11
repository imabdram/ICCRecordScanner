-- =============================================================================
-- v73: returning a card needs the team leader's approval
--
-- A rep no longer hands a card back on his own word. He asks, the card stays with
-- him meanwhile, and on approval it goes into the outlet pool (v72's rule).
--
-- Adds kind = 'return' to request_cards() and handles it in review_card_request().
--
-- Run after v72. Safe to re-run.
-- =============================================================================

-- the table's own rule must allow the new kind
alter table public.card_requests drop constraint if exists card_requests_kind_check;
alter table public.card_requests
  add constraint card_requests_kind_check
  check (kind in ('wait', 'scan', 'return'));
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
  me    public.users;
  v_id  uuid;
  bad   text[];
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role <> 'sales_rep' then
    raise exception 'Only a sales rep asks for cards' using errcode = '42501';
  end if;
  if p_kind not in ('wait', 'scan', 'return') then
    raise exception 'Kind must be wait, scan or return' using errcode = '22023';
  end if;
  if p_kind in ('scan', 'return') and coalesce(array_length(p_identifiers, 1), 0) = 0 then
    raise exception 'Pick at least one card' using errcode = '22023';
  end if;

  -- a return must name cards he actually holds, and only unscanned ones
  if p_kind = 'return' then
    select array_agg(v)
      into bad
      from unnest(p_identifiers) v
     where not exists (
       select 1 from public.stock_units s
        where (s.iccid = v or s.imsi = v)
          and s.holder_user_id = me.id
          and s.status = 'issued'
     );

    if bad is not null then
      raise exception 'Not yours to return (or already scanned): %', array_to_string(bad, ', ')
        using errcode = '22023';
    end if;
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
  returning id into v_id;

  return v_id;
end;
$$;

grant execute on function public.request_cards(text, integer, text[], text, text) to authenticated;

-- --------------------------------------------------- approval handles it ----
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
  me        public.users;
  req       public.card_requests;
  requester public.users;
  v_id      text;
  scan      public.scans;
  moved     integer := 0;
  picked    uuid[];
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

  if p_approve then
    if req.kind = 'return' then
      -- the cards go back into the outlet pool
      update public.stock_units s
         set holder_user_id = null,
             holder_outlet_id = coalesce(s.holder_outlet_id, requester.outlet_id, me.outlet_id),
             region_id = coalesce(s.region_id, requester.region_id, me.region_id)
       where s.holder_user_id = requester.id
         and s.status = 'issued'
         and (s.iccid = any (req.identifiers) or s.imsi = any (req.identifiers));

      get diagnostics moved = row_count;
    elsif req.kind = 'scan' then
      foreach v_id in array req.identifiers loop
        select * into scan from public.scans
         where (iccid = v_id or iccid = public.imsi_to_iccid(v_id))
           and sales_rep_id = requester.id
         order by created_at desc limit 1;

        if scan.id is null then
          update public.stock_units
             set holder_user_id = requester.id,
                 holder_outlet_id = requester.outlet_id,
                 region_id = requester.region_id
           where (iccid = v_id or imsi = v_id)
             and holder_user_id is null;
        else
          update public.stock_units
             set holder_user_id = requester.id,
                 holder_outlet_id = requester.outlet_id,
                 region_id = requester.region_id,
                 scan_id = scan.id,
                 scanned_by = requester.id,
                 scanned_at = coalesce(scan.created_at, scanned_at),
                 status = 'registered'
           where (iccid = v_id or imsi = v_id)
             and holder_user_id is null;
        end if;

        if found then
          moved := moved + 1;
        end if;
      end loop;
    else
      select array_agg(id) into picked from (
        select id from public.stock_units
         where status = 'issued' and holder_user_id is null
         order by iccid
         limit greatest(req.quantity, 1)
         for update
      ) s;

      if picked is not null then
        update public.stock_units
           set holder_user_id = requester.id,
               holder_outlet_id = requester.outlet_id,
               region_id = requester.region_id
         where id = any (picked);
        moved := array_length(picked, 1);
      end if;

      if moved = 0 then
        raise exception 'There are no cards in the outlet pool to give.'
          using errcode = '22023';
      end if;
    end if;
  end if;

  update public.card_requests
     set status = case when p_approve then 'approved' else 'rejected' end,
         reviewed_by = me.id,
         reviewed_at = now(),
         reject_reason = case when p_approve then null else p_reason end
   where id = req.id;

  return jsonb_build_object(
    'status', case when p_approve then 'approved' else 'rejected' end,
    'requested', req.quantity,
    'assigned', moved
  );
end;
$$;

grant execute on function public.review_card_request(uuid, boolean, text) to authenticated;

-- a pending return keeps the card with the rep, so my_scanned_unassigned and
-- cardsFor('return') must not hide it; nothing else changes.

do $$
begin
  raise notice 'v73 OK: a return is approved by the team leader.';
end $$;
