// v75: the rep returns it himself, and the leader can see it.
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
  'schema_v74_return_recorded', 'schema_v75_return_direct',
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

const A = '89252637900010592001';
await as(lead.authId, () => db.query(`select public.receive_stock_list('B1','iccid', array[$1])`, [A]));
await as(lead.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2], null)`, [rep.id, A]));

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

const before = (await db.query(
  `select given, remaining, returned from public.v_rep_stock_stats where user_id = $1`, [rep.id])).rows[0];

// the rep returns it without giving a reason
const out = await as(rep.authId, () =>
  db.query(`select public.report_card($1,'returned',null) as r`, [A]).then((x) => x.rows[0].r));
ok('the rep can return without a reason', out?.ok === true, JSON.stringify(out));

const after = (await db.query(
  `select given, remaining, returned from public.v_rep_stock_stats where user_id = $1`, [rep.id])).rows[0];
ok('Given holds', Number(after.given) === Number(before.given), JSON.stringify({ before, after }));
ok('Returned rises', Number(after.returned) === Number(before.returned) + 1, JSON.stringify(after));

const card = (await db.query(
  `select status, holder_user_id from public.stock_units where iccid = $1`, [A])).rows[0];
ok('the card is back in the pool', card.status === 'issued' && card.holder_user_id === null,
  JSON.stringify(card));

const log = await as(lead.authId, () =>
  db.query(`select * from public.outlet_returns(10)`).then((x) => x.rows));
ok('the leader sees the return', log.length === 1 && log[0].iccid === A, JSON.stringify(log));
ok('with the rep and the outlet named',
  log[0]?.rep_name === 'rep' && log[0]?.outlet_name != null, JSON.stringify(log[0]));

// and the card can go to somebody else
const rep2 = await mk('rep2', 'sales_rep', outlet.id, lead.id);
const reissued = await as(lead.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2], null) as r`, [rep2.id, A])
    .then((x) => x.rows[0].r));
ok('it can be assigned to another rep', Number(reissued?.issued) === 1, JSON.stringify(reissued));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} direct-return checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
