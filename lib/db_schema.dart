// The local database schema, in one place.
//
// Records live in one SQLite file; the version and the migrations stay together so
// an upgrade has a single path.
import 'package:sqflite/sqflite.dart';

// Bump together with [migrateSchema] whenever a table changes.
const int kDatabaseVersion = 6;

Future<void> createSchema(Database db) async {
  await db.execute('''
    create table records(
      id integer primary key autoincrement,
      icc_id text not null,
      full_name text not null,
      primary_number text not null,
      secondary_number text not null,
      created_at text not null,
      sync_status text not null default 'pending',
      server_id text,
      damaged_at text,
      damaged_reason text
    )
  ''');
}

Future<void> migrateSchema(Database db, int from) async {
  if (from < 5) {
    // Migration 4->5: add damaged_at and damaged_reason columns,
    // recreate table to remove UNIQUE on icc_id, add index on server_id
    final cols = await db.rawQuery('pragma table_info(records)');
    final hasDamagedAt = cols.any((c) => c['name'] == 'damaged_at');
    final hasDamagedReason = cols.any((c) => c['name'] == 'damaged_reason');
    final hasServerId = cols.any((c) => c['name'] == 'server_id');

    if (!hasDamagedAt) {
      await db.execute('alter table records add column damaged_at text');
    }
    if (!hasDamagedReason) {
      await db.execute('alter table records add column damaged_reason text');
    }

    // If the table was created before this migration (has UNIQUE on icc_id),
    // recreate the table to drop the constraint and add proper indexes.
    // SQLite cannot DROP CONSTRAINT, so we recreate.
    if (!hasServerId) {
      await db.execute('alter table records add column server_id text');
    }

    // Recreate table only if it still has the old schema (icc_id not null unique)
    // We check by trying to see if there's a unique constraint issue.
    // We'll do this migration unconditionally for from < 5.
    await _recreateRecordsTable(db);
  }
}

Future<void> _recreateRecordsTable(Database db) async {
  // Create new table without UNIQUE on icc_id
  await db.execute('''
    create table records_new(
      id integer primary key autoincrement,
      icc_id text not null,
      full_name text not null,
      primary_number text not null,
      secondary_number text not null,
      created_at text not null,
      sync_status text not null default 'pending',
      server_id text,
      damaged_at text,
      damaged_reason text
    )
  ''');

  // Copy existing rows (they'll have null damaged_at/damaged_reason if old schema)
  await db.execute('''
    insert into records_new
    select * from records
  ''');

  // Drop old table and rename
  await db.execute('drop table records');
  await db.execute('alter table records_new rename to records');

  // Create index on icc_id (non-unique)
  await db.execute('create index idx_records_icc_id on records(icc_id)');

  // Create unique index on server_id where not null
  await db.execute('''
    create unique index idx_records_server_id on records(server_id)
    where server_id is not null
  ''');
}