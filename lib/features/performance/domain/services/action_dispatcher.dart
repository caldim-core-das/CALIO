import '../../data/services/platform_action_service.dart';
import '../models/action_execution_result.dart';
import '../models/performance_action.dart';
import '../models/plan_graph.dart';
import '../models/spoken_meaning.dart';
import 'conversation_context_tracker.dart';

/// Plans and dispatches device actions based on understood [SpokenMeaning].
class ActionDispatcher {
  final PlatformActionService platformActionService;
  final ConversationContextTracker? contextTracker;

  ActionDispatcher({
    PlatformActionService? platformActionService,
    this.contextTracker,
  }) : platformActionService =
            platformActionService ?? MethodChannelPlatformActionService();

  static String _capitalize(String s) {
    final String lower = s.toLowerCase();
    if (lower == 'youtube') return 'YouTube';
    if (lower == 'redbus') return 'redBus';
    if (lower == 'whatsapp') return 'WhatsApp';
    if (lower == 'gmail') return 'Gmail';
    if (s.isEmpty) return s;
    return s[0].toUpperCase() + s.substring(1);
  }

  PerformanceAction planAction(SpokenMeaning meaning) {
    // 1. Unsafe action blocked by risk gate
    if (meaning.intent == IntentType.unsafeAction) {
      final String explanation = meaning.getSlot('explanation') ??
          'I cannot perform this action for safety and security.';
      return PerformanceAction(
        actionType: PerformanceActionType.riskGateBlock,
        parameters: <String, dynamic>{'message': explanation},
      );
    }

    // 1b. Explicit sleep command
    if (meaning.intent == IntentType.sleep) {
      final String response = meaning.getSlot('response') ??
          "I'm going to sleep now. Say Jarvis whenever you need me.";
      return PerformanceAction(
        actionType: PerformanceActionType.sleep,
        parameters: <String, dynamic>{'response': response},
      );
    }

    // 2. Direct conversational response or knowledge explanation
    if (meaning.intent == IntentType.knowledgeQuestion ||
        meaning.intent == IntentType.normalConversation) {
      final String response = meaning.getSlot('response') ?? '';
      final String? topic = meaning.getSlot('topic');
      return PerformanceAction(
        actionType: PerformanceActionType.respondConversation,
        parameters: <String, dynamic>{
          'response': response,
          if (topic != null) 'topic': topic,
        },
      );
    }

    // 2b. Dynamic Tool Orchestration result
    if (meaning.intent == IntentType.toolOrchestration) {
      final String response = meaning.getSlot('response') ?? '';
      return PerformanceAction(
        actionType: PerformanceActionType.toolExecution,
        parameters: <String, dynamic>{
          'speechResponse': response,
          'message': response,
        },
      );
    }

    // 3. Ambiguous command requiring clarification
    if (meaning.isAmbiguous || meaning.intent == IntentType.clarification) {
      final String prompt = meaning.clarificationPrompt ??
          'Could you clarify what you would like me to do?';
      return PerformanceAction(
        actionType: PerformanceActionType.clarify,
        parameters: <String, dynamic>{'prompt': prompt},
      );
    }

    // 4. Composite "open <app> and play <query>"
    if (meaning.intent == IntentType.mediaPlay &&
        meaning.getSlot('app_name') != null &&
        meaning.getSlot('media_query') != null) {
      final String appName = meaning.getSlot('app_name')!;
      final String query = meaning.getSlot('media_query')!;
      final String capApp = _capitalize(appName);

      final PerformanceAction step1 = PerformanceAction(
        actionType: PerformanceActionType.openApp,
        parameters: <String, dynamic>{'appName': appName},
        initialProgressMessage: "Sure, I'll open $capApp first.",
        postExecutionSuccessMessage: "$capApp is open. Now I'll look for $query.",
        postExecutionFailureMessage: "I couldn't open $capApp.",
      );

      final PerformanceAction step2 = PerformanceAction(
        actionType: PerformanceActionType.playMedia,
        parameters: <String, dynamic>{
          'mediaQuery': query,
          'app': appName,
        },
        initialProgressMessage: "Looking for $query on $capApp.",
        postExecutionSuccessMessage: "Opened search results for $query on $capApp. Please tap the video you would like to play.",
        postExecutionFailureMessage: "Failed to play $query on $capApp.",
      );

      return PerformanceAction(
        actionType: PerformanceActionType.compositeSequence,
        isSequential: true,
        steps: <PerformanceAction>[step1, step2],
        parameters: <String, dynamic>{
          'appName': appName,
          'mediaQuery': query,
        },
        initialProgressMessage: "Sure, I'll open $capApp first.",
        postExecutionSuccessMessage: "Opened search results for $query on $capApp. Please tap the video you would like to play.",
      );
    }

    // 5. Open App
    if (meaning.intent == IntentType.appOpen) {
      final String appName = meaning.getSlot('app_name') ?? '';
      final String capApp = _capitalize(appName);
      final String successMsg = appName.toLowerCase() == 'youtube'
          ? 'YouTube is open. What would you like to watch?'
          : '$capApp is open. What would you like to do?';

      final PerformanceAction single = PerformanceAction(
        actionType: PerformanceActionType.openApp,
        parameters: <String, dynamic>{'appName': appName},
        initialProgressMessage: 'Sure, opening $capApp.',
        postExecutionSuccessMessage: successMsg,
        postExecutionFailureMessage: "I couldn't open $capApp. Please check if the app is installed.",
      );
      return PerformanceAction(
        actionType: PerformanceActionType.openApp,
        steps: <PerformanceAction>[single],
        parameters: <String, dynamic>{'appName': appName},
        initialProgressMessage: 'Sure, opening $capApp.',
        postExecutionSuccessMessage: successMsg,
        postExecutionFailureMessage: "I couldn't open $capApp. Please check if the app is installed.",
      );
    }

    // 6. Communication: Call
    if (meaning.intent == IntentType.communicationCall) {
      final String target = meaning.getSlot('target_name') ?? '';
      final String capTarget = _capitalize(target);
      final PerformanceAction single = PerformanceAction(
        actionType: PerformanceActionType.callContact,
        parameters: <String, dynamic>{'targetName': target},
        initialProgressMessage: 'Calling $capTarget.',
        postExecutionSuccessMessage: 'Opened dialer for $target.',
        postExecutionFailureMessage: 'Failed to place call to $target.',
      );
      return PerformanceAction(
        actionType: PerformanceActionType.callContact,
        steps: <PerformanceAction>[single],
        parameters: <String, dynamic>{'targetName': target},
        initialProgressMessage: 'Calling $capTarget.',
        postExecutionSuccessMessage: 'Opened dialer for $target.',
        postExecutionFailureMessage: 'Failed to place call to $target.',
      );
    }

    // 7. Communication: Message
    if (meaning.intent == IntentType.communicationMessage) {
      final String target = meaning.getSlot('target_name') ?? '';
      final String msg = meaning.getSlot('message_body') ?? '';
      final String? app = meaning.getSlot('app_name');
      final String capTarget = _capitalize(target);
      final PerformanceAction single = PerformanceAction(
        actionType: PerformanceActionType.sendMessage,
        parameters: <String, dynamic>{
          'targetName': target,
          'message': msg,
          'app': app,
        },
        initialProgressMessage: 'Sending message to $capTarget.',
        postExecutionSuccessMessage: 'Sent message to $target.',
        postExecutionFailureMessage: 'Failed to send message to $target.',
      );
      return PerformanceAction(
        actionType: PerformanceActionType.sendMessage,
        steps: <PerformanceAction>[single],
        parameters: <String, dynamic>{
          'targetName': target,
          'message': msg,
          'app': app,
        },
        initialProgressMessage: 'Sending message to $capTarget.',
        postExecutionSuccessMessage: 'Sent message to $target.',
        postExecutionFailureMessage: 'Failed to send message to $target.',
      );
    }

    // 8. Alarm Set (Requires explicit confirmation with exact requested time)
    if (meaning.intent == IntentType.alarmSet) {
      if (contextTracker?.hasActiveTask == true) {
        contextTracker?.cancelActiveTask(reason: 'alarm_switched');
      }
      final int hour = int.tryParse(meaning.getSlot('hour') ?? '0') ?? 0;
      final int minutes = int.tryParse(meaning.getSlot('minutes') ?? '0') ?? 0;
      final String period = hour >= 12 ? 'PM' : 'AM';
      final int displayHour = (hour == 0 || hour == 12) ? 12 : (hour % 12);
      final String displayMinutes = minutes.toString().padLeft(2, '0');
      final String formatted = meaning.getSlot('formatted_time') ?? '$displayHour:$displayMinutes $period';
      final String prompt = 'Would you like me to set an alarm for $formatted today?';

      contextTracker?.setPendingConfirmation(
        actionName: 'manage_alarm',
        arguments: <String, dynamic>{
          'action': 'set',
          'hour': hour,
          'minutes': minutes,
          'formattedTime': formatted,
        },
        confirmationPrompt: prompt,
      );

      return PerformanceAction(
        actionType: PerformanceActionType.respondConversation,
        parameters: <String, dynamic>{
          'response': prompt,
          'speechResponse': prompt,
          'message': prompt,
        },
        initialProgressMessage: null,
        postExecutionSuccessMessage: prompt,
      );
    }

    // 9. Device Control
    if (meaning.intent == IntentType.deviceControl) {
      final String target = meaning.getSlot('setting_target') ?? '';
      final String? state = meaning.getSlot('setting_state');
      final String? value = meaning.getSlot('setting_value');
      final String progressMsg = (target == 'flashlight')
          ? (state == 'true' ? 'Turning on flashlight.' : 'Turning off flashlight.')
          : 'Opening $target settings.';
      final String successMsg = (target == 'flashlight')
          ? (state == 'true' ? 'Flashlight turned on.' : 'Flashlight turned off.')
          : 'Opened $target settings.';
      final PerformanceAction single = PerformanceAction(
        actionType: PerformanceActionType.controlDevice,
        parameters: <String, dynamic>{
          'settingName': target,
          if (state != null) 'settingState': state,
          if (value != null) 'settingValue': value,
        },
        initialProgressMessage: progressMsg,
        postExecutionSuccessMessage: successMsg,
        postExecutionFailureMessage: 'Failed to control $target.',
      );
      return PerformanceAction(
        actionType: PerformanceActionType.controlDevice,
        steps: <PerformanceAction>[single],
        parameters: <String, dynamic>{
          'settingName': target,
          if (state != null) 'settingState': state,
          if (value != null) 'settingValue': value,
        },
        initialProgressMessage: progressMsg,
        postExecutionSuccessMessage: successMsg,
        postExecutionFailureMessage: 'Failed to control $target.',
      );
    }

    return const PerformanceAction(actionType: PerformanceActionType.clarify);
  }

