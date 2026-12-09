import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../../email/domain/models/email_draft.dart';
import '../../../email/domain/services/dynamic_email_planner.dart';
import '../../../listening/data/services/permission_service.dart';
import '../../data/services/llm_reasoning_service.dart';
import '../../../productivity/domain/services/persistent_memory_service.dart';
import '../../../verification/observation_engine.dart';
import '../../../verification/observation_result.dart';
import '../../../verification/operation_ledger.dart';
import '../../../verification/truth_reporter.dart';
import '../models/tool_definition.dart';
import 'capability_registry.dart';
import 'confirmation_gate.dart';
import 'conversation_context_tracker.dart';

export 'confirmation_gate.dart';
export '../../../verification/observation_engine.dart';
export '../../../verification/observation_result.dart';
export '../../../verification/operation_ledger.dart';
export '../../../verification/truth_reporter.dart';

/// Execution outcome from [ToolOrchestrator].
class ToolOrchestrationOutcome {
  final bool isSuccess;
  final String speechResponse;
  final List<Map<String, dynamic>> executedTools;
  final String? model;
  final String? rawContent;
  final bool requiresConfirmation;

  const ToolOrchestrationOutcome({
    required this.isSuccess,
    required this.speechResponse,
    this.executedTools = const <Map<String, dynamic>>[],
    this.model,
    this.rawContent,
    this.requiresConfirmation = false,
  });
}

/// Orchestrates LLM-driven capability execution, argument validation,
/// conversational confirmation gating, and multi-step synthesis for Jarvis.
class ToolOrchestrator {
  final CapabilityRegistry capabilityRegistry;
  final LlmReasoningService llmService;
  final PersistentMemoryService? persistentMemoryService;
  final ConversationContextTracker? contextTracker;
  final OperationLedger ledger;
  final AndroidToolPermissionService? permissionService;

  ToolOrchestrator({
    CapabilityRegistry? capabilityRegistry,
    LlmReasoningService? llmService,
    PersistentMemoryService? persistentMemoryService,
    this.contextTracker,
    OperationLedger? ledger,
    this.permissionService,
  })  : capabilityRegistry = capabilityRegistry ?? CapabilityRegistry(),
        llmService = llmService ?? BackendLlmReasoningService(),
        persistentMemoryService = persistentMemoryService ?? PersistentMemoryService(),
        ledger = ledger ?? OperationLedger();

  /// Checks if an utterance expresses affirmative user confirmation.
  static bool isAffirmativeConfirmation(String text) => ConfirmationGate.isAffirmative(text);

  /// Checks if an utterance expresses negative user cancellation.
  static bool isNegativeCancellation(String text) => ConfirmationGate.isNegative(text);

  /// Pattern matching explicit user commands to save or remember personal facts/preferences
  static final RegExp _memorySaveDirectivePattern = RegExp(
    r'^(?:please\s+)?(?:remember\s+(?:that\s+|to\s+keep\s+in\s+mind\s+that\s+|:\s*)?|keep\s+in\s+mind\s+(?:that\s+|:\s*)?|save\s+(?:my\s+preference\s+(?:that\s+|:\s*)?|this\s+preference\s*(?:for\s+future\s+conversations)?(?:\s*:\s*|\s+that\s+)?|that\s+)?)(.+)$',
    caseSensitive: false,
  );

  /// Evaluates whether an utterance is purely an affirmative confirmation token
  /// rather than an initiation of a new action or query.
  static bool _isPureConfirmationUtterance(String text) {
    final String clean = text.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9\s]'), '');
    if (clean.isEmpty) return false;

    if (clean.contains(' and ') ||
        clean.startsWith('find ') ||
        clean.startsWith('search ') ||
        clean.startsWith('check ') ||
        clean.startsWith('tell ') ||
        clean.startsWith('what ') ||
        clean.startsWith('how ') ||
        clean.startsWith('open ') ||
        clean.startsWith('play ') ||
        clean.startsWith('call ') ||
        clean.startsWith('set ') ||
        clean.startsWith('create ') ||
        clean.startsWith('make ') ||
        clean.startsWith('send to ') ||
        clean.startsWith('send email') ||
        clean.startsWith('send mail') ||
        clean.startsWith('send a mail') ||
        clean.startsWith('send an email') ||
        clean.startsWith('send the email') ||
        clean.startsWith('send the mail') ||
        clean.startsWith('send message') ||
        clean.startsWith('send a message') ||
        clean.startsWith('send sms') ||
        clean.contains('@')) {
      return false;
    }

    const Set<String> exactAffirmatives = <String>{
      'yes', 'yeah', 'yep', 'sure', 'proceed', 'send', 'send it', 'confirm',
      'go ahead', 'do it', 'please send', 'yes please', 'yes send', 'yes proceed',
      'send it now', 'ok send', 'okay send',
      'looks good', 'that looks good', 'sounds good', 'all good', 'looks great', 'perfect',
      'call her', 'call him', 'call them', 'please do', 'it looks good', 'yes that looks good',
      'yes call him', 'yes call her', 'yes send it', 'ok', 'okay', 'yes do it'
    };

    if (exactAffirmatives.contains(clean)) return true;

    if (clean.startsWith('yes ') ||
        clean.startsWith('yeah ') ||
        clean.startsWith('yep ') ||
        clean.startsWith('sure ') ||
        clean.startsWith('proceed ') ||
        clean.startsWith('confirm ') ||
        clean.startsWith('ok ') ||
        clean.startsWith('okay ')) {
      return true;
    }

