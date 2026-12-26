// v102: return is instant; damage waits for fix; metrics current only.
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
  'schema_v86_strict_iccid', 'schema_v87_scan_transfer_guards', 'schema_v88_return_quarantine',
  'schema_v89_integrity_guards', 'schema_v90_assignment_status_guard',
  'schema_v91_return_quarantine_fix', 'schema_v93_allow_scan_adoption',
  'schema_v94_adoption_holder_guard', 'schema_v95_final_reconciliation_fix',
  'schema_v96_leader_return_scope', 'schema_v97_returns_who', 'schema_v98_returns_aggregate',
  'fix_return_types', 'schema_v99_metrics_add_up', 'schema_v100_scan_claims_and_scope',
  'schema_v101_metrics_current', 'schema_v102_return_instant_damage_list', 'schema_v103_scan_records_damaged', 'schema_v104_damaged_record_forever',
];

for (const name of files) {
  try {
    await db.exec(readFileSync(`../scripts/${name}.sql`, 'utf8'));
  } catch (e) {
    console.log('FAIL loading ' + name + ': ' + String(e.message).split('\n')[0]);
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
const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const lead = await mk('lead', 'team_leader', outlet.id);
const repA = await mk('repA', 'sales_rep', outlet.id, lead.id);
const repB = await mk('repB', 'sales_rep', outlet.id, lead.id);

function luhn(p){let s=0,d=true;for(let i=p.length-1;i>=0;i--){let v=+p[i];if(d){v*=2;if(v>9)v-=9;}s+=v;d=!d;}return (10-(s%10))%10;}
const iccid = (core) => { const payload = '892526379' + core; return payload + luhn(payload); };

const P = iccid('0001061001'); // scanned, then damaged
const Q = iccid('0001061002'); // returned, then goes to repB
const R = iccid('0001061003'); // damaged, then fixed
const S = iccid('0001061004'); // stays available

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });
const stats = async (who) =>
  (await db.query(`select given, remaining, registered, returned, damaged
                     from public.v_rep_stock_stats where user_id = $1`, [who])).rows[0];

await as(lead.authId, () =>
  db.query(`select public.receive_stock_list('B1','iccid', array[$1,$2,$3,$4])`, [P, Q, R, S]));
await as(lead.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2,$3,$4,$5], null)`, [repA.id, P, Q, R, S]));

// P scanned
await as(repA.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ($1,'Customer','0711234567','0901234567')`, [P]));

// Q returned — instant, no reason given
const ret = await as(repA.authId, () =>
  db.query(`select public.report_card($1, 'returned') as r`, [Q]).then((x) => x.rows[0].r));
ok('return succeeds without a reason', ret?.ok === true, JSON.stringify(ret));

const q = (await db.query(`select status, holder_user_id, holder_outlet_id from public.stock_units where iccid = $1`, [Q])).rows[0];
ok('returned card is straight back in outlet stock',
  q.status === 'issued' && q.holder_user_id === null && q.holder_outlet_id === outlet.id, JSON.stringify(q));

// R damaged, then fixed
await as(repA.authId, () => db.query(`select public.report_card($1, 'damaged')`, [R]));
const r1 = (await db.query(`select status, holder_user_id from public.stock_units where iccid = $1`, [R])).rows[0];
ok('damaged card leaves the rep and waits', r1.status === 'damaged' && r1.holder_user_id === null, JSON.stringify(r1));

const dmgList = await as(lead.authId, () => db.query(`select iccid, reason from public.damaged_cards(50)`).then((x) => x.rows));
ok('damaged list shows it', dmgList.some((d) => d.iccid === R), JSON.stringify(dmgList));

await as(lead.authId, () => db.query(`select public.resolve_return($1, 'fixed', 'Fixed')`, [R]));
const r2 = (await db.query(`select status, holder_user_id from public.stock_units where iccid = $1`, [R])).rows[0];
ok('fixed card is back in outlet stock', r2.status === 'issued' && r2.holder_user_id === null, JSON.stringify(r2));

let sA = await stats(repA.id);
ok('repA: Assigned 2 = Available 1 + Scanned 1', Number(sA.given) === 2 && Number(sA.remaining) === 1
  && Number(sA.registered) === 1, JSON.stringify(sA));
