// =============================================================================
// SIM Registry
//
// Offline-first SIM recorder. Records are written to SQLite immediately and
// uploaded to Supabase when the phone has a connection.
//
// DESIGN NOTES
//   * There is a login, but only once per phone: the session is stored by
//     supabase_flutter and refreshed automatically. Offline, the app opens
//     straight to the scanner.
//   * Push-only sync. The phone never deletes a server record; it only
//     uploads what it recorded and marks it synced.
//   * A record that the server already has (duplicate ICCID) is marked
//     `duplicate` locally instead of retrying forever.
//
// File layout:
//   config      -> constants, validators
//   data        -> Record model, SQLite, sync
//   auth        -> login + profile gate
//   shell       -> tabs, drawer
//   scanner     -> camera + new record form
//   records     -> timeline, search, detail/edit
//   settings    -> profile, password, sync, sign out
// =============================================================================

import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:excel/excel.dart' as xls;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_lock.dart';
import 'update_service.dart';
import 'db_schema.dart';

// =============================================================================
// config
// =============================================================================

class AppConfig {
  // Public by design. Security is Row Level Security in Postgres, never this key.
  static const supabaseUrl = 'https://emyycswvbdwiqgzsdxsg.supabase.co';
  static const supabaseKey = 'sb_publishable_VX9t2k0xjWAJDsvJgRrLXQ_K6HawBvY';

  /// Supabase Auth is email-first; usernames map to a domain that never receives
  /// mail. Users only ever type their username.
  static const usernameDomain = 'sim.local';

  // Amtel red, refined for small screens: deep enough for white text,
  // with quiet warm neutrals so data stays the hero.
  static const brandRed = Color(0xFFB30009);
  static const brandDark = Color(0xFF7C0006);
  static const brandSoft = Color(0xFFFDEBED);
  static const ink = Color(0xFF1C1418);
  static const ink2 = Color(0xFF3D3137);
  static const muted = Color(0xFF655A60);
  static const rail = Color(0xFFE0D5D2);
  static const line = Color(0xFFE8DDDA);
  static const pageBg = Color(0xFFFAF7F5);

  static const okGreen = Color(0xFF0B7A4B);
  static const warnAmber = Color(0xFFB45309);
  static const badRed = Color(0xFFB00010);
  static const blueAccent = Color(0xFF155EEF);
  static const tealAccent = Color(0xFF0F766E);
  static const violetAccent = Color(0xFF6D28D9);

  static String emailFor(String username) =>
      '${username.trim().toLowerCase()}@$usernameDomain';
}

/// One Material 3 theme for every screen: crisp white cards on a warm paper
/// background, a quiet red accent, consistent 12–16px radii and readable form
/// controls. The app deliberately uses the native Android typeface.
class AppTheme {
  static ThemeData get light {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppConfig.brandRed,
      brightness: Brightness.light,
    ).copyWith(
      primary: AppConfig.brandRed,
      onPrimary: Colors.white,
      primaryContainer: AppConfig.brandSoft,
      onPrimaryContainer: AppConfig.brandDark,
      secondary: AppConfig.tealAccent,
      onSecondary: Colors.white,
      tertiary: AppConfig.violetAccent,
      onTertiary: Colors.white,
      surface: Colors.white,
      onSurface: AppConfig.ink,
      onSurfaceVariant: AppConfig.ink2,
      error: AppConfig.badRed,
      onError: Colors.white,
      outline: AppConfig.line,
      outlineVariant: Color(0xFFF1E9E6),
      surfaceContainerLowest: Colors.white,
      surfaceContainerLow: Color(0xFFFFFCFB),
      surfaceContainer: AppConfig.pageBg,
      surfaceContainerHigh: Color(0xFFF6EFED),
    );

    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppConfig.pageBg,
      visualDensity: VisualDensity.adaptivePlatformDensity,
    );

    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: const BorderSide(color: AppConfig.line),
    );
    const labelStyle = TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppConfig.ink2);
    final buttonShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));

    return base.copyWith(
      textTheme: base.textTheme.apply(bodyColor: AppConfig.ink, displayColor: AppConfig.ink).copyWith(
        titleLarge: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: AppConfig.ink, letterSpacing: -0.4),
        titleMedium: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: AppConfig.ink, letterSpacing: -0.15),
        titleSmall: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: AppConfig.ink),
        bodyLarge: const TextStyle(fontSize: 15, color: AppConfig.ink, height: 1.35),
        bodyMedium: const TextStyle(fontSize: 14, color: AppConfig.ink, height: 1.35),
        bodySmall: const TextStyle(fontSize: 12.5, color: AppConfig.muted, height: 1.35),
        labelLarge: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
      appBarTheme: const AppBarThemeData(
        backgroundColor: Colors.white,
        foregroundColor: AppConfig.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppConfig.ink, letterSpacing: -0.2),
        iconTheme: IconThemeData(color: AppConfig.ink, size: 22),
        actionsIconTheme: IconThemeData(color: AppConfig.ink2, size: 22),
        shape: Border(bottom: BorderSide(color: Color(0xFFF0E6E3))),
      ),
      cardTheme: CardThemeData(
        color: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: AppConfig.line)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppConfig.brandRed,
          foregroundColor: Colors.white,
          disabledBackgroundColor: const Color(0xFFE9DADB),
          disabledForegroundColor: Colors.white70,
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: 18),
          elevation: 0,
          shape: buttonShape,
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppConfig.ink2,
          minimumSize: const Size(64, 46),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          side: const BorderSide(color: Color(0xFFCFC1BD)),
          shape: buttonShape,
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppConfig.brandRed,
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.disabled) ? AppConfig.muted.withValues(alpha: .5) : AppConfig.ink2),
        ),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        hintStyle: const TextStyle(fontSize: 14, color: AppConfig.muted),
        labelStyle: labelStyle,
        floatingLabelStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppConfig.brandRed),
        prefixIconColor: AppConfig.muted,
        suffixIconColor: AppConfig.muted,
        border: border,
        enabledBorder: border,
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: const BorderSide(color: AppConfig.brandRed, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: const BorderSide(color: AppConfig.badRed),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: const BorderSide(color: AppConfig.badRed, width: 1.6),
        ),
        errorStyle: const TextStyle(fontSize: 12, color: AppConfig.badRed),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        titleTextStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppConfig.ink),
        contentTextStyle: const TextStyle(fontSize: 14, color: AppConfig.ink2, height: 1.4),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 68,
        indicatorColor: AppConfig.brandSoft,
        indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
              fontSize: 11.5,
              fontWeight: states.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
              color: states.contains(WidgetState.selected) ? AppConfig.brandRed : AppConfig.muted,
            )),
        iconTheme: WidgetStateProperty.resolveWith((states) => IconThemeData(
              size: 23,
              color: states.contains(WidgetState.selected) ? AppConfig.brandRed : AppConfig.muted,
            )),
      ),
      drawerTheme: const DrawerThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.horizontal(right: Radius.circular(24))),
      ),
      listTileTheme: const ListTileThemeData(
        iconColor: AppConfig.brandRed,
        textColor: AppConfig.ink,
        titleTextStyle: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppConfig.ink),
        subtitleTextStyle: TextStyle(fontSize: 12, color: AppConfig.muted),
        contentPadding: EdgeInsets.symmetric(horizontal: 20),
        minLeadingWidth: 24,
        horizontalTitleGap: 14,
      ),
      dividerTheme: const DividerThemeData(color: AppConfig.line, thickness: 1, space: 1),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? AppConfig.brandRed : null),
        checkColor: WidgetStateProperty.all(Colors.white),
        side: const BorderSide(color: Color(0xFFB9ADA9), width: 1.3),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppConfig.ink,
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13.5),
        actionTextColor: const Color(0xFFFFB3B8),
        elevation: 2,
        insetPadding: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }
}
class Validators {
  /// 89 + 18 digits = 20 digits. The last digit must also pass Luhn.
  static final iccidRe = RegExp(r'^89[0-9]{18}$');
  /// 071 followed by 7 digits (10 total), e.g. 0716736063.
  static final primaryRe = RegExp(r'^071[0-9]{7}$');
  /// 10 digits starting 090, 061 or 063, e.g. 0905736063.
  static final secondaryRe = RegExp(r'^(090[0-9]{7}|061[0-9]{7}|063[0-9]{7})$');

  static String digits(String v) => v.replaceAll(RegExp(r'[^0-9]'), '');

  /// The digit that completes a Luhn-valid number for this 19-digit payload.
  static int luhnDigit(String payload) {
    var sum = 0;
    var double = true;
    for (var i = payload.length - 1; i >= 0; i -= 1) {
      var digit = int.parse(payload[i]);
      if (double) {
        digit *= 2;
        if (digit > 9) digit -= 9;
      }
      sum += digit;
      double = !double;
    }
    return (10 - (sum % 10)) % 10;
  }

  /// A 20-digit ICCID is valid only when its last digit is the Luhn digit.
  static bool luhnValid(String value) {
    if (value.length != 20) return false;
    return luhnDigit(value.substring(0, 19)) == int.parse(value[19]);
  }

  static String? iccid(String raw) {
    final v = digits(raw);
    if (v.isEmpty) return 'Enter the ICCID';
    if (!iccidRe.hasMatch(v)) {
      if (!v.startsWith('89')) return 'ICCID must start with 89';
      return 'ICCID must be 20 digits';
    }
    if (!luhnValid(v)) return 'ICCID check digit is invalid';
    return null;
  }

  static String? primary(String raw) {
    final v = digits(raw);
    if (!primaryRe.hasMatch(v)) {
      return 'Primary must be 071 followed by 7 digits (e.g. 0716736063)';
    }
    return null;
  }

  static String? secondary(String raw) {
    final v = digits(raw);
    if (!secondaryRe.hasMatch(v)) {
      return 'Backup must be 10 digits starting 090, 061 or 063';
    }
    return null;
  }
}

/// The only reasons a rep may give when returning a card.
const returnReasons = ['Damaged', 'Normal return', 'Other'];

/// Null when the reason (and the explanation for Other) is usable.
String? returnReasonProblem(String? reason, String? note) {
  final r = (reason ?? '').trim();
  if (!returnReasons.contains(r)) {
    return 'Choose Damaged, Normal return, or Other';
  }
  if (r == 'Other' && (note ?? '').trim().isEmpty) {
    return 'Explain the return when you choose Other';
  }
  return null;
}

// =============================================================================
// data: record + sqlite
// =============================================================================

enum SyncState { pending, synced, duplicate, failed }

SyncState syncStateFrom(String? raw) => switch (raw) {
      'synced' => SyncState.synced,
      'duplicate' => SyncState.duplicate,
      'failed' => SyncState.failed,
      _ => SyncState.pending,
    };

class ScanRecord {
  final int? id;
  final String iccid;
  final String fullName;
  final String primary;
  final String secondary;
  final DateTime createdAt;

  /// False when the stored timestamp was missing or malformed. Such a record
  /// is locked rather than being treated as freshly created.
  final bool createdAtKnown;
  final SyncState state;
  final String? serverId;

  const ScanRecord({
    this.id,
    required this.iccid,
    required this.fullName,
    required this.primary,
    required this.secondary,
    required this.createdAt,
    this.createdAtKnown = true,
    this.state = SyncState.pending,
    this.serverId,
  });

  ScanRecord copyWith({
    int? id,
    String? iccid,
    String? fullName,
    String? primary,
    String? secondary,
    DateTime? createdAt,
    bool? createdAtKnown,
    SyncState? state,
    String? serverId,
  }) =>
      ScanRecord(
        id: id ?? this.id,
        iccid: iccid ?? this.iccid,
        fullName: fullName ?? this.fullName,
        primary: primary ?? this.primary,
        secondary: secondary ?? this.secondary,
        createdAt: createdAt ?? this.createdAt,
        createdAtKnown: createdAtKnown ?? this.createdAtKnown,
        state: state ?? this.state,
        serverId: serverId ?? this.serverId,
      );

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'icc_id': iccid,
        'full_name': fullName,
        'primary_number': primary,
        'secondary_number': secondary,
        'created_at': createdAt.toIso8601String(),
        'sync_status': state.name,
        'server_id': serverId,
      };

  factory ScanRecord.fromMap(Map<String, Object?> m) {
    final createdAt = parseStoredDate(m['created_at']);
    return ScanRecord(
      id: m['id'] as int?,
      iccid: (m['icc_id'] ?? '') as String,
      fullName: (m['full_name'] ?? '') as String,
      primary: (m['primary_number'] ?? '') as String,
      secondary: (m['secondary_number'] ?? '') as String,
      // An unreadable timestamp must not make an old record look new.
      createdAt:
          createdAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      createdAtKnown: createdAt != null,
      state: syncStateFrom(m['sync_status'] as String?),
      serverId: m['server_id'] as String?,
    );
  }
}

/// Parses a stored timestamp, or returns null when it is missing or malformed.
///
/// Server rows carry a `Z`/offset and parse as UTC. Rows written by this phone
/// are naive local time, so they parse as local. Comparisons convert both to
/// UTC; an unknown timestamp is handled as locked by the edit rules.
DateTime? parseStoredDate(Object? raw) {
  if (raw is! String) return null;
  final text = raw.trim();
  if (text.isEmpty) return null;
  return DateTime.tryParse(text);
}

/// ICCID and customer details may only be edited for this long after saving.
const recordEditWindow = Duration(hours: 24);

const recordLockedMessage =
    'ICCID and customer details are locked 24 hours after this record was saved.';

/// Why this record can no longer be edited, or null while the window is open.
///
/// Both timestamps are normalised to UTC first. A missing/malformed timestamp
/// or one in the future is locked (fail closed).
String? recordEditBlockedReason(ScanRecord record, {DateTime? now}) {
  if (!record.createdAtKnown) return recordLockedMessage;
  final current = (now ?? DateTime.now()).toUtc();
  final created = record.createdAt.toUtc();
  final elapsed = current.difference(created);
  if (elapsed.isNegative) return recordLockedMessage;
  if (elapsed >= recordEditWindow) return recordLockedMessage;
  return null;
}

bool canEditRecord(ScanRecord record, {DateTime? now}) =>
    recordEditBlockedReason(record, now: now) == null;

/// The existing 24-hour delete-request rule, kept separate from editing.
bool canRequestDelete(ScanRecord record, {DateTime? now}) {
  if (record.serverId == null) return false;
  return (now ?? DateTime.now()).difference(record.createdAt) <
      recordEditWindow;
}

enum RecordSaveStatus { saved, locked, serverRejected, localRejected }

typedef RecordSaveResult = ({RecordSaveStatus status, Object? error});

/// Customer fields and ICCID may be edited during the 24-hour correction window.
Map<String, Object?> serverFieldsFor(ScanRecord original, ScanRecord edited) =>
    {
      'customer_name': edited.fullName,
      'primary_number': edited.primary,
      'secondary_number': edited.secondary,
      if (edited.iccid != original.iccid) 'iccid': edited.iccid,
    };

/// Saves an edit without letting SQLite and Supabase diverge.
///
/// A synced row is written to the server first. If that update is rejected,
/// the local row (and especially its ICCID) is left untouched. If the local
/// write fails after a successful server write, the server is put back.
Future<RecordSaveResult> saveRecordEdit({
  required ScanRecord original,
  required ScanRecord edited,
  required Future<void> Function(ScanRecord) writeLocal,
  required Future<void> Function(Map<String, Object?> fields) writeServer,
  DateTime? now,
}) async {
  final blocked = recordEditBlockedReason(original, now: now);
  if (blocked != null) {
    return (status: RecordSaveStatus.locked, error: blocked);
  }

  final synced =
      original.state == SyncState.synced && original.serverId != null;
  if (synced) {
    try {
      await writeServer(serverFieldsFor(original, edited));
    } catch (error) {
      return (status: RecordSaveStatus.serverRejected, error: error);
    }
  }

  try {
    await writeLocal(edited);
  } catch (error) {
    if (synced) {
      // Best effort: do not leave the office with values this phone rejected.
      try {
        await writeServer(serverFieldsFor(edited, original));
      } catch (_) {}
    }
    return (status: RecordSaveStatus.localRejected, error: error);
  }
  return (status: RecordSaveStatus.saved, error: null);
}

/// What to do with a row that came down from the server.
enum MergeOutcome {
  /// Never seen on this phone: store it.
  insert,

  /// Present and already synced: the server's values win, so an office
  /// correction reaches the phone.
  adoptRemote,

  /// Present but with unsent local changes: keep them, just link the server id.
  linkOnly,
}

