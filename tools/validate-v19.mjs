// Inventory: issue from the warehouse to a supervisor, down to a rep, then a scan
// claims the card. Also checks the balance view and the reconciliation view.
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
]) {
  try {
    await db.exec(readFileSync(f, 'utf8'));
  } catch (e) {
    console.log('FAIL loading ' + f + ': ' + String(e.message).split('\n')[0]);
    await db.close();
    process.exit(1);
  }
}

const outlets = (await db.query(`select id, region_id from public.outlets order by name`)).rows;
const outletA = outlets[0];
const otherRegion = (await db.query(
  `select o.id, o.region_id from public.outlets o where o.region_id <> $1 limit 1`, [outletA.region_id],
)).rows[0];

async function mkUser(username, role, outletId, extras = {}) {
  const authId = (await db.query(`insert into auth.users (email) values ($1) returning id`,
    [`${username}@sim.local`])).rows[0].id;
  const id = (await db.query(`
    insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id, team_leader_id)
    values ($1,$2,$3,$4,$5,$6,$7) returning id
  `, [authId, username, username, role, outletId, extras.regionId ?? null, extras.leaderId ?? null])).rows[0].id;
  return { id, authId };
}

const admin = await mkUser('adm', 'admin', outletA.id);
const leader = await mkUser('lead', 'team_leader', outletA.id);
const rep = await mkUser('rep', 'sales_rep', outletA.id, { leaderId: leader.id });
const outsiderLeader = await mkUser('lead2', 'team_leader', otherRegion.id);
const outsiderRep = await mkUser('rep2', 'sales_rep', otherRegion.id, { leaderId: outsiderLeader.id });

// A batch of 10 cards.
const batch = (await db.query(`
  insert into public.stock_batches (code, iccid_from, iccid_to, quantity, created_by)
  values ('AMT-TEST', '89252637990000001000', '89252637990000001009', 10, $1) returning id
`, [admin.id])).rows[0].id;

await db.query(`
  insert into public.stock_units (iccid, batch_id, status, holder_user_id, holder_outlet_id, region_id)
  select '8925263799000000' || (1000 + g), $1, 'issued', $2, $3, $4
  from generate_series(0, 9) g
`, [batch, leader.id, outletA.id, outletA.region_id]);

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });
const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

// 1. team leader issues 4 cards to his rep
let issued = await as(leader.authId, async () =>
  (await db.query(`select public.issue_stock($1, 4, 'weekly issue') as n`, [rep.id])).rows[0].n);
ok('a team leader issues 4 cards to his rep', Number(issued) === 4, String(issued));

const balances = (await db.query(`
  select issued, registered, remaining from public.v_stock_by_rep where user_id = $1
`, [rep.id])).rows[0];
ok('the rep balance shows 4 issued', Number(balances.issued) === 4, JSON.stringify(balances));

// 2. a scan claims a card
await db.exec(`select set_config('request.jwt.claim.sub', '${rep.authId}', false)`);
await db.exec('set role authenticated');
await db.query(`
  insert into public.scans (iccid, customer_name, primary_number, secondary_number)
  values ('89252637990000001000', 'Test', '0711234567', '0901234567')
`);
await db.exec('reset role');

const unit = (await db.query(`
  select status, scan_id from public.stock_units where iccid = '89252637990000001000'
`)).rows[0];
ok('the scanned card becomes registered', unit.status === 'registered', JSON.stringify(unit));
ok('it is linked to the scan', !!unit.scan_id, JSON.stringify(unit));

const after = (await db.query(`
  select issued, registered, remaining from public.v_stock_by_rep where user_id = $1
`, [rep.id])).rows[0];
ok('the balance moves from remaining to registered',
   Number(after.registered) === 1 && Number(after.remaining) === 3, JSON.stringify(after));

// 3. movements were written
const moves = (await db.query(`select count(*)::int as n from public.stock_movements where iccid = '89252637990000001000'`)).rows[0].n;
ok('movements are logged for the card', moves >= 1, String(moves));

// 4. a scan of a card never issued is reported, not silently accepted
await db.exec(`select set_config('request.jwt.claim.sub', '${rep.authId}', false)`);
await db.exec('set role authenticated');
await db.query(`
  insert into public.scans (iccid, customer_name, primary_number, secondary_number)
  values ('89252637990000009999', 'Ghost', '0711234567', '0901234567')
`);
await db.exec('reset role');
const unassigned = (await db.query(`select count(*)::int as n from public.v_stock_unassigned where iccid = '89252637990000009999'`)).rows[0].n;
ok('an unissued card shows up as unassigned', unassigned === 1, String(unassigned));

// 5. a team leader cannot issue outside his outlet
let refused = false;
try {
  await as(leader.authId, async () => db.query(`select public.issue_stock($1, 1, null)`, [outsiderRep.id]));
} catch (e) { refused = true; }
ok('a team leader cannot issue to another outlet', refused);

// 6. outlet report counts the cards
const outletRow = (await db.query(`
  select issued, registered from public.v_stock_by_outlet where outlet_id = $1
`, [outletA.id])).rows[0];
ok('the outlet report counts issued cards', Number(outletRow.issued) === 9, JSON.stringify(outletRow));
ok('the outlet report counts registered cards', Number(outletRow.registered) === 1, JSON.stringify(outletRow));

// 7. receiving a delivery creates one unit per card
const received = await as(admin.authId, async () =>
  (await db.query(
    "select public.receive_stock('AMT-TEST-2', '89252637990000002000', '89252637990000002004', 5, 'second delivery') as n",
  )).rows[0].n);
ok('receiving a delivery creates the units', Number(received) === 5, String(received));

const stockRow = (await db.query(
  "select count(*)::int as n from public.stock_units where iccid like '8925263799000000200%' and status = 'in_stock'",
)).rows[0].n;
ok('the new cards start as in_stock', stockRow === 5, String(stockRow));

// 8. the real IMSI range: 63790001057985 -> 63790001058184 is 200 cards
const imsi = await as(admin.authId, async () =>
  (await db.query(
    "select public.receive_stock('AMT-IMSI-1', '63790001057985', '63790001058184', 200, 'imsi batch', 'imsi') as n",
  )).rows[0].n);
ok('a 200-card IMSI range creates 200 units', Number(imsi) === 200, String(imsi));

const imsiFirst = (await db.query(
  "select imsi, status from public.stock_units where imsi = '63790001057985'",
)).rows[0];
const imsiLast = (await db.query(
  "select imsi from public.stock_units where imsi = '63790001058184'",
)).rows[0];
ok('the first IMSI is stored', imsiFirst?.imsi === '63790001057985', JSON.stringify(imsiFirst));
ok('the last IMSI is stored', imsiLast?.imsi === '63790001058184', JSON.stringify(imsiLast));
ok('IMSI cards start in stock', imsiFirst?.status === 'in_stock', JSON.stringify(imsiFirst));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} inventory checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
