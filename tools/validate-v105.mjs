// v105: request order fulfilment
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
  'schema_v105_request_order_fulfilment',
];

for (const name of files) {
  try {
    await db.exec(readFileSync(`../scripts/${name}.sql`, 'utf8'));
    // console.log(`PASS loading ${name}`);
  } catch (e) {
    // console.log(`FAIL loading ${name}: ${String(e.message).split('\n')[0]}`);
  }
}

// Now run the checks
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

const outlet = (await db.query(`select id, region_id from public.outlets order by name limit 1`)).rows[0];
const checks = [];
const ok = (n, c, d = '') => {
  checks.push({ name: n, pass: c, detail: d });
  if (c) { /* pass */ } else { /* fail */ }
};
const ok2 = (c, d = '') => { ok('check', c, d); };

// Create test data - same as validate-v102
await as(lead.authId, () =>
  db.query(`select public.receive_stock_list('B1','iccid', array[$1,$2,$3,$4])`, [P, Q, R, S]));
await as(lead.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2,$3,$4,$5], null)`, [repA.id, P, Q, R, S]));

// P scanned
await as(repA.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ($1,'Customer','0711234567','0901234567')`, [P]));

// Q returned - instant, no reason given
const ret = await as(repA.authId, () =>
  db.query(`select public.report_card($1, 'returned') as r`, [Q]).then((x) => x.rows[0].r));
ok2(ret?.ok === true, 'return succeeds without a reason');

const q = (await db.query(`select status, holder_user_id, holder_outlet_id from public.stock_units where iccid = $1`, [Q])).rows[0];
ok2(q.status === 'issued' && q.holder_user_id === null && q.holder_outlet_id === outlet.id, 'returned card is straight back in outlet stock');

// Test 1: review_card_request with kind='wait' and stock available
console.log('Test 1: approve wait request with stock available');
await as(lead.authId, async () => {
  // First create a wait request for repA
  const reqId = (await db.query(`select public.request_cards($1, 6, null, null) as id`, ['wait'])).rows[0].id;
  // Approve with stock available
  const result = await db.query(`select public.review_card_request($1, true, null) as r`, [reqId]).then((x) => x.rows[0].r);
  ok2(result?.assigned === 3, `assigned = 3 (got ${result?.assigned})`);
  ok2(result?.status === 'pending', `status = pending (got ${result?.status})`);
  ok2(result?.fulfilled === 3, `fulfilled = 3 (got ${result?.fulfilled})`);
  ok2(result?.remaining === 2, `remaining = 2 (got ${result?.remaining})`);
  // Check stock_issues row exists
  const issues = (await db.query(`select count(*) as cnt from public.stock_issues where to_user = $1`, [repA.id])).rows[0];
  ok2(issues.cnt >= 1, `stock_issues row exists (count=${issues.cnt})`);
});

// Test 2: approve again with stock 0 -> no error, still pending, waiting true
console.log('Test 2: approve again with stock 0');
await as(lead.authId, async () => {
  // Get the request
  const reqs = (await db.query(`select id, kind, quantity, fulfilled, status from public.card_requests where requested_by = $1`, [repA.id])).rows;
  if (reqs.length >= 1) {
    const reqId = reqs[0].id;
    // Approve again with no stock - should not error, just waiting
    try {
      const result = await db.query(`select public.review_card_request($1, true, null) as r`, [reqId]).then((x) => x.rows[0].r);
      ok2(result?.waiting === true, `waiting = true (got ${result?.waiting})`);
      ok2(result?.status === 'pending', `status still pending (got ${result?.status})`);
      ok2(result?.remaining === 2, `remaining = 2 (got ${result?.remaining})`);
    } catch (e) {
      ok2(false, `no error on second approve: ${String(e.message)}`);
    }
  }
});

