-- v95: final reconciliation adoption fix
-- Run this single file after the existing schema migrations.

create or replace function public.stock_assignment_status_guard()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
declare adoption boolean;
begin
  adoption := old.holder_user_id is null and new.holder_user_id is not null and new.scan_id is not null;
  if new.holder_user_id is distinct from old.holder_user_id and new.holder_user_id is not null
     and new.status <> 'issued' and not adoption then
    raise exception 'Only issued cards can be assigned; current status is %', new.status using errcode = '22023';
  end if;
  if new.holder_user_id is distinct from old.holder_user_id and new.holder_user_id is not null
     and not adoption and (old.status <> 'issued' or old.holder_user_id is not null) then
    raise exception 'This card is already assigned; return and resolve it before reassignment' using errcode = '23514';
  end if;
  return new;
end; $$;

drop trigger if exists stock_assignment_status_guard on public.stock_units;
create trigger stock_assignment_status_guard before update on public.stock_units for each row execute function public.stock_assignment_status_guard();

create or replace function public.adopt_scan(p_iccid text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare me public.users; sc public.scans; rep public.users; unit public.stock_units; reg uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null or me.role not in ('team_leader','supervisor') then raise exception 'Only a leader or supervisor adds a card to stock' using errcode='42501'; end if;
  select * into sc from public.scans where iccid=p_iccid order by created_at desc limit 1;
  if sc.id is null then raise exception 'No scan with that ICCID' using errcode='22023'; end if;
  select * into rep from public.users where id=sc.sales_rep_id;
  if me.role='team_leader' and rep.outlet_id is distinct from me.outlet_id then raise exception 'That scan is outside your outlet' using errcode='42501'; end if;
  reg := coalesce(me.region_id,(select region_id from public.outlets where id=me.outlet_id));
  if me.role='supervisor' and coalesce(rep.region_id,(select region_id from public.outlets where id=rep.outlet_id)) is distinct from reg then raise exception 'That scan is outside your region' using errcode='42501'; end if;
  select * into unit from public.stock_units where iccid=sc.iccid;
  if unit.id is null then
    insert into public.stock_units(iccid,imsi,status,scan_id,scanned_by,scanned_at,holder_user_id,holder_outlet_id,region_id)
    values(sc.iccid,public.iccid_to_imsi(sc.iccid),'registered',sc.id,rep.id,sc.created_at,rep.id,rep.outlet_id,rep.region_id);
  else
    update public.stock_units set status='registered',scan_id=sc.id,scanned_by=rep.id,scanned_at=sc.created_at,holder_user_id=rep.id,holder_outlet_id=rep.outlet_id,region_id=coalesce(rep.region_id,region_id) where id=unit.id;
  end if;
  return jsonb_build_object('adopted',true,'iccid',sc.iccid,'rep',rep.full_name);
end; $$;
grant execute on function public.adopt_scan(text) to authenticated;
