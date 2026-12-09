import '../../../email/domain/services/date_time_resolver.dart';
import '../../../../core/utils/english_text_normalizer.dart';
import '../../../../core/utils/performance_logger.dart';
import '../../../listening/domain/services/sentence_completeness_evaluator.dart';
import '../../domain/models/spoken_meaning.dart';
import '../../domain/services/conversation_context_tracker.dart';
import '../../domain/services/fast_path_classifier.dart';
import '../../domain/services/knowledge_reasoning_engine.dart';
import '../../domain/services/risk_gate_validator.dart';
import '../../domain/services/tool_orchestrator.dart';
import 'llm_reasoning_service.dart';

/// Semantic parser resolving spoken natural language utterances into structured [SpokenMeaning].
class MeaningResolver {
  final ConversationContextTracker? contextTracker;
  final RiskGateValidator riskGateValidator;
  final KnowledgeReasoningEngine knowledgeEngine;
  final LlmReasoningService llmService;
  final ToolOrchestrator? toolOrchestrator;

  MeaningResolver({
    this.contextTracker,
    RiskGateValidator? riskGateValidator,
    KnowledgeReasoningEngine? knowledgeEngine,
    LlmReasoningService? llmService,
    this.toolOrchestrator,
  })  : riskGateValidator = riskGateValidator ?? const RiskGateValidator(),
        llmService = llmService ?? BackendLlmReasoningService(),
        knowledgeEngine = knowledgeEngine ??
            KnowledgeReasoningEngine(
              llmService: llmService ?? BackendLlmReasoningService(),
            );

