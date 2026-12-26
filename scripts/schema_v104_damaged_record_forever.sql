-- =============================================================================
-- v104: "damaged" is a permanent mark on the record, not on the card
--
-- Agreed rule: a damaged card reported for a scanned record stays marked damaged
-- forever. Mark fixed repairs the physical card: it goes back to outlet stock as
-- a fresh card and can be given to a new customer — that new scan is a NEW record.
-- The old record remains on Scan Records marked damaged, and is never exported or
-- counted again.
--
--   scans.damaged_at     set when report_card('damaged') is called on a scanned card
--   scans.damaged_reason the optional typed reason at that moment
--   v_scan_records.card_damaged = damaged_at is not null   (survives "Mark fixed")
--
-- Backfill: scans whose card is damaged right now.
--
-- Run after v103. Safe to re-run.
-- =============================================================================

alter table public.scans add column if not exists damaged_at timestamptz;
alter table public.scans add column if not exists damaged_reason text;

-- backfill from cards currently damaged
update public.scans s
   set damaged_at = coalesce(
         (select max(m.created_at) from public.stock_movements m
           where m.unit_id = u.id and m.to_status = 'damaged'
             and m.from_user_id is not null),
         s.updated_at, s.created_at),
       damaged_reason = coalesce(s.damaged_reason,
         (select m.reason from public.stock_movements m
           where m.unit_id = u.id and m.to_status = 'damaged'
             and m.from_user_id is not null
           order by m.created_at desc limit 1))
  from public.stock_units u
 where u.scan_id = s.id
   and u.status = 'damaged'
   and s.damaged_at is null;

-- A repaired card given to a new customer gets a NEW scan record. The old damaged
-- record stays, so one ICCID may have one live scan plus any number of damaged
-- ones. Replace the old unique(iccid) with a partial unique index over live scans.
alter table public.scans drop constraint if exists scans_iccid_key;
drop index if exists public.scans_iccid_live_uq;
create unique index scans_iccid_live_uq
  on public.scans (iccid) where damaged_at is null;
-- ---------------------------------------------------------------- report_card
drop function if exists public.report_card(text, text, text);
drop function if exists public.report_card(text, text, text, text);

create or replace function public.report_card(
  p_identifier text,
  p_status text,
  p_reason text default null,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me        public.users;
  unit      public.stock_units;
  scan_time timestamptz;
  allowed   boolean := false;
  v_stored  text;
  v_to      public.stock_status;
begin
  select * into me from public.users
   where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if p_status not in ('damaged', 'returned') then
    raise exception 'Status must be damaged or returned' using errcode = '22023';
  end if;

  select * into unit from public.stock_units
   where iccid = btrim(p_identifier) or imsi = btrim(p_identifier)
   limit 1
   for update;
  if unit.id is null then
    raise exception 'That card is not in inventory' using errcode = '22023';
  end if;

  allowed := unit.holder_user_id = me.id
    or (me.role = 'team_leader' and unit.holder_outlet_id = me.outlet_id)
    or (me.role = 'supervisor' and unit.region_id = me.region_id)
    or me.role = 'admin';
  if not allowed then
    raise exception 'That card is outside your permitted scope' using errcode = '42501';
  end if;
  if unit.holder_user_id is null then
    raise exception 'That card is in outlet stock, not with a rep' using errcode = '22023';
  end if;

  v_stored := coalesce(nullif(btrim(coalesce(p_note, '')), ''),
                       nullif(btrim(coalesce(p_reason, '')), ''));

  if p_status = 'returned' then
    -- Return = reverse of assign. Only an unscanned card can be returned.
    if unit.status <> 'issued' then
      raise exception 'Only an unscanned card can be returned (this one is %). Report it as damaged instead.',
        unit.status using errcode = '22023';
    end if;
    v_to := 'returned'::public.stock_status;

    insert into public.stock_movements (
      unit_id, iccid, imsi, from_status, to_status, from_user_id,
      from_outlet_id, to_outlet_id, actor_id, actor_name, reason
    ) values (
      unit.id, unit.iccid, unit.imsi, unit.status, v_to,
      unit.holder_user_id, unit.holder_outlet_id, unit.holder_outlet_id,
      me.id, coalesce(me.full_name, me.username),
      coalesce(v_stored, 'Returned')
    );

    -- straight back to the outlet stock: available to assign again
    update public.stock_units set
      status = 'issued',
      holder_user_id = null,
      scan_id = null, scanned_by = null, scanned_at = null
    where id = unit.id;

    return jsonb_build_object('ok', true, 'status', 'in the outlet stock');
  end if;

  -- damaged: unscanned or scanned (24-hour limit for a scanned card)
  if unit.status not in ('issued', 'registered') then
    raise exception 'That card is already %', unit.status using errcode = '22023';
  end if;
  if unit.status = 'registered' then
    if unit.scan_id is not null then
      select created_at into scan_time from public.scans where id = unit.scan_id;
    end if;
    scan_time := coalesce(scan_time, unit.scanned_at);
    if scan_time is not null and now() - scan_time >= interval '24 hours' then
      raise exception 'A scanned card can only be reported damaged within 24 hours'
        using errcode = '22023';
    end if;
  end if;
  v_to := 'damaged'::public.stock_status;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status, from_user_id,
    from_outlet_id, to_outlet_id, actor_id, actor_name, reason
  ) values (
    unit.id, unit.iccid, unit.imsi, unit.status, v_to,
    unit.holder_user_id, unit.holder_outlet_id, unit.holder_outlet_id,
    me.id, coalesce(me.full_name, me.username),
    coalesce(v_stored, 'Damaged')
  );

  -- the record itself keeps the damage for good (v104)
  if unit.scan_id is not null then
    update public.scans
       set damaged_at = coalesce(damaged_at, now()),
           damaged_reason = coalesce(damaged_reason, v_stored, 'Damaged')
     where id = unit.scan_id;
  end if;

  -- keeps scan_id (the old record shows "damaged"); outlet kept for a later fix
  update public.stock_units set
    status = 'damaged',
    holder_user_id = null
  where id = unit.id;

  return jsonb_build_object('ok', true, 'status', 'damaged');
end;
$$;

grant execute on function public.report_card(text, text, text, text) to authenticated;

-- ------------------------------------------------------------- v_scan_records
drop view if exists public.v_scan_records;
create view public.v_scan_records
with (security_invoker = true)
as
select
  s.id,
  s.iccid,
  s.customer_name,
  s.primary_number,
  s.secondary_number,
  s.created_at,
  s.updated_at,
  u.id            as sales_rep_id,
  u.full_name     as sales_rep_name,
  o.id            as outlet_id,
  o.name          as outlet_name,
  r.id            as region_id,
  r.name          as region_name,
  z.id            as zone_id,
  z.name          as zone_name,
  su.status::text as card_status,
  (s.damaged_at is not null) as card_damaged,
  s.damaged_at    as card_damaged_at,
  s.damaged_reason as card_damaged_reason
from public.scans s
join public.users   u on u.id = s.sales_rep_id
join public.outlets o on o.id = s.outlet_id
join public.regions r on r.id = s.region_id
join public.zones   z on z.id = s.zone_id
left join lateral (
  select x.status
    from public.stock_units x
   where x.scan_id = s.id
   order by x.updated_at desc
   limit 1
) su on true;

grant select on public.v_scan_records to authenticated;
revoke all on public.v_scan_records from anon;

do $$
begin
  raise notice 'v104 OK: damaged records stay marked damaged after the card is fixed.';
end $$;
