// History shows a rep's own scans, other people's scans of his cards, and unassigned ones.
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
    [authId, username, username, role, outletId, outlet.region_id, tl],
  )).rows[0].id;
  return { id, authId };
}
const leader = await mk('lead', 'team_leader', outlet.id);
const y = await mk('rep_y', 'sales_rep', outlet.id, leader.id);
const x = await mk('rep_x', 'sales_rep', outlet.id, leader.id);

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

await as(leader.authId, () =>
  db.query("select public.receive_stock('L','89252637990000007000','89252637990000007001',2,null,'iccid')"));
await as(leader.authId, () =>
  db.query(`select public.issue_stock_by_identifier($1,'{89252637990000007000}',null)`, [y.id]));

// X scans Y's card
await as(x.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ('89252637990000007000','foreign','0711234567','0901234567')`));

// X scans a card that was never in inventory
await as(x.authId, () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ('89999999999999999999','unknown','0711234567','0901234567')`));

const xRows = (await db.query(
  `select iccid, action, other_name, by_name from public.v_rep_history
    where rep_id = $1 order by occurred_at`, [x.id],
)).rows;
ok("X's history has the foreign scan as an assignment to him",
   xRows.some((r) => r.iccid === '89252637990000007000' && r.action === 'scanned'),
   JSON.stringify(xRows));
ok('it names the rep the card came from',
   xRows.some((r) => r.other_name === 'rep_y'), JSON.stringify(xRows));
ok('a scan of a card not in stock appears',
   xRows.some((r) => r.action === 'scanned (card not in stock)'), JSON.stringify(xRows));

const yRows = (await db.query(
  `select iccid, action, other_name from public.v_rep_history
    where rep_id = $1 order by occurred_at`, [y.id],
)).rows;
ok("Y's history shows the card was scanned by another rep",
   yRows.some((r) => r.iccid === '89252637990000007000' && r.action === 'scanned by another rep'),
   JSON.stringify(yRows));
ok('and names the rep who scanned it',
   yRows.some((r) => r.other_name === 'rep_x'), JSON.stringify(yRows));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} history checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
