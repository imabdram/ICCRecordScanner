// v105: partial orders stay pending; stock_issues written; outlet stock count.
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
  'schema_v101_metrics_current', 'schema_v102_return_instant_damage_list',
  'schema_v103_scan_records_damaged', 'schema_v104_damaged_record_forever',
  'schema_v105_request_order_fulfilment', 'schema_v110_imsi_from_iccid_load', 'schema_v111_outlet_team_stats',
];


for (const name of files) {
  try { await db.exec(readFileSync(`../scripts/${name}.sql`, 'utf8')); }
  catch (e) { console.log('FAIL loading ' + name + ': ' + String(e.message).split('\n')[0]); process.exit(1); }
}
const outlet = (await db.query("select id, region_id from public.outlets order by name limit 1")).rows[0];
async function mk(username, role, outletId, tl = null, phone = null) {
  const authId = (await db.query("insert into auth.users (email) values ($1) returning id", [`${username}@sim.local`])).rows[0].id;
  const id = (await db.query(
    "insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id, team_leader_id, phone) values ($1,$2,$3,$4,$5,$6,$7,$8) returning id",
    [authId, username, username, role, outletId, outlet.region_id, tl, phone ?? ''])).rows[0].id;
  return { id, authId };
}
const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};
const other = (await db.query("insert into public.outlets (name, region_id) values ('Test Other Outlet', $1) returning id", [outlet.region_id])).rows[0];
const leadA = await mk('leadA', 'team_leader', outlet.id, null, '0631111111');
const leadB = await mk('leadB', 'team_leader', other.id, null, '0632222222');
const repB = await mk('repB', 'sales_rep', other.id, leadB.id, '0633333333');
const admin = await mk('admin1', 'admin', outlet.id, null, null);

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

const res = await as(leadA.authId, () => db.query("select public.outlet_team_stats($1) as r", [other.id]).then((x) => x.rows[0].r));
ok('Counter Manager can read another outlet in his region', Array.isArray(res) && res.length === 2, JSON.stringify(res));
ok('rows include phone and role', res?.some((r) => r.username === 'repB' && r.phone === '0633333333' && r.role === 'sales_rep'), JSON.stringify(res));
const own = await as(leadA.authId, () => db.query("select public.outlet_team_stats() as r").then((x) => x.rows[0].r));
ok('default (null) = his own outlet', Array.isArray(own) && own.some((r) => r.username === 'leadA') && !own.some((r) => r.username === 'repB'), JSON.stringify(own));
const adm = await as(admin.authId, () => db.query("select public.outlet_team_stats($1) as r", [other.id]).then((x) => x.rows[0].r));
ok('admin can read any outlet', Array.isArray(adm) && adm.length === 2, JSON.stringify(adm));

let repBlocked = false;
try { await as(repB.authId, () => db.query("select public.outlet_team_stats($1)", [outlet.id])); }
catch (e) { repBlocked = true; }
ok('sales rep cannot call it', repBlocked);

let outsiderBlocked = false;
const far = (await db.query("insert into public.regions (name, zone_id) select 'Far Region', zone_id from public.regions where id = $1 returning id", [outlet.region_id])).rows[0];
const farOutlet = (await db.query("insert into public.outlets (name, region_id) values ('Far Outlet', $1) returning id", [far.id])).rows[0];
try { await as(leadA.authId, () => db.query("select public.outlet_team_stats($1)", [farOutlet.id])); }
catch (e) { outsiderBlocked = true; }
ok('another region is refused', outsiderBlocked);

console.log('');
let pass = 0;
for (const c of checks) { console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`); if (c.pass) pass++; }
console.log(`\n${pass}/${checks.length} outlet team stats checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
