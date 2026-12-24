-- v96: allow leaders to return cards held by reps in their scope
create or replace function public.report_card(p_identifier text, p_status text, p_reason text, p_note text default null)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare me public.users; unit public.stock_units; scan_time timestamptz; allowed boolean := false;
begin
  select * into me from public.users where auth_user_id=auth.uid() and active limit 1;
  if me.id is null then raise exception 'No active profile' using errcode='42501'; end if;
  if p_status not in ('damaged','returned') then raise exception 'Status must be damaged or returned' using errcode='22023'; end if;
  if p_reason not in ('Damaged','Normal return','Other') then raise exception 'Choose Damaged, Normal return, or Other' using errcode='22023'; end if;
  select * into unit from public.stock_units where iccid=p_identifier or imsi=p_identifier for update;
  if unit.id is null then raise exception 'That card is not in inventory' using errcode='22023'; end if;
  allowed := unit.holder_user_id = me.id
    or (me.role='team_leader' and unit.holder_outlet_id=me.outlet_id)
    or (me.role='supervisor' and unit.region_id=me.region_id)
    or me.role='admin';
  if not allowed then raise exception 'That card is outside your permitted scope' using errcode='42501'; end if;
  if unit.status <> 'issued' then raise exception 'That card is already %',unit.status using errcode='22023'; end if;
  if unit.scan_id is not null then
    select created_at into scan_time from public.scans where id=unit.scan_id;
    if scan_time is null or now()-scan_time >= interval '24 hours' then raise exception 'A scanned card can only be returned within 24 hours' using errcode='22023'; end if;
  end if;
  insert into public.stock_movements(unit_id,iccid,imsi,from_status,to_status,from_user_id,from_outlet_id,to_outlet_id,actor_id,actor_name,reason)
  values(unit.id,unit.iccid,unit.imsi,unit.status,case when p_status='returned' then 'returned'::public.stock_status else 'damaged'::public.stock_status end,unit.holder_user_id,unit.holder_outlet_id,unit.holder_outlet_id,me.id,coalesce(me.full_name,me.username),coalesce(nullif(btrim(p_note),''),p_reason));
  update public.stock_units set status=case when p_status='returned' then 'returned'::public.stock_status else 'damaged'::public.stock_status end,holder_user_id=null where id=unit.id;
  return jsonb_build_object('ok',true,'status',p_status);
end; $$;
grant execute on function public.report_card(text,text,text,text) to authenticated;
