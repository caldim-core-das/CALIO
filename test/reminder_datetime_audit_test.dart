import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/productivity/data/services/persistent_productivity_storage.dart';
import 'package:online_siribot/features/productivity/domain/models/reminder_item.dart';
import 'package:online_siribot/features/productivity/domain/services/productivity_service.dart';

class MockAuditPlatformActionService implements PlatformActionService {
  final List<Map<String, dynamic>> scheduledCalls = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> scheduleReminder({
    required String id,
    required String title,
    required int dueTimeEpochMs,
  }) async {
    scheduledCalls.add(<String, dynamic>{
      'id': id,
      'title': title,
      'dueTimeEpochMs': dueTimeEpochMs,
    });
    return <String, dynamic>{
      'success': true,
      'id': id,
      'scheduledTime': dueTimeEpochMs,
      'message': 'Scheduled exact alarm',
    };
  }

  @override
  Future<Map<String, dynamic>> cancelReminder({required String id}) async =>
      <String, dynamic>{'success': true};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('SiriBot Reminder Date/Time Handling Focused Audit Tests', () {
    final DateTime referenceNow = DateTime(2026, 11, 23, 11, 30, 0); // 11:30:00 AM

    test('1. Relative duration of 15 seconds', () {
      final int expected15s =
          referenceNow.add(const Duration(seconds: 15)).millisecondsSinceEpoch;

      expect(
        CapabilityRegistry.parseScheduledTime('in 15 seconds',
            referenceNow: referenceNow),
        equals(expected15s),
      );
      expect(
        CapabilityRegistry.parseScheduledTime('15 seconds',
            referenceNow: referenceNow),
        equals(expected15s),
      );
      expect(
        CapabilityRegistry.parseScheduledTime('in 15 secs',
            referenceNow: referenceNow),
        equals(expected15s),
      );
      expect(
        CapabilityRegistry.parseScheduledTime('15s',
            referenceNow: referenceNow),
        equals(expected15s),
      );
    });

    test('2. Relative duration of 2 minutes', () {
      final int expected2m =
          referenceNow.add(const Duration(minutes: 2)).millisecondsSinceEpoch;

      expect(
        CapabilityRegistry.parseScheduledTime('in 2 minutes',
            referenceNow: referenceNow),
        equals(expected2m),
      );
      expect(
        CapabilityRegistry.parseScheduledTime('2 minutes',
            referenceNow: referenceNow),
        equals(expected2m),
      );
      expect(
        CapabilityRegistry.parseScheduledTime('in 2 mins',
            referenceNow: referenceNow),
        equals(expected2m),
      );
      expect(
        CapabilityRegistry.parseScheduledTime('2m',
            referenceNow: referenceNow),
        equals(expected2m),
      );

      // Verify exact difference is 120,000 ms
      final int? actual = CapabilityRegistry.parseScheduledTime('in 2 minutes',
          referenceNow: referenceNow);
      expect(actual! - referenceNow.millisecondsSinceEpoch, equals(120000));
    });

    test('3. Relative duration of 1 hour', () {
      final int expected1h =
          referenceNow.add(const Duration(hours: 1)).millisecondsSinceEpoch;

      expect(
        CapabilityRegistry.parseScheduledTime('in 1 hour',
            referenceNow: referenceNow),
        equals(expected1h),
      );
      expect(
        CapabilityRegistry.parseScheduledTime('1 hour',
            referenceNow: referenceNow),
        equals(expected1h),
      );
      expect(
        CapabilityRegistry.parseScheduledTime('in 1 hr',
            referenceNow: referenceNow),
        equals(expected1h),
      );
      expect(
        CapabilityRegistry.parseScheduledTime('1h',
            referenceNow: referenceNow),
        equals(expected1h),
      );

      // Verify exact difference is 3,600,000 ms
      final int? actual = CapabilityRegistry.parseScheduledTime('in 1 hour',
          referenceNow: referenceNow);
      expect(actual! - referenceNow.millisecondsSinceEpoch, equals(3600000));
    });

    test('4. Tomorrow at a specified clock time', () {
      // referenceNow is 2026-11-23 11:30:00
      // Tomorrow at 10 AM must be 2026-11-24 10:00:00
      final DateTime expectedTomorrow10am = DateTime(2026, 11, 24, 10, 0, 0);
      final int? actual10am = CapabilityRegistry.parseScheduledTime(
        'tomorrow at 10 AM',
        referenceNow: referenceNow,
      );
      expect(actual10am, equals(expectedTomorrow10am.millisecondsSinceEpoch));

      // Tomorrow at 6:30 PM must be 2026-11-24 18:30:00
      final DateTime expectedTomorrow630pm = DateTime(2026, 11, 24, 18, 30, 0);
      final int? actual630pm = CapabilityRegistry.parseScheduledTime(
        'tomorrow at 6:30 PM',
        referenceNow: referenceNow,
      );
      expect(actual630pm, equals(expectedTomorrow630pm.millisecondsSinceEpoch));
    });

    test('5. An ISO-8601 timestamp with timezone offset', () {
      // 2026-11-23T15:00:00+05:30 and 2026-11-23T09:30:00Z represent the EXACT same UTC instant
      const String isoWithOffset = '2026-11-23T15:00:00+05:30';
      const String isoUtc = '2026-11-23T09:30:00Z';

      final int? ms1 = CapabilityRegistry.parseScheduledTime(isoWithOffset);
      final int? ms2 = CapabilityRegistry.parseScheduledTime(isoUtc);

      expect(ms1, isNotNull);
      expect(ms2, isNotNull);
      expect(ms1, equals(ms2));
      expect(ms1, equals(1795426200000));
    });

    test('6. Consistency: Original Timestamp == Persisted Timestamp == AlarmManager Timestamp == Displayed Time', () async {
      final InMemoryProductivityStorage storage = InMemoryProductivityStorage();
      final MockAuditPlatformActionService platformService = MockAuditPlatformActionService();
      final ProductivityService prodService = ProductivityService(
        storage: storage,
        platformService: platformService,
      );
      final CapabilityRegistry registry = CapabilityRegistry(
        productivityService: prodService,
        platformService: platformService,
      );

      // Execute manage_tasks_notes with dynamic natural language scheduled_time
      final Map<String, dynamic> result = await registry.executeTool(
        'manage_tasks_notes',
        <String, dynamic>{
          'entity': 'reminder',
          'action': 'create',
          'title': 'Drink water',
          'scheduled_time': 'in 2 minutes',
        },
      );

      expect(result['success'], isTrue);
      expect(result['isAlarmScheduled'], isTrue);

      final Map<String, dynamic> reminderJson = result['reminder'] as Map<String, dynamic>;
      final int originalDueEpochMs = reminderJson['dueTimeEpochMs'] as int;

      // 1. Verify persisted in storage
      final List<ReminderItem> persistedList = await prodService.listReminders();
      expect(persistedList.length, equals(1));
      expect(persistedList.first.dueTimeEpochMs, equals(originalDueEpochMs));

      // 2. Verify sent to AlarmManager platform service
      expect(platformService.scheduledCalls.length, equals(1));
      expect(platformService.scheduledCalls.first['dueTimeEpochMs'], equals(originalDueEpochMs));

      // 3. Verify displayed time in message matches the scheduled timestamp
      final DateTime scheduledDt = DateTime.fromMillisecondsSinceEpoch(originalDueEpochMs);
      final String expectedTimeStr =
          '${scheduledDt.hour.toString().padLeft(2, '0')}:${scheduledDt.minute.toString().padLeft(2, '0')}';
      expect(result['message'], contains(expectedTimeStr));
    });
  });
}
