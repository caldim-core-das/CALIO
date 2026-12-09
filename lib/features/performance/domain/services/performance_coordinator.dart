import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../../../core/services/device_auth_service.dart';
import '../../../../core/services/tts_service.dart';
import '../../../../core/utils/english_text_normalizer.dart';
import '../../../../core/utils/performance_logger.dart';
import '../../../listening/domain/services/sentence_completeness_evaluator.dart';
import '../../../integration/oauth/oauth_token_manager.dart';
import '../../../productivity/domain/services/persistent_memory_service.dart';
import '../../../productivity/domain/services/productivity_service.dart';
import '../../data/services/llm_reasoning_service.dart';
import '../../data/services/meaning_resolver.dart';
import '../../data/services/platform_action_service.dart';
import '../models/action_execution_result.dart';
import '../models/performance_action.dart';
import '../models/plan_graph.dart';
import '../models/spoken_meaning.dart';
import 'action_dispatcher.dart';
import 'capability_registry.dart';
import 'conversation_context_tracker.dart';
import 'knowledge_reasoning_engine.dart';
import 'risk_gate_validator.dart';
import 'tool_orchestrator.dart';

/// Top-level coordinator for understanding and executing user voice commands on the device.
class PerformanceCoordinator {
  final MeaningResolver _meaningResolver;
  final ActionDispatcher _actionDispatcher;
  final TtsService _ttsService;
  final ConversationContextTracker _contextTracker;
  final ToolOrchestrator? _toolOrchestrator;
  final PersistentMemoryService _persistentMemoryService;

  PerformanceCoordinator._internal({
    required MeaningResolver meaningResolver,
    required ActionDispatcher actionDispatcher,
    required TtsService ttsService,
    required ConversationContextTracker contextTracker,
    required ToolOrchestrator? toolOrchestrator,
    required PersistentMemoryService persistentMemoryService,
  })  : _meaningResolver = meaningResolver,
        _actionDispatcher = actionDispatcher,
        _ttsService = ttsService,
        _contextTracker = contextTracker,
        _toolOrchestrator = toolOrchestrator,
        _persistentMemoryService = persistentMemoryService;

  factory PerformanceCoordinator({
    MeaningResolver? meaningResolver,
    ActionDispatcher? actionDispatcher,
    TtsService? ttsService,
    ConversationContextTracker? contextTracker,
    RiskGateValidator? riskGateValidator,
    KnowledgeReasoningEngine? knowledgeEngine,
    LlmReasoningService? llmService,
    ToolOrchestrator? toolOrchestrator,
    CapabilityRegistry? capabilityRegistry,
    PersistentMemoryService? persistentMemoryService,
    PlatformActionService? platformService,
    ProductivityService? productivityService,
  }) {
    final ConversationContextTracker sharedTracker =
        contextTracker ?? ConversationContextTracker.instance;

    final LlmReasoningService sharedLlmService =
        llmService ??
            BackendLlmReasoningService(
              tokenVault: SecureTokenVaultStorage(),
              authTokenProvider: () =>
                  DeviceAuthService.instance.ensureDeviceToken(),
            );

    final PersistentMemoryService sharedMemory =
        persistentMemoryService ?? PersistentMemoryService();

    final CapabilityRegistry sharedCapabilityRegistry =
        capabilityRegistry ??
            CapabilityRegistry(
              platformService: platformService,
              productivityService: productivityService,
              persistentMemoryService: sharedMemory,
              webSearchHandler: (String query, String? searchType) =>
                  sharedLlmService.searchWeb(query: query, searchType: searchType),
            );

    final ToolOrchestrator sharedToolOrchestrator = toolOrchestrator ??
        ToolOrchestrator(
          capabilityRegistry: sharedCapabilityRegistry,
          llmService: sharedLlmService,
          persistentMemoryService: sharedMemory,
          contextTracker: sharedTracker,
        );

    final ActionDispatcher sharedActionDispatcher = actionDispatcher ??
        ActionDispatcher(
          contextTracker: sharedTracker,
          platformActionService: platformService,
        );

    final MeaningResolver sharedMeaningResolver = meaningResolver ??
        MeaningResolver(
          contextTracker: sharedTracker,
          riskGateValidator: riskGateValidator,
          knowledgeEngine: knowledgeEngine,
          llmService: sharedLlmService,
          toolOrchestrator: sharedToolOrchestrator,
        );

    return PerformanceCoordinator._internal(
      meaningResolver: sharedMeaningResolver,
      actionDispatcher: sharedActionDispatcher,
      ttsService: ttsService ?? MethodChannelTtsService(),
      contextTracker: sharedTracker,
      toolOrchestrator: sharedToolOrchestrator,
      persistentMemoryService: sharedMemory,
    );
  }

  ConversationContextTracker get contextTracker => _contextTracker;
  TtsService get ttsService => _ttsService;
  MeaningResolver get meaningResolver => _meaningResolver;
  ActionDispatcher get actionDispatcher => _actionDispatcher;
  ToolOrchestrator? get toolOrchestrator => _toolOrchestrator;
  PersistentMemoryService get persistentMemoryService => _persistentMemoryService;