  Future<ActionExecutionResult> execute(
    PerformanceAction action, {
    void Function(String progressMessage)? onProgress,
  }) async {
    // Clarify
    if (action.actionType == PerformanceActionType.clarify) {
      final String prompt =
          action.parameters['prompt'] as String? ?? 'Could you clarify?';
      return ActionExecutionResult(
        status: ActionExecutionStatus.clarificationRequired,
        message: prompt,
        speechResponse: prompt,
      );
    }

    // Risk Gate Blocked
    if (action.actionType == PerformanceActionType.riskGateBlock) {
      final String explanation = action.parameters['message'] as String? ??
          'I cannot perform this action for safety and security.';
      return ActionExecutionResult(
        status: ActionExecutionStatus.riskGateBlocked,
        message: explanation,
        speechResponse: explanation,
      );
    }

    // Sleep Command
    if (action.actionType == PerformanceActionType.sleep) {
      final String response = action.parameters['response'] as String? ??
          "I'm going to sleep now. Say Jarvis whenever you need me.";
      contextTracker?.endSession();
      contextTracker?.clearActiveTask();
      contextTracker?.clearPendingConfirmation();
      return ActionExecutionResult(
        status: ActionExecutionStatus.success,
        message: response,
        speechResponse: response,
        platformResult: const <String, dynamic>{'isSleep': true},
      );
    }

    // Conversational Response / Knowledge
    if (action.actionType == PerformanceActionType.respondConversation) {
      final String answer =
          action.parameters['response'] as String? ?? '';
      final String? topic = action.parameters['topic'] as String?;
      if (topic != null) {
        contextTracker?.recordKnowledgeTopic(topic);
      }
      return ActionExecutionResult(
        status: ActionExecutionStatus.success,
        message: answer,
        speechResponse: answer,
      );
    }

    // Dynamic Tool Execution
    if (action.actionType == PerformanceActionType.toolExecution) {
      final String speech = action.parameters['speechResponse'] as String? ??
          action.parameters['message'] as String? ??
          'I have executed the requested action.';
      return ActionExecutionResult(
        status: ActionExecutionStatus.success,
        message: speech,
        speechResponse: speech,
        platformResult: action.parameters,
      );
    }


    // Composite multi-step execution
    if (action.actionType == PerformanceActionType.compositeSequence) {
      if (action.initialProgressMessage != null && onProgress != null) {
        onProgress(action.initialProgressMessage!);
      }

      final List<ActionExecutionResult> stepResults = <ActionExecutionResult>[];
      for (int i = 0; i < action.steps.length; i++) {
        final PerformanceAction step = action.steps[i];
        if (i > 0 && step.initialProgressMessage != null && onProgress != null) {
          onProgress(step.initialProgressMessage!);
        }

        final ActionExecutionResult res = await execute(step);
        stepResults.add(res);

        // Safeguard: If an action fails, DO NOT continue dependent actions blindly!
        if (!res.isSuccess) {
          final String failMsg =
              step.postExecutionFailureMessage ?? res.message;
          return ActionExecutionResult(
            status: ActionExecutionStatus.failure,
            message: failMsg,
            speechResponse: failMsg,
            stepResults: stepResults,
          );
        }

        // Action succeeded: announce intermediate milestone if defined
        if (step.postExecutionSuccessMessage != null && onProgress != null) {
          onProgress(step.postExecutionSuccessMessage!);
        }
      }

      final String finalMsg =
          action.postExecutionSuccessMessage ?? 'Completed composite action';
      return ActionExecutionResult(
        status: ActionExecutionStatus.success,
        message: finalMsg,
        speechResponse: finalMsg,
        stepResults: stepResults,
      );
    }

    // Single Actions:
    // Initial progress update before starting execution
    if (action.initialProgressMessage != null && onProgress != null) {
      onProgress(action.initialProgressMessage!);
    }

    if (action.actionType == PerformanceActionType.openApp) {
      final String appName = action.parameters['appName'] as String? ?? '';
      final Map<String, dynamic> res =
          await platformActionService.openApp(appName: appName);
      final bool success = res['success'] == true;
      if (success) {
        contextTracker?.recordActiveApp(appName);
      }
      final String fallbackMsg =
          success ? 'Opened $appName' : 'Failed to open $appName';
      final String speech = success
          ? (action.postExecutionSuccessMessage ?? fallbackMsg)
          : (action.postExecutionFailureMessage ?? fallbackMsg);
      return ActionExecutionResult(
        status: success
            ? ActionExecutionStatus.success
            : ActionExecutionStatus.failure,
        message: res['message'] as String? ?? fallbackMsg,
        speechResponse: speech,
      );
    }

    if (action.actionType == PerformanceActionType.playMedia) {
      final String query = action.parameters['mediaQuery'] as String? ?? '';
      final String? app = action.parameters['app'] as String?;
      final Map<String, dynamic> res = await platformActionService.playMedia(
        mediaQuery: query,
        app: app,
      );
      final bool success = res['success'] == true;
      final bool isSearch = res['isSearchResults'] == true ||
          (res['message'] as String? ?? '').toLowerCase().contains('search results');
      final String fallbackMsg = isSearch
          ? (res['message'] as String? ?? 'Opened search results for "$query".')
          : (success ? 'Playing "$query"' : 'Failed to play "$query"');
      final String speech = success
          ? (isSearch ? fallbackMsg : (action.postExecutionSuccessMessage ?? fallbackMsg))
          : (action.postExecutionFailureMessage ?? fallbackMsg);
      return ActionExecutionResult(
        status: success
            ? ActionExecutionStatus.success
            : ActionExecutionStatus.failure,
        message: res['message'] as String? ?? fallbackMsg,
        speechResponse: speech,
        platformResult: res,
      );
    }

    if (action.actionType == PerformanceActionType.callContact) {
      final String target = action.parameters['targetName'] as String? ?? '';
      final Map<String, dynamic> res =
          await platformActionService.callContact(targetName: target);
      final bool success = res['success'] == true;
      final String fallbackMsg =
          success ? 'Opened dialer for $target' : 'Failed to call $target';
      final String speech = success
          ? (action.postExecutionSuccessMessage ?? fallbackMsg)
          : (action.postExecutionFailureMessage ?? fallbackMsg);
      return ActionExecutionResult(
        status: success
            ? ActionExecutionStatus.success
            : ActionExecutionStatus.failure,
        message: res['message'] as String? ?? fallbackMsg,
        speechResponse: speech,
      );
    }

    if (action.actionType == PerformanceActionType.sendMessage) {
      final String target = action.parameters['targetName'] as String? ?? '';
      final String msg = action.parameters['message'] as String? ?? '';
      final String? app = action.parameters['app'] as String?;
      final Map<String, dynamic> res = await platformActionService.sendMessage(
        targetName: target,
        message: msg,
        app: app,
      );
      final bool success = res['success'] == true;
      final bool requiresUserAction = res['requiresUserAction'] == true;
      final String fallbackMsg = success
          ? (requiresUserAction
              ? 'Prepared message for $target. Please review and tap Send.'
              : 'Sent message to $target')
          : (res['message'] as String? ?? 'Failed to prepare message to $target');
      final String speech = success
          ? (res['message'] as String? ?? action.postExecutionSuccessMessage ?? fallbackMsg)
          : (res['message'] as String? ?? action.postExecutionFailureMessage ?? fallbackMsg);
      return ActionExecutionResult(
        status: !success
            ? ActionExecutionStatus.failure
            : (requiresUserAction
                ? ActionExecutionStatus.clarificationRequired
                : ActionExecutionStatus.success),
        message: res['message'] as String? ?? fallbackMsg,
        speechResponse: speech,
      );
    }

    if (action.actionType == PerformanceActionType.setAlarm) {
      contextTracker?.clearActiveTask();
      contextTracker?.clearPendingConfirmation();
      final int hour = action.parameters['hour'] as int? ?? 0;
      final int minutes = action.parameters['minutes'] as int? ?? 0;
      final String formattedTime =
          action.parameters['formattedTime'] as String? ?? '';
      final Map<String, dynamic> res = await platformActionService.setAlarm(
        hour: hour,
        minutes: minutes,
      );
      final bool success = res['success'] == true;
      final String speech = success
          ? (res['message'] as String? ?? 'Your alarm has been set for $formattedTime.')
          : (res['message'] as String? ?? 'Failed to set alarm for $formattedTime.');
      return ActionExecutionResult(
        status: success
            ? ActionExecutionStatus.success
            : ActionExecutionStatus.failure,
        message: res['message'] as String? ?? speech,
        speechResponse: speech,
      );
    }

    if (action.actionType == PerformanceActionType.controlDevice) {
      final String setting =
          action.parameters['settingName'] as String? ?? '';
      final String? state = action.parameters['settingState'] as String?;
      Map<String, dynamic> res;
      if (setting == 'flashlight') {
        res = await platformActionService.toggleFlashlight(state: state == 'true');
      } else if (setting == 'status') {
        res = await platformActionService.getDeviceStatus();
      } else {
        res = await platformActionService.controlDevice(settingName: setting);
      }
      final bool success = res['success'] == true;
      final String fallbackMsg = (setting == 'flashlight')
          ? (state == 'true' ? 'Flashlight turned on.' : 'Flashlight turned off.')
          : (success ? 'Opened $setting settings' : 'Failed to open $setting settings');
      final String speech = success
          ? (action.postExecutionSuccessMessage ?? fallbackMsg)
          : (action.postExecutionFailureMessage ?? fallbackMsg);
      return ActionExecutionResult(
        status: success
            ? ActionExecutionStatus.success
            : ActionExecutionStatus.failure,
        message: res['message'] as String? ?? fallbackMsg,
        speechResponse: speech,
      );
    }

    return const ActionExecutionResult(
      status: ActionExecutionStatus.failure,
      message: 'Unknown action type',
    );
  }

