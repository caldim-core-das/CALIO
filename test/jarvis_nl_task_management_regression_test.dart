import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/meaning_resolver.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/models/action_execution_result.dart';
import 'package:online_siribot/features/performance/domain/models/performance_action.dart';
import 'package:online_siribot/features/performance/domain/models/spoken_meaning.dart';
import 'package:online_siribot/features/performance/domain/services/action_dispatcher.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/fast_path_classifier.dart';
import 'package:online_siribot/features/performance/domain/services/knowledge_reasoning_engine.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';

class MockPlatformActionService implements PlatformActionService {
  final List<Map<String, dynamic>> composedEmails = <Map<String, dynamic>>[];
  final List<String> openedApps = <String>[];
  final List<Map<String, dynamic>> playedMedia = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> setAlarms = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> controlledDevices = <Map<String, dynamic>>[];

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
      'message': 'Prepared email to $recipient in your email app. Please review and tap send.',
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
  Future<Map<String, dynamic>> playMedia({
    required String mediaQuery,
    String? app,
  }) async {
    playedMedia.add(<String, dynamic>{'query': mediaQuery, 'app': app});
    return <String, dynamic>{
      'success': true,
      'query': mediaQuery,
      'message': 'Opened YouTube search results for "$mediaQuery". Please tap the video you would like to play.',
      'isSearchResults': true,
      'requiresUserAction': true,
    };
  }

  @override
  Future<Map<String, dynamic>> setAlarm({
    required int hour,
    required int minutes,
    String? label,
    bool skipUi = false,
  }) async {
    final Map<String, dynamic> p = <String, dynamic>{
      'hour': hour,
      'minutes': minutes,
      'label': label,
      'skipUi': skipUi,
    };
    setAlarms.add(p);
    final String period = hour >= 12 ? 'PM' : 'AM';
    final int displayHour = (hour == 0 || hour == 12) ? 12 : (hour % 12);
    final String displayMinutes = minutes.toString().padLeft(2, '0');
    final String formattedTime = '$displayHour:$displayMinutes $period';
    return <String, dynamic>{
      'success': true,
      'message': 'Your alarm has been set for $formattedTime.',
    };
  }

