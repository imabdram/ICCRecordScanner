-- =============================================================================
-- v37: the movement log accepts an IMSI-only card
--
-- stock_movements.iccid was NOT NULL, but an IMSI batch has no ICCID until it is
-- derived or paired, so loading one failed with:
--   null value in column "iccid" of relation "stock_movements"
--
-- A movement now needs at least one identifier, not both.
--
-- Run after v36. Safe to re-run.
-- =============================================================================

alter table public.stock_movements alter column iccid drop not null;
alter table public.stock_movements add column if not exists imsi text;

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'stock_movements_needs_identifier'
  ) then
    alter table public.stock_movements
      add constraint stock_movements_needs_identifier
      check (iccid is not null or imsi is not null);
  end if;
end $$;

-- Keep the identifier that exists, so a row is never blank in the history.
create or replace function public.stock_units_audit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me public.users;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;

  if tg_op = 'INSERT' then
    insert into public.stock_movements (
      unit_id, iccid, imsi, from_status, to_status, to_user_id, to_outlet_id,
      actor_id, actor_name, reason
    ) values (
      new.id, new.iccid, new.imsi, null, new.status, new.holder_user_id, new.holder_outlet_id,
      me.id, me.full_name, 'received'
    );
    return new;
  end if;

  if new.status = old.status
     and new.holder_user_id is not distinct from old.holder_user_id
     and new.holder_outlet_id is not distinct from old.holder_outlet_id then
    return new;
  end if;

  insert into public.stock_movements (
    unit_id, iccid, imsi, from_status, to_status, from_user_id, to_user_id,
    from_outlet_id, to_outlet_id, actor_id, actor_name, reason
  ) values (
    new.id,
    coalesce(new.iccid, old.iccid),
    coalesce(new.imsi, old.imsi),
    old.status, new.status,
    old.holder_user_id, new.holder_user_id,
    old.holder_outlet_id, new.holder_outlet_id,
    me.id, me.full_name,
    case
      when new.status = 'registered' and new.holder_user_id is distinct from old.holder_user_id
        then 'scanned by another rep'
      else null
    end
  );

  return new;
end;
$$;

do $$
begin
  if exists (
    select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'stock_movements'
       and column_name = 'iccid' and is_nullable = 'NO'
  ) then
    raise exception 'v37 failed: stock_movements.iccid is still NOT NULL';
  end if;
  raise notice 'v37 OK: movements accept an IMSI-only card.';
end $$;
