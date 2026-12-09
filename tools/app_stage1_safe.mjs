// Stage 1 (safe): remove e-voucher and SMS reading.
// Every edit is anchored on text that occurs exactly once, and applied by line
// range computed from those anchors — not by indexOf on a short snippet.
import { readFileSync, writeFileSync } from 'node:fs';

const path = 'lib/main.dart';
const original = readFileSync(path, 'utf8').replace(/\r\n/g, '\n');
const lines = original.split('\n');

function findLine(predicate, from = 0) {
  for (let i = from; i < lines.length; i += 1) if (predicate(lines[i])) return i;
  return -1;
}

function removeRange(startMarker, endMarker) {
  const start = findLine((l) => l.includes(startMarker));
  if (start < 0) throw new Error('start not found: ' + startMarker);
  const end = findLine((l) => l.includes(endMarker), start + 1);
  if (end < 0) throw new Error('end not found after ' + startMarker);
  lines.splice(start, end - start);
}

// 1. imports
for (let i = lines.length - 1; i >= 0; i -= 1) {
  if (/^import '(voucher_page|vouchers)\.dart';$/.test(lines[i].trim())) lines.splice(i, 1);
}

// 2. pushVouchers + pushVouchersSoon, between their doc comment and the next doc
removeRange('/// Uploads vouchers the website has not seen.', '/// Downloads the records this user may see');

// 3. syncNow keeps push + pull
const syncLine = lines.findIndex((l) => l.trim() === 'await pushVouchers();');
if (syncLine < 0) throw new Error('pushVouchers call not found');
lines.splice(syncLine, 1);

// 4. state field
const field = lines.findIndex((l) => l.trim() === 'double _voucherToday = 0;');
if (field < 0) throw new Error('voucher field not found');
lines.splice(field, 1);

// 5. initState call
const initCall = lines.findIndex((l) => l.trim() === '_refreshVoucherTotal();');
if (initCall < 0) throw new Error('refresh call not found');
lines.splice(initCall, 1);

// 6. the two helpers, from their doc comment to the dispose that follows them
removeRange(
  "/// Today's e-voucher total, shown in the drawer without opening the sheet.",
  '@override',
);

// 7. drawer arguments
{
  const start = lines.findIndex((l) => l.trim() === 'voucherToday: _voucherToday,');
  if (start < 0) throw new Error('drawer argument not found');
  let end = start;
  while (!lines[end].includes('},')) end += 1;
  lines.splice(start, end - start + 1);
}

// 8. drawer fields
for (const name of ['required this.voucherToday,', 'required this.onVoucher,']) {
  const i = lines.findIndex((l) => l.trim() === name);
  if (i < 0) throw new Error('missing ' + name);
  lines.splice(i, 1);
}
for (const name of ['final double voucherToday;', 'final Future<void> Function() onVoucher;']) {
  const i = lines.findIndex((l) => l.trim() === name);
  if (i < 0) throw new Error('missing ' + name);
  lines.splice(i, 1);
}

// 9. the E-voucher tile
{
  const start = lines.findIndex((l) => l.includes('// E-voucher lives here rather than as a tab'));
  if (start < 0) throw new Error('voucher tile not found');
  const end = lines.findIndex((l, i) => i > start && l.includes('leading: const Icon(Icons.settings_outlined),'));
  if (end < 0) throw new Error('settings tile not found');
  // remove up to (but not including) the settings ListTile opener
  let cut = end;
  while (!lines[cut].includes('ListTile(')) cut -= 1;
  lines.splice(start, cut - start);
}

// 10. the stale comment about the shared voucher schema
{
  const i = lines.findIndex((l) => l.includes('Shared schema with the voucher store'));
  if (i >= 0) lines[i] = '// Shared schema with the record store (db_schema.dart): one file, one';
}

writeFileSync(path, lines.join('\n'), 'utf8');
console.log('main.dart cleaned');

// check: no voucher references, no duplicate classes
const text = lines.join('\n');
const leftover = text.split('\n').filter((l) => /voucher|Voucher/i.test(l));
console.log('voucher references left:', leftover.length);
const names = new Map();
const dups = [];
lines.forEach((l, i) => {
  const m = l.match(/^class\s+([A-Za-z0-9_]+)/);
  if (!m) return;
  if (names.has(m[1])) dups.push(m[1]);
  else names.set(m[1], i);
});
console.log('duplicate classes:', dups.join(',') || 'none');
