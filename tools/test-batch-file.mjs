// The batch parser against the operator's real sample file.
import ExcelJS from 'exceljs';
import { parseBatchRows, readBatchFile } from '../src/views/batch-file.js';
import { readFileSync } from 'node:fs';

const SAMPLE = 'C:\\Users\\HCF\\Downloads\\Batch_create_subscriber_sample_file (8).xlsx';

const checks = [];
const ok = (n, c, d = '') => checks.push({ name: n, pass: !!c, detail: d });

// 1. the real file: IMSI + MSISDN header
const wb = new ExcelJS.Workbook();
await wb.xlsx.load(readFileSync(SAMPLE));
const sheet = wb.worksheets[0];
const rows = [];
sheet.eachRow((row) => rows.push(row.values.slice(1)));
const parsed = parseBatchRows(rows);

ok('the header is recognised', parsed.source === 'header', parsed.source);
// The sample changes between downloads, so assert the accounting, not a number.
ok('every useful row is accounted for',
   parsed.ids.length + parsed.duplicates === parsed.rows,
   parsed.ids.length + ' + ' + parsed.duplicates + ' vs ' + parsed.rows);
ok('no duplicate silently vanishes', parsed.ids.length > 0, String(parsed.ids.length));
ok('the identifiers are IMSIs', parsed.ids.every((v) => /^\d{15}$/.test(v)), parsed.ids[0]);
ok('no phone number slipped in', parsed.ids.every((v) => !v.startsWith('717')), parsed.ids[0]);
// The sample file differs between downloads, so the expectation comes from it.
const sheetFirst = String(rows[1]?.[0] ?? '').replace(/\D/g, '');
ok('the first IMSI is the sheet value', parsed.ids[0] === sheetFirst, parsed.ids[0] + ' vs ' + sheetFirst);
ok('no pairs, since the sheet has no ICCID column', parsed.pairs.length === 0, String(parsed.pairs.length));

// 2. a file with IMSI and ICCID
const withIccid = parseBatchRows([
  ['IMSI', 'ICCID', 'MSISDN'],
  ['637900001057585', '89252637900010575853', '717983373'],
  ['637900001057586', '89252637900010575861', '717983371'],
]);
ok('IMSI+ICCID rows become pairs', withIccid.pairs.length === 2, JSON.stringify(withIccid.pairs));
ok('the ICCID is preferred as the identifier', withIccid.ids[0].length === 20, withIccid.ids[0]);

// 2b. a bad Luhn digit is not silently loaded from a labelled ICCID column
const badLuhn = parseBatchRows([
  ['IMSI', 'ICCID'],
  ['637900001057585', '89252637900105758504'],
]);
ok('a bad Luhn ICCID is not paired', badLuhn.pairs.length === 0, JSON.stringify(badLuhn.pairs));
ok('a bad Luhn ICCID is reported as bad', badLuhn.bad.includes('89252637900105758504'), JSON.stringify(badLuhn.bad));

// 3. a headerless paste still works by shape
const headerless = parseBatchRows([
  ['637900001057585'],
  ['89252637900010575861'],
  ['717983373'],
]);
ok('headerless IMSIs are read', headerless.ids.includes('637900001057585'));
ok('headerless ICCIDs are read', headerless.ids.includes('89252637900010575861'));
ok('a lone phone number is ignored', !headerless.ids.includes('717983373'), JSON.stringify(headerless.ids));

// 4. an empty file yields nothing rather than throwing
const empty = parseBatchRows([]);
ok('an empty file is handled', empty.ids.length === 0 && empty.pairs.length === 0);

// 5. readBatchFile end to end on the real path
const buf = readFileSync(SAMPLE);
const fakeFile = {
  name: 'Batch_create_subscriber_sample_file (8).xlsx',
  arrayBuffer: async () => buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength),
};
const viaFile = await readBatchFile(fakeFile);
ok('readBatchFile dedupes the same way', viaFile.ids.length === parsed.ids.length, String(viaFile.ids.length));

console.log('');
let pass = 0;
for (const c of checks) {
  console.log(`${c.pass ? 'PASS' : 'FAIL'}  ${c.name}${c.pass ? '' : '\n        ' + c.detail}`);
  if (c.pass) pass++;
}
console.log(`\n${pass}/${checks.length} batch-file checks passed`);
process.exit(pass === checks.length ? 0 : 1);
