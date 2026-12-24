// Return reasons shared by the Android return dialog and the database rule.
import 'package:flutter_test/flutter_test.dart';
import 'package:icc_record_scanner/main.dart';

void main() {
  group('return reason', () {
    test('accepts the three allowed reasons', () {
      expect(returnReasonProblem('Damaged', null), isNull);
      expect(returnReasonProblem('Normal return', null), isNull);
      expect(returnReasonProblem('Other', 'chip is not readable'), isNull);
    });

    test('Other requires a written explanation', () {
      expect(returnReasonProblem('Other', null), isNotNull);
      expect(returnReasonProblem('Other', '   '), isNotNull);
    });

    test('rejects a missing or unknown reason', () {
      expect(returnReasonProblem(null, null), isNotNull);
      expect(returnReasonProblem('', null), isNotNull);
      expect(returnReasonProblem('Rep transfer', null), isNotNull);
    });
  });
}
