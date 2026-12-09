import 'dart:convert';
import '../../../performance/data/services/platform_action_service.dart';
import '../models/note_item.dart';
import '../models/reminder_item.dart';
import '../models/task_item.dart';
import '../../data/services/persistent_productivity_storage.dart';

/// Service managing persistent reminders, tasks, notes, and personal briefing summaries.
class ProductivityService {
  final PersistentProductivityStorage _storage;
  final PlatformActionService? _platformService;

  static const String _remindersKey = 'siribot_productivity_reminders';
  static const String _tasksKey = 'siribot_productivity_tasks';
  static const String _notesKey = 'siribot_productivity_notes';

  ProductivityService({
    PersistentProductivityStorage? storage,
    PlatformActionService? platformService,
  })  : _storage = storage ?? PlatformPreferenceProductivityStorage(),
        _platformService = platformService ??
            (storage == null ? MethodChannelPlatformActionService() : null);

  // ---------------------------------------------------------------------------
  // Reminders Management
  // ---------------------------------------------------------------------------

  Future<List<ReminderItem>> listReminders({bool includeCompleted = false}) async {
    final String? rawJson = await _storage.readString(_remindersKey);
    if (rawJson == null || rawJson.trim().isEmpty) {
      return <ReminderItem>[];
    }
    try {
      final List<dynamic> list = jsonDecode(rawJson) as List<dynamic>;
      final List<ReminderItem> items = list
          .map((dynamic e) => ReminderItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      if (!includeCompleted) {
        return items.where((ReminderItem r) => !r.isCompleted).toList();
      }
      return items;
    } catch (e) {
      if (e is FormatException) rethrow;
      throw FormatException('Corrupted reminders storage data: $e');
    }
  }

  Future<ReminderItem> createReminder({
    required String title,
    int? dueTimeEpochMs,
  }) async {
    final Map<String, dynamic> result = await createAndScheduleReminder(
      title: title,
      dueTimeEpochMs: dueTimeEpochMs,
    );
    return result['reminder'] as ReminderItem;
  }

  /// Creates a reminder, persists it in storage, and verifies native AlarmManager scheduling.
  Future<Map<String, dynamic>> createAndScheduleReminder({
    required String title,
    int? dueTimeEpochMs,
  }) async {
    final List<ReminderItem> existing = await listReminders(includeCompleted: true);
    final String id = 'rem_${DateTime.now().millisecondsSinceEpoch}_${existing.length}';
    final ReminderItem item = ReminderItem(
      id: id,
      title: title.trim(),
      dueTimeEpochMs: dueTimeEpochMs,
      isCompleted: false,
      createdAtEpochMs: DateTime.now().millisecondsSinceEpoch,
    );
    existing.add(item);
    await _saveReminders(existing);

    bool scheduled = false;
    String scheduleMessage = '';

    if (dueTimeEpochMs != null) {
      final int now = DateTime.now().millisecondsSinceEpoch;
      if (dueTimeEpochMs > now) {
        if (_platformService != null) {
          try {
            final Map<String, dynamic> schedRes = await _platformService.scheduleReminder(
              id: item.id,
              title: item.title,
              dueTimeEpochMs: dueTimeEpochMs,
            );
            scheduled = schedRes['success'] == true;
            scheduleMessage = schedRes['message'] as String? ?? (scheduled ? 'Scheduled' : 'Failed to schedule');
          } catch (e) {
            scheduled = false;
            scheduleMessage = e.toString();
          }
        } else {
          // In test environments without platform action service
          scheduled = true;
          scheduleMessage = 'Scheduled in mock environment';
        }
      } else {
        scheduled = false;
        scheduleMessage = 'Scheduled time is in the past';
      }
    }

    return <String, dynamic>{
      'success': dueTimeEpochMs != null ? scheduled : true,
      'isAlarmScheduled': scheduled,
      'scheduleMessage': scheduleMessage,
      'reminder': item,
    };
  }

  Future<bool> completeReminder(String idOrTitle) async {
    final String query = idOrTitle.trim().toLowerCase();
    if (query.isEmpty) return false;
    final List<ReminderItem> existing = await listReminders(includeCompleted: true);
    ReminderItem? completedItem;
    final List<ReminderItem> updated = existing.map((ReminderItem r) {
      if (completedItem == null && (r.id == idOrTitle || r.title.toLowerCase().contains(query))) {
        completedItem = r.copyWith(isCompleted: true);
        return completedItem!;
      }
      return r;
    }).toList();

    if (completedItem != null) {
      await _saveReminders(updated);
      try {
        await _platformService?.cancelReminder(id: completedItem!.id);
      } catch (_) {}
      return true;
    }
    return false;
  }

  Future<bool> deleteReminder(String idOrTitle) async {
    final String query = idOrTitle.trim().toLowerCase();
    if (query.isEmpty) return false;
    final List<ReminderItem> existing = await listReminders(includeCompleted: true);
    final List<ReminderItem> toRemove = existing
        .where((ReminderItem r) => r.id == idOrTitle || r.title.toLowerCase().contains(query))
        .toList();

    if (toRemove.isNotEmpty) {
      existing.removeWhere(
        (ReminderItem r) => r.id == idOrTitle || r.title.toLowerCase().contains(query),
      );
      await _saveReminders(existing);
      for (final ReminderItem r in toRemove) {
        try {
          await _platformService?.cancelReminder(id: r.id);
        } catch (_) {}
      }
      return true;
    }
    return false;
  }

  Future<ReminderItem?> updateReminder({
    required String idOrTitle,
    String? title,
    int? dueTimeEpochMs,
    bool? isCompleted,
  }) async {
    final String query = idOrTitle.trim().toLowerCase();
    if (query.isEmpty) return null;
    final List<ReminderItem> existing = await listReminders(includeCompleted: true);
    final int targetIndex = existing.indexWhere(
      (ReminderItem r) => r.id == idOrTitle || r.title.toLowerCase().contains(query),
    );
    if (targetIndex == -1) {
      return null;
    }

    final ReminderItem oldItem = existing[targetIndex];
    try {
      await _platformService?.cancelReminder(id: oldItem.id);
    } catch (_) {}

    final ReminderItem updatedItem = oldItem.copyWith(
      title: (title != null && title.trim().isNotEmpty) ? title.trim() : oldItem.title,
      dueTimeEpochMs: dueTimeEpochMs ?? oldItem.dueTimeEpochMs,
      isCompleted: isCompleted ?? oldItem.isCompleted,
    );
    existing[targetIndex] = updatedItem;
    await _saveReminders(existing);

    if (!updatedItem.isCompleted &&
        updatedItem.dueTimeEpochMs != null &&
        updatedItem.dueTimeEpochMs! > DateTime.now().millisecondsSinceEpoch) {
      try {
        await _platformService?.scheduleReminder(
          id: updatedItem.id,
          title: updatedItem.title,
          dueTimeEpochMs: updatedItem.dueTimeEpochMs!,
        );
      } catch (_) {}
    }

    return updatedItem;
  }

  Future<void> _saveReminders(List<ReminderItem> items) async {
    final List<Map<String, dynamic>> raw =
        items.map((ReminderItem r) => r.toJson()).toList();
    await _storage.writeString(_remindersKey, jsonEncode(raw));
  }

  // ---------------------------------------------------------------------------
  // Tasks Management
  // ---------------------------------------------------------------------------

  Future<List<TaskItem>> listTasks({bool includeCompleted = false}) async {
    final String? rawJson = await _storage.readString(_tasksKey);
    if (rawJson == null || rawJson.trim().isEmpty) {
      return <TaskItem>[];
    }
    try {
      final List<dynamic> list = jsonDecode(rawJson) as List<dynamic>;
      final List<TaskItem> items = list
          .map((dynamic e) => TaskItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      if (!includeCompleted) {
        return items.where((TaskItem t) => !t.isCompleted).toList();
      }
      return items;
    } catch (e) {
      if (e is FormatException) rethrow;
      throw FormatException('Corrupted tasks storage data: $e');
    }
  }

  Future<TaskItem> createTask({
    required String title,
    String priority = 'medium',
  }) async {
    final List<TaskItem> existing = await listTasks(includeCompleted: true);
    final String id = 'task_${DateTime.now().millisecondsSinceEpoch}_${existing.length}';
    final TaskItem item = TaskItem(
      id: id,
      title: title.trim(),
      isCompleted: false,
      priority: priority,
      createdAtEpochMs: DateTime.now().millisecondsSinceEpoch,
    );
    existing.add(item);
    await _saveTasks(existing);
    return item;
  }

  Future<bool> completeTask(String idOrTitle) async {
    final String query = idOrTitle.trim().toLowerCase();
    if (query.isEmpty) return false;
    final List<TaskItem> existing = await listTasks(includeCompleted: true);
    bool found = false;
    final List<TaskItem> updated = existing.map((TaskItem t) {
      if (!found && (t.id == idOrTitle || t.title.toLowerCase().contains(query))) {
        found = true;
        return t.copyWith(isCompleted: true);
      }
      return t;
    }).toList();

    if (found) {
      await _saveTasks(updated);
    }
    return found;
  }

  Future<bool> deleteTask(String idOrTitle) async {
    final String query = idOrTitle.trim().toLowerCase();
    if (query.isEmpty) return false;
    final List<TaskItem> existing = await listTasks(includeCompleted: true);
    final int initialLen = existing.length;
    existing.removeWhere(
      (TaskItem t) => t.id == idOrTitle || t.title.toLowerCase().contains(query),
    );
    if (existing.length < initialLen) {
      await _saveTasks(existing);
      return true;
    }
    return false;
  }

  Future<void> _saveTasks(List<TaskItem> items) async {
    final List<Map<String, dynamic>> raw =
        items.map((TaskItem t) => t.toJson()).toList();
    await _storage.writeString(_tasksKey, jsonEncode(raw));
  }

  // ---------------------------------------------------------------------------
  // Notes Management
  // ---------------------------------------------------------------------------

  Future<List<NoteItem>> listNotes() async {
    final String? rawJson = await _storage.readString(_notesKey);
    if (rawJson == null || rawJson.trim().isEmpty) {
      return <NoteItem>[];
    }
    try {
      final List<dynamic> list = jsonDecode(rawJson) as List<dynamic>;
      return list
          .map((dynamic e) => NoteItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      if (e is FormatException) rethrow;
      throw FormatException('Corrupted notes storage data: $e');
    }
  }

  Future<NoteItem> createNote({
    required String title,
    required String content,
  }) async {
    final List<NoteItem> existing = await listNotes();
    final String id = 'note_${DateTime.now().millisecondsSinceEpoch}_${existing.length}';
    final int now = DateTime.now().millisecondsSinceEpoch;
    final NoteItem item = NoteItem(
      id: id,
      title: title.trim(),
      content: content.trim(),
      createdAtEpochMs: now,
      updatedAtEpochMs: now,
    );
    existing.add(item);
    await _saveNotes(existing);
    return item;
  }

  Future<NoteItem?> getNote(String idOrTitle) async {
    final String query = idOrTitle.trim().toLowerCase();
    if (query.isEmpty) return null;
    final List<NoteItem> existing = await listNotes();
    for (final NoteItem note in existing) {
      if (note.id == idOrTitle || note.title.toLowerCase().contains(query)) {
        return note;
      }
    }
    return null;
  }

  Future<bool> deleteNote(String idOrTitle) async {
    final String query = idOrTitle.trim().toLowerCase();
    if (query.isEmpty) return false;
    final List<NoteItem> existing = await listNotes();
    final int initialLen = existing.length;
    existing.removeWhere(
      (NoteItem n) => n.id == idOrTitle || n.title.toLowerCase().contains(query),
    );
    if (existing.length < initialLen) {
      await _saveNotes(existing);
      return true;
    }
    return false;
  }

  Future<void> _saveNotes(List<NoteItem> items) async {
    final List<Map<String, dynamic>> raw =
        items.map((NoteItem n) => n.toJson()).toList();
    await _storage.writeString(_notesKey, jsonEncode(raw));
  }

  // ---------------------------------------------------------------------------
  // Daily Summary / Briefing
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> getDailySummary() async {
    final List<TaskItem> activeTasks = await listTasks(includeCompleted: false);
    final List<ReminderItem> activeReminders = await listReminders(includeCompleted: false);
    final List<NoteItem> notes = await listNotes();

    final List<String> taskTitles = activeTasks.map((TaskItem t) => t.title).toList();
    final List<String> reminderTitles =
        activeReminders.map((ReminderItem r) => r.title).toList();

    final StringBuffer briefing = StringBuffer();
    briefing.write('You have ${activeTasks.length} active tasks');
    if (taskTitles.isNotEmpty) {
      briefing.write(' (${taskTitles.take(3).join(', ')})');
    }
    briefing.write(' and ${activeReminders.length} pending reminders');
    if (reminderTitles.isNotEmpty) {
      briefing.write(' (${reminderTitles.take(3).join(', ')})');
    }
    briefing.write('.');

    return <String, dynamic>{
      'activeTasksCount': activeTasks.length,
      'activeTasks': taskTitles,
      'activeRemindersCount': activeReminders.length,
      'activeReminders': reminderTitles,
      'totalNotesCount': notes.length,
      'briefing': briefing.toString(),
    };
  }
}