MergeOutcome decideMerge({
  required bool existsLocally,
  required SyncState localState,
}) {
  if (!existsLocally) return MergeOutcome.insert;
  return localState == SyncState.synced
      ? MergeOutcome.adoptRemote
      : MergeOutcome.linkOnly;
}

class RecordStore {
  RecordStore._();
  static final RecordStore instance = RecordStore._();

  Database? _db;

  Future<Database> get db async {
    if (_db != null) return _db!;
    final dir = await getDatabasesPath();
// Shared schema with the record store (db_schema.dart): one file, one
    // version, so the two cannot fight over upgrades.
    _db = await openDatabase(
      p.join(dir, 'icc_records.db'),
      version: kDatabaseVersion,
      onCreate: (db, _) => createSchema(db),
      onUpgrade: (db, from, _) => migrateSchema(db, from),
    );
    return _db!;
  }

  Future<List<ScanRecord>> all() async {
    final rows = await (await db).query('records', orderBy: 'created_at desc');
    return rows.map(ScanRecord.fromMap).toList();
  }

  Future<ScanRecord?> byIccid(String iccid) async {
    final rows = await (await db)
        .query('records', where: 'icc_id = ?', whereArgs: [iccid], limit: 1);
    return rows.isEmpty ? null : ScanRecord.fromMap(rows.first);
  }

  Future<ScanRecord?> byId(int id) async {
    final rows =
        await (await db).query('records', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : ScanRecord.fromMap(rows.first);
  }

  Future<List<ScanRecord>> pending() async {
    final rows = await (await db).query('records',
        where: "sync_status in ('pending','failed')", orderBy: 'created_at asc');
    return rows.map(ScanRecord.fromMap).toList();
  }

  Future<int> pendingCount() async {
    final r = await (await db).rawQuery(
      "select count(*) as n from records where sync_status in ('pending','failed')",
    );
    return (r.first['n'] as int?) ?? 0;
  }

  Future<int> insert(ScanRecord rec) async =>
      (await db).insert('records', rec.toMap());

  Future<void> update(ScanRecord rec) async {
    await (await db)
        .update('records', rec.toMap(), where: 'id = ?', whereArgs: [rec.id]);
  }

  Future<void> delete(int id) async {
    await (await db).delete('records', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> mark(int id,
      {required SyncState state, String? serverId}) async {
    await (await db).update(
      'records',
      {
        'sync_status': state.name,
        if (serverId != null) 'server_id': serverId,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Merges a row that came from the server.
  ///
  /// - unknown locally      -> inserted as synced
  /// - known and synced     -> the server's values win (an office correction
  ///                           should reach the phone)
  /// - known but unsynced   -> the local edit is kept; only the server id is
  ///                           linked, so the pending upload still happens
  ///
  /// Nothing is ever deleted here: a record that exists on the phone stays.
  Future<void> upsertFromServer(ScanRecord remote) async {
    final existing = await byIccid(remote.iccid);
    final outcome = decideMerge(
      existsLocally: existing != null,
      localState: existing?.state ?? SyncState.pending,
    );

    switch (outcome) {
      case MergeOutcome.insert:
        await insert(remote.copyWith(state: SyncState.synced));
      case MergeOutcome.adoptRemote:
        await update(existing!.copyWith(
          fullName: remote.fullName,
          primary: remote.primary,
          secondary: remote.secondary,
          serverId: remote.serverId,
          state: SyncState.synced,
        ));
      case MergeOutcome.linkOnly:
        await update(existing!.copyWith(serverId: remote.serverId));
    }
  }
}

/// Push-only sync. Never pulls, never deletes remotely.
class SyncService {
  SyncService._();
  static final SyncService instance = SyncService._();

  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  bool _running = false;
  DateTime? lastRun;

  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
  }

  /// True when the device reports a network. Cheap check, never trusted alone:
  /// the upload itself is the real test.
  Future<bool> get online async {
    final result = await Connectivity().checkConnectivity();
    return result.any((r) => r != ConnectivityResult.none);
  }

  Future<void> pushNow() async {
    if (_running) return;
    _running = true;
    try {
      final client = Supabase.instance.client;
      if (client.auth.currentSession == null) return;
      if (!await online) return;

      for (final rec in await RecordStore.instance.pending()) {
        try {
          final row = await client
              .from('scans')
              .insert({
                'iccid': rec.iccid,
                'customer_name': rec.fullName,
                'primary_number': rec.primary,
                'secondary_number': rec.secondary,
                'created_at': rec.createdAt.toUtc().toIso8601String(),
              })
              .select('id')
              .single();

          await RecordStore.instance.mark(rec.id!,
              state: SyncState.synced, serverId: row['id'] as String?);
        } on PostgrestException catch (e) {
          if (e.code == '23505') {
            // Someone already registered this SIM. Stop retrying.
            await RecordStore.instance.mark(rec.id!, state: SyncState.duplicate);
          } else {
            await RecordStore.instance.mark(rec.id!, state: SyncState.failed);
          }
        } catch (_) {
          // Network or anything else: keep it pending for the next attempt.
          await RecordStore.instance.mark(rec.id!, state: SyncState.failed);
        }
      }
    } finally {
      _running = false;
      lastRun = DateTime.now();
      _notify();
    }
  }

  /// Fire-and-forget after each save.
  void pushSoon() {
    unawaited(pushNow());
  }

  /// Downloads the records this user may see and merges them into SQLite.
  ///
  /// RLS decides the scope: a sales rep gets their own scans, a counter manager
  /// their outlet, a supervisor their zone. Returns how many rows were read.
  Future<int> pullNow({int limit = 500}) async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return 0;
    if (!await online) return 0;

    try {
      final rows = await client
          .from('v_scan_records')
          .select(
              'id,iccid,customer_name,primary_number,secondary_number,created_at,sales_rep_id')
          .order('created_at', ascending: false)
          .limit(limit);

      var count = 0;
      for (final raw in rows as List) {
        final row = Map<String, dynamic>.from(raw as Map);
        final iccid = (row['iccid'] ?? '') as String;
        if (iccid.isEmpty) continue;

        final createdAt = parseStoredDate(row['created_at']);
        final remote = ScanRecord(
          iccid: iccid,
          fullName: (row['customer_name'] ?? '') as String,
          primary: (row['primary_number'] ?? '') as String,
          secondary: (row['secondary_number'] ?? '') as String,
          createdAt:
              createdAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
          createdAtKnown: createdAt != null,
          state: SyncState.synced,
          serverId: row['id'] as String?,
        );
        await RecordStore.instance.upsertFromServer(remote);
        count += 1;
      }
      lastRun = DateTime.now();
      _notify();
      return count;
    } on PostgrestException {
      return 0;
    } catch (_) {
      // Offline or a transient failure: keep what is on the phone.
      return 0;
    }
  }

  /// Push then pull: used by pull-to-refresh and the drawer's "Sync now".
  Future<void> syncNow() async {
    await pushNow();
    await pullNow();
  }
}

// =============================================================================
// auth
// =============================================================================

class Profile {
  final String userId;
  final String username;
  final String fullName;
  final String role;
  final String? outletName;
  final String? regionName;
  final String? zoneName;
  final String? teamLeaderName;

  const Profile({
    required this.userId,
    required this.username,
    required this.fullName,
    required this.role,
    this.outletName,
    this.regionName,
    this.zoneName,
    this.teamLeaderName,
  });

  String get roleLabel => switch (role) {
        'admin' => 'Administrator',
        'supervisor' => 'Supervisor',
        'team_leader' => 'Counter Manager',
        _ => 'Sales Rep',
      };

  String get display => fullName.isEmpty ? username : fullName;

  /// Zone / Region / Outlet as one readable line.
  String get scope =>
      [zoneName, regionName, outletName].whereType<String>().join('  >  ');

  factory Profile.fromMap(Map<String, dynamic> m) => Profile(
        userId: m['user_id'] as String,
        username: (m['username'] ?? '') as String,
        fullName: (m['full_name'] ?? '') as String,
        role: (m['role'] ?? 'sales_rep') as String,
        outletName: m['outlet_name'] as String?,
        regionName: m['region_name'] as String?,
        zoneName: m['zone_name'] as String?,
        teamLeaderName: m['team_leader_name'] as String?,
      );
}

class AuthService {
  AuthService._();
  static final AuthService instance = AuthService._();

  SupabaseClient get client => Supabase.instance.client;

  Session? get session => client.auth.currentSession;

  Future<void> signIn(String username, String password) async {
    final email = AppConfig.emailFor(username);
    if (username.trim().isEmpty || password.isEmpty) {
      throw 'Enter your username and password';
    }
    final res = await client.auth.signInWithPassword(email: email, password: password);
    if (res.session == null) throw 'Could not sign in';
  }

  Future<Profile> profile() async {
    final rows = await client.from('v_my_profile').select();
    if ((rows as List).isEmpty) {
      throw 'No profile is linked to this account. Ask an administrator.';
    }
    return Profile.fromMap(Map<String, dynamic>.from(rows.first as Map));
  }

  Future<void> signOut() => client.auth.signOut();

  /// Changes the signed-in user's password after re-checking the current one.
  /// Re-authenticating makes the check real rather than a client-side formality.
  Future<void> changePassword(String currentPassword, String newPassword) async {
    final email = client.auth.currentUser?.email;
    if (email == null) throw 'You are not signed in';
    try {
      await client.auth.signInWithPassword(email: email, password: currentPassword);
    } on AuthException {
      throw 'Your current password is incorrect';
    }
    await client.auth.updateUser(UserAttributes(password: newPassword));
  }
}

// =============================================================================
// app root
// =============================================================================

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(
    url: AppConfig.supabaseUrl,
    publishableKey: AppConfig.supabaseKey,
  );
  await appLock.init();
  runApp(const IccScannerApp());
}

class IccScannerApp extends StatelessWidget {
  const IccScannerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SIM Registry',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: const _AuthGate(),
      builder: (context, child) => AppLockGate(child: child ?? const SizedBox.shrink()),
    );
  }
}

class _AuthGate extends StatefulWidget {
  const _AuthGate();
  @override
  State<_AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<_AuthGate> {
  Profile? _profile;
  String? _error;
  bool _loading = true;
  StreamSubscription<AuthState>? _authSub;

  @override
  void initState() {
    super.initState();
    _authSub = AuthService.instance.client.auth.onAuthStateChange.listen((state) {
      if (state.event == AuthChangeEvent.signedOut) {
        if (mounted) setState(() => _profile = null);
      }
    });
    _load();
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (AuthService.instance.session == null) {
        setState(() {
          _profile = null;
          _loading = false;
        });
        return;
      }
      final profile = await AuthService.instance.profile();
      setState(() {
        _profile = profile;
        _loading = false;
      });
      SyncService.instance.pushSoon();
    } catch (e) {
      setState(() {
        _error = e.toString();
        _profile = null;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_profile == null) {
      return LoginPage(
        initialError: _error,
        onSignedIn: _load,
      );
    }
    return AppShell(profile: _profile!, onProfileChanged: _load);
  }
}

// =============================================================================
// login
// =============================================================================

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, this.initialError, required this.onSignedIn});

  final String? initialError;
  final Future<void> Function() onSignedIn;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _error = widget.initialError;
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await AuthService.instance.signIn(_username.text, _password.text);
      await widget.onSignedIn();
    } catch (e) {
      setState(() => _error = _readable(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _readable(Object e) {
    final s = e.toString();
    if (s.contains('Invalid login credentials')) {
      return 'That username and password do not match.';
    }
    if (s.contains('SocketException') || s.contains('Failed host lookup')) {
      return 'No internet. Connect once to set up this phone.';
    }
    return s.replaceFirst('Exception: ', '');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppConfig.pageBg,
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFFCEBEC), AppConfig.pageBg, Colors.white],
            stops: [0, .42, 1],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(22, 34, 22, 28),
                children: [
                  Center(
                    child: Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [AppConfig.brandRed, AppConfig.brandDark],
                        ),
                        borderRadius: BorderRadius.circular(22),
                        boxShadow: const [
                          BoxShadow(color: Color(0x38B30009), blurRadius: 22, offset: Offset(0, 10)),
                        ],
                      ),
                      child: const Icon(Icons.sim_card_outlined, color: Colors.white, size: 34),
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Center(
                    child: Text('SIM Registry',
                        style: TextStyle(fontSize: 25, fontWeight: FontWeight.w700, letterSpacing: -.4)),
                  ),
                  const SizedBox(height: 6),
                  const Center(
                    child: Text('Scan cards. Keep every customer record in one place.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppConfig.muted, fontSize: 13.5, height: 1.35)),
                  ),
                  const SizedBox(height: 26),
                  Container(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 22),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: AppConfig.line),
                      boxShadow: const [
                        BoxShadow(color: Color(0x1C6B0A10), blurRadius: 30, offset: Offset(0, 14)),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text('Sign in',
                            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: -.15)),
                        const SizedBox(height: 4),
                        const Text('Use the username your counter manager gave you.',
                            style: TextStyle(fontSize: 12.5, color: AppConfig.muted)),
                        const SizedBox(height: 18),
                        if (_error != null) ...[
                          _Banner(text: _error!, tone: _BannerTone.error),
                          const SizedBox(height: 14),
                        ],
                        const _FieldLabel('Username'),
                        TextField(
                          controller: _username,
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.next,
                          decoration: _inputDecoration('your.username', icon: Icons.person_outline),
                        ),
                        const SizedBox(height: 14),
                        const _FieldLabel('Password'),
                        TextField(
                          controller: _password,
                          obscureText: true,
                          onSubmitted: (_) => _submit(),
                          decoration: _inputDecoration('Your password', icon: Icons.lock_outline),
                        ),
                        const SizedBox(height: 20),
                        Container(
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [Color(0xFFBE0A16), AppConfig.brandRed, AppConfig.brandDark],
                            ),
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: const [
                              BoxShadow(color: Color(0x36B30009), blurRadius: 16, offset: Offset(0, 7)),
                            ],
                          ),
                          child: SizedBox(
                            height: 52,
                            child: FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.transparent,
                                foregroundColor: Colors.white,
                                disabledBackgroundColor: Colors.transparent,
                                disabledForegroundColor: Colors.white70,
                                shadowColor: Colors.transparent,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                              ),
                              onPressed: _busy ? null : _submit,
                              child: _busy
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                    )
                                  : const Text('Sign in',
                                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.lock_outline, size: 14, color: AppConfig.muted),
                            SizedBox(width: 6),
                            Flexible(
                              child: Text('Accounts are created by your counter manager.',
                                  style: TextStyle(color: AppConfig.muted, fontSize: 12)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  const Center(
                    child: Text('Amtel · Bari Region',
                        style: TextStyle(fontSize: 11.5, color: AppConfig.muted)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(String hint, {IconData? icon}) => InputDecoration(
        hintText: hint,
        prefixIcon: icon == null ? null : Icon(icon, size: 20),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: const BorderSide(color: AppConfig.line),
        ),
      );
}
class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6, left: 2),
        child: Text(text,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppConfig.ink2)),
      );
}

enum _BannerTone { error, ok, warn }

class _Banner extends StatelessWidget {
  const _Banner({required this.text, this.tone = _BannerTone.warn});
  final String text;
  final _BannerTone tone;

  @override
  Widget build(BuildContext context) {
    final (bg, fg, icon) = switch (tone) {
      _BannerTone.error => (
          const Color(0xFFFDECEE),
          const Color(0xFFB3261E),
          Icons.error_outline
        ),
      _BannerTone.ok => (
          const Color(0xFFE9F7EE),
          const Color(0xFF1E7A3C),
          Icons.check_circle_outline
        ),
      _BannerTone.warn => (
          const Color(0xFFFFF7E6),
          const Color(0xFF9A6A00),
          Icons.info_outline
        ),
    };
    return Container(
      padding: const EdgeInsets.all(12),
      decoration:
          BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        Icon(icon, size: 18, color: fg),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: TextStyle(color: fg, fontSize: 13)),
        ),
      ]),
    );
  }
}

// =============================================================================
// sharing
// =============================================================================

/// The text pasted into WhatsApp when sharing a record.
///
/// Four lines, no labels — the receiving side is a person reading a chat, and
/// "ICCID:" prefixes only add noise:
///
///   89252637900011195321
///   Cisman Cabdulaahi Abubaka
///   0716736063
///   0905736063
String buildShareText(ScanRecord record) => [
      record.iccid,
      record.fullName,
      record.primary,
      record.secondary,
    ].join('\n');

