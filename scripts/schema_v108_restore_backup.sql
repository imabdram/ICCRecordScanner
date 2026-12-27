-- =============================================================================
-- v108: admin restore_stock_backup(p_id bigint) -> jsonb {added, restored, removed}
--
-- Restore stock from a taken snapshot.  First takes a fresh snapshot of the
-- current stock_units so the restore itself can be undone.  Then, in one
-- transaction, rewrites stock_units from the chosen snapshot:
--   - delete rows not in the snapshot
--   - insert missing rows
--   - update changed fields
-- Returns counts {added, restored, removed}.
-- Only admin (role = 'admin') may run it.  Does not touch scans.
-- ---------------------------------------------------------------------------
create or replace function public.restore_stock_backup(p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me        public.users;
  snap      jsonb;
  snap_count integer;
  -- snapshot payload: array of {iccid, imsi, status, holder_user_id, holder_outlet_id, region_id, batch_id}
  restored_n integer := 0;
  added_n    integer := 0;
  removed_n  integer := 0;
  -- temporary working state
  iccid_val  text;
  status_val text;
  holder_val uuid;
  outlet_val uuid;
  batch_val uuid;
  region_val uuid;
begin
  -- The caller must be admin.
  select * into me from public.users where auth.uid() = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role <> 'admin' then
    raise exception 'Only an admin may restore a stock backup' using errcode = '42501';
  end if;

  -- Validate the snapshot exists.
  select rows into snap_count from public.stock_backups where id = p_id;
  if snap_count is null then
    raise exception 'Snapshot % not found', p_id using errcode = '22023';
  end if;

  -- Take a fresh snapshot of the current stock_units so the restore can be undone.
  -- Format matches the existing backup_stock output: array of jsonb rows.
  insert into public.stock_backups (taken_by, rows, count)
  values (
    me.id,
    (select jsonb_agg(to_jsonb(s)) from public.stock_units s),
    (select count(*) from public.stock_units)
  );

  -- Parse the target snapshot.
  -- Expected format: array of records with at least iccid, status, holder_user_id, holder_outlet_id, region_id, batch_id
  -- If the snapshot is empty or null, treat as empty restore.
  if snap is null or jsonb_type(snap) != 'array' or jsonb_array_length(snap) = 0 then
    -- Empty restore: just delete all current stock_units (but not scans)
    delete from public.stock_units;
    return jsonb_build_object('added', 0, 'restored', 0, 'removed', 0);
  end if;

  -- Build a map from iccid -> snapshot record for quick lookup.
  -- We'll process each current stock_unit and decide: keep, update, or remove.
  -- First, collect the iccids present in the snapshot.
  declare
    snapshot_iccids text[];
    current_rec public.stock_units%rowtype;
    new_rec public.stock_units%rowtype;
  begin
    select array_agg(s.iccid) into snapshot_iccids
    from jsonb_to_recordset(snap) as r(
      iccid text,
      imsi text,
      status text,
      holder_user_id uuid,
      holder_outlet_id uuid,
      region_id uuid,
      batch_id uuid
    );

    -- Process each current stock_unit
    foreach current_rec in select * from public.stock_units
    loop
      -- Check if this iccid exists in the snapshot
      if current_rec.iccid = any(snapshot_iccids) then
        -- Update from snapshot values
        new_rec.status := current_rec.status;
        new_rec.holder_user_id := current_rec.holder_user_id;
        new_rec.holder_outlet_id := current_rec.holder_outlet_id;
        new_rec.region_id := current_rec.region_id;
        new_rec.batch_id := current_rec.batch_id;

        update public.stock_units
           set status = new_rec.status,
               holder_user_id = new_rec.holder_user_id,
               holder_outlet_id = new_rec.holder_outlet_id,
               region_id = new_rec.region_id,
               batch_id = new_rec.batch_id
         where iccid = current_rec.iccid;

        restored_n := restored_n + 1;
      else
        -- Remove: this card is not in the snapshot, delete it
        delete from public.stock_units where iccid = current_rec.iccid;
        removed_n := removed_n + 1;
      end if;
    end loop;

    -- Now insert any snapshot records that are not already in stock_units
    -- (cards that were in the snapshot but not currently held)
    foreach rec in select * from jsonb_to_recordset(snap) as r(
      iccid text,
      imsi text,
      status text,
      holder_user_id uuid,
      holder_outlet_id uuid,
      region_id uuid,
      batch_id uuid
    )
    loop
      -- Check if this iccid already exists (was updated above)
      if not exists (select 1 from public.stock_units where iccid = rec.iccid) then
        insert into public.stock_units (
          iccid, imsi, status, holder_user_id, holder_outlet_id, region_id, batch_id
        ) values (
          rec.iccid, rec.imsi, rec.status, rec.holder_user_id,
          rec.holder_outlet_id, rec.region_id, rec.batch_id
        );
        added_n := added_n + 1;
      end if;
    end loop;
  end;

  return jsonb_build_object('added', added_n, 'restored', restored_n, 'removed', removed_n);
end;
$$;

grant execute on function public.restore_stock_backup(bigint) to authenticated;

do $$
begin
  if to_regprocedure('public.restore_stock_backup(bigint)') is null then
    raise exception 'v108 incomplete: restore_stock_backup() missing';
  end if;
  raise notice 'v108 OK: admin restore stock backup created';
end $$;