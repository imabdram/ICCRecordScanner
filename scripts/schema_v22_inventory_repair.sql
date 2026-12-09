-- =============================================================================
-- v22: repair the inventory tables created before IMSI existed
--
-- v19 used "create table if not exists", which does nothing to a table that is
-- already there. So a database that ran the earlier v19 has no stock_units.imsi,
-- and every IMSI path fails with: column "imsi" does not exist.
--
-- Idempotent: safe to run on a repaired database too.
-- =============================================================================

-- stock_units.imsi
alter table public.stock_units add column if not exists imsi text;
create unique index if not exists stock_units_imsi_key on public.stock_units (imsi);

-- a card may be ICCID-only, IMSI-only, or both
alter table public.stock_units alter column iccid drop not null;

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'stock_needs_identifier'
  ) then
    alter table public.stock_units
      add constraint stock_needs_identifier check (iccid is not null or imsi is not null);
  end if;
end $$;

-- stock_movements.imsi
alter table public.stock_movements add column if not exists imsi text;

-- the audit trigger writes whichever identifier exists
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
    from_outlet_id, to_outlet_id, actor_id, actor_name
  ) values (
    new.id, new.iccid, new.imsi, old.status, new.status, old.holder_user_id, new.holder_user_id,
    old.holder_outlet_id, new.holder_outlet_id, me.id, me.full_name
  );

  return new;
end;
$$;

do $$
begin
  if not exists (
    select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'stock_units' and column_name = 'imsi'
  ) then
    raise exception 'v22 failed: stock_units.imsi still missing';
  end if;
  raise notice 'v22 OK: stock_units.imsi and stock_movements.imsi are present.';
end $$;
