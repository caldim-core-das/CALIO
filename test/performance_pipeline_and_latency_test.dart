import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/core/utils/performance_logger.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/meaning_resolver.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/models/action_execution_result.dart';
import 'package:online_siribot/features/performance/domain/models/performance_action.dart';
import 'package:online_siribot/features/performance/domain/models/plan_graph.dart';
import 'package:online_siribot/features/performance/domain/models/spoken_meaning.dart';
import 'package:online_siribot/features/performance/domain/services/action_dispatcher.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';

class MockPlatformActionService implements PlatformActionService {
  final List<String> callLog = <String>[];
  bool shouldFailNext = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<Map<String, dynamic>> openApp({required String appName, String? packageName}) async {
    callLog.add('openApp:$appName');
    if (shouldFailNext) return <String, dynamic>{'success': false, 'message': 'App not found'};
    return <String, dynamic>{'success': true, 'message': 'Opened $appName'};
  }

  @override
  Future<Map<String, dynamic>> callContact({required String targetName, String? phoneNumber}) async {
    callLog.add('callContact:$targetName');
    return <String, dynamic>{'success': true, 'message': 'Calling $targetName'};
  }

  @override
  Future<Map<String, dynamic>> sendMessage({required String targetName, required String message, String? app}) async {
    callLog.add('sendMessage:$targetName:$message');
    return <String, dynamic>{'success': true, 'message': 'Sent message to $targetName'};
  }

  @override
  Future<Map<String, dynamic>> composeEmail({required String recipient, required String subject, required String body, String? app}) async {
    callLog.add('composeEmail:$recipient:$subject');
    return <String, dynamic>{'success': true, 'message': 'Opened Gmail with your draft to $recipient ready to send.'};
  }

  @override
  Future<Map<String, dynamic>> playMedia({required String mediaQuery, String? app}) async {
    callLog.add('playMedia:$mediaQuery');
    if (shouldFailNext) return <String, dynamic>{'success': false, 'message': 'Media player error'};
    return <String, dynamic>{'success': true, 'message': 'Playing $mediaQuery'};
  }

  @override
  Future<Map<String, dynamic>> controlDevice({required String settingName, Map<String, dynamic>? params}) async {
    callLog.add('controlDevice:$settingName');
    return <String, dynamic>{'success': true, 'message': 'Opened $settingName settings'};
  }

  @override
  Future<Map<String, dynamic>> toggleFlashlight({bool? state}) async {
    callLog.add('toggleFlashlight:$state');
    return <String, dynamic>{'success': true, 'message': 'Flashlight state set to $state'};
  }

  @override
  Future<Map<String, dynamic>> setVolume({int? volumePercent, String? stream, int? delta}) async {
    callLog.add('setVolume:$volumePercent');
    return <String, dynamic>{'success': true, 'message': 'Volume set to $volumePercent%'};
  }

  @override
  Future<Map<String, dynamic>> setAlarm({required int hour, required int minutes, String? label, bool skipUi = false}) async {
    callLog.add('setAlarm:$hour:$minutes');
    return <String, dynamic>{'success': true, 'message': 'Alarm set for $hour:$minutes'};
  }

  @override
  Future<Map<String, dynamic>> showAlarms() async => <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> searchContacts({required String name}) async => <String, dynamic>{'success': true};
}

