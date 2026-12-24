-- =============================================================================
-- v88: returned-card quarantine
--
-- A returned card is removed from the rep but is not immediately available.
-- Team Leaders and Supervisors resolve it as fixed (outlet pool) or unfixable
-- (damaged). A scanned card may be returned only within 24 hours of its scan.
-- Run after schema_v87_scan_transfer_guards.sql.
-- =============================================================================

-- A returned card may retain its historical scan link.
alter table public.stock_units drop constraint if exists stock_registered_needs_scan;
alter table public.stock_units add constraint stock_registered_needs_scan
  check (status <> 'registered' or scan_id is not null);

create or replace function public.report_card(
  p_identifier text, p_status text, p_reason text
)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp as $$
declare
  me public.users; unit public.stock_units; scan_time timestamptz;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then raise exception 'No active profile' using errcode = '42501'; end if;
  if p_status not in ('damaged', 'returned') then
    raise exception 'Status must be damaged or returned' using errcode = '22023';
  end if;
  if p_reason not in ('Damaged', 'Normal return', 'Other') then
    raise exception 'Choose Damaged, Normal return, or Other' using errcode = '22023';
  end if;
  if p_reason = 'Other' and nullif(btrim(coalesce(p_identifier, '')), '') is null then
    raise exception 'Other requires an explanation' using errcode = '22023';
  end if;

  select * into unit from public.stock_units
   where iccid = p_identifier or imsi = p_identifier for update;
  if unit.id is null then raise exception 'That card is not in inventory' using errcode = '22023'; end if;
  if unit.holder_user_id is distinct from me.id then
    raise exception 'That card is not yours' using errcode = '42501';
  end if;
  if unit.status <> 'issued' then
    raise exception 'That card is already %' , unit.status using errcode = '22023';
  end if;

  if unit.scan_id is not null then
    select created_at into scan_time from public.scans where id = unit.scan_id;
    if scan_time is null or now() - scan_time >= interval '24 hours' then
      raise exception 'A scanned card can only be returned within 24 hours' using errcode = '22023';
    end if;
  end if;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status, from_user_id,
    from_outlet_id, to_outlet_id, actor_id, actor_name, reason
  ) values (
    unit.id, unit.iccid, unit.imsi, unit.status,
    case when p_status = 'returned' then 'returned' else 'damaged' end,
    unit.holder_user_id, unit.holder_outlet_id, unit.holder_outlet_id,
    me.id, coalesce(me.full_name, me.username), p_reason
  );

  update public.stock_units set
    status = case when p_status = 'returned' then 'returned'::public.stock_status else 'damaged'::public.stock_status end,
    holder_user_id = null,
    holder_outlet_id = unit.holder_outlet_id,
    region_id = unit.region_id
  where id = unit.id;

  return jsonb_build_object('ok', true, 'status', case when p_status = 'returned' then 'returned' else 'damaged' end);
end;
$$;

