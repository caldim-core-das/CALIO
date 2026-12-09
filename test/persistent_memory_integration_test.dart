import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/models/action_execution_result.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';
import 'package:online_siribot/features/productivity/data/services/persistent_productivity_storage.dart';
import 'package:online_siribot/features/productivity/domain/services/persistent_memory_service.dart';

/// Test mock that records arguments passed to orchestrate().
class RecordingLlmService implements LlmReasoningService {
  final List<String> receivedPrompts = <String>[];
  final List<String?> receivedPersistentMemories = <String?>[];
  final List<List<Map<String, dynamic>>?> receivedToolResults = <List<Map<String, dynamic>>?>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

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
    receivedPrompts.add(prompt);
    receivedPersistentMemories.add(persistentMemory);
    receivedToolResults.add(toolResults);

    // Return a conversational response
    return const LlmOrchestrationResult.success(
      content: 'I have processed your request with your personalized context.',
      toolCalls: <LlmToolCall>[],
    );
  }

  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? persistentMemory,
    String? currentDeviceTime,
    String? model,
  }) async {
    return const LlmReasoningResult.success(answer: 'Reasoning answer.');
  }
}

/// Mock platform service to prevent platform crashes during coordinator execution.
class MockActionService implements PlatformActionService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<Map<String, dynamic>> openApp({required String appName, String? packageName}) async {
    return <String, dynamic>{'success': true, 'message': 'Opened $appName'};
  }
}

/// Mock storage that simulates storage read/write errors.
class FailingProductivityStorage implements PersistentProductivityStorage {
  bool shouldFail = true;

  @override
  Future<String?> readString(String key) async {
    if (shouldFail) {
      throw PlatformException(code: 'STORAGE_UNAVAILABLE', message: 'Simulated storage failure');
    }
    return null;
  }

