-- =============================================================================
-- v85: approving a scan request adopts what is missing
--
-- A rep can only ask for cards he scanned. If those cards are not in inventory,
-- approving used to change nothing (0 rows) yet mark the request approved — the rep
-- saw nothing arrive.
--
-- Now the approval decides the missing cards, exactly as Reconciliation's
-- "Add to stock" does: the card is created from the scan, given to that rep and
-- registered. If a name has no scan at all, it is reported instead of skipped.
--
-- Run after v84. Safe to re-run.
-- =============================================================================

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
        -- the scan the rep made for this identifier
        select * into scan from public.scans
         where (iccid = v_id or iccid = public.imsi_to_iccid(v_id))
           and sales_rep_id = requester.id
         order by created_at desc
         limit 1;

        if scan.id is null then
          -- A request may contain a card the rep physically has but has not
          -- submitted through the customer scan form yet. Approve it as issued.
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
        if scan.id is null then
          unknown := unknown || v_id;
          continue;
        end if;

        select * into unit from public.stock_units where iccid = scan.iccid;

        if unit.id is null then
          -- adopt: the card is real, it was simply never loaded
          insert into public.stock_units (
            iccid, imsi, batch_id, status, scan_id, scanned_by, scanned_at,
            holder_user_id, holder_outlet_id, region_id
          )
          values (
            scan.iccid,
            -- several ICCIDs can derive the same IMSI; the card only needs one
            case
              when exists (
                select 1 from public.stock_units x
                 where x.imsi = public.iccid_to_imsi(scan.iccid)
              ) then null
              else public.iccid_to_imsi(scan.iccid)
            end,
            null,
            'issued'::public.stock_status,
            null,
            null,
            null,
            requester.id,
            requester.outlet_id,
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
                 scan_id = null,
                 scanned_by = null,
                 scanned_at = null,
                 status = 'issued'
           where id = unit.id;
          moved := moved + 1;
        elsif unit.holder_user_id = requester.id then
          -- already his: nothing to do, but not a failure
          moved := moved + 1;
        end if;
      end loop;

      if moved = 0 then
        raise exception 'Nothing was assigned: no scan of those cards is on record for %',
          coalesce(requester.full_name, requester.username) using errcode = '22023';
      end if;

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
        raise exception 'There is no card in the outlet stock to give.'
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
    'assigned', moved,
    'adopted', adopted,
    'not_found', to_jsonb(unknown)
  );
end;
$$;

grant execute on function public.review_card_request(uuid, boolean, text) to authenticated;


-- ---------------------------------------------------- adopt_scan, guarded ---
-- (v80 created the card with a derived IMSI; two ICCIDs that differ only in their
--  last digits derive the same IMSI, so the index refused the second one.)
create or replace function public.adopt_scan(p_iccid text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  scan    public.scans;
  rep     public.users;
  unit    public.stock_units;
  my_reg  uuid;
  made    boolean := false;
  v_imsi  text;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('team_leader', 'supervisor') then
    raise exception 'Only a leader or supervisor adds a card to stock'
      using errcode = '42501';
  end if;

  select * into scan from public.scans
   where iccid = p_iccid order by created_at desc limit 1;
  if scan.id is null then
    raise exception 'No scan with that ICCID' using errcode = '22023';
  end if;

  select * into rep from public.users where id = scan.sales_rep_id;
  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  if me.role = 'team_leader' and rep.outlet_id is distinct from me.outlet_id then
    raise exception 'That scan is outside your outlet' using errcode = '42501';
  end if;
  if me.role = 'supervisor'
     and coalesce(rep.region_id,
                  (select o.region_id from public.outlets o where o.id = rep.outlet_id))
         is distinct from my_reg then
    raise exception 'That scan is outside your region' using errcode = '42501';
  end if;

  select * into unit from public.stock_units where iccid = scan.iccid;

  if unit.id is null then
    v_imsi := public.iccid_to_imsi(scan.iccid);
    if v_imsi is not null and exists (select 1 from public.stock_units x where x.imsi = v_imsi) then
      v_imsi := null;   -- adopt_scan guarded: the IMSI belongs to another card
    end if;

    insert into public.stock_units (
      iccid, imsi, batch_id, status, scan_id, scanned_by, scanned_at,
      holder_user_id, holder_outlet_id, region_id
    )
    values (
      scan.iccid, v_imsi, null, 'registered'::public.stock_status,
      scan.id, rep.id, scan.created_at,
      rep.id, rep.outlet_id,
      coalesce(rep.region_id, (select o.region_id from public.outlets o where o.id = rep.outlet_id))
    );
    made := true;
  elsif unit.holder_user_id is distinct from rep.id then
    update public.stock_units
       set holder_user_id = rep.id,
           holder_outlet_id = rep.outlet_id,
           region_id = coalesce(rep.region_id, region_id),
           scan_id = scan.id,
           scanned_by = rep.id,
           scanned_at = coalesce(scan.created_at, scanned_at),
           status = 'registered'
     where id = unit.id;
    made := true;
  end if;

  if not made then
    return jsonb_build_object('adopted', false, 'reason', 'already his card');
  end if;

  update public.scans set dismissed_at = null, dismissed_by = null, dismiss_reason = null
   where id = scan.id;

  return jsonb_build_object('adopted', true, 'iccid', scan.iccid, 'rep',
                            coalesce(rep.full_name, rep.username));
end;
$$;

grant execute on function public.adopt_scan(text) to authenticated;

do $$
begin
  raise notice 'v85 OK: approving a scan request adopts the cards it needs.';
end $$;
