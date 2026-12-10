-- =============================================================================
-- v43: what the app needs to answer without exposing tables
--
-- RLS lets a sales rep read only his own stock rows, so the app could not tell
-- whether a scanned card belonged to someone else, and its "not yours" counter was
-- always zero. These functions answer from the server side.
--
-- Run after v42. Safe to re-run.
-- =============================================================================

-- Who holds this card? Returns only what the caller may know.
create or replace function public.card_owner(p_iccid text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me    public.users;
  unit  public.stock_units;
  owner public.users;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  select * into unit from public.stock_units where iccid = p_iccid limit 1;

  -- Not in inventory: say so rather than "not yours".
  if unit.id is null then
    return jsonb_build_object('found', false, 'yours', false, 'assigned_to', null, 'status', null);
  end if;

  select * into owner from public.users where id = unit.holder_user_id;

  return jsonb_build_object(
    'found', true,
    'yours', unit.holder_user_id = me.id,
    'assigned_to', coalesce(owner.full_name, owner.username),
    'status', unit.status
  );
end;
$$;

grant execute on function public.card_owner(text) to authenticated;

-- How many scans by this rep were of other reps' cards.
create or replace function public.my_not_mine_count()
returns integer
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select count(*)::int
    from public.scans sc
    join public.stock_units su on su.iccid = sc.iccid
   where sc.sales_rep_id = (select id from public.current_app_user())
     and su.holder_user_id is not null
     and su.holder_user_id <> (select id from public.current_app_user());
$$;

grant execute on function public.my_not_mine_count() to authenticated;

-- A rep reports his own card as damaged or returned.
create or replace function public.report_card(
  p_identifier text,
  p_status text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me   public.users;
  unit public.stock_units;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if p_status not in ('damaged', 'returned') then
    raise exception 'Status must be damaged or returned' using errcode = '22023';
  end if;
  if p_reason is null or btrim(p_reason) = '' then
    raise exception 'A reason is required' using errcode = '22023';
  end if;

  select * into unit from public.stock_units
   where iccid = p_identifier or imsi = p_identifier
   limit 1;

  if unit.id is null then
    raise exception 'That card is not in inventory' using errcode = '22023';
  end if;
  if unit.holder_user_id is distinct from me.id then
    raise exception 'That card is not yours' using errcode = '42501';
  end if;
  if unit.status <> 'issued' then
    raise exception 'That card is already %', unit.status using errcode = '22023';
  end if;

  update public.stock_units
     set status = p_status::public.stock_status,
         holder_user_id = null,
         holder_outlet_id = null
   where id = unit.id;

  return jsonb_build_object('ok', true, 'status', p_status);
end;
$$;

grant execute on function public.report_card(text, text, text) to authenticated;

do $$
begin
  if to_regprocedure('public.card_owner(text)') is null then
    raise exception 'v43 incomplete: card_owner() missing';
  end if;
  raise notice 'v43 OK: the app can ask who holds a card.';
end $$;
