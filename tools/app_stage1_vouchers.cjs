// Stage 1: remove e-voucher and SMS reading from the app.
import { readFileSync, writeFileSync } from 'node:fs';

const p = 'lib/main.dart';
let t = readFileSync(p, 'utf8').replace(/\r\n/g, '\n');
const before = t;

// imports
t = t.replace("import 'voucher_page.dart';\n", '');
t = t.replace("import 'vouchers.dart';\n", '');

// the push + soon pair
const pushStart = t.indexOf('  /// Uploads vouchers the website has not seen.');
const pushEnd = t.indexOf('  /// Downloads the records this user may see');
if (pushStart < 0 || pushEnd < 0) {
  console.log('voucher push block not found', pushStart, pushEnd);
  process.exit(1);
}
t = t.slice(0, pushStart) + t.slice(pushEnd);

// syncNow
t = t.replace('    await pushNow();\n    await pushVouchers();\n    await pullNow();', '    await pushNow();\n    await pullNow();');

// state field + refresh/open helpers
t = t.replace('  int _pending = 0;\n  double _voucherToday = 0;\n', '  int _pending = 0;\n');
t = t.replace('    _refreshPending();\n    _refreshVoucherTotal();\n', '    _refreshPending();\n');

const refreshStart = t.indexOf("  /// Today's e-voucher total, shown in the drawer without opening the sheet.");
const refreshEnd = t.indexOf('  @override\n  void dispose() {');
if (refreshStart < 0 || refreshEnd < 0) {
  console.log('voucher helpers not found', refreshStart, refreshEnd);
  process.exit(1);
}
t = t.slice(0, refreshStart) + t.slice(refreshEnd);

// drawer arguments
t = t.replace("        voucherToday: _voucherToday,\n        onVoucher: () async {\n          Navigator.of(context).pop();\n          await _openVoucherPage();\n        },\n", '');

// drawer fields
t = t.replace("    required this.voucherToday,\n    required this.onVoucher,\n", '');
t = t.replace('  final double voucherToday;\n  final Future<void> Function() onVoucher;\n', '');

// the tile itself
const tileStart = t.indexOf('            // E-voucher lives here rather than as a tab');
const tileEnd = t.indexOf('            ListTile(\n              leading: const Icon(Icons.settings_outlined),');
if (tileStart < 0 || tileEnd < 0) {
  console.log('voucher tile not found', tileStart, tileEnd);
  process.exit(1);
}
t = t.slice(0, tileStart) + t.slice(tileEnd);

if (t === before) {
  console.log('no change');
  process.exit(1);
}
writeFileSync(p, t, 'utf8');
console.log('main.dart: vouchers removed');

// ---- db_schema: records only --------------------------------------------
{
  const q = 'lib/db_schema.dart';
  let s = readFileSync(q, 'utf8').replace(/\r\n/g, '\n');

  s = s.replace("  await _createVouchers(db);\n", '');
  s = s.replace(`  if (from < 5) {
    await _createVouchers(db);
  }
  if (from < 6) {
    // v6: vouchers can be uploaded to the website, so they need a sent flag.
    final cols = await db.rawQuery('pragma table_info(vouchers)');
    if (!cols.any((c) => c['name'] == 'synced')) {
      await db.execute(
        'alter table vouchers add column synced integer not null default 0',
      );
    }
  }
`, '');

  const fnStart = s.indexOf('Future<void> _createVouchers(Database db) async {');
  if (fnStart > 0) s = s.slice(0, fnStart).replace(/\s*$/, '\n');

  s = s.replace(
    `// Records and vouchers live in the same SQLite file, so the version and the
// migrations have to be shared: two openDatabase() calls with different versions
// on the same path would fight over upgrades.`,
    `// Records live in one SQLite file. The version and the migrations stay in one
// place so an upgrade has a single path.`,
  );

  writeFileSync(q, s, 'utf8');
  console.log('db_schema.dart: vouchers removed');
}

// ---- MainActivity: no SMS channel ---------------------------------------
{
  const q = 'android/app/src/main/kotlin/com/simmanager/app/MainActivity.kt';
  writeFileSync(
    q,
    `package com.simmanager.app

import io.flutter.embedding.android.FlutterActivity

/** The app reads no SMS and exposes no extra channels. */
class MainActivity : FlutterActivity()
`,
    'utf8',
  );
  console.log('MainActivity.kt: SMS channel removed');
}
