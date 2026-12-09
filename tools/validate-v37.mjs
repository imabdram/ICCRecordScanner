// An IMSI-only card can be received: the movement log no longer needs an ICCID.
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
const authId = (await db.query(`insert into auth.users (email) values ('lead@sim.local') returning id`)).rows[0].id;
const leaderId = (await db.query(`
  insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id)
  values ($1,'lead','Lead','team_leader',$2,$3) returning id
`, [authId, outlet.id, outlet.region_id])).rows[0].id;

const as = async (fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// 1. receive an IMSI-only list (this used to throw)
let made = 0;
let failure = '';
try {
  made = await as(async () =>
    (await db.query(
      `select public.receive_stock_list('B-imsi','imsi', array['637900001057985','637900001057986']) as n`,
    )).rows[0].n);
} catch (e) { failure = String(e.message).split('\n')[0]; }
ok('an IMSI-only batch loads', Number(made) === 2, failure || String(made));

// 2. a movement row exists for each card
const movements = (await db.query(
  `select iccid, imsi, to_status from public.stock_movements order by id`,
)).rows;
ok('two received movements are logged', movements.length === 2, JSON.stringify(movements));
ok('each row carries the IMSI', movements.every((m) => m.imsi && !m.iccid), JSON.stringify(movements));
ok('the status is recorded', movements.every((m) => m.to_status === 'issued'), JSON.stringify(movements));

// 3. issuing to a rep still logs
const rep = (await db.query(`select id from public.users where role = 'sales_rep' limit 1`)).rows[0];
if (rep) {
  await as(() => db.query(`select public.issue_stock_by_identifier($1, array['637900001057985'], null)`, [rep.id]));
  const moved = (await db.query(
    `select from_user_id, to_user_id, imsi from public.stock_movements
      where from_user_id is not null order by id desc limit 1`,
  )).rows[0];
  ok('the assignment carries the IMSI', !!moved?.imsi, JSON.stringify(moved));
}

// 4. a movement with neither identifier is still rejected
let rejected = false;
try {
  await db.query(`insert into public.stock_movements (unit_id, to_status)
                  select id, 'issued' from public.stock_units limit 1`);
} catch (e) { rejected = /needs_identifier|null value/i.test(e.message); }
ok('a movement with no identifier is rejected', rejected);

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} movement checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
