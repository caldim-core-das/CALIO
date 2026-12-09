import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/features/email/domain/services/date_time_resolver.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/fast_path_classifier.dart';

void main() {
  group('System-Wide Date & Time Intelligence Tests', () {
    final DateTime refThursday = DateTime(2026, 11, 26, 17, 45); // Thursday Nov 26, 2026

    test('1. Relative date resolution across weekdays, months, and boundaries', () {
      expect(DateTimeResolver.resolveRelativeDate('today', referenceNow: refThursday), DateTime(2026, 11, 26));
      expect(DateTimeResolver.resolveRelativeDate('yesterday', referenceNow: refThursday), DateTime(2026, 11, 25));
      expect(DateTimeResolver.resolveRelativeDate('tomorrow', referenceNow: refThursday), DateTime(2026, 11, 27));
      expect(DateTimeResolver.resolveRelativeDate('day after tomorrow', referenceNow: refThursday), DateTime(2026, 11, 28));
      expect(DateTimeResolver.resolveRelativeDate('next monday', referenceNow: refThursday), DateTime(2026, 11, 30));
      expect(DateTimeResolver.resolveRelativeDate('last friday', referenceNow: refThursday), DateTime(2026, 11, 20));
      expect(DateTimeResolver.resolveRelativeDate('coming friday', referenceNow: refThursday), DateTime(2026, 11, 27));
      expect(DateTimeResolver.resolveRelativeDate('next week', referenceNow: refThursday), DateTime(2026, 12, 3));
      expect(DateTimeResolver.resolveRelativeDate('next month', referenceNow: refThursday), DateTime(2026, 12, 26));
      expect(DateTimeResolver.resolveRelativeDate('3 days ago', referenceNow: refThursday), DateTime(2026, 11, 23));
    });

    test('2. Leap year and month-end clamping transitions', () {
      final DateTime jan31Leap = DateTime(2028, 1, 31, 10, 0);
      expect(DateTimeResolver.resolveRelativeDate('next month', referenceNow: jan31Leap), DateTime(2028, 2, 29));

      final DateTime jan31NonLeap = DateTime(2026, 1, 31, 10, 0);
      expect(DateTimeResolver.resolveRelativeDate('next month', referenceNow: jan31NonLeap), DateTime(2026, 2, 28));

      final DateTime dec31 = DateTime(2026, 12, 31, 23, 50);
      expect(DateTimeResolver.resolveRelativeDate('tomorrow', referenceNow: dec31), DateTime(2027, 1, 1));
    });

    test('3. Combined date + clock time resolution and midnight transition', () {
      final DateTime? fivePmTmw = DateTimeResolver.resolveDateTime('at 5 PM tomorrow', referenceNow: refThursday);
      expect(fivePmTmw, DateTime(2026, 11, 27, 17, 0));

      final DateTime? inTwoHours = DateTimeResolver.resolveDateTime('in 2 hours', referenceNow: DateTime(2026, 11, 26, 23, 0));
      expect(inTwoHours, DateTime(2026, 11, 27, 1, 0));

      expect(DateTimeResolver.daysUntil(DateTime(2026, 12, 25), referenceNow: refThursday), 29);
    });

    test('4. CapabilityRegistry.parseScheduledTime handles relative dates + times', () {
      final int? epochMs = CapabilityRegistry.parseScheduledTime('next Monday at 10 AM', referenceNow: refThursday);
      expect(epochMs, DateTime(2026, 11, 30, 10, 0).millisecondsSinceEpoch);
    });

    test('5. FastPathClassifier does not strip tomorrow from alarm requests', () {
      final FastPathResult res = FastPathClassifier.evaluate('Set alarm for 5 PM tomorrow');
      expect(res.isHit, isFalse);
    });
  });
}
