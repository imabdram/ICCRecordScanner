// v91: the Returned Cards quarantine, exercised against the full chain.
// Run from anywhere: node tools/validate-v91.mjs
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

const files = [
  'schema_v2_greenfield', 'seed_v2', 'schema_v5_login_only', 'schema_v10_vouchers',
  'schema_v11_supervisor_region', 'schema_v12_region_scope', 'schema_v13_user_region',
  'schema_v18_require_team_leader', 'schema_v19_inventory', 'schema_v20_stock_requests',
  'schema_v21_issue_by_identifier', 'schema_v22_inventory_repair', 'schema_v23_assignment_history',
  'schema_v24_request_requester', 'schema_v25_bulk_pairing_writeoff', 'schema_v26_direct_receive',
  'schema_v27_receive_list', 'schema_v28_rep_stats', 'schema_v29_writeoff_scope',
  'schema_v30_scan_stock_link', 'schema_v31_active_reps', 'schema_v32_rep_history',
  'schema_v33_scan_assignments', 'schema_v34_link_scans', 'schema_v35_batches',
  'schema_v36_delete_batch', 'schema_v37_movement_imsi', 'schema_v38_scan_by_imsi',
  'schema_v39_match_suffix', 'schema_v40_return_stock', 'schema_v41_load_limit',
  'schema_v42_history_truth', 'schema_v43_app_lookups', 'schema_v44_card_requests',
  'schema_v45_delete_approval', 'schema_v46_leader_visibility', 'schema_v47_requests_v2',
  'schema_v48_drop_overload', 'schema_v49_card_lists', 'schema_v50_request_ambiguity',
  'schema_v51_approval_detail', 'schema_v52_approve_assigns', 'schema_v53_fast_inventory',
  'schema_v54_restore_stock', 'schema_v57_outlet_pool', 'schema_v58_scan_unassigned',
  'schema_v59_leaders_as_holders', 'schema_v60_outlet_owned', 'schema_v61_scan_needs_approval',
  'schema_v62_last_issue', 'schema_v63_pair_pool', 'schema_v64_fix_imsi_as_iccid',
  'schema_v65_validate_digits', 'schema_v66_imsi_15_digits', 'schema_v67_pool_reports_backup',
  'schema_v68_supervisor_region', 'schema_v69_available_stock', 'schema_v70_outlet_names',
  'schema_v71_approve_scan_safe', 'schema_v72_return_to_pool', 'schema_v73_return_approval',
  'schema_v74_return_recorded', 'schema_v75_return_direct', 'schema_v76_team_numbers',
  'schema_v77_counts_truth', 'schema_v78_restore_to_pool', 'schema_v79_no_warehouse_region_stock',
  'schema_v80_resolve_scans', 'schema_v81_given_union', 'schema_v82_reconciliation_count',
  'schema_v83_leader_add_stock', 'schema_v84_delete_scan', 'schema_v85_approve_adopts',
  'schema_v86_strict_iccid', 'schema_v87_scan_transfer_guards',
  'schema_v88_return_quarantine', 'schema_v89_integrity_guards',
  'schema_v90_assignment_status_guard', 'schema_v91_return_quarantine_fix',
];

for (const name of files) {
  try {
    await db.exec(readFileSync(new URL(`../scripts/${name}.sql`, import.meta.url), 'utf8'));
  } catch (e) {
    console.log('FAIL loading ' + name + ': ' + String(e.message).split('\n')[0]);
    await db.close();
    process.exit(1);
  }
}

const outlets = (await db.query(`select id, name, region_id from public.outlets order by name`)).rows;
const outletA = outlets[0];
const outletB = outlets.find((o) => o.region_id !== outletA.region_id);
if (!outletB) throw new Error('the seed needs two outlets in different regions');

async function mk(username, role, outletId, tl = null, regionId = null) {
  const authId = (await db.query(`insert into auth.users (email) values ($1) returning id`, [`${username}@sim.local`])).rows[0].id;
  const region = regionId ?? (await db.query(`select region_id from public.outlets where id = $1`, [outletId])).rows[0].region_id;
  const id = (await db.query(
    `insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id, team_leader_id)
     values ($1,$2,$3,$4,$5,$6,$7) returning id`,
    [authId, username, username, role, outletId, region, tl])).rows[0].id;
  return { id, authId, outletId, regionId: region };
}

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};
const fails = async (fn) => {
  try { await fn(); return ''; } catch (e) { return String(e.message); }
};

