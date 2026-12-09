import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/meaning_resolver.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/models/action_execution_result.dart';
import 'package:online_siribot/features/performance/domain/models/spoken_meaning.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';

class MockPlatformActionService implements PlatformActionService {
  final List<Map<String, dynamic>> composedEmails = <Map<String, dynamic>>[];
  final List<String> openedApps = <String>[];

  @override
  Future<Map<String, dynamic>> composeEmail({
    required String recipient,
    required String subject,
    required String body,
    String? app,
  }) async {
    final Map<String, dynamic> payload = <String, dynamic>{
      'recipient': recipient,
      'subject': subject,
      'body': body,
      'app': app,
    };
    composedEmails.add(payload);
    return <String, dynamic>{
      'success': true,
      'recipient': recipient,
      'subject': subject,
      'body': body,
      'app': app,
      'message':
          'Prepared email to $recipient in your email app. Please review and tap send.',
    };
  }

  @override
  Future<Map<String, dynamic>> openApp({
    required String appName,
    String? packageName,
  }) async {
    openedApps.add(appName);
    return <String, dynamic>{
      'success': true,
      'message': 'Opened $appName',
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class ScriptedLlmService implements LlmReasoningService {
  final List<LlmOrchestrationResult> orchestrationResponses;
  int _callIndex = 0;
  final List<String> receivedPrompts = <String>[];
  final List<List<Map<String, String>>?> receivedHistories =
      <List<Map<String, String>>?>[];

  ScriptedLlmService(this.orchestrationResponses);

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
    receivedHistories.add(conversationHistory);
    if (_callIndex < orchestrationResponses.length) {
      return orchestrationResponses[_callIndex++];
    }
    return const LlmOrchestrationResult.success(
      content: 'I have processed your request.',
    );
  }

  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    return const LlmReasoningResult.success(
      answer: 'Hi, I am writing to provide a quick update on current progress. Everything is on schedule. Best regards.',
    );
  }

  @override
  Future<Map<String, dynamic>> searchWeb({required String query, String? searchType}) async {
    return <String, dynamic>{'success': true, 'results': <dynamic>[]};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockTtsService implements TtsService {
  final List<String> spokenTexts = <String>[];
  bool _isSpeaking = false;

  @override
  bool get isSpeaking => _isSpeaking;

  @override
  Stream<bool> get isSpeakingStream => Stream<bool>.value(false);

  @override
  Future<void> speak(String text) async {
    spokenTexts.add(text);
  }

  @override
  Future<void> stop() async {
    _isSpeaking = false;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('End-to-End Email Composition Workflow Tests', () {
    test(
        '1. "Open Gmail and send an update to my manager" initiates email workflow without launching app prematurely',
        () async {
      final mockPlatform = MockPlatformActionService();
      final tracker = ConversationContextTracker();

      final scriptedLlm = ScriptedLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          content: 'What is your manager\'s email address?',
          toolCalls: <LlmToolCall>[],
        ),
      ]);

      final coordinator = PerformanceCoordinator(
        contextTracker: tracker,
        platformService: mockPlatform,
        llmService: scriptedLlm,
        ttsService: MockTtsService(),
      );

      final ActionExecutionResult result = await coordinator
          .processAndExecute('Open Gmail and send an update to my manager');

      // Must ask for recipient, NOT open Gmail immediately
      expect(mockPlatform.openedApps.contains('gmail'), isFalse);
      expect(result.speechResponse,
          equals('What is your manager\'s email address?'));
    });

    test(
        '2. Multi-turn conversation collects recipient, generates body from user instruction, reads draft, and confirms',
        () async {
      final mockPlatform = MockPlatformActionService();
      final tracker = ConversationContextTracker();

      final scriptedLlm = ScriptedLlmService(<LlmOrchestrationResult>[
        // Turn 1: User says: "Open Gmail and send an update to my manager"
        const LlmOrchestrationResult.success(
          content: 'What is your manager\'s email address?',
          toolCalls: <LlmToolCall>[],
        ),
        // Turn 2: User says: "manager@example.com"
        const LlmOrchestrationResult.success(
          content: 'What would you like the body of the update to say?',
          toolCalls: <LlmToolCall>[],
        ),
        // Turn 3: User says: "You can write the body yourself"
        const LlmOrchestrationResult.success(
          content:
              'Here is your draft email to manager@example.com. Subject: Status Update. Body: Hi, I am writing to provide a quick update on current progress. Everything is on schedule. Best regards. Would you like me to send it?',
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_draft_1',
              name: 'manage_email',
              arguments: <String, dynamic>{
                'action': 'read_draft',
                'recipient': 'manager@example.com',
                'subject': 'Status Update',
                'body':
                    'Hi, I am writing to provide a quick update on current progress. Everything is on schedule. Best regards.',
                'app': 'gmail',
              },
            ),
          ],
        ),
      ]);

      final coordinator = PerformanceCoordinator(
        contextTracker: tracker,
        platformService: mockPlatform,
        llmService: scriptedLlm,
        ttsService: MockTtsService(),
      );

      // --- Turn 1 ---
      final res1 = await coordinator
          .processAndExecute('Open Gmail and send an update to my manager');
      expect(res1.speechResponse,
          contains('What is your manager\'s email address?'));
      expect(mockPlatform.composedEmails.isEmpty, isTrue);

      // --- Turn 2 ---
      final res2 =
          await coordinator.processAndExecute('manager@example.com');
      expect(res2.speechResponse,
          contains('What would you like the body of the update to say?'));
      expect(mockPlatform.composedEmails.isEmpty, isTrue);
      // Recipient is retained in active task context
      expect(
          tracker.getTaskSlot('email_composition', 'recipient'),
          equals('manager@example.com'));

      // --- Turn 3 ---
      final res3 = await coordinator
          .processAndExecute('In the body of the mail, you can add anything yourself.');
      // Complete draft must be read aloud with confirmation request
      expect(res3.speechResponse, contains('Here is your draft email to manager@example.com'));
      expect(res3.speechResponse, contains('Subject: Status Update'));
      expect(res3.speechResponse, contains('Would you like me to send it?'));
      expect(tracker.hasPendingConfirmation, isTrue);
      expect(mockPlatform.composedEmails.isEmpty, isTrue);

      // --- Turn 4: User confirms "Yes" ---
      final res4 = await coordinator.processAndExecute('Yes');

      // Intent must be executed on platform with verified payload
      expect(mockPlatform.composedEmails.length, equals(1));
      final emailPayload = mockPlatform.composedEmails.first;
      expect(emailPayload['recipient'], equals('manager@example.com'));
      expect(emailPayload['subject'], equals('Status Update'));
      expect(emailPayload['body'],
          contains('Hi, I am writing to provide a quick update'));
      expect(emailPayload['app'], equals('gmail'));

      // Speech response must NEVER claim it was sent automatically
      expect(res4.speechResponse,
          contains('Prepared email to manager@example.com in your email app. Please review and tap send.'));
      expect(res4.speechResponse?.toLowerCase().contains('sent successfully'),
          isFalse);
    });

    test(
        '3. Affirmative confirmation variations ("send it", "looks good") correctly trigger composeEmail',
        () async {
      final mockPlatform = MockPlatformActionService();
      final tracker = ConversationContextTracker();

      final scriptedLlm = ScriptedLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          content: 'Here is your draft...',
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_draft_2',
              name: 'manage_email',
              arguments: <String, dynamic>{
                'action': 'read_draft',
                'recipient': 'ceo@company.com',
                'subject': 'Quarterly Review',
                'body': 'Here is the summary report for Q3.',
                'app': 'gmail',
              },
            ),
          ],
        ),
      ]);

      final coordinator = PerformanceCoordinator(
        contextTracker: tracker,
        platformService: mockPlatform,
        llmService: scriptedLlm,
        ttsService: MockTtsService(),
      );

      await coordinator
          .processAndExecute('Email quarterly review to ceo@company.com');
      expect(tracker.hasPendingConfirmation, isTrue);

      // User says "that looks good" (review comment: safety guard prevents premature sending)
      await coordinator.processAndExecute('that looks good');
      expect(mockPlatform.composedEmails.isEmpty, isTrue);

      // User says "send it" (explicit affirmative confirmation)
      final ActionExecutionResult res =
          await coordinator.processAndExecute('send it');
      expect(mockPlatform.composedEmails.length, equals(1));
      expect(mockPlatform.composedEmails.first['recipient'],
          equals('ceo@company.com'));
      expect(res.speechResponse, contains('Please review and tap send.'));
    });

    test('4. Cancellation ("No, don\'t send") safely discards pending email',
        () async {
      final mockPlatform = MockPlatformActionService();
      final tracker = ConversationContextTracker();

      final scriptedLlm = ScriptedLlmService(<LlmOrchestrationResult>[
        const LlmOrchestrationResult.success(
          content: 'Draft ready',
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_draft_3',
              name: 'manage_email',
              arguments: <String, dynamic>{
                'action': 'read_draft',
                'recipient': 'client@domain.com',
                'subject': 'Invoice',
                'body': 'Please find invoice attached.',
              },
            ),
          ],
        ),
      ]);

      final coordinator = PerformanceCoordinator(
        contextTracker: tracker,
        platformService: mockPlatform,
        llmService: scriptedLlm,
        ttsService: MockTtsService(),
      );

      await coordinator.processAndExecute('Send invoice to client@domain.com');
      expect(tracker.hasPendingConfirmation, isTrue);

      final res = await coordinator.processAndExecute('No, don\'t send');
      expect(mockPlatform.composedEmails.isEmpty, isTrue);
      expect(tracker.hasPendingConfirmation, isFalse);
      expect(res.speechResponse, contains('Cancelled'));
    });

    test(
        '5. CapabilityRegistry validates non-empty recipient before preparing email',
        () async {
      final mockPlatform = MockPlatformActionService();
      final registry = CapabilityRegistry(platformService: mockPlatform);

      final Map<String, dynamic> result =
          await registry.executeTool('manage_email', <String, dynamic>{
        'action': 'compose',
        'recipient': '',
        'subject': 'Test',
        'body': 'Test Body',
      });

      expect(result['success'], isFalse);
      expect(result['message'],
          contains('Cannot prepare email without a recipient address.'));
      expect(mockPlatform.composedEmails.isEmpty, isTrue);
    });

    test(
        '6. MeaningResolver does not mistake chained email requests as bare appOpen',
        () {
      final resolver = MeaningResolver();
      final SpokenMeaning meaning = resolver
          .parseLocally('Open Gmail and send an update to my manager');

      // Must NOT be treated as a simple appOpen to "gmail and send an update to my manager"
      expect(meaning.intent, isNot(equals(IntentType.appOpen)));
    });

    test(
        '7. Full multi-turn email delegation ("You can write subject yourself", "In body, you can add yourself", "Yes, it looks good")',
        () async {
      final mockPlatform = MockPlatformActionService();
      final tracker = ConversationContextTracker();

      final scriptedLlm = ScriptedLlmService(<LlmOrchestrationResult>[
        // Turn 1: "Send an update to my manager"
        const LlmOrchestrationResult.success(
          content: 'Whom would you like to send this email to? Please tell me the recipient\'s email address.',
          toolCalls: <LlmToolCall>[],
        ),
        // Turn 2: "The recipient will be rkmanigandan1606@gmail.com."
        const LlmOrchestrationResult.success(
          content: 'Got it. What would you like the subject line to be?',
          toolCalls: <LlmToolCall>[],
        ),
        // Turn 3: "You can write subject yourself."
        const LlmOrchestrationResult.success(
          content: 'Understood. What would you like the email body to say?',
          toolCalls: <LlmToolCall>[],
        ),
        // Turn 4: "In body, you can add yourself." -> all 3 slots present -> reads draft
        const LlmOrchestrationResult.success(
          content: 'Here is your draft email to rkmanigandan1606@gmail.com...',
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_draft_full',
              name: 'manage_email',
              arguments: <String, dynamic>{
                'action': 'read_draft',
                'recipient': 'rkmanigandan1606@gmail.com',
                'subject': 'Project Update',
                'body': 'Hi, I am sharing a quick update regarding our project progress. Everything is on schedule, and I will keep you posted on further developments. Best regards.',
                'app': 'gmail',
              },
            ),
          ],
        ),
      ]);

      final coordinator = PerformanceCoordinator(
        contextTracker: tracker,
        platformService: mockPlatform,
        llmService: scriptedLlm,
        ttsService: MockTtsService(),
      );

      // Turn 1:
      final res1 = await coordinator.processAndExecute('Send an update to my manager.');
      expect(res1.speechResponse, contains('recipient'));

      // Turn 2:
      final res2 = await coordinator.processAndExecute('The recipient will be rkmanigandan1606@gmail.com.');
      expect(tracker.getTaskSlot('email_composition', 'recipient'), equals('rkmanigandan1606@gmail.com'));
      expect(res2.speechResponse, contains('subject'));

      // Turn 3:
      final res3 = await coordinator.processAndExecute('You can write subject yourself.');
      expect(res3.speechResponse, contains('body'));
      expect(tracker.getTaskSlot('email_composition', 'subject'), isNotNull);
      expect(tracker.getTaskSlot('email_composition', 'subject'), isNot(equals('No Subject')));

      // Turn 4:
      final res4 = await coordinator.processAndExecute('In body, you can add yourself.');
      expect(res4.speechResponse, contains('Here is your draft email to rkmanigandan1606@gmail.com'));
      expect(res4.speechResponse, contains('Subject: Project Update'));
      expect(res4.speechResponse, contains('Would you like me to send it?'));
      expect(tracker.hasPendingConfirmation, isTrue);

      // Turn 5: "Yes, it looks good."
      final res5 = await coordinator.processAndExecute('Yes, it looks good.');
      expect(mockPlatform.composedEmails.length, equals(1));
      final emailPayload = mockPlatform.composedEmails.first;
      expect(emailPayload['recipient'], equals('rkmanigandan1606@gmail.com'));
      expect(emailPayload['subject'], equals('Project Update'));
      expect(emailPayload['body'], isNotEmpty);
      expect(emailPayload['app'], equals('gmail'));
      expect(res5.speechResponse, contains('Please review and tap send.'));
    });

    test(
        '8. Premature drafts with missing recipient or "No Subject" are rejected and prompt for missing fields',
        () async {
      final mockPlatform = MockPlatformActionService();
      final tracker = ConversationContextTracker();

      final scriptedLlm = ScriptedLlmService(<LlmOrchestrationResult>[
        // Orchestrator returns manage_email prematurely without recipient or subject
        const LlmOrchestrationResult.success(
          content: null,
          toolCalls: <LlmToolCall>[
            LlmToolCall(
              id: 'call_premature',
              name: 'manage_email',
              arguments: <String, dynamic>{
                'action': 'compose',
                'recipient': '',
                'subject': 'No Subject',
                'body': '',
              },
            ),
          ],
        ),
      ]);

      final coordinator = PerformanceCoordinator(
        contextTracker: tracker,
        platformService: mockPlatform,
        llmService: scriptedLlm,
        ttsService: MockTtsService(),
      );

      final res = await coordinator.processAndExecute('Send an update to my manager.');
      // Must NOT ask to confirm an empty email or open Gmail!
      expect(tracker.hasPendingConfirmation, isFalse);
      expect(mockPlatform.composedEmails.isEmpty, isTrue);
      expect(res.speechResponse, contains('recipient'));
    });
  });
}
