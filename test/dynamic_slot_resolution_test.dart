import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/fast_path_classifier.dart';
import 'package:online_siribot/core/utils/pii_scrubber.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';

/// Test mock for platform actions
class MockPlatformActionService extends Fake implements PlatformActionService {
  final List<Map<String, dynamic>> composedEmails = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> setAlarms = <Map<String, dynamic>>[];
  final List<bool?> flashlightToggles = <bool?>[];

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
  Future<Map<String, dynamic>> toggleFlashlight({bool? state}) async {
    flashlightToggles.add(state);
    return <String, dynamic>{
      'success': true,
      'verified': true,
      'message': 'Flashlight turned ${state == true ? 'on' : 'off'}',
    };
  }
}

/// Scripted LLM Service for testing dynamic slot resolution
class ScriptedLlmService implements LlmReasoningService {
  final List<LlmOrchestrationResult> orchestrationQueue;
  final Map<String, String> queryResponses;

  ScriptedLlmService([
    List<LlmOrchestrationResult>? queue,
    Map<String, String>? queries,
  ])  : orchestrationQueue = queue ?? <LlmOrchestrationResult>[],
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
    final String lower = prompt.toLowerCase();
    for (final MapEntry<String, String> entry in queryResponses.entries) {
      if (lower.contains(entry.key.toLowerCase())) {
        return LlmReasoningResult.success(answer: entry.value);
      }
    }
    if (lower.contains('speed of light')) {
      return const LlmReasoningResult.success(
        answer: 'The speed of light in vacuum is approximately 299,792 kilometers per second.',
      );
    }
    if (lower.contains('subject')) {
      return const LlmReasoningResult.success(answer: 'Project Milestone Discussion');
    }
    if (lower.contains('body')) {
      return const LlmReasoningResult.success(
        answer: 'I wanted to share that our deliverables for the upcoming milestone are on track for completion.',
      );
    }
    return const LlmReasoningResult.success(answer: 'Processed query.');
  }

  @override
  Future<Map<String, dynamic>> searchWeb({required String query, String? searchType}) async {
    return <String, dynamic>{'success': true, 'results': <dynamic>[]};
  }
}