  Future<ActionExecutionResult> processAndExecute(String rawText, {String? imageBase64}) async {
    final PipelineMetrics metrics = PerformanceLogger.startTurn(rawText);
    metrics.asrFinalizedMs = DateTime.now().millisecondsSinceEpoch;
    final String? sessionToken = _contextTracker.sessionId;

    // Pre-load user memories into memory cache for the active turn
    await _persistentMemoryService.loadMemories();
    final List<String> memoriesBefore =
        List<String>.from(await _persistentMemoryService.getMemories());

    try {
      // 1. Text normalization to English
      final String normalized = EnglishTextNormalizer.normalize(rawText);
      final String textToProcess = normalized.isNotEmpty ? normalized : rawText;

      if (textToProcess.trim().isEmpty && (imageBase64 == null || imageBase64.isEmpty)) {
        metrics.totalCompletedMs = DateTime.now().millisecondsSinceEpoch;
        PerformanceLogger.logCompletion(metrics);
        return const ActionExecutionResult(
          status: ActionExecutionStatus.failure,
          message: 'No speech recognized. Please try speaking again.',
          speechResponse: 'I did not catch that. Please speak again.',
        );
      }

      // Incomplete sentence guard: never dispatch actions on incomplete utterances
      if (SentenceCompletenessEvaluator.isIncomplete(textToProcess) && (imageBase64 == null || imageBase64.isEmpty)) {
        metrics.totalCompletedMs = DateTime.now().millisecondsSinceEpoch;
        PerformanceLogger.logCompletion(metrics);
        final String recovery = SentenceCompletenessEvaluator.generateRecoveryPrompt(textToProcess);
        return ActionExecutionResult(
          status: ActionExecutionStatus.clarificationRequired,
          message: recovery,
          speechResponse: recovery,
        );
      }

      // 2. Semantic resolution (distinguishes fast-path local action, knowledge, conversation, ambiguity, risk)
      final SpokenMeaning meaning =
          await _meaningResolver.interpret(textToProcess, metrics: metrics, imageBase64: imageBase64);

      // Lifecycle Guard: check if session was terminated or reset during semantic resolution
      if (!_contextTracker.isSessionValid(sessionToken)) {
        debugPrint('[PerformanceCoordinator] Session terminated during semantic resolution. Dropping action dispatch.');
        return const ActionExecutionResult(
          status: ActionExecutionStatus.failure,
          message: 'Session terminated.',
        );
      }

      // 3. Action planning and PlanGraph task graph generation
      final PerformanceAction action = _actionDispatcher.planAction(meaning);
      final PlanGraph plan = _actionDispatcher.createPlanFromAction(action, goal: textToProcess);
      metrics.planGeneratedMs = DateTime.now().millisecondsSinceEpoch;

      // 4. Action execution via PlanGraph with natural spoken progress updates
      metrics.toolDispatchedMs = DateTime.now().millisecondsSinceEpoch;
      final ActionExecutionResult result = await _actionDispatcher.executePlanGraph(
        plan,
        onProgress: (String progressMsg) {
          if (_contextTracker.isSessionValid(sessionToken)) {
            _ttsService.speak(progressMsg);
          }
        },
      );
      metrics.androidExecutionCompletedMs = DateTime.now().millisecondsSinceEpoch;
      metrics.ledgerVerifiedMs = DateTime.now().millisecondsSinceEpoch;

      final List<String> memoriesAfter = await _persistentMemoryService.getMemories();
      if (!listEquals(memoriesBefore, memoriesAfter)) {
        final LlmReasoningService? llm = _toolOrchestrator?.llmService;
        if (llm is BackendLlmReasoningService) {
          unawaited(llm.syncMemoriesWithBackend(memoriesAfter));
        }
      }

      // Lifecycle Guard: check if session was terminated or reset during plan execution
      if (!_contextTracker.isSessionValid(sessionToken) &&
          action.actionType != PerformanceActionType.sleep &&
          result.platformResult?['isSleep'] != true) {
        debugPrint('[PerformanceCoordinator] Session terminated during plan execution. Suppressing response.');
        return result;
      }

      // 5. Announce conversational response or terminal message (for single actions/dialogue)
      // Note: Sleep farewell speech and session teardown are orchestrated cleanly by the controller.
      if (action.actionType != PerformanceActionType.compositeSequence &&
          action.actionType != PerformanceActionType.sleep &&
          result.platformResult?['isSleep'] != true) {
        if (result.speechResponse != null && result.speechResponse!.isNotEmpty) {
          metrics.ttsStartedMs = DateTime.now().millisecondsSinceEpoch;
          await _ttsService.speak(result.speechResponse!);
        }
      }

      // 6. Record turn into contextual conversation tracker (unless ending/sleeping)
      if (action.actionType != PerformanceActionType.sleep &&
          result.platformResult?['isSleep'] != true) {
        _contextTracker.recordTurn(
          textToProcess,
          result.speechResponse ?? result.message,
        );
      }

      metrics.totalCompletedMs = DateTime.now().millisecondsSinceEpoch;
      PerformanceLogger.logCompletion(metrics);
      return result;
    } catch (e, stack) {
      debugPrint('[PerformanceCoordinator ERROR] processAndExecute failed: $e\n$stack');
      final String userMsg = 'I encountered an error processing your request: $e';
      await _ttsService.speak('Sorry, I encountered an error processing your request.');
      final ActionExecutionResult errorResult = ActionExecutionResult(
        status: ActionExecutionStatus.failure,
        message: userMsg,
        speechResponse: 'Sorry, I encountered an error processing your request.',
      );
      _contextTracker.recordTurn(rawText, userMsg);
      metrics.totalCompletedMs = DateTime.now().millisecondsSinceEpoch;
      PerformanceLogger.logCompletion(metrics);
      return errorResult;
    }
  }
}
