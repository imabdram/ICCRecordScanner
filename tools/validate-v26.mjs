// Direct receive: a team leader's delivery lands in his own stock-in.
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

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// 1. a team leader receives 5 cards directly
const made = await as(leader.authId, async () =>
  (await db.query(
    "select public.receive_stock('L-1', '63790001057985', '63790001057989', 5, null, 'imsi') as n",
  )).rows[0].n);
ok('a team leader can receive stock', Number(made) === 5, String(made));

// 2. the cards are his, not the warehouse
const mine = (await db.query(
  `select count(*)::int as n from public.stock_units
    where holder_user_id = $1 and status = 'issued' and imsi like '6379000105798%'`,
  [leader.id],
)).rows[0].n;
ok('the cards land in his own stock-in', mine === 5, String(mine));

const warehouse = (await db.query(
  `select count(*)::int as n from public.stock_units where holder_user_id is null and status = 'in_stock'`,
)).rows[0].n;
ok('nothing is left in the warehouse', warehouse === 0, String(warehouse));

// 3. a rep still cannot receive
let refused = false;
try {
  await as(rep.authId, async () =>
    db.query("select public.receive_stock('R-1', '63790001058000', '63790001058001', 2, null, 'imsi')"));
} catch (e) { refused = /role/i.test(e.message); }
ok('a sales rep cannot receive stock', refused);

// 4. an admin still stocks the warehouse
const adminMade = await as(admin.authId, async () =>
  (await db.query(
    "select public.receive_stock('A-1', '89252637990000002000', '89252637990000002002', 3, null, 'iccid') as n",
  )).rows[0].n);
ok('an admin still receives into the warehouse', Number(adminMade) === 3, String(adminMade));

const wh = (await db.query(
  `select count(*)::int as n from public.stock_units where holder_user_id is null and status = 'in_stock'`,
)).rows[0].n;
ok('the admin delivery is unassigned', wh === 3, String(wh));

// 5. the leader can issue from it, and the balance moves
const issued = await as(leader.authId, async () =>
  (await db.query(`select public.issue_stock_by_identifier($1, array['63790001057985'], null) as r`,
    [rep.id])).rows[0].r);
ok('the leader issues one card to his rep', Number(issued.issued) === 1, JSON.stringify(issued));

const balance = (await db.query(
  `select remaining from public.v_stock_by_rep where user_id = $1`, [leader.id],
)).rows[0];
ok('his remaining drops to 4', Number(balance?.remaining) === 4, JSON.stringify(balance));

// 6. the request workflow still exists and still works
const ref = await as(leader.authId, async () =>
  (await db.query(
    `select public.submit_stock_request('still here', $1::jsonb) as ref`,
    [JSON.stringify([{ imsi: '63790001099999' }])],
  )).rows[0].ref);
ok('the request workflow is untouched', /^REQ-/.test(String(ref)), String(ref));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} direct-receive checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
