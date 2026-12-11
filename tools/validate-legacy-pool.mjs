// The legacy migration moves leader-held issued cards and nothing else.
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
const rep = await mk('rep', 'sales_rep', outlet.id, leader.id);

// legacy rows, exactly as an old load left them: the leader is the holder
const batch = (await db.query(`
  insert into public.stock_batches (code, iccid_from, iccid_to, quantity)
  values ('OLD', '89252637990000030001', '89252637990000030003', 3) returning id
`)).rows[0].id;

async function unit(iccid, holder, status, scanId = null) {
  await db.query(`
    insert into public.stock_units (iccid, batch_id, status, holder_user_id, holder_outlet_id, region_id, scan_id)
    values ($1,$2,$3,$4,$5,$6,$7)
  `, [iccid, batch, status, holder, outlet.id, outlet.region_id, scanId]);
}

await unit('89252637990000030001', leader.id, 'issued');      // should move to the pool
await unit('89252637990000030002', rep.id, 'issued');         // rep's card: untouched
// a registered card needs its scan, so make one first (as the leader, since the
// trigger wants a signed-in user)
await db.exec(`select set_config('request.jwt.claim.sub', '${leader.authId}', false)`);
await db.exec('set role authenticated');
const scan = (await db.query(`
  insert into public.scans (iccid, customer_name, primary_number, secondary_number, sales_rep_id)
  values ('89252637990000030003','x','0711234567','0901234567',$1) returning id
`, [leader.id])).rows[0].id;
await db.exec('reset role');
await unit('89252637990000030003', leader.id, 'registered', scan);  // leader's own scan: untouched

const before = (await db.query(`
  select count(*)::int as n from public.stock_units
   where holder_user_id = $1 and status = 'issued'
`, [leader.id])).rows[0].n;

// run the migration file as-is
await db.exec(readFileSync('../scripts/fix_outlet_own_legacy.sql', 'utf8'));

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

ok('there was something to migrate', before === 1, String(before));

const moved = (await db.query(
  `select holder_user_id, holder_outlet_id from public.stock_units where iccid = '89252637990000030001'`,
)).rows[0];
ok('the leader-held issued card is now the outlet pool',
   moved.holder_user_id === null && moved.holder_outlet_id === outlet.id,
   JSON.stringify(moved));

const repCard = (await db.query(
  `select holder_user_id from public.stock_units where iccid = '89252637990000030002'`,
)).rows[0];
ok("the rep's card is untouched", repCard.holder_user_id === rep.id, JSON.stringify(repCard));

const scanned = (await db.query(
  `select holder_user_id, status from public.stock_units where iccid = '89252637990000030003'`,
)).rows[0];
ok("the leader's scanned card stays his",
   scanned.holder_user_id === leader.id && scanned.status === 'registered',
   JSON.stringify(scanned));

const pool = (await db.query(`
  select count(*)::int as n from public.stock_units
   where holder_user_id is null and status = 'issued' and holder_outlet_id = $1
`, [outlet.id])).rows[0].n;
ok('the outlet pool now counts it', pool >= 1, String(pool));

// running it again changes nothing
await db.exec(readFileSync('../scripts/fix_outlet_own_legacy.sql', 'utf8'));
const again = (await db.query(`
  select count(*)::int as n from public.stock_units
   where holder_user_id in (select id from public.users where role = 'team_leader')
     and status = 'issued'
`)).rows[0].n;
ok('a second run finds nothing to move', again === 0, String(again));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} legacy migration checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
