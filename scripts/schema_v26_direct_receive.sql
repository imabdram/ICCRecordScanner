-- =============================================================================
-- v26: team leaders receive stock directly (requests temporarily off)
--
-- Approval was needed so an admin could vet what a leader claimed. For now the
-- leader enters his own deliveries and the cards land in his stock-in immediately.
-- The request workflow is untouched and can be switched back on.
--
-- Run after v25. Safe to re-run.
-- =============================================================================

create or replace function public.receive_stock(
  p_code text,
  p_from text,
  p_to text,
  p_quantity integer,
  p_note text default null,
  p_kind text default 'iccid'
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me      public.users;
  my_out  public.outlets;
  batch   uuid;
  width   integer;
  start_n numeric;
  end_n   numeric;
  span    numeric;
  made    integer;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  -- An admin stocks the warehouse; a team leader or supervisor stocks himself.
  if me.role not in ('admin', 'team_leader', 'supervisor') then
    raise exception 'Your role cannot receive stock' using errcode = '42501';
  end if;
  if me.role <> 'admin' and me.outlet_id is null then
    raise exception 'Your account has no outlet assigned' using errcode = '42501';
  end if;

  select * into my_out from public.outlets where id = me.outlet_id;

  if p_kind not in ('iccid', 'imsi') then
    raise exception 'Kind must be iccid or imsi' using errcode = '22023';
  end if;
  if p_from !~ '^[0-9]+$' or p_to !~ '^[0-9]+$' then
    raise exception 'The range must be digits' using errcode = '22023';
  end if;
  if length(p_from) <> length(p_to) then
    raise exception 'Start and end must have the same number of digits' using errcode = '22023';
  end if;

  width   := length(p_from);
  start_n := p_from::numeric;
  end_n   := p_to::numeric;
  span    := end_n - start_n + 1;

  if span <= 0 then
    raise exception 'The end value is before the start' using errcode = '22023';
  end if;
  if span > 100000 then
    raise exception 'A single delivery cannot exceed 100,000 cards' using errcode = '22023';
  end if;

  insert into public.stock_batches (code, iccid_from, iccid_to, quantity, note, created_by)
  values (p_code, p_from, p_to, span::int, p_note, me.id)
  returning id into batch;

  if p_kind = 'iccid' then
    insert into public.stock_units (iccid, batch_id, status, holder_user_id, holder_outlet_id, region_id)
    select lpad((start_n + g)::text, width, '0'), batch,
           case when me.role = 'admin' then 'in_stock'::public.stock_status else 'issued'::public.stock_status end,
           case when me.role = 'admin' then null else me.id end,
           case when me.role = 'admin' then null else me.outlet_id end,
           case when me.role = 'admin' then null else coalesce(me.region_id, my_out.region_id) end
      from generate_series(0, (span - 1)::int) g
    on conflict (iccid) do nothing;
  else
    insert into public.stock_units (imsi, batch_id, status, holder_user_id, holder_outlet_id, region_id)
    select lpad((start_n + g)::text, width, '0'), batch,
           case when me.role = 'admin' then 'in_stock'::public.stock_status else 'issued'::public.stock_status end,
           case when me.role = 'admin' then null else me.id end,
           case when me.role = 'admin' then null else me.outlet_id end,
           case when me.role = 'admin' then null else coalesce(me.region_id, my_out.region_id) end
      from generate_series(0, (span - 1)::int) g
    on conflict (imsi) do nothing;
  end if;

  select count(*) into made from public.stock_units where batch_id = batch;
  return made;
end;
$$;

grant execute on function public.receive_stock(text, text, text, integer, text, text) to authenticated;

do $$
begin
  raise notice 'v26 OK: team leaders can receive stock directly.';
end $$;
