import 'dart:async';
import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';
import 'package:online_siribot/features/productivity/data/services/persistent_productivity_storage.dart';
import 'package:online_siribot/features/productivity/domain/services/persistent_memory_service.dart';

/// Test mock tracking all platform action dispatches with state assertions
class ComprehensiveMockPlatformActionService extends Fake implements PlatformActionService {
  final List<Map<String, dynamic>> composedEmails = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> setAlarms = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> phoneCalls = <Map<String, dynamic>>[];
  final List<String> searchedContacts = <String>[];
  final List<Map<String, dynamic>> playedMedia = <Map<String, dynamic>>[];
  final List<bool?> toggledFlashlights = <bool?>[];

  bool simulateEmptyContactSearch = false;
  bool simulateContactSearchError = false;

  @override
  Future<Map<String, dynamic>> composeEmail({
    required String recipient,
    required String subject,
    required String body,
    String? app,
  }) async {
    final Map<String, dynamic> item = <String, dynamic>{
      'recipient': recipient,
      'subject': subject,
      'body': body,
      'app': app,
    };
    composedEmails.add(item);
    return <String, dynamic>{
      'success': true,
      'recipient': recipient,
      'subject': subject,
      'body': body,
      'app': app,
      'requiresUserAction': true,
      'message': 'Prepared email draft for $recipient',
    };
  }

  @override
  Future<Map<String, dynamic>> setAlarm({
    required int hour,
    required int minutes,
    String? label,
    bool skipUi = false,
  }) async {
    final Map<String, dynamic> item = <String, dynamic>{
      'hour': hour,
      'minutes': minutes,
      'label': label,
      'skipUi': skipUi,
    };
    setAlarms.add(item);
    final String p = hour >= 12 ? 'PM' : 'AM';
    final int displayHour = (hour == 0 || hour == 12) ? 12 : (hour % 12);
    final String displayMinutes = minutes.toString().padLeft(2, '0');
    return <String, dynamic>{
      'success': true,
      'verified': true,
      'message': 'Alarm set for $displayHour:$displayMinutes $p',
    };
  }

  @override
  Future<Map<String, dynamic>> searchContacts({required String name}) async {
    searchedContacts.add(name);
    if (simulateContactSearchError) {
      return <String, dynamic>{
        'success': false,
        'message': 'Contact provider query failed: permission denied.',
      };
    }
    if (simulateEmptyContactSearch || name.toLowerCase().contains('unknown') || name.toLowerCase().contains('bob')) {
      return <String, dynamic>{
        'tool': 'search_contacts',
        'success': true,
        'contacts': <Map<String, dynamic>>[],
        'count': 0,
        'message': 'No contacts found',
      };
    }
    return <String, dynamic>{
      'tool': 'search_contacts',
      'success': true,
      'contacts': <Map<String, dynamic>>[
        <String, dynamic>{'name': name, 'phoneNumber': '+919876543210'}
      ],
      'count': 1,
      'message': 'Found contact $name',
    };
  }

  @override
  Future<Map<String, dynamic>> callContact({
    required String targetName,
    String? phoneNumber,
  }) async {
    final Map<String, dynamic> item = <String, dynamic>{
      'target_name': targetName,
      'phone_number': phoneNumber,
    };
    phoneCalls.add(item);
    return <String, dynamic>{
      'success': true,
      'target_name': targetName,
      'phone_number': phoneNumber,
      'requiresUserAction': true,
      'message': 'Opened phone dialer for $targetName',
    };
  }

  @override
  Future<Map<String, dynamic>> playMedia({
    required String mediaQuery,
    String? app,
  }) async {
    final Map<String, dynamic> item = <String, dynamic>{
      'media_query': mediaQuery,
      'app': app,
    };
    playedMedia.add(item);
    return <String, dynamic>{
      'success': true,
      'query': mediaQuery,
      'app': app ?? 'YouTube',
      'message': 'Launched YouTube search for "$mediaQuery"',
    };
  }