// =============================================================================
// shell
// =============================================================================

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.profile, required this.onProfileChanged});
  final Profile profile;
  final Future<void> Function() onProfileChanged;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  int _index = 0;
  int _pending = 0;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  StreamSubscription<void>? _syncSub;
  StreamSubscription<List<ConnectivityResult>>? _netSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncSub = SyncService.instance.changes.listen((_) => _refreshPending());
    _netSub = Connectivity().onConnectivityChanged.listen((results) {
      if (results.any((r) => r != ConnectivityResult.none)) {
        SyncService.instance.pushSoon();
      }
    });
    _refreshPending();
    SyncService.instance.pushSoon();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _syncSub?.cancel();
    _netSub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) SyncService.instance.pushSoon();
  }

  Future<void> _refreshPending() async {
    final n = await RecordStore.instance.pendingCount();
    if (mounted && n != _pending) setState(() => _pending = n);
  }

  Future<void> _signOut() async {
    await AuthService.instance.signOut();
    if (mounted) await widget.onProfileChanged();
  }

  @override
  Widget build(BuildContext context) {
    // Captured before any await: using context afterwards across an async gap
    // is what the linter (correctly) warns about.
    final messenger = ScaffoldMessenger.of(context);
    return Scaffold(
      key: _scaffoldKey,
      drawer: _AppDrawer(
        profile: widget.profile,
        pending: _pending,
        onSync: () async {
          await SyncService.instance.syncNow();
          await _refreshPending();
          if (mounted) {
            messenger.showSnackBar(
              const SnackBar(content: Text('Sync finished')),
            );
          }
        },
        onSettings: () async {
          Navigator.of(context).pop();
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => SettingsPage(profile: widget.profile)),
          );
          await _refreshPending();
        },
        onScan: () {
          Navigator.of(context).pop();
          setState(() => _index = 0);
        },
        onMe: () {
          Navigator.of(context).pop();
          setState(() => _index = 2);
        },
        onRecords: () {
          Navigator.of(context).pop();
          setState(() => _index = 1);
        },
        onSignOut: _signOut,
      ),
      body: _index == 0
          ? ScannerTab(
              profile: widget.profile,
              onMenu: () => _scaffoldKey.currentState?.openDrawer(),
              onSaved: _refreshPending,
              onShowRecords: () => setState(() => _index = 1),
            )
          : _index == 2
              ? MeTab(
                  profile: widget.profile,
                  onMenu: () => _scaffoldKey.currentState?.openDrawer(),
                )
              : RecordsTab(
              profile: widget.profile,
              onMenu: () => _scaffoldKey.currentState?.openDrawer(),
              pending: _pending,
            ),
      bottomNavigationBar: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: AppConfig.line)),
        ),
        child: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) {
          setState(() => _index = i);
          _refreshPending();
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.qr_code_scanner_outlined),
            selectedIcon: Icon(Icons.qr_code_scanner),
            label: 'Scan',
          ),
          NavigationDestination(
            icon: Icon(Icons.format_list_bulleted_outlined),
            selectedIcon: Icon(Icons.format_list_bulleted),
            label: 'Records',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline),
            selectedIcon: Icon(Icons.person),
            label: 'Me',
          ),
        ],
        ),
      ),
    );
  }
}

class _AppDrawer extends StatelessWidget {
  const _AppDrawer({
    required this.profile,
    required this.pending,
    required this.onSync,
    required this.onSettings,
    required this.onScan,
    required this.onRecords,
    required this.onMe,
    required this.onSignOut,
  });

  final Profile profile;
  final int pending;
  final Future<void> Function() onSync;
  final Future<void> Function() onSettings;
  final VoidCallback onScan;
  final VoidCallback onRecords;
  final VoidCallback onMe;
  final Future<void> Function() onSignOut;

  @override
  Widget build(BuildContext context) {
    final initials = profile.display
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(2)
        .map((w) => w[0].toUpperCase())
        .join();

    Widget row(String k, String? v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 86,
                child: Text(k,
                    style:
                        const TextStyle(fontSize: 11, color: AppConfig.muted)),
              ),
              Expanded(
                child: Text(
                  (v == null || v.isEmpty) ? '-' : v,
                  style: const TextStyle(fontSize: 13, color: AppConfig.ink),
                ),
              ),
            ],
          ),
        );

    return Drawer(
      backgroundColor: Colors.white,
      child: SafeArea(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFFC21A26), AppConfig.brandRed, AppConfig.brandDark],
                  ),
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: const [
                    BoxShadow(color: Color(0x30B30009), blurRadius: 20, offset: Offset(0, 9)),
                  ],
                ),
                child: Row(children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: Colors.white.withValues(alpha: .16),
                    child: Text(initials,
                        style: const TextStyle(
                            color: Colors.white, fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(profile.display,
                            style: const TextStyle(
                                fontSize: 17, fontWeight: FontWeight.w700, color: Colors.white)),
                        const SizedBox(height: 3),
                        Text('${profile.roleLabel} · ${profile.username}',
                            style: const TextStyle(
                                fontSize: 11.5, color: Color(0xFFF7CCD0))),
                      ],
                    ),
                  ),
                ]),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFCFB),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppConfig.line),
                ),
                child: Column(children: [
                  row('Zone', profile.zoneName),
                  row('Region', profile.regionName),
                  row('Outlet', profile.outletName),
                  row('Counter Manager', profile.teamLeaderName),
                ]),
              ),
            ),
            const Divider(height: 24),
            ListTile(
              leading: const Icon(Icons.qr_code_scanner_outlined),
              title: const Text('Scan'),
              onTap: onScan,
            ),
            ListTile(
              leading: const Icon(Icons.format_list_bulleted),
              title: const Text('Records'),
              onTap: onRecords,
            ),
            ListTile(
              leading: const Icon(Icons.person_outline),
              title: const Text('Me'),
              onTap: onMe,
            ),
            ListTile(
              leading: const Icon(Icons.settings_outlined),
              title: const Text('Settings'),
              onTap: onSettings,
            ),
            const Divider(height: 24),
            ListTile(
              leading: const Icon(Icons.sync),
              title: const Text('Sync now'),
              trailing: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFF7F1EF),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text('$pending pending',
                    style: const TextStyle(
                        fontSize: 11, color: AppConfig.muted)),
              ),
              onTap: onSync,
            ),
            ListTile(
              leading: const Icon(Icons.logout),
              title: const Text('Sign out'),
              onTap: onSignOut,
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// scanner tab
// =============================================================================

/// Counts shown on the scanner: what this rep holds, what is left, and what he
/// scanned that belongs to someone else.
class StockSummary {
  const StockSummary({
    required this.assigned,
    required this.registered,
    required this.remaining,
    required this.damaged,
    required this.returned,
    this.lastIssue,
    required this.notMine,
    this.scope = 'Your cards',
  });

  final int assigned;
  final int registered;
  final int remaining;
  final int damaged;
  final int returned;
  final int? lastIssue;
  final int notMine;

  /// 'Your cards', 'Your outlet', 'Your region' or 'Across your scope'.
  final String scope;

  /// What he physically holds: unscanned plus scanned-but-his.
  int get inHand => remaining + registered;

  static const empty = StockSummary(
    assigned: 0,
    registered: 0,
    remaining: 0,
    damaged: 0,
    returned: 0,
    lastIssue: null,
    notMine: 0,
  );
}

class StockService {
  StockService._();
  static final StockService instance = StockService._();

  /// Cards that are mine but were scanned by someone else.
  Future<List<Map<String, dynamic>>> scannedByOthers() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return const [];
    try {
      final result = await client.rpc('my_scanned_by_others');
      if (result is List) {
        return result
            .map((row) => (row as Map).cast<String, dynamic>())
            .toList(growable: false);
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// Issue identifiers to a rep. Returns how many moved.
  Future<int> issueStockBy(String repId, List<String> identifiers) async {
    final client = Supabase.instance.client;
    final result = await client.rpc('issue_stock_by_identifier', params: {
      'p_to_user': repId,
      'p_identifiers': identifiers,
      'p_reason': null,
    });
    final map = (result as Map?)?.cast<String, dynamic>() ?? {};
    return (map['issued'] as num?)?.toInt() ?? 0;
  }

  /// Add cards that were never in inventory to my outlet stock.
  Future<Map<String, dynamic>> leaderAddToStock(List<String> ids) async {
    final client = Supabase.instance.client;
    final result = await client.rpc('leader_add_to_stock', params: {
      'p_identifiers': ids,
    });
    return (result as Map?)?.cast<String, dynamic>() ?? {};
  }

  /// The cards of the most recent assignment.
  Future<List<Map<String, dynamic>>> lastIssueCards() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return const [];
    try {
      final rows = await client.rpc('last_issue_cards');
      return (rows as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return const [];
    }
  }

  /// The reps this leader may give cards to.
  Future<List<Map<String, dynamic>>> myReps() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return const [];
    try {
      final rows = await client.rpc('my_team_reps');
      return (rows as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return const [];
    }
  }

  /// Cards this caller may hand out, for the assign screen.
  Future<List<Map<String, dynamic>>> assignableCards({int limit = 60}) async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return const [];
    try {
      final rows = await client.rpc('available_stock', params: {
        'p_term': null,
        'p_limit': limit,
        'p_offset': 0,
      });
      return (rows as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return const [];
    }
  }

  /// Scans waiting in Reconciliation, for leaders.
  Future<int> reconciliationCount() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return 0;
    try {
      final result = await client.rpc('reconciliation_count');
      return (result as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// Cards this outlet can hand out (holder null, tagged to the outlet).
  Future<int> outletPool() async {
    final totals = await outletTotals();
    return totals.$1;
  }

  /// (cards in the outlet stock, cards the reps hold)
  Future<(int, int)> outletTotals() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return (0, 0);
    try {
      final result = await client.rpc('my_outlet_pool');
      final map = (result as Map?)?.cast<String, dynamic>();
      return (
        (map?['cards'] as num?)?.toInt() ?? 0,
        (map?['issued_to_reps'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return (0, 0);
    }
  }

  /// The rep's own numbers, read from the inventory views.
  /// [profileId] is public.users.id from v_my_profile — NOT the auth user id.
  /// The two differ, and comparing the wrong one silently returned zeros.
  Future<StockSummary> summary(String profileId) async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return StockSummary.empty;
    if (profileId.isEmpty) return StockSummary.empty;

    try {
      final row = await client
          .from('v_rep_stock_stats')
          .select('given,registered,remaining,damaged,returned,last_issue')
          .eq('user_id', profileId)
          .maybeSingle();

      // Counted on the server: RLS hides other reps' cards from the app.
      final notMine = await client.rpc('my_not_mine_count');

      return StockSummary(
        assigned: (row?['given'] as num?)?.toInt() ?? 0,
        registered: (row?['registered'] as num?)?.toInt() ?? 0,
        remaining: (row?['remaining'] as num?)?.toInt() ?? 0,
        damaged: (row?['damaged'] as num?)?.toInt() ?? 0,
        returned: (row?['returned'] as num?)?.toInt() ?? 0,
        lastIssue: (row?['last_issue'] as num?)?.toInt(),
        notMine: (notMine as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      // Offline or an unapplied view: the strip simply stays hidden.
      return StockSummary.empty;
    }
  }

  /// The five metrics for the caller's scope, computed on the server:
  /// rep = own cards, counter manager = outlet, supervisor = region, admin = all.
  Future<StockSummary> scopeSummary() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return StockSummary.empty;
    try {
      final result = await client.rpc('scope_stock_stats');
      final map = (result as Map?)?.cast<String, dynamic>() ?? const {};
      return StockSummary(
        assigned: (map['totalGiven'] as num?)?.toInt() ?? 0,
        registered: (map['scanned'] as num?)?.toInt() ?? 0,
        remaining: (map['available'] as num?)?.toInt() ?? 0,
        damaged: (map['damaged'] as num?)?.toInt() ?? 0,
        returned: (map['returned'] as num?)?.toInt() ?? 0,
        notMine: 0,
        scope: (map['scope'] as String?) ?? 'Your cards',
      );
    } catch (_) {
      return StockSummary.empty;
    }
  }

  /// The rep reports his own card as damaged or returned.
  Future<void> reportCard(String identifier, String status, String reason,
      {String? note}) async {
    await Supabase.instance.client.rpc('report_card', params: {
      'p_identifier': identifier,
      'p_status': status,
      'p_reason': reason,
      'p_note': note,
    });
  }

  /// The three card lists the pickers use:
  ///   'damage'     cards assigned to me, scanned or not
  ///   'return'     cards assigned to me that are not scanned yet
  ///   'unassigned' cards I scanned that are not assigned to me
  Future<List<Map<String, dynamic>>> cardsFor(String mode) async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return const [];
    final fn = switch (mode) {
      'damage' => 'my_damage_cards',
      'return' => 'my_return_cards',
      _ => 'my_scanned_unassigned',
    };
    try {
      final rows = await client.rpc(fn);
      return (rows as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return const [];
    }
  }

  /// Shows the outlet stock count for the caller's outlet (or null for admin).
  Future<int> outletStockCount() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return 0;
    try {
      final result = await client.rpc('outlet_stock_count', params: {'p_outlet': null});
      return (result as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// Asks his counter manager for cards. kind = 'wait' (order) or 'scan' (approve).
  Future<void> requestCards(String kind, int quantity,
      {List<String> identifiers = const [], String? note, String? purpose}) async {
    await Supabase.instance.client.rpc('request_cards', params: {
      'p_kind': kind,
      'p_quantity': quantity,
      'p_identifiers': identifiers,
      'p_note': note,
      'p_purpose': purpose,
    });
  }

  /// Withdraws a request that is still pending.
  Future<void> cancelRequest(String id) async {
    await Supabase.instance.client.rpc('cancel_card_request', params: {'p_request': id});
  }

  /// Reports several cards at once. Returns the per-card outcome.
  Future<Map<String, dynamic>> reportCards(List<String> identifiers,
      String status, String? reason, {String? note}) async {
    final result = await Supabase.instance.client.rpc('report_cards', params: {
      'p_identifiers': identifiers,
      'p_status': status,
      'p_reason': reason,
      'p_note': note,
    });
    return (result as Map?)?.cast<String, dynamic>() ?? {};
  }

  /// Asks the counter manager to delete a scan (24 hour window, server enforced).
  Future<void> requestScanDelete(String scanId) async {
    await Supabase.instance.client
        .rpc('request_scan_delete', params: {'p_scan_id': scanId});
  }

  /// Card requests waiting for this leader, with the rep and the cards.
  Future<List<Map<String, dynamic>>> pendingCardRequests() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return const [];
    try {
      final rows = await client.rpc('tl_pending_card_requests');
      return (rows as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return const [];
    }
  }

  /// Delete requests waiting for this leader.
  Future<List<Map<String, dynamic>>> pendingDeleteRequests() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return const [];
    try {
      final rows = await client.rpc('tl_pending_delete_requests');
      return (rows as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return const [];
    }
  }

  Future<void> reviewDelete(String id, bool approve) async {
    await Supabase.instance.client.rpc('review_scan_delete',
        params: {'p_request': id, 'p_approve': approve});
  }

  Future<Map<String, dynamic>> reviewCardRequest(String id, bool approve) async {
    final result = await Supabase.instance.client.rpc('review_card_request',
        params: {'p_request': id, 'p_approve': approve});
    return (result as Map?)?.cast<String, dynamic>() ?? {};
  }

  /// The rep's own requests, newest first.
  Future<List<Map<String, dynamic>>> myRequests() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return const [];
    try {
      final rows = await client.rpc('my_card_requests');
      return (rows as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return const [];
    }
  }

  /// Who holds a card, when it is someone else. Null means "yours or unknown".
  Future<({String name, String id, bool unknown})?> heldByOther(String iccid) async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return null;


    try {
      // A security-definer function answers this: RLS hides other reps' rows.
      final result = await client.rpc('card_owner', params: {'p_iccid': iccid});
      final map = (result as Map?)?.cast<String, dynamic>();
      if (map == null) return null;

      // The card is not in inventory at all: worth warning about, because the
      // scan will need a leader's decision before it counts.
      if (map['found'] != true) {
        return (name: '', id: '', unknown: true);
      }
      if (map['yours'] == true) return null;

      final status = map['status'] as String?;
      if (status != 'issued' && status != 'in_stock') return null;

      // Empty name = no holder: the card is in outlet stock, and scanning it
      // (v100) claims it for the rep automatically. No dialog — open the form.
      final name = (map['assigned_to'] as String?)?.trim() ?? '';
      if (name.isEmpty) return null;
      return (name: name, id: '', unknown: false);
    } catch (_) {
      return null;
    }
  }
}

/// Asks Android for the camera permission before the scanner starts.
/// Returns null when granted, 'blocked' when the user must allow it in Settings,
/// or 'denied' for a plain refusal (we may ask again).
Future<String?> cameraPermissionIssue() async {
  var status = await Permission.camera.status;
  if (status.isDenied) {
    status = await Permission.camera.request();
  }
  if (status.isGranted || status.isLimited) return null;
  if (status.isPermanentlyDenied || status.isRestricted) return 'blocked';
  return 'denied';
}
class ScannerTab extends StatefulWidget {
  const ScannerTab({
    super.key,
    required this.profile,
    required this.onMenu,
    required this.onSaved,
    required this.onShowRecords,
  });

  final Profile profile;
  final VoidCallback onMenu;
  final Future<void> Function() onSaved;
  final VoidCallback onShowRecords;

  @override
  State<ScannerTab> createState() => _ScannerTabState();
}

class _ScannerTabState extends State<ScannerTab> with WidgetsBindingObserver {
  final MobileScannerController _camera = MobileScannerController(
    autoStart: false,
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode, BarcodeFormat.code128, BarcodeFormat.code39],
  );

  bool _torch = false;
  bool _busy = false;
  bool _startingCamera = false;
  String? _cameraProblem;
  DateTime _lastHit = DateTime.fromMillisecondsSinceEpoch(0);
  StockSummary _summary = StockSummary.empty;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _startCamera());
    _refreshSummary();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _cameraProblem != null) {
      _startCamera();
    }
  }

  Future<void> _startCamera() async {
    if (_startingCamera) return;
    _startingCamera = true;
    try {
      final problem = await cameraPermissionIssue();
      if (!mounted) return;
      if (problem != null) {
        setState(() => _cameraProblem = problem);
        return;
      }
      if (_cameraProblem != null) setState(() => _cameraProblem = null);
      try {
        await _camera.start();
      } catch (_) {
        // The widget may attach a frame later; one retry is enough.
        await Future<void>.delayed(const Duration(milliseconds: 350));
        try {
          await _camera.start();
        } catch (_) {
          if (mounted) setState(() => _cameraProblem = 'error');
        }
      }
    } catch (_) {
      if (mounted) setState(() => _cameraProblem = 'error');
    } finally {
      _startingCamera = false;
    }
  }

  Widget _cameraProblemPanel() {
    final blocked = _cameraProblem == 'blocked';
    final denied = _cameraProblem == 'denied';
    final title = blocked || denied ? 'Camera permission needed' : 'Camera could not start';
    final body = blocked
        ? 'Allow Camera for SIM Registry in Android Settings -> Apps -> SIM Registry -> Permissions -> Camera, then come back and tap Try again.'
        : denied
            ? 'SIM Registry needs the camera to scan the ICCID barcode.'
            : 'Close any other camera app, or restart the phone, then tap Try again. You can still type the ICCID with Enter manually.';
    return Container(
      constraints: const BoxConstraints(maxWidth: 320),
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
      decoration: BoxDecoration(
        color: const Color(0xEE1B1518),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(blocked ? Icons.lock_outline : Icons.no_photography_outlined,
              color: Colors.white, size: 34),
          const SizedBox(height: 10),
          Text(title,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(body,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 12.5, height: 1.4)),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              if (blocked)
                OutlinedButton(
                  style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white38)),
                  onPressed: () => openAppSettings(),
                  child: const Text('Open Settings'),
                ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: AppConfig.ink),
                onPressed: () {
                  setState(() => _cameraProblem = null);
                  _startCamera();
                },
                child: Text(blocked ? 'Try again' : denied ? 'Allow camera' : 'Try again'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _refreshSummary() async {
    final summary = await StockService.instance.summary(widget.profile.userId);
    if (mounted) setState(() => _summary = summary);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _camera.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_busy) return;
    // A card often yields several frames per second; ignore the burst.
    if (DateTime.now().difference(_lastHit) < const Duration(seconds: 2)) return;

    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null) continue;
      final digits = Validators.digits(raw);
      if (Validators.iccid(digits) != null) continue;
      _lastHit = DateTime.now();

      // Copy the scanned number to the clipboard so it can be pasted straight
      // into a chat or a form without retyping it.
      unawaited(Clipboard.setData(ClipboardData(text: digits)));
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(
            content: Text('ICCID copied'),
            duration: Duration(seconds: 2),
          ));
      }

      _checkAndOpen(digits);
      return;
    }
  }

  /// A card may belong to another rep. Say so before the form opens.
  Future<void> _checkAndOpen(String iccid) async {
    if (_busy) return;
    setState(() => _busy = true);

    final other = await StockService.instance.heldByOther(iccid);
    if (!mounted) return;

    if (other != null) {
      await _camera.stop();
      if (!mounted) return;

      final proceed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: Text(
            other.unknown ? 'This card is not in stock' : 'This card is not yours',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(iccid, style: const TextStyle(fontFamily: 'monospace')),
              const SizedBox(height: 10),
              Text(
                other.unknown
                    ? 'It is not in the outlet stock at all.'
                    : other.name.isEmpty
                        ? 'It is not assigned to anyone yet.'
                        : 'It is assigned to ${other.name}.',
              ),
              const SizedBox(height: 10),
              Text(
                other.unknown
                    ? 'If you continue, the scan is recorded and your counter manager is asked to add the card to stock.'
                    : other.name.isEmpty
                        ? 'If you continue, the scan is recorded and the card waits for your counter manager to assign it to you.'
                        : 'If you continue, the scan is recorded but the card stays with ${other.name}.',
                style: const TextStyle(fontSize: 12.5, color: AppConfig.muted),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Stop and scan another'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: FilledButton.styleFrom(backgroundColor: AppConfig.brandRed),
              child: const Text('Continue'),
            ),
          ],
        ),
      );

      if (!mounted) return;
      if (proceed != true) {
        setState(() => _busy = false);
        await _camera.start();
        return;
      }

      if (other.unknown) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(
            content: Text('Sent to your counter manager to add this card to stock'),
            duration: Duration(seconds: 3),
          ));
      }
    }

    setState(() => _busy = false);
    await _openForm(iccid);
  }

  Future<void> _openForm([String? iccid]) async {
    if (_busy) return;
    setState(() => _busy = true);
    await _camera.stop();
    if (!mounted) return;

    // The form reports where the rep wants to go: 'records' after Save,
    // 'scan' after Save and scan another.
    final result = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => NewRecordPage(initialIccid: iccid)),
    );

    if (mounted) {
      setState(() => _busy = false);
      await _camera.start();
      if (result == 'records') {
        await widget.onSaved();
        SyncService.instance.pushSoon();
        await _refreshSummary();
        widget.onShowRecords();
      } else if (result == 'scan') {
        await widget.onSaved();
        SyncService.instance.pushSoon();
        await _refreshSummary();
      }
    }
  }

  Future<void> _toggleTorch() async {
    try {
      await _camera.toggleTorch();
      setState(() => _torch = !_torch);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Flashlight is not available on this phone')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _camera,
            onDetect: _onDetect,
            errorBuilder: (context, error) => const SizedBox.expand(),
          ),
          const _ScanFrame(),
          if (_cameraProblem != null)
            Positioned.fill(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: _cameraProblemPanel(),
                ),
              ),
            ),
          SafeArea(
            child: Column(
              children: [
                Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: _DarkIconButton(
                        icon: Icons.menu,
                        onTap: widget.onMenu,
                      ),
                    ),
                    const Spacer(),
                  ],
                ),
                if (_summary.assigned > 0 || _summary.notMine > 0)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Container(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: .45),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _ScanStat(label: 'Last issue', value: _summary.lastIssue ?? 0),
                          _ScanStat(label: 'Remaining', value: _summary.remaining),
                          _ScanStat(label: 'Not yours', value: _summary.notMine),
                        ],
                      ),
                    ),
                  ),
                const Spacer(),
                Text(
                  'Align the ICCID inside the frame',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .85),
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: 14),
                // Flashlight: large white rectangle, bottom centre.
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: SizedBox(
                    width: 200,
                    height: 54,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: AppConfig.ink,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      onPressed: _toggleTorch,
                      icon: Icon(
                        _torch ? Icons.flashlight_on : Icons.flashlight_off,
                        size: 20,
                      ),
                      label: const Text('Flashlight',
                          style: TextStyle(
                              fontSize: 15, fontWeight: FontWeight.w600)),
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _busy ? null : () => _openForm(),
                  child: Text(
                    'Enter manually',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: .75),
                      fontSize: 13,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ScanStat extends StatelessWidget {
  const _ScanStat({required this.label, required this.value});

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$value',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          Text(
            label,
            style: TextStyle(
              color: Colors.white.withValues(alpha: .75),
              fontSize: 10.5,
            ),
          ),
        ],
      );
}

