// A card stored under a non-canonical IMSI is still matched, by its last ten digits.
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
  '../scripts/schema_v39_match_suffix.sql',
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
const admin = await mk('adm', 'admin', outlet.id);
const leader = await mk('lead', 'team_leader', outlet.id);
const rep = await mk('rep', 'sales_rep', outlet.id, leader.id);

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

const ICCID = '89252637900010578311';   // core 0001057831
const CANON = '637900001057831';
const ODD = '252637900001057831';       // same card, entered with a prefix

const core = (await db.query(`select public.iccid_core($1) as c`, [ICCID])).rows[0].c;
ok('the ten identifying digits are extracted', core === '0001057831', String(core));

// 1. reconcile a card stored under the odd IMSI
await as(leader.authId, () =>
  db.query(`select public.receive_stock_list('B1','imsi', array[$1])`, [ODD]));

await as(rep.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ($1,'x','0711234567','0901234567')`, [ICCID]));

const unit = (await db.query(
  `select status, iccid, scan_id from public.stock_units where imsi = $1`, [ODD])).rows[0];
ok('a scan claims a card stored under a longer IMSI', unit.status === 'registered', JSON.stringify(unit));
ok('the ICCID is attached', unit.iccid === ICCID, JSON.stringify(unit));

// 2. history shows it as a scan, not a missing card
const hist = (await db.query(
  `select action from public.v_rep_history where rep_id = $1 and iccid = $2`, [rep.id, ICCID])).rows;
ok('history calls it a scan', hist.some((h) => h.action === 'scanned'), JSON.stringify(hist));
ok('and not "not in stock"',
   !hist.some((h) => h.action === 'scanned (card not in stock)'), JSON.stringify(hist));

// 3. a card genuinely absent is still reported
await as(rep.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ('89252637900010999999','y','0711234567','0901234567')`));
const missing = (await db.query(
  `select action from public.v_rep_history
    where rep_id = $1 and iccid = '89252637900010999999'`, [rep.id])).rows;
ok('a truly missing card is still flagged',
   missing.some((h) => h.action === 'scanned (card not in stock)'), JSON.stringify(missing));

// 4. reconcile by ICCID works for the canonical form too
const linked = await as(admin.authId, async () =>
  (await db.query(`select public.link_scans_to_stock(null) as r`)).rows[0].r);
ok('reconcile reports the settled card', Number(linked.already) >= 1, JSON.stringify(linked));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} suffix-match checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