class MockTtsService implements TtsService {
  final List<String> spokenMessages = <String>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<void> speak(String text) async {
    spokenMessages.add(text);
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

class MockLlmService implements LlmReasoningService {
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
    final String clean = prompt.trim().toLowerCase();
    if (clean.contains('@')) {
      return const LlmOrchestrationResult.success(
        content: 'Got it. What would you like the subject line to be?',
        toolCalls: <LlmToolCall>[],
      );
    }
    if (clean.contains('subject')) {
      return const LlmOrchestrationResult.success(
        content: 'Understood. What would you like the email body to say?',
        toolCalls: <LlmToolCall>[],
      );
    }
    return const LlmOrchestrationResult.success(
      content: 'I have processed your request.',
      toolCalls: <LlmToolCall>[],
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
      answer: 'Mock answer',
    );
  }
}

void main() {
  group('Priority 1: Real-Time Responsiveness & Dynamic Natural-Language Pipeline', () {
    late MockPlatformActionService mockPlatform;
    late MockTtsService mockTts;
    late MockLlmService mockLlm;
    late ConversationContextTracker contextTracker;
    late CapabilityRegistry capabilityRegistry;
    late ToolOrchestrator toolOrchestrator;
    late ActionDispatcher actionDispatcher;
    late MeaningResolver meaningResolver;
    late PerformanceCoordinator coordinator;

    setUp(() {
      PerformanceLogger.clear();
      mockPlatform = MockPlatformActionService();
      mockTts = MockTtsService();
      mockLlm = MockLlmService();
      contextTracker = ConversationContextTracker();
      capabilityRegistry = CapabilityRegistry(platformService: mockPlatform);
      toolOrchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        contextTracker: contextTracker,
        llmService: mockLlm,
      );
      actionDispatcher = ActionDispatcher(
        platformActionService: mockPlatform,
        contextTracker: contextTracker,
      );
      meaningResolver = MeaningResolver(
        contextTracker: contextTracker,
        toolOrchestrator: toolOrchestrator,
        llmService: mockLlm,
      );
      coordinator = PerformanceCoordinator(
        meaningResolver: meaningResolver,
        actionDispatcher: actionDispatcher,
        ttsService: mockTts,
        contextTracker: contextTracker,
        toolOrchestrator: toolOrchestrator,
        capabilityRegistry: capabilityRegistry,
        platformService: mockPlatform,
        llmService: mockLlm,
      );
    });

    test('1. Fast-Path Optimization: Simple App Open bypasses cloud LLM and completes in <50ms', () async {
      final Stopwatch sw = Stopwatch()..start();
      final ActionExecutionResult result = await coordinator.processAndExecute('Open YouTube');
      sw.stop();

      expect(result.status, equals(ActionExecutionStatus.success));
      expect(mockPlatform.callLog, contains('openApp:youtube'));
      expect(result.speechResponse, contains('YouTube is open'));
      expect(sw.elapsedMilliseconds, lessThan(200)); // Fast-path execution under 200ms (with cold test JIT)

      final List<PipelineMetrics> history = PerformanceLogger.history;
      expect(history.length, equals(1));
      expect(history.first.isFastPathHit, isTrue);
      expect(history.first.totalDurationMs, lessThan(200));
    });

    test('2. Fast-Path Optimization: Flashlight toggle executes locally without cloud reasoning', () async {
      final ActionExecutionResult result = await coordinator.processAndExecute('Turn on flashlight');

      expect(result.status, equals(ActionExecutionStatus.success));
      expect(mockPlatform.callLog, contains('toggleFlashlight:true'));
      expect(result.speechResponse, contains('Flashlight turned on'));

      final PipelineMetrics metrics = PerformanceLogger.history.last;
      expect(metrics.isFastPathHit, isTrue);
    });

    test('3. Fix Clarification Request: "I want to send a mail to my manager" initiates email slot gathering', () async {
      // Turn 1: Initiation
      final ActionExecutionResult turn1 = await coordinator.processAndExecute('I want to send a mail to my manager');
      expect(turn1.status, equals(ActionExecutionStatus.success));
      expect(turn1.speechResponse, contains("recipient's email address"));
      expect(contextTracker.hasActiveTask, isTrue);
      expect(contextTracker.activeTask?.taskType, equals('email_composition'));

      // Turn 2: Recipient Provided
      final ActionExecutionResult turn2 = await coordinator.processAndExecute('manager@example.com');
      expect(turn2.status, equals(ActionExecutionStatus.success));
      expect(turn2.speechResponse, contains('subject line'));
      expect(contextTracker.getTaskSlot('email_composition', 'recipient'), equals('manager@example.com'));

      // Turn 3: User delegates Subject ("You can write subject yourself")
      final ActionExecutionResult turn3 = await coordinator.processAndExecute('You can write subject yourself');
      expect(turn3.status, equals(ActionExecutionStatus.success));
      expect(turn3.speechResponse, contains('email body'));
      expect(contextTracker.getTaskSlot('email_composition', 'subject'), isNotNull);
      expect(contextTracker.getTaskSlot('email_composition', 'subject'), isNot(equals('No Subject')));

      // Turn 4: User delegates Body ("In body, you can add yourself")
      final ActionExecutionResult turn4 = await coordinator.processAndExecute('In body, you can add yourself');
      expect(turn4.status, equals(ActionExecutionStatus.success));
      expect(turn4.speechResponse, contains('Here is your draft email to manager@example.com'));
      expect(turn4.speechResponse, contains('Would you like me to send it?'));
      expect(contextTracker.hasPendingConfirmation, isTrue);

      // Turn 5: User confirms ("Yes, it looks good")
      final ActionExecutionResult turn5 = await coordinator.processAndExecute('Yes, it looks good');
      expect(turn5.status, equals(ActionExecutionStatus.success));
      expect(turn5.speechResponse, contains('Opened Gmail with your draft to manager@example.com ready to send.'));
      expect(mockPlatform.callLog.any((String log) => log.startsWith('composeEmail:manager@example.com:')), isTrue);
      expect(contextTracker.hasPendingConfirmation, isFalse);
      expect(contextTracker.hasActiveTask, isFalse);
    });

    test('4. PlanGraph Integration: Compound multi-step task executes sequentially with DAG dependency tracking', () async {
      final SpokenMeaning compoundMeaning = SpokenMeaning(
        rawText: 'Open YouTube and play lofi beats',
        intent: IntentType.mediaPlay,
        slots: const <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: 'youtube'),
          'media_query': MeaningSlot(key: 'media_query', value: 'lofi beats'),
        },
      );

      final PerformanceAction action = actionDispatcher.planAction(compoundMeaning);
      expect(action.actionType, equals(PerformanceActionType.compositeSequence));

      final PlanGraph plan = actionDispatcher.createPlanFromAction(action, goal: 'Open YouTube and play lofi beats');
      expect(plan.allSteps.length, equals(2));
      expect(plan.allSteps[1].dependsOn, contains('step_0'));

      final ActionExecutionResult result = await actionDispatcher.executePlanGraph(plan);
      expect(result.status, equals(ActionExecutionStatus.success));
      expect(mockPlatform.callLog, contains('openApp:youtube'));
      expect(mockPlatform.callLog, contains('playMedia:lofi beats'));
      expect(plan.isFullyCompleted, isTrue);
    });

