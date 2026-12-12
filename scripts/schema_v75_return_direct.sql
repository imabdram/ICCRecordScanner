-- =============================================================================
-- v75: a rep returns a card himself; no approval, no reason required
--
-- v73/v74 turned a return into a request. It should not be one: the card is in
-- his hand, handing it back needs nobody's permission, and the leader should be
-- able to SEE it happened rather than approve it.
--
-- So: report_card('returned') is immediate, the reason is optional, and the
-- movement row is what the leader reads. Damaged still needs a reason.
--
-- Run after v74. Safe to re-run.
-- =============================================================================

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
  me    public.users;
  unit  public.stock_units;
  moved boolean;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if p_status not in ('damaged', 'returned') then
    raise exception 'Status must be damaged or returned' using errcode = '22023';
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
    -- no reason needed: handing a card back is not a claim about the card
    moved := public.return_unit_to_pool(
      unit,
      me,
      coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'returned by the rep')
    );
    if not moved then
      raise exception 'That card cannot be returned now' using errcode = '22023';
    end if;
    return jsonb_build_object('ok', true, 'status', 'in the pool');
  end if;

  if p_reason is null or btrim(p_reason) = '' then
    raise exception 'A reason is required for a damaged card' using errcode = '22023';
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

-- the log the leader reads: who returned what, and when
create or replace function public.outlet_returns(p_limit integer default 100)
returns table (
  iccid text,
  imsi text,
  rep_name text,
  outlet_name text,
  reason text,
  returned_at timestamptz
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me     public.users;
  my_reg uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('admin', 'supervisor', 'team_leader') then
    raise exception 'Your role cannot read returns' using errcode = '42501';
  end if;

  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  return query
  select m.iccid,
         m.imsi,
         coalesce(u.full_name, u.username),
         o.name,
         m.reason,
         m.created_at
    from public.stock_movements m
    left join public.users u on u.id = m.from_user_id
    left join public.outlets o on o.id = m.from_outlet_id
   where m.to_status = 'returned'
     and (
       me.role = 'admin'
       or (me.role = 'team_leader' and u.team_leader_id = me.id)
       or (me.role = 'supervisor' and o.region_id = my_reg)
     )
   order by m.created_at desc
   limit greatest(least(p_limit, 500), 1);
end;
$$;

grant execute on function public.outlet_returns(integer) to authenticated;

do $$
begin
  raise notice 'v75 OK: a return is immediate and visible, not approved.';
end $$;
