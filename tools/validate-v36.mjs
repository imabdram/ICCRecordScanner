// Deleting a batch: own batches only, scanned cards need confirmation.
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
  '../scripts/schema_v28_rep_stats.sql',
  '../scripts/schema_v29_writeoff_scope.sql',
  '../scripts/schema_v30_scan_stock_link.sql',
  '../scripts/schema_v31_active_reps.sql',
  '../scripts/schema_v32_rep_history.sql',
  '../scripts/schema_v33_scan_assignments.sql',
  '../scripts/schema_v34_link_scans.sql',
  '../scripts/schema_v35_batches.sql',
  '../scripts/schema_v36_delete_batch.sql',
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
async function mk(username, role, outletId, tl = null) {
  const authId = (await db.query(`insert into auth.users (email) values ($1) returning id`, [`${username}@sim.local`])).rows[0].id;
  const id = (await db.query(
    `insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id, team_leader_id)
     values ($1,$2,$3,$4,$5,$6,$7) returning id`,
    [authId, username, username, role, outletId, outlet.region_id, tl])).rows[0].id;
  return { id, authId };
}
const leader = await mk('lead', 'team_leader', outlet.id);
const other = await mk('lead2', 'team_leader', outlet.id);
const rep = await mk('rep', 'sales_rep', outlet.id, leader.id);

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// two batches: one untouched, one with a scanned card
const first = await as(leader.authId, async () =>
  (await db.query(`select public.receive_stock_list('B1','iccid', array['89252637990000009001','89252637990000009002']) as n`)).rows[0].n);
ok('a batch is loaded', Number(first) === 2, String(first));

const batchId = (await db.query(
  `select batch_id from public.stock_units where iccid = '89252637990000009001'`)).rows[0].batch_id;

// deleting someone else's batch is refused
const otherBatch = await as(other.authId, async () =>
  (await db.query(`select public.receive_stock_list('B2','iccid', array['89252637990000009501']) as n`)).rows[0].n);
let refused = false;
const otherId = (await db.query(`select id from public.stock_batches where code = 'B2'`)).rows[0].id;
refused = false;
try {
  await as(leader.authId, () => db.query(`select public.delete_stock_batch($1)`, [otherId]));
} catch (e) { refused = /only delete a batch you loaded/i.test(e.message); }
ok("another leader's batch cannot be deleted", refused);

// a clean batch deletes
const clean = await as(leader.authId, async () =>
  (await db.query(`select public.delete_stock_batch($1) as r`, [batchId])).rows[0].r);
ok('the batch is deleted', Number(clean.deleted) === 2, JSON.stringify(clean));

const left = (await db.query(
  `select count(*)::int as n from public.stock_units where batch_id = $1`, [batchId])).rows[0].n;
ok('its cards are gone', left === 0, String(left));

const gone = (await db.query(`select count(*)::int as n from public.stock_batches where id = $1`, [batchId])).rows[0].n;
ok('the batch row is gone', gone === 0, String(gone));

// a batch with a scanned card needs force
await as(leader.authId, () =>
  db.query(`select public.receive_stock_list('B3','iccid', array['89252637990000009010','89252637990000009011'])`));
await as(leader.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, '{89252637990000009010}', null)`, [rep.id]));
await as(rep.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ('89252637990000009010','x','0711234567','0901234567')`));

const b3 = (await db.query(`select id from public.stock_batches where code = 'B3'`)).rows[0].id;

let blocked = false;
try {
  await as(leader.authId, () => db.query(`select public.delete_stock_batch($1, false)`, [b3]));
} catch (e) { blocked = /already scanned/i.test(e.message); }
ok('a scanned batch is protected', blocked);

const forced = await as(leader.authId, async () =>
  (await db.query(`select public.delete_stock_batch($1, true) as r`, [b3])).rows[0].r);
ok('force removes it anyway', Number(forced.deleted) === 2 && Number(forced.scanned) === 1, JSON.stringify(forced));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} delete-batch checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
