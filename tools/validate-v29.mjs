// Per-rep stats: given survives a write-off, and a leader can write off his rep's card.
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

const leader = await mkUser('lead', 'team_leader', outlet.id, { regionId: outlet.region_id });
const rep = await mkUser('rep', 'sales_rep', outlet.id, { leaderId: leader.id });

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// leader loads 5 cards, assigns 3, rep scans 1
await as(leader.authId, async () =>
  db.query("select public.receive_stock('L', '89252637990000005000', '89252637990000005004', 5, null, 'iccid')"));

const ids = ['89252637990000005000', '89252637990000005001', '89252637990000005002'];
await as(leader.authId, async () =>
  db.query(`select public.issue_stock_by_identifier($1, $2, null)`, [rep.id, '{' + ids.join(',') + '}']));

await as(rep.authId, async () =>
  db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number)
            values ('89252637990000005000', 'x', '0711234567', '0901234567')`));

const before = (await db.query(
  `select given, remaining, registered, damaged, returned from public.v_rep_stock_stats where user_id = $1`,
  [rep.id],
)).rows[0];
ok('the rep is given 3 cards', Number(before.given) === 3, JSON.stringify(before));
ok('remaining is 2 after one scan', Number(before.remaining) === 2, JSON.stringify(before));
ok('scanned is 1', Number(before.registered) === 1, JSON.stringify(before));

// the leader writes off one damaged card held by his rep
const wrote = await as(leader.authId, async () =>
  (await db.query(
    `select public.write_off_stock(array['89252637990000005001'], 'damaged', 'cracked') as r`,
  )).rows[0].r);
ok('a leader writes off a card held by his rep', Number(wrote.written_off) === 1, JSON.stringify(wrote));

const after = (await db.query(
  `select given, remaining, registered, damaged, returned from public.v_rep_stock_stats where user_id = $1`,
  [rep.id],
)).rows[0];
ok('given still reads 3 (history is kept)', Number(after.given) === 3, JSON.stringify(after));
ok('remaining drops to 1', Number(after.remaining) === 1, JSON.stringify(after));
ok('damaged reads 1', Number(after.damaged) === 1, JSON.stringify(after));
ok('given = remaining + scanned + damaged + returned',
   Number(after.given) ===
     Number(after.remaining) + Number(after.registered) + Number(after.damaged) + Number(after.returned),
   JSON.stringify(after));

// a leader of another team cannot write off this rep's card
const other = await mkUser('lead2', 'team_leader', outlet.id, { regionId: outlet.region_id });
const refused = await as(other.authId, async () =>
  (await db.query(
    `select public.write_off_stock(array['89252637990000005002'], 'damaged', 'x') as r`,
  )).rows[0].r);
ok("another leader cannot write off this rep's card",
   (refused.not_yours ?? []).length === 1 && Number(refused.written_off) === 0,
   JSON.stringify(refused));

// the history shows the rep's movements
const hist = (await db.query(
  `select to_status from public.v_rep_stock_history where rep_id = $1`, [rep.id],
)).rows;
ok('the rep history lists movements', hist.length >= 2, JSON.stringify(hist));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} rep-stats checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
