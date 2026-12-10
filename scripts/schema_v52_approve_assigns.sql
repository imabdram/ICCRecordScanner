-- =============================================================================
-- v52: approving an order actually hands over the cards
--
-- Before: approving kind='wait' only set status='approved'. The rep was told yes
-- and still held nothing, which is the case you hit.
--
-- Now approval moves up to p_quantity cards from the approver's own stock to the
-- requester (an admin draws from the unassigned warehouse instead) and reports how
-- many were actually moved.
--
-- Run after v51. Safe to re-run.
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
  picked    uuid[];
  moved     integer := 0;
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
      -- the scanned cards become his
      foreach v_id in array req.identifiers loop
        update public.stock_units
           set holder_user_id = requester.id,
               holder_outlet_id = requester.outlet_id,
               region_id = requester.region_id
         where (iccid = v_id or imsi = v_id)
           and status in ('in_stock', 'issued');
        if found then
          moved := moved + 1;
        end if;
      end loop;
    else
      -- an order: hand over real cards from the approver's stock
      select array_agg(id) into picked from (
        select id
          from public.stock_units
         where status = 'issued'
           and (
             (me.role = 'admin' and holder_user_id is null)
             or (me.role <> 'admin' and holder_user_id = me.id)
           )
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
        raise exception 'You have no cards to give. Load a batch first, then approve.'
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
  raise notice 'v52 OK: approving an order moves the cards.';
end $$;
