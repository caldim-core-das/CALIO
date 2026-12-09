import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/meaning_resolver.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/models/action_execution_result.dart';
import 'package:online_siribot/features/performance/domain/services/action_dispatcher.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';

class MockLlmReasoningService implements LlmReasoningService {
  final Map<String, String> answers;
  final bool shouldFail;
  final List<String> capturedPrompts = <String>[];
  final List<List<Map<String, String>>?> capturedHistories = <List<Map<String, String>>?>[];

  MockLlmReasoningService({
    this.answers = const <String, String>{},
    this.shouldFail = false,
  });

  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    capturedPrompts.add(prompt);
    capturedHistories.add(conversationHistory);

    if (shouldFail) {
      return const LlmReasoningResult.failure(
        errorMessage: 'I am having trouble connecting to my reasoning service right now.',
      );
    }

    if (answers.containsKey(prompt)) {
      return LlmReasoningResult.success(
        answer: answers[prompt]!,
        model: 'openai/gpt-oss-20b',
      );
    }

    // Default dynamic-style answer
    return LlmReasoningResult.success(
      answer: 'This is an AI reasoning answer for: $prompt',
      model: 'openai/gpt-oss-20b',
    );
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
    final LlmReasoningResult res = await query(
      prompt: prompt,
      conversationHistory: conversationHistory,
      currentDeviceTime: currentDeviceTime,
      model: model,
    );
    if (res.isSuccess) {
      return LlmOrchestrationResult.success(
        content: res.answer,
        model: res.model,
      );
    }
    return LlmOrchestrationResult.failure(
      errorMessage: res.errorMessage ?? 'Reasoning failure',
    );
  }

  @override
  Future<Map<String, dynamic>> searchWeb({
    required String query,
    String? searchType,
  }) async {
    return <String, dynamic>{
      'status': 'success',
      'query': query,
      'results': <Map<String, dynamic>>[
        <String, dynamic>{'title': 'Test Result', 'snippet': 'Result for $query'},
      ],
    };
  }
}

class MockPlatformActionService implements PlatformActionService {
  final List<String> launchedApps = <String>[];

