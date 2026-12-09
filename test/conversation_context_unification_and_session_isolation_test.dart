import 'dart:async';
import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';
import 'package:online_siribot/features/productivity/data/services/persistent_productivity_storage.dart';
import 'package:online_siribot/features/productivity/domain/services/persistent_memory_service.dart';

class MockTtsService implements TtsService {
  final StreamController<bool> _speakingController = StreamController<bool>.broadcast();
  bool _speaking = false;
  final List<String> spokenTexts = <String>[];

  @override
  bool get isSpeaking => _speaking;

  @override
  Stream<bool> get isSpeakingStream => _speakingController.stream;

  @override
  Future<void> speak(String text) async {
    spokenTexts.add(text);
    _speaking = true;
    _speakingController.add(true);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    _speaking = false;
    _speakingController.add(false);
  }

  @override
  Future<void> stop() async {
    if (_speaking) {
      _speaking = false;
      _speakingController.add(false);
    }
  }

  void dispose() {
    _speakingController.close();
  }
}

class MockPlatformActionService implements PlatformActionService {
  final List<Map<String, dynamic>> composedEmails = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> composeEmail({
    required String recipient,
    required String subject,
    required String body,
    String? app,
  }) async {
    composedEmails.add(<String, dynamic>{
      'recipient': recipient,
      'subject': subject,
      'body': body,
      'app': app,
    });
    return <String, dynamic>{
      'success': true,
      'recipient': recipient,
      'subject': subject,
      'body': body,
      'app': app,
      'message': 'Draft prepared.',
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockLlmReasoningService implements LlmReasoningService {
  int orchestrateCalls = 0;
  String? lastPassedMemory;
  List<Map<String, String>>? lastPassedHistory;
  Completer<LlmOrchestrationResult>? delayCompleter;

  @override
  Future<LlmOrchestrationResult> orchestrate({
    required String prompt,
    List<Map<String, dynamic>>? tools,
    List<Map<String, dynamic>>? toolResults,
    List<Map<String, String>>? conversationHistory,
    String? persistentMemory,
    String? currentDeviceTime,
    String? model,
  }) async {
    orchestrateCalls++;
    lastPassedMemory = persistentMemory;
    lastPassedHistory = conversationHistory;

    if (delayCompleter != null) {
      return await delayCompleter!.future;
    }

    return const LlmOrchestrationResult.success(
      content: 'LLM response for prompt',
      toolCalls: <LlmToolCall>[],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockProductivityStorage implements PersistentProductivityStorage {
  final Map<String, String> _data = <String, String>{};

  @override
  Future<String?> readString(String key) async => _data[key];

  @override
  Future<void> writeString(String key, String? value) async {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    ConversationContextTracker.resetSharedInstance();
    ListeningController.instance = null;
  });

  group('Scope 1 — Conversation Context Unification', () {
    test('Requirement 1: Exact instance sharing across all components', () {
      final ConversationContextTracker sharedTracker = ConversationContextTracker.instance;
      expect(sharedTracker, isNotNull);

      final PerformanceCoordinator coordinator = PerformanceCoordinator(
        contextTracker: sharedTracker,
      );
      expect(identical(coordinator.contextTracker, sharedTracker), isTrue);
      expect(identical(coordinator.meaningResolver.contextTracker, sharedTracker), isTrue);
      expect(identical(coordinator.toolOrchestrator?.contextTracker, sharedTracker), isTrue);

      final ListeningController controller = ListeningController(
        performanceCoordinator: coordinator,
        contextTracker: sharedTracker,
      );
      expect(identical(controller.contextTracker, sharedTracker), isTrue);

      // Verify global instance wiring
      final ListeningController globalController = ListeningController.instance;
      expect(identical(globalController.contextTracker, ConversationContextTracker.instance), isTrue);
    });

    test('Requirement 2: Multi-turn context preservation within active session', () {
      final ConversationContextTracker tracker = ConversationContextTracker.instance;
      tracker.startNewSession('test_session_1');

      tracker.recordTurn('Send an email to alice@example.com', 'What is the subject?');
      expect(tracker.history.length, 1);
      expect(tracker.lastUserQuery, 'Send an email to alice@example.com');
      expect(tracker.lastAssistantResponse, 'What is the subject?');

      tracker.recordTurn('Meeting Tomorrow', 'What should the body say?');
      expect(tracker.history.length, 2);
      expect(tracker.lastUserQuery, 'Meeting Tomorrow');
      expect(tracker.lastAssistantResponse, 'What should the body say?');
    });

    test('Requirement 3: Active session slot accumulation across turns', () {
      final ConversationContextTracker tracker = ConversationContextTracker.instance;
      tracker.startNewSession('test_session_slots');

      // Turn 1: recipient
      tracker.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: 'bob@example.com');
      expect(tracker.activeTask?.taskType, 'email_composition');
      expect(tracker.getActiveTaskSlots('email_composition')?['recipient'], 'bob@example.com');

      // Turn 2: subject
      tracker.recordTaskSlot(taskType: 'email_composition', key: 'subject', value: 'Sprint Review');
      expect(tracker.getActiveTaskSlots('email_composition')?['recipient'], 'bob@example.com');
      expect(tracker.getActiveTaskSlots('email_composition')?['subject'], 'Sprint Review');

      // Turn 3: body
      tracker.recordTaskSlot(taskType: 'email_composition', key: 'body', value: 'Please see attached slide deck.');
      final Map<String, dynamic>? slots = tracker.getActiveTaskSlots('email_composition');
      expect(slots?['recipient'], 'bob@example.com');
      expect(slots?['subject'], 'Sprint Review');
      expect(slots?['body'], 'Please see attached slide deck.');
    });
  });

  group('Scope 2 — Strict Wake/Sleep Session Isolation', () {
    test('Requirement 4: Spoken sleep clears session data and active drafts', () async {
      final ConversationContextTracker tracker = ConversationContextTracker.instance;
      final MockTtsService mockTts = MockTtsService();

      final PerformanceCoordinator coordinator = PerformanceCoordinator(
        contextTracker: tracker,
      );
      coordinator.toolOrchestrator?.ledger.registerOperation('email_composition', <String, dynamic>{'to': 'c@ex.com'});
      expect(coordinator.toolOrchestrator?.ledger.allEntries.isNotEmpty, isTrue);

      final ListeningController controller = ListeningController(
        performanceCoordinator: coordinator,
        contextTracker: tracker,
        ttsService: mockTts,
        enableContinuousSession: true,
      );

      // Start active session with active draft and confirmation
      tracker.startNewSession('session_to_sleep');
      tracker.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: 'charlie@example.com');
      tracker.recordTaskSlot(taskType: 'email_composition', key: 'subject', value: 'Important Update');
      tracker.recordTaskSlot(taskType: 'email_composition', key: 'body', value: 'Draft content');
      tracker.setPendingConfirmation(
        actionName: 'compose_email',
        arguments: <String, dynamic>{'recipient': 'charlie@example.com'},
        confirmationPrompt: 'Send email to Charlie?',
      );
      tracker.recordTurn('Write email to charlie', 'Draft prepared');

      expect(tracker.isSessionActive, isTrue);
      expect(tracker.history.isNotEmpty, isTrue);
      expect(tracker.activeTask?.taskType, 'email_composition');
      expect(tracker.hasPendingConfirmation, isTrue);

      // Execute spoken sleep
      await controller.goToSleep(farewell: 'Goodnight!');

      // Session context must be completely wiped
      expect(tracker.isSessionActive, isFalse);
      expect(tracker.sessionId, isNull);
      expect(tracker.history.isEmpty, isTrue);
      expect(tracker.activeTask, isNull);
      expect(tracker.hasPendingConfirmation, isFalse);
      expect(tracker.lastUserQuery, isNull);
      expect(tracker.lastAssistantResponse, isNull);
      expect(coordinator.toolOrchestrator?.ledger.allEntries.isEmpty, isTrue);

      mockTts.dispose();
    });

    test('Requirement 5: Manual X closure clears session data and active drafts', () async {
      final ConversationContextTracker tracker = ConversationContextTracker.instance;
      final MockTtsService mockTts = MockTtsService();

      final PerformanceCoordinator coordinator = PerformanceCoordinator(
        contextTracker: tracker,
      );
      coordinator.toolOrchestrator?.ledger.registerOperation('email_composition', <String, dynamic>{'to': 'd@ex.com'});

      final ListeningController controller = ListeningController(
        performanceCoordinator: coordinator,
        contextTracker: tracker,
        ttsService: mockTts,
        enableContinuousSession: true,
      );

      // Start session with draft
      tracker.startNewSession('session_to_cancel');
      tracker.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: 'david@example.com');
      tracker.recordTurn('Draft email to david', 'Ready');

      // Dismiss overlay via 'X' (cancelListening)
      await controller.cancelListening();

      expect(tracker.isSessionActive, isFalse);
      expect(tracker.sessionId, isNull);
      expect(tracker.history.isEmpty, isTrue);
      expect(tracker.activeTask, isNull);
      expect(tracker.hasPendingConfirmation, isFalse);
      expect(coordinator.toolOrchestrator?.ledger.allEntries.isEmpty, isTrue);

      mockTts.dispose();
    });

    test('Requirement 6: Wake creates fresh session and guarantees empty state', () {
      final ConversationContextTracker tracker = ConversationContextTracker.instance;

      // Old session left in tracker
      tracker.startNewSession('old_session');
      tracker.recordTurn('Old question', 'Old answer');
      tracker.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: 'old@example.com');

      // Wake occurs: start fresh session
      tracker.startNewSession();
      final String? newSessionId = tracker.sessionId;

      expect(newSessionId, isNotNull);
      expect(newSessionId!.isNotEmpty, isTrue);
      expect(newSessionId, isNot(equals('old_session')));
      expect(tracker.isSessionActive, isTrue);
      expect(tracker.history.isEmpty, isTrue);
      expect(tracker.activeTask, isNull);
      expect(tracker.lastUserQuery, isNull);
      expect(tracker.lastAssistantResponse, isNull);
      expect(tracker.getActiveTaskSlots('email_composition'), isNull);
    });

    test('Requirement 7: Cross-session isolation — Turn data never leaks to new session', () {
      final ConversationContextTracker tracker = ConversationContextTracker.instance;

      // Session 1
      tracker.startNewSession('session_1');
      final String session1 = tracker.sessionId!;
      tracker.recordTurn('Send email to boss@company.com', 'Subject?');
      tracker.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: 'boss@company.com');
      tracker.endSession();

      // Session 2
      tracker.startNewSession('session_2');
      final String session2 = tracker.sessionId!;
      expect(session2, isNot(equals(session1)));
      expect(tracker.history.isEmpty, isTrue);
      expect(tracker.getActiveTaskSlots('email_composition'), isNull);
      expect(tracker.activeTask, isNull);
    });

    test('Requirement 8: Delayed async callbacks from terminated session are dropped', () async {
      final ConversationContextTracker tracker = ConversationContextTracker.instance;
      final MockLlmReasoningService mockLlm = MockLlmReasoningService();
      mockLlm.delayCompleter = Completer<LlmOrchestrationResult>();

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        llmService: mockLlm,
        contextTracker: tracker,
      );

      tracker.startNewSession('async_session_1');
      final String sessionToken = tracker.sessionId!;

      // Launch in-flight orchestration
      final Future<ToolOrchestrationOutcome> futureOutcome = orchestrator.process(
        prompt: 'Send email to team',
      );

      // User says "Go to sleep" while LLM call is in-flight
      tracker.endSession();
      expect(tracker.isSessionValid(sessionToken), isFalse);

      // Now complete the delayed async call
      mockLlm.delayCompleter!.complete(const LlmOrchestrationResult.success(
        content: 'Delayed LLM output arriving after sleep',
        toolCalls: <LlmToolCall>[],
      ));

      final ToolOrchestrationOutcome outcome = await futureOutcome;
      // Stale callback must be cleanly discarded
      expect(outcome.isSuccess, isFalse);
      expect(outcome.speechResponse, isEmpty);
      expect(tracker.history.isEmpty, isTrue);
      expect(tracker.activeTask, isNull);
    });

    test('Requirement 9: Long-term memory survives session reset', () async {
      final ConversationContextTracker tracker = ConversationContextTracker.instance;
      final MockProductivityStorage storage = MockProductivityStorage();
      final PersistentMemoryService memoryService = PersistentMemoryService(storage: storage);

      // Save long-term memory
      await memoryService.addMemory('User prefers dark mode and concise summaries.');
      final List<String> memoryBefore = await memoryService.getMemories();
      expect(memoryBefore.any((m) => m.contains('concise summaries')), isTrue);

      // Run a session and end it
      tracker.startNewSession('session_with_memory');
      tracker.recordTurn('Hello Jarvis', 'Hello!');
      tracker.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: 'temp@example.com');
      tracker.endSession();

      // Memory must survive intact
      final List<String> memoryAfter = await memoryService.getMemories();
      expect(memoryAfter, equals(memoryBefore));
    });

