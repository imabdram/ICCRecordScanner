// A scan of another rep's card moves it and shows on both sides.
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

async function mkUser(username, role, outletId, extras = {}) {
  const authId = (await db.query(`insert into auth.users (email) values ($1) returning id`,
    [`${username}@sim.local`])).rows[0].id;
  const id = (await db.query(`
    insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id, team_leader_id)
    values ($1,$2,$3,$4,$5,$6,$7) returning id
  `, [authId, username, username, role, outletId, extras.regionId ?? null, extras.leaderId ?? null])).rows[0].id;
  return { id, authId };
}

const leader = await mkUser('lead', 'team_leader', outlet.id, { regionId: outlet.region_id });
const y = await mkUser('rep_y', 'sales_rep', outlet.id, { leaderId: leader.id });
const x = await mkUser('rep_x', 'sales_rep', outlet.id, { leaderId: leader.id });

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// leader loads 3, assigns one to Y
await as(leader.authId, async () =>
  db.query("select public.receive_stock('L', '89252637990000006000', '89252637990000006002', 3, null, 'iccid')"));
await as(leader.authId, async () =>
  db.query(`select public.issue_stock_by_identifier($1, '{89252637990000006000}', null)`, [y.id]));

// X scans Y's card
await as(x.authId, async () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ('89252637990000006000', 'Mismatch', '0711234567', '0901234567')`));

const unit = (await db.query(
  `select status, holder_user_id, scanned_by, scan_id from public.stock_units
    where iccid = '89252637990000006000'`,
)).rows[0];
ok('the scanned card is registered', unit.status === 'registered', JSON.stringify(unit));
ok('the card moved to the scanner', unit.holder_user_id === x.id, JSON.stringify(unit));
ok('the scanner is recorded', unit.scanned_by === x.id, JSON.stringify(unit));

const yStats = (await db.query(
  `select given, remaining, registered from public.v_rep_stock_stats where user_id = $1`, [y.id],
)).rows[0];
ok("Y's remaining drops to 0", Number(yStats.remaining) === 0, JSON.stringify(yStats));

const xStats = (await db.query(
  `select held, registered from public.v_rep_stock_stats where user_id = $1`, [x.id],
)).rows[0];
ok("X's scanned count rises to 1", Number(xStats.registered) === 1, JSON.stringify(xStats));

// visible as a mismatch on Scan Records
const mismatch = (await db.query(
  `select scanned_by_name, assigned_to_name from public.v_scan_mismatch where iccid = '89252637990000006000'`,
)).rows[0];
ok('the scan is flagged as a mismatch', !!mismatch, JSON.stringify(mismatch));
ok('it names the scanner and the original rep',
   mismatch?.scanned_by_name === 'rep_x' && mismatch?.assigned_to_name === 'rep_y',
   JSON.stringify(mismatch));

// in both histories
const yHist = (await db.query(
  `select reason from public.v_rep_stock_history
    where (from_user_id = $1 or to_user_id = $1) and iccid = '89252637990000006000'`,
  [y.id],
)).rows;
const xHist = (await db.query(
  `select reason from public.v_rep_stock_history
    where (from_user_id = $1 or to_user_id = $1) and iccid = '89252637990000006000'`,
  [x.id],
)).rows;
ok("Y's history shows the card leaving", yHist.some((r) => r.reason === 'scanned by another rep'), JSON.stringify(yHist));
ok("X's history shows the card arriving", xHist.length >= 1, JSON.stringify(xHist));

// a normal scan by the holder is not a mismatch
await as(leader.authId, async () =>
  db.query(`select public.issue_stock_by_identifier($1, '{89252637990000006001}', null)`, [y.id]));
await as(y.authId, async () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ('89252637990000006001', 'Normal', '0711234567', '0901234567')`));

const normal = (await db.query(
  `select count(*)::int as n from public.v_scan_mismatch where iccid = '89252637990000006001'`,
)).rows[0].n;
ok('a normal scan is not flagged', normal === 0, String(normal));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} scan-stock checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
