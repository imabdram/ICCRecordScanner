// Receiving a pasted list of identifiers.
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
  '../scripts/schema_v18_require_team_leader.sql',
  '../scripts/schema_v19_inventory.sql',
  '../scripts/schema_v20_stock_requests.sql',
  '../scripts/schema_v21_issue_by_identifier.sql',
  '../scripts/schema_v22_inventory_repair.sql',
  '../scripts/schema_v23_assignment_history.sql',
  '../scripts/schema_v24_request_requester.sql',
  '../scripts/schema_v25_bulk_pairing_writeoff.sql',
  '../scripts/schema_v26_direct_receive.sql',
  '../scripts/schema_v27_receive_list.sql',
]) {
  try {
    await db.exec(readFileSync(f, 'utf8'));
  } catch (e) {
    console.log('FAIL loading ' + f + ': ' + String(e.message).split('\n')[0]);
    await db.close();
    process.exit(1);
  }
}

const outlet = (await db.query(`select id, region_id from public.outlets order by name limit 1`)).rows[0];
const authId = (await db.query(`insert into auth.users (email) values ('lead@sim.local') returning id`)).rows[0].id;
const leaderId = (await db.query(`
  insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id)
  values ($1,'lead','Lead','team_leader',$2,$3) returning id
`, [authId, outlet.id, outlet.region_id])).rows[0].id;

const as = async (fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// three identifiers, one duplicated
const made = await as(async () =>
  (await db.query(
    `select public.receive_stock_list('L1', 'iccid', array['89252637990000003001','89252637990000003002','89252637990000003001']) as n`,
  )).rows[0].n);
ok('a pasted list creates the cards', Number(made) === 2, String(made));

const held = (await db.query(
  `select count(*)::int as n from public.stock_units where holder_user_id = $1`, [leaderId],
)).rows[0].n;
ok('they land in the leader stock', held === 2, String(held));

// duplicates across deliveries are ignored
const again = await as(async () =>
  (await db.query(
    `select public.receive_stock_list('L2', 'iccid', array['89252637990000003001','89252637990000003003']) as n`,
  )).rows[0].n);
ok('an existing card is skipped, the new one is added', Number(again) === 1, String(again));

// non-numeric refused
let refused = false;
try {
  await as(async () =>
    db.query(`select public.receive_stock_list('L3', 'iccid', array['89abc'])`));
} catch (e) { refused = /numeric/i.test(e.message); }
ok('a non-numeric identifier is refused', refused);

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} list-receive checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
