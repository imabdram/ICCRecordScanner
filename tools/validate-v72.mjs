// Returning a card must put it back in the pool, not write it off.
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
  'schema_v71_approve_scan_safe', 'schema_v72_return_to_pool',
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

const A = '89252637900010590001';
const B = '89252637900010590002';

await as(lead.authId, () =>
  db.query(`select public.receive_stock_list('B1','iccid', array[$1,$2])`, [A, B]));
await as(lead.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2,$3], null)`, [rep.id, A, B]));

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// the rep returns one from the app
const out = await as(rep.authId, () =>
  db.query(`select public.report_card($1,'returned','Wrong card') as r`, [A]).then((x) => x.rows[0].r));
const card = (await db.query(
  `select status, holder_user_id, holder_outlet_id from public.stock_units where iccid = $1`, [A])).rows[0];
ok('app return leaves the pool-ready status', card.status === 'issued', JSON.stringify(card));
ok('and no holder', card.holder_user_id === null, JSON.stringify(card));
ok('and keeps the outlet', card.holder_outlet_id === outlet.id, JSON.stringify(card));

// the leader takes the other one back from the website
const back = await as(lead.authId, () =>
  db.query(`select public.return_stock($1, array[$2], null) as r`, [rep.id, B]).then((x) => x.rows[0].r));
const card2 = (await db.query(
  `select status, holder_user_id from public.stock_units where iccid = $1`, [B])).rows[0];
ok('website return clears the holder', card2.holder_user_id === null, JSON.stringify(card2));
ok('website return keeps it issued', card2.status === 'issued', JSON.stringify(card2));

// and both are available again
const avail = await as(lead.authId, () =>
  db.query(`select count(*)::int as n from public.available_stock(null, 100, 0)`).then((x) => x.rows[0].n));
ok('both returned cards can be assigned again', avail >= 2, String(avail));

// damaged still leaves circulation
await as(lead.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2], null)`, [rep.id, A]));
await as(rep.authId, () => db.query(`select public.report_card($1,'damaged','Cracked')`, [A]));
const broken = (await db.query(
  `select status, holder_user_id from public.stock_units where iccid = $1`, [A])).rows[0];
ok('damaged still leaves circulation', broken.status === 'damaged' && broken.holder_user_id === null,
  JSON.stringify(broken));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} return checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
