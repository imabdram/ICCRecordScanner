-- =============================================================================
-- v110: loading a batch by ICCID (Paste list / Batch file / From-To / search) now
-- fills in the IMSI derived from the ICCID, like the other load paths do.
--
-- receive_stock_list(p_kind = 'iccid') inserted only iccid, so the stock table and
-- the Assign dialog showed an empty IMSI. Now:
--   - each inserted ICCID card gets iccid_to_imsi(iccid) when that IMSI is free;
--   - if the derived IMSI already belongs to another card, imsi stays null
--     (unique stock_units_imsi_key) — the card is still loaded;
--   - two cards in the same list that derive the same IMSI: only the first gets it;
--   - existing ICCID-only cards with imsi null are backfilled the same way.
-- Loading by IMSI is unchanged (iccid stays null there).
--
-- Numbered v110: v106-v109 are in use by the requests/backlog round.
-- Run after v109 (or after v105 if the backlog round is not applied yet). Safe to re-run.
-- =============================================================================

create or replace function public.receive_stock_list(
  p_code text,
  p_kind text,
  p_ids text[]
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
  made    integer;
  v_id    text;
  ids     text[] := '{}';
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role not in ('team_leader', 'supervisor') then
    raise exception 'Only a team leader or a supervisor receives stock' using errcode = '42501';
  end if;
  if me.outlet_id is null then
    raise exception 'Your account has no outlet assigned' using errcode = '42501';
  end if;
  if p_kind not in ('iccid', 'imsi') then
    raise exception 'Kind must be iccid or imsi' using errcode = '22023';
  end if;
  if p_ids is null or array_length(p_ids, 1) is null then
    raise exception 'Give at least one identifier' using errcode = '22023';
  end if;
  if array_length(p_ids, 1) > 200 then
    raise exception 'A single load is limited to 200 cards (you gave %). Split the batch.',
      array_length(p_ids, 1) using errcode = '22023';
  end if;

  select * into my_out from public.outlets where id = me.outlet_id;

  foreach v_id in array p_ids loop
    v_id := btrim(v_id);
    if v_id = '' then continue; end if;
    if v_id !~ '^[0-9]+$' then
      raise exception '% is not a number', v_id using errcode = '22023';
    end if;

    if p_kind = 'iccid' and not public.iccid_is_valid(v_id) then
      raise exception 'ICCID % is not a 20-digit number starting 89 with a valid check digit',
        v_id using errcode = '22023';
    end if;
    if p_kind = 'imsi' and not public.imsi_is_valid(v_id) then
      raise exception 'IMSI % has % digits; it must be exactly 15.',
        v_id, length(v_id) using errcode = '22023';
    end if;

    if not (v_id = any (ids)) then
      ids := ids || v_id;
    end if;
  end loop;

  if array_length(ids, 1) is null then
    raise exception 'No valid identifiers in the list' using errcode = '22023';
  end if;

  insert into public.stock_batches (code, iccid_from, iccid_to, quantity, note, created_by)
  values (p_code, ids[1], ids[array_length(ids, 1)], array_length(ids, 1), 'list', me.id)
  returning id into batch;

  -- always the outlet's pool
  if p_kind = 'iccid' then
    with src as (
      select v, public.iccid_to_imsi(v) as imsi
        from unnest(ids) v
    ),
    ranked as (
      select v, imsi,
             row_number() over (partition by imsi order by v) as rn
        from src
       where imsi is not null
    )
    insert into public.stock_units (iccid, imsi, batch_id, status, holder_outlet_id, region_id)
    select r.v,
           case when r.rn = 1
                 and not exists (select 1 from public.stock_units x where x.imsi = r.imsi)
                then r.imsi else null end,
           batch, 'issued'::public.stock_status, me.outlet_id,
           coalesce(me.region_id, my_out.region_id)
      from ranked r
    on conflict (iccid) do nothing;

    -- backfill existing cards loaded by ICCID before this migration
    with cand as (
      select u.id, public.iccid_to_imsi(u.iccid) as imsi
        from public.stock_units u
       where u.imsi is null and u.iccid is not null
    ),
    ranked as (
      select id, imsi, row_number() over (partition by imsi order by id) as rn
        from cand
       where imsi is not null
    )
    update public.stock_units u
       set imsi = r.imsi
      from ranked r
     where u.id = r.id
       and r.rn = 1
       and not exists (select 1 from public.stock_units x where x.imsi = r.imsi);
  else
    insert into public.stock_units (imsi, batch_id, status, holder_outlet_id, region_id)
    select v, batch, 'issued'::public.stock_status, me.outlet_id,
           coalesce(me.region_id, my_out.region_id)
      from unnest(ids) v
    on conflict (imsi) do nothing;
  end if;

  select count(*) into made from public.stock_units where batch_id = batch;
  return made;
end;
$$;

grant execute on function public.receive_stock_list(text, text, text[]) to authenticated;

do $$
begin
  raise notice 'v110 OK: loading by ICCID fills the derived IMSI.';
end $$;