  @override
  Future<void> writeString(String key, String? value) async {
    if (shouldFail) {
      throw PlatformException(code: 'STORAGE_WRITE_ERROR', message: 'Simulated write failure');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Persistent Memory Integration Tests (Implementation Task 1)', () {
    late InMemoryProductivityStorage storage;
    late PersistentMemoryService memoryService;
    late ConversationContextTracker tracker;
    late RecordingLlmService llmService;
    late MockActionService platformService;
    late CapabilityRegistry registry;
    late ToolOrchestrator orchestrator;
    late PerformanceCoordinator coordinator;

    setUp(() {
      ConversationContextTracker.resetSharedInstance();
      storage = InMemoryProductivityStorage();
      memoryService = PersistentMemoryService(storage: storage);
      tracker = ConversationContextTracker.instance;
      llmService = RecordingLlmService();
      platformService = MockActionService();
      registry = CapabilityRegistry(platformService: platformService);

      orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llmService,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
      );

      coordinator = PerformanceCoordinator(
        toolOrchestrator: orchestrator,
        contextTracker: tracker,
        llmService: llmService,
        persistentMemoryService: memoryService,
        platformService: platformService,
        ttsService: MethodChannelTtsService(),
      );
    });

    tearDown(() {
      tracker.endSession();
      ConversationContextTracker.resetSharedInstance();
    });

    // -------------------------------------------------------------------------
    // Test 1: Memory can be saved
    // -------------------------------------------------------------------------
    test('1. A memory can be saved and persists in memory service', () async {
      final bool added = await memoryService.addMemory('User preferred language is English');
      expect(added, isTrue);

      final List<String> memories = await memoryService.getMemories();
      expect(memories.length, equals(1));
      expect(memories.first, equals('User preferred language is English'));
    });

    // -------------------------------------------------------------------------
    // Test 2: Saved memory can be retrieved
    // -------------------------------------------------------------------------
    test('2. Multiple saved memories can be retrieved with exact content', () async {
      await memoryService.addMemory('User wakes up at 7:00 AM');
      await memoryService.addMemory('User prefers metric units (km/h, Celsius)');

      final List<String> memories = await memoryService.getMemories();
      expect(memories.length, equals(2));
      expect(memories, contains('User wakes up at 7:00 AM'));
      expect(memories, contains('User prefers metric units (km/h, Celsius)'));
    });

    // -------------------------------------------------------------------------
    // Test 3: Retrieved memories enter the actual LLM system prompt
    // -------------------------------------------------------------------------
    test('3. Retrieved memories enter the actual LLM system prompt via ToolOrchestrator', () async {
      await memoryService.addMemory('User preferred airline is IndiGo');
      await memoryService.addMemory('Home city is Bangalore');

      tracker.startNewSession('test_session_301');
      await orchestrator.process(prompt: 'What flights are available?');

      expect(llmService.receivedPersistentMemories.isNotEmpty, isTrue);
      final String? promptMemory = llmService.receivedPersistentMemories.last;
      expect(promptMemory, isNotNull);
      expect(promptMemory, contains('[Persistent User Memory]:'));
      expect(promptMemory, contains('User preferred airline is IndiGo'));
      expect(promptMemory, contains('Home city is Bangalore'));
    });

    // -------------------------------------------------------------------------
    // Test 4: The LLM receives updated memory in a subsequent conversation
    // -------------------------------------------------------------------------
    test('4. The LLM receives updated memory in a subsequent conversation', () async {
      // Conversation 1
      tracker.startNewSession('conv_session_1');
      await memoryService.addMemory('User works as a Software Engineer');
      await coordinator.processAndExecute('Help me draft a schedule');

      expect(llmService.receivedPersistentMemories.last, contains('User works as a Software Engineer'));
      expect(llmService.receivedPersistentMemories.last, isNot(contains('Favorite drink is Matcha')));

      // User updates memories in between sessions
      tracker.endSession();
      await memoryService.addMemory('Favorite drink is Matcha');

      // Conversation 2
      tracker.startNewSession('conv_session_2');
      await coordinator.processAndExecute('Recommend a drink');

      final String? secondTurnMemory = llmService.receivedPersistentMemories.last;
      expect(secondTurnMemory, contains('User works as a Software Engineer'));
      expect(secondTurnMemory, contains('Favorite drink is Matcha'));
    });

    // -------------------------------------------------------------------------
    // Test 5: Memory survives application restart using persistent storage
    // -------------------------------------------------------------------------
    test('5. Memory survives application restart using persistent storage', () async {
      // Session 1: Service instance 1 writes to underlying storage
      final PersistentMemoryService serviceBeforeRestart =
          PersistentMemoryService(storage: storage);
      await serviceBeforeRestart.addMemory('User wife name is Ananya');
      await serviceBeforeRestart.addMemory('Office address is Indiranagar, Bangalore');

      // Simulate complete app restart: new service instance reading from the same storage
      final PersistentMemoryService serviceAfterRestart =
          PersistentMemoryService(storage: storage);

      final List<String> restored = await serviceAfterRestart.getMemories();
      expect(restored.length, equals(2));
      expect(restored, contains('User wife name is Ananya'));
      expect(restored, contains('Office address is Indiranagar, Bangalore'));

      final String formatted = await serviceAfterRestart.formatForSystemPrompt();
      expect(formatted, contains('[Persistent User Memory]:'));
      expect(formatted, contains('User wife name is Ananya'));
    });

    // -------------------------------------------------------------------------
    // Test 6: Different users cannot access each other's memories (Isolation)
    // -------------------------------------------------------------------------
    test('6. User Isolation: different users cannot access each other memories', () async {
      final PersistentMemoryService aliceMemory =
          PersistentMemoryService(storage: storage, userId: 'user_alice');
      final PersistentMemoryService bobMemory =
          PersistentMemoryService(storage: storage, userId: 'user_bob');

      await aliceMemory.addMemory('Alice preference: likes Earl Grey tea');
      await bobMemory.addMemory('Bob preference: likes Black Coffee');

      final List<String> aliceList = await aliceMemory.getMemories();
      final List<String> bobList = await bobMemory.getMemories();

      // Alice only sees Alice's memories
      expect(aliceList.length, equals(1));
      expect(aliceList.first, contains('Alice preference'));
      expect(aliceList.any((m) => m.contains('Bob')), isFalse);

      // Bob only sees Bob's memories
      expect(bobList.length, equals(1));
      expect(bobList.first, contains('Bob preference'));
      expect(bobList.any((m) => m.contains('Alice')), isFalse);

      // System prompts are completely isolated
      final String alicePrompt = await aliceMemory.formatForSystemPrompt();
      final String bobPrompt = await bobMemory.formatForSystemPrompt();

      expect(alicePrompt, contains('Earl Grey tea'));
      expect(alicePrompt, isNot(contains('Black Coffee')));

      expect(bobPrompt, contains('Black Coffee'));
      expect(bobPrompt, isNot(contains('Earl Grey tea')));
    });

    // -------------------------------------------------------------------------
    // Test 7: Empty memory does not break prompt construction
    // -------------------------------------------------------------------------
    test('7. Empty memory does not break prompt construction', () async {
      await memoryService.clearAllMemories();
      final String emptyPromptBlock = await memoryService.formatForSystemPrompt();
      expect(emptyPromptBlock, isEmpty);

      tracker.startNewSession('empty_mem_session');
      final ActionExecutionResult result =
          await coordinator.processAndExecute('Hello Jarvis, how are you?');

      expect(result.status, equals(ActionExecutionStatus.success));
      // Persistent memory was passed as null or active context only without crashing
      expect(llmService.receivedPrompts.isNotEmpty, isTrue);
    });

    // -------------------------------------------------------------------------
    // Test 8: Storage errors do not crash the reasoning pipeline
    // -------------------------------------------------------------------------
    test('8. Storage errors do not crash the reasoning pipeline', () async {
      final FailingProductivityStorage failingStorage = FailingProductivityStorage();
      final PersistentMemoryService resilientService =
          PersistentMemoryService(storage: failingStorage);

      // Verify methods return safe defaults without throwing exceptions
      final List<String> memories = await resilientService.getMemories();
      expect(memories, isEmpty);

      final bool addResult = await resilientService.addMemory('Some fact');
      expect(addResult, isFalse);

      final String promptBlock = await resilientService.formatForSystemPrompt();
      expect(promptBlock, isEmpty);

      // Orchestrator with failing storage does not crash
      final ToolOrchestrator resilientOrchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llmService,
        persistentMemoryService: resilientService,
        contextTracker: tracker,
      );

      final ToolOrchestrationOutcome outcome =
          await resilientOrchestrator.process(prompt: 'What can you do?');
      expect(outcome.isSuccess, isTrue);
    });

