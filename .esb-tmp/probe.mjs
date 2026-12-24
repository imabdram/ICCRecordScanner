import { PGlite } from '../../_tools/node_modules/@electric-sql/pglite/dist/index.js';
import { readFileSync, readdirSync } from 'node:fs';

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

const names = readdirSync('scripts')
  .filter((f) => /^schema_v\d+_/.test(f) && Number(f.match(/v(\d+)/)[1]) <= 91)
  .map((f) => f.replace(/\.sql$/, ''))
  .sort((a, b) => Number(a.match(/v(\d+)/)[1]) - Number(b.match(/v(\d+)/)[1]));

for (const n of names) {
  await db.exec(readFileSync(`scripts/${n}.sql`, 'utf8'));
  if (n === 'schema_v2_greenfield') await db.exec(readFileSync('scripts/seed_v2.sql', 'utf8'));
}

const outlet = (await db.query('select id, region_id from public.outlets limit 1')).rows[0];
const repAuthId = (await db.query(`insert into auth.users (email) values ('rep@sim.local') returning id`)).rows[0].id;
const leadAuthId = (await db.query(`insert into auth.users (email) values ('lead@sim.local') returning id`)).rows[0].id;
await db.query(
  `insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id)
   values ($1,'rep','rep','sales_rep',$2,$3)`, [repAuthId, outlet.id, outlet.region_id]);
await db.query(
  `insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id)
   values ($1,'lead','lead','team_leader',$2,$3)`, [leadAuthId, outlet.id, outlet.region_id]);
const repId = (await db.query('select id from public.users where username=\'rep\'').rows[0]).id;
const leadId = (await db.query('select id from public.users where username=\'lead\'').rows[0]).id;

const as = async (id, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${id}', false); set role authenticated;`);
  try { return await fn(); } finally { await db.exec('reset role'); }
};

const luhnDigit = (payload) => {
  let sum = 0; let double = true;
  for (let i = payload.length - 1; i >= 0; i -= 1) {
    let digit = Number(payload[i]);
    if (double) { digit *= 2; if (digit > 9) digit -= 9; }
    sum += digit; double = !double;
  }
  return (10 - (sum % 10)) % 10;
};
let seq = 0;
const nextIds = () => {
  seq += 1;
  const payload = '8925263799' + String(seq).padStart(9, '0');
  return { iccid: payload + luhnDigit(payload), imsi: '6379000' + String(seq).padStart(8, '0') };
};
const report = (authId, unit, status, reason) =>
  as(authId, () => db.query(`select public.report_card($1,$2,$3,null) as r`, [unit.iccid, status, reason]).then((r) => r.rows[0].r)));
const issue = (authId, rep, iccid) =>
  as(authId, () => db.query(`select public.issue_stock_by_identifier($1,array[$2],null) as r`, [rep, iccid]).then((r) => r.rows[0].r)));

const stats = (id) => as(id, () => db.query(
  `select given, remaining, registered, damaged, returned from public.v_rep_stock_stats where user_id=$1`, [id])
  .then((r) => r.rows[0]));

// card 1: assigned (available), then damaged
const a = nextIds();
console.log('a ids', a);
await as(leadAuthId, () => db.query(`select public.receive_stock_list('B1','iccid', array[$1])`, [a.iccid]));
console.log('issue a:', await issue(leadAuthId, repId, a.iccid));
console.log('stats after issue:', await stats(repAuthId));
await report(repAuthId, a, 'damaged', 'cracked');
console.log('stats after damage:', await stats(repAuthId));

// card 2: assigned, then returned
const b = nextIds();
console.log('b ids', b);
await as(leadAuthId, () => db.query(`select public.receive_stock_list('B1','iccid', array[$1])`, [b.iccid]));
console.log('issue b:', await issue(leadAuthId, repId, b.iccid));
await report(repAuthId, b, 'returned', 'Normal return');
console.log('stats after return:', await stats(repAuthId));

// card 3: assigned, then scanned
const c = nextIds();
console.log('c ids', c);
await as(leadAuthId, () => db.query(`select public.receive_stock_list('B1','iccid', array[$1])`, [c.iccid]));
console.log('issue c:', await issue(leadAuthId, repId, c.iccid));
const stock = (await db.query('select status from public.stock_units where iccid=$1', [c.iccid])).rows[0];
console.log('c status before scan:', stock);
await as(repAuthId, () => db.query(`insert into public.scans (iccid, customer_name, primary_number, secondary_number, created_at) values ($1,'Cust','0711234567','0901234567',now())`, [c.iccid]));
console.log('c status after scan:', (await db.query('select status from public.stock_units where iccid=$1', [c.iccid])).rows[0]);

console.log('rep stats final:', await stats(repAuthId));
console.log('history as rep:', await as(repAuthId, () => db.query(`select iccid,to_status from public.v_stock_unit_history`).then((r) => r.rows)));
console.log('returned_cards as rep:', await as(repAuthId, () => db.query(`select iccid from public.returned_cards(500)`).then((r) => r.rows)));
await db.close();
