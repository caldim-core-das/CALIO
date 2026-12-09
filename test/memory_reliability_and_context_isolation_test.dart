import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:online_siribot/features/productivity/domain/services/persistent_memory_service.dart';
import 'package:online_siribot/features/productivity/data/services/persistent_productivity_storage.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';
import 'package:online_siribot/features/performance/domain/services/action_dispatcher.dart';
import 'package:online_siribot/features/performance/domain/models/action_execution_result.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/core/services/tts_service.dart';

class RecordingLlmService implements LlmReasoningService {
  String? lastPrompt;
  String? lastPersistentMemory;
  List<Map<String, String>>? lastHistory;
  LlmOrchestrationResult nextOrchestrationResult = const LlmOrchestrationResult.success(
    content: "I have processed your request.",
  );

  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    lastPrompt = prompt;
    lastHistory = conversationHistory;
    return const LlmReasoningResult.success(answer: "Mock answer");
  }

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
    lastPrompt = prompt;
    lastPersistentMemory = persistentMemory;
    lastHistory = conversationHistory;
    return nextOrchestrationResult;
  }

  @override
  Future<Map<String, dynamic>> searchWeb({
    required String query,
    String? searchType,
  }) async {
    return <String, dynamic>{'query': query, 'results': <dynamic>[]};
  }
}

class MockTtsService implements TtsService {
  final List<String> spokenUtterances = <String>[];

  @override
  Future<void> speak(String text) async {
    spokenUtterances.add(text);
  }

  @override
  Future<void> stop() async {}

  @override
  bool get isSpeaking => false;

  @override
  void dispose() {}

  @override
  Stream<bool> get isSpeakingStream => Stream<bool>.empty();
}

class FaultyStorage implements PersistentProductivityStorage {
  bool shouldFail = false;
  final Map<String, String> _store = <String, String>{};

  @override
  Future<String?> readString(String key) async {
    if (shouldFail) throw PlatformException(code: 'STORAGE_READ_ERROR', message: 'Simulated disk read error');
    return _store[key];
  }

  @override
  Future<void> writeString(String key, String? value) async {
    if (shouldFail) throw PlatformException(code: 'STORAGE_WRITE_ERROR', message: 'Simulated disk write error');
    if (value == null) {
      _store.remove(key);
    } else {
      _store[key] = value;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late InMemoryProductivityStorage storage;
  late ConversationContextTracker tracker;
  late RecordingLlmService llmService;
  late MockTtsService tts;

  setUp(() {
    storage = InMemoryProductivityStorage();
    tracker = ConversationContextTracker();
    ConversationContextTracker.instance = tracker;
    llmService = RecordingLlmService();
    tts = MockTtsService();
  });

  tearDown(() {
    ConversationContextTracker.resetSharedInstance();
  });

  group('Memory Reliability and Conversation Context Isolation Suite', () {
    test('1. Save Python as a user memory', () async {
      final PersistentMemoryService memoryService = PersistentMemoryService(
        storage: storage,
        userId: 'default_user',
      );
      final CapabilityRegistry registry = CapabilityRegistry(
        persistentMemoryService: memoryService,
      );
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llmService,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
      );

      // Execute saving Python preference
      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'Remember that my preferred programming language is Python.',
      );

      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('Python'));

      final List<String> saved = await memoryService.getMemories(forceRefresh: true);
      expect(saved.length, equals(1));
      expect(saved.first, contains('Python'));
    });

    test('2. Reload the service and verify Python is still available', () async {
      // First instance saves Python
      final PersistentMemoryService memoryService1 = PersistentMemoryService(
        storage: storage,
        userId: 'default_user',
      );
      await memoryService1.addMemory('My preferred programming language is Python');

      // Second instance represents app restart reading from storage
      final PersistentMemoryService reloadedService = PersistentMemoryService(
        storage: storage,
        userId: 'default_user',
      );
      final List<String> loaded = await reloadedService.loadMemories();

      expect(loaded.length, equals(1));
      expect(loaded.first, equals('My preferred programming language is Python'));
    });

    test('3. Start a new conversation and verify Python remains available', () async {
      final PersistentMemoryService memoryService = PersistentMemoryService(
        storage: storage,
        userId: 'default_user',
      );
      await memoryService.addMemory('My preferred programming language is Python');

      final CapabilityRegistry registry = CapabilityRegistry(
        persistentMemoryService: memoryService,
      );
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llmService,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
      );

      // End previous session
      tracker.endSession();

      // Start new conversation session
      tracker.startNewSession('new_conversation_session_42');
      expect(tracker.sessionId, equals('new_conversation_session_42'));

      // User asks about programming language in new session
      await orchestrator.process(prompt: 'What is my preferred programming language?');

      expect(llmService.lastPersistentMemory, isNotNull);
      expect(llmService.lastPersistentMemory, contains('Python'));
    });

