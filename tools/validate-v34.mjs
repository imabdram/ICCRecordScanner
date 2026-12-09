// Loading a batch settles cards that were scanned before inventory existed.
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
const rep = await mk('rep', 'sales_rep', outlet.id, leader.id);

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

const ICCID = '89252637990000008001';

// 1. the rep scanned this card before it was ever in stock
await as(rep.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ($1, 'old scan', '0711234567', '0901234567')`, [ICCID]));

// 2. the leader later loads the batch containing it
await as(leader.authId, () =>
  db.query(`select public.receive_stock_list('B1', 'iccid', array[$1])`, [ICCID]));

// 3. reconcile
const linked = await as(leader.authId, async () =>
  (await db.query(`select public.link_scans_to_stock(array[$1]) as r`, [ICCID])).rows[0].r);

ok('one card is matched to its old scan', Number(linked.linked) === 1, JSON.stringify(linked));

const unit = (await db.query(
  `select status, scan_id, scanned_by from public.stock_units where iccid = $1`, [ICCID])).rows[0];
ok('the card is registered now', unit.status === 'registered', JSON.stringify(unit));
ok('the scan is attached', !!unit.scan_id, JSON.stringify(unit));
ok('the scanner is recorded', unit.scanned_by === rep.id, JSON.stringify(unit));

// 4. running it again is harmless
const again = await as(leader.authId, async () =>
  (await db.query(`select public.link_scans_to_stock(array[$1]) as r`, [ICCID])).rows[0].r);
ok('a second run changes nothing', Number(again.linked) === 0, JSON.stringify(again));

// 5. a card never scanned is reported, not linked
const OTHER = '89252637990000008002';
await as(leader.authId, () =>
  db.query(`select public.receive_stock_list('B2', 'iccid', array[$1])`, [OTHER]));
const none = await as(leader.authId, async () =>
  (await db.query(`select public.link_scans_to_stock(array[$1]) as r`, [OTHER])).rows[0].r);
ok('an unscanned card is left alone', Number(none.unmatched) === 1, JSON.stringify(none));

const still = (await db.query(`select status from public.stock_units where iccid = $1`, [OTHER])).rows[0];
ok('it stays issued', still.status === 'issued', JSON.stringify(still));

// 6. a sales rep cannot reconcile stock
let refused = false;
try {
  await as(rep.authId, () => db.query(`select public.link_scans_to_stock(null)`));
} catch (e) { refused = /role/i.test(e.message); }
ok('a rep cannot run the reconciliation', refused);

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} link-scan checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