  @override
  Future<Map<String, dynamic>> toggleFlashlight({bool? state}) async {
    toggledFlashlights.add(state);
    return <String, dynamic>{
      'success': true,
      'state': state ?? true,
      'verified': true,
      'message': 'Flashlight turned ${(state ?? true) ? "on" : "off"}',
    };
  }
}

/// Scripted multi-turn and multi-hop LLM service
class MultiTurnScriptedLlmService implements LlmReasoningService {
  final List<LlmOrchestrationResult> orchestrationQueue;
  final List<List<Map<String, dynamic>>?> receivedHopResults = <List<Map<String, dynamic>>?>[];
  final List<String> receivedPrompts = <String>[];
  final bool simulateTimeoutOnQuery;

  MultiTurnScriptedLlmService({
    List<LlmOrchestrationResult>? queue,
    this.simulateTimeoutOnQuery = false,
  }) : orchestrationQueue = queue ?? <LlmOrchestrationResult>[];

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
    if (toolResults != null) {
      receivedHopResults.add(List<Map<String, dynamic>>.from(toolResults));
    }
    if (orchestrationQueue.isNotEmpty) {
      return orchestrationQueue.removeAt(0);
    }
    return LlmOrchestrationResult.success(
      content: 'I have processed your request for "$prompt".',
    );
  }

  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    if (simulateTimeoutOnQuery) {
      throw TimeoutException('Upstream LLM query timed out after 5000ms');
    }
    return const LlmReasoningResult.success(answer: 'Dynamic slot content synthesized.');
  }

  @override
  Future<Map<String, dynamic>> searchWeb({required String query, String? searchType}) async {
    return <String, dynamic>{
      'success': true,
      'results': <dynamic>[
        <String, dynamic>{'title': 'Result for $query', 'snippet': 'Verified web snippet.'}
      ]
    };
  }
}

