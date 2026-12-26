-- =============================================================================
-- v105: requests for cards are fulfilled over time, and never lose the remainder
--
--   card_requests.fulfilled   how many cards have actually been given for the request
--   review_card_request       kind 'wait': give min(remaining, outlet stock for the
--                             requester's outlet); add fulfilled; status 'approved'
--                             only when fulfilled >= quantity, otherwise it stays
--                             'pending'. Empty stock is not an error. One stock_issues
--                             row per give, so "Last issue" updates.
--                             kind 'scan' / 'return': unchanged from v85.
--   outlet_stock_count()      how many cards sit in the caller's outlet stock.
--
-- Supersedes the earlier v105 (an unfinished draft). Run after v104. Safe to re-run.
-- =============================================================================

alter table public.card_requests add column if not exists fulfilled integer not null default 0;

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
  adopted   integer := 0;
  unknown   text[] := '{}';
  picked    uuid[];
  avail     integer := 0;
  new_ful   integer := 0;
  new_stat  text;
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

  if not p_approve then
    update public.card_requests
       set status = 'rejected', reviewed_by = me.id, reviewed_at = now(),
           reject_reason = p_reason
     where id = req.id;
    return jsonb_build_object(
      'status', 'rejected', 'quantity', req.quantity,
      'fulfilled', req.fulfilled, 'remaining', req.quantity - req.fulfilled,
      'assigned', 0, 'adopted', 0, 'not_found', to_jsonb(unknown)
    );
  end if;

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
       order by created_at desc
       limit 1;

      if scan.id is null then
        select * into unit from public.stock_units
         where iccid = v_id or imsi = v_id;
        if unit.id is null then
          insert into public.stock_units (iccid, imsi, status, holder_user_id, holder_outlet_id, region_id)
          values (case when length(v_id)=20 then v_id else public.imsi_to_iccid(v_id) end,
                  case when length(v_id)=15 then v_id else null end,
                  'issued'::public.stock_status, requester.id, requester.outlet_id,
                  coalesce(requester.region_id, (select o.region_id from public.outlets o where o.id=requester.outlet_id)));
        else
          update public.stock_units set status='issued', holder_user_id=requester.id,
            holder_outlet_id=requester.outlet_id, region_id=coalesce(requester.region_id,region_id)
            where id=unit.id;
        end if;
        moved := moved + 1;
        continue;
      end if;

      select * into unit from public.stock_units where iccid = scan.iccid;

      if unit.id is null then
        insert into public.stock_units (
          iccid, imsi, batch_id, status, scan_id, scanned_by, scanned_at,
          holder_user_id, holder_outlet_id, region_id
        )
        values (
          scan.iccid,
          case
            when exists (
              select 1 from public.stock_units x
               where x.imsi = public.iccid_to_imsi(scan.iccid)
            ) then null
            else public.iccid_to_imsi(scan.iccid)
          end,
          null,
          'issued'::public.stock_status,
          null, null, null,
          requester.id, requester.outlet_id,
          coalesce(requester.region_id,
                   (select o.region_id from public.outlets o where o.id = requester.outlet_id))
        );
        moved := moved + 1;
        adopted := adopted + 1;
      elsif unit.holder_user_id is null then
        update public.stock_units
           set holder_user_id = requester.id,
               holder_outlet_id = requester.outlet_id,
               region_id = requester.region_id,
               scan_id = null, scanned_by = null, scanned_at = null,
               status = 'issued'
         where id = unit.id;
        moved := moved + 1;
      elsif unit.holder_user_id = requester.id then
        moved := moved + 1;
      end if;
    end loop;

    if moved = 0 then
      raise exception 'Nothing was assigned: no scan of those cards is on record for %',
        coalesce(requester.full_name, requester.username) using errcode = '22023';
    end if;

  else
    -- kind 'wait': give what the outlet stock has, keep the rest waiting
    select count(*) into avail
      from public.stock_units
     where status = 'issued' and holder_user_id is null
       and holder_outlet_id = req.outlet_id;

    moved := greatest(least(req.quantity - req.fulfilled, avail), 0);

    if moved > 0 then
      select array_agg(id) into picked from (
        select id from public.stock_units
         where status = 'issued' and holder_user_id is null
           and holder_outlet_id = req.outlet_id
         order by iccid
         limit moved
         for update
      ) s;

      update public.stock_units
         set holder_user_id = requester.id,
             holder_outlet_id = requester.outlet_id,
             region_id = coalesce(requester.region_id, region_id)
       where id = any (picked);

      moved := coalesce(array_length(picked, 1), 0);

      insert into public.stock_issues (to_user, actor_id, quantity)
      values (requester.id, me.id, moved);
    end if;

    new_ful := req.fulfilled + moved;
    new_stat := case when new_ful >= req.quantity then 'approved' else 'pending' end;

    update public.card_requests
       set fulfilled = new_ful,
           status = new_stat,
           reviewed_by = me.id,
           reviewed_at = now(),
           reject_reason = null
     where id = req.id;

    return jsonb_build_object(
      'status', new_stat,
      'quantity', req.quantity,
      'fulfilled', new_ful,
      'remaining', req.quantity - new_ful,
      'assigned', moved,
      'adopted', 0,
      'not_found', to_jsonb(unknown),
      'waiting', new_stat = 'pending'
    );
  end if;

  update public.card_requests
     set status = 'approved', reviewed_by = me.id, reviewed_at = now(), reject_reason = null
   where id = req.id;

  return jsonb_build_object(
    'status', 'approved',
    'quantity', req.quantity,
    'fulfilled', case when req.kind = 'wait' then req.fulfilled else req.quantity end,
    'remaining', 0,
    'requested', req.quantity,
    'assigned', moved,
    'adopted', adopted,
    'not_found', to_jsonb(unknown)
  );
end;
$$;

grant execute on function public.review_card_request(uuid, boolean, text) to authenticated;

-- ------------------------------------------------ outlet_stock_count ---------
create or replace function public.outlet_stock_count(p_outlet uuid default null)
returns integer
language plpgsql
security definer
stable
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  my_reg  uuid;
  v_outlet uuid := coalesce(p_outlet, me.outlet_id);
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));
  v_outlet := coalesce(p_outlet, me.outlet_id);

  if me.role = 'team_leader' and v_outlet is distinct from me.outlet_id then
    raise exception 'That outlet is outside your scope' using errcode = '42501';
  end if;
  if me.role = 'supervisor'
     and (select coalesce(o.region_id, my_reg) from public.outlets o where o.id = v_outlet)
         is distinct from my_reg then
    raise exception 'That outlet is outside your region' using errcode = '42501';
  end if;
  if me.role = 'sales_rep' and v_outlet is distinct from me.outlet_id then
    raise exception 'That outlet is outside your scope' using errcode = '42501';
  end if;

  return (select count(*)::int from public.stock_units
           where status = 'issued' and holder_user_id is null
             and holder_outlet_id = v_outlet);
end;
$$;

grant execute on function public.outlet_stock_count(uuid) to authenticated;

do $$
begin
  raise notice 'v105 OK: partial orders stay pending; stock_issues written; outlet_stock_count ready.';
end $$;
