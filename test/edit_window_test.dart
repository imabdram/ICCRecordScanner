// The 24-hour edit window for saved records.
//
// ICCID and customer details share one window. The boundary is closed: at
// exactly 24 hours the record is already locked.
import 'package:flutter_test/flutter_test.dart';
import 'package:icc_record_scanner/main.dart';

void main() {
  final created = DateTime.utc(2026, 12, 19, 10);
  const originalIccid = '89252637900008241609';
  const otherIccid = '89252637900011410043';

  ScanRecord saved({
    DateTime? createdAt,
    bool createdAtKnown = true,
    SyncState state = SyncState.pending,
    String? serverId,
    String iccid = originalIccid,
  }) =>
      ScanRecord(
        id: 1,
        iccid: iccid,
        fullName: 'Test Customer',
        primary: '0716736063',
        secondary: '0905736063',
        createdAt: createdAt ?? created,
        createdAtKnown: createdAtKnown,
        state: state,
        serverId: serverId,
      );

  group('24-hour edit window', () {
    test('ICCID edit at 23 hours 59 minutes is allowed', () {
      expect(
        canEditRecord(saved(),
            now: created.add(const Duration(hours: 23, minutes: 59))),
        isTrue,
      );
    });

    test('ICCID edit at exactly 24 hours is locked', () {
      expect(
        canEditRecord(saved(), now: created.add(const Duration(hours: 24))),
        isFalse,
      );
    });

    test('ICCID edit after 24 hours is locked', () {
      expect(
        canEditRecord(saved(),
            now: created.add(const Duration(hours: 24, minutes: 1))),
        isFalse,
      );
    });

    test('customer edit after 24 hours is locked', () {
      expect(
        recordEditBlockedReason(saved(),
            now: created.add(const Duration(hours: 25))),
        recordLockedMessage,
      );
    });

    test('rescan after 24 hours is rejected by the shared guard', () {
      // The rescan button and _rescan() both use these two helpers.
      final record = saved();
      final now = created.add(const Duration(hours: 24));
      expect(canEditRecord(record, now: now), isFalse);
      expect(recordEditBlockedReason(record, now: now), recordLockedMessage);
    });

    test('missing or malformed timestamps lock instead of granting time', () {
      expect(canEditRecord(saved(createdAtKnown: false)), isFalse);
      expect(parseStoredDate(null), isNull);
      expect(parseStoredDate(''), isNull);
      expect(parseStoredDate('not a date'), isNull);
    });

    test('a future timestamp is locked rather than trusted', () {
      expect(
        canEditRecord(saved(),
            now: created.subtract(const Duration(minutes: 1))),
        isFalse,
      );
    });

    test('UTC and local times for the same instant agree', () {
      final record = saved(createdAt: created);
      final localNow = created.add(const Duration(hours: 23)).toLocal();
      expect(canEditRecord(record, now: localNow), isTrue);
    });
  });

  group('delete request', () {
    test('keeps the existing 24-hour, server-backed rule', () {
      final uploaded = saved(serverId: 'server-1');
      expect(
          canRequestDelete(uploaded,
              now: created.add(const Duration(hours: 23))),
          isTrue);
      expect(
          canRequestDelete(uploaded,
              now: created.add(const Duration(hours: 24))),
          isFalse);
      expect(
          canRequestDelete(saved(), now: created.add(const Duration(hours: 1))),
          isFalse);
    });
  });

  group('synced updates', () {
    test('a rejected server ICCID update leaves the local ICCID unchanged',
        () async {
      final original = saved(state: SyncState.synced, serverId: 'server-1');
      final edited = original.copyWith(iccid: otherIccid);
      var local = original;
      var serverCalls = 0;
      Map<String, Object?>? sent;

      final result = await saveRecordEdit(
        original: original,
        edited: edited,
        now: created.add(const Duration(hours: 1)),
        writeLocal: (record) async => local = record,
        writeServer: (fields) async {
          serverCalls += 1;
          sent = fields;
          throw Exception('rejected by the office');
        },
      );

      expect(result.status, RecordSaveStatus.serverRejected);
      expect(local.iccid, originalIccid);
      expect(serverCalls, 1);
      expect(sent?['iccid'], otherIccid);
    });

    test('an ICCID change is sent with the ICCID, not as customer-only', () {
      final original = saved();
      final edited =
          original.copyWith(iccid: otherIccid, fullName: 'Changed Customer');
      final fields = serverFieldsFor(original, edited);

      expect(fields['iccid'], otherIccid);
      expect(fields['customer_name'], 'Changed Customer');
    });

    test('a customer-only edit does not send the ICCID', () {
      final original = saved();
      final edited = original.copyWith(fullName: 'Changed Customer');
      final fields = serverFieldsFor(original, edited);

      expect(fields.containsKey('iccid'), isFalse);
      expect(fields['customer_name'], 'Changed Customer');
    });

    test('a locked record is not written locally or remotely', () async {
      final original = saved(state: SyncState.synced, serverId: 'server-1');
      var localCalls = 0;
      var serverCalls = 0;

      final result = await saveRecordEdit(
        original: original,
        edited: original.copyWith(fullName: 'Too late'),
        now: created.add(const Duration(hours: 24)),
        writeLocal: (_) async => localCalls += 1,
        writeServer: (_) async => serverCalls += 1,
      );

      expect(result.status, RecordSaveStatus.locked);
      expect(localCalls, 0);
      expect(serverCalls, 0);
    });

    test('a synced edit writes the server before the local row', () async {
      final original = saved(state: SyncState.synced, serverId: 'server-1');
      final order = <String>[];

      final result = await saveRecordEdit(
        original: original,
        edited: original.copyWith(fullName: 'Changed Customer'),
        now: created.add(const Duration(hours: 1)),
        writeLocal: (_) async => order.add('local'),
        writeServer: (_) async => order.add('server'),
      );

      expect(result.status, RecordSaveStatus.saved);
      expect(order, ['server', 'local']);
    });
  });
}