  @override
  Future<Map<String, dynamic>> controlDevice({
    required String settingName,
    Map<String, dynamic>? params,
  }) async {
    controlledDevices.add(<String, dynamic>{
      'setting': settingName,
      'params': params,
    });
    return <String, dynamic>{
      'success': true,
      'message': settingName == 'flashlight'
          ? (params?['state'] == 'true' ? 'Flashlight turned on.' : 'Flashlight turned off.')
          : 'Adjusted $settingName',
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class ScriptedLlmService implements LlmReasoningService {
  final List<LlmOrchestrationResult> orchestrationResponses;
  final Map<String, String> queryResponses;
  int _callIndex = 0;
  final List<String> receivedPrompts = <String>[];

  ScriptedLlmService([
    List<LlmOrchestrationResult>? responses,
    this.queryResponses = const <String, String>{},
  ]) : orchestrationResponses = responses ?? <LlmOrchestrationResult>[];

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
    if (_callIndex < orchestrationResponses.length) {
      return orchestrationResponses[_callIndex++];
    }
    return LlmOrchestrationResult.success(
      content: 'I have processed your request for $prompt.',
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
    if (lower.contains('api')) {
      return const LlmReasoningResult.success(
        answer: 'An API, or Application Programming Interface, is a set of rules and protocols enabling software applications to communicate and exchange data.',
      );
    }
    if (lower.contains('python') && lower.contains('javascript')) {
      return const LlmReasoningResult.success(
        answer: 'Python is a readable server-side language, while JavaScript is an event-driven language for web browsers.',
      );
    }
    if (lower.contains('deadline') || lower.contains('project deadline')) {
      return const LlmReasoningResult.success(
        answer: 'I am writing to provide an update on the project deadline and our milestone progress.',
      );
    }
    if (lower.contains('subject')) {
      return const LlmReasoningResult.success(answer: 'Project Deadline Update');
    }
    if (lower.contains('body')) {
      return const LlmReasoningResult.success(
        answer: 'I wanted to share that our deliverables for the upcoming milestone are on track for completion this Friday.',
      );
    }
    return const LlmReasoningResult.success(
      answer: 'I have analyzed your request and prepared the response.',
    );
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
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late MockPlatformActionService mockPlatform;
  late MockTtsService mockTts;
  late ConversationContextTracker contextTracker;
  late OperationLedger ledger;
  late CapabilityRegistry capabilityRegistry;

  setUp(() {
    mockPlatform = MockPlatformActionService();
    mockTts = MockTtsService();
    contextTracker = ConversationContextTracker();
    ledger = OperationLedger();
    capabilityRegistry = CapabilityRegistry(
      platformService: mockPlatform,
    );
  });

  group('20 Mandatory Natural-Language Understanding & Task Management Regression Scenarios', () {
    // -------------------------------------------------------------------------
    // Scenario 1: Dynamic Email Generation (delegated body)
    // -------------------------------------------------------------------------
    test('Scenario 1: Dynamic email generation (delegated body) without canned templates', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedLlmService(),
      );
      contextTracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'manager@example.com',
        'subject': 'AI project milestone',
      });
      await orchestrator.process(prompt: 'You can write the body yourself');
      final dynamic body = contextTracker.getTaskSlot('email_composition', 'body');
      expect(body, isNotNull);
      expect((body as String).isNotEmpty, isTrue);
      // Strictly verify no canned template text or fake names
      expect(body, isNot(contains('Project Update')));
      expect(body, isNot(contains('Dear RK Manigandan')));
      expect(body, isNot(contains('[Your Name]')));
    });

    // -------------------------------------------------------------------------
    // Scenario 2: Dynamic Email Generation with User-Provided Topic
    // -------------------------------------------------------------------------
    test('Scenario 2: Dynamic email generation with user-provided topic ("Write an email about the project deadline")', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedLlmService(<LlmOrchestrationResult>[
          const LlmOrchestrationResult.success(
            content: "Whom would you like to send this email to? Please tell me the recipient's email address.",
          ),
        ]),
      );
      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Write an email about the project deadline');
      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('recipient'));
      expect(contextTracker.activeTask?.taskType, 'email_composition');
    });

    // -------------------------------------------------------------------------
    // Scenario 3: User-Provided Exact Slots
    // -------------------------------------------------------------------------
    test('Scenario 3: User-provided exact slots preserved without alteration', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedLlmService(<LlmOrchestrationResult>[
          const LlmOrchestrationResult.success(content: 'Understood.'),
        ]),
      );
      contextTracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'lead@example.com',
      });
      await orchestrator.process(prompt: 'Subject will be Urgent Review');
      expect(contextTracker.getTaskSlot('email_composition', 'subject'), 'Urgent Review');

      await orchestrator.process(prompt: 'Body will be Please check the attached report');
      expect(contextTracker.getTaskSlot('email_composition', 'body'), 'Please check the attached report');
    });

    // -------------------------------------------------------------------------
    // Scenario 4: Delegated Writing with Minimal Context
    // -------------------------------------------------------------------------
    test('Scenario 4: Delegated writing with minimal context ("In body, you can add anything yourself")', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedLlmService(),
      );
      contextTracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'lead@example.com',
        'subject': 'Sync Discussion',
      });
      await orchestrator.process(prompt: 'In body, you can add anything yourself');
      final dynamic body = contextTracker.getTaskSlot('email_composition', 'body');
      expect(body, isNotNull);
      expect((body as String).isNotEmpty, isTrue);
      expect(body, isNot(contains('[Project Name]')));
    });

    // -------------------------------------------------------------------------
    // Scenario 5: Recipient Extraction from Natural Language
    // -------------------------------------------------------------------------
    test('Scenario 5: Recipient extraction from natural language ("Send an email to sarah@example.com")', () async {
      final FastPathResult result = FastPathClassifier.evaluate('Send an email to sarah@example.com');
      expect(result.isHit, isTrue);
      expect(result.meaning!.getSlot('recipient'), 'sarah@example.com');
      expect(result.meaning!.getSlot('response'), contains('subject'));
    });

    // -------------------------------------------------------------------------
    // Scenario 6: Draft Presentation and User Confirmation ('Yes')
    // -------------------------------------------------------------------------
    test('Scenario 6: Draft presentation and user confirmation ("Yes") executes compose', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedLlmService(),
      );
      contextTracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'sarah@example.com',
        'subject': 'Urgent Review',
        'body': 'Please check the attached report.',
      });
      contextTracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'compose',
          'recipient': 'sarah@example.com',
          'subject': 'Urgent Review',
          'body': 'Please check the attached report.',
          'app': 'gmail',
        },
        confirmationPrompt: 'Here is your draft email to sarah@example.com. Subject: Urgent Review. Body: Please check the attached report. Would you like me to send it?',
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Yes');
      expect(outcome.isSuccess, isTrue);
      expect(mockPlatform.composedEmails.length, 1);
      expect(mockPlatform.composedEmails.first['recipient'], 'sarah@example.com');
      expect(contextTracker.hasActiveTask, isFalse);
    });

    // -------------------------------------------------------------------------
    // Scenario 7: Draft Presentation and User Rejection ('No')
    // -------------------------------------------------------------------------
    test('Scenario 7: Draft presentation and user rejection ("No") cancels draft cleanly', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedLlmService(),
      );
      contextTracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'sarah@example.com',
      });
      contextTracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{'action': 'compose'},
        confirmationPrompt: 'Send draft?',
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'No, cancel it');
      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('Cancelled'));
      expect(mockPlatform.composedEmails.isEmpty, isTrue);
      expect(contextTracker.hasActiveTask, isFalse);
    });

    // -------------------------------------------------------------------------
    // Scenario 8: Alarm Setting Command (5 PM) -> Asks Confirmation
    // -------------------------------------------------------------------------
    test('Scenario 8: Alarm setting command ("Set alarm for 5 PM today") asks explicit confirmation with exact time', () async {
      final ActionDispatcher dispatcher = ActionDispatcher(
        platformActionService: mockPlatform,
        contextTracker: contextTracker,
      );
      final MeaningResolver resolver = MeaningResolver(
        contextTracker: contextTracker,
      );
      final PerformanceCoordinator coordinator = PerformanceCoordinator(
        meaningResolver: resolver,
        actionDispatcher: dispatcher,
        ttsService: mockTts,
        contextTracker: contextTracker,
      );

      final ActionExecutionResult result =
          await coordinator.processAndExecute('Set alarm for 5 PM today');
      expect(result.status, ActionExecutionStatus.success);
      expect(result.speechResponse, 'Would you like me to set an alarm for 5:00 PM today?');
      expect(contextTracker.hasPendingConfirmation, isTrue);
      expect(contextTracker.pendingConfirmation?.arguments['hour'], 17);
      expect(contextTracker.pendingConfirmation?.arguments['minutes'], 0);
      expect(mockPlatform.setAlarms.isEmpty, isTrue); // Must not execute before confirmation!
    });

    // -------------------------------------------------------------------------
    // Scenario 9: Alarm Setting Command (6 PM) -> Asks Confirmation
    // -------------------------------------------------------------------------
    test('Scenario 9: Alarm setting command ("Set alarm for 6 PM today") asks explicit confirmation with exact time', () async {
      final ActionDispatcher dispatcher = ActionDispatcher(
        platformActionService: mockPlatform,
        contextTracker: contextTracker,
      );
      final MeaningResolver resolver = MeaningResolver(
        contextTracker: contextTracker,
      );
      final PerformanceCoordinator coordinator = PerformanceCoordinator(
        meaningResolver: resolver,
        actionDispatcher: dispatcher,
        ttsService: mockTts,
        contextTracker: contextTracker,
      );

      final ActionExecutionResult result =
          await coordinator.processAndExecute('Set alarm for 6 PM today');
      expect(result.status, ActionExecutionStatus.success);
      expect(result.speechResponse, 'Would you like me to set an alarm for 6:00 PM today?');
      expect(contextTracker.hasPendingConfirmation, isTrue);
      expect(contextTracker.pendingConfirmation?.arguments['hour'], 18);
      expect(contextTracker.pendingConfirmation?.arguments['minutes'], 0);
      expect(mockPlatform.setAlarms.isEmpty, isTrue);
    });

    // -------------------------------------------------------------------------
    // Scenario 10: Alarm Confirmation ('Yes') -> Sets Alarm
    // -------------------------------------------------------------------------
    test('Scenario 10: Alarm confirmation ("Yes") sets 5 PM alarm and confirms', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedLlmService(),
      );
      contextTracker.setPendingConfirmation(
        actionName: 'manage_alarm',
        arguments: <String, dynamic>{
          'action': 'set',
          'hour': 17,
          'minutes': 0,
          'formattedTime': '5:00 PM',
        },
        confirmationPrompt: 'Would you like me to set an alarm for 5:00 PM today?',
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(prompt: 'Yes');
      expect(outcome.isSuccess, isTrue);
      expect(mockPlatform.setAlarms.length, 1);
      expect(mockPlatform.setAlarms.first['hour'], 17);
      expect(mockPlatform.setAlarms.first['minutes'], 0);
      expect(outcome.speechResponse, contains('5:00 PM'));
      expect(contextTracker.hasPendingConfirmation, isFalse);
    });

    // -------------------------------------------------------------------------
    // Scenario 11: Alarm Confirmation ('Yes, do it') -> Sets Alarm
    // -------------------------------------------------------------------------
    test('Scenario 11: Alarm confirmation ("Yes, do it") sets 6 PM alarm and confirms', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedLlmService(),
      );
      contextTracker.setPendingConfirmation(
        actionName: 'manage_alarm',
        arguments: <String, dynamic>{
          'action': 'set',
          'hour': 18,
          'minutes': 0,
          'formattedTime': '6:00 PM',
        },
        confirmationPrompt: 'Would you like me to set an alarm for 6:00 PM today?',
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(prompt: 'Yes, do it');
      expect(outcome.isSuccess, isTrue);
      expect(mockPlatform.setAlarms.length, 1);
      expect(mockPlatform.setAlarms.first['hour'], 18);
      expect(mockPlatform.setAlarms.first['minutes'], 0);
      expect(outcome.speechResponse, contains('6:00 PM'));
      expect(contextTracker.hasPendingConfirmation, isFalse);
    });

    // -------------------------------------------------------------------------
    // Scenario 12: Task Switching: Email In Progress -> Alarm Command
    // -------------------------------------------------------------------------
    test('Scenario 12: Task switching (Email in progress -> "Set alarm for 5 PM today") switches cleanly', () async {
      final ActionDispatcher dispatcher = ActionDispatcher(
        platformActionService: mockPlatform,
        contextTracker: contextTracker,
      );
      final MeaningResolver resolver = MeaningResolver(
        contextTracker: contextTracker,
        toolOrchestrator: ToolOrchestrator(
          capabilityRegistry: capabilityRegistry,
          ledger: ledger,
          contextTracker: contextTracker,
          llmService: ScriptedLlmService(),
        ),
      );
      final PerformanceCoordinator coordinator = PerformanceCoordinator(
        meaningResolver: resolver,
        actionDispatcher: dispatcher,
        ttsService: mockTts,
        contextTracker: contextTracker,
      );

      contextTracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'manager@example.com',
      });

      final ActionExecutionResult result =
          await coordinator.processAndExecute('Set alarm for 5 PM today');
      expect(result.speechResponse, contains('5:00 PM today?'));
      expect(result.speechResponse, isNot(contains('subject line')));
      expect(contextTracker.activeTask?.taskType, isNot('email_composition'));
    });

    // -------------------------------------------------------------------------
    // Scenario 13: Task Switching: Alarm Confirmation -> Knowledge Question
    // -------------------------------------------------------------------------
    test('Scenario 13: Task switching (Alarm confirmation pending -> Knowledge question) answers knowledge question', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedLlmService(),
      );
      contextTracker.setPendingConfirmation(
        actionName: 'manage_alarm',
        arguments: <String, dynamic>{
          'action': 'set',
          'hour': 18,
          'minutes': 0,
          'formattedTime': '6:00 PM',
        },
        confirmationPrompt: 'Would you like me to set an alarm for 6:00 PM today?',
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Difference between Python and JavaScript');
      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('Python'));
      expect(contextTracker.hasPendingConfirmation, isFalse); // Stale alarm confirmation safely discarded
      expect(mockPlatform.setAlarms.isEmpty, isTrue);
    });

    // -------------------------------------------------------------------------
    // Scenario 14: General Knowledge Question ('Difference between Python and JavaScript')
    // -------------------------------------------------------------------------
    test('Scenario 14: General knowledge ("Difference between Python and JavaScript") explains without clarification', () async {
      final MeaningResolver resolver = MeaningResolver(
        contextTracker: contextTracker,
        knowledgeEngine: KnowledgeReasoningEngine(llmService: ScriptedLlmService()),
      );
      final SpokenMeaning meaning = await resolver.interpret('Difference between Python and JavaScript');
      expect(meaning.intent, IntentType.knowledgeQuestion);
      expect(meaning.isAmbiguous, isFalse);
      expect(meaning.clarificationPrompt, isNull);
      expect(meaning.getSlot('response'), contains('Python'));
    });

    // -------------------------------------------------------------------------
    // Scenario 15: YouTube Search Truthful Response
    // -------------------------------------------------------------------------
    test('Scenario 15: YouTube search truthfully announces search results opened without claiming playback', () async {
      final ActionDispatcher dispatcher = ActionDispatcher(
        platformActionService: mockPlatform,
        contextTracker: contextTracker,
      );
      final SpokenMeaning meaning = const SpokenMeaning(
        rawText: 'Find a video about learning Python and play it',
        intent: IntentType.mediaPlay,
        slots: <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: 'youtube'),
          'media_query': MeaningSlot(key: 'media_query', value: 'learning Python'),
        },
      );
      final PerformanceAction action = dispatcher.planAction(meaning);
      final ActionExecutionResult result = await dispatcher.execute(action);
      expect(result.isSuccess, isTrue);
      expect(result.speechResponse, contains('search results'));
      expect(result.speechResponse, isNot(contains('Now playing')));
    });

    // -------------------------------------------------------------------------
    // Scenario 16: Fast Application Open
    // -------------------------------------------------------------------------
    test('Scenario 16: Fast application open ("Open YouTube") hits fast-path deterministically', () {
      final FastPathResult result = FastPathClassifier.evaluate('Open YouTube');
      expect(result.isHit, isTrue);
      expect(result.meaning!.intent, IntentType.appOpen);
      expect(result.meaning!.getSlot('app_name'), 'youtube');
    });

    // -------------------------------------------------------------------------
    // Scenario 17: Multi-Turn Follow-Up Context Preservation
    // -------------------------------------------------------------------------
    test('Scenario 17: Multi-turn follow-up preserves context across turns', () async {
      contextTracker.recordTurn('What is RAG?', 'RAG is Retrieval-Augmented Generation.');
      contextTracker.recordKnowledgeTopic('RAG');

      final KnowledgeReasoningEngine engine = KnowledgeReasoningEngine(
        llmService: ScriptedLlmService(null, <String, String>{
          'advantages': 'The main advantages of RAG are reduced hallucinations and access to up-to-date data.',
        }),
      );
      final KnowledgeEvaluation eval = await engine.evaluateAsync(
        'What are its advantages?',
        contextTracker: contextTracker,
      );
      expect(eval.isKnowledge, isTrue);
      expect(eval.topic, 'RAG');
      expect(eval.answer, contains('advantages'));
    });

    // -------------------------------------------------------------------------
    // Scenario 18: Explicit Cancellation
    // -------------------------------------------------------------------------
    test('Scenario 18: Explicit cancellation ("Cancel") cleanly cancels current task and confirmations', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedLlmService(),
      );
      contextTracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'test@example.com',
      });
      contextTracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{'action': 'compose'},
        confirmationPrompt: 'Send?',
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(prompt: 'Cancel');
      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('Cancelled'));
      expect(contextTracker.hasActiveTask, isFalse);
      expect(contextTracker.hasPendingConfirmation, isFalse);
    });

    // -------------------------------------------------------------------------
    // Scenario 19: New Unrelated Task Slot Isolation
    // -------------------------------------------------------------------------
    test('Scenario 19: New unrelated task starts fresh without inheriting previous slots', () {
      contextTracker.startNewTask('email_composition', initialSlots: <String, dynamic>{
        'recipient': 'prior@example.com',
        'subject': 'Old Subject',
      });
      expect(contextTracker.getTaskSlot('email_composition', 'recipient'), 'prior@example.com');

      // Start new note task
      final PendingTask noteTask = contextTracker.startNewTask('note_creation');
      expect(noteTask.taskType, 'note_creation');
      expect(contextTracker.getTaskSlot('note_creation', 'recipient'), isNull);
      expect(contextTracker.getActiveTaskSlots('email_composition'), isNull);
    });

    // -------------------------------------------------------------------------
    // Scenario 20: Ambiguous & Unsupported Requests
    // -------------------------------------------------------------------------
    test('Scenario 20: Ambiguous commands ask clarification; unsupported requests explain truthfully', () {
      final MeaningResolver resolver = MeaningResolver();
      final SpokenMeaning callMeaning = resolver.parseLocally('call');
      expect(callMeaning.isAmbiguous, isTrue);
      expect(callMeaning.clarificationPrompt, contains('Whom would you like to call?'));

      final SpokenMeaning playMeaning = resolver.parseLocally('play');
      expect(playMeaning.isAmbiguous, isTrue);
      expect(playMeaning.clarificationPrompt, contains('What would you like to play?'));
    });
  });
}
