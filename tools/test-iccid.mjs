// The IMSI -> ICCID rule, tested against the three real pairs.
import {
  ICCID_RE,
  deriveIccid,
  derivePair,
  identifierProblem,
  isIccid,
  isIccidValid,
  isImsi,
  luhnDigit,
} from '../src/iccid.js';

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

// The shared shape rule: 20 digits, starting 89, Luhn digit included.
const GOOD = '89252637900008241609';
ok('a real 20-digit ICCID is accepted by isIccid', isIccid(GOOD));
ok('ICCID_RE is exactly 20 digits', ICCID_RE.test(GOOD) && !ICCID_RE.test(GOOD.slice(0, 19)));
ok('19 digits are refused', !isIccid(GOOD.slice(0, 19)));
ok('21 digits are refused', !isIccid(GOOD + '1'));
ok('a number not starting 89 is refused', !isIccid('79252637900008241609'));
ok('a wrong Luhn digit is refused', !isIccid('89252637900008241608'));
ok('separators are not silently accepted', !isIccid('89 2526 3790 0000 8241 609'));
ok('isIccidValid also refuses the wrong prefix', !isIccidValid('79252637900008241609'));
ok('isIccidValid refuses a wrong length', !isIccidValid(GOOD.slice(0, 19)));
ok('identifierProblem is empty for a valid ICCID', identifierProblem(GOOD) === '');
ok('identifierProblem explains a bad Luhn digit', /check digit/.test(identifierProblem('89252637900008241608')));

// IMSI stays its own rule: exactly 15 digits, no ICCID/Luhn test.
ok('a real 15-digit IMSI is still accepted', isImsi('637900000824160'));
ok('a 14-digit IMSI is still refused', !isImsi('63790000082416'));
ok('a 16-digit IMSI is still refused', !isImsi('6379000000824160'));
ok('identifierProblem accepts a valid IMSI', identifierProblem('637900000824160') === '');
ok('an IMSI is not an ICCID', !isIccid('637900000824160'));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} iccid checks passed`);
process.exit(pass === checks.length ? 0 : 1);