void main() {
  group('Stage 2: Dual-Tier Regex Refactoring & Dynamic Slot Resolution Tests', () {
    late MockPlatformActionService platform;
    late CapabilityRegistry registry;
    late ConversationContextTracker tracker;
    late OperationLedger ledger;

    setUp(() {
      ConversationContextTracker.resetSharedInstance();
      platform = MockPlatformActionService();
      registry = CapabilityRegistry(platformService: platform);
      tracker = ConversationContextTracker.instance;
      tracker.startNewSession();
      ledger = OperationLedger();
    });

    tearDown(() {
      tracker.endSession();
      ConversationContextTracker.resetSharedInstance();
    });

    // -------------------------------------------------------------------------
    // Test 1: Dynamic subject slot resolution with informal phrasing (zero regex)
    // -------------------------------------------------------------------------
    test('1. Dynamic subject slot resolution with informal phrasing (zero conversational regex)', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(<LlmOrchestrationResult>[
          const LlmOrchestrationResult.success(content: 'Understood. What would you like the body to say?'),
        ]),
      );

      tracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'dev@example.com',
      });

      // Informal phrasing: "Let's call the subject Weekly Sync"
      await orchestrator.process(prompt: "Let's call the subject Weekly Sync");
      expect(tracker.getTaskSlot('email_composition', 'subject'), equals('Weekly Sync'));

      // Another informal phrasing: "Can we title it Project Roadmap?"
      await orchestrator.process(prompt: 'Can we title it Project Roadmap?');
      expect(tracker.getTaskSlot('email_composition', 'subject'), equals('Project Roadmap'));

      // Phrasing with trailing copula: "Make the headline Client Update"
      await orchestrator.process(prompt: 'Make the headline Client Update');
      expect(tracker.getTaskSlot('email_composition', 'subject'), equals('Client Update'));
    });

    // -------------------------------------------------------------------------
    // Test 2: Dynamic body slot resolution with informal phrasing
    // -------------------------------------------------------------------------
    test('2. Dynamic body slot resolution with informal phrasing', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(<LlmOrchestrationResult>[
          const LlmOrchestrationResult.success(content: 'Got it.'),
        ]),
      );

      tracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'team@example.com',
        'subject': 'Sprint Review',
      });

      // Informal phrasing with quotes: "Put 'The release is ready for deployment' as the body"
      await orchestrator.process(prompt: "Put 'The release is ready for deployment' as the body");
      expect(tracker.getTaskSlot('email_composition', 'body'), equals('The release is ready for deployment'));

      // Natural phrasing: "For the message content, write that all tests have passed"
      await orchestrator.process(prompt: 'For the message content, write that all tests have passed');
      expect(tracker.getTaskSlot('email_composition', 'body'), equals('that all tests have passed'));
    });

    // -------------------------------------------------------------------------
    // Test 3: In-flight slot correction for subject during pendingConfirmation
    // -------------------------------------------------------------------------
    test('3. In-flight slot correction for subject during pendingConfirmation', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(),
      );

      tracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'manager@example.com',
        'subject': 'Old Subject',
        'body': 'Initial draft message.',
      });

      tracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'compose',
          'recipient': 'manager@example.com',
          'subject': 'Old Subject',
          'body': 'Initial draft message.',
          'app': 'gmail',
        },
        confirmationPrompt: 'Here is your draft email to manager@example.com. Subject: Old Subject. Body: Initial draft message. Would you like me to send it?',
      );

      // Correction utterance
      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Actually, change the subject to Critical Bugfix');

      expect(outcome.isSuccess, isTrue);
      expect(outcome.requiresConfirmation, isTrue);
      expect(outcome.speechResponse, contains('Critical Bugfix'));
      expect(tracker.getTaskSlot('email_composition', 'subject'), equals('Critical Bugfix'));
      expect(tracker.pendingConfirmation?.arguments['subject'], equals('Critical Bugfix'));
    });

    // -------------------------------------------------------------------------
    // Test 4: In-flight slot correction for body during pendingConfirmation
    // -------------------------------------------------------------------------
    test('4. In-flight slot correction for body during pendingConfirmation', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(),
      );

      tracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'manager@example.com',
        'subject': 'Sprint Plan',
        'body': 'Old body text.',
      });

      tracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'compose',
          'recipient': 'manager@example.com',
          'subject': 'Sprint Plan',
          'body': 'Old body text.',
          'app': 'gmail',
        },
        confirmationPrompt: 'Send draft?',
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Actually, change the body to please review by 5 PM');

      expect(outcome.isSuccess, isTrue);
      expect(outcome.requiresConfirmation, isTrue);
      expect(outcome.speechResponse, contains('please review by 5 PM'));
      expect(tracker.getTaskSlot('email_composition', 'body'), equals('please review by 5 PM'));
      expect(tracker.pendingConfirmation?.arguments['body'], equals('please review by 5 PM'));
    });

    // -------------------------------------------------------------------------
    // Test 5: In-flight slot correction for recipient during pendingConfirmation
    // -------------------------------------------------------------------------
    test('5. In-flight slot correction for recipient during pendingConfirmation', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(),
      );

      tracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'wrong@example.com',
        'subject': 'Urgent Review',
        'body': 'Please check attached file.',
      });

      tracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'compose',
          'recipient': 'wrong@example.com',
          'subject': 'Urgent Review',
          'body': 'Please check attached file.',
          'app': 'gmail',
        },
        confirmationPrompt: 'Send draft?',
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Actually, change recipient to correct_lead@example.com');

      expect(outcome.isSuccess, isTrue);
      expect(outcome.requiresConfirmation, isTrue);
      expect(outcome.speechResponse, contains('correct_lead@example.com'));
      expect(tracker.getTaskSlot('email_composition', 'recipient'), equals('correct_lead@example.com'));
      expect(tracker.pendingConfirmation?.arguments['recipient'], equals('correct_lead@example.com'));
    });

    // -------------------------------------------------------------------------
    // Test 6: In-flight alarm time correction during pendingConfirmation
    // -------------------------------------------------------------------------
    test('6. In-flight alarm time correction during pendingConfirmation', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(),
      );

      tracker.setPendingConfirmation(
        actionName: 'manage_alarm',
        arguments: <String, dynamic>{
          'action': 'set',
          'hour': 17,
          'minutes': 0,
          'time': '5:00 PM',
          'formattedTime': '5:00 PM',
        },
        confirmationPrompt: 'Would you like me to set an alarm for 5:00 PM today?',
      );

      // Correction 1: "Actually, change it to 7:30 PM"
      final ToolOrchestrationOutcome outcome1 =
          await orchestrator.process(prompt: 'Actually, change it to 7:30 PM');

      expect(outcome1.isSuccess, isTrue);
      expect(outcome1.speechResponse, contains('7:30 PM'));
      expect(tracker.pendingConfirmation?.arguments['hour'], equals(19));
      expect(tracker.pendingConfirmation?.arguments['minutes'], equals(30));

      // Correction 2: "Make it 8 AM instead"
      final ToolOrchestrationOutcome outcome2 =
          await orchestrator.process(prompt: 'Make it 8 AM instead');

      expect(outcome2.isSuccess, isTrue);
      expect(outcome2.speechResponse, contains('8 AM'));
      expect(tracker.pendingConfirmation?.arguments['hour'], equals(8));
      expect(tracker.pendingConfirmation?.arguments['minutes'], equals(0));
    });

    // -------------------------------------------------------------------------
    // Test 7: Delegated slot resolution without leaking constraints into draft
    // -------------------------------------------------------------------------
    test('7. Delegated slot resolution without leaking constraints into draft', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(null, <String, String>{
          'body': 'I wanted to share that all deliverables are on track for completion this Friday.',
        }),
      );

      tracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'manager@example.com',
        'subject': 'Sprint Milestone',
      });

      await orchestrator.process(
        prompt: "For email of the body, fill the body yourself. Don't assume any project details.",
      );

      final dynamic body = tracker.getTaskSlot('email_composition', 'body');
      expect(body, isNotNull);
      final String bodyStr = body as String;
      expect(bodyStr.isNotEmpty, isTrue);
      expect(bodyStr, contains('deliverables are on track'));
      // Verify constraints are not copied verbatim into the body
      expect(bodyStr.toLowerCase(), isNot(contains('fill the body yourself')));
      expect(bodyStr.toLowerCase(), isNot(contains("don't assume")));
      expect(bodyStr.toLowerCase(), isNot(contains('project details')));
    });

    // -------------------------------------------------------------------------
    // Test 8: Tier A format validation: RFC email syntax verification
    // -------------------------------------------------------------------------
    test('8. Tier A format validation: RFC email syntax verification', () {
      final RegExp rfcEmailRegex = RegExp(r'\b[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}\b');

      // Valid RFC syntax
      expect(rfcEmailRegex.hasMatch('user@example.com'), isTrue);
      expect(rfcEmailRegex.hasMatch('first.last+tag@sub.domain.co'), isTrue);
      expect(rfcEmailRegex.hasMatch('kartik@gmail.com'), isTrue);

      // Invalid strings
      expect(rfcEmailRegex.hasMatch('not_an_email'), isFalse);
      expect(rfcEmailRegex.hasMatch('user@'), isFalse);
      expect(rfcEmailRegex.hasMatch('@domain.com'), isFalse);
      expect(rfcEmailRegex.hasMatch('user at domain dot com'), isFalse);
    });

    // -------------------------------------------------------------------------
    // Test 9: Tier A PII scrubbing masks sensitive credentials before network dispatch
    // -------------------------------------------------------------------------
    test('9. Tier A PII scrubbing masks tokens before network dispatch', () {
      final String input = 'My password is supersecret123 and card is 4532-1234-5678-9010.';
      final String scrubbed = PiiScrubber.scrub(input);

      expect(scrubbed, contains('[REDACTED_SECRET]'));
      expect(scrubbed, contains('[REDACTED_CARD]'));
      expect(scrubbed, isNot(contains('supersecret123')));
      expect(scrubbed, isNot(contains('4532-1234-5678-9010')));
      expect(PiiScrubber.containsPii(input), isTrue);
    });

    // -------------------------------------------------------------------------
    // Test 10: Tier A FastPathClassifier hardware flashlight toggle (<= 50ms)
    // -------------------------------------------------------------------------
    test('10. Tier A FastPathClassifier hardware flashlight toggle (<= 50ms)', () {
      final FastPathResult onResult = FastPathClassifier.evaluate('turn on flashlight');
      expect(onResult.isHit, isTrue);
      expect(onResult.matchedAction, equals('flashlight_on'));
      expect(onResult.meaning?.slots['setting_target']?.value, equals('flashlight'));
      expect(onResult.meaning?.slots['setting_state']?.value, equals('true'));

      final FastPathResult offResult = FastPathClassifier.evaluate('turn off torch');
      expect(offResult.isHit, isTrue);
      expect(offResult.matchedAction, equals('flashlight_off'));
      expect(offResult.meaning?.slots['setting_state']?.value, equals('false'));
    });

    // -------------------------------------------------------------------------
    // Test 11: Topic shift during confirmation expires pending action safely
    // -------------------------------------------------------------------------
    test('11. Topic shift during confirmation expires pending action safely', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(<LlmOrchestrationResult>[
          const LlmOrchestrationResult.success(
            content: 'The speed of light in vacuum is approximately 299,792 kilometers per second.',
          ),
        ]),
      );

      tracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'compose',
          'recipient': 'sarah@example.com',
          'subject': 'Sync',
          'body': 'Meeting at 3 PM',
        },
        confirmationPrompt: 'Send email?',
      );

      expect(tracker.hasPendingConfirmation, isTrue);

      // User shifts topic completely to a general knowledge question
      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'What is the speed of light?');

      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('299,792'));
      // The pending email confirmation was safely expired and discarded
      expect(tracker.hasPendingConfirmation, isFalse);
      expect(platform.composedEmails.isEmpty, isTrue);
    });

    // -------------------------------------------------------------------------
    // Test 12: Complete multi-turn email composition lifecycle
    // -------------------------------------------------------------------------
    test('12. Complete multi-turn email composition lifecycle', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: tracker,
        llmService: ScriptedLlmService(
          <LlmOrchestrationResult>[
            // Turn 1: Asking for subject
            const LlmOrchestrationResult.success(
              content: 'Got it. What would you like the subject line to be?',
            ),
            // Turn 2: Asking for body
            const LlmOrchestrationResult.success(
              content: 'Understood. What would you like the email body to say?',
            ),
          ],
          <String, String>{
            'body': 'I wanted to share that our deliverables for the project milestone are on track.',
          },
        ),
      );

      // Turn 1: Specify recipient
      final ToolOrchestrationOutcome turn1 =
          await orchestrator.process(prompt: 'I want to send an email to alex@example.com');
      expect(turn1.isSuccess, isTrue);
      expect(tracker.getTaskSlot('email_composition', 'recipient'), equals('alex@example.com'));

      // Turn 2: Specify subject via informal phrasing (zero regex)
      final ToolOrchestrationOutcome turn2 =
          await orchestrator.process(prompt: "Let's name the subject Project Milestone");
      expect(turn2.isSuccess, isTrue);
      expect(tracker.getTaskSlot('email_composition', 'subject'), equals('Project Milestone'));

      // Turn 3: Delegate body generation with constraint
      final ToolOrchestrationOutcome turn3 =
          await orchestrator.process(prompt: 'You can write the body yourself, keep it professional');
      expect(turn3.isSuccess, isTrue);
      expect(tracker.getTaskSlot('email_composition', 'body'), isNotNull);
      expect(turn3.requiresConfirmation, isTrue);
      expect(tracker.hasPendingConfirmation, isTrue);

      // Turn 4: User confirms draft
      final ToolOrchestrationOutcome turn4 = await orchestrator.process(prompt: 'Yes, send it');
      expect(turn4.isSuccess, isTrue);
      expect(platform.composedEmails.length, equals(1));
      expect(platform.composedEmails.first['recipient'], equals('alex@example.com'));
      expect(platform.composedEmails.first['subject'], equals('Project Milestone'));
      expect(tracker.hasPendingConfirmation, isFalse);
      expect(tracker.hasActiveTask, isFalse);
    });
  });
}
