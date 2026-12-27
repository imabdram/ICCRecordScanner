// The local database schema, in one place.
//
// Records live in one SQLite file; the version and the migrations stay together so
// an upgrade has a single path.
import 'package:sqflite/sqflite.dart';

// Bump together with [migrateSchema] whenever a table changes.
const int kDatabaseVersion = 7;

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
  // ---- Migration 4 -> 5 (or earlier) : add damaged columns ----
  if (from < 4) {
    // Add damaged_at and damaged_reason columns if they don't exist yet.
    final cols = await db.rawQuery('pragma table_info(records)');
    final hasDamagedAt = cols.any((c) => c['name'] == 'damaged_at');
    final hasDamagedReason = cols.any((c) => c['name'] == 'damaged_reason');

    if (!hasDamagedAt) {
      await db.execute('alter table records add column damaged_at text');
    }
    if (!hasDamagedReason) {
      await db.execute('alter table records add column damaged_reason text');
    }
  }

  // ---- Migration 5 -> 6 : recreate table, drop UNIQUE on icc_id ----
  if (from < 5) {
    // Recreate the table without the UNIQUE constraint on icc_id.
    // SQLite cannot DROP CONSTRAINT, so we recreate the table.
    await _recreateRecordsTable(db);
  }

  // ---- Migration 6 -> 7 : ensure partial unique index on server_id ----
  if (from < 6) {
    // Ensure the partial unique index exists after the table has been
    // recreated (e.g. from an older schema that didn't have it).
    await _ensureServerIdIndex(db);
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

Future<void> _ensureServerIdIndex(Database db) async {
  // List existing indexes to avoid errors if the index is already present.
  final indexes = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='index' AND table_name='records'");
  final names = List<String>.from(indexes.map((x) => x['name']));
  if (!names.contains('idx_records_server_id')) {
    // Create the partial unique index: unique when server_id IS NOT NULL.
    await db.execute('''
      CREATE UNIQUE INDEX idx_records_server_id ON records(server_id)
      WHERE server_id IS NOT NULL
    ''');
  }
}