void main() {
  group('Stage 5: Comprehensive Intelligence Engine Verification & Regression Suite', () {
    late ComprehensiveMockPlatformActionService platform;
    late CapabilityRegistry registry;
    late ConversationContextTracker tracker;
    late OperationLedger ledger;
    late InMemoryProductivityStorage memoryStorage;
    late PersistentMemoryService persistentMemory;

    setUp(() {
      ConversationContextTracker.resetSharedInstance();
      platform = ComprehensiveMockPlatformActionService();
      registry = CapabilityRegistry(
        platformService: platform,
        webSearchHandler: (String query, String? searchType) async => <String, dynamic>{
          'status': 'success',
          'success': true,
          'answer': 'Mock web result for $query',
        },
      );
      tracker = ConversationContextTracker.instance;
      tracker.startNewSession('stage5_session_101');
      ledger = OperationLedger();
      memoryStorage = InMemoryProductivityStorage();
      persistentMemory = PersistentMemoryService(storage: memoryStorage);
    });

    tearDown(() {
      tracker.endSession();
      ConversationContextTracker.resetSharedInstance();
    });

    // -------------------------------------------------------------------------
    // Scenario 1: End-to-End Pipeline Execution (Understand -> Reason -> Plan -> Act -> Observe -> Verify -> Respond)
    // -------------------------------------------------------------------------
    test('1. End-to-End Pipeline: single-turn hardware action completes full 7-step intelligence cycle', () async {
      final MultiTurnScriptedLlmService llm = MultiTurnScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'call_flash',
                name: 'control_device_setting',
                arguments: <String, dynamic>{'setting_name': 'flashlight', 'state': true},
              ),
            ],
          ),
          const LlmOrchestrationResult.success(
            content: 'I have turned on the flashlight.',
          ),
        ],
      );

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: llm,
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Turn on the flashlight');

      expect(outcome.isSuccess, isTrue);
      expect(platform.toggledFlashlights.length, equals(1));
      expect(platform.toggledFlashlights.first, isTrue);
      expect(outcome.executedTools.length, equals(1));
      expect(outcome.executedTools.first['status'], equals(VerificationStatus.success.name));
      expect(outcome.executedTools.first['evidence_source'], equals('platform_return_value'));
    });

    // -------------------------------------------------------------------------
    // Scenario 2: Multi-Turn Conversational Slot Accumulation & Gating
    // -------------------------------------------------------------------------
    test('2. Multi-Turn Conversational Slot Accumulation: collects missing slots across turns and gates consequential compose', () async {
      final MultiTurnScriptedLlmService llm = MultiTurnScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          // Turn 1: Model asks for recipient
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'c_email_t1',
                name: 'manage_email',
                arguments: <String, dynamic>{
                  'action': 'compose',
                  'subject': 'Quarterly Review',
                  'body': 'Meeting notes.',
                },
              ),
            ],
          ),
          // Turn 2: With recipient provided, model outputs complete draft
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'c_email_t2',
                name: 'manage_email',
                arguments: <String, dynamic>{
                  'action': 'compose',
                  'recipient': 'lead@example.com',
                  'subject': 'Quarterly Review',
                  'body': 'Meeting notes.',
                },
              ),
            ],
          ),
        ],
      );

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: llm,
      );

      // Turn 1: User says compose email without recipient
      final ToolOrchestrationOutcome turn1 = await orchestrator.process(
        prompt: 'Draft an email about Quarterly Review saying Meeting notes',
      );
      expect(turn1.speechResponse, contains('recipient'));
      expect(platform.composedEmails.isEmpty, isTrue);
      expect(tracker.hasPendingConfirmation, isFalse);

      // Turn 2: User provides recipient address
      final ToolOrchestrationOutcome turn2 = await orchestrator.process(
        prompt: 'Send it to lead@example.com',
      );
      expect(turn2.requiresConfirmation, isTrue);
      expect(tracker.hasPendingConfirmation, isTrue);
      expect(tracker.pendingConfirmation?.arguments['recipient'], equals('lead@example.com'));
      expect(platform.composedEmails.isEmpty, isTrue);

      // Turn 3: User confirms
      final ToolOrchestrationOutcome turn3 = await orchestrator.process(
        prompt: 'Yes, please send it',
      );
      expect(turn3.isSuccess, isTrue);
      expect(platform.composedEmails.length, equals(1));
      expect(platform.composedEmails.first['recipient'], equals('lead@example.com'));
      expect(tracker.hasPendingConfirmation, isFalse);
    });

    // -------------------------------------------------------------------------
    // Scenario 3: In-Flight Slot Correction during Confirmation
    // -------------------------------------------------------------------------
    test('3. In-Flight Slot Correction: updating subject or time preserves context and requests revised confirmation', () async {
      final MultiTurnScriptedLlmService llm = MultiTurnScriptedLlmService();

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: llm,
      );

      // Pre-set pending alarm confirmation for 7:00 AM
      tracker.setPendingConfirmation(
        actionName: 'manage_alarm',
        arguments: <String, dynamic>{
          'action': 'set',
          'hour': 7,
          'minutes': 0,
        },
        confirmationPrompt: 'Set alarm for 7:00 AM?',
      );

      // User performs in-flight slot correction
      final ToolOrchestrationOutcome correction = await orchestrator.process(
        prompt: 'Actually make it 8:30 AM instead',
      );

      expect(correction.isSuccess, isTrue);
      expect(correction.requiresConfirmation, isTrue);
      expect(tracker.hasPendingConfirmation, isTrue);
      expect(tracker.pendingConfirmation?.arguments['hour'], equals(8));
      expect(tracker.pendingConfirmation?.arguments['minutes'], equals(30));
      expect(platform.setAlarms.isEmpty, isTrue); // Not dispatched yet!

      // User confirms revised alarm
      final ToolOrchestrationOutcome confirmed = await orchestrator.process(
        prompt: 'Yes, set it now',
      );

      expect(confirmed.isSuccess, isTrue);
      expect(platform.setAlarms.length, equals(1));
      expect(platform.setAlarms.first['hour'], equals(8));
      expect(platform.setAlarms.first['minutes'], equals(30));
    });

    // -------------------------------------------------------------------------
    // Scenario 4: Dynamic Replanning on Failure
    // -------------------------------------------------------------------------
    test('4. Dynamic Replanning on Failure: failed contact search pivots to web search across ReAct hops', () async {
      platform.simulateEmptyContactSearch = true; // "Bob" missing from device

      final MultiTurnScriptedLlmService llm = MultiTurnScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          // Hop 1: Search contacts
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'call_search_1',
                name: 'search_contacts',
                arguments: <String, dynamic>{'name_query': 'Bob'},
              ),
            ],
          ),
          // Hop 2: Model receives failure observation and replans to web_search
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'call_web_1',
                name: 'web_search',
                arguments: <String, dynamic>{'query': 'Bob contact office directory'},
              ),
            ],
          ),
          // Hop 3: Model summarizes
          const LlmOrchestrationResult.success(
            content: 'Bob was not found in your contacts, but I retrieved the office contact information online.',
          ),
        ],
      );

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: llm,
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Find Bob');

      expect(outcome.isSuccess, isTrue);
      expect(outcome.executedTools.length, equals(2));
      expect(outcome.executedTools[0]['tool'], equals('search_contacts'));
      expect(outcome.executedTools[0]['status'], equals(VerificationStatus.failure.name));
      expect(outcome.executedTools[1]['tool'], equals('web_search'));
      expect(outcome.executedTools[1]['status'], equals(VerificationStatus.success.name));
      expect(outcome.speechResponse, contains('Bob was not found in your contacts'));
    });

    // -------------------------------------------------------------------------
    // Scenario 5: Turn-Scoped Idempotency & Duplicate Prevention
    // -------------------------------------------------------------------------
    test('5. Turn-Scoped Idempotency: suppresses duplicate calls within turn, but allows fresh repeats in new turns', () async {
      final MultiTurnScriptedLlmService llm = MultiTurnScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          // Turn 1 Hop 1: Initial tool call
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(id: 'c1', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'Alice'}),
            ],
          ),
          // Turn 1 Hop 2: Duplicate tool emission in same turn (suppressed; loop exits)
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(id: 'c2', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'Alice'}),
            ],
          ),
          // Turn 2: User explicitly queries again in new turn (turnIndex = 1)
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(id: 'c3', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'Alice'}),
            ],
          ),
          const LlmOrchestrationResult.success(content: 'Found Alice in Turn 2.'),
        ],
      );

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: llm,
      );

      // Turn 1: Duplicate within same turn suppressed
      await orchestrator.process(prompt: 'Find Alice');
      expect(platform.searchedContacts.length, equals(1));

      // Turn 2: New turn executes normally
      await orchestrator.process(prompt: 'Find Alice again');
      expect(platform.searchedContacts.length, equals(2));
    });

    // -------------------------------------------------------------------------
    // Scenario 6: ReAct Loop Limit (Max 3 Hops)
    // -------------------------------------------------------------------------
    test('6. ReAct Loop Limit: terminates strictly at max 3 hops when tool continuously fails', () async {
      platform.simulateContactSearchError = true;

      final MultiTurnScriptedLlmService llm = MultiTurnScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          const LlmOrchestrationResult.success(toolCalls: <LlmToolCall>[LlmToolCall(id: 'c1', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'q1'})]),
          const LlmOrchestrationResult.success(toolCalls: <LlmToolCall>[LlmToolCall(id: 'c2', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'q2'})]),
          const LlmOrchestrationResult.success(toolCalls: <LlmToolCall>[LlmToolCall(id: 'c3', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'q3'})]),
          // Hop 4 must NOT be executed!
          const LlmOrchestrationResult.success(toolCalls: <LlmToolCall>[LlmToolCall(id: 'c4', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'q4'})]),
        ],
      );

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: llm,
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(prompt: 'Search contacts');
      expect(platform.searchedContacts.length, equals(3));
      expect(outcome.isSuccess, isFalse);
    });

    // -------------------------------------------------------------------------
    // Scenario 7: In-Flight Session Invalidation Safety
    // -------------------------------------------------------------------------
    test('7. In-Flight Session Invalidation: mid-turn session termination discards output immediately', () async {
      final MultiTurnScriptedLlmService llm = MultiTurnScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(id: 'c_async', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'Rahul'}),
            ],
          ),
        ],
      );

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: llm,
      );

      // Start processing and terminate session in-flight
      final Future<ToolOrchestrationOutcome> future = orchestrator.process(
        prompt: 'Search for Rahul',
      );

      tracker.endSession();

      final ToolOrchestrationOutcome outcome = await future;
      expect(outcome.isSuccess, isFalse);
      expect(outcome.speechResponse, isEmpty);
    });

    // -------------------------------------------------------------------------
    // Scenario 8: Truthful Outcomes & Sandbox Boundaries
    // -------------------------------------------------------------------------
    test('8. Truthful Outcomes: email draft and YouTube launches report intent dispatch truthfully', () async {
      // Email compose observation
      final ObservationResult emailObs = ObservationEngine.evaluate(
        operationId: 'op_test_email',
        toolName: 'manage_email',
        toolArguments: <String, dynamic>{'action': 'compose', 'recipient': 'hr@example.com'},
        rawResult: <String, dynamic>{'success': true, 'requiresUserAction': true},
      );
      expect(emailObs.status, equals(VerificationStatus.requiresUserAction));
      expect(emailObs.evidenceSource, equals('intent_dispatch'));
      expect(emailObs.message, contains('Please review and tap send'));
      expect(emailObs.message.contains('Email sent'), isFalse);

      // Media launch observation
      final ObservationResult mediaObs = ObservationEngine.evaluate(
        operationId: 'op_test_media',
        toolName: 'play_media',
        toolArguments: <String, dynamic>{'media_query': 'Mozart'},
        rawResult: <String, dynamic>{'success': true},
      );
      expect(mediaObs.status, equals(VerificationStatus.unknown));
      expect(mediaObs.evidenceSource, equals('intent_dispatch'));
      expect(mediaObs.message, contains('cannot be directly observed without active NotificationListener'));
    });

    // -------------------------------------------------------------------------
    // Scenario 9: Long-Term Memory Preservation Across Sessions
    // -------------------------------------------------------------------------
    test('9. Long-Term Memory Preservation: persistent user memory survives session termination and formats into prompt', () async {
      await persistentMemory.addMemory('User preferred name is Manikandan');
      await persistentMemory.addMemory('Preferred airline is IndiGo');

      // System prompt block formatting
      final String promptBlock = await persistentMemory.formatForSystemPrompt();
      expect(promptBlock, contains('[Persistent User Memory]'));
      expect(promptBlock, contains('User preferred name is Manikandan'));
      expect(promptBlock, contains('Preferred airline is IndiGo'));

      // Session ends
      tracker.endSession();
      tracker.startNewSession('stage5_session_102');

      // Memory must survive cleanly
      final List<String> memories = await persistentMemory.getMemories();
      expect(memories.length, equals(2));
      expect(memories.first, equals('User preferred name is Manikandan'));
    });

    // -------------------------------------------------------------------------
    // Scenario 10: Consequential Confirmation Gate Enforcement during Replanning
    // -------------------------------------------------------------------------
    test('10. Consequential Confirmation Gate during Replanning: replanned callContact must still be gated', () async {
      platform.simulateEmptyContactSearch = true; // Search fails

      final MultiTurnScriptedLlmService llm = MultiTurnScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          // Hop 1: Search fails
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(id: 'c_fail', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'Manager'}),
            ],
          ),
          // Hop 2: Model replans to place_phone_call
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(id: 'c_call', name: 'place_phone_call', arguments: <String, dynamic>{'target_name': 'Manager', 'phone_number': '+919999999999'}),
            ],
          ),
        ],
      );

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: llm,
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(prompt: 'Contact Manager');
      expect(outcome.requiresConfirmation, isTrue);
      expect(tracker.hasPendingConfirmation, isTrue);
      expect(tracker.pendingConfirmation?.actionName, equals('place_phone_call'));
      expect(platform.phoneCalls.isEmpty, isTrue); // Must not execute without confirmation!
    });
  });
}