  @override
  Future<Map<String, dynamic>> openApp({
    required String appName,
    String? packageName,
  }) async {
    launchedApps.add(appName);
    return <String, dynamic>{
      'success': true,
      'app_name': appName,
      'message': 'Launched $appName',
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockTtsService implements TtsService {
  final List<String> spokenUtterances = <String>[];

  @override
  Future<void> speak(String text) async {
    spokenUtterances.add(text);
  }

  @override
  Stream<bool> get isSpeakingStream => Stream<bool>.value(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Groq LLM Reasoning & Pipeline Integration Tests', () {
    late ConversationContextTracker contextTracker;
    late MockPlatformActionService mockPlatform;
    late MockTtsService mockTts;
    late MockLlmReasoningService mockLlm;
    late MeaningResolver resolver;
    late ActionDispatcher dispatcher;
    late PerformanceCoordinator coordinator;

    setUp(() {
      contextTracker = ConversationContextTracker();
      mockPlatform = MockPlatformActionService();
      mockTts = MockTtsService();
      mockLlm = MockLlmReasoningService(
        answers: <String, String>{
          'What is 2 plus 2?': '2 plus 2 is 4.',
          'What is 15 multiplied by 6?': '15 multiplied by 6 is 90.',
          'What is RAG?':
              'RAG stands for Retrieval-Augmented Generation. It retrieves facts before answering.',
          'Explain JWT in simple terms.':
              'A JSON Web Token is a compact token used to securely verify user identity.',
          'What is time?':
              'Time is the continuous progression of existence from the past through the present into the future.',
          'What did I just ask you?': 'You just asked me to explain JWT in simple terms.',
          'Explain it in more detail.':
              'A JWT consists of three parts: a Header, a Payload, and a Signature.',
        },
      );

      resolver = MeaningResolver(
        contextTracker: contextTracker,
        llmService: mockLlm,
      );

      dispatcher = ActionDispatcher(
        platformActionService: mockPlatform,
        contextTracker: contextTracker,
      );

      coordinator = PerformanceCoordinator(
        meaningResolver: resolver,
        actionDispatcher: dispatcher,
        ttsService: mockTts,
        contextTracker: contextTracker,
        llmService: mockLlm,
      );
    });

    test('1. "What is 2 plus 2?" returns accurate arithmetic result from LLM', () async {
      final ActionExecutionResult result =
          await coordinator.processAndExecute('What is 2 plus 2?');
      expect(result.isSuccess, isTrue);
      expect(result.speechResponse, equals('2 plus 2 is 4.'));
      expect(mockTts.spokenUtterances, contains('2 plus 2 is 4.'));
      expect(mockPlatform.launchedApps, isEmpty);
      // Ensure synthetic computing concept template is never returned
      expect(result.speechResponse, isNot(contains('software and computing concept')));
    });

    test('2. "What is 15 multiplied by 6?" returns calculated math answer', () async {
      final ActionExecutionResult result =
          await coordinator.processAndExecute('What is 15 multiplied by 6?');
      expect(result.isSuccess, isTrue);
      expect(result.speechResponse, equals('15 multiplied by 6 is 90.'));
      expect(mockPlatform.launchedApps, isEmpty);
    });

    test('3. "What is RAG?" routes to LLM and returns explanation', () async {
      final ActionExecutionResult result = await coordinator.processAndExecute('What is RAG?');
      expect(result.isSuccess, isTrue);
      expect(result.speechResponse, contains('Retrieval-Augmented Generation'));
      expect(mockPlatform.launchedApps, isEmpty);
    });

    test('4. "Explain JWT in simple terms." routes to LLM and explains token auth', () async {
      final ActionExecutionResult result =
          await coordinator.processAndExecute('Explain JWT in simple terms.');
      expect(result.isSuccess, isTrue);
      expect(result.speechResponse, contains('JSON Web Token'));
      expect(mockPlatform.launchedApps, isEmpty);
    });

    test('5. "What time is it?" answers with local device time rather than LLM guess', () async {
      final ActionExecutionResult result =
          await coordinator.processAndExecute('What time is it?');
      expect(result.isSuccess, isTrue);
      expect(result.speechResponse, startsWith('The current time is'));
      // Device time query is answered locally, does not need to query LLM
      expect(mockLlm.capturedPrompts, isNot(contains('What time is it?')));
      expect(mockPlatform.launchedApps, isEmpty);
    });

    test('6. Multi-turn contextual follow-up: "What did I just ask you?" preserves history', () async {
      // Step A: First ask about JWT
      await coordinator.processAndExecute('Explain JWT in simple terms.');
      expect(contextTracker.history.length, equals(1));
      expect(contextTracker.history.first['user'], equals('Explain JWT in simple terms.'));

      // Step B: Follow up with "What did I just ask you?"
      final ActionExecutionResult followUpResult =
          await coordinator.processAndExecute('What did I just ask you?');
      expect(followUpResult.isSuccess, isTrue);
      expect(followUpResult.speechResponse, contains('You just asked me to explain JWT'));
      expect(mockPlatform.launchedApps, isEmpty);
    });

    test('7. Contextual elaboration: "Explain it in more detail." elaborates previous topic', () async {
      // Step A: First ask about JWT
      await coordinator.processAndExecute('Explain JWT in simple terms.');

      // Step B: Ask to elaborate
      final ActionExecutionResult detailResult =
          await coordinator.processAndExecute('Explain it in more detail.');
      expect(detailResult.isSuccess, isTrue);
      expect(detailResult.speechResponse, contains('Header, a Payload, and a Signature'));
      expect(mockPlatform.launchedApps, isEmpty);
    });

    test('8. "Open WhatsApp" executes native Android action, not simulated by LLM', () async {
      final ActionExecutionResult result =
          await coordinator.processAndExecute('Open WhatsApp');
      expect(result.isSuccess, isTrue);
      expect(mockPlatform.launchedApps, contains('whatsapp'));
      // The LLM was not asked to answer or simulate opening WhatsApp
      expect(mockLlm.capturedPrompts, isNot(contains('Open WhatsApp')));
    });

    test('9. "Open YouTube" executes native Android action, not simulated by LLM', () async {
      final ActionExecutionResult result = await coordinator.processAndExecute('Open YouTube');
      expect(result.isSuccess, isTrue);
      expect(mockPlatform.launchedApps, contains('youtube'));
      expect(mockLlm.capturedPrompts, isNot(contains('Open YouTube')));
    });

    test('10. LLM service failure returns truthful error without fabricating responses', () async {
      final MockLlmReasoningService failingLlm = MockLlmReasoningService(shouldFail: true);
      final MeaningResolver failingResolver = MeaningResolver(
        contextTracker: contextTracker,
        llmService: failingLlm,
      );
      final PerformanceCoordinator failingCoordinator = PerformanceCoordinator(
        meaningResolver: failingResolver,
        actionDispatcher: dispatcher,
        ttsService: mockTts,
        contextTracker: contextTracker,
        llmService: failingLlm,
      );

      final ActionExecutionResult result =
          await failingCoordinator.processAndExecute('What is quantum computing?');
      expect(result.isSuccess, isTrue);
      expect(
        result.speechResponse,
        anyOf(
          contains('I am having trouble connecting to my reasoning service right now.'),
          contains('Please ensure the backend reasoning service is connected.'),
        ),
      );
      expect(result.speechResponse, isNot(contains('software and computing concept')));
    });
  });
}
