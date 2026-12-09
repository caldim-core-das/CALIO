/// Action types executable on the mobile device platform.
enum PerformanceActionType {
  openApp,
  callContact,
  sendMessage,
  playMedia,
  controlDevice,
  setAlarm,
  showAlarms,
  clarify,
  compositeSequence,
  respondConversation,
  toolExecution,
  riskGateBlock,
  sleep,
}

/// Represents an executable platform action or sequential composite plan.
class PerformanceAction {
  final PerformanceActionType actionType;
  final bool isSequential;
  final List<PerformanceAction> steps;
  final Map<String, dynamic> parameters;
  final String? initialProgressMessage;
  final String? postExecutionSuccessMessage;
  final String? postExecutionFailureMessage;

  const PerformanceAction({
    required this.actionType,
    this.isSequential = false,
    this.steps = const <PerformanceAction>[],
    this.parameters = const <String, dynamic>{},
    this.initialProgressMessage,
    this.postExecutionSuccessMessage,
    this.postExecutionFailureMessage,
  });
}
