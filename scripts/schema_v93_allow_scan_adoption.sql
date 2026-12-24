-- v93: allow reconciliation adoption to assign a previously unassigned stock card
create or replace function public.stock_assignment_status_guard()
returns trigger language plpgsql security definer
set search_path = public, pg_temp as $$
begin
  -- Adoption is safe only when the card had no holder and is linked to a scan.
  if new.holder_user_id is distinct from old.holder_user_id
     and new.holder_user_id is not null
     and new.status <> 'issued'
     and not (old.holder_user_id is null and old.scan_id is null and new.scan_id is not null) then
    raise exception 'Only issued cards can be assigned; current status is %', new.status
      using errcode = '22023';
  end if;

  if new.holder_user_id is distinct from old.holder_user_id
     and new.holder_user_id is not null
     and not (old.holder_user_id is null and old.scan_id is null and new.scan_id is not null)
     and (old.status <> 'issued' or old.holder_user_id is not null) then
    raise exception 'This card is already assigned; return and resolve it before reassignment'
      using errcode = '23514';
  end if;
  return new;
end;
$$;

drop trigger if exists stock_assignment_status_guard on public.stock_units;
create trigger stock_assignment_status_guard before update on public.stock_units
for each row execute function public.stock_assignment_status_guard();