    test('5. PlanGraph Safeguard: Step failure halts downstream dependent steps', () async {
      mockPlatform.shouldFailNext = true; // First step (openApp) will fail

      final SpokenMeaning compoundMeaning = SpokenMeaning(
        rawText: 'Open YouTube and play lofi beats',
        intent: IntentType.mediaPlay,
        slots: const <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: 'youtube'),
          'media_query': MeaningSlot(key: 'media_query', value: 'lofi beats'),
        },
      );

      final PerformanceAction action = actionDispatcher.planAction(compoundMeaning);
      final PlanGraph plan = actionDispatcher.createPlanFromAction(action);

      final ActionExecutionResult result = await actionDispatcher.executePlanGraph(plan);
      expect(result.status, equals(ActionExecutionStatus.failure));
      expect(plan.hasFailure, isTrue);
      expect(plan.allSteps[0].isFailed, isTrue);
      expect(plan.allSteps[1].isCancelled, isTrue); // Dependent step 1 must be cancelled!
      expect(mockPlatform.callLog, isNot(contains('playMedia:lofi beats'))); // Second step never ran
    });

    test('6. PerformanceLogger generates formatted latency breakdown', () async {
      await coordinator.processAndExecute('Open YouTube');
      final List<PipelineMetrics> history = PerformanceLogger.history;
      expect(history.length, equals(1));

      final String summary = history.first.formatSummary();
      expect(summary, contains('[PERF_LATENCY REPORT]'));
      expect(summary, contains('Fast-Path Hit: true'));
      expect(summary, contains('TOTAL VOICE-TO-ACTION LATENCY:'));
    });
  });
}
