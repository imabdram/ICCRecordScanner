// v86: the strict ICCID rule, exercised against the full migration chain.
// Run from tools/: node validate-v86.mjs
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

const files = [
  'schema_v2_greenfield', 'seed_v2', 'schema_v5_login_only', 'schema_v10_vouchers',
  'schema_v11_supervisor_region', 'schema_v12_region_scope', 'schema_v13_user_region',
  'schema_v18_require_team_leader', 'schema_v19_inventory', 'schema_v20_stock_requests',
  'schema_v21_issue_by_identifier', 'schema_v22_inventory_repair', 'schema_v23_assignment_history',
  'schema_v24_request_requester', 'schema_v25_bulk_pairing_writeoff', 'schema_v26_direct_receive',
  'schema_v27_receive_list', 'schema_v28_rep_stats', 'schema_v29_writeoff_scope',
  'schema_v30_scan_stock_link', 'schema_v31_active_reps', 'schema_v32_rep_history',
  'schema_v33_scan_assignments', 'schema_v34_link_scans', 'schema_v35_batches',
  'schema_v36_delete_batch', 'schema_v37_movement_imsi', 'schema_v38_scan_by_imsi',
  'schema_v39_match_suffix', 'schema_v40_return_stock', 'schema_v41_load_limit',
  'schema_v42_history_truth', 'schema_v43_app_lookups', 'schema_v44_card_requests',
  'schema_v45_delete_approval', 'schema_v46_leader_visibility', 'schema_v47_requests_v2',
  'schema_v48_drop_overload', 'schema_v49_card_lists', 'schema_v50_request_ambiguity',
  'schema_v51_approval_detail', 'schema_v52_approve_assigns', 'schema_v53_fast_inventory',
  'schema_v54_restore_stock', 'schema_v57_outlet_pool', 'schema_v58_scan_unassigned',
  'schema_v59_leaders_as_holders', 'schema_v60_outlet_owned', 'schema_v61_scan_needs_approval',
  'schema_v62_last_issue', 'schema_v63_pair_pool', 'schema_v64_fix_imsi_as_iccid',
  'schema_v65_validate_digits', 'schema_v66_imsi_15_digits', 'schema_v67_pool_reports_backup',
  'schema_v68_supervisor_region', 'schema_v69_available_stock', 'schema_v70_outlet_names',
  'schema_v71_approve_scan_safe', 'schema_v72_return_to_pool', 'schema_v73_return_approval',
  'schema_v74_return_recorded', 'schema_v75_return_direct', 'schema_v76_team_numbers',
  'schema_v77_counts_truth', 'schema_v78_restore_to_pool', 'schema_v79_no_warehouse_region_stock',
  'schema_v80_resolve_scans', 'schema_v81_given_union', 'schema_v82_reconciliation_count',
  'schema_v83_leader_add_stock', 'schema_v84_delete_scan', 'schema_v85_approve_adopts',
  'schema_v86_strict_iccid',
];

for (const name of files) {
  try {
    await db.exec(readFileSync(`../scripts/${name}.sql`, 'utf8'));
  } catch (e) {
    console.log('FAIL loading ' + name + ': ' + String(e.message).split('\n')[0]);
    await db.close();
    process.exit(1);
  }
}

const outlet = (await db.query(`select id, region_id from public.outlets order by name limit 1`)).rows[0];
async function mk(username, role, outletId, tl = null) {
  const authId = (await db.query(`insert into auth.users (email) values ($1) returning id`, [`${username}@sim.local`])).rows[0].id;
  const id = (await db.query(
    `insert into public.users (auth_user_id, username, full_name, role, outlet_id, region_id, team_leader_id)
     values ($1,$2,$3,$4,$5,$6,$7) returning id`,
    [authId, username, username, role, outletId, outlet.region_id, tl])).rows[0].id;
  return { id, authId };
}
const as = async (authId, fn) => {
  await db.exec(`select set_config('request.jwt.claim.sub', '${authId}', false)`);
  await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
};
const fails = async (fn) => {
  try { await fn(); return ''; } catch (e) { return String(e.message); }
};

