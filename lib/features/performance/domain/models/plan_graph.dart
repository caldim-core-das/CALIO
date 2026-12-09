/// Execution states of an atomic task step in Jarvis.
enum PlanStepStatus {
  pending,
  inProgress,
  verified,
  unverified,
  requiresUserAction,
  failed,
  cancelled,
}

/// An atomic step in a multi-step task plan DAG.
class PlanStep {
  final String id;
  final String description;
  final String toolName;
  final Map<String, dynamic> arguments;
  final List<String> dependsOn;
  PlanStepStatus status;
  Map<String, dynamic>? result;
  String? errorMessage;
  final DateTime createdAt;
  DateTime? completedAt;

  PlanStep({
    required this.id,
    required this.description,
    required this.toolName,
    required this.arguments,
    this.dependsOn = const <String>[],
    this.status = PlanStepStatus.pending,
    this.result,
    this.errorMessage,
    DateTime? createdAt,
    this.completedAt,
  }) : createdAt = createdAt ?? DateTime.now();

  bool get isCompleted =>
      status == PlanStepStatus.verified ||
      status == PlanStepStatus.unverified ||
      status == PlanStepStatus.requiresUserAction;

  bool get isFailed => status == PlanStepStatus.failed;
  bool get isCancelled => status == PlanStepStatus.cancelled;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'description': description,
        'tool_name': toolName,
        'arguments': arguments,
        'depends_on': dependsOn,
        'status': status.name,
        'result': result,
        'error_message': errorMessage,
        'created_at': createdAt.toIso8601String(),
        'completed_at': completedAt?.toIso8601String(),
      };
}

/// Directed Acyclic Graph (DAG) representing a decomposed multi-step user goal.
class PlanGraph {
  final String planId;
  final String goal;
  final Map<String, PlanStep> _steps = <String, PlanStep>{};

  PlanGraph({
    required this.planId,
    required this.goal,
    List<PlanStep>? steps,
  }) {
    if (steps != null) {
      for (final PlanStep step in steps) {
        addStep(step);
      }
    }
  }

  /// Adds a step to the plan graph.
  void addStep(PlanStep step) {
    _steps[step.id] = step;
  }

  PlanStep? getStep(String stepId) => _steps[stepId];
  List<PlanStep> get allSteps => _steps.values.toList();

  /// Returns true if all steps in the plan have successfully completed.
  bool get isFullyCompleted =>
      _steps.isNotEmpty && _steps.values.every((PlanStep s) => s.isCompleted);

  /// Returns true if any step has failed.
  bool get hasFailure => _steps.values.any((PlanStep s) => s.isFailed);

  /// Returns all steps whose dependencies have succeeded and are ready to execute.
  List<PlanStep> getReadySteps() {
    final List<PlanStep> ready = <PlanStep>[];
    for (final PlanStep step in _steps.values) {
      if (step.status != PlanStepStatus.pending) continue;

      bool depsSatisfied = true;
      for (final String depId in step.dependsOn) {
        final PlanStep? dep = _steps[depId];
        if (dep == null || !dep.isCompleted) {
          depsSatisfied = false;
          break;
        }
      }
      if (depsSatisfied) {
        ready.add(step);
      }
    }
    return ready;
  }

  /// Updates a step's execution state and timestamp.
  void updateStepStatus(
    String stepId,
    PlanStepStatus status, {
    Map<String, dynamic>? result,
    String? errorMessage,
  }) {
    final PlanStep? step = _steps[stepId];
    if (step == null) return;
    step.status = status;
    if (result != null) step.result = result;
    if (errorMessage != null) step.errorMessage = errorMessage;
    if (step.isCompleted || step.isFailed || step.isCancelled) {
      step.completedAt = DateTime.now();
    }
  }

  /// Cancels all pending steps when a critical dependent step fails.
  void cancelPendingSteps(String reason) {
    for (final PlanStep step in _steps.values) {
      if (step.status == PlanStepStatus.pending ||
          step.status == PlanStepStatus.inProgress) {
        step.status = PlanStepStatus.cancelled;
        step.errorMessage = 'Cancelled due to prerequisite failure: $reason';
        step.completedAt = DateTime.now();
      }
    }
  }

  /// Generates a structured execution summary for spoken reporting.
  Map<String, dynamic> getSummary() {
    final int total = _steps.length;
    final int completed = _steps.values.where((s) => s.isCompleted).length;
    final int failed = _steps.values.where((s) => s.isFailed).length;
    final int cancelled = _steps.values.where((s) => s.isCancelled).length;

    return <String, dynamic>{
      'plan_id': planId,
      'goal': goal,
      'total_steps': total,
      'completed_steps': completed,
      'failed_steps': failed,
      'cancelled_steps': cancelled,
      'is_success': completed == total && total > 0,
    };
  }
}
