import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';

/// Test mock recording all ReAct orchestration calls, tool results, and history.
class MockReActLlmService implements LlmReasoningService {
  final List<LlmOrchestrationResult> scriptedResponses;
  int _callIndex = 0;
  final List<List<Map<String, dynamic>>?> receivedToolResults = <List<Map<String, dynamic>>?>[];
  final List<String> receivedPrompts = <String>[];

  MockReActLlmService(this.scriptedResponses);

  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    return const LlmReasoningResult.success(answer: 'Query mock response.');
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
    receivedPrompts.add(prompt);
    receivedToolResults.add(toolResults != null ? List<Map<String, dynamic>>.from(toolResults) : null);

    if (_callIndex < scriptedResponses.length) {
      return scriptedResponses[_callIndex++];
    }
    return LlmOrchestrationResult.success(
      content: 'Synthesized response for $prompt',
      model: 'qwen/qwen3.8-27b',
    );
  }

  @override
  Future<Map<String, dynamic>> searchWeb({
    required String query,
    String? searchType,
  }) async {
    return <String, dynamic>{'success': true, 'results': <dynamic>[]};
  }
}

/// Fake platform action service for testing tool invocations.
class FakePlatformActionService extends Fake implements PlatformActionService {
  final List<String> invocations = <String>[];

  @override
  Future<Map<String, dynamic>> searchContacts({required String name}) async {
    invocations.add('searchContacts:$name');
    if (name.toLowerCase().contains('rahul')) {
      return <String, dynamic>{
        'success': true,
        'contacts': <Map<String, dynamic>>[
          <String, dynamic>{'name': 'Rahul Sharma', 'phoneNumber': '+919876543210'}
        ],
        'count': 1,
        'message': 'Found 1 contact matching Rahul',
      };
    }
    return <String, dynamic>{
      'success': true,
      'contacts': <Map<String, dynamic>>[],
      'count': 0,
      'message': 'No contacts found',
    };
  }

  @override
  Future<Map<String, dynamic>> callContact({required String targetName, String? phoneNumber}) async {
    invocations.add('callContact:$targetName:$phoneNumber');
    return <String, dynamic>{
      'success': true,
      'requiresUserAction': true,
      'message': 'Opened dialer for $targetName with number $phoneNumber',
    };
  }

  @override
  Future<Map<String, dynamic>> getDeviceStatus() async {
    invocations.add('getDeviceStatus');
    return <String, dynamic>{
      'success': true,
      'verified': true,
      'batteryLevel': 85,
      'isCharging': false,
      'message': 'Battery is at 85%',
    };
  }

  @override
  Future<Map<String, dynamic>> openApp({required String appName, String? packageName}) async {
    invocations.add('openApp:$appName');
    return <String, dynamic>{
      'success': true,
      'requiresUserAction': true,
      'message': 'Opened $appName',
    };
  }

  @override
  Future<Map<String, dynamic>> toggleFlashlight({bool? state}) async {
    invocations.add('toggleFlashlight:$state');
    return <String, dynamic>{
      'success': true,
      'verified': true,
      'message': 'Flashlight turned ${state == true ? 'on' : 'off'}',
    };
  }
}