    test('Requirement 10: Spoken sleep and manual X dismissal parity', () async {
      final ConversationContextTracker tracker = ConversationContextTracker.instance;
      final MockTtsService mockTts = MockTtsService();

      final PerformanceCoordinator coordinator = PerformanceCoordinator(
        contextTracker: tracker,
      );

      final ListeningController controller = ListeningController(
        performanceCoordinator: coordinator,
        contextTracker: tracker,
        ttsService: mockTts,
        enableContinuousSession: true,
      );

      // Test State A: after cancelListening (manual X)
      tracker.startNewSession('session_x');
      tracker.recordTurn('query 1', 'resp 1');
      coordinator.toolOrchestrator?.ledger.registerOperation('app_launch', <String, dynamic>{'pkg': 'com.test'});
      await controller.cancelListening();

      final bool xSessionActive = tracker.isSessionActive;
      final int xHistoryLength = tracker.history.length;
      final PendingTask? xActiveTask = tracker.activeTask;
      final int xLedgerLength = coordinator.toolOrchestrator?.ledger.allEntries.length ?? 0;

      // Test State B: after goToSleep (spoken sleep)
      tracker.startNewSession('session_sleep');
      tracker.recordTurn('query 2', 'resp 2');
      coordinator.toolOrchestrator?.ledger.registerOperation('app_launch', <String, dynamic>{'pkg': 'com.test'});
      await controller.goToSleep(farewell: 'Bye');

      final bool sleepSessionActive = tracker.isSessionActive;
      final int sleepHistoryLength = tracker.history.length;
      final PendingTask? sleepActiveTask = tracker.activeTask;
      final int sleepLedgerLength = coordinator.toolOrchestrator?.ledger.allEntries.length ?? 0;

      // Exact parity
      expect(xSessionActive, equals(sleepSessionActive));
      expect(xSessionActive, isFalse);
      expect(xHistoryLength, equals(sleepHistoryLength));
      expect(xHistoryLength, 0);
      expect(xActiveTask, equals(sleepActiveTask));
      expect(xActiveTask, isNull);
      expect(xLedgerLength, equals(sleepLedgerLength));
      expect(xLedgerLength, 0);

      mockTts.dispose();
    });
  });
}
