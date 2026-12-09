// Team-leader request -> admin approval -> automatic receipt -> allocation.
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
const otherLeader = await mkUser('lead2', 'team_leader', outlet.id, { regionId: outlet.region_id });

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// 1. only a team leader may submit
let refused = false;
try {
  await as(admin.authId, async () =>
    db.query(`select public.submit_stock_request('x', '[{"imsi":"63790001057985"}]'::jsonb)`));
} catch (e) { refused = /team leader/i.test(e.message); }
ok('an admin cannot submit a request', refused);

// 2. a team leader submits two records (one IMSI-only, one with both)
const ref = await as(leader.authId, async () =>
  (await db.query(`
    select public.submit_stock_request('weekly', $1::jsonb) as ref
  `, [[
    { imsi: '63790001057985' },
    { imsi: '63790001057986', iccid: '89252637990000005555' },
  ].map((i) => JSON.stringify(i)).join(',') && '[' + [
    { imsi: '63790001057985' },
    { imsi: '63790001057986', iccid: '89252637990000005555' },
  ].map((i) => JSON.stringify(i)).join(',') + ']'])).rows[0].ref);

ok('a team leader submits a request and gets a reference', /^REQ-\d{4}-\d{4}$/.test(String(ref)), String(ref));

const request = (await db.query(`select * from public.stock_requests where ref = $1`, [ref])).rows[0];
ok('the request is pending', request?.status === 'pending', JSON.stringify(request));
ok('the item count is stored', Number(request?.item_count) === 2, String(request?.item_count));

// 3. nothing enters stock yet
let stock = (await db.query(`select count(*)::int as n from public.stock_units`)).rows[0].n;
ok('pending records never enter stock', stock === 0, String(stock));

// 4. only an admin may review
refused = false;
try {
  await as(leader.authId, async () =>
    db.query(`select public.review_stock_request($1, array(select id from public.stock_request_items where request_id = $1))`, [request.id]));
} catch (e) { refused = /administrator/i.test(e.message); }
ok('a team leader cannot approve his own request', refused);

// 5. admin partially approves: first item only
const items = (await db.query(
  `select id, imsi from public.stock_request_items where request_id = $1 order by id`, [request.id],
)).rows;

const review = await as(admin.authId, async () =>
  (await db.query(`select public.review_stock_request($1, $2, 'only one for now') as r`, [
    request.id, '{' + items[0].id + '}',
  ])).rows[0].r);

ok('a partial approval is reported', review.status === 'partial' && Number(review.approved) === 1, JSON.stringify(review));

stock = (await db.query(`select count(*)::int as n from public.stock_units`)).rows[0].n;
ok('only the approved record became stock', stock === 1, String(stock));

const unit = (await db.query(`select iccid, imsi, status, holder_user_id from public.stock_units`)).rows[0];
ok('the card is held by the requester', unit.holder_user_id === leader.id, JSON.stringify(unit));
ok('the card is issued, not in_stock', unit.status === 'issued', JSON.stringify(unit));
ok('the IMSI is preserved', unit.imsi === '63790001057985', JSON.stringify(unit));

const rejectedItem = (await db.query(
  `select status from public.stock_request_items where id = $1`, [items[1].id],
)).rows[0];
ok('the other record is rejected', rejectedItem.status === 'rejected', JSON.stringify(rejectedItem));

const reqAfter = (await db.query(`select status from public.stock_requests where id = $1`, [request.id])).rows[0];
ok('the request status is partial', reqAfter.status === 'partial', JSON.stringify(reqAfter));

// 6. the team leader allocates to his own rep
const issued = await as(leader.authId, async () =>
  (await db.query(`select public.issue_stock($1, 1, 'to rep') as n`, [rep.id])).rows[0].n);
ok('the leader issues the approved card to his rep', Number(issued) === 1, String(issued));

const repUnit = (await db.query(`select holder_user_id from public.stock_units`)).rows[0];
ok('the card now belongs to the rep', repUnit.holder_user_id === rep.id, JSON.stringify(repUnit));

// 7. cannot issue to another team's rep
const otherRep = await mkUser('rep2', 'sales_rep', outlet.id, { leaderId: otherLeader.id });
refused = false;
try {
  await as(leader.authId, async () => db.query(`select public.issue_stock($1, 1, null)`, [otherRep.id]));
} catch (e) { refused = /own team/i.test(e.message); }
ok('a leader cannot issue to another team', refused);

// 8. the rep registers the card by ICCID -> registered
await as(rep.authId, async () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ('89252637990000001111', 'x', '0711234567', '0901234567')`));

// this card was IMSI-only, so an ICCID scan cannot claim it: it must be reported
const unassigned = (await db.query(
  `select count(*)::int as n from public.v_stock_unassigned where iccid = '89252637990000001111'`,
)).rows[0].n;
ok('an IMSI-only card scanned by ICCID is reported as unassigned', unassigned === 1, String(unassigned));

// 9. history is kept
const events = (await db.query(
  `select action from public.stock_request_events where request_id = $1 order by id`, [request.id],
)).rows.map((r) => r.action);
ok('submit and review are recorded', events.includes('submitted') && events.includes('partial'), JSON.stringify(events));

// 10. a second review of the same request is refused
refused = false;
try {
  await as(admin.authId, async () => db.query(`select public.review_stock_request($1, '{}', null)`, [request.id]));
} catch (e) { refused = /already/i.test(e.message); }
ok('a reviewed request cannot be reviewed again', refused);

// 11. pairing an IMSI card to its ICCID lets an ICCID scan claim it
const pairUnit = (await db.query(
  "select id from public.stock_units where imsi = '63790001057985'",
)).rows[0].id;

// The card now belongs to the rep, so he is the one who pairs it.
const paired = await as(rep.authId, async () =>
  (await db.query(
    "select public.pair_stock_unit('63790001057985', '89252637990000007777') as id",
  )).rows[0].id);
ok('an IMSI card can be paired with its ICCID', paired === pairUnit, String(paired));

await as(rep.authId, async () =>
  db.query(
    "insert into public.scans (iccid, customer_name, primary_number, secondary_number) values ('89252637990000007777', 'y', '0711234567', '0901234567')",
  ));

const pairedUnit = (await db.query(
  "select status, scan_id from public.stock_units where id = $1", [pairUnit],
)).rows[0];
ok('after pairing, an ICCID scan claims the card',
   pairedUnit.status === 'registered' && !!pairedUnit.scan_id, JSON.stringify(pairedUnit));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} request-workflow checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
