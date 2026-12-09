// The IMSI -> ICCID rule, tested against the three real pairs.
import { deriveIccid, derivePair, isIccidValid, luhnDigit } from '../src/iccid.js';

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

const KNOWN = [
  ['637900000824160', '89252637900008241609'],
  ['637900001141004', '89252637900011410043'],
  ['637900001058181', '89252637900010581810'],
];

for (const [imsi, iccid] of KNOWN) {
  ok(`derives ${iccid} from ${imsi}`, deriveIccid(imsi) === iccid, String(deriveIccid(imsi)));
  ok(`the expected ICCID passes Luhn (${imsi})`, isIccidValid(iccid));
}

ok('the derived ICCID is 20 digits', String(deriveIccid(KNOWN[0][0])).length === 20);
ok('luhnDigit of a known payload', luhnDigit('8925263790000824160') === 9);

// Refusals: never derive on a guess.
ok('a 14-digit IMSI is refused', deriveIccid('63790000082416') === null);
ok('an IMSI from another prefix is refused', deriveIccid('639000000824160') === null);
ok('a 16-digit IMSI is refused', deriveIccid('6379000000824160') === null);
ok('an empty value is refused', deriveIccid('') === null);
ok('a non-numeric value is refused', deriveIccid('63790abc0824160') === null);

ok('derivePair returns both sides', JSON.stringify(derivePair(KNOWN[1][0])) ===
   JSON.stringify({ imsi: KNOWN[1][0], iccid: KNOWN[1][1] }));

// A tampered ICCID must fail validation.
ok('a tampered ICCID fails Luhn', isIccidValid('89252637900008241608') === false);

// Three more real pairs, given by the operator (2026-12-09).
const EXTRA = [
  ['637900001119519', '89252637900011195198'],
  ['637900001106106', '89252637900011061069'],
  ['637900001058119', '89252637900010581190'],
];

for (const [imsi, iccid] of EXTRA) {
  ok(`derives ${iccid} from ${imsi}`, deriveIccid(imsi) === iccid, String(deriveIccid(imsi)));
  ok(`reverse maps ${iccid} to ${imsi}`, '63790' + iccid.slice(9, 19) === imsi, '63790' + iccid.slice(9, 19));
  ok(`the ICCID passes Luhn (${iccid})`, isIccidValid(iccid));
}

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} iccid checks passed`);
process.exit(pass === checks.length ? 0 : 1);

