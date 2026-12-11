// The special one-off: every scanned card ends up with its scanner.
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

for (const f of [
  '../scripts/schema_v2_greenfield.sql',
  '../scripts/seed_v2.sql',
  '../scripts/schema_v5_login_only.sql',
  '../scripts/schema_v10_vouchers.sql',
  '../scripts/schema_v11_supervisor_region.sql',
  '../scripts/schema_v12_region_scope.sql',
  '../scripts/schema_v13_user_region.sql',
  '../scripts/schema_v18_require_team_leader.sql',
  '../scripts/schema_v19_inventory.sql',
  '../scripts/schema_v20_stock_requests.sql',
  '../scripts/schema_v21_issue_by_identifier.sql',
  '../scripts/schema_v22_inventory_repair.sql',
  '../scripts/schema_v23_assignment_history.sql',
  '../scripts/schema_v24_request_requester.sql',
  '../scripts/schema_v25_bulk_pairing_writeoff.sql',
  '../scripts/schema_v26_direct_receive.sql',
  '../scripts/schema_v27_receive_list.sql',
  '../scripts/schema_v28_rep_stats.sql',
  '../scripts/schema_v29_writeoff_scope.sql',
  '../scripts/schema_v30_scan_stock_link.sql',
  '../scripts/schema_v31_active_reps.sql',
  '../scripts/schema_v32_rep_history.sql',
  '../scripts/schema_v33_scan_assignments.sql',
  '../scripts/schema_v34_link_scans.sql',
  '../scripts/schema_v35_batches.sql',
  '../scripts/schema_v36_delete_batch.sql',
  '../scripts/schema_v37_movement_imsi.sql',
  '../scripts/schema_v38_scan_by_imsi.sql',
  '../scripts/schema_v39_match_suffix.sql',
  '../scripts/schema_v40_return_stock.sql',
  '../scripts/schema_v41_load_limit.sql',
  '../scripts/schema_v42_history_truth.sql',
  '../scripts/schema_v43_app_lookups.sql',
  '../scripts/schema_v44_card_requests.sql',
  '../scripts/schema_v45_delete_approval.sql',
  '../scripts/schema_v46_leader_visibility.sql',
  '../scripts/schema_v47_requests_v2.sql',
  '../scripts/schema_v48_drop_overload.sql',
  '../scripts/schema_v49_card_lists.sql',
  '../scripts/schema_v50_request_ambiguity.sql',
  '../scripts/schema_v51_approval_detail.sql',
  '../scripts/schema_v52_approve_assigns.sql',
  '../scripts/schema_v53_fast_inventory.sql',
  '../scripts/schema_v54_restore_stock.sql',
  '../scripts/schema_v57_outlet_pool.sql',
  '../scripts/schema_v58_scan_unassigned.sql',
  '../scripts/schema_v59_leaders_as_holders.sql',
  '../scripts/schema_v60_outlet_owned.sql',
  '../scripts/schema_v61_scan_needs_approval.sql',
  '../scripts/schema_v62_last_issue.sql',
]) {
  try {
    await db.exec(readFileSync(f, 'utf8'));
  } catch (e) {
    console.log('FAIL loading ' + f + ': ' + String(e.message).split('\n')[0]);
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

const leader = await mk('lead', 'team_leader', outlet.id);
const repA = await mk('repA', 'sales_rep', outlet.id, leader.id);
const repB = await mk('repB', 'sales_rep', outlet.id, leader.id);

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const UNKNOWN = '89252637990000033001';  // no card at all
const OTHERS = '89252637990000033002';   // card belongs to repB

// repB holds a card
await as(leader.authId, () =>
  db.query(`select public.receive_stock_list('B1','iccid', array[$1])`, [OTHERS]));
await as(leader.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1, array[$2], null)`, [repB.id, OTHERS]));

// repA scans both
for (const iccid of [UNKNOWN, OTHERS]) {
  await as(repA.authId, () =>
    db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
              values ($1,'x','0711234567','0901234567')`, [iccid]));
}

const before = (await db.query(`
  select count(*)::int as n from public.scans sc
   join public.users u on u.id = sc.sales_rep_id
   left join public.stock_units su on su.iccid = sc.iccid
   where su.id is null or su.holder_user_id is distinct from sc.sales_rep_id
`)).rows[0].n;

await db.exec(readFileSync('../scripts/fix_assign_scanned_cards.sql', 'utf8'));

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

ok('there were unmatched scans before', before === 2, String(before));

const after = (await db.query(`
  select count(*)::int as n from public.scans sc
   join public.users u on u.id = sc.sales_rep_id
   left join public.stock_units su on su.iccid = sc.iccid
   where su.id is null or su.holder_user_id is distinct from sc.sales_rep_id
`)).rows[0].n;
ok('none remain afterwards', after === 0, String(after));

const made = (await db.query(
  `select holder_user_id, status, scan_id from public.stock_units where iccid = $1`, [UNKNOWN])).rows[0];
ok('the unknown card was created for the scanner',
   made?.holder_user_id === repA.id && made.status === 'registered' && !!made.scan_id,
   JSON.stringify(made));

const moved = (await db.query(
  `select holder_user_id, status from public.stock_units where iccid = $1`, [OTHERS])).rows[0];
ok("the other rep's card moved to the scanner",
   moved?.holder_user_id === repA.id && moved.status === 'registered', JSON.stringify(moved));

// second run changes nothing
await db.exec(readFileSync('../scripts/fix_assign_scanned_cards.sql', 'utf8'));
const again = (await db.query(`
  select count(*)::int as n from public.scans sc
   join public.users u on u.id = sc.sales_rep_id
   left join public.stock_units su on su.iccid = sc.iccid
   where su.id is null or su.holder_user_id is distinct from sc.sales_rep_id
`)).rows[0].n;
ok('a second run is a no-op', again === 0, String(again));

const cards = (await db.query(
  `select count(*)::int as n from public.stock_units where holder_user_id = $1`, [repA.id])).rows[0].n;
ok('the scanner now holds both', cards === 2, String(cards));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} assignment checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
