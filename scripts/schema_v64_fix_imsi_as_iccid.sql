-- =============================================================================
-- v64: repair cards whose ICCID column holds an IMSI
--
-- A load that treated 15-digit IMSIs as ICCIDs left stock_units rows like
--   iccid = '6379000105815', imsi = null
-- so the Assign picker showed an IMSI under the ICCID heading.
--
-- This derives the real ICCID for those rows, drops duplicates that already exist
-- under that ICCID (only when untouched), and leaves any remaining bad value as
-- NULL with the IMSI preserved.
--
-- Run after v63. Safe to re-run.
-- =============================================================================

-- IMSI -> ICCID, the verified rule: 892526379 + last ten digits + Luhn.
create or replace function public.imsi_to_iccid(p_imsi text)
returns text
language plpgsql
immutable
as $$
declare
  payload text;
  total   integer := 0;
  digit   integer;
  double  boolean := true;
  i       integer;
begin
  if p_imsi is null or p_imsi !~ '^[0-9]{10,17}$' then
    return null;
  end if;

  payload := '892526379' || right(p_imsi, 10);

  for i in reverse length(payload)..1 loop
    digit := substr(payload, i, 1)::integer;
    if double then
      digit := digit * 2;
      if digit > 9 then digit := digit - 9; end if;
    end if;
    total := total + digit;
    double := not double;
  end loop;

  return payload || ((10 - (total % 10)) % 10)::text;
end;
$$;

grant execute on function public.imsi_to_iccid(text) to authenticated, service_role;

-- 1. What is wrong.
select count(*) as cards_with_imsi_in_iccid
  from public.stock_units
 where iccid ~ '^6379[0-9]{11}$';

-- 2. Keep the value as the IMSI where it is missing.
update public.stock_units
   set imsi = iccid
 where iccid ~ '^6379[0-9]{11}$'
   and imsi is null;

-- 3. Give them the real ICCID where it is free.
update public.stock_units s
   set iccid = public.imsi_to_iccid(s.imsi)
 where s.iccid ~ '^6379[0-9]{11}$'
   and s.imsi is not null
   and public.imsi_to_iccid(s.imsi) is not null
   and not exists (
     select 1 from public.stock_units x
      where x.iccid = public.imsi_to_iccid(s.imsi) and x.id <> s.id
   );

-- 4. Duplicates: an untouched card whose ICCID already exists elsewhere.
delete from public.stock_units s
 where s.iccid ~ '^6379[0-9]{11}$'
   and s.imsi is not null
   and s.status = 'issued'
   and s.scan_id is null
   and s.holder_user_id is null
   and exists (
     select 1 from public.stock_units x
      where x.iccid = public.imsi_to_iccid(s.imsi) and x.id <> s.id
   );

-- 5. Anything still holding an IMSI as its ICCID keeps the IMSI only.
update public.stock_units
   set iccid = null
 where iccid ~ '^6379[0-9]{11}$'
   and imsi is not null;

-- 6. Result: should be 0.
select count(*) as cards_left_broken
  from public.stock_units
 where iccid ~ '^6379[0-9]{11}$';

do $$
begin
  raise notice 'v64 OK: IMSIs kept out of the ICCID column.';
end $$;