const tlA = await mk('tl_a', 'team_leader', outletA.id);
const tlB = await mk('tl_b', 'team_leader', outletB.id);
const supA = await mk('sup_a', 'supervisor', outletA.id, null, outletA.region_id);
const supB = await mk('sup_b', 'supervisor', outletB.id, null, outletB.region_id);
const admin = await mk('admin', 'admin', outletA.id, null, outletA.region_id);
const repA = await mk('rep_a', 'sales_rep', outletA.id, tlA.id);
const repA2 = await mk('rep_a2', 'sales_rep', outletA.id, tlA.id);
const repB = await mk('rep_b', 'sales_rep', outletB.id, tlB.id);

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// Real 20-digit Luhn-valid ICCIDs and 15-digit IMSIs, generated in sequence.
function luhnDigit(payload) {
  let sum = 0;
  let double = true;
  for (let i = payload.length - 1; i >= 0; i -= 1) {
    let digit = Number(payload[i]);
    if (double) {
      digit *= 2;
      if (digit > 9) digit -= 9;
    }
    sum += digit;
    double = !double;
  }
  return (10 - (sum % 10)) % 10;
}
let seq = 0;
function nextIds() {
  seq += 1;
  const payload = '8925263799' + String(seq).padStart(9, '0');
  return {
    iccid: payload + luhnDigit(payload),
    imsi: '6379000' + String(seq).padStart(8, '0'),
  };
}

async function addUnit({ holder = null, outlet = outletA } = {}) {
  const { iccid, imsi } = nextIds();
  const row = (await db.query(
    `insert into public.stock_units (iccid, imsi, status, holder_user_id, holder_outlet_id, region_id)
     values ($1,$2,'issued',$3,$4,$5) returning id`,
    [iccid, imsi, holder?.id ?? null, outlet.id, outlet.region_id])).rows[0];
  return { id: row.id, iccid, imsi, outlet, holder };
}

async function addScannedUnit({ holder, outlet = outletA, ageHours = 0 }) {
  const unit = await addUnit({ holder, outlet });
  const scan = await as(holder.authId, () => db.query(
    `insert into public.scans (iccid, customer_name, primary_number, secondary_number, created_at)
     values ($1,'Test Customer','0711234567','0901234567', now() - ($2::int * interval '1 hour'))
     returning id`, [unit.iccid, ageHours]));
  return { ...unit, scanId: scan.rows[0].id };
}

const stockOf = async (identifier) => (await db.query(
  `select status::text, holder_user_id, holder_outlet_id, region_id, scan_id
     from public.stock_units where iccid = $1 or imsi = $1 limit 1`, [identifier])).rows[0];

const report = (authId, unit, reason = 'Normal return', note = null) =>
  as(authId, () => db.query(
    `select public.report_card($1,'returned',$2,$3) as r`,
    [unit.iccid, reason, note]).then((r) => r.rows[0].r));

const resolve = (authId, identifier, outcome) =>
  as(authId, () => db.query(
    `select public.resolve_return($1,$2,null) as r`,
    [identifier, outcome]).then((r) => r.rows[0].r));

const assign = (authId, repId, identifier) =>
  as(authId, () => db.query(
    `select public.issue_stock_by_identifier($1,array[$2],null) as r`,
    [repId, identifier]).then((r) => r.rows[0].r));

const returnedAs = (authId) =>
  as(authId, () => db.query(`select * from public.returned_cards(500)`).then((r) => r.rows));

// 1. unscanned return --------------------------------------------------------
const u1 = await addUnit({ holder: repA });
await report(repA.authId, u1);
const s1 = await stockOf(u1.iccid);
ok('1. an unscanned return leaves the rep and keeps outlet/region',
  s1.status === 'returned' && s1.holder_user_id === null &&
  s1.holder_outlet_id === outletA.id && s1.region_id === outletA.region_id,
  JSON.stringify(s1));

