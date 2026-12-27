-- =============================================================================
-- v107: refuse delete when batch has registered cards
--
-- The existing delete_stock_batch allows p_force to override any protected cards.
-- Registered cards must never be deleted automatically: for everyone, no force
-- bypass.  Issued and damaged cards may still be deleted as before.
-- ---------------------------------------------------------------------------
create or replace function public.delete_stock_batch(p_batch uuid, p_force boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me         public.users;
  batch      public.stock_batches;
  total_n    integer;
  scanned_n  integer;
  registered_n integer;
  bad_ids    text[] := '{}';
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;

  select * into batch from public.stock_batches where id = p_batch;
  if batch.id is null then
    raise exception 'That batch does not exist' using errcode = '22023';
  end if;
  if me.role <> 'admin' and batch.created_by is distinct from me.id then
    raise exception 'You can only delete a batch you loaded' using errcode = '42501';
  end if;

  -- Count total cards and registered cards in the batch
  select count(*) into total_n from public.stock_units where batch_id = p_batch;
  select count(*) into registered_n
    from public.stock_units
   where batch_id = p_batch and status = 'registered';

  -- Refuse the delete when any card in the batch is 'registered'
  -- for everyone — no force bypass.
  if registered_n > 0 then
    raise exception 'This batch has % card(s) registered (cannot be deleted). Remove those cards from the batch or delete them one at a time.',
      registered_n
      using errcode = '22023';
  end if;

  -- Optional force delete: allow deleting when there are scanned/damaged/returned cards
  -- but only if there are no registered cards (checked above).
  if p_force then
    -- Count scanned/damaged/returned for the error message
    select count(*) into scanned_n
      from public.stock_units
     where batch_id = p_batch
       and status in ('registered', 'damaged', 'returned');
    raise notice 'Force deleting batch with % card(s) that are not registered', scanned_n;
  end if;

  -- Delete movements, units, and batch in one transaction
  delete from public.stock_movements
   where unit_id in (select id from public.stock_units where batch_id = p_batch);

  delete from public.stock_units where batch_id = p_batch;
  delete from public.stock_batches where id = p_batch;

  return jsonb_build_object('deleted', total_n, 'scanned', 0);
end;
$$;

grant execute on function public.delete_stock_batch(uuid, boolean) to authenticated;

do $$
begin
  if to_regprocedure('public.delete_stock_batch(uuid,boolean)') is null then
    raise exception 'v107 incomplete: delete_stock_batch() missing';
  end if;
  raise notice 'v107 OK: registered cards block batch delete';
end $$;