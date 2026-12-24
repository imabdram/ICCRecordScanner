// v99: the five metrics partition every card ever given.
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
  'fix_return_types', 'schema_v99_metrics_add_up',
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
const rep = await mk('rep', 'sales_rep', outlet.id, lead.id);

function luhn(p){let s=0,d=true;for(let i=p.length-1;i>=0;i--){let v=+p[i];if(d){v*=2;if(v>9)v-=9;}s+=v;d=!d;}return (10-(s%10))%10;}
const iccid = (core) => { const payload = '892526379' + core; return payload + luhn(payload); };

const A = iccid('0001059901');   // will be scanned
const B = iccid('0001059902');   // stays available
const C = iccid('0001059903');   // returned, then back to stock
const D = iccid('0001059904');   // damaged

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });
const stats = async () =>
  (await db.query(`select given, remaining, registered, returned, damaged
                     from public.v_rep_stock_stats where user_id = $1`, [rep.id])).rows[0];

await as(lead.authId, () =>
  db.query(`select public.receive_stock_list('B1','iccid', array[$1,$2,$3,$4])`, [A, B, C, D]));
await as(lead.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2,$3,$4,$5], null)`, [rep.id, A, B, C, D]));

// A: rep scans it → registered
await as(rep.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ($1,'Customer','0711234567','0901234567')`, [A]));

// C: rep returns it → quarantine → resolved back to stock
await as(rep.authId, () =>
  db.query(`select public.report_card($1, 'returned', 'Normal return')`, [C]));
await as(lead.authId, () =>
  db.query(`select public.resolve_return($1, 'fixed', 'checked')`, [C]));

// D: rep reports it damaged
await as(rep.authId, () =>
  db.query(`select public.report_card($1, 'damaged', 'Damaged')`, [D]));

const s = await stats();
const sum = Number(s.remaining) + Number(s.registered) + Number(s.returned) + Number(s.damaged);

ok('Given is 4', Number(s.given) === 4, JSON.stringify(s));
ok('Available 1, Scanned 1, Returned 1, Damaged 1',
  Number(s.remaining) === 1 && Number(s.registered) === 1 &&
  Number(s.returned) === 1 && Number(s.damaged) === 1, JSON.stringify(s));
ok('the five add up exactly', sum === Number(s.given), `${sum} vs ${s.given}`);

// the same holds after the damaged card is repaired and comes back
await as(lead.authId, () => db.query(`select public.restore_stock($1, 'repaired')`, [D]));
await as(lead.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2], null)`, [rep.id, D]));
const s2 = await stats();
const sum2 = Number(s2.remaining) + Number(s2.registered) + Number(s2.returned) + Number(s2.damaged);
ok('after repair + reissue the five still add up', sum2 === Number(s2.given), JSON.stringify(s2));
ok('reissued card is Available again, not Damaged',
  Number(s2.remaining) === 2 && Number(s2.damaged) === 0 && Number(s2.returned) === 1,
  JSON.stringify(s2));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} metric checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