const lead = await mk('lead', 'team_leader', outlet.id);
const rep = await mk('rep', 'sales_rep', outlet.id, lead.id);

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// Six real operator pairs: every ICCID is 20 digits, starts 89 and passes Luhn.
const A = '89252637900008241609';
const B = '89252637900011410043';
const C = '89252637900010581810';
const D = '89252637990000001234';
const E = '89252637900011195198';
const F = '89252637900011061069';
const IMSI_A = '637900000824160';
const IMSI_B = '637900001141004';
const IMSI_C = '637900001058181';
const IMSI_E = '637900001119519';
const IMSI_F = '637900001106106';
const BAD_LUHN = '89252637900008241608';
const BAD_PREFIX = '79252637900008241609';
const TOO_SHORT = '8925263790000824160';
const TOO_LONG = '892526379000082416091';

// ------------------------------------------------------ 1. the rule itself ---
for (const [label, value, expected] of [
  ['valid', A, true], ['bad Luhn', BAD_LUHN, false], ['wrong prefix', BAD_PREFIX, false],
  ['19 digits', TOO_SHORT, false], ['21 digits', TOO_LONG, false], ['an IMSI', IMSI_A, false],
]) {
  const got = (await db.query(`select public.iccid_is_valid($1) as v`, [value])).rows[0].v;
  ok(`iccid_is_valid: ${label}`, got === expected, String(got));
}
for (const [label, value, expected] of [
  ['real 15-digit IMSI', IMSI_A, true], ['14 digits', IMSI_A.slice(0, 14), false],
  ['20-digit ICCID', A, false],
]) {
  const got = (await db.query(`select public.imsi_is_valid($1) as v`, [value])).rows[0].v;
  ok(`imsi_is_valid: ${label}`, got === expected, String(got));
}
const converted = (await db.query(`select public.imsi_to_iccid($1) as v`, [IMSI_A])).rows[0].v;
ok('IMSI -> ICCID conversion is unchanged', converted === A, String(converted));
const reversed = (await db.query(`select public.iccid_to_imsi($1) as v`, [A])).rows[0].v;
ok('ICCID -> IMSI conversion is unchanged', reversed === IMSI_A, String(reversed));

// --------------------------------------------------- 2. scan / stock tables --
await as(rep.authId, () => db.query(
  `insert into public.scans (iccid, customer_name, primary_number, secondary_number)
   values ($1,'Customer','0711234567','0901234567')`, [A]));
ok('a valid scan is stored',
  (await db.query(`select count(*)::int as n from public.scans where iccid = $1`, [A])).rows[0].n === 1);

for (const [label, value] of [
  ['bad Luhn', BAD_LUHN], ['wrong prefix', BAD_PREFIX], ['19 digits', TOO_SHORT], ['21 digits', TOO_LONG],
]) {
  const err = await fails(() => as(rep.authId, () => db.query(
    `insert into public.scans (iccid, customer_name, primary_number, secondary_number)
     values ($1,'Customer','0711234567','0901234567')`, [value])));
  ok(`scans table refuses ${label}`, /check constraint|iccid_is_valid/.test(err), err);
}

const unitErr = await fails(() => db.query(
  `insert into public.stock_units (iccid, status, holder_outlet_id) values ($1,'issued',$2)`,
  [BAD_LUHN, outlet.id]));
ok('stock_units table refuses an invalid ICCID', /iccid_is_valid|stock_units_iccid_strict/.test(unitErr), unitErr);

// --------------------------------------------------------- 3. list loading ---
const loaded = await as(lead.authId, () => db.query(
  `select public.receive_stock_list('V86-L1','iccid', array[$1,$2]) as n`, [A, B]).then((r) => r.rows[0].n));
ok('a list of valid ICCIDs loads', Number(loaded) === 2, String(loaded));

for (const [label, value] of [
  ['bad Luhn', BAD_LUHN], ['wrong prefix', BAD_PREFIX], ['19 digits', TOO_SHORT], ['21 digits', TOO_LONG],
]) {
  const err = await fails(() => as(lead.authId, () => db.query(
    `select public.receive_stock_list('V86-BAD','iccid', array[$1])`, [value])));
  ok(`list load refuses ${label}`, /20-digit number starting 89 with a valid check digit/.test(err), err);
}

const imsiLoaded = await as(lead.authId, () => db.query(
  `select public.receive_stock_list('V86-I1','imsi', array[$1]) as n`, [IMSI_B]).then((r) => r.rows[0].n));
ok('a real 15-digit IMSI still loads', Number(imsiLoaded) === 1, String(imsiLoaded));
const imsiErr = await fails(() => as(lead.authId, () => db.query(
  `select public.receive_stock_list('V86-I2','imsi', array[$1])`, [IMSI_B.slice(0, 14)])));
