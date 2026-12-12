-- =============================================================================
-- v84: deleting a scan that a card points at
--
-- A registered card must carry a scan (stock_registered_needs_scan), so deleting
-- the scan row directly violates that constraint — the website's Delete record
-- button failed with "Some values are not in the expected format."
--
-- delete_scan() puts the card back in the rep's hand first, then removes the scan,
-- and writes the movement so the history explains it.
--
-- Run after v83. Safe to re-run.
-- =============================================================================

create or replace function public.delete_scan(p_scan uuid, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  scan    public.scans;
  unit    public.stock_units;
  rep     public.users;
  my_reg  uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('team_leader', 'supervisor') then
    raise exception 'Your role cannot delete a record' using errcode = '42501';
  end if;

  select * into scan from public.scans where id = p_scan for update;
  if scan.id is null then
    raise exception 'That record does not exist' using errcode = '22023';
  end if;

  select * into rep from public.users where id = scan.sales_rep_id;

  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  if me.role = 'team_leader' and rep.team_leader_id is distinct from me.id then
    raise exception 'That record is not from your team' using errcode = '42501';
  end if;
  if me.role = 'supervisor'
     and coalesce(rep.region_id,
                  (select o.region_id from public.outlets o where o.id = rep.outlet_id))
         is distinct from my_reg then
    raise exception 'That record is outside your region' using errcode = '42501';
  end if;

  -- the card this scan registered, if any
  select * into unit from public.stock_units where scan_id = p_scan limit 1;

  if unit.id is not null then
    insert into public.stock_movements (
      unit_id, iccid, imsi, from_status, to_status,
      from_user_id, to_user_id, from_outlet_id, to_outlet_id,
      actor_id, actor_name, reason
    )
    values (
      unit.id, unit.iccid, unit.imsi, unit.status, 'issued',
      unit.holder_user_id, unit.holder_user_id, unit.holder_outlet_id, unit.holder_outlet_id,
      me.id, coalesce(me.full_name, me.username),
      coalesce(p_reason, 'scan deleted by a leader')
    );

    update public.stock_units
       set status = 'issued',
           scan_id = null,
           scanned_by = null,
           scanned_at = null
     where id = unit.id;
  end if;

  delete from public.scans where id = p_scan;

  return jsonb_build_object('deleted', true, 'cardReleased', unit.id is not null);
end;
$$;

grant execute on function public.delete_scan(uuid, text) to authenticated;

do $$
begin
  raise notice 'v84 OK: a scan can be deleted without breaking its card.';
end $$;
