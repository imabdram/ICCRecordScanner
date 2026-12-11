-- =============================================================================
-- v61: a scan never takes a card by itself
--
-- Until now scanning claimed the card immediately: a warehouse card became the
-- scanner's, and another rep's card moved to him. That made the "approve what I
-- scanned" request pointless — the card was already his before anyone decided.
--
-- New rules:
--   * the owner scans his own card        -> registered, as before
--   * a card that belongs to nobody       -> scan is recorded, card stays in the
--                                            outlet pool until a leader approves
--   * a card that belongs to another rep  -> scan is recorded, card stays with him;
--                                            no approval is offered for it
--
-- Run after v60. Safe to re-run.
-- =============================================================================

create or replace function public.scans_claim_stock_unit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  unit    public.stock_units;
  scanner public.users;
  core    text := public.iccid_core(new.iccid);
begin
  select * into unit from public.stock_units where iccid = new.iccid for update;

  if unit.id is null then
    select * into unit from public.stock_units
     where imsi = public.iccid_to_imsi(new.iccid) for update;
  end if;

  if unit.id is null and core is not null then
    select * into unit from public.stock_units
     where right(imsi, 10) = core
     order by updated_at desc limit 1 for update;
  end if;

  if unit.id is null then
    return new;
  end if;
  if unit.status not in ('issued', 'in_stock') then
    return new;
  end if;

  select * into scanner from public.users where id = new.sales_rep_id;

  -- Only the holder may register a card on the spot.
  if unit.holder_user_id = new.sales_rep_id then
    update public.stock_units
       set status = 'registered',
           scan_id = new.id,
           iccid = coalesce(iccid, new.iccid),
           scanned_by = new.sales_rep_id,
           scanned_at = now()
     where id = unit.id;
  end if;

  -- Otherwise the scan is simply recorded; the card does not move.
  return new;
end;
$$;

-- ------------------------------------------------------ what he may ask for --
-- Only cards that belong to nobody: the outlet pool.
create or replace function public.my_scanned_unassigned()
returns table (iccid text, imsi text, status text, holder_name text)
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select su.iccid, su.imsi, su.status::text, null::text
    from public.scans sc
    join public.stock_units su on su.iccid = sc.iccid
   where sc.sales_rep_id = (select id from public.current_app_user())
     and su.holder_user_id is null
     and su.status in ('issued', 'in_stock')
   order by sc.created_at desc
   limit 500;
$$;

grant execute on function public.my_scanned_unassigned() to authenticated;

-- ------------------------------------------------- approval does the move ----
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
        select * into scan from public.scans
         where iccid = v_id and sales_rep_id = requester.id
         order by created_at desc limit 1;

        update public.stock_units
           set holder_user_id = requester.id,
               holder_outlet_id = requester.outlet_id,
               region_id = requester.region_id,
               scan_id = coalesce(scan.id, scan_id),
               scanned_by = requester.id,
               scanned_at = coalesce(scan.created_at, scanned_at),
               status = 'registered'
         where (iccid = v_id or imsi = v_id)
           and holder_user_id is null;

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
  raise notice 'v61 OK: a scan records, a leader assigns.';
end $$;
