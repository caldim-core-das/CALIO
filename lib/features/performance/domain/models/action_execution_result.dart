/// Execution status for an action dispatched to the platform.
enum ActionExecutionStatus {
  success,
  failure,
  clarificationRequired,
  riskGateBlocked,
}

/// Detailed result of a platform action execution.
class ActionExecutionResult {
  final ActionExecutionStatus status;
  final String message;
  final String? speechResponse;
  final List<ActionExecutionResult> stepResults;
  final Map<String, dynamic>? platformResult;

  const ActionExecutionResult({
    required this.status,
    required this.message,
    this.speechResponse,
    this.stepResults = const <ActionExecutionResult>[],
    this.platformResult,
  });

  bool get isSuccess => status == ActionExecutionStatus.success;
  bool get isClarification =>
      status == ActionExecutionStatus.clarificationRequired;
  bool get isRiskBlocked =>
      status == ActionExecutionStatus.riskGateBlocked;
}