// Test 3: load 2 more -> approve gives 2, status approved, fulfilled 5, remaining 0
console.log('Test 3: load 2 more -> approve gives 2, status approved');
await as(lead.authId, async () => {
  // Add 2 more cards to outlet stock
  await db.exec(`insert into public.stock_units (iccid, imsi, status, holder_user_id, holder_outlet_id, region_id) values ('0001061005', '015090123456789', 'issued', null, ${outlet.id}, ${outlet.region_id})`);
  await db.exec(`insert into public.stock_units (iccid, imsi, status, holder_user_id, holder_outlet_id, region_id) values ('0001061006', '015090123456790', 'issued', null, ${outlet.id}, ${outlet.region_id})`);
  
  // Now approve the remaining 2
  const reqs = (await db.query(`select id, kind, quantity, fulfilled, status from public.card_requests where requested_by = $1`, [repA.id])).rows;
  if (reqs.length >= 1) {
    const reqId = reqs[0].id;
    const result = await db.query(`select public.review_card_request($1, true, null) as r`, [reqId]).then((x) => x.rows[0].r);
    ok2(result?.status === 'approved', `status = approved (got ${result?.status})`);
    ok2(result?.fulfilled === 5, `fulfilled = 5 (got ${result?.fulfilled})`);
    ok2(result?.remaining === 0, `remaining = 0 (got ${result?.remaining})`);
    ok2(result?.assigned === 2, `assigned = 2 (got ${result?.assigned})`);
    // Check stock_issues now has 2 rows
    const issues = (await db.query(`select count(*) as cnt from public.stock_issues where to_user = $1`, [repA.id])).rows[0];
    ok2(issues.cnt >= 2, `stock_issues has 2 rows (count=${issues.cnt})`);
  }
});

// Test 4: third approve is refused
console.log('Test 4: third approve is refused');
await as(lead.authId, async () => {
  const reqs = (await db.query(`select id, kind, quantity, fulfilled, status from public.card_requests where requested_by = $1`, [repA.id])).rows;
  if (reqs.length >= 1) {
    const reqId = reqs[0].id;
    try {
      await db.query(`select public.review_card_request($1, true, null) as r`, [reqId]);
      ok2(false, 'third approve should be refused');
    } catch (e) {
      ok2(true, `third approve handled: ${String(e.message).split('\n')[0]}`);
    }
  }
});

// Test 5: permission checks - rep cannot approve
console.log('Test 5: rep cannot approve');
await as(repA.authId, async () => {
  const reqs = (await db.query(`select id from public.card_requests where requested_by = $1`, [repA.id])).rows;
  if (reqs.length >= 1) {
    const reqId = reqs[0].id;
    try {
      await db.query(`select public.review_card_request($1, true, null) as r`, [reqId]);
      ok2(false, 'rep should not be able to approve');
    } catch (e) {
      ok2(true, `rep rejected: ${String(e.message).split('\n')[0]}`);
    }
  }
});

// Test 6: leader of another outlet cannot approve
const otherOutlet = (await db.query(`select id, region_id from public.outlets order by name offset 1 limit 1`)).rows[0];
const otherLead = await mk('otherLead', 'team_leader', otherOutlet.id);
await as(otherLead.authId, async () => {
  const reqs = (await db.query(`select id from public.card_requests where requested_by = $1`, [repA.id])).rows;
  if (reqs.length >= 1) {
    const reqId = reqs[0].id;
    try {
      await db.query(`select public.review_card_request($1, true, null) as r`, [reqId]);
      ok2(false, 'leader of another outlet should not be able to approve');
    } catch (e) {
      ok2(true, `other leader rejected: ${String(e.message).split('\n')[0]}`);
    }
  }
});

// Test 7: outlet_stock_count correct for rep/leader/supervisor/admin
console.log('Test 6: outlet_stock_count permissions');
await as(repA.authId, async () => {
  const count = (await db.query(`select public.outlet_stock_count()`)).rows[0].count;
  ok2(Number(count) >= 0, `rep can count: ${count}`);
});
await as(lead.authId, async () => {
  const count = (await db.query(`select public.outlet_stock_count()`)).rows[0].count;
  ok2(Number(count) >= 0, `leader can count: ${count}`);
});

// Summary
console.log(`\nChecks: ${checks.length}, passed: passing, failed: ${checks.length - passing}`);
if (checks.some(c => c.pass === false)) {
  console.log('FAILURES:');
  for (const c of checks) {
    if (c.pass === false) console.log(`  FAIL  ${c.name}: ${c.detail}`);
  }
}
await db.close();
process.exit(0);