  /// Transforms a planned [PerformanceAction] into an executable [PlanGraph] DAG.
  PlanGraph createPlanFromAction(PerformanceAction action, {String? goal}) {
    final String planId = 'plan_${DateTime.now().millisecondsSinceEpoch}';
    final PlanGraph plan = PlanGraph(
      planId: planId,
      goal: goal ?? 'Execute user intent',
    );

    if (action.actionType == PerformanceActionType.compositeSequence && action.steps.isNotEmpty) {
      for (int i = 0; i < action.steps.length; i++) {
        final PerformanceAction step = action.steps[i];
        final String stepId = 'step_$i';
        final List<String> deps = i > 0 ? <String>['step_${i - 1}'] : <String>[];
        final String? initialMsg = i == 0
            ? (action.initialProgressMessage ?? step.initialProgressMessage)
            : null;
        final PlanStep planStep = PlanStep(
          id: stepId,
          description: initialMsg ?? step.initialProgressMessage ?? 'Execute step ${i + 1}',
          toolName: step.actionType.name,
          arguments: <String, dynamic>{
            ...step.parameters,
            if (initialMsg != null)
              '__initialProgressMessage': initialMsg,
            if (step.postExecutionSuccessMessage != null)
              '__postExecutionSuccessMessage': step.postExecutionSuccessMessage,
            if (step.postExecutionFailureMessage != null)
              '__postExecutionFailureMessage': step.postExecutionFailureMessage,
          },
          dependsOn: deps,
        );
        plan.addStep(planStep);
      }
    } else {
      final PlanStep singleStep = PlanStep(
        id: 'step_0',
        description: action.initialProgressMessage ?? 'Execute ${action.actionType.name}',
        toolName: action.actionType.name,
        arguments: <String, dynamic>{
          ...action.parameters,
          if (action.initialProgressMessage != null)
            '__initialProgressMessage': action.initialProgressMessage,
          if (action.postExecutionSuccessMessage != null)
            '__postExecutionSuccessMessage': action.postExecutionSuccessMessage,
          if (action.postExecutionFailureMessage != null)
            '__postExecutionFailureMessage': action.postExecutionFailureMessage,
        },
        dependsOn: const <String>[],
      );
      plan.addStep(singleStep);
    }
    return plan;
  }