class _DarkIconButton extends StatelessWidget {
  const _DarkIconButton({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.black.withValues(alpha: .45),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(11),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      );
}

class _ScanFrame extends StatelessWidget {
  const _ScanFrame();

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Center(
          child: LayoutBuilder(builder: (context, c) {
            final w = c.maxWidth * .86;
            final h = w * .42;
            return SizedBox(
              width: w,
              height: h,
              child: CustomPaint(painter: _FramePainter()),
            );
          }),
        ),
      );
}

class _FramePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(16));

    canvas.drawRRect(
      rrect,
      Paint()
        ..color = Colors.white.withValues(alpha: .35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    final corner = Paint()
      ..color = const Color(0xFF26A69A)
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    const l = 28.0;
    final tl = rect.topLeft, tr = rect.topRight;
    final bl = rect.bottomLeft, br = rect.bottomRight;
    canvas
      ..drawLine(tl, tl + const Offset(l, 0), corner)
      ..drawLine(tl, tl + const Offset(0, l), corner)
      ..drawLine(tr, tr + const Offset(-l, 0), corner)
      ..drawLine(tr, tr + const Offset(0, l), corner)
      ..drawLine(bl, bl + const Offset(l, 0), corner)
      ..drawLine(bl, bl + const Offset(0, -l), corner)
      ..drawLine(br, br + const Offset(-l, 0), corner)
      ..drawLine(br, br + const Offset(0, -l), corner);

    canvas.drawLine(
      Offset(rect.left + 14, rect.center.dy),
      Offset(rect.right - 14, rect.center.dy),
      Paint()
        ..color = const Color(0xFF26A69A).withValues(alpha: .55)
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// =============================================================================
// new record
// =============================================================================

class NewRecordPage extends StatefulWidget {
  const NewRecordPage({super.key, this.initialIccid});
  final String? initialIccid;

  @override
  State<NewRecordPage> createState() => _NewRecordPageState();
}

class _NewRecordPageState extends State<NewRecordPage> {
  late final TextEditingController _iccid =
      TextEditingController(text: widget.initialIccid ?? '')
        ..addListener(() {
          if (mounted) setState(() {});
        });
  final _name = TextEditingController();
  final _primary = TextEditingController();
  final _secondary = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  bool _saving = false;
  String? _error;

  /// A verdict while typing, so a wrong length is visible before Save.
  String? get _iccidHelper {
    final text = Validators.digits(_iccid.text);
    if (text.isEmpty) return null;
    if (Validators.iccid(text) == null) return 'Looks right · ${text.length} digits';
    if (text.length < 20) return '${text.length} of 20 digits so far';
    return null;
  }

  @override
  void dispose() {
    _iccid.dispose();
    _name.dispose();
    _primary.dispose();
    _secondary.dispose();
    super.dispose();
  }

  Future<void> _rescan() async {
    final value = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const _RescanPage()),
    );
    if (value != null && mounted) {
      setState(() => _iccid.text = value);
    }
  }

  Future<void> _save({bool again = false}) async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _error = null;
    });

    final iccid = Validators.digits(_iccid.text);
    try {
      // Offline duplicate check first: this phone already has it.
      final existing = await RecordStore.instance.byIccid(iccid);
      if (existing != null && mounted) {
        final open = await showDialog<bool>(
          context: context,
          builder: (_) => AlertDialog(
            title: const Text('Already recorded'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(iccid, style: const TextStyle(fontFamily: 'monospace')),
                const SizedBox(height: 8),
                Text('${existing.fullName} - ${_fmt(existing.createdAt)}'),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Open record'),
              ),
            ],
          ),
        );
        if (open == true && mounted) {
          await Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => RecordDetailPage(recordId: existing.id!)),
          );
        }
        setState(() => _saving = false);
        return;
      }

      final rec = ScanRecord(
        iccid: iccid,
        fullName: _name.text.trim(),
        primary: Validators.digits(_primary.text),
        secondary: Validators.digits(_secondary.text),
        createdAt: DateTime.now(),
      );
      await RecordStore.instance.insert(rec);

      if (!mounted) return;
      SyncService.instance.pushSoon();
      // Save -> the records list. Save and scan -> back to the camera.
      Navigator.pop(context, again ? 'scan' : 'records');
    } catch (e) {
      setState(() {
        _saving = false;
        _error = e.toString();
      });
    }
  }

  String _fmt(DateTime d) => DateFormat('d MMM, HH:mm').format(d);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppConfig.pageBg,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0,
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('New record', style: TextStyle(fontSize: 18)),
            Text('Fill the details, then save',
                style: TextStyle(fontSize: 11.5, color: AppConfig.muted)),
          ],
        ),
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
          children: [
            if (_error != null) ...[
              _Banner(text: _error!, tone: _BannerTone.error),
              const SizedBox(height: 14),
            ],
            _LabeledField(
              label: 'ICCID',
              controller: _iccid,
              keyboard: TextInputType.number,
              hint: '8925...',
              trailing: IconButton(
                tooltip: 'Scan again',
                icon: const Icon(Icons.qr_code_scanner, size: 20),
                onPressed: _rescan,
              ),
              validator: (v) => Validators.iccid(v ?? ''),
              helper: _iccidHelper ?? 'Edit it, or tap the icon to scan again',
            ),
            _LabeledField(
              label: 'Customer name',
              controller: _name,
              hint: 'Customer name',
              textCapitalization: TextCapitalization.words,
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Enter the customer name' : null,
            ),
            _LabeledField(
              label: 'Primary number (Amtel)',
              controller: _primary,
              keyboard: TextInputType.phone,
              hint: '071xxxxxxx',
              validator: (v) => Validators.primary(v ?? ''),
            ),
            _LabeledField(
              label: 'Backup number (Golis/Hormuud/Telesom)',
              controller: _secondary,
              keyboard: TextInputType.phone,
              hint: 'Start with 090, 061 or 063',
              validator: (v) => Validators.secondary(v ?? ''),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 54,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppConfig.brandRed,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: _saving ? null : () => _save(),
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Text('Save record',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600)),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 54,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: Color(0xFFE8DDDA)),
                  backgroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: _saving ? null : () => _save(again: true),
                child: const Text('Save and scan another',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppConfig.ink)),
              ),
            ),
            const SizedBox(height: 18),
            const Center(
              child: Text('Saved on the phone first. Uploaded when online.',
                  style: TextStyle(fontSize: 12, color: AppConfig.muted)),
            ),
          ],
        ),
      ),
    );
  }
}

class _RescanPage extends StatefulWidget {
  const _RescanPage();
  @override
  State<_RescanPage> createState() => _RescanPageState();
}