// 2. scanned return inside 24 hours -----------------------------------------
const u2 = await addScannedUnit({ holder: repA, ageHours: 1 });
const before2 = await stockOf(u2.iccid);
await report(repA.authId, u2, 'Damaged');
const s2 = await stockOf(u2.iccid);
ok('2. a scanned card returns within 24 hours and keeps its scan',
  before2.status === 'registered' && s2.status === 'returned' &&
  s2.scan_id === u2.scanId,
  JSON.stringify({ before: before2, after: s2 }));

// 3. scanned return after 24 hours ------------------------------------------
const u3 = await addScannedUnit({ holder: repA, ageHours: 25 });
const err3 = await fails(() => report(repA.authId, u3));
const s3 = await stockOf(u3.iccid);
ok('3. a scanned return after 24 hours is rejected',
  /24 hours/.test(err3) && s3.status === 'registered', err3);
const myReturnList = await as(repA.authId, () => db.query(
  `select iccid, status from public.my_return_cards()`).then((r) => r.rows));
ok('3b. the app list includes scanned cards so the 24h rule can decide',
  myReturnList.some((r) => r.iccid === u3.iccid && r.status === 'registered'),
  JSON.stringify(myReturnList));
const batchOld = await as(repA.authId, () => db.query(
  `select public.report_cards(array[$1],'returned','Normal return',null) as r`,
  [u3.iccid]).then((r) => r.rows[0].r));
ok('3c. the batch tells the app why the 24h return failed',
  Number(batchOld.reported) === 0 &&
  String(batchOld.errors?.[u3.iccid] ?? '').includes('24 hours'),
  JSON.stringify(batchOld));

// 4. Returned Cards row -----------------------------------------------------
const listA = await returnedAs(tlA.authId);
const row1 = listA.find((r) => r.iccid === u1.iccid);
const row2 = listA.find((r) => r.iccid === u2.iccid);
ok('4. returned cards show outlet, rep, reason and scan status',
  row1 && row1.outlet_name === outletA.name && row1.rep_name === 'rep_a' &&
  row1.reason === 'Normal return' && row1.scanned === false &&
  row2 && row2.reason === 'Damaged' && row2.scanned === true,
  JSON.stringify({ row1, row2 }));

// 5. fixed returns to the original outlet pool ------------------------------
await resolve(tlA.authId, u1.iccid, 'fixed');
const s5 = await stockOf(u1.iccid);
ok('5. a fixed card is issued in its original outlet pool',
  s5.status === 'issued' && s5.holder_user_id === null &&
  s5.holder_outlet_id === outletA.id,
  JSON.stringify(s5));

// 6. fixed card can be reassigned -------------------------------------------
const out6 = await assign(tlA.authId, repA2.id, u1.iccid);
const s6 = await stockOf(u1.iccid);
ok('6. a fixed card can be reassigned',
  Number(out6.issued) === 1 && s6.holder_user_id === repA2.id,
  JSON.stringify({ out6, s6 }));
const out6b = await assign(tlA.authId, repA.id, u1.iccid);
ok('6b. a card already assigned cannot be assigned again',
  Number(out6b.issued) === 0 && (out6b.locked ?? []).length === 1,
  JSON.stringify(out6b));

// 7. unfixable becomes damaged ----------------------------------------------
const u7 = await addUnit({ holder: repA });
await report(repA.authId, u7, 'Other', 'chip not readable');
await resolve(tlA.authId, u7.iccid, 'unfixable');
const s7 = await stockOf(u7.iccid);
const move7 = (await db.query(
  `select reason from public.stock_movements
    where unit_id = $1 and to_status = 'returned'
    order by created_at desc limit 1`,
  [u7.id])).rows[0];
ok('7. an unfixable card becomes damaged',
  s7.status === 'damaged' && s7.holder_user_id === null, JSON.stringify(s7));
ok('7b. an Other explanation is required and stored',
  move7.reason === 'Other: chip not readable', String(move7?.reason));

// 8. returned/damaged cannot be assigned ------------------------------------
const outReturned = await assign(tlA.authId, repA2.id, u2.iccid);
const outDamaged = await assign(tlA.authId, repA2.id, u7.iccid);
ok('8. returned and damaged cards cannot be assigned',
  Number(outReturned.issued) === 0 && Number(outDamaged.issued) === 0,
  JSON.stringify({ outReturned, outDamaged }));
