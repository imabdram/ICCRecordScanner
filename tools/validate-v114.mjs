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
  'schema_v105_request_order_fulfilment', 'schema_v110_imsi_from_iccid_load', 'schema_v112_admin_add_record', 'schema_v113_add_record_role_scope', 'schema_v114_stat_cards',
];



for (const name of files) {
  try { await db.exec(readFileSync(`../scripts/${name}.sql`, 'utf8')); }
  catch (e) { console.log('FAIL loading ' + name + ': ' + String(e.message).split('\n')[0]); process.exit(1); }
}
const outlet = (await db.query('select id, region_id from public.outlets order by name limit 1')).rows[0];
async function mk(username, role, outletId, tl = null) {
  const authId = (await db.query(`insert into auth.users (email) values ($1) returning id`, [`${username}@sim.local`])).rows[0].id;
  const id = (await db.query(`insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id, team_leader_id) values ($1,$2,$3,$4,$5,$6,$7) returning id`, [authId, username, username, role, outletId, outlet.region_id, tl])).rows[0].id;
  return { id, authId };
}
const as = async (authId, fn) => { await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`); await db.exec('set role authenticated'); try { return await fn(); } finally { await db.exec('reset role'); } };
const lead = await mk('lead114', 'team_leader', outlet.id);
const rep = await mk('rep114', 'sales_rep', outlet.id, lead.id);
function luhn(p){let s=0,d=true;for(let i=p.length-1;i>=0;i--){let v=+p[i];if(d){v*=2;if(v>9)v-=9;}s+=v;d=!d;}return (10-(s%10))%10;}
const iccid = (core) => { const payload = '892526379' + core; return payload + luhn(payload); };
const A = iccid('0001150001'); // scanned
const B = iccid('0001150002'); // returned
const C = iccid('0001150003'); // damaged
const D = iccid('0001150004'); // remains
await as(lead.authId, () => db.query(`select public.receive_stock_list('B114','iccid', array[$1,$2,$3,$4])`, [A,B,C,D]));
await as(lead.authId, () => db.query(`select public.issue_stock_by_identifier($1, array[$2,$3,$4,$5], null)`, [rep.id, A,B,C,D]));
await as(rep.authId, () => db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number) values ($1,'Customer','0711234567','0901234567')`, [A]));
await as(rep.authId, () => db.query(`select public.report_card($1, 'returned')`, [B]));
await as(rep.authId, () => db.query(`select public.report_card($1, 'damaged')`, [C]));
const list = async (k) => (await as(rep.authId, () => db.query('select iccid from public.stat_cards($1) order by iccid', [k]).then(x => x.rows.map(r => r.iccid))));
const s = (await db.query('select given, remaining, registered, returned, damaged from public.v_rep_stock_stats where user_id = $1', [rep.id])).rows[0];
const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });
ok('remain list = the one unscanned held card', JSON.stringify(await list('remain')) === JSON.stringify([D]), JSON.stringify(await list('remain')));
ok('scanned list = the registered card', JSON.stringify(await list('scanned')) === JSON.stringify([A]), JSON.stringify(await list('scanned')));
ok('assigned list = both held cards', JSON.stringify(await list('assigned')) === JSON.stringify([A, D]), JSON.stringify(await list('assigned')));
ok('returned list = the returned card still in stock', JSON.stringify(await list('returned')) === JSON.stringify([B]), JSON.stringify(await list('returned')));
ok('damaged list = the damaged card', JSON.stringify(await list('damaged')) === JSON.stringify([C]), JSON.stringify(await list('damaged')));
ok('list lengths match the five metrics for the rep', (await list('assigned')).length === Number(s.given) && (await list('remain')).length === Number(s.remaining) && (await list('scanned')).length === Number(s.registered) && (await list('returned')).length === Number(s.returned) && (await list('damaged')).length === Number(s.damaged), JSON.stringify(s));

// leader's tile = whole outlet: the list includes the rep's cards
const leadRemain = await as(lead.authId, () => db.query("select iccid from public.stat_cards('remain')").then(x => x.rows.map(r => r.iccid)));
ok('counter manager list covers the outlet team', leadRemain.includes(D), JSON.stringify(leadRemain));

// return picker: my_return_cards must not be used for remain; unscanned only still holds
const rc = await as(rep.authId, () => db.query('select iccid, status from public.my_return_cards() order by iccid').then(x => x.rows));
ok('my_return_cards still lists both held cards (client filters to issued)', rc.length === 2 && rc.some(r => r.iccid === A && r.status === 'registered'), JSON.stringify(rc));

console.log('');
let pass = 0;
for (const c of checks) { console.log((c.pass ? 'PASS  ' : 'FAIL  ') + c.name + (c.pass ? '' : '\n        ' + c.detail)); if (c.pass) pass++; }
console.log(`\n${pass}/${checks.length} stat-list checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