class _RescanPageState extends State<_RescanPage> with WidgetsBindingObserver {
  final MobileScannerController _c = MobileScannerController(
    autoStart: false,
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  bool _done = false;
  bool _starting = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _problem != null) _start();
  }

  Future<void> _start() async {
    if (_starting) return;
    _starting = true;
    try {
      final issue = await cameraPermissionIssue();
      if (!mounted) return;
      if (issue != null) {
        setState(() => _problem = issue);
        return;
      }
      if (_problem != null) setState(() => _problem = null);
      try {
        await _c.start();
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        try {
          await _c.start();
        } catch (_) {
          if (mounted) setState(() => _problem = 'error');
        }
      }
    } catch (_) {
      if (mounted) setState(() => _problem = 'error');
    } finally {
      _starting = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _c.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture cap) {
    if (_done) return;
    for (final b in cap.barcodes) {
      final raw = b.rawValue;
      if (raw == null) continue;
      final digits = Validators.digits(raw);
      if (Validators.iccid(digits) == null) {
        _done = true;
        Navigator.pop(context, digits);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final blocked = _problem == 'blocked';
    final denied = _problem == 'denied';
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Scan again'),
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _c,
            onDetect: _onDetect,
            errorBuilder: (context, error) => const SizedBox.expand(),
          ),
          const _ScanFrame(),
          if (_problem != null)
            Positioned.fill(
              child: Container(
                color: const Color(0xCC000000),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(blocked ? Icons.lock_outline : Icons.no_photography_outlined,
                            color: Colors.white, size: 36),
                        const SizedBox(height: 10),
                        Text(
                          blocked || denied ? 'Camera permission needed' : 'Camera could not start',
                          style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          blocked
                              ? 'Allow Camera for SIM Registry in Android Settings -> Apps -> SIM Registry -> Permissions -> Camera, then tap Try again.'
                              : denied
                                  ? 'SIM Registry needs the camera to scan the ICCID barcode.'
                                  : 'Close other camera apps, then tap Try again.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70, fontSize: 12.5, height: 1.4),
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            if (blocked)
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    side: const BorderSide(color: Colors.white38)),
                                onPressed: () => openAppSettings(),
                                child: const Text('Open Settings'),
                              ),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                  backgroundColor: Colors.white, foregroundColor: AppConfig.ink),
                              onPressed: () {
                                setState(() => _problem = null);
                                _start();
                              },
                              child: Text(blocked ? 'Try again' : denied ? 'Allow camera' : 'Try again'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
IconData? _fieldIcon(String label) {
  final l = label.toLowerCase();
  if (l == 'iccid') return Icons.sim_card_outlined;
  if (l.contains('customer')) return Icons.person_outline;
  if (l.contains('primary')) return Icons.call_outlined;
  if (l.contains('backup')) return Icons.phone_android_outlined;
  if (l.contains('password')) return Icons.lock_outline;
  return null;
}
class _LabeledField extends StatelessWidget {
  const _LabeledField({
    required this.label,
    required this.controller,
    this.hint,
    this.helper,
    this.validator,
    this.keyboard,
    this.trailing,
    this.enabled = true,
    this.textCapitalization = TextCapitalization.none,
  });

  final String label;
  final TextEditingController controller;
  final String? hint;
  final String? helper;
  final String? Function(String?)? validator;
  final TextInputType? keyboard;
  final Widget? trailing;
  final bool enabled;
  final TextCapitalization textCapitalization;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 2, bottom: 6),
              child: Text(label,
                  style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppConfig.ink2)),
            ),
            TextFormField(
              controller: controller,
              keyboardType: keyboard,
              validator: validator,
              enabled: enabled,
              textCapitalization: textCapitalization,
              style: const TextStyle(fontSize: 15),
              decoration: InputDecoration(
                hintText: hint,
                prefixIcon: _fieldIcon(label) == null
                    ? null
                    : Icon(_fieldIcon(label), size: 20),
                hintStyle:
                    const TextStyle(color: AppConfig.muted, fontSize: 14),
                filled: true,
                fillColor: Colors.white,
                suffixIcon: trailing,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFFE8DDDA)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFFE8DDDA)),
                ),
              ),
            ),
            if (helper != null)
              Padding(
                padding: const EdgeInsets.only(left: 2, top: 5),
                child: Text(helper!,
                    style: const TextStyle(
                        fontSize: 11.5, color: AppConfig.muted)),
              ),
          ],
        ),
      );
}

// =============================================================================
// records tab (timeline)
// =============================================================================

class MeTab extends StatefulWidget {
  const MeTab({
    super.key,
    required this.profile,
    required this.onMenu,
  });

  final Profile profile;
  final VoidCallback onMenu;

  @override
  State<MeTab> createState() => _MeTabState();
}