    test('4. Verify previous email-task details are not injected into the new conversation', () async {
      final PersistentMemoryService memoryService = PersistentMemoryService(
        storage: storage,
        userId: 'default_user',
      );
      await memoryService.addMemory('My preferred programming language is Python');

      final CapabilityRegistry registry = CapabilityRegistry(
        persistentMemoryService: memoryService,
      );
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llmService,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
      );

      // Session 1: User works on an email task
      tracker.startNewSession('session_email_draft');
      tracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'kartik123@gmail.com',
        'subject': 'Daily Update',
        'body': 'Completed today tasks.',
      });

      expect(tracker.getActiveTaskSlots('email_composition')?['recipient'], equals('kartik123@gmail.com'));

      // Session 1 ends (e.g. user goes to sleep or dismisses overlay)
      tracker.endSession();

      expect(tracker.activeTask, isNull);
      expect(tracker.getActiveTaskSlots('email_composition'), isNull);

      // Session 2 begins
      tracker.startNewSession('session_new_morning');
      await orchestrator.process(prompt: 'What is my preferred programming language?');

      // Verify persistent memory contains Python but NOT the old email task context!
      expect(llmService.lastPersistentMemory, contains('Python'));
      expect(llmService.lastPersistentMemory, isNot(contains('kartik123@gmail.com')));
    });

    test('5. Verify temporary task context can be cleared without deleting long-term memories', () async {
      final PersistentMemoryService memoryService = PersistentMemoryService(
        storage: storage,
        userId: 'default_user',
      );
      await memoryService.addMemory('My preferred programming language is Python');

      tracker.startNewSession('test_session');
      tracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'test@example.com',
        'body': 'Draft body',
      });

      // Clear temporary task context
      tracker.clearActiveTask();
      tracker.endSession();

      expect(tracker.activeTask, isNull);
      expect(tracker.history.isEmpty, isTrue);

      // Long-term memories must remain completely intact!
      final List<String> memories = await memoryService.getMemories(forceRefresh: true);
      expect(memories.length, equals(1));
      expect(memories.first, contains('Python'));
    });

    test('6. Verify different user IDs cannot access each others memories', () async {
      final PersistentMemoryService aliceMemory = PersistentMemoryService(
        storage: storage,
        userId: 'alice_123',
      );
      final PersistentMemoryService bobMemory = PersistentMemoryService(
        storage: storage,
        userId: 'bob_456',
      );

      await aliceMemory.addMemory('Alice preferred language is Python');
      await bobMemory.addMemory('Bob preferred language is Rust');

      final List<String> aliceLoaded = await aliceMemory.getMemories(forceRefresh: true);
      final List<String> bobLoaded = await bobMemory.getMemories(forceRefresh: true);

      expect(aliceLoaded, contains('Alice preferred language is Python'));
      expect(aliceLoaded, isNot(contains('Bob preferred language is Rust')));

      expect(bobLoaded, contains('Bob preferred language is Rust'));
      expect(bobLoaded, isNot(contains('Alice preferred language is Python')));
    });

    test('7. Verify failed persistence does not produce a false success response', () async {
      final FaultyStorage faultyStorage = FaultyStorage()..shouldFail = true;
      final PersistentMemoryService memoryService = PersistentMemoryService(
        storage: faultyStorage,
        userId: 'default_user',
      );
      final CapabilityRegistry registry = CapabilityRegistry(
        persistentMemoryService: memoryService,
      );
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llmService,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'Remember that my preferred programming language is Python.',
      );

      expect(outcome.isSuccess, isFalse);
      expect(outcome.speechResponse, contains('unable to save'));
      expect(outcome.speechResponse, isNot(contains("I've saved")));
    });

    test('8. Verify old pending confirmations cannot execute in a new conversation', () async {
      final PersistentMemoryService memoryService = PersistentMemoryService(
        storage: storage,
        userId: 'default_user',
      );
      final CapabilityRegistry registry = CapabilityRegistry(
        persistentMemoryService: memoryService,
      );
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llmService,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
      );

      // Session 1: create pending confirmation for clear_user_memories
      tracker.startNewSession('session_1');
      tracker.setPendingConfirmation(
        actionName: 'clear_user_memories',
        arguments: const <String, dynamic>{},
        confirmationPrompt: 'Are you sure you want to forget all saved memories?',
        sessionId: 'session_1',
      );

      expect(tracker.hasPendingConfirmation, isTrue);

      // Session 1 ends, Session 2 begins
      tracker.startNewSession('session_2');

      // User says "Yes" in Session 2
      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'Yes, proceed.',
      );

      // Old confirmation must NOT execute!
      expect(tracker.hasPendingConfirmation, isFalse);
      expect(outcome.speechResponse, isNot(contains('cleared all your saved memories')));
    });

    test('9. Verify memory update and deletion still work', () async {
      final PersistentMemoryService memoryService = PersistentMemoryService(
        storage: storage,
        userId: 'default_user',
      );
      await memoryService.addMemory('My preferred programming language is Python');

      // Update to Rust
      final updateRes = await memoryService.updateMemory(
        targetQuery: 'programming language',
        newFact: 'My preferred programming language is Rust',
      );
      expect(updateRes.success, isTrue);

      final List<String> afterUpdate = await memoryService.getMemories(forceRefresh: true);
      expect(afterUpdate.length, equals(1));
      expect(afterUpdate.first, equals('My preferred programming language is Rust'));

      // Delete memory
      final delRes = await memoryService.deleteMemory('programming language');
      expect(delRes.success, isTrue);

      final List<String> afterDelete = await memoryService.getMemories(forceRefresh: true);
      expect(afterDelete.isEmpty, isTrue);
    });

    test('10. Verify "Go to sleep" clears active session and task context while preserving long-term memory', () async {
      final PersistentMemoryService memoryService = PersistentMemoryService(
        storage: storage,
        userId: 'default_user',
      );
      await memoryService.addMemory('My preferred programming language is Python');

      final ActionDispatcher dispatcher = ActionDispatcher(
        contextTracker: tracker,
      );
      final PerformanceCoordinator coordinator = PerformanceCoordinator(
        actionDispatcher: dispatcher,
        ttsService: tts,
        contextTracker: tracker,
        persistentMemoryService: memoryService,
      );

      // Start active session with active email task
      tracker.startNewSession('active_session_10');
      tracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'manager@work.com',
        'subject': 'Status Report',
      });

      expect(tracker.isSessionActive, isTrue);
      expect(tracker.activeTask, isNotNull);

      // Spoken "Go to sleep"
      final ActionExecutionResult result = await coordinator.processAndExecute('Go to sleep.');

      expect(result.status, equals(ActionExecutionStatus.success));
      expect(result.speechResponse, anyOf(contains('Going to sleep now'), contains("I'm going to sleep now")));
      expect(result.platformResult?['isSleep'], isTrue);

      // Task context is cleared and session is inactive
      expect(tracker.isSessionActive, isFalse);
      expect(tracker.activeTask, isNull);
      expect(tracker.history.isEmpty, isTrue);

      // Long-term memory remains safe and intact
      final List<String> saved = await memoryService.getMemories(forceRefresh: true);
      expect(saved.length, equals(1));
      expect(saved.first, contains('Python'));
    });

    test('11. Verify dropping or restarting an email draft prevents hijacking responses', () async {
      final PersistentMemoryService memoryService = PersistentMemoryService(
        storage: storage,
        userId: 'default_user',
      );
      final CapabilityRegistry registry = CapabilityRegistry(
        persistentMemoryService: memoryService,
      );
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llmService,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
      );

      tracker.startNewSession('test_drop_session');
      tracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'old_kartik@gmail.com',
        'subject': 'Old Subject',
        'body': 'Old Body',
      });

      // User says: "It's an old mail. Now we need to drop a new mail."
      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: "It's an old mail. Now we need to drop a new mail.",
      );

      // It must NOT prompt the old draft to old_kartik@gmail.com!
      expect(outcome.requiresConfirmation, isFalse);
      expect(outcome.speechResponse, isNot(contains('old_kartik@gmail.com')));
      // Old slots must be gone
      expect(tracker.getActiveTaskSlots('email_composition')?['recipient'], isNull);
    });
  });
}
