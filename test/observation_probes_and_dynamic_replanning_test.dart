import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';

/// Test mock tracking platform invocations with configurable return outcomes.
class MockPlatformActionService extends Fake implements PlatformActionService {
  final List<Map<String, dynamic>> composedEmails = <Map<String, dynamic>>[];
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
  Future<Map<String, dynamic>> searchContacts({required String name}) async {
    searchedContacts.add(name);
    if (simulateContactSearchError) {
      return <String, dynamic>{
        'success': false,
        'message': 'Contacts permission denied.',
      };
    }
    if (simulateEmptyContactSearch || name.toLowerCase() == 'unknown') {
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

/// Scripted LLM Service for multi-hop ReAct testing.
class ScriptedLlmService implements LlmReasoningService {
  final List<LlmOrchestrationResult> orchestrationQueue;
  final List<Map<String, dynamic>?> receivedToolResults = <Map<String, dynamic>?>[];

  ScriptedLlmService({List<LlmOrchestrationResult>? queue})
      : orchestrationQueue = queue ?? <LlmOrchestrationResult>[];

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
    if (toolResults != null && toolResults.isNotEmpty) {
      receivedToolResults.add(toolResults.last);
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
    return const LlmReasoningResult.success(answer: 'Query processed.');
  }

  @override
  Future<Map<String, dynamic>> searchWeb({required String query, String? searchType}) async {
    return <String, dynamic>{
      'success': true,
      'results': <dynamic>[
        <String, dynamic>{'title': 'Online Result', 'snippet': 'Information about $query'}
      ]
    };
  }
}

void main() {
  group('Stage 4: Observation Probes & Dynamic Replanning Tests', () {
    late MockPlatformActionService platform;
    late CapabilityRegistry registry;
    late ConversationContextTracker tracker;
    late OperationLedger ledger;

    setUp(() {
      ConversationContextTracker.resetSharedInstance();
      platform = MockPlatformActionService();
      registry = CapabilityRegistry(
        platformService: platform,
        webSearchHandler: (String query, String? searchType) async => <String, dynamic>{
          'status': 'success',
          'success': true,
          'answer': 'Mock web result for $query',
        },
      );
      tracker = ConversationContextTracker.instance;
      tracker.startNewSession('stage4_test_session');
      ledger = OperationLedger();
    });

    tearDown(() {
      tracker.endSession();
      ConversationContextTracker.resetSharedInstance();
    });

    // -------------------------------------------------------------------------
    // Test 1: Verified Success
    // -------------------------------------------------------------------------
    test('1. Verified Success: direct hardware or database action produces verified status and platform evidence', () async {
      final ObservationResult obs = ObservationEngine.evaluate(
        operationId: 'op_flash_1',
        toolName: 'control_device_setting',
        toolArguments: <String, dynamic>{'setting_name': 'flashlight', 'state': true},
        rawResult: <String, dynamic>{
          'success': true,
          'verified': true,
          'message': 'Flashlight turned on',
        },
      );

      expect(obs.status, equals(VerificationStatus.success));
      expect(obs.evidenceSource, equals('platform_return_value'));
      expect(obs.isVerified, isTrue);
      expect(obs.requiresReplanning, isFalse);

      final String spoken = TruthReporter.reportObservation(obs);
      expect(spoken, contains('Flashlight turned on'));
    });

    // -------------------------------------------------------------------------
    // Test 2: Verified Failure
    // -------------------------------------------------------------------------
    test('2. Verified Failure: failed execution produces failure status and triggers replanning flag', () async {
      final ObservationResult obs = ObservationEngine.evaluate(
        operationId: 'op_fail_1',
        toolName: 'search_contacts',
        toolArguments: <String, dynamic>{'name': 'UnknownPerson'},
        rawResult: <String, dynamic>{
          'success': true,
          'contacts': <Map<String, dynamic>>[],
        },
      );

      expect(obs.status, equals(VerificationStatus.failure));
      expect(obs.evidenceSource, equals('platform_return_value'));
      expect(obs.isFailure, isTrue);
      expect(obs.requiresReplanning, isTrue);
      expect(obs.suggestedAlternative, contains('phone number'));

      final String spoken = TruthReporter.reportObservation(obs);
      expect(spoken, contains('No contact found matching "UnknownPerson"'));
    });

    // -------------------------------------------------------------------------
    // Test 3: Partial Success
    // -------------------------------------------------------------------------
    test('3. Partial Success: partial execution reports partialSuccess and invites next steps', () async {
      final ObservationResult obs = ObservationEngine.evaluate(
        operationId: 'op_part_1',
        toolName: 'web_search',
        toolArguments: <String, dynamic>{'query': 'Hosur weather'},
        rawResult: <String, dynamic>{
          'success': true,
          'partial': true,
          'message': 'Retrieved forecast summary but hourly details unavailable.',
        },
      );

      expect(obs.status, equals(VerificationStatus.partialSuccess));
      expect(obs.isPartialSuccess, isTrue);
      expect(obs.requiresReplanning, isTrue);

      final String spoken = TruthReporter.reportObservation(obs);
      expect(spoken, contains('hourly details unavailable'));
    });

    // -------------------------------------------------------------------------
    // Test 4: Unknown Outcome (Third-party sandbox)
    // -------------------------------------------------------------------------
    test('4. Unknown Outcome: external media launch does not fabricate playback confirmation', () async {
      final ObservationResult obs = ObservationEngine.evaluate(
        operationId: 'op_yt_1',
        toolName: 'play_media',
        toolArguments: <String, dynamic>{'media_query': 'Interstellar theme', 'app': 'youtube'},
        rawResult: <String, dynamic>{
          'success': true,
          'message': 'Opened YouTube for "Interstellar theme"',
        },
      );

      expect(obs.status, equals(VerificationStatus.unknown));
      expect(obs.evidenceSource, equals('intent_dispatch'));
      expect(obs.isUnknown, isTrue);
      // Jarvis must NEVER report that the music/video is actually playing
      expect(obs.message, contains('cannot be directly observed without active NotificationListener'));
    });

    // -------------------------------------------------------------------------
    // Test 5: User-Action-Required Outcome (Never claim email sent or call connected)
    // -------------------------------------------------------------------------
    test('5. User-Action-Required Outcome: email compose and call dial require user action and never claim sent/connected', () async {
      // 5a: Email draft
      final ObservationResult emailObs = ObservationEngine.evaluate(
        operationId: 'op_email_1',
        toolName: 'manage_email',
        toolArguments: <String, dynamic>{'action': 'compose', 'recipient': 'chief@example.com'},
        rawResult: <String, dynamic>{
          'success': true,
          'recipient': 'chief@example.com',
          'requiresUserAction': true,
        },
      );
      expect(emailObs.status, equals(VerificationStatus.requiresUserAction));
      expect(emailObs.evidenceSource, equals('intent_dispatch'));
      expect(emailObs.message, contains('Please review and tap send'));
      expect(emailObs.message.contains('Email sent'), isFalse);

      // 5b: Phone call dialer
      final ObservationResult callObs = ObservationEngine.evaluate(
        operationId: 'op_call_1',
        toolName: 'place_phone_call',
        toolArguments: <String, dynamic>{'target_name': 'Dr. Sharma'},
        rawResult: <String, dynamic>{
          'success': true,
          'target_name': 'Dr. Sharma',
          'requiresUserAction': true,
        },
      );
      expect(callObs.status, equals(VerificationStatus.requiresUserAction));
      expect(callObs.evidenceSource, equals('intent_dispatch'));
      expect(callObs.message, contains('Please tap call to connect'));
      expect(callObs.message.contains('Call placed'), isFalse);
    });

    // -------------------------------------------------------------------------
    // Test 6: Failed Action Followed by Safe Dynamic Replanning
    // -------------------------------------------------------------------------
    test('6. Dynamic Replanning: when contact search fails, LLM receives observation failure and replans to web search', () async {
      platform.simulateEmptyContactSearch = true; // "Bob" won't be found in contacts

      final ScriptedLlmService scriptedLlm = ScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          // Hop 1: Model tries search_contacts
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'call_search_bob',
                name: 'search_contacts',
                arguments: <String, dynamic>{'name_query': 'Bob'},
              ),
            ],
          ),
          // Hop 2: Model observes failure with requires_replanning: true, and replans to web_search
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'call_web_bob',
                name: 'web_search',
                arguments: <String, dynamic>{'query': 'Bob contact office number'},
              ),
            ],
          ),
          // Hop 3: Model summarizes final truthful outcome
          const LlmOrchestrationResult.success(
            content: 'Bob was not in your local contacts, but I retrieved the office contact details via web search.',
          ),
        ],
      );

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: scriptedLlm,
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Find Bob');

      expect(outcome.isSuccess, isTrue);
      // Verify replanning occurred across hops:
      expect(platform.searchedContacts.length, equals(1));
      expect(outcome.executedTools.length, equals(2));
      // First executed tool was contact search which failed
      expect(outcome.executedTools[0]['tool'], equals('search_contacts'));
      expect(outcome.executedTools[0]['status'], equals(VerificationStatus.failure.name));
      // Second executed tool was the replanned web_search which succeeded
      expect(outcome.executedTools[1]['tool'], equals('web_search'));
      expect(outcome.executedTools[1]['status'], equals(VerificationStatus.success.name));
      // Final speech is truthful and summarizes the replanned outcome
      expect(outcome.speechResponse, contains('Bob was not in your local contacts'));
    });

    // -------------------------------------------------------------------------
    // Test 7: Prevention of Repeated Completed Actions
    // -------------------------------------------------------------------------
    test('7. Prevention of Repeated Completed Actions: completed step is not re-executed when model replans', () async {
      final ScriptedLlmService scriptedLlm = ScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          // Hop 1: Model calls search_contacts for Rahul
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'call_1',
                name: 'search_contacts',
                arguments: <String, dynamic>{'name_query': 'Rahul'},
              ),
            ],
          ),
          // Hop 2: Model mistakenly re-requests search_contacts in the same turn
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'call_2',
                name: 'search_contacts',
                arguments: <String, dynamic>{'name_query': 'Rahul'},
              ),
            ],
          ),
          // Hop 3: Completion
          const LlmOrchestrationResult.success(
            content: 'Found contact Rahul.',
          ),
        ],
      );

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: scriptedLlm,
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Find Rahul');

      expect(outcome.isSuccess, isTrue);
      // Platform was called only ONCE because turn-scoped idempotency suppressed duplicate
      expect(platform.searchedContacts.length, equals(1));
    });

    // -------------------------------------------------------------------------
    // Test 8: Retry Limits and Loop Prevention (Max 3 Hops)
    // -------------------------------------------------------------------------
    test('8. Retry Limits & Loop Prevention: ReAct loop terminates at max 3 iterations and avoids infinite loop', () async {
      platform.simulateContactSearchError = true;

      // An LLM that repeatedly asks to search contacts in a loop
      final ScriptedLlmService scriptedLlm = ScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(id: 'c1', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'test1'}),
            ],
          ),
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(id: 'c2', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'test2'}),
            ],
          ),
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(id: 'c3', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'test3'}),
            ],
          ),
          // Hop 4 should NEVER be reached because maxIterations is 3
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(id: 'c4', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'test4'}),
            ],
          ),
        ],
      );

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: scriptedLlm,
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Search contacts');

      // Loop halted safely at max iterations (3)
      expect(platform.searchedContacts.length, equals(3));
      expect(outcome.isSuccess, isFalse);
      expect(outcome.speechResponse, contains('Contacts permission denied'));
    });

    // -------------------------------------------------------------------------
    // Test 9: Session Termination During Verification / Replanning
    // -------------------------------------------------------------------------
    test('9. Session Termination: ending session mid-reasoning aborts cleanly and drops output', () async {
      final ScriptedLlmService scriptedLlm = ScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'call_t',
                name: 'search_contacts',
                arguments: <String, dynamic>{'name_query': 'Rahul'},
              ),
            ],
          ),
        ],
      );

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: scriptedLlm,
      );

      // Start processing and terminate session while in flight
      final Future<ToolOrchestrationOutcome> future = orchestrator.process(
        prompt: 'Find Rahul',
      );

      // Session is terminated during verification/replanning (e.g. user says "Go to sleep")
      tracker.endSession();

      final ToolOrchestrationOutcome outcome = await future;

      expect(outcome.isSuccess, isFalse);
      expect(outcome.speechResponse.isEmpty, isTrue);
    });

    // -------------------------------------------------------------------------
    // Test 10: Consequential-Action Confirmation Preservation During Replanning
    // -------------------------------------------------------------------------
    test('10. Consequential Action Confirmation Preservation: replanned consequential action is gated and awaits user confirmation', () async {
      platform.simulateEmptyContactSearch = true; // Contact not found

      final ScriptedLlmService scriptedLlm = ScriptedLlmService(
        queue: <LlmOrchestrationResult>[
          // Hop 1: Search contacts fails
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'c_fail',
                name: 'search_contacts',
                arguments: <String, dynamic>{'name_query': 'Dr. Sharma'},
              ),
            ],
          ),
          // Hop 2: Model replans to directly place a phone call with known emergency number
          const LlmOrchestrationResult.success(
            toolCalls: <LlmToolCall>[
              LlmToolCall(
                id: 'c_call',
                name: 'place_phone_call',
                arguments: <String, dynamic>{
                  'target_name': 'Dr. Sharma',
                  'phone_number': '+919876543210',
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
        llmService: scriptedLlm,
      );

      // Initiation turn
      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Contact Dr. Sharma');

      // Must be gated! Even though it came from replanning, consequential action gate is preserved!
      expect(outcome.isSuccess, isTrue);
      expect(outcome.requiresConfirmation, isTrue);
      expect(tracker.hasPendingConfirmation, isTrue);
      expect(tracker.pendingConfirmation?.actionName, equals('place_phone_call'));
      expect(platform.phoneCalls.isEmpty, isTrue);
    });
  });
}