class _MeTabState extends State<MeTab> {
  StockSummary _summary = StockSummary.empty;
  int _pool = 0;
  int _withReps = 0;
  int _reconciliation = 0;
  List<Map<String, dynamic>> _takenByOthers = const [];
  List<Map<String, dynamic>> _requests = const [];
  List<Map<String, dynamic>> _pendingCards = const [];
  List<Map<String, dynamic>> _pendingDeletes = const [];
  final Map<String, int> _lastFulfilledPerRequest = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // A rep sees his own cards; a leader sees his outlet / region (same as web).
    final summary = widget.profile.role == 'sales_rep'
        ? await StockService.instance.summary(widget.profile.userId)
        : await StockService.instance.scopeSummary();
    final totals = widget.profile.role == 'team_leader'
        ? await StockService.instance.outletTotals()
        : (0, 0);
    final pool = totals.$1;
    final withReps = totals.$2;
    final takenByOthers = await StockService.instance.scannedByOthers();
    final reconciliation =
        widget.profile.role == 'team_leader' || widget.profile.role == 'supervisor'
            ? await StockService.instance.reconciliationCount()
            : 0;
    final requests = await StockService.instance.myRequests();
    final pendingCards = await StockService.instance.pendingCardRequests();
    final pendingDeletes = await StockService.instance.pendingDeleteRequests();
    if (mounted) {
      setState(() {
        _summary = summary;
        _pool = pool;
        _withReps = withReps;
        _takenByOthers = takenByOthers;
        _reconciliation = reconciliation;
        _requests = requests;
        // Track last seen fulfilled for arrival notifications.
        for (var r in _requests) {
          final rid = r['id'] as String;
          if (!_lastFulfilledPerRequest.containsKey(rid)) {
            _lastFulfilledPerRequest[rid] = r['fulfilled'] as int;
          }
        }
        // Orders are just a notification for the leader: he fills them from the
        // website. Only approvals and deletions need a decision in the app.
        _pendingCards =
            pendingCards.where((r) => r['kind'] == 'scan').toList();
        _pendingDeletes = pendingDeletes;
      });
    }
  }

  // ---------------------------------------------------------------- pick --
  /// A full-height picker: scan, search, tick. The list is what the server says
  /// this rep may act on, so a wrong card cannot be chosen.
  Future<List<String>> _pickMyCards(String title, String mode) async {
    final cards = await StockService.instance.cardsFor(mode);
    if (!mounted) return const [];
    if (cards.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('There is nothing to choose here yet')),
      );
      return const [];
    }

    final selected = <String>{};
    final search = TextEditingController();

    final result = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460, maxHeight: 620),
          child: StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              final term = search.text.trim();
              final visible = term.isEmpty
                  ? cards
                  : cards
                      .where((c) =>
                          '${c['iccid'] ?? ''}${c['imsi'] ?? ''}'.contains(term))
                      .toList();

              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // ---- title -------------------------------------------------
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 8, 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${visible.length} of ${cards.length} card(s)',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppConfig.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: () => Navigator.pop(dialogContext),
                        ),
                      ],
                    ),
                  ),

                  // ---- search + scan ----------------------------------------
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 42,
                            child: TextField(
                              controller: search,
                              style: const TextStyle(fontSize: 13.5),
                              decoration: InputDecoration(
                                hintText: 'Search ICCID or IMSI',
                                hintStyle: const TextStyle(fontSize: 13),
                                prefixIcon:
                                    const Icon(Icons.search, size: 18),
                                isDense: true,
                                contentPadding: EdgeInsets.zero,
                                filled: true,
                                fillColor: const Color(0xFFFAF6F4),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: const BorderSide(
                                      color: Color(0xFFE8DDDA)),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: const BorderSide(
                                      color: Color(0xFFE8DDDA)),
                                ),
                              ),
                              onChanged: (_) => setDialogState(() {}),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          height: 42,
                          width: 42,
                          child: IconButton.filled(
                            style: IconButton.styleFrom(
                              backgroundColor: AppConfig.brandRed,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            tooltip: 'Scan a card',
                            icon: const Icon(Icons.qr_code_scanner, size: 20),
                            onPressed: () async {
                              final scanned = await Navigator.push<String>(
                                context,
                                MaterialPageRoute(
                                    builder: (_) => const _RescanPage()),
                              );
                              if (scanned == null) return;
                              setDialogState(() {
                                selected.add(scanned);
                                search.clear();
                              });
                            },
                          ),
                        ),
                      ],
                    ),
                  ),

                  const Divider(height: 1),

                  // ---- rows --------------------------------------------------
                  Flexible(
                    child: visible.isEmpty
                        ? const Padding(
                            padding: EdgeInsets.symmetric(vertical: 30),
                            child: Text('No card matches that',
                                style: TextStyle(color: AppConfig.muted)),
                          )
                        : ListView.builder(
                            padding: EdgeInsets.zero,
                            itemCount: visible.length,
                            itemBuilder: (_, i) {
                              final c = visible[i];
                              final id =
                                  (c['iccid'] ?? c['imsi']) as String;
                              final imsi = (c['imsi'] ?? '') as String;
                              final holder =
                                  (c['holder_name'] ?? '') as String;
                              final cardStatus = (c['status'] ?? '') as String;
                              final mine = mode == 'return' || mode == 'damage';
                              final badge = holder.isNotEmpty
                                  ? 'with $holder'
                                  : mine
                                      ? (cardStatus == 'registered'
                                          ? 'scanned'
                                          : 'unscanned')
                                      : 'in outlet stock';
                              final on = selected.contains(id);
                              return InkWell(
                                onTap: () => setDialogState(() {
                                  if (on) {
                                    selected.remove(id);
                                  } else {
                                    selected.add(id);
                                  }
                                }),
                                child: Container(
                                  padding: const EdgeInsets.fromLTRB(
                                      14, 10, 14, 10),
                                  decoration: const BoxDecoration(
                                    border: Border(
                                      bottom: BorderSide(
                                          color: Color(0xFFF0E8E5)),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: Checkbox(
                                          value: on,
                                          visualDensity:
                                              VisualDensity.compact,
                                          materialTapTargetSize:
                                              MaterialTapTargetSize
                                                  .shrinkWrap,
                                          activeColor:
                                              AppConfig.brandRed,
                                          onChanged: (v) =>
                                              setDialogState(() {
                                            if (v == true) {
                                              selected.add(id);
                                            } else {
                                              selected.remove(id);
                                            }
                                          }),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              id,
                                              maxLines: 1,
                                              overflow:
                                                  TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontFamily: 'monospace',
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            if (imsi.isNotEmpty)
                                              Padding(
                                                padding: const EdgeInsets
                                                    .only(top: 2),
                                                child: Text(
                                                  imsi,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    fontFamily: 'monospace',
                                                    fontSize: 11,
                                                    color: AppConfig.muted,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                      Padding(
                                        padding:
                                            const EdgeInsets.only(left: 8),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: holder.isEmpty && !mine
                                                ? const Color(0xFFFFF0F1)
                                                : const Color(0xFFFAF6F4),
                                            borderRadius:
                                                BorderRadius.circular(20),
                                          ),
                                          child: Text(
                                            badge,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              color: holder.isEmpty && !mine
                                                  ? AppConfig.brandRed
                                                  : AppConfig.muted,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),

                  // ---- footer ------------------------------------------------
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                    child: Row(
                      children: [
                        Text(
                          selected.isEmpty
                              ? 'Nothing selected'
                              : '${selected.length} selected',
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppConfig.muted,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () => Navigator.pop(dialogContext),
                          child: const Text('Cancel'),
                        ),
                        const SizedBox(width: 6),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppConfig.brandRed,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 18, vertical: 10),
                          ),
                          onPressed: selected.isEmpty
                              ? null
                              : () =>
                                  Navigator.pop(dialogContext, selected.toList()),
                          child: Text(
                            selected.length <= 1
                                ? 'Use card'
                                : 'Use ${selected.length}',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );

    search.dispose();
    return result ?? const [];
  }

  /// Return puts an unscanned card straight back in the outlet stock; damage moves
  /// the card to the damaged list. Both take an optional typed reason.
  Future<void> _report(String status) async {
    final ids = await _pickMyCards(
      status == 'damaged' ? 'Which cards are damaged?' : 'Which cards are coming back?',
      status == 'damaged' ? 'damage' : 'return',
    );
    if (ids.isEmpty) return;
    if (!mounted) return;

    // Reason is optional free text for both a return and a damage report.
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        var text = '';
        return AlertDialog(
          title: Text(status == 'returned'
              ? 'Reason for return (optional)'
              : 'What is wrong with the card? (optional)'),
          content: TextField(
            autofocus: true,
            maxLines: 2,
            onChanged: (value) => text = value,
            decoration: const InputDecoration(
              hintText: 'Leave empty if you do not want to add one',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, text.trim()),
              child: const Text('Continue'),
            ),
          ],
        );
      },
    );
    if (reason == null) return;
    if (!mounted) return;

    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final out = await StockService.instance
          .reportCards(ids, status, reason.isEmpty ? null : reason);
      final done = (out['reported'] as num?)?.toInt() ?? ids.length;
      final failed = (out['failed'] as List?) ?? const [];
      final errors = (out['errors'] as Map?)?.cast<String, dynamic>() ?? const {};
      final firstError = errors.isEmpty ? null : errors.values.first.toString();
      final base = status == 'returned'
          ? '$done card(s) returned to outlet stock'
          : '$done card(s) marked damaged';
      final failure = failed.isEmpty
          ? ''
          : ' · ${failed.length} failed${firstError == null ? '' : ': $firstError'}';
      messenger.showSnackBar(SnackBar(content: Text('$base$failure')));
      await _load();
    } catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.toString().replaceFirst('Exception: ', '')),
      ));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// A plain list of cards behind a tile.
  Future<void> _showCardList(String title, String mode) async {
    final rows = mode == 'last'
        ? await StockService.instance.lastIssueCards()
        : await StockService.instance.cardsFor('return');
    if (!mounted) return;
    if (rows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(mode == 'last'
              ? 'No assignment recorded yet'
              : 'You are not holding an unscanned card'),
        ),
      );
      return;
    }

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440, maxHeight: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title,
                              style: const TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.w700)),
                          Text('${rows.length} card(s)',
                              style: const TextStyle(
                                  fontSize: 12, color: AppConfig.muted)),
                        ],
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close, size: 20),
                      onPressed: () => Navigator.pop(dialogContext),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  padding: EdgeInsets.zero,
                  itemCount: rows.length,
                  itemBuilder: (_, i) {
                    final row = rows[i];
                    final iccid = (row['iccid'] ?? '') as String;
                    final imsi = (row['imsi'] ?? '') as String;
                    return Container(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                      decoration: const BoxDecoration(
                        border: Border(
                            bottom: BorderSide(color: Color(0xFFF0E8E5))),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(iccid,
                              style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600)),
                          if (imsi.isNotEmpty)
                            Text(imsi,
                                style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 11,
                                    color: AppConfig.muted)),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Leader: hand cards from the outlet stock to a rep.
  Future<void> _assignToRep() async {
    final reps = await StockService.instance.myReps();
    final cards = await StockService.instance.assignableCards();
    if (!mounted) return;
    if (reps.isEmpty || cards.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Nothing to assign: no rep, or no card in the stock')),
      );
      return;
    }

    var repId = reps.first['user_id'] as String;
    final chosen = <String>{};
    final messenger = ScaffoldMessenger.of(context);

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => Dialog(
          backgroundColor: Colors.white,
          insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 30),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460, maxHeight: 620),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 8, 6),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text('Assign cards',
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w700)),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.pop(dialogContext),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: DropdownButtonFormField<String>(
                    initialValue: repId,
                    decoration: InputDecoration(
                      labelText: 'Rep',
                      isDense: true,
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                    items: reps
                        .map((r) => DropdownMenuItem(
                              value: r['user_id'] as String,
                              child: Text((r['full_name'] ?? r['username']) as String,
                                  style: const TextStyle(fontSize: 13)),
                            ))
                        .toList(),
                    onChanged: (v) => setDialogState(() => repId = v ?? repId),
                  ),
                ),
                const SizedBox(height: 10),
                const Divider(height: 1),
                Flexible(
                  child: ListView.builder(
                    padding: EdgeInsets.zero,
                    itemCount: cards.length,
                    itemBuilder: (_, i) {
                      final card = cards[i];
                      final iccid = (card['iccid'] ?? card['imsi'] ?? '') as String;
                      final on = chosen.contains(iccid);
                      return InkWell(
                        onTap: () => setDialogState(() {
                          if (on) {
                            chosen.remove(iccid);
                          } else {
                            chosen.add(iccid);
                          }
                        }),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                          decoration: const BoxDecoration(
                            border: Border(
                                bottom: BorderSide(color: Color(0xFFF0E8E5))),
                          ),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 24,
                                height: 24,
                                child: Checkbox(
                                  value: on,
                                  visualDensity: VisualDensity.compact,
                                  activeColor: AppConfig.brandRed,
                                  onChanged: (v) => setDialogState(() {
                                    if (v == true) {
                                      chosen.add(iccid);
                                    } else {
                                      chosen.remove(iccid);
                                    }
                                  }),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(iccid,
                                    style: const TextStyle(
                                        fontFamily: 'monospace', fontSize: 12.5)),
                              ),
                              Text((card['outlet_name'] ?? '') as String,
                                  style: const TextStyle(
                                      fontSize: 10.5, color: AppConfig.muted)),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Row(
                    children: [
                      Text('${chosen.length} selected',
                          style: const TextStyle(
                              fontSize: 12.5, color: AppConfig.muted)),
                      const Spacer(),
                      FilledButton(
                        style: FilledButton.styleFrom(
                            backgroundColor: AppConfig.brandRed),
                        onPressed: chosen.isEmpty
                            ? null
                            : () async {
                                final ids = chosen.toList();
                                Navigator.pop(dialogContext);
                                setState(() => _busy = true);
                                try {
                                  final n = await StockService.instance
                                      .issueStockBy(repId, ids);
                                  messenger.showSnackBar(SnackBar(
                                      content: Text('$n card(s) assigned')));
                                  await _load();
                                } catch (error) {
                                  messenger.showSnackBar(SnackBar(
                                      content: Text(error
                                          .toString()
                                          .replaceFirst('Exception: ', ''))));
                                } finally {
                                  if (mounted) setState(() => _busy = false);
                                }
                              },
                        child: const Text('Assign'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Leader: scan cards that inventory has never seen, into the outlet stock.
  Future<void> _addToStockByScan() async {
    final messenger = ScaffoldMessenger.of(context);
    var added = 0;
    var scanning = true;

    while (scanning) {
      if (!mounted) return;
      final value = await Navigator.push<String>(
        context,
        MaterialPageRoute(builder: (_) => const _RescanPage()),
      );
      if (value == null) break;
      try {
        final out = await StockService.instance.leaderAddToStock([value]);
        final n = (out['added'] as num?)?.toInt() ?? 0;
        final already = (out['already'] as List?)?.length ?? 0;
        added += n;
        messenger.showSnackBar(SnackBar(
          content: Text(n > 0
              ? '$value added to your stock'
              : already > 0
                  ? '$value was already in the system'
                  : '$value could not be added'),
        ));
      } catch (error) {
        messenger.showSnackBar(SnackBar(
            content: Text(error.toString().replaceFirst('Exception: ', ''))));
      }

      if (!mounted) return;
      scanning = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text('$added card(s) added'),
              content: const Text('Scan another card?'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Done'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                      backgroundColor: AppConfig.brandRed),
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('Scan another'),
                ),
              ],
            ),
          ) ??
          false;
    }

    if (mounted && added > 0) await _load();
  }

  // ------------------------------------------------------------- requests --
  Future<void> _requestCards() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Request cards',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 6),
            ListTile(
              leading: const Icon(Icons.add_card, color: AppConfig.brandRed),
              title: const Text('Order a new batch'),
              subtitle: const Text('Your counter manager assigns the cards'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(sheetContext, 'order'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );

    if (choice == 'order') {
      await _orderBatch();
    }
  }

  Future<void> _orderBatch() async {
    int quantity = 10;
    var noted = '';

    final outletStock = await StockService.instance.outletStockCount();
    if (!mounted) return;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => Dialog(
          backgroundColor: Colors.white,
          insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ---- header ----------------------------------------------
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 12, 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Order cards',
                                style: TextStyle(
                                    fontSize: 17, fontWeight: FontWeight.w700)),
                            SizedBox(height: 2),
                            Text('Your counter manager assigns them',
                                style: TextStyle(
                                    fontSize: 12, color: AppConfig.muted)),
                          ],
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.pop(dialogContext, false),
                      ),
                    ],
                  ),
                ),

                // ---- outlet stock now --------------------------------------------
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                  child: Row(
                    children: [
                      const Icon(Icons.inventory, color: AppConfig.muted),
                      const SizedBox(width: 6),
                      Text('Outlet stock now: $outletStock',
                          style: const TextStyle(
                              fontSize: 12, color: AppConfig.muted)),
                      if (quantity > outletStock) const Spacer(),
                      if (quantity > outletStock)
                        Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Text(
                            'Only $outletStock in outlet stock now — the rest stays waiting.',
                            style: const TextStyle(
                                fontSize: 11, color: AppConfig.brandRed),
                          ),
                        ),
                    ],
                  ),
                ),

                // ---- quantity --------------------------------------------
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.remove_circle_outline),
                        color: AppConfig.brandRed,
                        onPressed: quantity > 1
                            ? () => setDialogState(() => quantity -= 1)
                            : null,
                      ),
                      Expanded(
                        child: Column(
                          children: [
                            Text('$quantity',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    fontSize: 34,
                                    fontWeight: FontWeight.w700,
                                    height: 1)),
                            const Text('card(s)',
                                style: TextStyle(
                                    fontSize: 11.5, color: AppConfig.muted)),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.add_circle_outline),
                        color: AppConfig.brandRed,
                        onPressed: () => setDialogState(() => quantity += 1),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [5, 10, 15]
                        .map(
                          (n) => Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: ChoiceChip(
                              label: Text('$n'),
                              selected: quantity == n,
                              showCheckmark: false,
                              selectedColor: AppConfig.brandRed.withValues(alpha: .12),
                              labelStyle: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: quantity == n
                                    ? AppConfig.brandRed
                                    : AppConfig.ink,
                              ),
                              onSelected: (_) =>
                                  setDialogState(() => quantity = n),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),

                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text('Note (optional):',
                            style: TextStyle(
                                fontSize: 11, color: AppConfig.muted)),
                      ),
                      Expanded(
                        child: TextField(
                          maxLines: 1,
                          decoration: InputDecoration(
                            hintText: 'Why do you need them? (optional)',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          onChanged: (val) =>
                              setDialogState(() => noted = val.trim()),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),
                // Removed: the "Cards I already have" scanned picker per spec.
                // The app only sends kind='wait'; 'scan' kind is not sent.
                const SizedBox(height: 16),
                // ---- actions ---------------------------------------------
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext, false),
                        child: const Text('Cancel'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: AppConfig.brandRed,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 12),
                        ),
                        onPressed: () => Navigator.pop(dialogContext, true),
                        child: const Text('Send request'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (ok != true) return;

    await _sendRequest(
      kind: 'wait',
      quantity: quantity,
      done: '$quantity card(s) requested',
      purpose: noted.isNotEmpty ? noted : null,
    );
  }

  Future<void> _sendRequest({
    required String kind,
    required int quantity,
    required String done,
    String? purpose,
    String? note,
    List<String> identifiers = const [],
  }) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await StockService.instance.requestCards(
        kind,
        quantity,
        identifiers: identifiers,
        note: note,
        purpose: purpose,
      );
      messenger.showSnackBar(SnackBar(content: Text(done)));
      await _load();
    } catch (error) {
      final message = error.toString().replaceFirst('Exception: ', '');
      messenger.showSnackBar(SnackBar(content: Text(message)));
      if (message.contains('already have a request')) {
        await _load();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel(Map<String, dynamic> item) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await StockService.instance.cancelRequest(item['id'] as String);
      messenger.showSnackBar(const SnackBar(content: Text('Request withdrawn')));
      await _load();
    } catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.toString().replaceFirst('Exception: ', '')),
      ));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reviewCard(String id, bool approve) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final out = await StockService.instance.reviewCardRequest(id, approve);
      final assigned = (out['assigned'] as num?)?.toInt() ?? 0;
      final adopted = (out['adopted'] as num?)?.toInt() ?? 0;
      final text = !approve
          ? 'Rejected'
          : assigned == 0
              ? 'Approved — nothing was assigned'
              : adopted > 0
                  ? 'Approved · $assigned card(s) assigned ($adopted added to stock)'
                  : 'Approved · $assigned card(s) assigned';
      messenger.showSnackBar(SnackBar(content: Text(text)));
      await _load();
    } catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.toString().replaceFirst('Exception: ', '')),
      ));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reviewDelete(String id, bool approve) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await StockService.instance.reviewDelete(id, approve);
      messenger.showSnackBar(
        SnackBar(content: Text(approve ? 'Deleted' : 'Kept the record')),
      );
      await _load();
    } catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.toString().replaceFirst('Exception: ', '')),
      ));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.profile;
    final initials = p.display
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(2)
        .map((w) => w[0].toUpperCase())
        .join();

    Widget stat(
      String label,
      int value, {
      VoidCallback? onTap,
      Color accent = AppConfig.brandRed,
      Color tint = const Color(0xFFFFF1F2),
    }) =>
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(16),
                child: Ink(
                  padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 10),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [tint, Colors.white],
                    ),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: accent.withValues(alpha: .20)),
                  ),
                  child: Column(
                    children: [
                      Text('$value',
                          style: TextStyle(fontSize: 23, fontWeight: FontWeight.w700, color: accent, height: 1.1)),
                      const SizedBox(height: 4),
                      Text(label,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppConfig.ink2)),
                      if (onTap != null)
                        const Padding(
                          padding: EdgeInsets.only(top: 2),
                          child: Text('Tap to view', style: TextStyle(fontSize: 10, color: AppConfig.muted)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
    Widget action(IconData icon, String label, VoidCallback onTap) => ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 1),
          leading: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppConfig.brandSoft,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(icon, color: AppConfig.brandRed, size: 19),
          ),
          title: Text(label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          trailing: const Icon(Icons.chevron_right, color: AppConfig.muted, size: 20),
          onTap: _busy ? null : onTap,
        );

    return Scaffold(
      backgroundColor: AppConfig.pageBg,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.menu),
          onPressed: widget.onMenu,
        ),
        title: const Text('Me', style: TextStyle(fontSize: 18)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFC21A26), AppConfig.brandRed, AppConfig.brandDark],
              ),
              borderRadius: BorderRadius.circular(22),
              boxShadow: const [
                BoxShadow(color: Color(0x36B30009), blurRadius: 24, offset: Offset(0, 12)),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 24,
                      backgroundColor: Colors.white.withValues(alpha: .16),
                      child: Text(initials,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(p.display,
                              style: const TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                  letterSpacing: -.2)),
                          const SizedBox(height: 2),
                          Text('${p.roleLabel} · ${p.username}',
                              style: const TextStyle(fontSize: 12, color: Color(0xFFF7CCD0))),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: .10),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(children: [
                    _MetaLine(label: 'Zone', value: p.zoneName ?? '-', onDark: true),
                    _MetaLine(label: 'Region', value: p.regionName ?? '-', onDark: true),
                    _MetaLine(label: 'Outlet', value: p.outletName ?? '-', onDark: true),
                    _MetaLine(label: 'Counter Manager', value: p.teamLeaderName ?? '-', onDark: true),
                  ]),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (_reconciliation > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF7ED),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFFDE3C4)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.rule,
                        size: 18, color: Color(0xFFB45309)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '$_reconciliation card(s) in Reconciliation — resolve them on the website',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (widget.profile.role == 'team_leader')
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE8DDDA)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Your team',
                        style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('$_pool',
                                  style: const TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w700)),
                              const Text('Outlet cards',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: AppConfig.muted)),
                            ],
                          ),
                        ),
                        Container(
                          width: 1,
                          height: 34,
                          color: const Color(0xFFE8DDDA),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('$_withReps',
                                  style: const TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w700)),
                              const Text('Issued to reps',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: AppConfig.muted)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          const Text('Inventory',
              style: TextStyle(fontSize: 12, color: AppConfig.muted)),
          if ((_summary.lastIssue ?? 0) > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0F7FF),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFD6E7FB)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.card_giftcard,
                        size: 18, color: Color(0xFF1F6FEB)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'You were given ${_summary.lastIssue} card(s) — ready to scan',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_takenByOthers.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF0F1),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFFFD7D7)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Scanned by someone else (${_takenByOthers.length})',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                    ),
                    const SizedBox(height: 6),
                    ..._takenByOthers.take(4).map(
                          (row) => Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              '${row['iccid']} — ${row['scanned_by'] ?? 'another rep'}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppConfig.muted,
                              ),
                            ),
                          ),
                        ),
                    if (_takenByOthers.length > 4)
                      const Text(
                        '…and more in the website.',
                        style: TextStyle(fontSize: 12, color: AppConfig.muted),
                      ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(left: 6, top: 2, bottom: 2),
            child: Text(
              _summary.scope,
              style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: AppConfig.muted),
            ),
          ),
          Row(children: [
            stat('Assigned', _summary.assigned, accent: AppConfig.brandRed, tint: const Color(0xFFFFF1F2)),
            stat('Remain', _summary.remaining,
                accent: AppConfig.blueAccent, tint: const Color(0xFFEEF4FF),
                onTap: () => _showCardList('Cards in your hand', 'held')),
          ]),
          Row(children: [
            stat('Scanned', _summary.registered, accent: AppConfig.okGreen, tint: const Color(0xFFEDF9F2)),
            stat('Returned', _summary.returned, accent: AppConfig.violetAccent, tint: const Color(0xFFF5F0FF)),
          ]),
          Row(children: [
            stat('Damaged', _summary.damaged, accent: AppConfig.warnAmber, tint: const Color(0xFFFFF7E8)),
            if (_summary.notMine > 0)
              stat('Not mine', _summary.notMine, accent: AppConfig.badRed, tint: const Color(0xFFFFF0F1))
            else
              const Spacer(),
          ]),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE8DDDA)),
            ),
            child: Column(
              children: [
                action(Icons.close, 'Report a damaged card', () => _report('damaged')),
                action(Icons.undo, 'Return a card', () => _report('returned')),
                action(Icons.add_card, 'Request cards', _requestCards),
          if (widget.profile.role == 'team_leader' ||
              widget.profile.role == 'supervisor')
            action(Icons.person_add_alt_1, 'Assign cards to a rep', _assignToRep),
          if (widget.profile.role == 'team_leader' ||
              widget.profile.role == 'supervisor')
            action(Icons.inventory_2_outlined, 'Add uncounted cards to stock',
                _addToStockByScan),
              ],
            ),
          ),
          if (_pendingCards.isNotEmpty || _pendingDeletes.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Text('Waiting for my decision',
                style: TextStyle(fontSize: 12, color: AppConfig.muted)),
            const SizedBox(height: 6),
            ..._pendingCards.map((r) {
              final ids = ((r['identifiers'] as List?) ?? const []).cast<String>();
              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFE8DDDA)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r['kind'] == 'scan'
                          ? (r['kind'] == 'return'
                    ? 'Return ${r['quantity']} card(s)'
                    : 'Approve ${r['quantity']} scanned card(s)')
                          : 'Send ${r['quantity']} card(s)',
                      style: const TextStyle(
                          fontSize: 14.5, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${r['requester_name'] ?? ''} · ${r['outlet_name'] ?? ''}',
                      style: const TextStyle(fontSize: 12, color: AppConfig.muted),
                    ),
                    if ((r['purpose'] as String?)?.isNotEmpty ?? false)
                      Text('Reason: ${r['purpose']}',
                          style: const TextStyle(fontSize: 12)),
                    if (ids.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        ids.take(4).join('\n'),
                        style: const TextStyle(
                            fontFamily: 'monospace', fontSize: 11.5),
                      ),
                      if (ids.length > 4)
                        Text('+ ${ids.length - 4} more',
                            style: const TextStyle(
                                fontSize: 11.5, color: AppConfig.muted)),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        OutlinedButton(
                          onPressed: _busy
                              ? null
                              : () => _reviewCard(r['id'] as String, false),
                          child: const Text('Reject'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          style: FilledButton.styleFrom(
                              backgroundColor: AppConfig.brandRed),
                          onPressed: _busy
                              ? null
                              : () => _reviewCard(r['id'] as String, true),
                          child: const Text('Approve'),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }),
            ..._pendingDeletes.map((r) => Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFE8DDDA)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Delete a scan',
                          style: TextStyle(
                              fontSize: 14.5, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      Text(
                        '${r['iccid'] ?? ''} · ${r['requester_name'] ?? ''} · ${r['outlet_name'] ?? ''}',
                        style: const TextStyle(fontSize: 12, color: AppConfig.muted),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          FilledButton(
                            style: FilledButton.styleFrom(
                                backgroundColor: AppConfig.brandRed),
                            onPressed: _busy
                                ? null
                                : () => _reviewDelete(r['id'] as String, true),
                            child: const Text('Approve'),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            onPressed: _busy
                                ? null
                                : () => _reviewDelete(r['id'] as String, false),
                            child: const Text('Reject'),
                          ),
                        ],
                      ),
                    ],
                  ),
                )),
          ],
          if (_requests.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Text('My requests',
                style: TextStyle(fontSize: 12, color: AppConfig.muted)),
            const SizedBox(height: 6),
            ..._requests.map((r) {
              final status = (r['status'] as String?) ?? 'pending';
              final pending = status == 'pending';
              final qty = r['quantity'];
              final ids = ((r['identifiers'] as List?) ?? const []).cast<String>();
              final colour = status == 'approved'
                  ? const Color(0xFF15803D)
                  : status == 'rejected'
                      ? AppConfig.brandRed
                      : AppConfig.muted;
              final when = r['reviewed_at'] != null
                  ? DateFormat('d MMM, HH:mm')
                      .format(DateTime.parse(r['reviewed_at'] as String).toLocal())
                  : '';

              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFE8DDDA)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            r['kind'] == 'scan'
                                ? 'Approve $qty scanned card(s)'
                                : 'Order $qty card(s)',
                            style: const TextStyle(fontSize: 13.5),
                          ),
                        ),
                        Text(status,
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: colour)),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (r['purpose'] != null) r['purpose'] as String,
                        if (r['reviewer_name'] != null)
                          'by ${r['reviewer_name']}',
                        if (when.isNotEmpty) when,
                        if (r['reject_reason'] != null) r['reject_reason'] as String,
                      ].join(' · '),
                      style: const TextStyle(
                          fontSize: 11.5, color: AppConfig.muted),
                    ),
                    if (ids.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Cards: ${ids.take(3).join(', ')}${ids.length > 3 ? ' +${ids.length - 3} more' : ''}',
                          style: const TextStyle(
                              fontFamily: 'monospace', fontSize: 11.5),
                        ),
                      ),
                    if (((r['note'] as String?) ?? '').isNotEmpty)
                      Text(
                        'Note: ${r['note']}',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    if (pending && r['kind'] != 'scan')
                      const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text(
                          'Your counter manager assigns these from the website',
                          style: TextStyle(fontSize: 11.5, color: AppConfig.muted),
                        ),
                      ),
                    if (pending)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: _busy ? null : () => _cancel(r),
                          child: const Text('Withdraw'),
                        ),
                      ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }
}