ok('repA: Returned 1 (in stock), Damaged 0 (fixed)',
  Number(sA.returned) === 1 && Number(sA.damaged) === 0, JSON.stringify(sA));

// Q given to repB: leaves repA's Returned
await as(lead.authId, () => db.query(`select public.issue_stock_by_identifier($1, array[$2], null)`, [repB.id, Q]));
sA = await stats(repA.id);
const sB = await stats(repB.id);
ok('after Q goes to repB, repA Returned is 0 and repB Assigned is 1',
  Number(sA.returned) === 0 && Number(sB.given) === 1 && Number(sB.remaining) === 1,
  JSON.stringify({ sA, sB }));

// P (registered) reported damaged within 24h: allowed, scan kept
const dmgP = await as(repA.authId, () =>
  db.query(`select public.report_card($1, 'damaged', 'faulty') as r`, [P]).then((x) => x.rows[0].r));
ok('a registered card can be reported damaged', dmgP?.ok === true, JSON.stringify(dmgP));
const p = (await db.query(`select status, holder_user_id, scan_id from public.stock_units where iccid = $1`, [P])).rows[0];
ok('damaged registered card keeps its scan link', p.status === 'damaged' && !!p.scan_id, JSON.stringify(p));

sA = await stats(repA.id);
ok('repA now: Assigned 1, Available 1, Scanned 0, Damaged 1',
  Number(sA.given) === 1 && Number(sA.remaining) === 1 && Number(sA.registered) === 0
  && Number(sA.damaged) === 1, JSON.stringify(sA));

const retLog = await as(lead.authId, () => db.query(`select iccid, rep_name, actor_name, reason from public.returned_cards(50)`).then((x) => x.rows));
ok('Returns log keeps Q with the rep who returned it',
  retLog.some((x) => x.iccid === Q && x.rep_name === 'repA' && x.reason === 'Returned'),
  JSON.stringify(retLog));

// v103: a damaged card shows on its record as damaged
const vr = await db.query(`select card_damaged, card_status from public.v_scan_records where iccid = $1`, [P]);
ok('a damaged card is flagged on its scan record',
  vr.rows.length === 1 && vr.rows[0].card_damaged === true && vr.rows[0].card_status === 'damaged',
  JSON.stringify(vr.rows));
const vr2 = await db.query(`select card_damaged from public.v_scan_records where iccid = $1`, [P]);
ok('the record still exists (kept, not deleted)', vr2.rows.length === 1);

// v104: damaged stays on the record after the card is fixed and reused
await as(lead.authId, () => db.query(`select public.resolve_return($1, 'fixed', 'Fixed')`, [P]));
const pf = (await db.query(`select status, holder_user_id, scan_id from public.stock_units where iccid = $1`, [P])).rows[0];
ok('fixed registered card is back in outlet stock with no scan link',
  pf.status === 'issued' && pf.holder_user_id === null && pf.scan_id === null, JSON.stringify(pf));
const recOld = await db.query(`select id, card_damaged, card_damaged_at, card_damaged_reason from public.v_scan_records where iccid = $1`, [P]);
ok('old record STILL marked damaged after the fix',
  recOld.rows.length === 1 && recOld.rows[0].card_damaged === true && !!recOld.rows[0].card_damaged_at,
  JSON.stringify(recOld.rows));

// the fixed card goes to repB and is scanned again for a new customer
await as(lead.authId, () => db.query(`select public.issue_stock_by_identifier($1, array[$2], null)`, [repB.id, P]));
await as(repB.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ($1,'New Customer','0711234567','0901234567')`, [P]));
const recs = await db.query(`select customer_name, card_damaged from public.v_scan_records where iccid = $1 order by created_at`, [P]);
ok('the new scan is a separate live record; the old one stays damaged',
  recs.rows.length === 2 && recs.rows[0].card_damaged === true && recs.rows[0].customer_name === 'Customer'
  && recs.rows[1].card_damaged === false && recs.rows[1].customer_name === 'New Customer', JSON.stringify(recs.rows));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} return/damage checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