const err8 = await fails(() => db.query(
  `update public.stock_units set holder_user_id = $1 where id = $2`, [repA2.id, u2.id]));
ok('8b. the table guard refuses assigning a returned card',
  /Only issued cards/.test(err8), err8);
const freshPair = nextIds().iccid;
const err8c = await fails(() => as(admin.authId, () => db.query(
  `select public.pair_stock_unit($1,$2)`, [u7.imsi, freshPair])));
ok('8c. a damaged card cannot be paired', /cannot be paired/.test(err8c), err8c);
const err8d = await fails(() => as(repA.authId, () => db.query(
  `insert into public.scans (iccid, customer_name, primary_number, secondary_number)
   values ($1,'Test Customer','0711234567','0901234567')`, [u7.iccid])));
ok('8d. a damaged card cannot be scanned', /cannot be scanned again/.test(err8d), err8d);

// 9-11. scope --------------------------------------------------------------
const uB = await addUnit({ holder: repB, outlet: outletB });
await report(repB.authId, uB);
const tlAList = await returnedAs(tlA.authId);
const tlBList = await returnedAs(tlB.authId);
ok('9. a team leader sees only his outlet',
  tlAList.some((r) => r.iccid === u2.iccid) && !tlAList.some((r) => r.iccid === uB.iccid) &&
  tlBList.some((r) => r.iccid === uB.iccid) && !tlBList.some((r) => r.iccid === u2.iccid),
  JSON.stringify({ a: tlAList.map((r) => r.iccid), b: tlBList.map((r) => r.iccid) }));
const err9 = await fails(() => resolve(tlB.authId, u2.iccid, 'fixed'));
ok('9b. a team leader cannot resolve another outlet',
  /outside your outlet/.test(err9), err9);

const supAList = await returnedAs(supA.authId);
const supBList = await returnedAs(supB.authId);
ok('10. a supervisor sees only his region',
  supAList.some((r) => r.iccid === u2.iccid) && !supAList.some((r) => r.iccid === uB.iccid) &&
  supBList.some((r) => r.iccid === uB.iccid) && !supBList.some((r) => r.iccid === u2.iccid),
  JSON.stringify({ a: supAList.map((r) => r.iccid), b: supBList.map((r) => r.iccid) }));

const adminList = await returnedAs(admin.authId);
ok('11. an admin sees every returned card',
  adminList.some((r) => r.iccid === u2.iccid) && adminList.some((r) => r.iccid === uB.iccid),
  JSON.stringify(adminList.map((r) => r.iccid)));

// Reason rules --------------------------------------------------------------
const uOther = await addUnit({ holder: repA });
const errOther = await fails(() => report(repA.authId, uOther, 'Other', null));
ok('Other without an explanation is refused', /explanation/.test(errOther), errOther);
const errTransfer = await fails(() => report(repA.authId, uOther, 'Rep transfer', null));
ok('Rep transfer is not a return reason', /Choose Damaged/.test(errTransfer), errTransfer);
const errNoReason = await fails(() => report(repA.authId, uOther, '', null));
ok('a return needs a reason', /Choose Damaged/.test(errNoReason), errNoReason);
await report(repA.authId, uOther, 'Other', 'customer changed his mind');
const otherRow = (await returnedAs(tlA.authId)).find((r) => r.iccid === uOther.iccid);
ok('the Other explanation is visible in Returned Cards',
  otherRow?.reason === 'Other: customer changed his mind', String(otherRow?.reason));

// The scan record and rep history survive a return.
const scanStillThere = (await db.query(
  `select count(*)::int as n from public.scans where id = $1`, [u2.scanId])).rows[0].n;
const historyRow = (await db.query(
  `select action from public.v_rep_history where rep_id = $1 and iccid = $2 and action = 'returned'`,
  [repA.id, u2.iccid])).rows.length;
ok('the scan record survives the return', scanStillThere === 1, String(scanStillThere));
ok('the return stays in the original rep history', historyRow > 0, String(historyRow));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} returned-card checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