    // -------------------------------------------------------------------------
    // Test 9: Secret & Credential Filtering Gate
    // -------------------------------------------------------------------------
    test('9. Secret & Credential Filtering Gate prevents storing sensitive secrets', () async {
      final bool passAdded = await memoryService.addMemory('My password is SuperSecret123!');
      final bool keyAdded = await memoryService.addMemory('My API key is sk-1234567890abcdef');
      final bool tokenAdded = await memoryService.addMemory('bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9');

      expect(passAdded, isFalse);
      expect(keyAdded, isFalse);
      expect(tokenAdded, isFalse);

      final List<String> memories = await memoryService.getMemories();
      expect(memories, isEmpty);

      // Non-sensitive preferences are allowed
      final bool prefAdded = await memoryService.addMemory('I prefer concise bullet points in answers');
      expect(prefAdded, isTrue);
      expect((await memoryService.getMemories()).length, equals(1));
    });

    // -------------------------------------------------------------------------
    // Test 10: Relevance Query Prioritization for Large Memory Pools
    // -------------------------------------------------------------------------
    test('10. Relevance Query Prioritization filters relevant memories for large pools', () async {
      await memoryService.addMemory('User dog name is Bruno');
      await memoryService.addMemory('User car is a Honda Civic');
      await memoryService.addMemory('User preferred airline is IndiGo');
      await memoryService.addMemory('User preferred cuisine is Italian');
      await memoryService.addMemory('User coffee preference is Espresso');
      await memoryService.addMemory('User lives in Bangalore');

      // Query specifically asking about flight/travel
      final String travelPrompt =
          await memoryService.formatForSystemPrompt(query: 'Book a flight with my favorite airline');

      expect(travelPrompt, contains('airline is IndiGo'));
    });
  });
}
