import 'dart:async';
import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';

/// Test mock for platform actions tracking invocations
class MockPlatformActionService extends Fake implements PlatformActionService {
  final List<Map<String, dynamic>> composedEmails = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> setAlarms = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> phoneCalls = <Map<String, dynamic>>[];
  final List<String> searchedContacts = <String>[];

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
      'message': 'Alarm set for $displayHour:$displayMinutes $p',
    };
  }

  @override
  Future<Map<String, dynamic>> searchContacts({required String name}) async {
    searchedContacts.add(name);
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
      'requiresUserAction': true,
      'message': 'Calling $targetName',
    };
  }
}

/// Scripted LLM Service supporting orchestration queues and timeout simulation
class ScriptedLlmService implements LlmReasoningService {
  final List<LlmOrchestrationResult> orchestrationQueue;
  final Map<String, String> queryResponses;
  final bool simulateTimeoutOnQuery;

  ScriptedLlmService({
    List<LlmOrchestrationResult>? queue,
    Map<String, String>? queries,
    this.simulateTimeoutOnQuery = false,
  })  : orchestrationQueue = queue ?? <LlmOrchestrationResult>[],
        queryResponses = queries ?? <String, String>{};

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
      throw TimeoutException('Groq query timed out after 5000ms');
    }
    final String lower = prompt.toLowerCase();
    for (final MapEntry<String, String> entry in queryResponses.entries) {
      if (lower.contains(entry.key.toLowerCase())) {
        return LlmReasoningResult.success(answer: entry.value);
      }
    }
    return const LlmReasoningResult.success(answer: 'Processed query.');
  }

  @override
  Future<Map<String, dynamic>> searchWeb({required String query, String? searchType}) async {
    return <String, dynamic>{'success': true, 'results': <dynamic>[]};
  }
}