  /// Detects whether an utterance is an explicit instruction to end the active session and go to sleep.
  static bool isExplicitSleepCommand(String text) {
    final String clean = text.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9\s]'), '');
    final List<String> sleepPhrases = <String>[
      'go to sleep',
      'sleep',
      'sleep jarvis',
      'jarvis sleep',
      'jarvis go to sleep',
      'thats all go to sleep',
      'thats all for now go to sleep',
      'thats all sleep',
      'stop the active conversation',
      'stop the conversation',
      'stop listening',
      'terminate session',
      'you can sleep now',
      'you can sleep',
      'bye jarvis go to sleep',
      'goodbye jarvis go to sleep',
    ];
    for (final String phrase in sleepPhrases) {
      if (clean == phrase || clean.startsWith('$phrase ') || clean.endsWith(' $phrase')) {
        return true;
      }
    }
    return false;
  }

  /// Asynchronously interprets an utterance using the full pipeline including the online Groq LLM.
  Future<SpokenMeaning> interpret(String text, {PipelineMetrics? metrics, String? imageBase64}) async {
    final String normalized = EnglishTextNormalizer.normalize(text);
    final String trimmed = normalized.isNotEmpty ? normalized : text.trim();
    if (trimmed.isEmpty && (imageBase64 == null || imageBase64.isEmpty)) {
      return const SpokenMeaning(
        rawText: '',
        intent: IntentType.unknown,
      );
    }

    final String lower = trimmed.toLowerCase();

    // 0. Incomplete sentence fragment guard
    if (SentenceCompletenessEvaluator.isIncomplete(trimmed)) {
      final String recovery = SentenceCompletenessEvaluator.generateRecoveryPrompt(trimmed);
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.clarification,
        isAmbiguous: true,
        clarificationPrompt: recovery,
        slots: <String, MeaningSlot>{
          'prompt': MeaningSlot(key: 'prompt', value: recovery),
          'response': MeaningSlot(key: 'response', value: recovery),
        },
      );
    }

    // 1. Risk-gate validation (intercept destructive or unauthorized operations)
    final RiskAssessment risk = riskGateValidator.evaluate(trimmed);
    if (!risk.isSafe) {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.unsafeAction,
        slots: <String, MeaningSlot>{
          'reason': MeaningSlot(key: 'reason', value: risk.reason ?? 'unsafe'),
          'explanation': MeaningSlot(
            key: 'explanation',
            value: risk.safeExplanation ??
                'I cannot perform this action for safety and security.',
          ),
        },
      );
    }

    // 1b. Deterministic explicit sleep commands
    if (isExplicitSleepCommand(trimmed)) {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.sleep,
        slots: const <String, MeaningSlot>{
          'response': MeaningSlot(
            key: 'response',
            value: "I'm going to sleep now. Say Jarvis whenever you need me.",
          ),
        },
      );
    }

    // 1c. Fast-Path Local Semantic Classifier (bypasses 2s cloud LLM latency for local actions)
    // Only apply if there is NO pending confirmation awaiting user answer
    if (contextTracker == null || !contextTracker!.hasPendingConfirmation) {
      final FastPathResult fastPath = FastPathClassifier.evaluate(trimmed);
      if (fastPath.isHit && fastPath.meaning != null) {
        metrics?.isFastPathHit = true;
        metrics?.fastPathEvaluatedMs = DateTime.now().millisecondsSinceEpoch;

        // If email_initiation, record active task in contextTracker!
        if (fastPath.matchedAction == 'email_initiation') {
          contextTracker?.recordActiveTask(
            'email_composition',
            slots: <String, dynamic>{
              if (fastPath.meaning!.getSlot('recipient') != null)
                'recipient': fastPath.meaning!.getSlot('recipient'),
              if (fastPath.meaning!.getSlot('subject') != null)
                'subject': fastPath.meaning!.getSlot('subject'),
              if (fastPath.meaning!.getSlot('target_hint') != null)
                'target_hint': fastPath.meaning!.getSlot('target_hint'),
            },
          );
        }
        return fastPath.meaning!;
      }
    }

    // 2. Check pending clarification candidates from context
    if (contextTracker != null && contextTracker!.pendingCandidates.isNotEmpty) {
      for (final String candidate in contextTracker!.pendingCandidates) {
        if (lower == candidate.toLowerCase() ||
            lower.contains(candidate.toLowerCase())) {
          return SpokenMeaning(
            rawText: trimmed,
            intent: IntentType.appOpen,
            slots: <String, MeaningSlot>{
              'app_name': MeaningSlot(key: 'app_name', value: candidate),
            },
          );
        }
      }
    }

    // 3. Dynamic Online Tool Orchestrator & Live Groq Function Calling (Primary Brain)
    if (toolOrchestrator != null) {
      final List<Map<String, String>> history = <Map<String, String>>[];
      if (contextTracker != null && contextTracker!.history.isNotEmpty) {
        for (final Map<String, String> turn in contextTracker!.history) {
          final String? u = turn['user'];
          final String? a = turn['assistant'];
          if (u != null && u.isNotEmpty) {
            history.add(<String, String>{'role': 'user', 'content': u});
          }
          if (a != null && a.isNotEmpty) {
            history.add(<String, String>{'role': 'assistant', 'content': a});
          }
        }
      }
      metrics?.reasoningDispatchedMs = DateTime.now().millisecondsSinceEpoch;
      final ToolOrchestrationOutcome outcome = await toolOrchestrator!.process(
        prompt: trimmed.isNotEmpty ? trimmed : 'Please analyze this image.',
        conversationHistory: history,
        currentDeviceTime: DateTimeResolver.formatCurrentDeviceContext(),
        imageBase64: imageBase64,
      );
      metrics?.reasoningCompletedMs = DateTime.now().millisecondsSinceEpoch;
      if (outcome.isSuccess) {
        if (outcome.speechResponse.contains('[SLEEP]')) {
          final String cleanResponse = outcome.speechResponse.replaceAll('[SLEEP]', '').trim();
          return SpokenMeaning(
            rawText: trimmed,
            intent: IntentType.sleep,
            slots: <String, MeaningSlot>{
              'response': MeaningSlot(
                key: 'response',
                value: cleanResponse.isNotEmpty
                    ? cleanResponse
                    : "I'm going to sleep now. Say Jarvis whenever you need me.",
              ),
            },
          );
        }
        return SpokenMeaning(
          rawText: trimmed,
          intent: IntentType.toolOrchestration,
          slots: <String, MeaningSlot>{
            'response': MeaningSlot(key: 'response', value: outcome.speechResponse),
          },
        );
      }
    }

    // 4. Bare ambiguous commands requiring clarification
    if (lower == 'call' || lower == 'call.') {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.communicationCall,
        isAmbiguous: true,
        clarificationPrompt: 'Whom would you like to call?',
      );
    }
    if (lower == 'message' || lower == 'message.') {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.communicationMessage,
        isAmbiguous: true,
        clarificationPrompt: 'Whom would you like to message?',
      );
    }
    if (lower == 'play' || lower == 'play.') {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.mediaPlay,
        isAmbiguous: true,
        clarificationPrompt: 'What would you like to play?',
      );
    }
    if (lower == 'open' || lower == 'open.') {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.appOpen,
        isAmbiguous: true,
        clarificationPrompt: 'Which application would you like to open?',
      );
    }

    // 5. Local device time query ("What time is it?")
    if (KnowledgeReasoningEngine.isTimeQuery(lower)) {
      final String timeStr = KnowledgeReasoningEngine.formatDeviceTime();
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.knowledgeQuestion,
        slots: <String, MeaningSlot>{
          'topic': const MeaningSlot(key: 'topic', value: 'time'),
          'response': MeaningSlot(key: 'response', value: 'The current time is $timeStr.'),
        },
      );
    }

    // 6. Offline deterministic device actions when tool orchestrator is not present
    final SpokenMeaning fallbackAction = parseLocally(trimmed);
    if (fallbackAction.intent != IntentType.unknown &&
        fallbackAction.intent != IntentType.normalConversation &&
        fallbackAction.intent != IntentType.knowledgeQuestion &&
        !fallbackAction.isAmbiguous) {
      return fallbackAction;
    }

    // 7. Fallback: KnowledgeReasoningEngine (Groq LLM direct query or offline knowledge)
    final KnowledgeEvaluation eval = await knowledgeEngine.evaluateAsync(
      trimmed,
      contextTracker: contextTracker,
    );

    if (eval.isKnowledge) {
      if (eval.topic != null) {
        contextTracker?.recordKnowledgeTopic(eval.topic!);
      }
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.knowledgeQuestion,
        slots: <String, MeaningSlot>{
          if (eval.topic != null)
            'topic': MeaningSlot(key: 'topic', value: eval.topic!),
          'response': MeaningSlot(key: 'response', value: eval.answer),
        },
      );
    }
    if (eval.isConversation) {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.normalConversation,
        slots: <String, MeaningSlot>{
          'response': MeaningSlot(key: 'response', value: eval.answer),
        },
      );
    }

    // 8. Fallback: Other local offline deterministic parsing (device control, composite open/play, etc.)
    final SpokenMeaning secondaryFallback = parseLocally(trimmed);
    if (secondaryFallback.intent != IntentType.unknown && !secondaryFallback.isAmbiguous) {
      return secondaryFallback;
    }

    // 8b. If it was an explicit knowledge query, do not ask for clarification on intent
    if (KnowledgeReasoningEngine.isKnowledgeQuery(trimmed)) {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.knowledgeQuestion,
        slots: const <String, MeaningSlot>{
          'response': MeaningSlot(
            key: 'response',
            value: 'I am currently unable to answer that question. Please ensure the backend reasoning service is connected.',
          ),
        },
      );
    }

    // 9. Fallback: Clarification prompt (only for genuinely ambiguous/unrecognized commands)
    return SpokenMeaning(
      rawText: trimmed,
      intent: IntentType.clarification,
      isAmbiguous: true,
      clarificationPrompt: 'I heard "$trimmed". Could you clarify what you would like me to do?',
    );
  }

  /// Synchronous evaluation for backward compatibility and local unit tests.
  SpokenMeaning parseLocally(String text) {
    final String normalized = EnglishTextNormalizer.normalize(text);
    final String trimmed = normalized.isNotEmpty ? normalized : text.trim();
    if (trimmed.isEmpty) {
      return const SpokenMeaning(
        rawText: '',
        intent: IntentType.unknown,
      );
    }

    final String lower = trimmed.toLowerCase();

    // 0. Incomplete sentence fragment guard
    if (SentenceCompletenessEvaluator.isIncomplete(trimmed)) {
      final String recovery = SentenceCompletenessEvaluator.generateRecoveryPrompt(trimmed);
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.clarification,
        isAmbiguous: true,
        clarificationPrompt: recovery,
        slots: <String, MeaningSlot>{
          'prompt': MeaningSlot(key: 'prompt', value: recovery),
          'response': MeaningSlot(key: 'response', value: recovery),
        },
      );
    }

    // 1. Risk-gate validation (intercept destructive or unauthorized operations)
    final RiskAssessment risk = riskGateValidator.evaluate(trimmed);
    if (!risk.isSafe) {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.unsafeAction,
        slots: <String, MeaningSlot>{
          'reason': MeaningSlot(key: 'reason', value: risk.reason ?? 'unsafe'),
          'explanation': MeaningSlot(
            key: 'explanation',
            value: risk.safeExplanation ??
                'I cannot perform this action for safety and security.',
          ),
        },
      );
    }

    // 1b. Deterministic explicit sleep commands
    if (isExplicitSleepCommand(trimmed)) {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.sleep,
        slots: const <String, MeaningSlot>{
          'response': MeaningSlot(
            key: 'response',
            value: "I'm going to sleep now. Say Jarvis whenever you need me.",
          ),
        },
      );
    }

    // 2. Check pending clarification candidates from context
    if (contextTracker != null && contextTracker!.pendingCandidates.isNotEmpty) {
      for (final String candidate in contextTracker!.pendingCandidates) {
        if (lower == candidate.toLowerCase() ||
            lower.contains(candidate.toLowerCase())) {
          return SpokenMeaning(
            rawText: trimmed,
            intent: IntentType.appOpen,
            slots: <String, MeaningSlot>{
              'app_name': MeaningSlot(key: 'app_name', value: candidate),
            },
          );
        }
      }
    }

    // 3. Bare ambiguous commands requiring clarification
    if (lower == 'call' || lower == 'call.') {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.communicationCall,
        isAmbiguous: true,
        clarificationPrompt: 'Whom would you like to call?',
      );
    }
    if (lower == 'message' || lower == 'message.') {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.communicationMessage,
        isAmbiguous: true,
        clarificationPrompt: 'Whom would you like to message?',
      );
    }
    if (lower == 'play' || lower == 'play.') {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.mediaPlay,
        isAmbiguous: true,
        clarificationPrompt: 'What would you like to play?',
      );
    }
    if (lower == 'open' || lower == 'open.') {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.appOpen,
        isAmbiguous: true,
        clarificationPrompt: 'Which application would you like to open?',
      );
    }

    // 4. Composite "open <app> and play <query>"
    final RegExp compositeRegex = RegExp(
      r'^(?:open|launch)\s+(.*?)\s+(?:and\s+)?play\s+(.*)$',
      caseSensitive: false,
    );
    final Match? compositeMatch = compositeRegex.firstMatch(trimmed);
    if (compositeMatch != null) {
      final String appName = compositeMatch.group(1)!.trim().replaceAll('.', '');
      final String query = compositeMatch.group(2)!.trim().replaceAll('.', '');
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.mediaPlay,
        slots: <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: appName.toLowerCase()),
          'media_query': MeaningSlot(key: 'media_query', value: query.toLowerCase()),
        },
      );
    }

    // 5. Alarm intents
    final RegExp alarmRegex1 = RegExp(
      r'(?:set\s+(?:an\s+)?alarm\s+(?:for\s+)?|wake\s+me\s+up\s+at\s+)(\d{1,2})(?::(\d{2}))?\s*(am|pm)?(?:\s+(?:today|tomorrow|tonight))?',
      caseSensitive: false,
    );
    final Match? alarmMatch1 = alarmRegex1.firstMatch(trimmed);
    if (alarmMatch1 != null) {
      int hour = int.parse(alarmMatch1.group(1)!);
      final int minutes = alarmMatch1.group(2) != null ? int.parse(alarmMatch1.group(2)!) : 0;
      final String? period = alarmMatch1.group(3)?.toUpperCase();

      if (period == 'PM' && hour < 12) {
        hour += 12;
      } else if (period == 'AM' && hour == 12) {
        hour = 0;
      }

      final String displayPeriod = hour >= 12 ? 'PM' : 'AM';
      final int displayHour = (hour == 0 || hour == 12) ? 12 : (hour % 12);
      final String displayMinutes = minutes.toString().padLeft(2, '0');
      final String formattedTime = '$displayHour:$displayMinutes $displayPeriod';

      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.alarmSet,
        slots: <String, MeaningSlot>{
          'hour': MeaningSlot(key: 'hour', value: hour.toString()),
          'minutes': MeaningSlot(key: 'minutes', value: minutes.toString()),
          'formatted_time': MeaningSlot(key: 'formatted_time', value: formattedTime),
        },
      );
    }

    // 6. Semantic concepts (games, transit, groceries, email)
    if (lower.contains('carrom')) {
      if (lower.contains('open carrom board game')) {
        return SpokenMeaning(
          rawText: trimmed,
          intent: IntentType.appOpen,
          slots: const <String, MeaningSlot>{
            'app_name': MeaningSlot(key: 'app_name', value: 'carrom board game'),
            'semantic_concept': MeaningSlot(key: 'semantic_concept', value: 'game'),
          },
        );
      }
      return const SpokenMeaning(
        rawText: 'carrom',
        intent: IntentType.appOpen,
        slots: <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: 'carrom'),
        },
      );
    }

    if (lower.contains('book bus tickets') || lower.contains('bus tickets')) {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.appOpen,
        slots: const <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: 'redbus'),
          'semantic_concept': MeaningSlot(key: 'semantic_concept', value: 'bus_tickets'),
        },
      );
    }

    if (lower.contains('open my email') || lower.contains('check my email')) {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.appOpen,
        slots: const <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: 'gmail'),
        },
      );
    }

    if (lower.contains('ordering groceries') || lower.contains('groceries')) {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.appOpen,
        slots: const <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: 'groceries'),
          'semantic_concept': MeaningSlot(key: 'semantic_concept', value: 'groceries'),
        },
      );
    }

    // 7. Device control: "turn on/off wifi", "open camera"
    if (lower.startsWith('turn on ') || lower.startsWith('turn off ')) {
      final String setting = lower.replaceFirst(RegExp(r'turn (?:on|off)\s+'), '').replaceAll('.', '').trim();
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.deviceControl,
        slots: <String, MeaningSlot>{
          'setting_target': MeaningSlot(key: 'setting_target', value: setting),
        },
      );
    }
    if (lower == 'open camera' || lower == 'open camera.') {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.deviceControl,
        slots: const <String, MeaningSlot>{
          'setting_target': MeaningSlot(key: 'setting_target', value: 'camera'),
        },
      );
    }

    // 8. Calling commands: "call <target>", "dial <target>", "<target> ku call pannu"
    final RegExp tanglishCallRegex = RegExp(r'^(.*?)\s+ku\s+call\s+pannu', caseSensitive: false);
    final Match? tanglishMatch = tanglishCallRegex.firstMatch(trimmed);
    if (tanglishMatch != null) {
      final String target = tanglishMatch.group(1)!.trim();
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.communicationCall,
        slots: <String, MeaningSlot>{
          'target_name': MeaningSlot(key: 'target_name', value: target.toLowerCase()),
        },
      );
    }

    final RegExp callRegex = RegExp(r'^(?:call|dial)\s+(.*)$', caseSensitive: false);
    final Match? callMatch = callRegex.firstMatch(trimmed);
    if (callMatch != null) {
      String target = callMatch.group(1)!.replaceAll('.', '').trim();
      if (target.toLowerCase() == 'sarnia') {
        target = 'saranya';
      }
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.communicationCall,
        slots: <String, MeaningSlot>{
          'target_name': MeaningSlot(key: 'target_name', value: target.toLowerCase()),
        },
      );
    }

    // 9. Messaging: "send message to <target> saying <body content>", "whatsapp <target> <body content>"
    final RegExp sendMsgRegex = RegExp(
      r'^send\s+message\s+to\s+(.*?)\s+saying\s+(.*)$',
      caseSensitive: false,
    );
    final Match? sendMsgMatch = sendMsgRegex.firstMatch(trimmed);
    if (sendMsgMatch != null) {
      final String target = sendMsgMatch.group(1)!.replaceAll('.', '').trim();
      final String body = sendMsgMatch.group(2)!.replaceAll('.', '').trim();
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.communicationMessage,
        slots: <String, MeaningSlot>{
          'target_name': MeaningSlot(key: 'target_name', value: target.toLowerCase()),
          'message_body': MeaningSlot(key: 'message_body', value: body.toLowerCase()),
        },
      );
    }

    final RegExp waMsgRegex = RegExp(r'^whatsapp\s+(\w+)\s+(.*)$', caseSensitive: false);
    final Match? waMsgMatch = waMsgRegex.firstMatch(trimmed);
    if (waMsgMatch != null) {
      final String target = waMsgMatch.group(1)!.trim();
      final String body = waMsgMatch.group(2)!.trim();
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.communicationMessage,
        slots: <String, MeaningSlot>{
          'target_name': MeaningSlot(key: 'target_name', value: target.toLowerCase()),
          'message_body': MeaningSlot(key: 'message_body', value: body.toLowerCase()),
          'app_name': const MeaningSlot(key: 'app_name', value: 'whatsapp'),
        },
      );
    }

    // 10. Contextual follow-up search / media play
    if (lower.startsWith('search ') && contextTracker?.activeAppName != null) {
      final String query = lower.substring(7).replaceAll('.', '').trim();
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.mediaPlay,
        slots: <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: contextTracker!.activeAppName!),
          'media_query': MeaningSlot(key: 'media_query', value: query),
        },
      );
    }

    // 11. General App Open: "open <app>", "launch <app>"
    final RegExp openRegex = RegExp(r'^(?:open|launch)\s+(.*)$', caseSensitive: false);
    final Match? openMatch = openRegex.firstMatch(trimmed);
    if (openMatch != null) {
      final String target = openMatch.group(1)!.replaceAll('.', '').trim();
      final String lowerTarget = target.toLowerCase();
      // If the target contains a chained secondary task (e.g. "Gmail and send an update to my manager"),
      // do not greedily treat as simple appOpen!
      if (!lowerTarget.contains(' and send ') &&
          !lowerTarget.contains(' and write ') &&
          !lowerTarget.contains(' and compose ') &&
          !lowerTarget.contains(' and message ') &&
          !lowerTarget.contains(' and text ') &&
          !lowerTarget.contains(' and play ')) {
        return SpokenMeaning(
          rawText: trimmed,
          intent: IntentType.appOpen,
          slots: <String, MeaningSlot>{
            'app_name': MeaningSlot(key: 'app_name', value: target.toLowerCase()),
          },
        );
      }
    }

    // 12. Local device time query ("What time is it?")
    if (KnowledgeReasoningEngine.isTimeQuery(lower)) {
      final String timeStr = KnowledgeReasoningEngine.formatDeviceTime();
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.knowledgeQuestion,
        slots: <String, MeaningSlot>{
          'topic': const MeaningSlot(key: 'topic', value: 'time'),
          'response': MeaningSlot(key: 'response', value: 'The current time is $timeStr.'),
        },
      );
    }

    // 13. Synchronous knowledge evaluation (greetings, banter, truthful capability, offline definitions)
    final KnowledgeEvaluation eval = knowledgeEngine.evaluate(
      trimmed,
      contextTracker: contextTracker,
    );
    if (eval.isKnowledge) {
      if (eval.topic != null) {
        contextTracker?.recordKnowledgeTopic(eval.topic!);
      }
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.knowledgeQuestion,
        slots: <String, MeaningSlot>{
          if (eval.topic != null)
            'topic': MeaningSlot(key: 'topic', value: eval.topic!),
          'response': MeaningSlot(key: 'response', value: eval.answer),
        },
      );
    }
    if (eval.isConversation) {
      return SpokenMeaning(
        rawText: trimmed,
        intent: IntentType.normalConversation,
        slots: <String, MeaningSlot>{
          'response': MeaningSlot(key: 'response', value: eval.answer),
        },
      );
    }

    // Fallback: Clarification prompt
    return SpokenMeaning(
      rawText: trimmed,
      intent: IntentType.clarification,
      isAmbiguous: true,
      clarificationPrompt: 'I heard "$trimmed". Could you clarify what you would like me to do?',
    );
  }
}
