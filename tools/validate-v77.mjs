// v77: Given stops drifting, and a restored card stops counting as damaged.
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
  'schema_v77_counts_truth', 'schema_v78_restore_to_pool', 'schema_v81_given_union',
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
const stats = async () =>
  (await db.query(`select given, held, remaining, damaged, returned
                     from public.v_rep_stock_stats where user_id = $1`, [rep.id])).rows[0];

const admin = await mk('admin', 'admin', outlet.id);
const lead = await mk('lead', 'team_leader', outlet.id);
const rep = await mk('rep', 'sales_rep', outlet.id, lead.id);

const A = '89252637900010593001';

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

await as(lead.authId, () => db.query(`select public.receive_stock_list('B1','iccid', array[$1])`, [A]));
await as(lead.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2], null)`, [rep.id, A]));

const s1 = await stats();
ok('one card issued: given 1, held 1',
  Number(s1.given) === 1 && Number(s1.held) === 1, JSON.stringify(s1));

// damaged, then restored, then reissued
await as(rep.authId, () => db.query(`select public.report_card($1,'damaged','cracked')`, [A]));
const s2 = await stats();
ok('damaged: given stays 1, damaged 1, held 0',
  Number(s2.given) === 1 && Number(s2.damaged) === 1 && Number(s2.held) === 0, JSON.stringify(s2));

await as(admin.authId, () => db.query(`select public.restore_stock($1,'repaired')`, [A]));
const s3 = await stats();
ok('restored: damaged drops to 0', Number(s3.damaged) === 0, JSON.stringify(s3));

await as(lead.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2], null)`, [rep.id, A]));
const s4 = await stats();
ok('reissued: given still 1 (not 2)', Number(s4.given) === 1, JSON.stringify(s4));
ok('reissued: held back to 1', Number(s4.held) === 1, JSON.stringify(s4));

// a card created by hand (no movement) still counts, because it exists
const B = '89252637900010593002';
await db.query(`
  insert into public.stock_units (iccid, status, holder_user_id, holder_outlet_id, region_id)
  values ($1, 'issued', $2, $3, $4)`, [B, rep.id, outlet.id, outlet.region_id]);
const s5 = await stats();
ok('a card with no movement still counts in Given',
  Number(s5.given) === 2 && Number(s5.held) === 2, JSON.stringify(s5));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} count checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