void main() {
  group('Jarvis Intelligence Engine: ReAct Multi-Hop Protocol Tests', () {
    late FakePlatformActionService platform;
    late CapabilityRegistry registry;
    late ConversationContextTracker tracker;
    late OperationLedger ledger;

    setUp(() {
      ConversationContextTracker.resetSharedInstance();
      platform = FakePlatformActionService();
      registry = CapabilityRegistry(platformService: platform);
      tracker = ConversationContextTracker.instance;
      tracker.startNewSession();
      ledger = OperationLedger();
    });

    tearDown(() {
      tracker.endSession();
      ConversationContextTracker.resetSharedInstance();
    });

    test('1. Two-hop ReAct execution: search_contacts output feeds back to model for conversational synthesis', () async {
      // Hop 1: Model requests search_contacts
      // Hop 2: Model receives tool result and synthesizes spoken answer
      final MockReActLlmService mockLlm = MockReActLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_search_101',
              name: 'search_contacts',
              arguments: <String, dynamic>{'name_query': 'Rahul'},
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          content: 'Rahul Sharma can be reached at +919876543210.',
          toolCalls: <LlmToolCall>[],
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: mockLlm,
        contextTracker: tracker,
        ledger: ledger,
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: "Find Rahul's number and tell me",
      );

      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, equals('Rahul Sharma can be reached at +919876543210.'));
      expect(outcome.executedTools.length, equals(1));
      expect(platform.invocations, contains('searchContacts:Rahul'));

      // Verify hop 2 received tool_results with matching tool_call_id
      expect(mockLlm.receivedToolResults.length, equals(2));
      expect(mockLlm.receivedToolResults[0], isNull); // Hop 1 had no prior tool results
      expect(mockLlm.receivedToolResults[1], isNotNull); // Hop 2 received tool results
      final List<Map<String, dynamic>> hop2Results = mockLlm.receivedToolResults[1]!;
      expect(hop2Results.length, equals(1));
      expect(hop2Results[0]['tool_call_id'], equals('call_search_101'));
      expect(hop2Results[0]['name'], equals('search_contacts'));
      expect(hop2Results[0]['arguments'], equals(<String, dynamic>{'name_query': 'Rahul'}));
      expect(hop2Results[0]['result']['success'], isTrue);
    });

    test('2. Two-step tool chaining: search_contacts output enables model to execute place_phone_call', () async {
      // Hop 1: search_contacts
      // Hop 2: place_phone_call with resolved number
      final MockReActLlmService mockLlm = MockReActLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_1',
              name: 'search_contacts',
              arguments: <String, dynamic>{'name_query': 'Rahul'},
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_2',
              name: 'place_phone_call',
              arguments: <String, dynamic>{
                'target_name': 'Rahul Sharma',
                'phone_number': '+919876543210',
              },
            ),
          ],
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: mockLlm,
        contextTracker: tracker,
        ledger: ledger,
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: "Find Rahul and call him",
      );

      expect(outcome.isSuccess, isTrue);
      expect(platform.invocations, contains('searchContacts:Rahul'));
      expect(outcome.requiresConfirmation, isTrue);
      expect(outcome.speechResponse, contains('I found Rahul Sharma with phone number +919876543210. Would you like me to place the call?'));
      expect(tracker.hasPendingConfirmation, isTrue);

      // Confirm with affirmative response
      final ToolOrchestrationOutcome confirmOutcome = await orchestrator.process(
        prompt: "Yes, call him",
      );

      expect(confirmOutcome.isSuccess, isTrue);
      expect(platform.invocations, contains('callContact:Rahul Sharma:+919876543210'));
      expect(confirmOutcome.speechResponse, contains('Opened dialer for Rahul Sharma with number +919876543210'));
      expect(tracker.hasPendingConfirmation, isFalse);
    });

    test('3. Interactive tool exit: open_app terminates ReAct loop immediately with truthful message', () async {
      final MockReActLlmService mockLlm = MockReActLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_app',
              name: 'open_app',
              arguments: <String, dynamic>{'app_name': 'whatsapp'},
            ),
          ],
        ),
        // If loop continued, it would call this, but interactive tools must halt loop immediately!
        const LlmOrchestrationResult.success(
          content: 'Unwanted second hop content',
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: mockLlm,
        contextTracker: tracker,
        ledger: ledger,
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'Open WhatsApp',
      );

      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, equals('Opened whatsapp'));
      expect(mockLlm.receivedPrompts.length, equals(1)); // Stopped after Hop 1!
    });

    test('4. In-flight session invalidation drops ReAct hop output', () async {
      final MockReActLlmService mockLlm = MockReActLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_dev',
              name: 'get_device_status',
              arguments: <String, dynamic>{},
            ),
          ],
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: mockLlm,
        contextTracker: tracker,
        ledger: ledger,
      );

      // Start processing and terminate session while waiting
      final Future<ToolOrchestrationOutcome> future = orchestrator.process(
        prompt: 'Check my device status',
      );

      // Terminate session
      tracker.endSession();

      final ToolOrchestrationOutcome outcome = await future;
      expect(outcome.isSuccess, isFalse);
      expect(outcome.speechResponse, isEmpty);
    });

    test('5. Max ReAct iteration limit (3 hops) prevents infinite reasoning loops', () async {
      // Scripted service always returns tool calls
      final MockReActLlmService infiniteLlm = MockReActLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_inf_1',
              name: 'get_device_status',
              arguments: <String, dynamic>{'index': 1},
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_inf_2',
              name: 'get_device_status',
              arguments: <String, dynamic>{'index': 2},
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_inf_3',
              name: 'get_device_status',
              arguments: <String, dynamic>{'index': 3},
            ),
          ],
        ),
        const LlmOrchestrationResult.success(
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_inf_4',
              name: 'get_device_status',
              arguments: <String, dynamic>{'index': 4},
            ),
          ],
        ),
      ]);

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: infiniteLlm,
        contextTracker: tracker,
        ledger: ledger,
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'Looping query',
      );

      expect(outcome.isSuccess, isTrue);
      // Strictly capped to max 3 iterations
      expect(infiniteLlm.receivedPrompts.length, equals(3));
      expect(outcome.executedTools.length, equals(3));
    });
  });
}
