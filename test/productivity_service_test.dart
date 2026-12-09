import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/productivity/data/services/persistent_productivity_storage.dart';
import 'package:online_siribot/features/productivity/domain/models/note_item.dart';
import 'package:online_siribot/features/productivity/domain/models/reminder_item.dart';
import 'package:online_siribot/features/productivity/domain/models/task_item.dart';
import 'package:online_siribot/features/productivity/domain/services/persistent_memory_service.dart';
import 'package:online_siribot/features/productivity/domain/services/productivity_service.dart';

class MockProductivityPlatformActionService implements PlatformActionService {
  final List<String> callLog = <String>[];
  final Map<String, int> scheduledAlarms = <String, int>{};

  @override
  Future<Map<String, dynamic>> scheduleReminder({
    required String id,
    required String title,
    required int dueTimeEpochMs,
  }) async {
    callLog.add('scheduleReminder:$id:$title:$dueTimeEpochMs');
    scheduledAlarms[id] = dueTimeEpochMs;
    return <String, dynamic>{
      'success': true,
      'id': id,
      'scheduledTime': dueTimeEpochMs,
      'message': 'Reminder scheduled',
    };
  }

  @override
  Future<Map<String, dynamic>> cancelReminder({required String id}) async {
    callLog.add('cancelReminder:$id');
    scheduledAlarms.remove(id);
    return <String, dynamic>{
      'success': true,
      'id': id,
      'message': 'Reminder cancelled',
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Domain 4: Personal Productivity Models & Services Tests', () {
    late InMemoryProductivityStorage storage;
    late ProductivityService productivityService;
    late PersistentMemoryService memoryService;

    setUp(() {
      storage = InMemoryProductivityStorage();
      productivityService = ProductivityService(storage: storage);
      memoryService = PersistentMemoryService(storage: storage);
    });

    test('ReminderItem serialization and copyWith', () {
      final ReminderItem item = ReminderItem(
        id: 'rem_1',
        title: 'Buy milk',
        dueTimeEpochMs: 1700000000000,
        isCompleted: false,
        createdAtEpochMs: 1699999000000,
      );

      final Map<String, dynamic> json = item.toJson();
      final ReminderItem restored = ReminderItem.fromJson(json);

      expect(restored.id, equals('rem_1'));
      expect(restored.title, equals('Buy milk'));
      expect(restored.dueTimeEpochMs, equals(1700000000000));
      expect(restored.isCompleted, isFalse);

      final ReminderItem completed = restored.copyWith(isCompleted: true);
      expect(completed.isCompleted, isTrue);
    });

    test('TaskItem serialization and priority', () {
      final TaskItem item = TaskItem(
        id: 'task_1',
        title: 'Prepare presentation',
        isCompleted: false,
        priority: 'high',
        createdAtEpochMs: 1699999000000,
      );

      final Map<String, dynamic> json = item.toJson();
      final TaskItem restored = TaskItem.fromJson(json);

      expect(restored.title, equals('Prepare presentation'));
      expect(restored.priority, equals('high'));
      expect(restored.isCompleted, isFalse);

      final TaskItem updated = restored.copyWith(isCompleted: true, priority: 'low');
      expect(updated.isCompleted, isTrue);
      expect(updated.priority, equals('low'));
    });

    test('NoteItem serialization and content update', () {
      final NoteItem note = NoteItem(
        id: 'note_1',
        title: 'Grocery List',
        content: 'Eggs, Bread, Butter',
        createdAtEpochMs: 1699999000000,
        updatedAtEpochMs: 1699999000000,
      );

      final Map<String, dynamic> json = note.toJson();
      final NoteItem restored = NoteItem.fromJson(json);

      expect(restored.title, equals('Grocery List'));
      expect(restored.content, equals('Eggs, Bread, Butter'));

      final NoteItem edited = restored.copyWith(content: 'Eggs, Bread, Butter, Cheese');
      expect(edited.content, contains('Cheese'));
    });

    test('ProductivityService Reminders CRUD lifecycle', () async {
      // 1. Initially empty
      final List<ReminderItem> initial = await productivityService.listReminders();
      expect(initial, isEmpty);

      // 2. Create reminders
      final ReminderItem r1 = await productivityService.createReminder(
        title: 'Call dentist',
        dueTimeEpochMs: 1700000000000,
      );
      final ReminderItem r2 = await productivityService.createReminder(
        title: 'Submit tax documents',
      );

      expect(r1.title, equals('Call dentist'));
      expect(r2.title, equals('Submit tax documents'));

      List<ReminderItem> list = await productivityService.listReminders();
      expect(list.length, equals(2));

      // 3. Complete reminder
      final bool completed = await productivityService.completeReminder('dentist');
      expect(completed, isTrue);

      list = await productivityService.listReminders(includeCompleted: false);
      expect(list.length, equals(1));
      expect(list.first.title, equals('Submit tax documents'));

      // 4. Delete reminder
      final bool deleted = await productivityService.deleteReminder('tax documents');
      expect(deleted, isTrue);

      list = await productivityService.listReminders(includeCompleted: false);
      expect(list, isEmpty);
    });

    test('ProductivityService Tasks CRUD lifecycle', () async {
      // 1. Create tasks
      final TaskItem t1 = await productivityService.createTask(
        title: 'Complete physics lab report',
        priority: 'high',
      );
      final TaskItem t2 = await productivityService.createTask(
        title: 'Water the plants',
        priority: 'low',
      );

      expect(t1.priority, equals('high'));
      expect(t2.priority, equals('low'));

      List<TaskItem> activeTasks = await productivityService.listTasks();
      expect(activeTasks.length, equals(2));

      // 2. Complete task
      final bool done = await productivityService.completeTask('physics');
      expect(done, isTrue);

      activeTasks = await productivityService.listTasks(includeCompleted: false);
      expect(activeTasks.length, equals(1));
      expect(activeTasks.first.title, equals('Water the plants'));

      // 3. Delete task
      final bool removed = await productivityService.deleteTask('Water');
      expect(removed, isTrue);

      activeTasks = await productivityService.listTasks();
      expect(activeTasks, isEmpty);
    });

    test('ProductivityService Notes CRUD lifecycle', () async {
      // 1. Create notes
      await productivityService.createNote(
        title: 'WiFi Password',
        content: 'SuperSecretPass123',
      );
      await productivityService.createNote(
        title: 'Book Recommendations',
        content: 'Clean Code, Pragmatic Programmer',
      );

      List<NoteItem> notes = await productivityService.listNotes();
      expect(notes.length, equals(2));

      // 2. Get specific note
      final NoteItem? found = await productivityService.getNote('wifi');
      expect(found, isNotNull);
      expect(found!.content, equals('SuperSecretPass123'));

      // 3. Delete note
      final bool deleted = await productivityService.deleteNote('WiFi');
      expect(deleted, isTrue);

      notes = await productivityService.listNotes();
      expect(notes.length, equals(1));
      expect(notes.first.title, equals('Book Recommendations'));
    });

    test('ProductivityService Daily Summary Briefing', () async {
      await productivityService.createTask(title: 'Review PR #42');
      await productivityService.createTask(title: 'Sync with team');
      await productivityService.createReminder(title: 'Dentist appointment at 4 PM');
      await productivityService.createNote(title: 'Notes', content: 'Meeting notes');

      final Map<String, dynamic> summary = await productivityService.getDailySummary();
      expect(summary['activeTasksCount'], equals(2));
      expect(summary['activeRemindersCount'], equals(1));
      expect(summary['totalNotesCount'], equals(1));
      expect(summary['briefing'], contains('2 active tasks'));
      expect(summary['briefing'], contains('1 pending reminders'));
    });

    test('PersistentMemoryService user memory separation and system prompt formatting', () async {
      // 1. Add memories
      await memoryService.addMemory('User speaks English and Tamil.');
      await memoryService.addMemory('User preferred coffee: Oat milk latte.');

      final List<String> memories = await memoryService.getMemories();
      expect(memories.length, equals(2));

      // 2. Verify system prompt block
      final String promptBlock = await memoryService.formatForSystemPrompt();
      expect(promptBlock, contains('[Persistent User Memory]:'));
      expect(promptBlock, contains('- User speaks English and Tamil.'));
      expect(promptBlock, contains('- User preferred coffee: Oat milk latte.'));

      // 3. Remove memory
      final bool removed = await memoryService.removeMemory('Tamil');
      expect(removed, isTrue);

      final List<String> remaining = await memoryService.getMemories();
      expect(remaining.length, equals(1));
      expect(remaining.first, contains('Oat milk latte'));
    });

    test('ProductivityService native AlarmManager integration and scheduling lifecycle', () async {
      final MockProductivityPlatformActionService mockPlatform =
          MockProductivityPlatformActionService();
      final ProductivityService serviceWithPlatform = ProductivityService(
        storage: storage,
        platformService: mockPlatform,
      );

      final int futureDue = DateTime.now().millisecondsSinceEpoch + 3600000; // 1 hour in future

      // 1. Create future reminder schedules native alarm
      final ReminderItem r1 = await serviceWithPlatform.createReminder(
        title: 'Team Standup',
        dueTimeEpochMs: futureDue,
      );
      expect(r1.id, isNotEmpty);
      expect(mockPlatform.scheduledAlarms.containsKey(r1.id), isTrue);
      expect(mockPlatform.scheduledAlarms[r1.id], equals(futureDue));
      expect(mockPlatform.callLog.any((c) => c.startsWith('scheduleReminder:${r1.id}')), isTrue);

      // 2. Create reminder without due time does not schedule native alarm
      final ReminderItem r2 = await serviceWithPlatform.createReminder(
        title: 'Buy groceries someday',
      );
      expect(mockPlatform.scheduledAlarms.containsKey(r2.id), isFalse);

      // 3. Update reminder modifies title and reschedules new alarm time
      final int updatedFutureDue = futureDue + 1800000; // 30 min later
      final ReminderItem? updated = await serviceWithPlatform.updateReminder(
        idOrTitle: r1.id,
        title: 'Team Standup (Rescheduled)',
        dueTimeEpochMs: updatedFutureDue,
      );
      expect(updated, isNotNull);
      expect(updated!.title, equals('Team Standup (Rescheduled)'));
      expect(updated.dueTimeEpochMs, equals(updatedFutureDue));
      // Prior alarm was cancelled and new one scheduled
      expect(mockPlatform.callLog.any((c) => c == 'cancelReminder:${r1.id}'), isTrue);
      expect(mockPlatform.scheduledAlarms[r1.id], equals(updatedFutureDue));

      // 4. Complete reminder cancels alarm
      final bool completed = await serviceWithPlatform.completeReminder('Team Standup');
      expect(completed, isTrue);
      expect(mockPlatform.scheduledAlarms.containsKey(r1.id), isFalse);

      // 5. Delete reminder also cancels alarm
      final ReminderItem r3 = await serviceWithPlatform.createReminder(
        title: 'Call Plumber',
        dueTimeEpochMs: futureDue + 7200000,
      );
      expect(mockPlatform.scheduledAlarms.containsKey(r3.id), isTrue);
      final bool deleted = await serviceWithPlatform.deleteReminder(r3.id);
      expect(deleted, isTrue);
      expect(mockPlatform.scheduledAlarms.containsKey(r3.id), isFalse);
    });
  });
}