-- PostgreSQL has no ternary operator; replace the return body with a valid expression.
create or replace function public.report_card(
  p_identifier text, p_status text, p_reason text
)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp as $$
declare me public.users; unit public.stock_units; scan_time timestamptz;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then raise exception 'No active profile' using errcode = '42501'; end if;
  if p_status not in ('damaged','returned') then raise exception 'Status must be damaged or returned' using errcode = '22023'; end if;
  if p_reason not in ('Damaged','Normal return','Other') then raise exception 'Choose Damaged, Normal return, or Other' using errcode = '22023'; end if;
  select * into unit from public.stock_units where iccid = p_identifier or imsi = p_identifier for update;
  if unit.id is null then raise exception 'That card is not in inventory' using errcode = '22023'; end if;
  if unit.holder_user_id is distinct from me.id then raise exception 'That card is not yours' using errcode = '42501'; end if;
  if unit.status <> 'issued' then raise exception 'That card is already %', unit.status using errcode = '22023'; end if;
  if unit.scan_id is not null then
    select created_at into scan_time from public.scans where id = unit.scan_id;
    if scan_time is null or now() - scan_time >= interval '24 hours' then raise exception 'A scanned card can only be returned within 24 hours' using errcode = '22023'; end if;
  end if;
  insert into public.stock_movements (unit_id,iccid,imsi,from_status,to_status,from_user_id,from_outlet_id,to_outlet_id,actor_id,actor_name,reason)
  values (unit.id,unit.iccid,unit.imsi,unit.status,case when p_status='returned' then 'returned' else 'damaged' end,unit.holder_user_id,unit.holder_outlet_id,unit.holder_outlet_id,me.id,coalesce(me.full_name,me.username),p_reason);
  update public.stock_units set status=case when p_status='returned' then 'returned'::public.stock_status else 'damaged'::public.stock_status end, holder_user_id=null, holder_outlet_id=unit.holder_outlet_id, region_id=unit.region_id where id=unit.id;
  return jsonb_build_object('ok',true,'status',case when p_status='returned' then 'returned' else 'damaged' end);
end;
$$;
grant execute on function public.report_card(text,text,text) to authenticated;

create or replace function public.resolve_return(p_identifier text, p_outcome text, p_reason text default null)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare me public.users; unit public.stock_units; reg uuid;
begin
  select * into me from public.users where auth_user_id=auth.uid() and active limit 1;
  if me.id is null or me.role not in ('admin','supervisor','team_leader') then raise exception 'Your role cannot resolve returned cards' using errcode='42501'; end if;
  if p_outcome not in ('fixed','unfixable') then raise exception 'Outcome must be fixed or unfixable' using errcode='22023'; end if;
  select * into unit from public.stock_units where iccid=p_identifier or imsi=p_identifier for update;
  if unit.id is null or unit.status <> 'returned' then raise exception 'That card is not in returned quarantine' using errcode='22023'; end if;
  reg := coalesce(me.region_id,(select o.region_id from public.outlets o where o.id=me.outlet_id));
  if me.role='team_leader' and unit.holder_outlet_id is distinct from me.outlet_id then raise exception 'That returned card is outside your outlet' using errcode='42501'; end if;
  if me.role='supervisor' and unit.region_id is distinct from reg then raise exception 'That returned card is outside your region' using errcode='42501'; end if;
  insert into public.stock_movements (unit_id,iccid,imsi,from_status,to_status,from_outlet_id,to_outlet_id,actor_id,actor_name,reason)
  values(unit.id,unit.iccid,unit.imsi,'returned',case when p_outcome='fixed' then 'issued' else 'damaged' end,unit.holder_outlet_id,unit.holder_outlet_id,me.id,coalesce(me.full_name,me.username),coalesce(nullif(btrim(p_reason),''),p_outcome));
  update public.stock_units set status=case when p_outcome='fixed' then 'issued'::public.stock_status else 'damaged'::public.stock_status end, holder_user_id=null, holder_outlet_id=unit.holder_outlet_id where id=unit.id;
  return jsonb_build_object('ok',true,'status',p_outcome);
end; $$;
grant execute on function public.resolve_return(text,text,text) to authenticated;

create or replace function public.returned_cards(p_limit integer default 500)
returns table(iccid text, imsi text, outlet_name text, scan_id uuid, returned_at timestamptz)
language sql security definer set search_path=public,pg_temp as $$
  select s.iccid,s.imsi,o.name,s.scan_id,m.created_at
  from public.stock_units s
  left join public.outlets o on o.id=s.holder_outlet_id
  left join lateral (select created_at from public.stock_movements x where x.unit_id=s.id and x.to_status='returned' order by created_at desc limit 1) m on true
  where s.status='returned' order by m.created_at desc limit greatest(least(p_limit,500),1);
$$;
grant execute on function public.returned_cards(integer) to authenticated;

do $$ begin raise notice 'v88 OK: returned cards are quarantined until fixed or unfixable'; end $$;