class RecordsTab extends StatefulWidget {
  const RecordsTab({
    super.key,
    required this.profile,
    required this.onMenu,
    required this.pending,
  });

  final Profile profile;
  final VoidCallback onMenu;
  final int pending;

  @override
  State<RecordsTab> createState() => _RecordsTabState();
}

class _RecordsTabState extends State<RecordsTab> {
  final _search = TextEditingController();
  List<ScanRecord> _all = [];
  bool _loading = true;
  bool _pulling = false;

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
    _load();
    // Opening Records also fetches anything recorded elsewhere (website, another
    // phone) so the list matches the office without a manual step.
    unawaited(_pullFromServer(silent: true));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Downloads records this user may see and merges them in.
  Future<void> _pullFromServer({bool silent = false}) async {
    if (_pulling) return;
    _pulling = true;
    try {
      final downloaded = await SyncService.instance.pullNow();
      if (downloaded > 0) await _load();
      if (!mounted || silent) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(downloaded == 0
              ? 'Nothing new to download'
              : 'Downloaded $downloaded record(s)'),
        ));
    } finally {
      _pulling = false;
    }
  }

  Future<void> _load() async {
    final rows = await RecordStore.instance.all();
    if (!mounted) return;
    setState(() {
      _all = rows;
      _loading = false;
    });
  }

  List<ScanRecord> get _filtered {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return _all;
    return _all
        .where((r) =>
            r.fullName.toLowerCase().contains(q) ||
            r.iccid.contains(q) ||
            r.primary.contains(q) ||
            r.secondary.contains(q))
        .toList();
  }

  /// Groups by calendar day, newest first.
  Map<DateTime, List<ScanRecord>> get _byDay {
    final map = <DateTime, List<ScanRecord>>{};
    for (final r in _filtered) {
      final d = DateTime(r.createdAt.year, r.createdAt.month, r.createdAt.day);
      map.putIfAbsent(d, () => []).add(r);
    }
    return map;
  }

  String _dayLabel(DateTime d) {
    final today = DateTime.now();
    final t0 = DateTime(today.year, today.month, today.day);
    final diff = t0.difference(d).inDays;
    final fmt = DateFormat('d MMM');
    if (diff == 0) return 'Today - ${fmt.format(d)}';
    if (diff == 1) return 'Yesterday - ${fmt.format(d)}';
    return fmt.format(d);
  }

  /// Long-press on a record: offer to share it or copy it.
  ///
  /// The shared text is the four lines people paste into WhatsApp — ICCID,
  /// name, primary, backup — with no labels.
  Future<void> _showShareSheet(ScanRecord record) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(record.fullName,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(record.iccid,
                  style: const TextStyle(fontSize: 12.5, fontFamily: 'monospace')),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.share_outlined),
              title: const Text('Share'),
              subtitle: const Text('WhatsApp, Messages, email…'),
              onTap: () async {
                Navigator.pop(ctx);
                await SharePlus.instance
                    .share(ShareParams(text: buildShareText(record)));
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy_all_outlined),
              title: const Text('Copy'),
              subtitle: const Text('The same four lines, to the clipboard'),
              onTap: () async {
                Navigator.pop(ctx);
                await Clipboard.setData(
                    ClipboardData(text: buildShareText(record)));
                if (!mounted) return;
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(const SnackBar(content: Text('Record copied')));
              },
            ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  /// The signed-in user records every row in this list, so the report's
  /// "Sales Rep" column is always them.
  String get _repName => widget.profile.display;

  /// Styled Excel export matching the team's existing report layout:
  ///   No | Name | Sales Rep | ICC ID | Golis Num | Amtel Num | Status | plan
  /// Dark blue header, white bold text, thin bottom borders, centred IDs.
  /// "Status" and "plan" are left empty on purpose: they are filled in after
  /// export, and inventing values would be worse than a blank cell.
  Future<void> _export() async {
    final rows = _filtered;
    if (rows.isEmpty) return;

    final bytes = buildCustomersWorkbook(rows, _repName);
    if (bytes == null) return;

    final dir = await getTemporaryDirectory();
    final file = File(p.join(dir.path,
        'customers_${DateFormat('dd_MMMM').format(DateTime.now())}.xlsx'));
    await file.writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(ShareParams(
      files: [XFile(file.path)],
      text: 'Customer records',
    ));
  }

  @override
  Widget build(BuildContext context) {
    final days = _byDay;
    return Scaffold(
      backgroundColor: AppConfig.pageBg,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.menu),
          onPressed: widget.onMenu,
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Records', style: TextStyle(fontSize: 20)),
            Text('${_all.length} records | ${widget.pending} pending',
                style: const TextStyle(
                    fontSize: 11.5, color: AppConfig.muted)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Download records from the server',
            icon: const Icon(Icons.cloud_download_outlined),
            onPressed: _pulling ? null : _pullFromServer,
          ),
          IconButton(
            tooltip: 'Export',
            icon: const Icon(Icons.file_download_outlined),
            onPressed: _export,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () async {
                await SyncService.instance.syncNow();
                await _load();
              },
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
                children: [
                  TextField(
                    controller: _search,
                    decoration: InputDecoration(
                      hintText: 'Search name, ICCID or number',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      filled: true,
                      fillColor: Colors.white,
                      contentPadding: const EdgeInsets.symmetric(vertical: 4),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFFE8DDDA)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFFE8DDDA)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (days.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 60),
                      child: Center(
                        child: Text('No records yet.\nScan a SIM to start.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: AppConfig.muted)),
                      ),
                    ),
                  for (final day in days.keys.toList()..sort((a, b) => b.compareTo(a)))
                    _DayGroup(
                      label: _dayLabel(day),
                      records: days[day]!,
                      onShare: _showShareSheet,
                      onTap: (r) async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => RecordDetailPage(recordId: r.id!)),
                        );
                        await _load();
                      },
                    ),
                ],
              ),
            ),
    );
  }
}

class _DayGroup extends StatelessWidget {
  const _DayGroup({
    required this.label,
    required this.records,
    required this.onTap,
    required this.onShare,
  });

  final String label;
  final List<ScanRecord> records;
  final void Function(ScanRecord) onTap;
  final void Function(ScanRecord) onShare;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 8),
          child: Row(
            children: [
              Text(label,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w700)),
              const Spacer(),
              Text('${records.length} SIM${records.length == 1 ? '' : 's'}',
                  style: const TextStyle(
                      fontSize: 11.5, color: AppConfig.muted)),
            ],
          ),
        ),
        const Divider(height: 1, color: Color(0xFFE8DDDA)),
        const SizedBox(height: 10),
        for (var i = 0; i < records.length; i++)
          _TimelineEntry(
            record: records[i],
            first: i == 0,
            last: i == records.length - 1,
            onTap: () => onTap(records[i]),
            onLongPress: () => onShare(records[i]),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _TimelineEntry extends StatelessWidget {
  const _TimelineEntry({
    required this.record,
    required this.first,
    required this.last,
    required this.onTap,
    required this.onLongPress,
  });

  final ScanRecord record;
  final bool first;
  final bool last;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final time = DateFormat('HH:mm').format(record.createdAt);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 48,
            child: Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(time,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                      fontSize: 11.5, color: AppConfig.muted)),
            ),
          ),
          SizedBox(
            width: 28,
            child: CustomPaint(
              painter: _RailPainter(
                color: _statusColor(record.state),
                first: first,
                last: last,
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Material(
                color: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: const BorderSide(color: AppConfig.line),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onTap,
                  onLongPress: onLongPress,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(record.fullName,
                                  style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600)),
                              const SizedBox(height: 3),
                              Text(record.iccid,
                                  style: const TextStyle(
                                      fontSize: 12.5,
                                      color: AppConfig.muted,
                                      fontFamily: 'monospace')),
                              const SizedBox(height: 3),
                              Text('${record.primary}  |  ${record.secondary}',
                                  style: const TextStyle(
                                      fontSize: 11.5,
                                      color: Color(0xFF655A60))),
                            ],
                          ),
                        ),
                        _StatusChip(state: record.state),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RailPainter extends CustomPainter {
  _RailPainter({required this.color, required this.first, required this.last});
  final Color color;
  final bool first;
  final bool last;

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width / 2;
    final paint = Paint()
      ..color = AppConfig.rail
      ..strokeWidth = 2.5;
    final top = first ? 22.0 : 0.0;
    final bottom = last ? size.height - 16 : size.height;
    canvas.drawLine(Offset(x, top), Offset(x, bottom), paint);

    canvas.drawCircle(Offset(x, 22), 6, Paint()..color = Colors.white);
    canvas.drawCircle(Offset(x, 22), 4.5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _RailPainter old) =>
      old.color != color || old.first != first || old.last != last;
}

Color _statusColor(SyncState s) => switch (s) {
      SyncState.synced => AppConfig.okGreen,
      SyncState.duplicate => AppConfig.badRed,
      SyncState.failed => AppConfig.warnAmber,
      SyncState.pending => AppConfig.warnAmber,
    };

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.state});
  final SyncState state;

  @override
  Widget build(BuildContext context) {
    final (label, bg, fg) = switch (state) {
      SyncState.synced => ('', Colors.transparent, AppConfig.okGreen),
      SyncState.duplicate => (
          'duplicate',
          const Color(0xFFFDECEE),
          AppConfig.badRed
        ),
      SyncState.failed => (
          'retry',
          const Color(0xFFFFF7E6),
          const Color(0xFF9A6A00)
        ),
      SyncState.pending => (
          'pending',
          const Color(0xFFFFF7E6),
          const Color(0xFF9A6A00)
        ),
    };

    if (label.isEmpty) {
      return Container(
        width: 14,
        height: 14,
        decoration: const BoxDecoration(
            color: AppConfig.okGreen, shape: BoxShape.circle),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(label, style: TextStyle(fontSize: 11, color: fg)),
      ]),
    );
  }
}

// =============================================================================
// record detail / edit
// =============================================================================

class RecordDetailPage extends StatefulWidget {
  const RecordDetailPage({super.key, required this.recordId});
  final int recordId;

  @override
  State<RecordDetailPage> createState() => _RecordDetailPageState();
}

