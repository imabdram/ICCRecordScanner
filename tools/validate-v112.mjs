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
  'schema_v105_request_order_fulfilment', 'schema_v110_imsi_from_iccid_load', 'schema_v112_admin_add_record', 'schema_v113_add_record_role_scope',
];


for (const name of files) {
  try { await db.exec(readFileSync(`../scripts/${name}.sql`, 'utf8')); }
  catch (e) { console.log('FAIL loading ' + name + ': ' + String(e.message).split('\n')[0]); process.exit(1); }
}
const out = (await db.query('select id, region_id from public.outlets order by name limit 1')).rows[0];
const authAdmin = (await db.query("insert into auth.users (email) values ('adminx@sim.local') returning id")).rows[0].id;
const admin = (await db.query("insert into public.users (auth_user_id, username, full_name, role) values ($1,'adminx','Admin X','admin') returning id", [authAdmin])).rows[0].id;
const authLead = (await db.query("insert into auth.users (email) values ('leadx@sim.local') returning id")).rows[0].id;
const lead = (await db.query('insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id) values ($1,$2,$3,$4,$5,$6) returning id', [authLead,'leadx','Lead X','team_leader',out.id,out.region_id])).rows[0].id;
const authRep = (await db.query("insert into auth.users (email) values ('repx@sim.local') returning id")).rows[0].id;
const rep = (await db.query('insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id, team_leader_id) values ($1,$2,$3,$4,$5,$6,$7) returning id', [authRep,'repx','Rep X','sales_rep',out.id,out.region_id,lead])).rows[0].id;
const authOut = (await db.query("insert into auth.users (email) values ('outx@sim.local') returning id")).rows[0].id;
const outer = (await db.query("select id, region_id from public.outlets order by name offset 1 limit 1")).rows[0];
const outsider = (await db.query('insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id) values ($1,$2,$3,$4,$5,$6) returning id', [authOut,'outx','Outsider','team_leader',outer?.id ?? out.id,outer?.region_id ?? out.region_id])).rows[0].id;

function luhn(p){let s=0,d=true;for(let i=p.length-1;i>=0;i--){let v=+p[i];if(d){v*=2;if(v>9)v-=9;}s+=v;d=!d;}return (10-(s%10))%10;}
const iccid = (core) => { const payload = '892526379' + core; return payload + luhn(payload); };
const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });
const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};
const insertScan = (who, ic) => db.query("insert into public.scans (iccid, customer_name, primary_number, secondary_number, sales_rep_id) values ($1,'Customer','0711234567','0901234567',$2) returning id, outlet_id, sales_rep_id", [ic, who]);

let made = null;
try { made = (await as(authAdmin, () => insertScan(rep, iccid('0001090001')))).rows[0]; } catch (e) { console.log('admin failed:', e.message.split('\n')[0]); }
ok('admin with no outlet can add a record for a rep', !!made && made.outlet_id === out.id && made.sales_rep_id === rep, JSON.stringify(made));

let selfErr = '';
try { await as(authAdmin, () => insertScan(admin, iccid('0001090002'))); } catch (e) { selfErr = e.message; }
ok('admin recording for himself (no outlet) is still refused with a clear message', /choose a person with an outlet/i.test(selfErr), selfErr.split('\n')[0]);

// RLS is exercised by earlier validators; disable it here to test the trigger scope rules alone.
await db.exec('alter table public.scans disable row level security');
let leadMade = null;
try { leadMade = (await as(authLead, () => insertScan(rep, iccid('0001090003')))).rows[0]; } catch (e) { console.log('lead failed:', e.message.split('\n')[0]); }
ok('a team leader can still record for a rep in his own outlet', !!leadMade && leadMade.outlet_id === out.id, JSON.stringify(leadMade));

let outErr = '';
try { await as(authOut, () => insertScan(rep, iccid('0001090004'))); } catch (e) { outErr = e.message; }
ok('an outsider cannot record for that rep', /only record scans/i.test(outErr), outErr.split('\n')[0]);

// supervisor without an outlet: scope is his region
const authSup = (await db.query("insert into auth.users (email) values ('supx@sim.local') returning id")).rows[0].id;
const sup = (await db.query('insert into public.users (auth_user_id, username, full_name, role, region_id) values ($1,$2,$3,$4,$5) returning id', [authSup,'supx','Sup X','supervisor',out.region_id])).rows[0].id;
let supMade = null;
try { supMade = (await as(authSup, () => insertScan(rep, iccid('0001090005')))).rows[0]; } catch (e) { console.log('sup failed:', e.message.split('\n')[0]); }
ok('a supervisor without an outlet can record for a rep in his region', !!supMade && supMade.outlet_id === out.id, JSON.stringify(supMade));

const otherReg = (await db.query('select id from public.regions where id <> $1 limit 1', [out.region_id])).rows[0];
if (otherReg) {
  const o2 = await db.query('insert into public.outlets (name, region_id) values ($1,$2) returning id', ['Other Region Outlet', otherReg.id]);
  const authR2 = (await db.query("insert into auth.users (email) values ('repz@sim.local') returning id")).rows[0].id;
  const rep2 = (await db.query('insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id) values ($1,$2,$3,$4,$5,$6) returning id', [authR2,'repz','Rep Z','team_leader',o2.rows[0].id,otherReg.id])).rows[0].id;
  let err = '';
  try { await as(authSup, () => insertScan(rep2, iccid('0001090006'))); } catch (e) { err = e.message; }
  ok('a supervisor cannot record for another region', /own region/i.test(err), err.split('\n')[0]);
} else {
  ok('a supervisor cannot record for another region (no second region in seed — skipped)', true);
}

console.log('');
let pass = 0;
for (const c of checks) { console.log((c.pass ? 'PASS  ' : 'FAIL  ') + c.name + (c.pass ? '' : '\n        ' + c.detail)); if (c.pass) pass++; }
console.log(`\n${pass}/${checks.length} add-record checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
