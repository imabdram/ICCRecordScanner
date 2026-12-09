// Simulates a v19-era inventory (no imsi column) and proves v22 repairs it.
import { PGlite } from '@electric-sql/pglite';
import { readFileSync } from 'node:fs';

const db = await PGlite.create();
await db.exec(`
  create role anon nologin; create role authenticated nologin;
  create role service_role nologin bypassrls;
  create schema if not exists auth;
  create table auth.users (id uuid primary key default gen_random_uuid(), email text unique, confirmation_token text not null default '');
  create or replace function auth.uid() returns uuid language sql stable
  as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid; $$;
  grant usage on schema public, auth to anon, authenticated, service_role;
`);

for (const f of [
  '../scripts/schema_v2_greenfield.sql',
  '../scripts/seed_v2.sql',
  '../scripts/schema_v5_login_only.sql',
  '../scripts/schema_v10_vouchers.sql',
  '../scripts/schema_v11_supervisor_region.sql',
  '../scripts/schema_v12_region_scope.sql',
  '../scripts/schema_v13_user_region.sql',
]) {
  await db.exec(readFileSync(f, 'utf8'));
}

// A v19-era pair of tables: no imsi, iccid NOT NULL.
await db.exec(`
  do $$ begin
    if not exists (select 1 from pg_type where typname = 'stock_status') then
      create type public.stock_status as enum ('in_stock','issued','registered','returned','damaged');
    end if;
  end $$;

  create table public.stock_batches (
    id uuid primary key default gen_random_uuid(),
    code text not null unique,
    iccid_from text not null, iccid_to text not null,
    quantity integer not null,
    received_at date not null default current_date,
    note text,
    created_by uuid,
    created_at timestamptz not null default now()
  );

  create table public.stock_units (
    id uuid primary key default gen_random_uuid(),
    iccid text not null unique,
    batch_id uuid references public.stock_batches(id),
    status public.stock_status not null default 'in_stock',
    holder_user_id uuid references public.users(id) on delete set null,
    holder_outlet_id uuid references public.outlets(id) on delete set null,
    region_id uuid references public.regions(id) on delete set null,
    scan_id uuid,
    updated_at timestamptz not null default now()
  );

  create table public.stock_movements (
    id bigserial primary key,
    unit_id uuid not null references public.stock_units(id) on delete cascade,
    iccid text not null,
    from_status public.stock_status,
    to_status public.stock_status not null,
    from_user_id uuid, to_user_id uuid,
    from_outlet_id uuid, to_outlet_id uuid,
    actor_id uuid, actor_name text, reason text,
    created_at timestamptz not null default now()
  );
`);

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

const before = (await db.query(`
  select count(*)::int as n from information_schema.columns
   where table_schema='public' and table_name='stock_units' and column_name='imsi'
`)).rows[0].n;
ok('before the repair, stock_units has no imsi', before === 0, String(before));

await db.exec(readFileSync('../scripts/schema_v22_inventory_repair.sql', 'utf8'));

const after = (await db.query(`
  select count(*)::int as n from information_schema.columns
   where table_schema='public' and table_name='stock_units' and column_name='imsi'
`)).rows[0].n;
ok('after the repair, imsi exists', after === 1, String(after));

const mov = (await db.query(`
  select count(*)::int as n from information_schema.columns
   where table_schema='public' and table_name='stock_movements' and column_name='imsi'
`)).rows[0].n;
ok('stock_movements.imsi exists', mov === 1, String(mov));

// An IMSI-only card can now be stored.
const batch = (await db.query(`
  insert into public.stock_batches (code, iccid_from, iccid_to, quantity)
  values ('R1', '63790001057985', '63790001058184', 200) returning id
`)).rows[0].id;

let stored = true;
try {
  await db.query(`
    insert into public.stock_units (imsi, batch_id, status)
    values ('63790001057985', $1, 'in_stock')
  `, [batch]);
} catch (e) {
  stored = false;
}
ok('an IMSI-only card can be inserted after the repair', stored);

// Running it twice must not fail.
let again = true;
try {
  await db.exec(readFileSync('../scripts/schema_v22_inventory_repair.sql', 'utf8'));
} catch (e) {
  again = false;
}
ok('the repair is idempotent', again);

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} repair checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