void main() {
  group('Stage 3: Turn-Scoped Idempotency & Confirmation Lifecycle Tests', () {
    late MockPlatformActionService platform;
    late CapabilityRegistry registry;
    late ConversationContextTracker tracker;
    late OperationLedger ledger;

    setUp(() {
      ConversationContextTracker.resetSharedInstance();
      platform = MockPlatformActionService();
      registry = CapabilityRegistry(platformService: platform);
      tracker = ConversationContextTracker.instance;
      tracker.startNewSession('test_session_stage3');
      ledger = OperationLedger();
    });

    tearDown(() {
      tracker.endSession();
      ConversationContextTracker.resetSharedInstance();
    });

    // -------------------------------------------------------------------------
    // Test 1: Duplicate tool calls within same turn are suppressed
    // -------------------------------------------------------------------------
    test('1. Duplicate tool calls in the same turn are suppressed via turn-scoped idempotency', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(
          queue: <LlmOrchestrationResult>[
            // Hop 1: Model requests search_contacts
            const LlmOrchestrationResult.success(
              toolCalls: <LlmToolCall>[
                LlmToolCall(id: 'call_1', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'Rahul'}),
              ],
            ),
            // Hop 2: Model erroneously re-emits identical search_contacts in same turn
            const LlmOrchestrationResult.success(
              toolCalls: <LlmToolCall>[
                LlmToolCall(id: 'call_2', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'Rahul'}),
              ],
            ),
            // Hop 3: Model summarizes
            const LlmOrchestrationResult.success(content: 'Found contact Rahul.'),
          ],
        ),
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Find Rahul');

      expect(outcome.isSuccess, isTrue);
      // Platform should be called only ONCE for search_contacts despite two tool calls in the turn
      expect(platform.searchedContacts.length, equals(1));
      expect(platform.searchedContacts.first, equals('Rahul'));
    });

    // -------------------------------------------------------------------------
    // Test 2: Genuinely new turn with identical request executes normally
    // -------------------------------------------------------------------------
    test('2. Genuinely new turns with identical action execute normally without false suppression', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(
          queue: <LlmOrchestrationResult>[
            // Turn 1
            const LlmOrchestrationResult.success(
              toolCalls: <LlmToolCall>[
                LlmToolCall(id: 'call_t1', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'Rahul'}),
              ],
            ),
            const LlmOrchestrationResult.success(content: 'Found Rahul in Turn 1.'),
            // Turn 2
            const LlmOrchestrationResult.success(
              toolCalls: <LlmToolCall>[
                LlmToolCall(id: 'call_t2', name: 'search_contacts', arguments: <String, dynamic>{'name_query': 'Rahul'}),
              ],
            ),
            const LlmOrchestrationResult.success(content: 'Found Rahul in Turn 2.'),
          ],
        ),
      );

      // Turn 1
      expect(tracker.currentTurnIndex, equals(0));
      await orchestrator.process(prompt: 'Find Rahul');
      expect(platform.searchedContacts.length, equals(1));
      expect(tracker.currentTurnIndex, equals(1));

      // Turn 2: User explicitly asks again
      await orchestrator.process(prompt: 'Find Rahul again');
      expect(platform.searchedContacts.length, equals(2));
      expect(tracker.currentTurnIndex, equals(2));
    });

    // -------------------------------------------------------------------------
    // Test 3: Consequential action confirmation gating for email
    // -------------------------------------------------------------------------
    test('3. Consequential action gating for manage_email requires explicit confirmation', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(
          queue: <LlmOrchestrationResult>[
            const LlmOrchestrationResult.success(
              toolCalls: <LlmToolCall>[
                LlmToolCall(
                  id: 'call_email',
                  name: 'manage_email',
                  arguments: <String, dynamic>{
                    'action': 'compose',
                    'recipient': 'lead@example.com',
                    'subject': 'Sprint Sync',
                    'body': 'Meeting at 4 PM today.',
                  },
                ),
              ],
            ),
          ],
        ),
      );

      // Turn 1: Initiation
      final ToolOrchestrationOutcome outcome1 =
          await orchestrator.process(prompt: 'Send email to lead@example.com about Sprint Sync saying Meeting at 4 PM today');

      expect(outcome1.isSuccess, isTrue);
      expect(outcome1.requiresConfirmation, isTrue);
      expect(tracker.hasPendingConfirmation, isTrue);
      expect(tracker.pendingConfirmation?.actionName, equals('manage_email'));
      expect(tracker.pendingConfirmation?.arguments['recipient'], equals('lead@example.com'));
      // Platform action must NOT have been executed yet
      expect(platform.composedEmails.isEmpty, isTrue);

      // Turn 2: Affirmative confirmation
      final ToolOrchestrationOutcome outcome2 =
          await orchestrator.process(prompt: 'Yes, please send it');

      expect(outcome2.isSuccess, isTrue);
      expect(platform.composedEmails.length, equals(1));
      expect(platform.composedEmails.first['recipient'], equals('lead@example.com'));
      expect(tracker.hasPendingConfirmation, isFalse);
    });

    // -------------------------------------------------------------------------
    // Test 4: Consequential action confirmation gating for phone calls
    // -------------------------------------------------------------------------
    test('4. Consequential action gating for place_phone_call requires explicit confirmation', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(
          queue: <LlmOrchestrationResult>[
            const LlmOrchestrationResult.success(
              toolCalls: <LlmToolCall>[
                LlmToolCall(
                  id: 'call_phone',
                  name: 'place_phone_call',
                  arguments: <String, dynamic>{
                    'target_name': 'Dr. Sharma',
                    'phone_number': '+919876543210',
                  },
                ),
              ],
            ),
          ],
        ),
      );

      // Turn 1: Gated
      final ToolOrchestrationOutcome outcome1 =
          await orchestrator.process(prompt: 'Call Dr. Sharma');

      expect(outcome1.isSuccess, isTrue);
      expect(outcome1.requiresConfirmation, isTrue);
      expect(tracker.hasPendingConfirmation, isTrue);
      expect(tracker.pendingConfirmation?.actionName, equals('place_phone_call'));
      expect(platform.phoneCalls.isEmpty, isTrue);

      // Turn 2: Confirm call
      final ToolOrchestrationOutcome outcome2 =
          await orchestrator.process(prompt: 'Confirm, go ahead');

      expect(outcome2.isSuccess, isTrue);
      expect(platform.phoneCalls.length, equals(1));
      expect(platform.phoneCalls.first['target_name'], equals('Dr. Sharma'));
      expect(tracker.hasPendingConfirmation, isFalse);
    });

    // -------------------------------------------------------------------------
    // Test 5: Consequential action confirmation gating for alarms
    // -------------------------------------------------------------------------
    test('5. Consequential action gating for manage_alarm requires explicit confirmation', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(
          queue: <LlmOrchestrationResult>[
            const LlmOrchestrationResult.success(
              toolCalls: <LlmToolCall>[
                LlmToolCall(
                  id: 'call_alarm',
                  name: 'manage_alarm',
                  arguments: <String, dynamic>{
                    'action': 'set',
                    'hour': 6,
                    'minutes': 30,
                    'label': 'Morning Workout',
                  },
                ),
              ],
            ),
          ],
        ),
      );

      final ToolOrchestrationOutcome outcome1 =
          await orchestrator.process(prompt: 'Set an alarm for 6:30 AM');

      expect(outcome1.isSuccess, isTrue);
      expect(outcome1.requiresConfirmation, isTrue);
      expect(tracker.hasPendingConfirmation, isTrue);
      expect(tracker.pendingConfirmation?.actionName, equals('manage_alarm'));
      expect(platform.setAlarms.isEmpty, isTrue);

      final ToolOrchestrationOutcome outcome2 =
          await orchestrator.process(prompt: 'Yes, set it');

      expect(outcome2.isSuccess, isTrue);
      expect(platform.setAlarms.length, equals(1));
      expect(platform.setAlarms.first['hour'], equals(6));
      expect(platform.setAlarms.first['minutes'], equals(30));
      expect(tracker.hasPendingConfirmation, isFalse);
    });

    // -------------------------------------------------------------------------
    // Test 6: Repeated confirmations are rejected and do not re-dispatch
    // -------------------------------------------------------------------------
    test('6. Repeated confirmations are rejected without executing the tool a second time', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(),
      );

      tracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'compose',
          'recipient': 'user@example.com',
          'subject': 'Report',
          'body': 'Here is the report.',
          'app': 'gmail',
        },
        confirmationPrompt: 'Send email to user@example.com?',
      );

      // Turn 1: Valid confirmation
      final ToolOrchestrationOutcome outcome1 =
          await orchestrator.process(prompt: 'Yes, send it');
      expect(outcome1.isSuccess, isTrue);
      expect(platform.composedEmails.length, equals(1));
      expect(tracker.hasPendingConfirmation, isFalse);

      // Turn 2: Repeated "Yes" confirmation token
      final ToolOrchestrationOutcome outcome2 =
          await orchestrator.process(prompt: 'Yes, send it');
      expect(outcome2.isSuccess, isFalse);
      expect(outcome2.speechResponse, contains('no pending action to confirm'));
      // Platform MUST NOT have been called again!
      expect(platform.composedEmails.length, equals(1));
    });

    // -------------------------------------------------------------------------
    // Test 7: Stale / Expired confirmation is rejected
    // -------------------------------------------------------------------------
    test('7. Stale or expired confirmation is rejected and does not execute', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(),
      );

      // Create confirmation with short 50ms timeout
      tracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'compose',
          'recipient': 'stale@example.com',
          'subject': 'Old Topic',
          'body': 'Old body',
          'app': 'gmail',
        },
        confirmationPrompt: 'Send email?',
        timeout: const Duration(milliseconds: 50),
      );

      expect(tracker.hasPendingConfirmation, isTrue);

      // Wait for timeout to expire
      await Future<void>.delayed(const Duration(milliseconds: 100));

      // User says "Yes" after timeout
      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Yes');

      expect(outcome.isSuccess, isFalse);
      expect(outcome.speechResponse, contains('no pending action to confirm'));
      expect(platform.composedEmails.isEmpty, isTrue);
      expect(tracker.hasPendingConfirmation, isFalse);
    });

    // -------------------------------------------------------------------------
    // Test 8: Explicit cancellation marks cancelled and stops execution
    // -------------------------------------------------------------------------
    test('8. Explicit cancellation marks operation cancelled and clears pending confirmation', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(),
      );

      final String opId = ledger.registerOperation(
        'manage_alarm',
        <String, dynamic>{
          'action': 'set',
          'hour': 7,
          'minutes': 0,
        },
      );

      tracker.setPendingConfirmation(
        operationId: opId,
        actionName: 'manage_alarm',
        arguments: <String, dynamic>{
          'action': 'set',
          'hour': 7,
          'minutes': 0,
        },
        confirmationPrompt: 'Set alarm for 7:00 AM?',
      );

      // User cancels
      final ToolOrchestrationOutcome outcome1 =
          await orchestrator.process(prompt: 'No, cancel it');

      expect(outcome1.isSuccess, isTrue);
      expect(outcome1.speechResponse, contains('cancelled'));
      expect(platform.setAlarms.isEmpty, isTrue);
      expect(tracker.hasPendingConfirmation, isFalse);

      final LedgerEntry? entry = ledger.getEntry(opId);
      expect(entry?.state, equals(OperationState.failed));
      expect(entry?.errorMessage, contains('User cancelled'));

      // If user says "Yes" afterwards, it must not execute
      final ToolOrchestrationOutcome outcome2 =
          await orchestrator.process(prompt: 'Yes');
      expect(outcome2.isSuccess, isFalse);
      expect(platform.setAlarms.isEmpty, isTrue);
    });

    // -------------------------------------------------------------------------
    // Test 9: Session termination wipes pending confirmation
    // -------------------------------------------------------------------------
    test('9. Session termination clears pending confirmation and rejects execution in new session', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(),
      );

      tracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'compose',
          'recipient': 'charlie@example.com',
          'subject': 'Meeting',
          'body': 'Are you free?',
          'app': 'gmail',
        },
        confirmationPrompt: 'Send email to Charlie?',
      );

      expect(tracker.hasPendingConfirmation, isTrue);

      // Session ends (e.g. user says "Go to sleep" or closes app)
      tracker.endSession();
      expect(tracker.isSessionActive, isFalse);
      expect(tracker.hasPendingConfirmation, isFalse);

      // New session starts
      tracker.startNewSession('new_fresh_session');

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Yes, send it');

      expect(outcome.isSuccess, isFalse);
      expect(outcome.speechResponse, contains('no pending action to confirm'));
      expect(platform.composedEmails.isEmpty, isTrue);
    });

    // -------------------------------------------------------------------------
    // Test 10: Session mismatch on pending confirmation is rejected
    // -------------------------------------------------------------------------
    test('10. Pending confirmation with session mismatch is rejected safely', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(),
      );

      // Artificially inject a pending confirmation originating from another session
      tracker.setPendingConfirmation(
        actionName: 'manage_email',
        sessionId: 'foreign_session_123',
        arguments: <String, dynamic>{
          'action': 'compose',
          'recipient': 'foreign@example.com',
          'subject': 'Test',
          'body': 'Test body',
          'app': 'gmail',
        },
        confirmationPrompt: 'Send foreign email?',
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Yes, proceed');

      expect(outcome.isSuccess, isFalse);
      expect(outcome.speechResponse, contains('previous session'));
      expect(platform.composedEmails.isEmpty, isTrue);
      expect(tracker.hasPendingConfirmation, isFalse);
    });

    // -------------------------------------------------------------------------
    // Test 11: Explicit network timeout test for dynamic slot generation
    // -------------------------------------------------------------------------
    test('11. Network timeout during dynamic slot generation safely falls back without crashing', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(
          simulateTimeoutOnQuery: true, // Simulates network timeout to cloud
        ),
      );

      tracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'colleague@example.com',
        'subject': 'Project Update',
      });

      // User delegates writing the body, but LLM query throws TimeoutException
      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'You can write the body yourself, keep it professional',
      );

      expect(outcome.isSuccess, isTrue);
      // Fallback synthesis must have generated a safe contextual body based on 'Project Update'
      final dynamic body = tracker.getTaskSlot('email_composition', 'body');
      expect(body, isNotNull);
      final String bodyStr = body as String;
      expect(bodyStr.isNotEmpty, isTrue);
      expect(bodyStr, contains('reaching out to provide a brief update'));
      expect(outcome.requiresConfirmation, isTrue);
      expect(tracker.hasPendingConfirmation, isTrue);
    });
  });
}
