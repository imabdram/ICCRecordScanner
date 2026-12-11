-- =============================================================================
-- v71: approving a scanned-card request cannot break the registered constraint
--
-- stock_registered_needs_scan says a registered card must carry a scan. The
-- approval matched the scan by ICCID only, so a request whose identifiers were
-- IMSIs found no scan and still set status = 'registered', which the constraint
-- rejected ("new row violates check constraint stock_registered_needs_scan").
--
-- It now matches by ICCID or IMSI, and only marks the card registered when a scan
-- was actually found.
--
-- Run after v70. Safe to re-run.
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
    if req.kind = 'scan' then
      foreach v_id in array req.identifiers loop
        -- the request may list ICCIDs or IMSIs; find the scan either way
        -- scans carry an ICCID only, so an IMSI in the request is derived first
        select * into scan from public.scans
         where (iccid = v_id
                or iccid = public.imsi_to_iccid(v_id))
           and sales_rep_id = requester.id
         order by created_at desc limit 1;

        if scan.id is null then
          -- no scan to attach: give the card, but leave its status alone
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

do $$
begin
  raise notice 'v71 OK: approval only registers a card when it has its scan.';
end $$;
