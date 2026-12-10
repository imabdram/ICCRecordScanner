// A rep can read his leader's row, and v_my_profile returns the name.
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
  '../scripts/schema_v46_leader_visibility.sql',
]) {
  await db.exec(readFileSync(f, 'utf8'));
}

const outlet = (await db.query(`select id, region_id from public.outlets order by name limit 1`)).rows[0];
async function mk(username, role, outletId, tl = null) {
  const authId = (await db.query(`insert into auth.users (email) values ($1) returning id`, [`${username}@sim.local`])).rows[0].id;
  const id = (await db.query(
    `insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id, team_leader_id)
     values ($1,$2,$3,$4,$5,$6,$7) returning id`,
    [authId, username, `${username} name`, role, outletId, outlet.region_id, tl])).rows[0].id;
  return { id, authId };
}

const leader = await mk('lead', 'team_leader', outlet.id);
const rep = await mk('rep', 'sales_rep', outlet.id, leader.id);

const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// the rep can see the leader's row
const visible = await as(rep.authId, async () =>
  (await db.query(`select full_name from public.users where id = $1`, [leader.id])).rows);
ok('a rep can read his leader', visible.length === 1, JSON.stringify(visible));

// the profile view carries the name
const profile = await as(rep.authId, async () =>
  (await db.query(`select team_leader_name from public.v_my_profile`)).rows[0]);
ok('v_my_profile returns the team leader name',
   profile?.team_leader_name === 'lead name', JSON.stringify(profile));

// and he cannot see a rep from another team
const leader2 = await mk('lead2', 'team_leader', outlet.id);
const other = await mk('other', 'sales_rep', outlet.id, leader2.id);
const hidden = await as(rep.authId, async () =>
  (await db.query(`select full_name from public.users where id = $1`, [other.id])).rows);
ok('another rep is still hidden', hidden.length === 0, JSON.stringify(hidden));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} leader-visibility checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
