// The local database schema, in one place.
//
// Records live in one SQLite file; the version and the migrations stay together so
// an upgrade has a single path.
import 'package:sqflite/sqflite.dart';

/// Bump together with [migrateSchema] whenever a table changes.
const int kDatabaseVersion = 6;

Future<void> createSchema(Database db) async {
  await db.execute('''
    create table records(
      id integer primary key autoincrement,
      icc_id text not null unique,
      full_name text not null,
      primary_number text not null,
      secondary_number text not null,
      created_at text not null,
      sync_status text not null default 'pending',
      server_id text
    )
  ''');
}

Future<void> migrateSchema(Database db, int from) async {
  if (from < 4) {
    final cols = await db.rawQuery('pragma table_info(records)');
    if (!cols.any((c) => c['name'] == 'server_id')) {
      await db.execute('alter table records add column server_id text');
    }
  }
}
