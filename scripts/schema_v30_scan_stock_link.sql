-- =============================================================================
-- v30: scans and inventory are one story
--
-- Until now a scan only claimed a card that was already held by the scanning rep.
-- If rep X scanned a card assigned to rep Y, nothing moved: Y kept it, X's scan
-- looked like an unassigned card, and neither history explained it.
--
-- Now:
--   * any issued card is claimed by the scanner, whoever holds it
--   * the card moves to the scanner, so Y's remaining drops and X's scanned rises
--   * a movement row records Y -> X, so it appears in both histories
--   * v_scan_mismatch lists exactly those scans, for the Scan Records badge
--
-- Run after v29. Safe to re-run.
-- =============================================================================

alter table public.stock_units add column if not exists scanned_by uuid references public.users(id) on delete set null;
alter table public.stock_units add column if not exists scanned_at timestamptz;

create or replace function public.scans_claim_stock_unit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  unit    public.stock_units;
  scanner public.users;
begin
  select * into unit from public.stock_units where iccid = new.iccid for update;
  if unit.id is null then
    return new; -- a card that was never in the system: reported by v_stock_unassigned
  end if;
  if unit.status <> 'issued' then
    return new; -- already registered, damaged or returned
  end if;

  select * into scanner from public.users where id = new.sales_rep_id;

  -- Claiming someone else's card moves it, so their stock drops and the movement
  -- log carries the reason for both histories.
  update public.stock_units
     set status = 'registered',
         scan_id = new.id,
         scanned_by = new.sales_rep_id,
         scanned_at = now(),
         holder_user_id = coalesce(new.sales_rep_id, holder_user_id),
         holder_outlet_id = coalesce(scanner.outlet_id, holder_outlet_id)
   where id = unit.id;

  -- The audit trigger logs the holder change; it also recognises this case (see
  -- stock_units_audit below) and writes the reason itself.

  return new;
end;
$$;

drop trigger if exists scans_claim_stock_unit on public.scans;
create trigger scans_claim_stock_unit
  after insert on public.scans
  for each row execute function public.scans_claim_stock_unit();

-- The movement log names the reason when a scan moves a card between reps.
create or replace function public.stock_units_audit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $audit$
declare
  me public.users;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;

  if tg_op = 'INSERT' then
    insert into public.stock_movements (
      unit_id, iccid, imsi, from_status, to_status, to_user_id, to_outlet_id,
      actor_id, actor_name, reason
    ) values (
      new.id, new.iccid, new.imsi, null, new.status, new.holder_user_id, new.holder_outlet_id,
      me.id, me.full_name, 'received'
    );
    return new;
  end if;

  if new.status = old.status
     and new.holder_user_id is not distinct from old.holder_user_id
     and new.holder_outlet_id is not distinct from old.holder_outlet_id then
    return new;
  end if;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status, from_user_id, to_user_id,
    from_outlet_id, to_outlet_id, actor_id, actor_name, reason
  ) values (
    new.id, new.iccid, new.imsi, old.status, new.status,
    old.holder_user_id, new.holder_user_id,
    old.holder_outlet_id, new.holder_outlet_id,
    me.id, me.full_name,
    case
      when new.status = 'registered' and new.holder_user_id is distinct from old.holder_user_id
        then 'scanned by another rep'
      else null
    end
  );

  return new;
end;
$audit$;
-- Scans whose card belonged to someone else at the moment it was scanned.
drop view if exists public.v_scan_mismatch;
create view public.v_scan_mismatch
with (security_invoker = true)
as
select
  sc.id                 as scan_id,
  sc.iccid,
  sc.customer_name,
  sc.created_at,
  sc.sales_rep_id       as scanned_by_id,
  scanner.full_name     as scanned_by_name,
  m.from_user_id        as assigned_to_id,
  assigned.full_name    as assigned_to_name
from public.scans sc
join public.stock_units su on su.iccid = sc.iccid
join public.stock_movements m
  on m.unit_id = su.id
 and m.to_status = 'registered'
 and m.reason = 'scanned by another rep'
left join public.users scanner  on scanner.id = sc.sales_rep_id
left join public.users assigned on assigned.id = m.from_user_id;

grant select on public.v_scan_mismatch to authenticated;
revoke all on public.v_scan_mismatch from anon;

do $$
begin
  if to_regclass('public.v_scan_mismatch') is null then
    raise exception 'v30 incomplete: v_scan_mismatch missing';
  end if;
  raise notice 'v30 OK: scans claim any issued card, mismatches are visible.';
end $$;
