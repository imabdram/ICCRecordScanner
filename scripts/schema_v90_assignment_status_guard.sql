-- v90: prevent duplicate and invalid card assignments
-- Run after schema_v89_integrity_guards.sql.

create or replace function public.stock_assignment_status_guard()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  -- A card may be assigned only while it is available issued stock.
  if new.holder_user_id is distinct from old.holder_user_id
     and new.holder_user_id is not null
     and new.status <> 'issued' then
    raise exception 'Only issued cards can be assigned; current status is %', new.status
      using errcode = '22023';
  end if;

  -- A holder cannot be replaced directly. Return first, then resolve fixed,
  -- then make a new assignment.
  if new.holder_user_id is distinct from old.holder_user_id
     and new.holder_user_id is not null
     and (old.status <> 'issued' or old.holder_user_id is not null) then
    raise exception 'This card is already assigned; return and resolve it before reassignment'
      using errcode = '23514';
  end if;
  return new;
end;
$$;

drop trigger if exists stock_assignment_status_guard on public.stock_units;
create trigger stock_assignment_status_guard
before update on public.stock_units for each row
execute function public.stock_assignment_status_guard();

do $$ begin
  raise notice 'v90 OK: only issued unassigned cards can be assigned';
end $$;
