// Two leaders in one outlet share its stock; a rep's card still needs admin.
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

const leadA = await mk('leadA', 'team_leader', outlet.id);
const leadB = await mk('leadB', 'team_leader', outlet.id);
const repA = await mk('repA', 'sales_rep', outlet.id, leadA.id);
const repB = await mk('repB', 'sales_rep', outlet.id, leadB.id);

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// A loads three cards
await as(leadA.authId, () =>
  db.query(`select public.receive_stock_list('B1','iccid',
    array['89252637990000011001','89252637990000011002','89252637990000011003'])`));

// B, a colleague in the same outlet, can assign one to his own rep
const byB = await as(leadB.authId, async () =>
  (await db.query(`select public.issue_stock_by_identifier($1, array['89252637990000011001'], null) as r`,
    [repB.id])).rows[0].r);
ok("a colleague in the outlet can assign A's card", Number(byB.issued) === 1, JSON.stringify(byB));

const holder = (await db.query(
  `select holder_user_id from public.stock_units where iccid = '89252637990000011001'`)).rows[0];
ok('the card is with B\'s rep', holder.holder_user_id === repB.id, JSON.stringify(holder));

// B cannot take that card back from repB? he can: repB reports to him
// A cannot take it: repB is not his rep
const byA = await as(leadA.authId, async () =>
  (await db.query(`select public.issue_stock_by_identifier($1, array['89252637990000011001'], null) as r`,
    [repA.id])).rows[0].r);
ok('a card with another team\'s rep is not assignable', Number(byA.issued) === 0, JSON.stringify(byA));

// a leader from another outlet still cannot
const otherOutlet = (await db.query(
  `select id, region_id from public.outlets where id <> $1 limit 1`, [outlet.id])).rows[0];
if (otherOutlet) {
  const leadC = await mk('leadC', 'team_leader', otherOutlet.id);
  let refused = false;
  try {
    await as(leadC.authId, async () =>
      db.query(`select public.issue_stock_by_identifier($1, array['89252637990000011002'], null)`,
        [repA.id]));
  } catch (e) {
    // Outlet isolation may refuse the target outright, which is stronger.
    refused = /own team|outside|not exist/i.test(e.message);
  }
  ok('another outlet cannot use the pool', refused);
}

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} outlet-pool checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
