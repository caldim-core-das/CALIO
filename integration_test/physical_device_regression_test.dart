import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/core/utils/performance_logger.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/meaning_resolver.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/models/action_execution_result.dart';
import 'package:online_siribot/features/performance/domain/models/performance_action.dart';
import 'package:online_siribot/features/performance/domain/models/plan_graph.dart';
import 'package:online_siribot/features/performance/domain/services/action_dispatcher.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('Vivo Y56 5G Physical Device Regression & Real-Time Responsiveness Suite', () {
    late MethodChannelPlatformActionService platformService;
    late MethodChannelTtsService ttsService;
    late BackendLlmReasoningService llmService;
    late ConversationContextTracker contextTracker;
    late CapabilityRegistry capabilityRegistry;
    late ToolOrchestrator toolOrchestrator;
    late ActionDispatcher actionDispatcher;
    late MeaningResolver meaningResolver;
    late PerformanceCoordinator coordinator;

    setUp(() {
      PerformanceLogger.clear();
      platformService = MethodChannelPlatformActionService();
      platformService.stayInForeground = true;
      ttsService = MethodChannelTtsService();
      llmService = BackendLlmReasoningService();
      contextTracker = ConversationContextTracker();
      capabilityRegistry = CapabilityRegistry(platformService: platformService);
      toolOrchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        llmService: llmService,
        contextTracker: contextTracker,
      );
      actionDispatcher = ActionDispatcher(
        platformActionService: platformService,
        contextTracker: contextTracker,
      );
      meaningResolver = MeaningResolver(
        contextTracker: contextTracker,
        llmService: llmService,
        toolOrchestrator: toolOrchestrator,
      );
      coordinator = PerformanceCoordinator(
        meaningResolver: meaningResolver,
        actionDispatcher: actionDispatcher,
        ttsService: ttsService,
        contextTracker: contextTracker,
        toolOrchestrator: toolOrchestrator,
        capabilityRegistry: capabilityRegistry,
        platformService: platformService,
        llmService: llmService,
      );
    });

    tearDown(() async {
      await ttsService.stop();
    });

    tearDownAll(() {
      ttsService.dispose();
    });

    testWidgets('1. Physical Device Hardware Control: Flashlight toggle executes locally on real hardware', (WidgetTester tester) async {
      final Stopwatch sw = Stopwatch()..start();
      final ActionExecutionResult result = await coordinator.processAndExecute('Turn on flashlight');
      sw.stop();

      print('[PHYSICAL_VIVO_RESULT] "Turn on flashlight" -> status=${result.status}, latency=${sw.elapsedMilliseconds}ms, speech="${result.speechResponse}"');
      expect(result.status, equals(ActionExecutionStatus.success));

      final List<PipelineMetrics> metrics = PerformanceLogger.history;
      expect(metrics.isNotEmpty, isTrue);
      expect(metrics.last.isFastPathHit, isTrue);
      print(metrics.last.formatSummary());
    });

    testWidgets('2. Physical Device PlanGraph Execution: Compound multi-step DAG executes sequentially on Android hardware', (WidgetTester tester) async {
      final PlanGraph plan = PlanGraph(
        planId: 'compound_hardware_plan_${DateTime.now().millisecondsSinceEpoch}',
        goal: 'Toggle flashlight on and then off sequentially',
      );

      final PlanStep step0 = PlanStep(
        id: 'step_0',
        description: 'Turn on flashlight',
        toolName: PerformanceActionType.controlDevice.name,
        arguments: <String, dynamic>{
          'settingName': 'flashlight',
          'settingState': 'true',
        },
      );

      final PlanStep step1 = PlanStep(
        id: 'step_1',
        description: 'Turn off flashlight',
        toolName: PerformanceActionType.controlDevice.name,
        arguments: <String, dynamic>{
          'settingName': 'flashlight',
          'settingState': 'false',
        },
        dependsOn: const <String>['step_0'],
      );

      plan.addStep(step0);
      plan.addStep(step1);

      expect(plan.allSteps.length, equals(2));
      expect(plan.allSteps[1].dependsOn, contains('step_0'));

      final ActionExecutionResult result = await actionDispatcher.executePlanGraph(plan);
      print('[PHYSICAL_VIVO_PLAN_GRAPH] Multi-step DAG -> status=${result.status}, msg="${result.message}"');

      expect(result.status, equals(ActionExecutionStatus.success));
      expect(plan.isFullyCompleted, isTrue);
      expect(plan.allSteps[0].isCompleted, isTrue);
      expect(plan.allSteps[1].isCompleted, isTrue);
    });

    testWidgets('3. Physical Device Multi-Turn Email Workflow: Resolves Issue 1, Issue 2, and Issue 3 without premature draft or clarification loops', (WidgetTester tester) async {
      // Turn 1: "I want to send a mail to my manager"
      final Stopwatch sw1 = Stopwatch()..start();
      final ActionExecutionResult turn1 = await coordinator.processAndExecute('I want to send a mail to my manager');
      sw1.stop();
      print('[PHYSICAL_VIVO_TURN_1] "I want to send a mail to my manager" -> latency=${sw1.elapsedMilliseconds}ms, speech="${turn1.speechResponse}"');
      expect(turn1.status, equals(ActionExecutionStatus.success));
      expect(turn1.speechResponse, contains("recipient's email address"));
      expect(contextTracker.hasActiveTask, isTrue);
      expect(contextTracker.activeTask?.taskType, equals('email_composition'));

      // Turn 2: Recipient Provided ("manager@example.com")
      final Stopwatch sw2 = Stopwatch()..start();
      final ActionExecutionResult turn2 = await coordinator.processAndExecute('manager@example.com');
      sw2.stop();
      print('[PHYSICAL_VIVO_TURN_2] "manager@example.com" -> latency=${sw2.elapsedMilliseconds}ms, speech="${turn2.speechResponse}"');
      expect(turn2.status, equals(ActionExecutionStatus.success));
      expect(contextTracker.getTaskSlot('email_composition', 'recipient'), equals('manager@example.com'));

      // Turn 3: Delegation of subject ("You can write subject yourself")
      final Stopwatch sw3 = Stopwatch()..start();
      final ActionExecutionResult turn3 = await coordinator.processAndExecute('You can write subject yourself');
      sw3.stop();
      print('[PHYSICAL_VIVO_TURN_3] "You can write subject yourself" -> latency=${sw3.elapsedMilliseconds}ms, speech="${turn3.speechResponse}"');
      expect(turn3.status, equals(ActionExecutionStatus.success));
      expect(contextTracker.getTaskSlot('email_composition', 'subject'), isNotNull);
      expect(contextTracker.getTaskSlot('email_composition', 'subject'), isNot(equals('No Subject')));

      // Turn 4: Delegation of body ("In body, you can add yourself")
      final Stopwatch sw4 = Stopwatch()..start();
      final ActionExecutionResult turn4 = await coordinator.processAndExecute('In body, you can add yourself');
      sw4.stop();
      print('[PHYSICAL_VIVO_TURN_4] "In body, you can add yourself" -> latency=${sw4.elapsedMilliseconds}ms, speech="${turn4.speechResponse}"');
      expect(turn4.status, equals(ActionExecutionStatus.success));
      expect(turn4.speechResponse, contains('Here is your draft email to manager@example.com'));
      expect(turn4.speechResponse, contains('Would you like me to send it?'));
      expect(contextTracker.hasPendingConfirmation, isTrue);

      // Turn 5: User confirms ("Yes, it looks good")
      final Stopwatch sw5 = Stopwatch()..start();
      final ActionExecutionResult turn5 = await coordinator.processAndExecute('Yes, it looks good');
      sw5.stop();
      print('[PHYSICAL_VIVO_TURN_5] "Yes, it looks good" -> latency=${sw5.elapsedMilliseconds}ms, speech="${turn5.speechResponse}"');
      expect(turn5.status, equals(ActionExecutionStatus.success));
      expect(turn5.speechResponse, contains('Prepared email to manager@example.com in your email app'));
      expect(contextTracker.hasPendingConfirmation, isFalse);
      expect(contextTracker.hasActiveTask, isFalse);
    });

    testWidgets('4. Physical Device Fast-Path Latency: Simple App Open ("Open YouTube") completes in <400ms without cloud LLM', (WidgetTester tester) async {
      final Stopwatch sw = Stopwatch()..start();
      final ActionExecutionResult result = await coordinator.processAndExecute('Open YouTube');
      sw.stop();

      print('[PHYSICAL_VIVO_RESULT] "Open YouTube" -> status=${result.status}, latency=${sw.elapsedMilliseconds}ms, speech="${result.speechResponse}"');
      expect(result.status, equals(ActionExecutionStatus.success));
      expect(result.speechResponse, contains('YouTube is open'));
      expect(sw.elapsedMilliseconds, lessThan(400)); // Under 400ms on real Android hardware (vs ~2800ms cloud LLM)

      final List<PipelineMetrics> metrics = PerformanceLogger.history;
      expect(metrics.isNotEmpty, isTrue);
      expect(metrics.last.isFastPathHit, isTrue);
      print(metrics.last.formatSummary());
    });
  });
}
