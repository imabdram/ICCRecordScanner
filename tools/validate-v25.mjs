// Bulk pairing, write-off, and the card history view.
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

// Three IMSI-only cards held by the leader.
const batch = (await db.query(`
  insert into public.stock_batches (code, iccid_from, iccid_to, quantity)
  values ('P', '63790001057985', '63790001057987', 3) returning id
`)).rows[0].id;

for (const imsi of ['63790001057985', '63790001057986', '63790001057987']) {
  await db.query(`
    insert into public.stock_units (imsi, batch_id, status, holder_user_id, holder_outlet_id, region_id)
    values ($1, $2, 'issued', $3, $4, $5)
  `, [imsi, batch, leader.id, outlet.id, outlet.region_id]);
}

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// 1. bulk pairing
const pairs = JSON.stringify([
  { imsi: '63790001057985', iccid: '89252637990000001001' },
  { imsi: '63790001057986', iccid: '89252637990000001002' },
  { imsi: '63790009999999', iccid: '89252637990000001003' },
]);
const paired = await as(leader.authId, async () =>
  (await db.query(`select public.pair_stock_units($1::jsonb) as r`, [pairs])).rows[0].r);

ok('two of three pairs are applied', Number(paired.paired) === 2, JSON.stringify(paired));
ok('the unknown IMSI is reported', (paired.missing ?? []).length === 1, JSON.stringify(paired));

const stored = (await db.query(
  `select iccid from public.stock_units where imsi = '63790001057985'`,
)).rows[0];
ok('the ICCID is stored on the card', stored.iccid === '89252637990000001001', JSON.stringify(stored));

// 2. a conflicting ICCID is refused
const conflict = await as(leader.authId, async () =>
  (await db.query(
    `select public.pair_stock_units($1::jsonb) as r`,
    [JSON.stringify([{ imsi: '63790001057987', iccid: '89252637990000001001' }])],
  )).rows[0].r);
ok('an ICCID already used by another card is refused', (conflict.conflict ?? []).length === 1,
   JSON.stringify(conflict));

// 3. a rep cannot write off a card he does not hold
let refused = false;
try {
  await as(rep.authId, async () =>
    db.query(`select public.write_off_stock(array['89252637990000001001'], 'damaged', 'dropped')`));
  refused = (await db.query(`select status from public.stock_units where iccid = '89252637990000001001'`)).rows[0].status === 'issued';
} catch (e) { refused = true; }
ok('a rep cannot write off stock', refused);

// 4. the leader writes one off as damaged
const wrote = await as(leader.authId, async () =>
  (await db.query(
    `select public.write_off_stock(array['89252637990000001002'], 'damaged', 'cracked') as r`,
  )).rows[0].r);
ok('the leader writes off a damaged card', Number(wrote.written_off) === 1, JSON.stringify(wrote));

const damaged = (await db.query(
  `select status, holder_user_id from public.stock_units where iccid = '89252637990000001002'`,
)).rows[0];
ok('the card leaves circulation', damaged.status === 'damaged' && damaged.holder_user_id === null,
   JSON.stringify(damaged));

// 5. a write-off without a reason is refused
let noReason = false;
try {
  await as(leader.authId, async () =>
    db.query(`select public.write_off_stock(array['89252637990000001001'], 'returned', '')`));
} catch (e) { noReason = /reason/i.test(e.message); }
ok('a write-off needs a reason', noReason);

// 6. history shows the whole life of a card
const hist = (await db.query(
  `select to_status, actor_name from public.v_stock_unit_history
    where iccid = '89252637990000001002' order by movement_id`,
)).rows;
ok('history records the card life', hist.length >= 2, JSON.stringify(hist));
ok('history records the write-off', hist.some((h) => h.to_status === 'damaged'), JSON.stringify(hist));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} pairing/write-off checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
