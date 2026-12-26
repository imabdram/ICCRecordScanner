-- =============================================================================
-- v100: a scanned pool card becomes the scanner's card; one query for scope totals
--
-- 1. "Approve cards I have scanned" is gone. When a rep scans a card that sits in
--    his outlet's stock (holder empty), the scan itself assigns it to him and
--    registers it — the same result reaching the leader's approval used to give.
--    Cards held by another rep keep v87's rule (recorded under the scanner, the
--    holder unchanged).
-- 2. scope_stock_stats() returns the five metrics for the caller's scope:
--    sales rep = own row, team leader = his outlet, supervisor = his region,
--    admin = everything. Same numbers the website shows.
--
-- Run after v99. Safe to re-run.
-- =============================================================================

create or replace function public.scans_claim_stock_unit()
returns trigger language plpgsql security definer
set search_path = public, pg_temp as $$
declare
  unit public.stock_units;
  scanner public.users;
  scanner_region uuid;
  card_region uuid;
begin
  select * into scanner from public.users
   where id = new.sales_rep_id and active;
  if scanner.id is null then
    raise exception 'The scanning user is not active' using errcode = '42501';
  end if;

  scanner_region := coalesce(scanner.region_id,
    (select o.region_id from public.outlets o where o.id = scanner.outlet_id));

  select * into unit from public.stock_units where iccid = new.iccid for update;
  if unit.id is null then
    select * into unit from public.stock_units
     where imsi = public.iccid_to_imsi(new.iccid) for update;
  end if;
  if unit.id is null then return new; end if;

  card_region := coalesce(unit.region_id,
    (select o.region_id from public.outlets o where o.id = unit.holder_outlet_id));
  if card_region is not null and card_region is distinct from scanner_region then
    raise exception 'This card belongs to another region and cannot be scanned here'
      using errcode = '42501';
  end if;

  -- Damaged, returned and registered cards cannot be registered again.
  if unit.status not in ('issued', 'in_stock') then
    raise exception 'This card is already % and cannot be scanned again', unit.status
      using errcode = '22023';
  end if;

  if unit.holder_user_id is null then
    -- Pool card (or the old warehouse): the scan claims it for the scanner.
    update public.stock_units
       set holder_user_id = new.sales_rep_id,
           holder_outlet_id = scanner.outlet_id,
           region_id = scanner_region,
           status = 'registered',
           scan_id = new.id,
           scanned_by = new.sales_rep_id,
           scanned_at = now()
     where id = unit.id;
  else
    -- Somebody else's card: recorded under the scanner, holder unchanged.
    update public.stock_units
       set status = 'registered', scan_id = new.id,
           scanned_by = new.sales_rep_id, scanned_at = now()
     where id = unit.id;
  end if;
  return new;
end;
$$;

drop trigger if exists scans_claim_stock_unit on public.scans;
create trigger scans_claim_stock_unit after insert on public.scans
for each row execute function public.scans_claim_stock_unit();

-- ---------------------------------------------------------- scope totals -----
create or replace function public.scope_stock_stats()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
stable
as $$
declare
  me     public.users;
  my_reg uuid;
  result jsonb;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  my_reg := coalesce(me.region_id,
    (select o.region_id from public.outlets o where o.id = me.outlet_id));

  with scope as (
    select u.id
      from public.users u
      left join public.outlets o on o.id = u.outlet_id
     where u.active
       and u.role in ('sales_rep', 'team_leader')
       and (
         (me.role = 'sales_rep' and u.id = me.id)
         or (me.role = 'team_leader' and (u.id = me.id or u.team_leader_id = me.id))
         or (me.role = 'supervisor' and (u.id = me.id or coalesce(u.region_id, o.region_id) = my_reg))
         or me.role = 'admin'
       )
  )
  select jsonb_build_object(
    'totalGiven', coalesce(sum(v.given), 0),
    'available', coalesce(sum(v.remaining), 0),
    'scanned', coalesce(sum(v.registered), 0),
    'returned', coalesce(sum(v.returned), 0),
    'damaged', coalesce(sum(v.damaged), 0),
    'scope', case me.role
      when 'sales_rep' then 'Your cards'
      when 'team_leader' then 'Your outlet'
      when 'supervisor' then 'Your region'
      else 'Across your scope'
    end
  )
    into result
    from scope s
    left join public.v_rep_stock_stats v on v.user_id = s.id;

  return result;
end;
$$;

grant execute on function public.scope_stock_stats() to authenticated;

do $$
begin
  raise notice 'v100 OK: a scanned pool card is the scanner''s; scope totals for every role.';
end $$;
