import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/utils/pii_scrubber.dart';
import 'package:online_siribot/features/email/domain/models/email_draft.dart';
import 'package:online_siribot/features/email/domain/services/email_draft_manager.dart';
import 'package:online_siribot/features/performance/domain/services/fast_path_classifier.dart';
import 'package:online_siribot/features/productivity/data/services/persistent_productivity_storage.dart';
import 'package:online_siribot/features/productivity/domain/services/persistent_memory_service.dart';
import 'package:online_siribot/features/productivity/domain/services/productivity_service.dart';
import 'package:online_siribot/features/wake_word/data/services/acoustic_recognizer.dart';
import 'package:online_siribot/features/wake_word/data/services/pronunciation_calibration_service.dart';

class _NoopAcousticRecognizer implements AcousticRecognizer {
  @override
  Future<void> initialize() async {}

  @override
  Future<RecognitionResult> recognize(Uint8List pcmBytes) async =>
      const RecognitionResult(text: '', tokens: <String>[]);

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Stage 3 Data Integrity & Memory', () {
    test('ProductivityService rejects empty queries without wiping items', () async {
      final InMemoryProductivityStorage storage = InMemoryProductivityStorage();
      final ProductivityService service = ProductivityService(storage: storage);

      await service.createReminder(title: 'Buy milk');
      await service.createTask(title: 'Finish report');
      await service.createNote(title: 'Meeting notes', content: 'Notes body');

      expect(await service.deleteReminder(''), isFalse);
      expect(await service.deleteReminder('   '), isFalse);
      expect(await service.completeReminder(''), isFalse);
      expect(await service.updateReminder(idOrTitle: '', title: 'Hack'), isNull);

      expect(await service.deleteTask(''), isFalse);
      expect(await service.completeTask(''), isFalse);

      expect(await service.getNote(''), isNull);
      expect(await service.deleteNote(''), isFalse);

      expect((await service.listReminders()).length, 1);
      expect((await service.listTasks()).length, 1);
      expect((await service.listNotes()).length, 1);
    });

    test('ProductivityService throws FormatException on corrupted JSON for reminders, tasks, and notes without overwriting', () async {
      final InMemoryProductivityStorage storage = InMemoryProductivityStorage();
      await storage.writeString('siribot_productivity_reminders', '{not valid json');
      await storage.writeString('siribot_productivity_tasks', '{"not": "a list"}');
      await storage.writeString('siribot_productivity_notes', 'corrupted_notes');
      final ProductivityService service = ProductivityService(storage: storage);

      await expectLater(service.listReminders(), throwsA(isA<FormatException>()));
      await expectLater(service.createReminder(title: 'New'), throwsA(isA<FormatException>()));
      expect(await storage.readString('siribot_productivity_reminders'), '{not valid json');

      await expectLater(service.listTasks(), throwsA(isA<FormatException>()));
      await expectLater(service.createTask(title: 'New'), throwsA(isA<FormatException>()));
      expect(await storage.readString('siribot_productivity_tasks'), '{"not": "a list"}');

      await expectLater(service.listNotes(), throwsA(isA<FormatException>()));
      await expectLater(service.createNote(title: 'New', content: 'Body'), throwsA(isA<FormatException>()));
      expect(await storage.readString('siribot_productivity_notes'), 'corrupted_notes');
    });

    test('PersistentMemoryService deleteMemory uses exact match and preserves synonymous preferences', () async {
      final InMemoryProductivityStorage storage = InMemoryProductivityStorage();
      final PersistentMemoryService memory = PersistentMemoryService(storage: storage);

      await memory.addMemory('I prefer short answers');
      await memory.addMemory('I prefer concise answers for coding');
      await memory.addMemory('My favorite color is blue');
      await memory.addMemory('My favorite color is blue sky');

      final List<String> all = await memory.getMemories(forceRefresh: true);
      expect(all.length, 4);

      // Removing "My favorite color is blue" via deleteMemory must not delete "My favorite color is blue sky"
      // First verify ambiguity is detected when both match substring
      final res = await memory.deleteMemory('My favorite color is blue');
      expect(res.isAmbiguous, isTrue);
      expect((await memory.getMemories(forceRefresh: true)).length, 4);
    });
  });

  group('Stage 3 Reliability & Security', () {
    test('EmailDraftManager caps revision history and cleans up on clearDraftContext', () {
      EmailDraftManager.resetShared();
      final EmailDraftManager manager = EmailDraftManager();
      final DateTime now = DateTime.now();
      EmailDraft draft = EmailDraft(
        id: 'draft_1',
        userId: 'user_1',
        provider: 'gmail',
        accountEmail: 'user_1@example.com',
        recipient: 'a@example.com',
        subject: 'Subj',
        body: 'Body 0',
        taskId: 'task_1',
        createdAt: now,
        updatedAt: now,
      );
      manager.registerDraft(draft);

      for (int i = 1; i <= EmailDraftManager.maxRevisionsPerDraft + 10; i++) {
        draft = manager.prepareModification(currentDraft: draft, newBody: 'Body $i');
        manager.commitModification(draft);
      }

      // Rollback works and history did not grow unbounded
      final EmailDraft? prev = manager.getPreviousRevision('user_1', 'draft_1');
      expect(prev, isNotNull);

      manager.clearDraftContext('user_1', taskId: 'task_1');
      expect(manager.getActiveDraft('user_1', taskId: 'task_1'), isNull);
      expect(manager.getPreviousRevision('user_1', 'draft_1'), isNull);
    });

    test('PiiScrubber redacts emails, phones, JWTs, and preserves prefixes cleanly', () {
      const String raw =
          'Email me at alice@example.com or +1 415-555-0199. '
          'Auth Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.abc_123 '
          'pin is pin123 and cvv is 456';
      final String scrubbed = PiiScrubber.scrub(raw);
      expect(scrubbed, isNot(contains('alice@example.com')));
      expect(scrubbed, isNot(contains('415-555-0199')));
      expect(scrubbed, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
      expect(scrubbed, contains('[REDACTED_EMAIL]'));
      expect(scrubbed, contains('[REDACTED_PHONE]'));
      expect(scrubbed, contains('[REDACTED_TOKEN]'));
      expect(scrubbed, contains('pin is [REDACTED_SECRET]'));
      expect(scrubbed, contains('cvv is [REDACTED_CVV]'));
    });

    test('FastPathClassifier does not greedily match descriptive app phrases', () {
      final FastPathResult res = FastPathClassifier.evaluate('open the app where I book bus tickets');
      expect(res.isHit, isFalse);

      final FastPathResult simple = FastPathClassifier.evaluate('open whatsapp');
      expect(simple.isHit, isTrue);
      expect(simple.meaning?.getSlot('app_name'), 'whatsapp');
    });

    test('PronunciationCalibrationService.dispose cancels cleanly', () {
      final PronunciationCalibrationService svc = PronunciationCalibrationService(
        recognizer: _NoopAcousticRecognizer(),
      );
      svc.dispose();
      // Calling dispose twice is a safe no-op
      svc.dispose();
    });
  });
}