    return false;
  }

  /// Evaluates whether an utterance is purely a negative cancellation token.
  static bool _isPureCancellationUtterance(String text) {
    final String clean = text.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9\s]'), '');
    if (clean.isEmpty) return false;

    if (clean.contains(' and ') ||
        clean.startsWith('find ') ||
        clean.startsWith('search ') ||
        clean.startsWith('open ') ||
        clean.startsWith('play ') ||
        clean.contains('@')) {
      return false;
    }

    const Set<String> exactNegatives = <String>{
      'no', 'nope', 'dont', 'cancel', 'stop', 'abort', 'never mind', 'nevermind',
      'discard', 'dont send', 'do not send', 'no dont', 'no cancel', 'hold on',
      'no cancel it', 'cancel it', 'cancel that', 'no do not', 'no dont send'
    };

    if (exactNegatives.contains(clean)) return true;

    if (clean.startsWith('no ') ||
        clean.startsWith('cancel ') ||
        clean.startsWith('dont ') ||
        clean.startsWith('do not ')) {
      return true;
    }

    return false;
  }

  /// Orchestrates a user prompt through LLM function calling, capability execution,
  /// and conversational confirmation gating.
  Future<ToolOrchestrationOutcome> process({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? imageBase64,
  }) async {
    final String trimmed = prompt.trim();
    if (trimmed.isEmpty && (imageBase64 == null || imageBase64.isEmpty)) {
      return const ToolOrchestrationOutcome(
        isSuccess: false,
        speechResponse: 'I did not catch that. Please speak again.',
      );
    }

    final String? sessionToken = contextTracker?.sessionId;
    final int currentTurnIndex = contextTracker?.currentTurnIndex ?? 0;

    try {
      // -------------------------------------------------------------------------
      // 1. Centralized Confirmation Gating: Check pending confirmation
      // -------------------------------------------------------------------------
      if (contextTracker != null && contextTracker!.hasPendingConfirmation) {
        final PendingConfirmation pending = contextTracker!.pendingConfirmation!;

        // Validate session binding: confirmation cannot originate from another session
        if (contextTracker!.sessionId != null && pending.sessionId != contextTracker!.sessionId) {
          debugPrint('[ToolOrchestrator] Session mismatch on pending confirmation. Rejecting.');
          contextTracker!.clearPendingConfirmation();
          return const ToolOrchestrationOutcome(
            isSuccess: false,
            speechResponse: 'That confirmation belongs to a previous session and is no longer valid.',
          );
        }

        // Validate timeout / expiration
        if (pending.isExpired) {
          debugPrint('[ToolOrchestrator] Pending confirmation expired. Rejecting.');
          contextTracker!.clearPendingConfirmation();
          return const ToolOrchestrationOutcome(
            isSuccess: false,
            speechResponse: 'The confirmation request timed out. Please request the action again.',
          );
        }

        if (isNegativeCancellation(trimmed)) {
          debugPrint('[ToolOrchestrator] User cancelled pending action: ${pending.actionName}');
          contextTracker!.cancelPendingConfirmation('user_cancelled');
          contextTracker!.clearActiveTask();
          ledger.updateState(pending.operationId, OperationState.failed, errorMessage: 'User cancelled');
          final String cancelMsg = pending.actionName == 'manage_alarm'
              ? 'Alarm request cancelled.'
              : 'Cancelled. I will not proceed with that action.';
          return ToolOrchestrationOutcome(
            isSuccess: true,
            speechResponse: cancelMsg,
          );
        }

        final bool isReviewComment = DynamicEmailPlanner.isReviewFeedback(trimmed);

        if (pending.actionName == 'manage_email' &&
            (pending.arguments['action'] == 'send' || pending.arguments['action'] == 'compose') &&
            isReviewComment) {
          return const ToolOrchestrationOutcome(
            isSuccess: true,
            speechResponse: 'Glad it looks good. Say "Send it" whenever you are ready to send, or let me know if you would like any other changes.',
            requiresConfirmation: true,
          );
        }

        final bool isConfirmed = (pending.actionName == 'manage_email')
            ? ConfirmationGate.isAffirmativeForEmailSend(trimmed)
            : isAffirmativeConfirmation(trimmed);

        if (isConfirmed) {
          debugPrint('[ToolOrchestrator] User confirmed pending action: ${pending.actionName}');
          final PendingConfirmation toExecute = pending;
          contextTracker!.clearPendingConfirmation();
          final String opId = ledger.registerOperation(
            toExecute.actionName,
            toExecute.arguments,
            sessionId: toExecute.sessionId,
            turnIndex: toExecute.turnIndex,
            operationId: toExecute.operationId,
          );
          ledger.updateState(opId, OperationState.dispatched);
          final Map<String, dynamic> result =
              await capabilityRegistry.executeTool(toExecute.actionName, toExecute.arguments);
          final ObservationResult observation = ObservationEngine.evaluate(
            operationId: opId,
            toolName: toExecute.actionName,
            toolArguments: toExecute.arguments,
            rawResult: result,
          );
          ledger.recordObservation(opId, observation);
          String speech = TruthReporter.reportObservation(observation, fallbackMessage: result['message'] as String?);
          if (!speech.endsWith('.') && !speech.endsWith('!')) {
            speech = '$speech.';
          }
          if (result['success'] == true) {
            contextTracker?.clearActiveTask();
          }
          return ToolOrchestrationOutcome(
            isSuccess: result['success'] == true,
            speechResponse: speech,
            executedTools: <Map<String, dynamic>>[
              <String, dynamic>{
                ...result,
                'observation': observation.toJson(),
                'status': observation.status.name,
                'evidence_source': observation.evidenceSource,
              }
            ],
          );
        } else {
          // Check for in-flight slot corrections before expiring pending confirmation
          // 1. Alarm time correction (dynamic time resolution without brittle regex)
          if (pending.actionName == 'manage_alarm') {
            final ({int hour, int minutes, String formattedTime, String rawTime})? parsedTime =
                _parseAlarmTimeExpression(trimmed);
            if (parsedTime != null) {
              final Map<String, dynamic> updatedArgs = Map<String, dynamic>.from(pending.arguments);
              updatedArgs['hour'] = parsedTime.hour;
              updatedArgs['minutes'] = parsedTime.minutes;
              updatedArgs['time'] = parsedTime.rawTime;
              updatedArgs['formattedTime'] = parsedTime.formattedTime;
              final String newPrompt =
                  'I have updated the alarm to ${parsedTime.rawTime}. Would you like me to set it now?';
              contextTracker!.setPendingConfirmation(
                operationId: pending.operationId,
                sessionId: pending.sessionId,
                turnIndex: pending.turnIndex,
                actionName: 'manage_alarm',
                arguments: updatedArgs,
                confirmationPrompt: newPrompt,
              );
              return ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: newPrompt,
                requiresConfirmation: true,
              );
            }
          }

          // 2. Dynamic Email Planning (Intent classification, semantic slot resolution, review comments, undo)
          if (pending.actionName == 'manage_email') {
            final Map<String, dynamic> updatedArgs = Map<String, dynamic>.from(pending.arguments);
            final EmailDraft? activeDraft = capabilityRegistry.emailManager.draftManager.getActiveDraft('default_user');

            final DynamicEmailPlan plan = await DynamicEmailPlanner.plan(
              userUtterance: trimmed,
              currentDraft: activeDraft,
              activeTaskSlots: contextTracker?.getActiveTaskSlots('email_composition') ?? updatedArgs,
              conversationHistory: conversationHistory,
              llmService: llmService,
              hasPendingConfirmation: true,
            );

            // Case A: Review / feedback comment without send verb (e.g. "Looks good", "That's perfect")
            if (plan.isReviewCommentOnly) {
              return const ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: 'Glad it looks good. Say "Send it" whenever you are ready to send, or let me know if you would like any other changes.',
                requiresConfirmation: true,
              );
            }

            // Case B: Review / Show draft request
            if (plan.intent == DynamicEmailIntent.reviewDraft) {
              final String r = (updatedArgs['recipient'] as String? ?? 'the recipient');
              final String s = (updatedArgs['subject'] as String? ?? 'No Subject');
              final String b = (updatedArgs['body'] as String? ?? '');
              return ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: 'Here is your draft email to $r. Subject: $s. Body: $b. Would you like me to send it?',
                requiresConfirmation: true,
              );
            }

            // Case C: Undo / Revert modification
            if (plan.intent == DynamicEmailIntent.undoChange) {
              final EmailOperationResult undoRes = await capabilityRegistry.emailManager.undoLastModification(userId: 'default_user');
              if (undoRes.isSuccess && undoRes.draft != null) {
                updatedArgs['recipient'] = undoRes.draft!.recipient;
                updatedArgs['subject'] = undoRes.draft!.subject;
                updatedArgs['body'] = undoRes.draft!.body;
                contextTracker!.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: undoRes.draft!.recipient);
                contextTracker!.recordTaskSlot(taskType: 'email_composition', key: 'subject', value: undoRes.draft!.subject);
                contextTracker!.recordTaskSlot(taskType: 'email_composition', key: 'body', value: undoRes.draft!.body);
              }
              final String r = (updatedArgs['recipient'] as String? ?? 'the recipient');
              final String s = (updatedArgs['subject'] as String? ?? 'No Subject');
              final String b = (updatedArgs['body'] as String? ?? '');
              return ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: 'Done. I have reverted to the previous draft. Recipient: $r. Subject: $s. Body: $b. Would you like me to send it?',
                requiresConfirmation: true,
              );
            }

            // Case D: Cancel / Discard
            if (plan.intent == DynamicEmailIntent.cancelEmail) {
              contextTracker!.cancelPendingConfirmation('user_cancelled');
              contextTracker!.clearActiveTask();
              ledger.updateState(pending.operationId, OperationState.failed, errorMessage: 'User cancelled');
              return const ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: 'Cancelled. I will not proceed with that action.',
              );
            }

            // Case E: Dynamic modification or slot update
            bool wasUpdated = false;

            if (plan.newRecipient != null && plan.newRecipient!.trim().isNotEmpty) {
              final String newRec = plan.newRecipient!.trim();
              updatedArgs['recipient'] = newRec;
              contextTracker!.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: newRec);
              wasUpdated = true;
            }

            if (plan.newSubject != null && plan.newSubject!.trim().isNotEmpty) {
              final String newSubj = plan.newSubject!.trim();
              updatedArgs['subject'] = newSubj;
              contextTracker!.recordTaskSlot(taskType: 'email_composition', key: 'subject', value: newSubj);
              wasUpdated = true;
            }

            if (plan.newBody != null && plan.newBody!.trim().isNotEmpty) {
              final String newBody = plan.newBody!.trim();
              updatedArgs['body'] = newBody;
              contextTracker!.recordTaskSlot(taskType: 'email_composition', key: 'body', value: newBody);
              wasUpdated = true;
            } else if (plan.isDelegated) {
              final String newBody = await _generateDynamicSlotContent(
                slotKey: 'body',
                taskType: 'email_composition',
                userInstruction: trimmed,
                conversationHistory: conversationHistory,
              );
              updatedArgs['body'] = newBody;
              contextTracker!.recordTaskSlot(taskType: 'email_composition', key: 'body', value: newBody);
              wasUpdated = true;
            }

            if (wasUpdated) {
              await capabilityRegistry.emailManager.updateDraft(
                userId: 'default_user',
                newRecipient: plan.newRecipient != null ? updatedArgs['recipient'] as String? : null,
                newSubject: plan.newSubject != null ? updatedArgs['subject'] as String? : null,
                newBody: (plan.newBody != null || plan.isDelegated) ? updatedArgs['body'] as String? : null,
              );

              updatedArgs['action'] = 'send';

              final String r = (updatedArgs['recipient'] as String? ?? 'the recipient');
              final String s = (updatedArgs['subject'] as String? ?? 'No Subject');
              final String b = (updatedArgs['body'] as String? ?? '');

              final String statusPrefix = plan.newSubject != null
                  ? 'Done. I have updated the subject.'
                  : (trimmed.toLowerCase().contains('short')
                      ? 'Sure. I have shortened it.'
                      : (trimmed.toLowerCase().contains('polite')
                          ? 'Done. I have made the draft more polite.'
                          : (plan.modificationSummary ?? 'Done. I have updated the email draft.')));

              final String newPrompt =
                  '$statusPrefix Recipient: $r. Subject: $s. Body: $b. Would you like me to send it?';
              contextTracker!.setPendingConfirmation(
                operationId: pending.operationId,
                sessionId: pending.sessionId,
                turnIndex: pending.turnIndex,
                actionName: 'manage_email',
                arguments: updatedArgs,
                confirmationPrompt: newPrompt,
              );
              return ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: newPrompt,
                requiresConfirmation: true,
              );
            }

            // Case F: Clarification / Query / User wants to make a change but hasn't specified fields yet
            if (plan.intent == DynamicEmailIntent.clarifyOrQuery || (!wasUpdated && plan.intent == DynamicEmailIntent.modifyDraft)) {
              final String clarification = plan.modificationSummary ?? 'Sure, what would you like me to change in the draft?';
              return ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: clarification,
                requiresConfirmation: true,
              );
            }
          }

          // Unrelated command: safely expire the pending confirmation so it cannot be triggered later
          debugPrint('[ToolOrchestrator] User shifted intent; safely clearing pending confirmation.');
          contextTracker!.cancelPendingConfirmation('intent_shift');
        }
      } else if (contextTracker != null && !contextTracker!.hasPendingConfirmation) {
        // If there is no active pending confirmation, reject standalone confirmation/cancellation tokens
        if (_isPureConfirmationUtterance(trimmed)) {
          return const ToolOrchestrationOutcome(
            isSuccess: false,
            speechResponse: 'There is no pending action to confirm.',
          );
        }
        if (_isPureCancellationUtterance(trimmed)) {
          return const ToolOrchestrationOutcome(
            isSuccess: true,
            speechResponse: 'There is no pending action to cancel.',
          );
        }
      }

    // -------------------------------------------------------------------------
    // 1b. Capture any raw email address in prompt for ongoing task context
    // -------------------------------------------------------------------------
    final RegExp emailRegex = RegExp(r'\b[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}\b');
    final Match? emailMatch = emailRegex.firstMatch(trimmed);
    if (emailMatch != null) {
      contextTracker?.recordTaskSlot(
        taskType: contextTracker?.activeTask?.taskType ?? 'email_composition',
        key: 'recipient',
        value: emailMatch.group(0)!,
      );
    }

    // Dynamic slot delegation and explicit content extraction:
    final ({List<String> constraints, String factualContent, bool isDelegated, String? detectedSlot}) parsedInstruction =
        _parseSlotInstruction(trimmed);

    if (parsedInstruction.isDelegated) {
      final String slotKey = parsedInstruction.detectedSlot ?? 'body';
      final String taskType = contextTracker?.activeTask?.taskType ?? 'email_composition';
      final String resolvedValue = await _generateDynamicSlotContent(
        slotKey: slotKey,
        taskType: taskType,
        userInstruction: trimmed,
        conversationHistory: conversationHistory,
      );

      // Lifecycle Guard: check if session was terminated or reset during dynamic slot generation
      if (contextTracker != null && !contextTracker!.isSessionValid(sessionToken)) {
        debugPrint('[ToolOrchestrator] Session terminated during dynamic slot generation. Discarding output.');
        return const ToolOrchestrationOutcome(
          isSuccess: false,
          speechResponse: '',
        );
      }

      contextTracker?.recordTaskSlot(
        taskType: taskType,
        key: slotKey,
        value: resolvedValue,
      );

      // If the user delegated writing the body, but no subject was set yet,
      // dynamically generate a relevant subject matching the context so both fields are ready.
      if (slotKey == 'body') {
        final String? existingSubj = contextTracker?.getTaskSlot(taskType, 'subject') as String?;
        if (existingSubj == null || existingSubj.isEmpty || existingSubj == 'No Subject') {
          final String autoSubj = await _generateDynamicSlotContent(
            slotKey: 'subject',
            taskType: taskType,
            userInstruction: trimmed,
            conversationHistory: conversationHistory,
          );
          if (contextTracker != null && !contextTracker!.isSessionValid(sessionToken)) {
            debugPrint('[ToolOrchestrator] Session terminated during subject generation. Discarding output.');
            return const ToolOrchestrationOutcome(
              isSuccess: false,
              speechResponse: '',
            );
          }
          contextTracker?.recordTaskSlot(
            taskType: taskType,
            key: 'subject',
            value: autoSubj,
          );
        }
      }
    } else if (parsedInstruction.factualContent.isNotEmpty && parsedInstruction.detectedSlot != null) {
      final String slotKey = parsedInstruction.detectedSlot!;
      final String taskType = contextTracker?.activeTask?.taskType ?? 'email_composition';
      contextTracker?.recordTaskSlot(
        taskType: taskType,
        key: slotKey,
        value: parsedInstruction.factualContent,
      );
    }

    // -------------------------------------------------------------------------
    // 2. Gather persistent user memory block (strictly separated from active tasks)
    // -------------------------------------------------------------------------
    String? memoryBlock;
    if (persistentMemoryService != null) {
      try {
        memoryBlock = await persistentMemoryService!.formatForSystemPrompt(query: trimmed);
      } catch (e) {
        debugPrint('[ToolOrchestrator] Error gathering persistent memory: $e');
      }
    }

    // -------------------------------------------------------------------------
    // 3. Fetch tool specifications from CapabilityRegistry
    // -------------------------------------------------------------------------
    final List<Map<String, dynamic>> toolSpecs = capabilityRegistry.getOpenAiToolSpecs();

    // -------------------------------------------------------------------------
    // 4. ReAct Multi-Hop Execution Loop (Max 3 iterations)
    // -------------------------------------------------------------------------
    final List<Map<String, dynamic>> accumulatedToolResults = <Map<String, dynamic>>[];
    final List<Map<String, dynamic>> allExecutedResults = <Map<String, dynamic>>[];
    final List<String> allToolMessages = <String>[];
    String? lastModel;
    String? lastRawContent;
    String? lastErrorMessage;
    int iteration = 0;
    const int maxIterations = 3;

    while (iteration < maxIterations) {
      iteration++;

      // Lifecycle Guard: check if session was terminated or reset before orchestration
      if (contextTracker != null && !contextTracker!.isSessionValid(sessionToken)) {
        debugPrint('[ToolOrchestrator] Session terminated before ReAct iteration $iteration. Dropping output.');
        return const ToolOrchestrationOutcome(
          isSuccess: false,
          speechResponse: '',
        );
      }

      final LlmOrchestrationResult orchResult;
      if (imageBase64 != null && imageBase64.isNotEmpty && llmService is BackendLlmReasoningService) {
        orchResult = await (llmService as BackendLlmReasoningService).orchestrate(
          prompt: trimmed.isNotEmpty ? trimmed : 'Please analyze this image.',
          tools: toolSpecs,
          toolResults: accumulatedToolResults.isNotEmpty ? accumulatedToolResults : null,
          conversationHistory: conversationHistory,
          persistentMemory: memoryBlock,
          currentDeviceTime: currentDeviceTime,
          imageBase64: imageBase64,
        );
      } else {
        orchResult = await llmService.orchestrate(
          prompt: trimmed,
          tools: toolSpecs,
          toolResults: accumulatedToolResults.isNotEmpty ? accumulatedToolResults : null,
          conversationHistory: conversationHistory,
          persistentMemory: memoryBlock,
          currentDeviceTime: currentDeviceTime,
        );
      }

      // Lifecycle Guard: check if session was terminated or reset during LLM orchestration
      if (contextTracker != null && !contextTracker!.isSessionValid(sessionToken)) {
        debugPrint('[ToolOrchestrator] Session terminated during LLM orchestration hop $iteration. Dropping output.');
        return const ToolOrchestrationOutcome(
          isSuccess: false,
          speechResponse: '',
        );
      }

      if (!orchResult.isSuccess) {
        lastErrorMessage = orchResult.errorMessage;
        if (iteration == 1 && accumulatedToolResults.isEmpty) {
          // Fall through to offline fallback below
          break;
        }
        return ToolOrchestrationOutcome(
          isSuccess: false,
          speechResponse: orchResult.errorMessage ?? 'I encountered an error executing your request.',
          executedTools: allExecutedResults,
          model: lastModel,
          rawContent: lastRawContent,
        );
      }

      lastModel = orchResult.model;
      lastRawContent = orchResult.content;

      // 5a. Pure conversational response without tool calls (or final ReAct synthesis)
      if (!orchResult.hasToolCalls) {
        final String trimmedLower = trimmed.toLowerCase();

        // Check if user explicitly asked to cancel, drop, or restart an email task
        final bool isCancellationOrRestart = trimmedLower.contains('old mail') ||
            trimmedLower.contains('drop') ||
            trimmedLower.contains('cancel') ||
            trimmedLower.contains('discard') ||
            trimmedLower.contains('start over') ||
            trimmedLower.contains('never mind') ||
            trimmedLower.contains('nevermind');

        if (isCancellationOrRestart) {
          contextTracker?.cancelActiveTask(reason: 'user_requested_new_or_drop');
        } else {
          // Active email draft completion check: ONLY trigger if this turn is related to email composition
          final bool isEmailRelatedTurn = trimmedLower.contains('email') ||
              trimmedLower.contains('mail') ||
              trimmedLower.contains('subject') ||
              trimmedLower.contains('body') ||
              trimmedLower.contains('@') ||
              (conversationHistory != null &&
                  conversationHistory.isNotEmpty &&
                  (conversationHistory.last['content']?.toLowerCase().contains('email') ?? false));

          final Map<String, dynamic>? activeSlots = contextTracker?.getActiveTaskSlots('email_composition');
          if (isEmailRelatedTurn && activeSlots != null) {
            final String? r = activeSlots['recipient'] as String?;
            final String? s = activeSlots['subject'] as String?;
            final String? b = activeSlots['body'] as String?;
            if (r != null && r.contains('@') && s != null && s.trim().isNotEmpty && s != 'No Subject' && b != null && b.trim().isNotEmpty) {
              final String app = (activeSlots['app'] as String?) ?? 'gmail';
              final EmailDraft? existingDraft = capabilityRegistry.emailManager.draftManager.getActiveDraft('default_user');
              String? draftId = existingDraft?.id;
              if (draftId == null && await capabilityRegistry.emailManager.hasActiveProvider('default_user')) {
                final EmailOperationResult cr = await capabilityRegistry.emailManager.createDraft(
                  userId: 'default_user',
                  recipient: r,
                  subject: s,
                  body: b,
                  preferredProvider: app,
                );
                draftId = cr.providerDraftId ?? cr.draft?.id;
              }

              final String prompt = 'Here is your draft email to $r. Subject: $s. Body: $b. Would you like me to send it?';
              final Map<String, dynamic> draftArgs = <String, dynamic>{
                'action': 'send',
                'recipient': r,
                'subject': s,
                'body': b,
                if (draftId != null) 'draft_id': draftId,
                'app': app,
              };
              final String opId = ledger.registerOperation(
                'manage_email',
                draftArgs,
                sessionId: sessionToken,
                turnIndex: currentTurnIndex,
              );
              contextTracker?.setPendingConfirmation(
                operationId: opId,
                sessionId: sessionToken,
                turnIndex: currentTurnIndex,
                actionName: 'manage_email',
                arguments: draftArgs,
                confirmationPrompt: prompt,
              );
              return ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: prompt,
                requiresConfirmation: true,
                model: lastModel,
                rawContent: lastRawContent,
                executedTools: allExecutedResults,
              );
            }
          }
        }

        final String answer = orchResult.content?.trim() ?? '';
        final String answerLower = answer.toLowerCase();

        // ---------------------------------------------------------------------
        // Long-Term Memory Reliability & Persistence Enforcement Guard:
        // If the user issued an explicit directive to save memory, or if the LLM
        // claims it saved a memory, verify whether a memory tool was actually executed.
        // If no memory tool ran, persist to storage now and verify genuine success!
        // ---------------------------------------------------------------------
        final bool userRequestedMemorySave = _memorySaveDirectivePattern.hasMatch(trimmed);
        final bool answerClaimsMemorySaved = answerLower.contains('saved') &&
            (answerLower.contains('remember') || answerLower.contains('preference') || answerLower.contains('record'));

        if ((userRequestedMemorySave || answerClaimsMemorySaved) && persistentMemoryService != null) {
          final bool memoryToolAlreadyRan = allExecutedResults.any((m) =>
              m['tool'] == 'save_user_memory' ||
              (m['tool'] == 'manage_user_memory' && m['arguments']?['action'] == 'save'));

          if (!memoryToolAlreadyRan) {
            String factCandidate = trimmed;
            final Match? match = _memorySaveDirectivePattern.firstMatch(trimmed);
            if (match != null && match.group(1) != null && match.group(1)!.trim().isNotEmpty) {
              factCandidate = match.group(1)!.trim();
            }

            if (PersistentMemoryService.isSensitiveSecret(factCandidate)) {
              return const ToolOrchestrationOutcome(
                isSuccess: false,
                speechResponse: 'Refused to save memory: sensitive credentials, passwords, or tokens cannot be stored.',
              );
            }

            final bool persisted = await persistentMemoryService!.addMemory(factCandidate);
            if (!persisted) {
              return const ToolOrchestrationOutcome(
                isSuccess: false,
                speechResponse: 'I was unable to save that memory to device storage. Please try again.',
              );
            } else {
              final String confirmedSpeech = "Got it, I've saved that $factCandidate.";
              return ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: confirmedSpeech,
                model: lastModel,
                rawContent: lastRawContent,
              );
            }
          }
        }

        if (answerLower.contains('recipient') || answerLower.contains('email address') || answerLower.contains('subject line') || answerLower.contains('email body') || trimmed.toLowerCase().contains('email') || trimmed.toLowerCase().contains('mail')) {
          if (contextTracker != null && !contextTracker!.hasActiveTask) {
            contextTracker!.startNewTask('email_composition');
          }
        }

        String finalSpeech;
        if (allToolMessages.isNotEmpty) {
          if (answer.isNotEmpty && !answer.startsWith('I have processed your request')) {
            finalSpeech = answer;
          } else {
            finalSpeech = allToolMessages.join(' ');
          }
        } else if (answer.isNotEmpty) {
          finalSpeech = answer;
        } else {
          finalSpeech = 'I have processed your request.';
        }

        return ToolOrchestrationOutcome(
          isSuccess: true,
          speechResponse: finalSpeech,
          executedTools: allExecutedResults,
          model: lastModel,
          rawContent: lastRawContent,
        );
      }

      // 5b. One or more tool calls to execute in this iteration
      bool hasNewExecutableTools = false;
      bool hasInteractiveTool = false;

      for (final LlmToolCall call in orchResult.toolCalls) {
        if (call.name.trim().isEmpty) {
          debugPrint('[ToolOrchestrator ERROR] Received tool call with missing or empty tool name: ${call.id}');
          return ToolOrchestrationOutcome(
            isSuccess: false,
            speechResponse: 'Cannot execute tool call: tool name is missing or empty.',
            model: lastModel,
          );
        }

        // ---------------------------------------------------------------------
        // Confirmation Interception for Consequential Tools
        // ---------------------------------------------------------------------
        final ToolDefinition? toolDef = capabilityRegistry.getTool(call.name);
        final bool isEmailAction = call.name == 'manage_email';
        final String emailAction = (call.arguments['action'] as String? ?? '').toLowerCase();
        final bool isEmailSendOrDraft = isEmailAction &&
            (emailAction == 'send' || emailAction == 'read_draft' || emailAction == 'compose');
        final bool isMemoryClear = call.name == 'clear_user_memories' ||
            (call.name == 'manage_user_memory' &&
                ((call.arguments['action'] as String? ?? '').toLowerCase() == 'clear' ||
                    (call.arguments['action'] as String? ?? '').toLowerCase() == 'clear_all'));
        final bool requiresGate = ConfirmationGate.isConfirmationRequired(
              toolName: call.name,
              arguments: call.arguments,
            ) ||
            isEmailSendOrDraft;

        if (requiresGate) {
          String confirmationPrompt;
          final Map<String, dynamic> pendingArgs = Map<String, dynamic>.from(call.arguments);

          if (call.name == 'manage_email') {
            String? recipient = call.arguments['recipient'] as String?;
            if (recipient == null || recipient.trim().isEmpty || recipient == 'the recipient' || recipient == 'recipient') {
              recipient = contextTracker?.getTaskSlot('email_composition', 'recipient') as String?;
            }

            if (recipient != null) {
              final String recLower = recipient.trim().toLowerCase();
              if (recLower == 'me' || recLower == 'myself' || recLower == 'to me' || recLower == 'to myself') {
                final String? connectedEmail = await capabilityRegistry.emailManager.authManager.getConnectedEmail('default_user', 'gmail');
                if (connectedEmail != null && connectedEmail.isNotEmpty) {
                  recipient = connectedEmail;
                }
              }
            }

            String? subject = call.arguments['subject'] as String?;
            if (subject == null || subject.trim().isEmpty || subject == 'No Subject') {
              subject = contextTracker?.getTaskSlot('email_composition', 'subject') as String?;
            }

            String? body = call.arguments['body'] as String?;
            if (body == null || body.trim().isEmpty) {
              body = contextTracker?.getTaskSlot('email_composition', 'body') as String?;
            }

            final String app = (call.arguments['app'] as String?) ??
                (contextTracker?.getTaskSlot('email_composition', 'app') as String?) ??
                'gmail';

            // Case 1: Recipient is missing
            if (recipient == null || recipient.trim().isEmpty || recipient == 'the recipient' || recipient == 'recipient') {
              contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'action', value: 'compose');
              if (subject != null && subject.isNotEmpty && subject != 'No Subject') {
                contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'subject', value: subject);
              }
              if (body != null && body.isNotEmpty) {
                contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'body', value: body);
              }
              contextTracker?.clearPendingConfirmation();
              return const ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: "Whom would you like to send this email to? Please tell me the recipient's email address.",
              );
            }

            // Case 2: Subject is missing
            if (subject == null || subject.trim().isEmpty || subject == 'No Subject') {
              contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: recipient);
              if (body != null && body.isNotEmpty) {
                contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'body', value: body);
              }
              contextTracker?.clearPendingConfirmation();
              return const ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: 'Got it. What would you like the subject line to be?',
              );
            }

            // Case 3: Body is missing
            if (body == null || body.trim().isEmpty) {
              contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: recipient);
              contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'subject', value: subject);
              contextTracker?.clearPendingConfirmation();
              return const ToolOrchestrationOutcome(
                isSuccess: true,
                speechResponse: 'Understood. What would you like the email body to say?',
              );
            }

            // Case 4: Complete draft with all three fields validated!
            contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: recipient);
            contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'subject', value: subject);
            contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'body', value: body);
            contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'app', value: app);

            String? draftId = (call.arguments['draft_id'] as String?) ??
                (contextTracker?.getTaskSlot('email_composition', 'draft_id') as String?);

            if (draftId == null && await capabilityRegistry.emailManager.hasActiveProvider('default_user')) {
              final EmailOperationResult cr = await capabilityRegistry.emailManager.createDraft(
                userId: 'default_user',
                recipient: recipient,
                subject: subject,
                body: body,
                preferredProvider: app,
              );
              draftId = cr.providerDraftId ?? cr.draft?.id;
              if (draftId != null) {
                contextTracker?.recordTaskSlot(taskType: 'email_composition', key: 'draft_id', value: draftId);
              }
            }

            pendingArgs['action'] = 'send';
            pendingArgs['recipient'] = recipient;
            pendingArgs['subject'] = subject;
            pendingArgs['body'] = body;
            pendingArgs['app'] = app;
            if (draftId != null) {
              pendingArgs['draft_id'] = draftId;
            }
          }

          confirmationPrompt = toolDef?.generateConfirmationPrompt(pendingArgs) ??
              (isMemoryClear
                  ? 'Are you sure you want to forget all saved memories? This action cannot be undone.'
                  : 'Would you like me to proceed with ${call.name}?');

          final String opId = ledger.registerOperation(
            call.name,
            pendingArgs,
            sessionId: sessionToken,
            turnIndex: currentTurnIndex,
          );

          debugPrint('[ToolOrchestrator] Consequential tool ${call.name} gated. Awaiting user confirmation.');
          contextTracker?.setPendingConfirmation(
            operationId: opId,
            sessionId: sessionToken,
            turnIndex: currentTurnIndex,
            actionName: call.name,
            arguments: pendingArgs,
            confirmationPrompt: confirmationPrompt,
          );

          return ToolOrchestrationOutcome(
            isSuccess: true,
            speechResponse: confirmationPrompt,
            requiresConfirmation: true,
            model: lastModel,
            rawContent: lastRawContent,
            executedTools: allExecutedResults,
          );
        }

        // Normal tool execution with turn-scoped deduplication and ledger logging
        if (ledger.isDuplicate(call.name, call.arguments, sessionId: sessionToken, turnIndex: currentTurnIndex)) {
          debugPrint('[ToolOrchestrator] Duplicate tool call suppressed: ${call.name}');
          final String key = OperationLedger.computeIdempotencyKey(
            actionName: call.name,
            arguments: call.arguments,
            sessionId: sessionToken,
            turnIndex: currentTurnIndex,
          );
          final LedgerEntry? existing = ledger.getEntryByIdempotencyKey(key) ??
              ledger.allEntries.cast<LedgerEntry?>().firstWhere(
                (LedgerEntry? e) => e != null && e.actionName == call.name,
                orElse: () => null,
              );
          accumulatedToolResults.add(<String, dynamic>{
            'tool_call_id': call.id,
            'name': call.name,
            'arguments': call.arguments,
            'result': existing?.result ?? <String, dynamic>{'success': true, 'message': 'Already executed'},
          });
          continue;
        }

        final String opId = ledger.registerOperation(
          call.name,
          call.arguments,
          sessionId: sessionToken,
          turnIndex: currentTurnIndex,
        );
        ledger.updateState(opId, OperationState.dispatched);
        hasNewExecutableTools = true;

        debugPrint('[ToolOrchestrator] [TOOL_EXECUTION] Hop $iteration: Executing tool: ${call.name} with args: ${call.arguments}');
        final ToolDefinition? def = capabilityRegistry.getTool(call.name);
        final AndroidToolPermissionService? permSvc = permissionService;
        if (def != null && permSvc != null && def.requiredPermissions.isNotEmpty) {
          for (final String perm in def.requiredPermissions) {
            AppPermissionStatus pStatus = await permSvc.checkAndroidPermission(perm);
            if (pStatus == AppPermissionStatus.denied) {
              pStatus = await permSvc.requestAndroidPermission(perm);
            }
            if (!pStatus.isGranted) {
              return ToolOrchestrationOutcome(
                isSuccess: false,
                speechResponse:
                    'I need $perm permission to run ${call.name}. Please grant it in app settings.',
                executedTools: allExecutedResults,
              );
            }
          }
        }
        final Map<String, dynamic> result =
            await capabilityRegistry.executeTool(call.name, call.arguments);
        final ObservationResult observation = ObservationEngine.evaluate(
          operationId: opId,
          toolName: call.name,
          toolArguments: call.arguments,
          rawResult: result,
        );
        ledger.recordObservation(opId, observation);
        debugPrint('[ToolOrchestrator] [TOOL_RESULT] Hop $iteration Tool: ${call.name}, observation: ${observation.status.name} (evidence: ${observation.evidenceSource})');
        allExecutedResults.add(<String, dynamic>{
          ...result,
          'observation': observation.toJson(),
          'status': observation.status.name,
          'evidence_source': observation.evidenceSource,
        });

        final String speechMsg = (result['message'] as String?)?.isNotEmpty == true
            ? (result['message'] as String)
            : TruthReporter.reportObservation(observation);
        if (speechMsg.isNotEmpty) {
          allToolMessages.add(speechMsg);
        }

        // Record for next ReAct hop
        accumulatedToolResults.add(<String, dynamic>{
          'tool_call_id': call.id,
          'name': call.name,
          'arguments': call.arguments,
          'result': <String, dynamic>{
            ...result,
            'observation': observation.toJson(),
            'status': observation.status.name,
            'evidence_source': observation.evidenceSource,
            'can_proceed': observation.canProceed,
            'requires_replanning': observation.requiresReplanning,
            if (observation.suggestedAlternative != null)
              'suggested_alternative': observation.suggestedAlternative,
          },
        });

        if (observation.status == VerificationStatus.requiresUserAction) {
          hasInteractiveTool = true;
        }
      }

      // If no new tools were executed (e.g. all were duplicates), exit ReAct loop
      if (!hasNewExecutableTools) {
        break;
      }

      // If an interactive tool launched an external application requiring user action,
      // exit the ReAct loop and return the outcome immediately!
      if (hasInteractiveTool) {
        final String finalSpeech = allToolMessages.isNotEmpty
            ? allToolMessages.join(' ')
            : 'Prepared the action on your device.';
        return ToolOrchestrationOutcome(
          isSuccess: true,
          speechResponse: finalSpeech,
          executedTools: allExecutedResults,
          model: lastModel,
          rawContent: lastRawContent,
        );
      }
    }

    if (allExecutedResults.isNotEmpty) {
      final bool allFailed = allExecutedResults.every((r) => r['success'] != true || r['status'] == VerificationStatus.failure.name);
      String finalSpeech;

      // If the LLM in a replanning hop provided a synthesised text response (e.g. explaining failure and offering alternative),
      // prefer that synthesized answer!
      if (lastRawContent != null && lastRawContent.trim().isNotEmpty) {
        finalSpeech = lastRawContent.trim();
        return ToolOrchestrationOutcome(
          isSuccess: !allFailed,
          speechResponse: finalSpeech,
          executedTools: allExecutedResults,
          model: lastModel,
          rawContent: lastRawContent,
        );
      }

      if (allFailed) {
        final List<String> failureMessages = allExecutedResults
            .map((Map<String, dynamic> r) {
              final dynamic obs = r['observation'];
              if (obs is Map<String, dynamic> && (obs['message'] as String?)?.isNotEmpty == true) {
                return obs['message'] as String;
              }
              return r['message'] as String? ?? 'Operation failed.';
            })
            .toList();
        finalSpeech = failureMessages.isNotEmpty
            ? failureMessages.join(' ')
            : 'I encountered an error executing the requested action.';
        return ToolOrchestrationOutcome(
          isSuccess: false,
          speechResponse: finalSpeech,
          executedTools: allExecutedResults,
          model: lastModel,
          rawContent: lastRawContent,
        );
      }

      if (allToolMessages.isNotEmpty) {
        finalSpeech = allToolMessages.join(' ');
      } else {
        finalSpeech = 'I have completed your request.';
      }

      return ToolOrchestrationOutcome(
        isSuccess: true,
        speechResponse: finalSpeech,
        executedTools: allExecutedResults,
        model: lastModel,
        rawContent: lastRawContent,
      );
    }

    // -------------------------------------------------------------------------
    // 6. Active task synthesis or fallback to direct query if orchestration offline
    // -------------------------------------------------------------------------
    final String lower = trimmed.toLowerCase();
    final bool isUnrelatedIntent = lower.startsWith('set alarm') ||
        lower.startsWith('alarm') ||
        lower.startsWith('wake me up') ||
        lower.startsWith('open ') ||
        lower.startsWith('launch ') ||
        lower.startsWith('play ') ||
        lower.startsWith('find a video') ||
        lower.startsWith('turn on ') ||
        lower.startsWith('turn off ') ||
        lower.startsWith('what is') ||
        lower.startsWith('what time') ||
        lower.startsWith('difference between') ||
        lower.startsWith('explain ') ||
        lower.startsWith('tell me about') ||
        lower.contains('versus') ||
        lower.contains(' vs ') ||
        lower.startsWith('go to sleep') ||
        lower == 'sleep' ||
        lower.contains('old mail') ||
        lower.contains('drop') ||
        lower.contains('start over') ||
        lower.contains('discard') ||
        lower.contains('cancel');

    if (isUnrelatedIntent) {
      if (contextTracker?.activeTask?.taskType == 'email_composition') {
        contextTracker?.cancelActiveTask(reason: 'intent_shifted_or_cancelled');
      }
    } else {
      final bool isEmailRelatedTurn = lower.contains('email') ||
          lower.contains('mail') ||
          lower.contains('subject') ||
          lower.contains('body') ||
          lower.contains('@');

      final Map<String, dynamic>? activeSlots = contextTracker?.getActiveTaskSlots('email_composition');
      if (isEmailRelatedTurn && activeSlots != null) {
        final String? r = activeSlots['recipient'] as String?;
        final String? s = activeSlots['subject'] as String?;
        final String? b = activeSlots['body'] as String?;
        if (r != null && r.isNotEmpty && s != null && s.isNotEmpty && s != 'No Subject' && b != null && b.isNotEmpty) {
          final EmailOperationResult createRes = await capabilityRegistry.emailManager.createDraft(
            userId: 'default_user',
            recipient: r,
            subject: s,
            body: b,
            preferredProvider: activeSlots['app'] as String?,
          );
          final String prompt = 'Here is your draft email to $r. Subject: $s. Body: $b. Would you like me to send it?';
          final Map<String, dynamic> draftArgs = <String, dynamic>{
            'action': 'send',
            'recipient': r,
            'subject': s,
            'body': b,
            'draft_id': createRes.providerDraftId ?? createRes.draft?.id,
            'app': activeSlots['app'] ?? 'gmail',
          };
          final String opId = ledger.registerOperation(
            'manage_email',
            draftArgs,
            sessionId: sessionToken,
            turnIndex: currentTurnIndex,
          );
          contextTracker?.setPendingConfirmation(
            operationId: opId,
            sessionId: sessionToken,
            turnIndex: currentTurnIndex,
            actionName: 'manage_email',
            arguments: draftArgs,
            confirmationPrompt: prompt,
          );
          return ToolOrchestrationOutcome(
            isSuccess: true,
            speechResponse: prompt,
            requiresConfirmation: true,
          );
        }
        final bool mentionsSubject = lower.contains('subject') || lower.contains('title');
        final bool mentionsBody = lower.contains('body') || lower.contains('message') || lower.contains('content');
        final bool isEmailInitiation = lower.contains('mail') || lower.contains('email') || r != null;

        if (r != null && r.isNotEmpty && (s == null || s.trim().isEmpty || s == 'No Subject') && (b == null || b.trim().isEmpty)) {
          if (mentionsSubject || isEmailInitiation) {
            return const ToolOrchestrationOutcome(
              isSuccess: true,
              speechResponse: 'Got it. What would you like the subject line to be?',
            );
          }
        }
        if (r != null && r.isNotEmpty && s != null && s.trim().isNotEmpty && s != 'No Subject' && (b == null || b.trim().isEmpty)) {
          if (mentionsBody || mentionsSubject || isEmailInitiation) {
            return const ToolOrchestrationOutcome(
              isSuccess: true,
              speechResponse: 'Understood. What would you like the email body to say?',
            );
          }
        }
      }
    }

    debugPrint('[ToolOrchestrator] Orchestration failed (${lastErrorMessage ?? "offline"}). Falling back to direct query.');
    final LlmReasoningResult fallbackQuery = await llmService.query(
      prompt: trimmed,
      conversationHistory: conversationHistory,
      currentDeviceTime: currentDeviceTime,
    );

    if (fallbackQuery.isSuccess) {
      return ToolOrchestrationOutcome(
        isSuccess: true,
        speechResponse: fallbackQuery.answer,
        model: fallbackQuery.model,
      );
    }

      return ToolOrchestrationOutcome(
        isSuccess: false,
        speechResponse: fallbackQuery.errorMessage ??
            'I am having trouble processing your request right now.',
      );
    } finally {
      contextTracker?.incrementTurnIndex();
    }
  }

  /// Flexible, natural language time expression parser for alarm operations.
  /// Extracts hour, minute, and standard display string from expressions like
  /// "7 PM", "7:30 PM", "7:00 AM", "18:00", "5:30", "8 AM instead".
  static ({int hour, int minutes, String formattedTime, String rawTime})? _parseAlarmTimeExpression(String input) {
    final RegExp timeRegex = RegExp(r'\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\b', caseSensitive: false);
    final Match? match = timeRegex.firstMatch(input);
    if (match == null) return null;

    int hour = int.parse(match.group(1)!);
    final int minutes = match.group(2) != null ? int.parse(match.group(2)!) : 0;
    final String? period = match.group(3)?.toLowerCase();

    if (period == 'pm' && hour < 12) {
      hour += 12;
    } else if (period == 'am' && hour == 12) {
      hour = 0;
    }

    if (hour < 0 || hour > 23 || minutes < 0 || minutes > 59) return null;

    final String p = hour >= 12 ? 'PM' : 'AM';
    final int displayHour = (hour == 0 || hour == 12) ? 12 : (hour % 12);
    final String displayMinutes = minutes.toString().padLeft(2, '0');
    final String formatted = '$displayHour:$displayMinutes $p';
    final String raw = match.group(0)!.trim();
    final String normalizedRaw = raw
        .replaceAll(RegExp(r'\bam\b', caseSensitive: false), 'AM')
        .replaceAll(RegExp(r'\bpm\b', caseSensitive: false), 'PM');

    return (hour: hour, minutes: minutes, formattedTime: formatted, rawTime: normalizedRaw);
  }

  /// Parses user instruction to separate constraints, factual content points,
  /// and identify whether generation is delegated or provides explicit slot data.
  static ({
    List<String> constraints,
    String factualContent,
    bool isDelegated,
    String? detectedSlot,
  }) _parseSlotInstruction(String input, [String? defaultSlot]) {
    return DynamicEmailPlanner.extractSlotInstruction(input, defaultSlot);
  }

  /// Dynamically generates slot content (subject, body) via LLM reasoning
  /// without canned templates or hardcoded names.
  Future<String> _generateDynamicSlotContent({
    required String slotKey,
    required String taskType,
    required String userInstruction,
    List<Map<String, String>>? conversationHistory,
  }) async {
    final Map<String, dynamic>? activeSlots = contextTracker?.getActiveTaskSlots(taskType);
    final String recipient = (activeSlots?['recipient'] as String? ?? '').trim();
    final String existingSubject = (activeSlots?['subject'] as String? ?? '').trim();

    final ({List<String> constraints, String factualContent, bool isDelegated, String? detectedSlot}) parsed =
        _parseSlotInstruction(userInstruction, slotKey);

    final String constraintsSummary = parsed.constraints.isNotEmpty
        ? parsed.constraints.join('; ')
        : 'Keep it professional, concise, and appropriate for mobile reading.';

    final String factualSummary = parsed.factualContent.isNotEmpty
        ? 'User-provided factual points: "${parsed.factualContent}". Incorporate ONLY these points.'
        : 'NO factual details or project data provided. Do NOT invent project details, dates, deliverables, or commitments.';

    final String prompt = '''
You are Jarvis, an AI agent. The user is composing an email and delegated the $slotKey generation.
User utterance: "$userInstruction"
Recipient: "$recipient"
Subject: "$existingSubject"

Generation Directives:
- Constraints: $constraintsSummary
- Factual basis: $factualSummary

Strict rules:
1. Generate a realistic, professional, concise $slotKey matching the recipient and subject.
2. NEVER copy user directives, constraints (e.g. "fill the body yourself", "write the body yourself", "don't assume any project details", "make it professional"), or meta-phrasing into the $slotKey.
3. NEVER invent project facts, metrics, deadlines, dates, or deliverables when none are provided. If no factual points were provided, write a polite, neutral professional note appropriate for the subject.
4. NEVER use placeholders like "[Your Name]", "[Project Name]", "[Company]", or fake names.
5. Output ONLY the raw $slotKey text without quotes, without salutations prefix (e.g. "Dear Kartik" or "Hi"), and without sign-offs/signatures (e.g. "Best regards, Jarvis").
''';

    try {
      final LlmReasoningResult res = await llmService.query(
        prompt: prompt,
        conversationHistory: conversationHistory,
      );
      if (res.isSuccess && res.answer.trim().isNotEmpty) {
        String answer = res.answer.trim();
        if ((answer.startsWith('"') && answer.endsWith('"')) ||
            (answer.startsWith("'") && answer.endsWith("'"))) {
          answer = answer.substring(1, answer.length - 1).trim();
        }
        // Sanitize any accidental meta-instruction echoes or placeholders
        final String sanitized = answer
            .replaceAll(RegExp(r'^(?:subject|body|title|message)\s*:\s*', caseSensitive: false), '')
            .replaceAll(RegExp(r'\b(?:fill|write)\s+(?:the\s+)?body\s+yourself\b', caseSensitive: false), '')
            .replaceAll(RegExp(r"\bdon'?t\s+assume\s+(?:any\s+)?project\s+details\b", caseSensitive: false), '')
            .replaceAll(RegExp(r'\[(?:Your Name|Project Name|Company|Name)\]', caseSensitive: false), '')
            .replaceAll(RegExp(r'\s{2,}'), ' ')
            .trim();
        if (sanitized.isNotEmpty) {
          return sanitized;
        }
      }
    } catch (e) {
      debugPrint('[ToolOrchestrator] Error querying LLM for dynamic slot: $e');
    }

    // Dynamic contextual fallback from user instruction or prior turn
    if (slotKey == 'subject' || slotKey == 'title') {
      if (parsed.factualContent.isNotEmpty) {
        return parsed.factualContent;
      }
      final String priorUserTurn = (contextTracker != null && contextTracker!.history.isNotEmpty)
          ? (contextTracker!.history.first['user'] ?? '')
          : '';
      if (priorUserTurn.isNotEmpty) {
        final ({List<String> constraints, String factualContent, bool isDelegated, String? detectedSlot}) priorParsed =
            _parseSlotInstruction(priorUserTurn, 'subject');
        if (priorParsed.factualContent.isNotEmpty) {
          return priorParsed.factualContent.split(RegExp(r'[.!?]')).first.trim();
        }
      }
      return 'Discussion Follow-up';
    } else {
      // Body fallback:
      // If the user provided factual points, incorporate them safely:
      if (parsed.factualContent.isNotEmpty) {
        final String content = parsed.factualContent;
        final String capitalized = content.substring(0, 1).toUpperCase() + content.substring(1);
        return 'I am writing to share that $capitalized. Please let me know if you have any questions.';
      }

      // If NO factual points were supplied, synthesize a neutral professional message matching existingSubject
      if (existingSubject.isNotEmpty && existingSubject != 'No Subject') {
        final String sLower = existingSubject.toLowerCase();
        if (sLower.contains('update')) {
          return 'I hope this email finds you well. I am reaching out to provide a brief update. Please let me know if you have any questions or require any further information.';
        } else if (sLower.contains('meeting') || sLower.contains('discussion') || sLower.contains('follow')) {
          return 'I hope this email finds you well. I am following up regarding our discussion. Please let me know your thoughts when you have a moment.';
        } else {
          return 'I hope this email finds you well. I am reaching out regarding $existingSubject. Please let me know if you need anything from my end.';
        }
      }

      return 'I hope this note finds you well. I am following up on our recent communications. Please let me know if you have any questions or need anything from my end.';
    }
  }
}
