-- =============================================================================
-- v36: delete a batch from inventory
--
-- A wrong load (a mistyped range, a duplicate file) has to be undoable. Deleting a
-- batch removes its cards, their movements and the batch row, in one transaction.
--
-- Cards that were already scanned are protected unless p_force is true, because
-- deleting them would orphan a customer's registration.
--
-- Run after v35. Safe to re-run.
-- =============================================================================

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

  select count(*) into total_n from public.stock_units where batch_id = p_batch;
  select count(*) into scanned_n
    from public.stock_units
   where batch_id = p_batch and status in ('registered', 'damaged', 'returned');

  if scanned_n > 0 and not p_force then
    raise exception 'That batch has % card(s) already scanned or written off. Confirm the force delete to remove it anyway.', scanned_n
      using errcode = '22023';
  end if;

  delete from public.stock_movements
   where unit_id in (select id from public.stock_units where batch_id = p_batch);

  delete from public.stock_units where batch_id = p_batch;
  delete from public.stock_batches where id = p_batch;

  return jsonb_build_object('deleted', total_n, 'scanned', scanned_n);
end;
$$;

grant execute on function public.delete_stock_batch(uuid, boolean) to authenticated;

do $$
begin
  if to_regprocedure('public.delete_stock_batch(uuid,boolean)') is null then
    raise exception 'v36 incomplete: delete_stock_batch() missing';
  end if;
  raise notice 'v36 OK: a batch can be deleted.';
end $$;