ok('a 14-digit IMSI is still refused', /exactly 15/.test(imsiErr), imsiErr);

// ------------------------------------------------------ 4. leader adds stock -
const added = await as(lead.authId, () => db.query(
  `select public.leader_add_to_stock(array[$1,$2,$3,$4]) as r`,
  [D, BAD_LUHN, BAD_PREFIX, TOO_SHORT]).then((x) => x.rows[0].r));
ok('leader add keeps only valid ICCIDs',
  Number(added.added) === 1 && added.invalid.length === 3, JSON.stringify(added));
ok('the accepted card is in stock',
  (await db.query(`select count(*)::int as n from public.stock_units where iccid = $1`, [D])).rows[0].n === 1);

// --------------------------------------------------------------- 5. pairing --
await db.query(
  `insert into public.stock_units (imsi, status, holder_user_id, holder_outlet_id, region_id)
   values ($1,'issued',$2,$3,$4)`, [IMSI_C, rep.id, outlet.id, outlet.region_id]);
const paired = await as(rep.authId, () => db.query(
  `select public.pair_stock_unit($1,$2) as id`, [IMSI_C, C]).then((x) => x.rows[0].id));
ok('a valid IMSI/ICCID pair is stored', !!paired &&
  (await db.query(`select iccid from public.stock_units where id = $1`, [paired])).rows[0].iccid === C);

const pairErr = await fails(() => as(rep.authId, () => db.query(
  `select public.pair_stock_unit($1,$2)`, [IMSI_C, BAD_LUHN])));
ok('single pairing refuses a bad Luhn digit', /Luhn check/.test(pairErr), pairErr);

await db.query(
  `insert into public.stock_units (imsi, status, holder_user_id, holder_outlet_id, region_id)
   values ($1,'issued',$2,$3,$4)`, [IMSI_E, rep.id, outlet.id, outlet.region_id]);
const bulk = await as(rep.authId, () => db.query(
  `select public.pair_stock_units(jsonb_build_array(
     jsonb_build_object('imsi',$1::text,'iccid',$2::text),
     jsonb_build_object('imsi',$1::text,'iccid',$3::text))) as r`,
  [IMSI_E, E, BAD_LUHN]).then((x) => x.rows[0].r));
ok('bulk pairing counts the bad ICCID as invalid',
  Number(bulk.paired) === 1 && bulk.invalid.length === 1, JSON.stringify(bulk));

const bulkShortImsi = await as(rep.authId, () => db.query(
  `select public.pair_stock_units(jsonb_build_array(
     jsonb_build_object('imsi',$1::text,'iccid',$2::text))) as r`,
  [IMSI_A.slice(0, 14), A]).then((x) => x.rows[0].r));
ok('bulk pairing refuses a 14-digit IMSI',
  Number(bulkShortImsi.paired) === 0 && bulkShortImsi.invalid.length === 1,
  JSON.stringify(bulkShortImsi));

// ----------------------------------------------------- 6. requests and scans -
const reqErr = await fails(() => as(rep.authId, () => db.query(
  `select public.request_cards('scan', 1, array[$1], null, null)`, [BAD_LUHN])));
ok('a request with an invalid ICCID is refused', /Invalid identifier/.test(reqErr), reqErr);
const req = await as(rep.authId, () => db.query(
  `select public.request_cards('scan', 1, array[$1], null, null) as id`, [IMSI_A]).then((x) => x.rows[0].id));
ok('a request with a 15-digit IMSI still works', !!req, String(req));

const rangeErr = await fails(() => as(lead.authId, () => db.query(
  `select public.receive_stock('V86-R1',$1,$2,2,null,'iccid')`, [A, '89252637900008241610'])));
ok('an ICCID range is refused instead of storing bad check digits', /Luhn check/.test(rangeErr), rangeErr);
const singleRange = await as(lead.authId, () => db.query(
  `select public.receive_stock('V86-R2',$1,$1,1,null,'iccid') as n`, [F]).then((x) => x.rows[0].n));
ok('a valid single-card ICCID range still works', Number(singleRange) === 1, String(singleRange));
const imsiRange = await as(lead.authId, () => db.query(
  `select public.receive_stock('V86-R3',$1,$1,1,null,'imsi') as n`, [IMSI_F]).then((x) => x.rows[0].n));
ok('a 15-digit IMSI range still works', Number(imsiRange) === 1, String(imsiRange));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} strict ICCID checks passed`);
await db.close();
process.exit(pass === checks.length ? 0 : 1);
