import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';
import 'package:online_siribot/features/productivity/data/services/persistent_productivity_storage.dart';
import 'package:online_siribot/features/productivity/domain/services/persistent_memory_service.dart';

/// Scripted mock LLM service supporting sequential multi-hop responses.
class ScriptedMemoryLlmService implements LlmReasoningService {
  final List<LlmOrchestrationResult> scriptedResponses;
  final List<String> receivedPrompts = <String>[];
  final List<String?> receivedPersistentMemories = <String?>[];
  final List<List<Map<String, dynamic>>?> receivedToolResults = <List<Map<String, dynamic>>?>[];
  int _callIndex = 0;

  ScriptedMemoryLlmService(this.scriptedResponses);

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

    if (_callIndex < scriptedResponses.length) {
      return scriptedResponses[_callIndex++];
    }
    return const LlmOrchestrationResult.success(
      content: 'Default memory response.',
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
    return const LlmReasoningResult.success(answer: 'Memory reasoning answer.');
  }
}

/// Mock platform service to prevent platform crashes during coordinator execution.
class MockPlatformActionService implements PlatformActionService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<Map<String, dynamic>> openApp({required String appName, String? packageName}) async {
    return <String, dynamic>{'success': true, 'message': 'Opened $appName'};
  }
}

/// Mock storage that simulates storage write errors.
class FailingStorage implements PersistentProductivityStorage {
  @override
  Future<String?> readString(String key) async => null;

  @override
  Future<void> writeString(String key, String? value) async {
    throw PlatformException(code: 'STORAGE_FAILURE', message: 'Simulated storage write error');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Voice-Based Memory Management Suite (Implementation Task 2)', () {
    late InMemoryProductivityStorage storage;
    late PersistentMemoryService memoryService;
    late CapabilityRegistry registry;
    late ConversationContextTracker tracker;
    late MockPlatformActionService platformService;
    late OperationLedger ledger;

    setUp(() {
      ConversationContextTracker.resetSharedInstance();
      storage = InMemoryProductivityStorage();
      memoryService = PersistentMemoryService(storage: storage);
      platformService = MockPlatformActionService();
      registry = CapabilityRegistry(
        platformService: platformService,
        persistentMemoryService: memoryService,
      );
      tracker = ConversationContextTracker.instance;
      ledger = OperationLedger();
    });

    tearDown(() {
      tracker.endSession();
      ConversationContextTracker.resetSharedInstance();
    });

    // -------------------------------------------------------------------------
    // Test 1: Saving a memory through a tool call
    // -------------------------------------------------------------------------
    test('1. Saving a memory through a tool call executes and updates storage', () async {
      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        // Hop 1: Request save_user_memory
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_save_1',
              name: 'save_user_memory',
              arguments: <String, dynamic>{
                'fact': 'User prefers short answers',
                'category': 'preference',
              },
            ),
          ],
        ),
        // Hop 2: Synthesize confirmation
        const LlmOrchestrationResult.success(
          content: 'Understood, I will remember that you prefer short answers.',
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llm,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
        ledger: ledger,
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Remember that I prefer short answers.');

      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('short answers'));

      // Verify memory exists in storage
      final List<String> saved = await memoryService.getMemories();
      expect(saved.length, equals(1));
      expect(saved.first, equals('User prefers short answers'));

