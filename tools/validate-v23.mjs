// Approval -> TL stock-in -> rep stock-in, with history and a lock.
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

async function mkUser(username, role, outletId, extras = {}) {
  const authId = (await db.query(`insert into auth.users (email) values ($1) returning id`,
    [`${username}@sim.local`])).rows[0].id;
  const id = (await db.query(`
    insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id, team_leader_id)
    values ($1,$2,$3,$4,$5,$6,$7) returning id
  `, [authId, username, username, role, outletId, extras.regionId ?? null, extras.leaderId ?? null])).rows[0].id;
  return { id, authId };
}

const admin = await mkUser('adm', 'admin', outlet.id, { regionId: outlet.region_id });
const leader = await mkUser('lead', 'team_leader', outlet.id, { regionId: outlet.region_id });
const rep = await mkUser('rep', 'sales_rep', outlet.id, { leaderId: leader.id });
const rep2 = await mkUser('rep2', 'sales_rep', outlet.id, { leaderId: leader.id });

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// 1. TL requests three ICCIDs, admin approves all
const ref = await as(leader.authId, async () =>
  (await db.query(
    `select public.submit_stock_request('batch', $1::jsonb) as ref`,
    [JSON.stringify([
      { iccid: '89252637990000001111' },
      { iccid: '89252637990000001112' },
      { iccid: '89252637990000001113' },
    ])],
  )).rows[0].ref);

const req = (await db.query(`select id from public.stock_requests where ref = $1`, [ref])).rows[0];
const ids = (await db.query(
  `select id from public.stock_request_items where request_id = $1 order by id`, [req.id],
)).rows.map((r) => r.id);

await as(admin.authId, async () =>
  db.query(`select public.review_stock_request($1, $2, null)`, [req.id, '{' + ids.join(',') + '}']));

// 2. all three are in the leader's stock-in
const leaderStock = (await db.query(
  `select remaining, registered from public.v_stock_by_rep where user_id = $1`, [leader.id],
)).rows[0];
ok('approved cards land in the team leader stock-in', Number(leaderStock?.remaining) === 3,
   JSON.stringify(leaderStock));

// 3. the leader assigns one to rep 1
const firstId = '89252637990000001111';
const issued = await as(leader.authId, async () =>
  (await db.query(`select public.issue_stock_by_identifier($1, $2, 'assignment') as r`,
    [rep.id, `{${firstId}}`])).rows[0].r);
ok('the leader assigns a card to a rep', Number(issued.issued) === 1, JSON.stringify(issued));

const afterLeader = (await db.query(
  `select remaining from public.v_stock_by_rep where user_id = $1`, [leader.id],
)).rows[0];
const afterRep = (await db.query(
  `select remaining from public.v_stock_by_rep where user_id = $1`, [rep.id],
)).rows[0];
ok('the leader stock drops by one', Number(afterLeader?.remaining) === 2, JSON.stringify(afterLeader));
ok('the rep stock rises by one', Number(afterRep?.remaining) === 1, JSON.stringify(afterRep));

// 4. history carries leader, employee, identifiers, quantity, time
const history = (await db.query(
  `select team_leader_id, employee_id, iccid, quantity, created_at
     from public.v_stock_assignments where iccid = $1`, [firstId],
)).rows[0];
ok('assignment history records the leader', history?.team_leader_id === leader.id, JSON.stringify(history));
ok('assignment history records the employee', history?.employee_id === rep.id, JSON.stringify(history));
ok('assignment history records quantity 1', Number(history?.quantity) === 1, JSON.stringify(history));
ok('assignment history records a timestamp', !!history?.created_at, JSON.stringify(history));

// 5. the card cannot be reassigned to a second rep
const again = await as(leader.authId, async () =>
  (await db.query(`select public.issue_stock_by_identifier($1, $2, null) as r`,
    [rep2.id, `{${firstId}}`])).rows[0].r);
// Refused either as 'not yours' (the leader no longer holds it) or as 'locked'
// (assigned to a rep). Both mean: it cannot be handed out twice.
ok('a card assigned to a rep cannot be handed to another rep',
   Number(again.issued) === 0 &&
     ((again.locked ?? []).length === 1 || (again.not_yours ?? []).length === 1),
   JSON.stringify(again));

const stillRep1 = (await db.query(
  `select holder_user_id from public.stock_units where iccid = $1`, [firstId],
)).rows[0];
ok('it still belongs to the first rep', stillRep1.holder_user_id === rep.id, JSON.stringify(stillRep1));

// 6. an admin may move it on
const moved = await as(admin.authId, async () =>
  (await db.query(`select public.issue_stock_by_identifier($1, $2, 'admin fix') as r`,
    [rep2.id, `{${firstId}}`])).rows[0].r);
ok('an admin can move a locked card', Number(moved.issued) === 1, JSON.stringify(moved));

// 7. identifiers are unique: the same ICCID cannot be added twice
let duplicateRefused = false;
try {
  await as(leader.authId, async () =>
    db.query(`select public.submit_stock_request('dup', $1::jsonb)`,
      [JSON.stringify([{ iccid: '89252637990000001112' }])]));
} catch (e) { duplicateRefused = /already in stock/i.test(e.message); }
ok('a card already in stock cannot be requested again', duplicateRefused);

// 8. registration still works and moves the balance
await as(rep2.authId, async () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ('89252637990000001111', 'x', '0711234567', '0901234567')`));

const registered = (await db.query(
  `select status, scan_id from public.stock_units where iccid = $1`, [firstId],
)).rows[0];
ok('registration still claims the card', registered.status === 'registered' && !!registered.scan_id,
   JSON.stringify(registered));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} transfer checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
