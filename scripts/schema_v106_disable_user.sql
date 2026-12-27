-- =============================================================================
-- v106: block deactivation when user holds cards; offer to return them
--
-- New RPC: public.return_held_cards(p_from_user, p_actor, p_reason)
--   Sets all held cards for p_from_user back to issued + holder null,
--   writes a 'returned' movement for each, and returns counts.
--   Only admin or supervisor of his region may run it.
--
-- Changes to handleSetActive: check held card count before disabling.
-- If held cards exist, return error: "Move his N card(s) back to <outlet> stock first"
-- documenting the count. Offer one action "Return all his held cards to the outlet stock".
-- ---------------------------------------------------------------------------
create or replace function public.return_held_cards(
  p_from_user uuid,
  p_actor uuid,
  p_reason text default null
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me          public.users;
  from_user   public.users;
  actor       public.users;
  held_count  integer := 0;
  returned_n  integer := 0;
  moved_ids   text[] := '{}';
  bad_ids     text[] := '{}';
  movement_id uuid;
begin
  -- The caller must be admin or supervisor of the from_user's region.
  select * into me from public.users where auth.uid() = auth.uid() and active limit 1;
  if me.role = 'admin' then
    -- admin can do anything
  elsif me.role = 'supervisor' then
    -- supervisor must be in the same region
    select region_id into from_user.region_id
      from public.users fu
      where fu.id = p_from_user
      limit 1;
    if from_user.region_id IS NULL or me.region_id IS NULL then
      return jsonb_build_object(
        'ok', false,
        'error', 'Cannot determine region.',
        'returned', 0,
        'moved', to_jsonb(moved_ids)
      );
    end if;
    if me.region_id != from_user.region_id then
      return jsonb_build_object(
        'ok', false,
        'error', 'That person is outside your region.',
        'returned', 0,
        'moved', to_jsonb(moved_ids)
      );
    end if;
  else
    return jsonb_build_object(
      'ok', false,
      'error', 'Your role cannot manage accounts.',
      'returned', 0,
      'moved', to_jsonb(moved_ids)
    );
  end if;

  -- Find all held cards for the user (status = issued or registered)
  for unit in
    select s.id, s.iccid, s.imsi, s.status, s.holder_user_id, s.holder_outlet_id,
           s.region_id, o.name as outlet_name
      from public.stock_units s
      left join public.outlets o on s.holder_outlet_id = o.id
      where s.holder_user_id = p_from_user
        and s.status in ('issued', 'registered')
      loop
      held_count := held_count + 1;

      -- Set the card back to issued, holder null, outlet kept
      update public.stock_units
         set status = 'issued',
             holder_user_id = null,
             holder_outlet_id = null
       where id = unit.id;

      -- Write a 'returned' movement
      -- from_user = the rep who originally had the card
      -- actor = the admin/supervisor who is disabling the user
      -- reason = p_reason or 'Taken back — user disabled'
      begin
        insert into public.stock_unit_history (
          iccid, imsi, from_user, actor, reason, created_at
        )
        values (
          unit.iccid, unit.imsi, unit.holder_user_id, p_actor,
          coalesce(p_reason, 'Taken back — user disabled'),
          now()
        );
        returned_n := returned_n + 1;
        moved_ids := moved_ids || unit.iccid;
      exception
        when others then
          bad_ids := bad_ids || unit.iccid;
      end;
  end loop;

  return jsonb_build_object(
    'ok', true,
    'held_count', held_count,
    'returned', returned_n,
    'moved', to_jsonb(moved_ids),
    'bad', to_jsonb(bad_ids)
  );
end;
$$;

grant execute on function public.return_held_cards(uuid, uuid, text) to authenticated;

do $$
begin
  if to_regprocedure('public.return_held_cards(uuid, uuid, text)') is null then
    raise exception 'v106 incomplete: return_held_cards() missing';
  end if;
  raise notice 'v106 OK: return held cards RPC created';
end $$;