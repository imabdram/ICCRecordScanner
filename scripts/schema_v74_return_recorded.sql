-- =============================================================================
-- v74: a return is recorded, verified and reason-ed
--
-- v73 approved a return by clearing the holder, so:
--   * no 'returned' movement was written -> Returned stayed 0 and Given fell
--   * a card that had left the rep in the meantime was approved as if returned
--   * no reason was stored
--
-- Now every return path (leader approval, leader take-back, rep report) writes the
-- movement first, then puts the card back in the pool, and fails when there is
-- nothing to return.
--
-- Run after v73. Safe to re-run.
-- =============================================================================

-- One place that knows how to send a card back to its outlet pool.
create or replace function public.return_unit_to_pool(
  p_unit public.stock_units,
  p_actor public.users,
  p_reason text
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  from_holder uuid := p_unit.holder_user_id;
begin
  if p_unit.status <> 'issued' or from_holder is null then
    return false;
  end if;

  -- the history row that makes "Returned" true and keeps Given whole
  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status,
    from_user_id, to_user_id, from_outlet_id, to_outlet_id,
    actor_id, actor_name, reason
  )
  values (
    p_unit.id, p_unit.iccid, p_unit.imsi, p_unit.status, 'returned',
    from_holder, null, p_unit.holder_outlet_id, p_unit.holder_outlet_id,
    p_actor.id, coalesce(p_actor.full_name, p_actor.username), p_reason
  );

  update public.stock_units
     set holder_user_id = null,
         status = 'issued',
         scan_id = null,
         scanned_by = null,
         scanned_at = null
   where id = p_unit.id;

  return true;
end;
$$;

grant execute on function public.return_unit_to_pool(public.stock_units, public.users, text) to authenticated;

-- ------------------------------------------------ the rep's own report ------
create or replace function public.report_card(
  p_identifier text,
  p_status text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me     public.users;
  unit   public.stock_units;
  moved  boolean;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if p_status not in ('damaged', 'returned') then
    raise exception 'Status must be damaged or returned' using errcode = '22023';
  end if;
  if p_reason is null or btrim(p_reason) = '' then
    raise exception 'A reason is required' using errcode = '22023';
  end if;

  select * into unit from public.stock_units
   where iccid = p_identifier or imsi = p_identifier
   limit 1;

  if unit.id is null then
    raise exception 'That card is not in inventory' using errcode = '22023';
  end if;
  if unit.holder_user_id is distinct from me.id then
    raise exception 'That card is not yours' using errcode = '42501';
  end if;
  if unit.status <> 'issued' then
    raise exception 'That card is already %', unit.status using errcode = '22023';
  end if;

  if p_status = 'returned' then
    moved := public.return_unit_to_pool(unit, me, p_reason);
    if not moved then
      raise exception 'That card cannot be returned now' using errcode = '22023';
    end if;
    return jsonb_build_object('ok', true, 'status', 'in the pool');
  end if;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status,
    from_user_id, from_outlet_id, actor_id, actor_name, reason
  )
  values (
    unit.id, unit.iccid, unit.imsi, unit.status, 'damaged',
    me.id, unit.holder_outlet_id, me.id, coalesce(me.full_name, me.username), p_reason
  );

  update public.stock_units
     set status = 'damaged',
         holder_user_id = null,
         holder_outlet_id = null
   where id = unit.id;

  return jsonb_build_object('ok', true, 'status', 'damaged');
end;
$$;

grant execute on function public.report_card(text, text, text) to authenticated;

