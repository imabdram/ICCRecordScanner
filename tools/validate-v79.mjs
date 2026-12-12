// v79: no warehouse, loads go to the pool, the supervisor sees the region.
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
const outlet2 = (await db.query(`select id, region_id from public.outlets where id <> $1 and region_id = $2 limit 1`,
  [outlet.id, outlet.region_id])).rows[1] ?? null;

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
const sup = await mk('sup', 'supervisor', outlet.id);

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

const A = '89252637900010594001';
await as(lead.authId, () => db.query(`select public.receive_stock_list('B1','iccid', array[$1])`, [A]));

const card = (await db.query(
  `select status, holder_user_id, holder_outlet_id from public.stock_units where iccid = $1`, [A])).rows[0];
ok('a load lands in the outlet pool', card.status === 'issued' && card.holder_user_id === null
  && card.holder_outlet_id === outlet.id, JSON.stringify(card));

// an old warehouse card is migrated by re-running the file
await db.query(`
  insert into public.stock_batches (code, iccid_from, iccid_to, quantity, created_by)
  values ('OLD', '89252637900010594999', '89252637900010594999', 1, $1)`, [lead.id]);
await db.query(`
  insert into public.stock_units (iccid, batch_id, status)
  select '89252637900010594999', id, 'in_stock' from public.stock_batches where code = 'OLD'`);
await db.exec(readFileSync('../scripts/schema_v79_no_warehouse_region_stock.sql', 'utf8'));

const leftovers = (await db.query(`select count(*)::int as n from public.stock_units where status = 'in_stock'`)).rows[0].n;
ok('no card is left in the warehouse', leftovers === 0, String(leftovers));

const migrated = (await db.query(
  `select status, holder_outlet_id from public.stock_units where iccid = '89252637900010594999'`)).rows[0];
ok('the old warehouse card joined its loader\'s outlet',
  migrated.status === 'issued' && migrated.holder_outlet_id === outlet.id, JSON.stringify(migrated));

// a supervisor sees the region's pools
const region = await as(sup.authId, () =>
  db.query(`select * from public.region_stock(100)`).then((x) => x.rows));
ok('the supervisor sees the region stock', region.length >= 1, String(region.length));
ok('and each row names its outlet', region.every((r) => r.outlet_name), JSON.stringify(region[0]));

// a leader cannot read it
let refused = false;
try {
  await as(lead.authId, () => db.query(`select * from public.region_stock(10)`));
} catch (e) {
  refused = /supervisor/i.test(e.message);
}
ok('a team leader cannot read the region stock', refused);

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} warehouse checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