class _RecordDetailPageState extends State<RecordDetailPage> {
  final _formKey = GlobalKey<FormState>();
  ScanRecord? _record;
  late TextEditingController _iccid;
  late TextEditingController _name;
  late TextEditingController _primary;
  late TextEditingController _secondary;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _iccid = TextEditingController();
    _name = TextEditingController();
    _primary = TextEditingController();
    _secondary = TextEditingController();
    _load();
  }

  @override
  void dispose() {
    _iccid.dispose();
    _name.dispose();
    _primary.dispose();
    _secondary.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final r = await RecordStore.instance.byId(widget.recordId);
    if (!mounted || r == null) return;
    setState(() {
      _record = r;
      _iccid.text = r.iccid;
      _name.text = r.fullName;
      _primary.text = r.primary;
      _secondary.text = r.secondary;
    });
  }

  Future<void> _rescan() async {
    final rec = _record;
    if (rec == null) {
      setState(() => _error = recordLockedMessage);
      return;
    }
    final blocked = recordEditBlockedReason(rec);
    if (blocked != null) {
      setState(() => _error = blocked);
      return;
    }
    final value = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const _RescanPage()),
    );
    if (value == null || !mounted) return;
    // The window can close while the scanner is open.
    final lateBlocked = recordEditBlockedReason(rec);
    if (lateBlocked != null) {
      setState(() => _error = lateBlocked);
      return;
    }
    setState(() => _iccid.text = value);
  }

  /// Call button for a phone number, shown beside the copy button.
  Widget _callField(String label, String Function() read) => IconButton(
        tooltip: 'Call $label',
        icon: const Icon(Icons.call, size: 18, color: AppConfig.brandRed),
        onPressed: () async {
          final number = read();
          if (number.isEmpty) return;
          final uri = Uri(scheme: 'tel', path: number);
          if (!await launchUrl(uri)) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Could not open the dialer')),
              );
            }
          }
        },
      );

  /// Copy button beside a field in the detail screen.
  Widget _copyField(String label, String Function() read) => IconButton(
        tooltip: 'Copy $label',
        icon: const Icon(Icons.copy, size: 18),
        onPressed: () async {
          await Clipboard.setData(ClipboardData(text: read()));
          if (!mounted) return;
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text('$label copied')));
        },
      );

  Future<void> _update() async {
    final rec = _record!;
    // The UI is disabled when locked, but never trust it: the handler checks.
    final blocked = recordEditBlockedReason(rec);
    if (blocked != null) {
      setState(() => _error = blocked);
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final updated = rec.copyWith(
      iccid: Validators.digits(_iccid.text),
      fullName: _name.text.trim(),
      primary: Validators.digits(_primary.text),
      secondary: Validators.digits(_secondary.text),
    );


    setState(() {
      _busy = true;
      _error = null;
    });

    final result = await saveRecordEdit(
      original: rec,
      edited: updated,
      writeLocal: (record) => RecordStore.instance.update(record),
      writeServer: (fields) => Supabase.instance.client
          .from('scans')
          .update(fields)
          .eq('id', rec.serverId!),
    );

    if (!mounted) return;
    switch (result.status) {
      case RecordSaveStatus.saved:
        if (rec.state == SyncState.pending || rec.state == SyncState.failed) {
          SyncService.instance.pushSoon();
        }
        Navigator.pop(context, true);
      case RecordSaveStatus.locked:
        setState(() {
          _busy = false;
          _error = result.error?.toString() ?? recordLockedMessage;
        });
        await _load();
      case RecordSaveStatus.serverRejected:
        final error = result.error;
        setState(() {
          _busy = false;
          _error = error is PostgrestException && error.code == '23505'
              ? 'That ICCID is already registered.'
              : 'The office rejected this change. Nothing was changed on this phone.';
        });
        await _load();
      case RecordSaveStatus.localRejected:
        setState(() {
          _busy = false;
          _error = 'Could not save this change on the phone.';
        });
        await _load();
    }
  }

  Future<void> _delete() async {
    final rec = _record!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete this record?'),
        content: Text('${rec.iccid}\n\nThis cannot be undone on this phone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    await RecordStore.instance.delete(rec.id!);
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final rec = _record;
    if (rec == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final synced = rec.state == SyncState.synced;
    final canEdit = canEditRecord(rec);

    return Scaffold(
      backgroundColor: AppConfig.pageBg,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Record', style: TextStyle(fontSize: 18)),
            Text(
              synced ? 'Uploaded to the office' : 'Saved on this phone',
              style: const TextStyle(fontSize: 11.5, color: AppConfig.muted),
            ),
          ],
        ),
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 28),
          children: [
            _StatusStrip(state: rec.state),
            const SizedBox(height: 16),
            if (!canEdit) ...[
              const _Banner(
                  text: recordLockedMessage, tone: _BannerTone.warn),
              const SizedBox(height: 14),
            ],
            if (_error != null) ...[
              _Banner(text: _error!, tone: _BannerTone.error),
              const SizedBox(height: 14),
            ],
            _LabeledField(
              label: 'ICCID',
              controller: _iccid,
              keyboard: TextInputType.number,
              enabled: canEdit,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _copyField('ICCID', () => Validators.digits(_iccid.text)),
                  IconButton(
                    tooltip: canEdit ? 'Scan again' : 'Locked after 24 hours',
                    icon: const Icon(Icons.qr_code_scanner, size: 20),
                    onPressed: canEdit ? _rescan : null,
                  ),
                ],
              ),
              validator: (v) => Validators.iccid(v ?? ''),
            ),
            _LabeledField(
              label: 'Customer name',
              controller: _name,
              enabled: canEdit,
              trailing: _copyField('Name', () => _name.text.trim()),
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Enter the customer name' : null,
            ),
            _LabeledField(
              label: 'Primary number (Amtel)',
              controller: _primary,
              keyboard: TextInputType.phone,
              enabled: canEdit,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _copyField('Primary number', () => Validators.digits(_primary.text)),
                  _callField('primary number', () => Validators.digits(_primary.text)),
                ],
              ),
              validator: (v) => Validators.primary(v ?? ''),
            ),
            _LabeledField(
              label: 'Backup number (Golis/Hormuud/Telesom)',
              controller: _secondary,
              keyboard: TextInputType.phone,
              enabled: canEdit,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _copyField('Backup number', () => Validators.digits(_secondary.text)),
                  _callField('backup number', () => Validators.digits(_secondary.text)),
                ],
              ),
              validator: (v) => Validators.secondary(v ?? ''),
            ),
            const SizedBox(height: 4),
            _MetaLine(
                label: 'Recorded',
                value: rec.createdAtKnown
                    ? DateFormat('d MMM yyyy, HH:mm').format(rec.createdAt)
                    : 'Unknown'),
            if (canRequestDelete(rec))
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppConfig.brandRed,
                    side: const BorderSide(color: Color(0xFFE8DDDA)),
                  ),
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: const Text('Request delete (24h, needs approval)'),
                  onPressed: _busy
                      ? null
                      : () async {
                          // Captured before any await.
                          final messenger = ScaffoldMessenger.of(context);
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (dialogContext) => AlertDialog(
                              title: const Text('Request deletion'),
                              content: const Text(
                                  'Your counter manager must approve. The card returns to your stock.'),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(dialogContext, false),
                                  child: const Text('Cancel'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(dialogContext, true),
                                  style: FilledButton.styleFrom(
                                      backgroundColor: AppConfig.brandRed),
                                  child: const Text('Send request'),
                                ),
                              ],
                            ),
                          );
                          if (ok != true) return;

                          try {
                            await StockService.instance.requestScanDelete(rec.serverId!);
                            messenger.showSnackBar(
                              const SnackBar(content: Text('Request sent to your counter manager')),
                            );
                          } catch (error) {
                            messenger.showSnackBar(
                              SnackBar(
                                  content: Text(error
                                      .toString()
                                      .replaceFirst('Exception: ', ''))),
                            );
                          }
                        },
                ),
              ),
            const SizedBox(height: 18),
            SizedBox(
              height: 54,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppConfig.brandRed,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: _busy || !canEdit ? null : _update,
                child: _busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Text('Update',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600)),
              ),
            ),
            if (!synced) ...[
              const SizedBox(height: 10),
              SizedBox(
                height: 54,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: Colors.white,
                    side: const BorderSide(color: Color(0xFFF0CDD0)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: _busy ? null : _delete,
                  icon: const Icon(Icons.delete_outline,
                      color: AppConfig.brandRed, size: 20),
                  label: const Text('Delete record',
                      style: TextStyle(
                          color: AppConfig.brandRed,
                          fontSize: 15,
                          fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(height: 8),
              const Center(
                child: Text('Only possible until it uploads.',
                    style: TextStyle(fontSize: 12, color: AppConfig.muted)),
              ),
            ] else ...[
              const SizedBox(height: 10),
              const Center(
                child: Text('No delete: the office keeps this record.',
                    style: TextStyle(fontSize: 12, color: AppConfig.muted)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatusStrip extends StatelessWidget {
  const _StatusStrip({required this.state});
  final SyncState state;

  @override
  Widget build(BuildContext context) {
    final (title, sub, colour, bg, icon) = switch (state) {
      SyncState.synced => (
          'Uploaded',
          'Saved by the office; edit it there',
          AppConfig.okGreen,
          const Color(0xFFEDF9F2),
          Icons.cloud_done_outlined
        ),
      SyncState.duplicate => (
          'Duplicate',
          'This SIM is already registered in the system',
          AppConfig.badRed,
          const Color(0xFFFFF0F1),
          Icons.content_copy_outlined
        ),
      SyncState.failed => (
          'Waiting to upload',
          'Last attempt failed; will retry when online',
          AppConfig.warnAmber,
          const Color(0xFFFFF7E8),
          Icons.sync_problem_outlined
        ),
      SyncState.pending => (
          'Waiting to upload',
          'Will send automatically when online',
          AppConfig.warnAmber,
          const Color(0xFFFFF7E8),
          Icons.schedule_outlined
        ),
    };

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colour.withValues(alpha: .20)),
      ),
      child: Row(children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: colour.withValues(alpha: .12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, size: 19, color: colour),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: const TextStyle(
                      fontSize: 14.5, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(sub,
                  style:
                      const TextStyle(fontSize: 11.5, color: AppConfig.muted)),
            ],
          ),
        ),
      ]),
    );
  }
}

class _MetaLine extends StatelessWidget {
  const _MetaLine({required this.label, required this.value, this.onDark = false});
  final String label;
  final String value;
  final bool onDark;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 92,
              child: Text(label,
                  style: TextStyle(
                      fontSize: 11.5,
                      color: onDark ? const Color(0xFFF1C4C8) : AppConfig.muted)),
            ),
            Expanded(
              child: Text(value,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: onDark ? FontWeight.w600 : FontWeight.w500,
                      color: onDark ? Colors.white : AppConfig.ink)),
            ),
          ],
        ),
      );
}

// =============================================================================
// settings
// =============================================================================

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.profile});
  final Profile profile;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _message;
  bool _ok = true;

  @override
  void initState() {
    super.initState();
    appLock.addListener(_appLockChanged);
  }

  void _appLockChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    appLock.removeListener(_appLockChanged);
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _changePassword() async {
    if (_next.text != _confirm.text) {
      setState(() {
        _message = 'The new passwords do not match.';
        _ok = false;
      });
      return;
    }
    if (_next.text.length < 8) {
      setState(() {
        _message = 'Use at least 8 characters.';
        _ok = false;
      });
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await AuthService.instance
          .changePassword(_current.text, _next.text);
      _current.clear();
      _next.clear();
      _confirm.clear();
      setState(() {
        _message = 'Password changed. Use it next time you sign in.';
        _ok = true;
      });
    } catch (e) {
      setState(() {
        _message = e.toString().replaceFirst('Exception: ', '');
        _ok = false;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------------- app lock --
  Future<String?> _askPin(String title, {bool confirm = false}) async {
    final a = TextEditingController();
    final b = TextEditingController();
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: a,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: const InputDecoration(labelText: 'PIN (4–6 digits)', counterText: ''),
            ),
            if (confirm)
              TextField(
                controller: b,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(labelText: 'Repeat PIN', counterText: ''),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, confirm ? '${a.text}\n${b.text}' : a.text), child: const Text('OK')),
        ],
      ),
    );
    a.dispose();
    b.dispose();
    return res;
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _toggleAppLock(bool on) async {
    if (on) {
      if (!appLock.pinIsSet) {
        final v = await _askPin('Set app PIN', confirm: true);
        if (v == null) return;
        final parts = v.split('\n');
        final err = await appLock.setPin(parts[0].trim(), parts[1].trim());
        if (err != null) {
          _say(err);
          return;
        }
      }
      await appLock.setEnabled(true);
      _say('PIN lock is on.');
    } else {
      final pin = await _askPin('Enter your PIN to turn off app lock');
      if (pin == null) return;
      if (!await appLock.unlockWithPin(pin.trim())) {
        _say('Wrong PIN — app lock is still on.');
        return;
      }
      await appLock.setEnabled(false);
      _say('PIN lock is off.');
    }
  }

  Future<void> _changeAppPin() async {
    final old = await _askPin('Current PIN');
    if (old == null) return;
    final v = await _askPin('New PIN', confirm: true);
    if (v == null) return;
    final parts = v.split('\n');
    final err = await appLock.setPin(parts[0].trim(), parts[1].trim(), oldPin: old.trim());
    _say(err ?? 'PIN changed.');
  }

  Future<void> _toggleBiometric(bool on) async {
    if (on) {
      final ok = await appLock.deviceSupportsBiometric();
      if (!ok) {
        _say('This phone has no fingerprint or face unlock set up.');
        return;
      }
    }
    await appLock.setBiometric(on);
  }

  Future<void> _checkUpdate() async {
    final wants = await showUpdateCheckDialog(context);
    if (!mounted || !wants) return;
    await runUpdateAfterCheck(context);
  }
  @override
  Widget build(BuildContext context) {
    final messenger = ScaffoldMessenger.of(context);
    final p = widget.profile;
    return Scaffold(
      backgroundColor: AppConfig.pageBg,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0,
        title: const Text('Settings', style: TextStyle(fontSize: 18)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppConfig.line)),
            child: Column(children: [
              _MetaLine(label: 'Name', value: p.display),
              _MetaLine(label: 'Username', value: p.username),
              _MetaLine(label: 'Role', value: p.roleLabel),
              _MetaLine(label: 'Zone', value: p.zoneName ?? '-'),
              _MetaLine(label: 'Region', value: p.regionName ?? '-'),
              _MetaLine(label: 'Outlet', value: p.outletName ?? '-'),
              _MetaLine(label: 'Counter Manager', value: p.teamLeaderName ?? '-'),
            ]),
          ),
          const SizedBox(height: 18),
          const Text('Change password',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppConfig.ink)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppConfig.line)),
            child: Column(children: [
              if (_message != null) ...[
                _Banner(
                    text: _message!,
                    tone: _ok ? _BannerTone.ok : _BannerTone.error),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _current,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Current password'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _next,
                obscureText: true,
                decoration: const InputDecoration(
                    labelText: 'New password', helperText: 'At least 8 characters'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _confirm,
                obscureText: true,
                decoration:
                    const InputDecoration(labelText: 'Repeat the new password'),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppConfig.brandRed,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: _busy ? null : _changePassword,
                  child: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Text('Change password'),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 18),
          ListTile(
            tileColor: Colors.white,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: AppConfig.line)),
            leading: const Icon(Icons.sync),
            title: const Text('Sync now'),
            subtitle: const Text('Upload pending scans and download new ones'),
            onTap: () async {
              await SyncService.instance.syncNow();
              if (!mounted) return;
              messenger.showSnackBar(
                const SnackBar(content: Text('Sync finished')),
              );
            },
          ),
          const SizedBox(height: 18),
          const Text('App update',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppConfig.ink)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppConfig.line)),
            child: ListTile(
              leading: const Icon(Icons.system_update_alt),
              title: const Text('Check for updates'),
              subtitle: const Text(
                  'Compare the installed version with the latest GitHub release'),
              onTap: _checkUpdate,
            ),
          ),
          const SizedBox(height: 18),
          const Text('App lock',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppConfig.ink)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(vertical: 4),
            decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppConfig.line)),
            child: Column(children: [
              SwitchListTile(
                secondary: const Icon(Icons.lock_outline),
                title: const Text('PIN lock'),
                subtitle: const Text('Ask for a PIN when opening the app'),
                value: appLock.enabled,
                onChanged: _busy ? null : _toggleAppLock,
              ),
              if (appLock.enabled) ...[
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.password),
                  title: const Text('Change PIN'),
                  onTap: _changeAppPin,
                ),
                ListTile(
                  leading: const Icon(Icons.timer_outlined),
                  title: const Text('Lock after'),
                  trailing: DropdownButton<int>(
                    value: appLock.delayMinutes,
                    underline: const SizedBox.shrink(),
                    items: appLockDelayChoices
                        .map((m) => DropdownMenuItem<int>(
                              value: m,
                              child: Text(appLockDelayLabel(m)),
                            ))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) appLock.setDelay(v);
                    },
                  ),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.fingerprint),
                  title: const Text('Unlock with fingerprint / face'),
                  value: appLock.biometricEnabled,
                  onChanged: _toggleBiometric,
                ),
                ListTile(
                  leading: const Icon(Icons.lock),
                  title: const Text('Lock now'),
                  onTap: () => appLock.lockNow(),
                ),
              ],
            ]),
          ),
        ],
      ),
    );
  }
}




// =============================================================================
// excel export
// =============================================================================

/// Builds the styled "Customers" workbook, matching the team's existing report:
///
///   No | Name | Sales Rep | ICC ID | Golis Num | Amtel Num | Status | plan
///
/// Dark blue header, white bold text, thin bottom borders, centred IDs.
/// "Status" and "plan" are left empty on purpose: they are filled in after
/// export, and inventing values would be worse than a blank cell.
///
/// Kept out of the widget so it can be tested without a device -- the styling is
/// the part that is easy to get silently wrong.
List<int>? buildCustomersWorkbook(List<ScanRecord> rows, String repName) {
  final excel = xls.Excel.createExcel();
  final sheet = excel['Customers'];

  // Drop the workbook's default empty sheet and make Customers the first thing
  // the file opens on -- an empty 'Sheet1' in front of the report looks broken.
  if (excel.tables.containsKey('Sheet1')) excel.delete('Sheet1');
  excel.setDefaultSheet('Customers');

  const headers = <String>[
    'No',
    'Name',
    'Sales Rep',
    'ICC ID',
    'Golis Num',
    'Amtel Num',
    'Status',
    'plan',
  ];
  const widths = <double>[6, 34, 28, 16, 16, 16, 12, 10];
  for (var i = 0; i < widths.length; i++) {
    sheet.setColumnWidth(i, widths[i]);
  }

  final headerStyle = xls.CellStyle(
    bold: true,
    fontSize: 11,
    fontColorHex: xls.ExcelColor.white,
    backgroundColorHex: xls.ExcelColor.fromHexString('FF1F4E78'),
    horizontalAlign: xls.HorizontalAlign.Center,
    verticalAlign: xls.VerticalAlign.Center,
    bottomBorder: xls.Border(borderStyle: xls.BorderStyle.Thin),
  );

  sheet.appendRow(headers.map<xls.CellValue>(xls.TextCellValue.new).toList());
  sheet.setRowHeight(0, 24);
  for (var c = 0; c < headers.length; c++) {
    sheet
        .cell(xls.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 0))
        .cellStyle = headerStyle;
  }

  final bodyBorder = xls.Border(borderStyle: xls.BorderStyle.Thin);
  final centered = xls.CellStyle(
    fontSize: 11,
    horizontalAlign: xls.HorizontalAlign.Center,
    bottomBorder: bodyBorder,
  );
  final left = xls.CellStyle(
    fontSize: 11,
    horizontalAlign: xls.HorizontalAlign.Left,
    bottomBorder: bodyBorder,
  );

  for (var i = 0; i < rows.length; i++) {
    final r = rows[i];
    sheet.appendRow([
      xls.IntCellValue(i + 1),
      xls.TextCellValue(r.fullName),
      xls.TextCellValue(repName),
      xls.TextCellValue(r.iccid),
      xls.TextCellValue(r.secondary),
      xls.TextCellValue(r.primary),
      xls.TextCellValue(''),
      xls.TextCellValue(''),
    ]);

    final rowIndex = i + 1;
    // Centred: No, ICC ID, Golis, Amtel, Status, plan. Left: Name, Sales Rep.
    for (var c = 0; c < headers.length; c++) {
      final style = (c == 1 || c == 2) ? left : centered;
      sheet
          .cell(xls.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: rowIndex))
          .cellStyle = style;
    }
  }

  return excel.save();
}