-- --------------------------------------------- a leader taking cards back ----
create or replace function public.return_stock(
  p_from_user uuid,
  p_identifiers text[],
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me        public.users;
  v_id      text;
  unit      public.stock_units;
  moved     integer := 0;
  missing   text[] := '{}';
  not_yours text[] := '{}';
  scanned   text[] := '{}';
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot take cards back' using errcode = '42501';
  end if;

  foreach v_id in array coalesce(p_identifiers, array[]::text[]) loop
    v_id := btrim(v_id);
    if v_id = '' then continue; end if;

    select * into unit from public.stock_units
     where iccid = v_id or imsi = v_id limit 1;

    if unit.id is null then
      missing := missing || v_id;
      continue;
    end if;
    if unit.holder_user_id is distinct from p_from_user then
      not_yours := not_yours || v_id;
      continue;
    end if;
    if unit.status <> 'issued' then
      scanned := scanned || v_id;
      continue;
    end if;

    if public.return_unit_to_pool(unit, me, coalesce(p_reason, 'taken back by a leader')) then
      moved := moved + 1;
    end if;
  end loop;

  return jsonb_build_object(
    'returned', moved,
    'missing', to_jsonb(missing),
    'not_yours', to_jsonb(not_yours),
    'already_scanned', to_jsonb(scanned)
  );
end;
$$;

grant execute on function public.return_stock(uuid, text[], text) to authenticated;

drop function if exists public.return_all_from(uuid, text);

create or replace function public.return_all_from(p_from_user uuid, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me    public.users;
  unit  public.stock_units;
  made  integer := 0;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot take cards back' using errcode = '42501';
  end if;

  for unit in
    select * from public.stock_units
     where holder_user_id = p_from_user and status = 'issued'
  loop
    if public.return_unit_to_pool(unit, me, coalesce(p_reason, 'taken back by a leader')) then
      made := made + 1;
    end if;
  end loop;

  return jsonb_build_object('returned', made, 'missing', '[]'::jsonb,
                            'not_yours', '[]'::jsonb, 'already_scanned', '[]'::jsonb);
end;
$$;

grant execute on function public.return_all_from(uuid, text) to authenticated;

-- ------------------------------------------------- approval of a return -----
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
  unit      public.stock_units;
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
      for unit in
        select * from public.stock_units
         where holder_user_id = requester.id
           and status = 'issued'
           and (iccid = any (req.identifiers) or imsi = any (req.identifiers))
      loop
        if public.return_unit_to_pool(unit, me, coalesce(p_reason, req.note, 'returned by the rep')) then
          moved := moved + 1;
        end if;
      end loop;

      if moved = 0 then
        raise exception 'Nothing to return: those cards are no longer with %',
          coalesce(requester.full_name, requester.username) using errcode = '22023';
      end if;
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
         reject_reason = case when p_approve then p_reason else coalesce(p_reason, reject_reason) end
   where id = req.id;

  return jsonb_build_object(
    'status', case when p_approve then 'approved' else 'rejected' end,
    'requested', req.quantity,
    'assigned', moved
  );
end;
$$;

grant execute on function public.review_card_request(uuid, boolean, text) to authenticated;

-- ------------------------------------- a return request may coexist ---------
-- Only one pending request of the same kind is a nuisance; a return should not
-- stop the rep asking for more cards.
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

  if p_kind = 'return' then
    select array_agg(v) into bad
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
     where requested_by = me.id and status = 'pending' and kind = p_kind
  ) then
    raise exception 'You already have a % request waiting for your team leader',
      case p_kind when 'return' then 'return' when 'scan' then 'approval' else 'card' end
      using errcode = '22023';
  end if;

  insert into public.card_requests (requested_by, outlet_id, kind, quantity, identifiers, note, purpose)
  values (me.id, me.outlet_id, p_kind, greatest(coalesce(p_quantity, 1), 1),
          coalesce(p_identifiers, '{}'), p_note, p_purpose)
  returning id into v_id;

  return v_id;
end;
$$;

grant execute on function public.request_cards(text, integer, text[], text, text) to authenticated;

do $$
begin
  if to_regprocedure('public.return_unit_to_pool(public.stock_units,public.users,text)') is null then
    raise exception 'v74 incomplete: return_unit_to_pool() missing';
  end if;
  raise notice 'v74 OK: a return is recorded, verified and reasoned.';
end $$;
