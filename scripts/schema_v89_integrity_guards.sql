-- v89: integrity, audit and safe-deletion guards
-- Run after schema_v88_return_quarantine.sql.

create or replace function public.block_outlet_delete_with_data()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if exists (select 1 from public.users where outlet_id = old.id)
     or exists (select 1 from public.scans where outlet_id = old.id)
     or exists (select 1 from public.stock_units where holder_outlet_id = old.id) then
    raise exception 'Outlet cannot be deleted while users, scans or stock are linked to it' using errcode = '23503';
  end if;
  return old;
end; $$;

drop trigger if exists block_outlet_delete_with_data on public.outlets;
create trigger block_outlet_delete_with_data before delete on public.outlets
for each row execute function public.block_outlet_delete_with_data();

create or replace view public.v_location_gaps as
select 'user'::text as record_type, u.id, u.username as identifier,
       u.outlet_id, u.region_id, null::public.stock_status as status
from public.users u
where u.active and (u.outlet_id is null or (u.role = 'supervisor' and u.region_id is null))
union all
select 'stock'::text, s.id, coalesce(s.iccid, s.imsi), s.holder_outlet_id, s.region_id, s.status
from public.stock_units s
where s.status in ('issued','registered','returned')
  and (s.holder_outlet_id is null or s.region_id is null);
grant select on public.v_location_gaps to authenticated;

create or replace function public.location_gap_count()
returns integer language sql security definer stable set search_path = public, pg_temp as $$
  select count(*)::integer from public.v_location_gaps;
$$;
grant execute on function public.location_gap_count() to authenticated;

create or replace function public.card_duplicate_status(p_identifier text)
returns jsonb language sql security definer stable set search_path = public, pg_temp as $$
  select coalesce((select jsonb_build_object('duplicate', true, 'iccid', s.iccid,
    'imsi', s.imsi, 'status', s.status::text, 'holder_user_id', s.holder_user_id,
    'holder_outlet_id', s.holder_outlet_id)
    from public.stock_units s where s.iccid = btrim(p_identifier) or s.imsi = btrim(p_identifier) limit 1),
    jsonb_build_object('duplicate', false));
$$;
grant execute on function public.card_duplicate_status(text) to authenticated;

create or replace view public.v_inventory_audit_gaps as
select s.id, s.iccid, s.status from public.stock_units s
where not exists (select 1 from public.stock_movements m where m.unit_id = s.id)
  and s.status <> 'in_stock';
grant select on public.v_inventory_audit_gaps to authenticated;

do $$ begin raise notice 'v89 OK: outlet deletion, duplicate, location and audit checks installed'; end $$;