      // Verify tool result was fed back to LLM in Hop 2
      expect(llm.receivedToolResults.length, equals(2));
      expect(llm.receivedToolResults[1]!.first['result']['success'], isTrue);
    });

    // -------------------------------------------------------------------------
    // Test 2: Recalling a specific memory
    // -------------------------------------------------------------------------
    test('2. Recalling a specific memory searches storage and returns matching facts', () async {
      await memoryService.addMemory('User preferred programming language is Python');
      await memoryService.addMemory('User favorite coffee is Espresso');

      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_search_1',
              name: 'search_user_memories',
              arguments: <String, dynamic>{'query': 'programming language'},
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          content: 'Your preferred programming language is Python.',
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llm,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
        ledger: ledger,
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: "What's my preferred programming language?");

      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('Python'));

      // Check tool execution result
      final Map<String, dynamic> toolResult = llm.receivedToolResults[1]!.first['result'] as Map<String, dynamic>;
      expect(toolResult['success'], isTrue);
      expect(toolResult['count'], equals(1));
      expect(toolResult['memories'], contains('User preferred programming language is Python'));
    });

    // -------------------------------------------------------------------------
    // Test 3: Listing saved memories
    // -------------------------------------------------------------------------
    test('3. Listing saved memories returns full collection when query is empty', () async {
      await memoryService.addMemory('Prefers dark mode');
      await memoryService.addMemory('Wakes up at 6:30 AM');

      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_list_1',
              name: 'search_user_memories',
              arguments: <String, dynamic>{},
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          content: 'I remember that you prefer dark mode and wake up at 6:30 AM.',
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llm,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
        ledger: ledger,
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'What do you remember about me?');

      expect(outcome.isSuccess, isTrue);
      final Map<String, dynamic> toolResult = llm.receivedToolResults[1]!.first['result'] as Map<String, dynamic>;
      expect(toolResult['count'], equals(2));
      expect(toolResult['memories'], contains('Prefers dark mode'));
      expect(toolResult['memories'], contains('Wakes up at 6:30 AM'));
    });

    // -------------------------------------------------------------------------
    // Test 4: Updating an existing memory (contradiction prevention)
    // -------------------------------------------------------------------------
    test('4. Updating an existing memory replaces previous preference without creating duplicates', () async {
      await memoryService.addMemory('User prefers short answers');

      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_update_1',
              name: 'update_user_memory',
              arguments: <String, dynamic>{
                'target_query': 'short answers',
                'new_fact': 'User prefers detailed explanations instead of short answers',
              },
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          content: 'I have updated your answer preference to detailed explanations.',
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llm,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
        ledger: ledger,
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'I now prefer detailed explanations instead of short answers.',
      );

      expect(outcome.isSuccess, isTrue);

      final List<String> current = await memoryService.getMemories();
      expect(current.length, equals(1));
      expect(current.first, equals('User prefers detailed explanations instead of short answers'));
      expect(current.any((m) => m == 'User prefers short answers'), isFalse);
    });

    // -------------------------------------------------------------------------
    // Test 5: Deleting a specific memory
    // -------------------------------------------------------------------------
    test('5. Deleting a specific memory removes the target cleanly', () async {
      await memoryService.addMemory('User prefers short answers');
      await memoryService.addMemory('User preferred airline is Emirates');

      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_del_1',
              name: 'delete_user_memory',
              arguments: <String, dynamic>{'target_query': 'short answers'},
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          content: 'I have forgotten your preference for short answers.',
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llm,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
        ledger: ledger,
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Forget that I prefer short answers.');

      expect(outcome.isSuccess, isTrue);

      final List<String> remaining = await memoryService.getMemories();
      expect(remaining.length, equals(1));
      expect(remaining.first, equals('User preferred airline is Emirates'));
    });

    // -------------------------------------------------------------------------
    // Test 6: Confirming before deleting all memories
    // -------------------------------------------------------------------------
    test('6. Confirming before deleting all memories gates execution until explicit affirmation', () async {
      await memoryService.addMemory('Memory 1');
      await memoryService.addMemory('Memory 2');

      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_clear_1',
              name: 'clear_user_memories',
              arguments: <String, dynamic>{},
            ),
          ],
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llm,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
        ledger: ledger,
      );

      tracker.startNewSession('clear_mem_session');

      // Turn 1: User requests clear all memories
      final ToolOrchestrationOutcome turn1 =
          await orchestrator.process(prompt: 'Forget everything you remember about me.');

      // Must be gated!
      expect(turn1.requiresConfirmation, isTrue);
      expect(turn1.speechResponse, contains('Are you sure you want to forget all saved memories?'));
      expect(tracker.hasPendingConfirmation, isTrue);

      // Memories are NOT deleted yet
      expect((await memoryService.getMemories()).length, equals(2));

      // Turn 2: User explicitly confirms
      final ToolOrchestrationOutcome turn2 =
          await orchestrator.process(prompt: 'Yes, proceed.');

      expect(turn2.isSuccess, isTrue);
      expect(turn2.speechResponse, contains('cleared all your saved memories'));
      expect(tracker.hasPendingConfirmation, isFalse);

      // Memories are now permanently cleared
      expect((await memoryService.getMemories()).isEmpty, isTrue);
    });

    // -------------------------------------------------------------------------
    // Test 7: Rejecting sensitive credentials
    // -------------------------------------------------------------------------
    test('7. Rejecting sensitive credentials prevents storing passwords or API keys', () async {
      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_sec_1',
              name: 'save_user_memory',
              arguments: <String, dynamic>{
                'fact': 'My secret password is CorrectHorseBatteryStaple123!',
              },
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          content: 'I cannot store passwords or credentials in memory.',
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llm,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
        ledger: ledger,
      );

      await orchestrator.process(prompt: 'Remember my password');

      final List<String> stored = await memoryService.getMemories();
      expect(stored, isEmpty);

      final Map<String, dynamic> toolResult = llm.receivedToolResults[1]!.first['result'] as Map<String, dynamic>;
      expect(toolResult['success'], isFalse);
      expect(toolResult['message'], contains('Refused to save memory'));
    });

    // -------------------------------------------------------------------------
    // Test 8: Handling ambiguous deletion requests
    // -------------------------------------------------------------------------
    test('8. Handling ambiguous deletion requests asks user for clarification instead of guessing', () async {
      await memoryService.addMemory('User favorite dessert is Chocolate Ice Cream');
      await memoryService.addMemory('User favorite pastry is Chocolate Cake');

      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_ambig_1',
              name: 'delete_user_memory',
              arguments: <String, dynamic>{'target_query': 'chocolate'},
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          content: 'You have multiple chocolate memories. Which one would you like to delete?',
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llm,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
        ledger: ledger,
      );

      await orchestrator.process(prompt: 'Forget the chocolate preference');

      // Ambiguity check: neither memory should be deleted
      final List<String> remaining = await memoryService.getMemories();
      expect(remaining.length, equals(2));

      final Map<String, dynamic> toolResult = llm.receivedToolResults[1]!.first['result'] as Map<String, dynamic>;
      expect(toolResult['success'], isFalse);
      expect(toolResult['is_ambiguous'], isTrue);
      expect((toolResult['matches'] as List).length, equals(2));
    });

    // -------------------------------------------------------------------------
    // Test 9: Preserving user isolation
    // -------------------------------------------------------------------------
    test('9. User isolation prevents cross-user access to memories', () async {
      final PersistentMemoryService aliceMemory =
          PersistentMemoryService(storage: storage, userId: 'user_alice');
      final PersistentMemoryService bobMemory =
          PersistentMemoryService(storage: storage, userId: 'user_bob');

      await aliceMemory.addMemory('Alice lives in London');
      await bobMemory.addMemory('Bob lives in Tokyo');

      final CapabilityRegistry bobRegistry = CapabilityRegistry(
        platformService: platformService,
        persistentMemoryService: bobMemory,
      );

      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_bob_1',
              name: 'search_user_memories',
              arguments: <String, dynamic>{},
            ),
          ],
        ),
      ]);

      final ToolOrchestrator bobOrchestrator = ToolOrchestrator(
        capabilityRegistry: bobRegistry,
        llmService: llm,
        persistentMemoryService: bobMemory,
        contextTracker: tracker,
      );

      await bobOrchestrator.process(prompt: 'What is my city?');

      final Map<String, dynamic> toolResult = llm.receivedToolResults[1]!.first['result'] as Map<String, dynamic>;
      expect(toolResult['memories'], contains('Bob lives in Tokyo'));
      expect(toolResult['memories'], isNot(contains('Alice lives in London')));
    });

    // -------------------------------------------------------------------------
    // Test 10: Making changes available in subsequent conversations
    // -------------------------------------------------------------------------
    test('10. Memory modifications are immediately available in subsequent conversations', () async {
      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        // Turn 1: Save memory
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_add_1',
              name: 'save_user_memory',
              arguments: <String, dynamic>{'fact': 'Prefers morning meetings before 11 AM'},
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          content: 'Got it. I will keep that in mind.',
        ),
        // Turn 2: Follow-up query
        const LlmOrchestrationResult.success(
          content: 'Scheduling for 10 AM based on your preference.',
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llm,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
        ledger: ledger,
      );

      tracker.startNewSession('sess_1');
      await orchestrator.process(prompt: 'Keep in mind: I prefer morning meetings before 11 AM.');

      // Session ends, new session begins
      tracker.endSession();
      tracker.startNewSession('sess_2');

      await orchestrator.process(prompt: 'When should we meet?');

      // The second turn's persistentMemory parameter sent to LLM must contain the saved preference!
      expect(llm.receivedPersistentMemories.last, contains('morning meetings before 11 AM'));
    });

    // -------------------------------------------------------------------------
    // Test 11: Handling storage failures
    // -------------------------------------------------------------------------
    test('11. Storage failures return structured error without crashing the ReAct loop', () async {
      final FailingStorage failingStorage = FailingStorage();
      final PersistentMemoryService failingService =
          PersistentMemoryService(storage: failingStorage);
      final CapabilityRegistry failingRegistry = CapabilityRegistry(
        platformService: platformService,
        persistentMemoryService: failingService,
      );

      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_fail_1',
              name: 'save_user_memory',
              arguments: <String, dynamic>{'fact': 'Some fact'},
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          content: 'I had trouble saving that memory.',
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: failingRegistry,
        llmService: llm,
        persistentMemoryService: failingService,
        contextTracker: tracker,
        ledger: ledger,
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Save this fact');

      expect(outcome.isSuccess, isTrue); // ReAct loop gracefully handled error and synthesized output
      final Map<String, dynamic> toolResult = llm.receivedToolResults[1]!.first['result'] as Map<String, dynamic>;
      expect(toolResult['success'], isFalse);
    });

    // -------------------------------------------------------------------------
    // Test 12: Preserving the existing ReAct and confirmation lifecycle
    // -------------------------------------------------------------------------
    test('12. Preserves ReAct multi-hop execution across memory and device tools', () async {
      final ScriptedMemoryLlmService llm = ScriptedMemoryLlmService(<LlmOrchestrationResult>[
        // Hop 1: Save memory
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'hop1',
              name: 'save_user_memory',
              arguments: <String, dynamic>{'fact': 'User likes dark theme'},
            ),
          ],
        ),
        // Hop 2: Verify by searching memory
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'hop2',
              name: 'search_user_memories',
              arguments: <String, dynamic>{'query': 'dark theme'},
            ),
          ],
        ),
        // Hop 3: Final synthesis
        const LlmOrchestrationResult.success(
          content: 'I have saved your dark theme preference and confirmed it in your profile.',
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: llm,
        persistentMemoryService: memoryService,
        contextTracker: tracker,
        ledger: ledger,
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'Remember that I like dark theme and confirm what is stored.',
      );

      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('confirmed it in your profile'));
      expect(outcome.executedTools.length, equals(2));
      expect(outcome.executedTools[0]['tool'], equals('save_user_memory'));
      expect(outcome.executedTools[1]['tool'], equals('search_user_memories'));
    });
  });
}
