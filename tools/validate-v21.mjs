// Issue by typed ICCID: found, missing, and not-yours paths.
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
const otherRep = await mkUser('rep2', 'sales_rep', outlet.id, { leaderId: otherLeader.id });

// the leader holds three cards, the other leader holds one
const batch = (await db.query(`
  insert into public.stock_batches (code, iccid_from, iccid_to, quantity)
  values ('T', '89252637990000001000', '89252637990000001999', 1000) returning id
`, [])).rows[0].id;

async function mkUnit(iccid, holder) {
  await db.query(`
    insert into public.stock_units (iccid, batch_id, status, holder_user_id, holder_outlet_id, region_id)
    values ($1, $2, 'issued', $3, $4, $5)
  `, [iccid, batch, holder, outlet.id, outlet.region_id]);
}

await mkUnit('89252637990000001111', leader.id);
await mkUnit('89252637990000001112', leader.id);
await mkUnit('89252637990000001113', leader.id);
await mkUnit('89252637990000002222', otherLeader.id);

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// 1. issue two typed ICCIDs to his rep
const result = await as(leader.authId, async () =>
  (await db.query(
    `select public.issue_stock_by_identifier($1, array['89252637990000001111','89252637990000001112'], 'typed') as r`,
    [rep.id],
  )).rows[0].r);

ok('two typed ICCIDs are issued', Number(result.issued) === 2, JSON.stringify(result));
ok('nothing is reported missing', (result.missing ?? []).length === 0, JSON.stringify(result));

const holder = (await db.query(
  `select holder_user_id from public.stock_units where iccid = '89252637990000001111'`,
)).rows[0];
ok('the card moved to the rep', holder.holder_user_id === rep.id, JSON.stringify(holder));

// 2. an unknown ICCID is reported, not silently skipped
const missing = await as(leader.authId, async () =>
  (await db.query(
    `select public.issue_stock_by_identifier($1, array['89252637990009999999'], null) as r`,
    [rep.id],
  )).rows[0].r);
ok('an unknown ICCID is reported missing', (missing.missing ?? []).length === 1, JSON.stringify(missing));
ok('it issues nothing', Number(missing.issued) === 0, JSON.stringify(missing));

// 3. someone else's card is refused
const foreign = await as(leader.authId, async () =>
  (await db.query(
    `select public.issue_stock_by_identifier($1, array['89252637990000002222'], null) as r`,
    [rep.id],
  )).rows[0].r);
ok("another leader's card is refused", (foreign.not_yours ?? []).length === 1, JSON.stringify(foreign));

// 4. cannot issue to another team's rep
let refused = false;
try {
  await as(leader.authId, async () =>
    db.query(`select public.issue_stock_by_identifier($1, array['89252637990000001113'], null)`, [otherRep.id]));
} catch (e) { refused = /own team/i.test(e.message); }
ok('a leader cannot issue to another team', refused);

// 5. an IMSI can be typed instead of an ICCID
await db.query(`update public.stock_units set iccid = null, imsi = '63790001057985'
                 where iccid = '89252637990000001113'`);
const byImsi = await as(leader.authId, async () =>
  (await db.query(
    `select public.issue_stock_by_identifier($1, array['63790001057985'], null) as r`,
    [rep.id],
  )).rows[0].r);
ok('an IMSI can be issued by typing it', Number(byImsi.issued) === 1, JSON.stringify(byImsi));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} typed-issue checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