  /// Executes a multi-step task plan DAG with dependency tracking, halting on failure,
  /// and intermediate spoken progress updates.
  Future<ActionExecutionResult> executePlanGraph(
    PlanGraph plan, {
    void Function(String progressMessage)? onProgress,
  }) async {
    final List<ActionExecutionResult> stepResults = <ActionExecutionResult>[];

    // Find and execute steps in dependency order
    while (!plan.isFullyCompleted && !plan.hasFailure) {
      final List<PlanStep> readySteps = plan.getReadySteps();
      if (readySteps.isEmpty) {
        break;
      }

      for (final PlanStep step in readySteps) {
        step.status = PlanStepStatus.inProgress;
        final PerformanceAction action = _planStepToAction(step);

        print('[PlanGraph] Executing step: id=${step.id}, toolName=${step.toolName}, params=${action.parameters}');
        if (action.initialProgressMessage != null && onProgress != null) {
          onProgress(action.initialProgressMessage!);
        }

        final ActionExecutionResult res = await execute(action);
        print('[PlanGraph] Step result: id=${step.id}, status=${res.status}, message=${res.message}');
        stepResults.add(res);

        if (res.isSuccess ||
            res.status == ActionExecutionStatus.riskGateBlocked ||
            res.status == ActionExecutionStatus.clarificationRequired) {
          plan.updateStepStatus(
            step.id,
            res.isSuccess ? PlanStepStatus.verified : PlanStepStatus.cancelled,
            result: res.platformResult ?? <String, dynamic>{'message': res.message},
          );
          if (res.isSuccess && action.postExecutionSuccessMessage != null && onProgress != null) {
            onProgress(action.postExecutionSuccessMessage!);
          }
        } else {
          plan.updateStepStatus(
            step.id,
            PlanStepStatus.failed,
            errorMessage: res.message,
          );
          plan.cancelPendingSteps(res.message);
          if (plan.allSteps.length == 1) {
            return res;
          }
          final String failMsg = action.postExecutionFailureMessage ?? res.message;
          return ActionExecutionResult(
            status: ActionExecutionStatus.failure,
            message: failMsg,
            speechResponse: failMsg,
            stepResults: stepResults,
          );
        }
      }
    }

    if (stepResults.length == 1) {
      return stepResults.first;
    }

    final bool success = plan.isFullyCompleted;
    final String speech = stepResults.isNotEmpty
        ? (stepResults.last.speechResponse ?? stepResults.last.message)
        : (success ? 'Plan completed.' : 'Plan incomplete.');

    return ActionExecutionResult(
      status: success ? ActionExecutionStatus.success : ActionExecutionStatus.failure,
      message: speech,
      speechResponse: speech,
      stepResults: stepResults,
    );
  }

  PerformanceAction _planStepToAction(PlanStep step) {
    final String? initialMsg = step.arguments['__initialProgressMessage'] as String?;
    final String? successMsg = step.arguments['__postExecutionSuccessMessage'] as String?;
    final String? failureMsg = step.arguments['__postExecutionFailureMessage'] as String?;
    for (final PerformanceActionType type in PerformanceActionType.values) {
      if (type.name == step.toolName) {
        return PerformanceAction(
          actionType: type,
          parameters: step.arguments,
          initialProgressMessage: initialMsg,
          postExecutionSuccessMessage: successMsg,
          postExecutionFailureMessage: failureMsg,
        );
      }
    }
    return PerformanceAction(
      actionType: PerformanceActionType.toolExecution,
      parameters: step.arguments,
      initialProgressMessage: initialMsg,
      postExecutionSuccessMessage: successMsg,
      postExecutionFailureMessage: failureMsg,
    );
  }
}
