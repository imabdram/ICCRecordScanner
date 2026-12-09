// A card held by IMSI is matched when a scan arrives with only its ICCID.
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
  '../scripts/schema_v37_movement_imsi.sql',
  '../scripts/schema_v38_scan_by_imsi.sql',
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
const admin = await mk('adm', 'admin', outlet.id);
const rep = await mk('rep', 'sales_rep', outlet.id, leader.id);

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

const IMSI = '637900001057985';
const ICCID = '89252637900010579855'; // 892526379 + 0001057985 + check digit 5

// the reverse mapping is the point of the fix
const mapped = (await db.query(`select public.iccid_to_imsi($1) as imsi`, [ICCID])).rows[0].imsi;
ok('an ICCID maps back to its IMSI', mapped === IMSI, String(mapped));

// the leader holds the card by IMSI only (no ICCID yet)
await as(leader.authId, () =>
  db.query(`select public.receive_stock_list('B1','imsi', array[$1])`, [IMSI]));
await as(leader.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2], null)`, [rep.id, IMSI]));

// the rep scans by ICCID
await as(rep.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ($1,'x','0711234567','0901234567')`, [ICCID]));

const unit = (await db.query(
  `select status, iccid, scan_id, scanned_by from public.stock_units where imsi = $1`, [IMSI])).rows[0];
ok('the scan claims the card held by IMSI', unit.status === 'registered', JSON.stringify(unit));
ok('the ICCID is attached by the scan', unit.iccid === ICCID, JSON.stringify(unit));
ok('the scanner is recorded', unit.scanned_by === rep.id, JSON.stringify(unit));

// history no longer calls it "not in stock"
const hist = (await db.query(
  `select action from public.v_rep_history where rep_id = $1 and iccid = $2`, [rep.id, ICCID])).rows;
ok('history records a normal scan', hist.some((h) => h.action === 'scanned'), JSON.stringify(hist));
ok('it is not marked as missing',
   !hist.some((h) => h.action === 'scanned (card not in stock)'), JSON.stringify(hist));

// reconcile also matches by the derived IMSI
const IMSI2 = '637900001057986';
const ICCID2 = '89252637900010579862';
await as(leader.authId, () =>
  db.query(`select public.receive_stock_list('B2','imsi', array[$1])`, [IMSI2]));
await as(rep.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ($1,'y','0711234567','0901234567')`, [ICCID2]));

// After the scan the card belongs to the rep, so only an admin reconcile sees it.
const reconciled = await as(admin.authId, async () =>
  (await db.query(`select public.link_scans_to_stock(null) as r`)).rows[0].r);
ok('reconcile reports the card as already settled', Number(reconciled.already) >= 1, JSON.stringify(reconciled));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} scan-by-imsi checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
