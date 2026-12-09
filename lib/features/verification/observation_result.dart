import 'operation_ledger.dart';

/// Classifications of empirical verification for executed actions in Jarvis.
enum VerificationStatus {
  /// Confirmed completed with direct empirical evidence from the platform or system service.
  success,

  /// Confirmed failed due to an error, missing parameter, or unfulfilled precondition.
  failure,

  /// Step succeeded partially (e.g. app launched or query completed), but the remainder
  /// requires replanning or subsequent steps.
  partialSuccess,

  /// Action was dispatched across an Android sandbox or fire-and-forget boundary,
  /// but external target state cannot be verified without restricted permissions.
  unknown,

  /// Action prepared on device (e.g. draft created, dialer opened) and is paused
  /// awaiting direct physical user interaction/confirmation.
  requiresUserAction,
}

/// A structured observation result representing the observed outcome of an executed action.
class ObservationResult {
  final String operationId;
  final String toolName;
  final VerificationStatus status;
  final String evidenceSource;
  final int timestampMs;
  final Map<String, dynamic> data;
  final String message;
  final bool canProceed;
  final bool requiresReplanning;
  final String? suggestedAlternative;

  const ObservationResult({
    required this.operationId,
    required this.toolName,
    required this.status,
    required this.evidenceSource,
    required this.timestampMs,
    this.data = const <String, dynamic>{},
    required this.message,
    this.canProceed = true,
    this.requiresReplanning = false,
    this.suggestedAlternative,
  });

  bool get isSuccess => status == VerificationStatus.success;
  bool get isFailure => status == VerificationStatus.failure;
  bool get isPartialSuccess => status == VerificationStatus.partialSuccess;
  bool get isUnknown => status == VerificationStatus.unknown;
  bool get isRequiresUserAction => status == VerificationStatus.requiresUserAction;
  bool get isVerified => status == VerificationStatus.success;

  /// Maps this observation's verification status to an OperationLedger state.
  OperationState toOperationState() {
    switch (status) {
      case VerificationStatus.success:
        return OperationState.verified;
      case VerificationStatus.failure:
        return OperationState.failed;
      case VerificationStatus.partialSuccess:
        return OperationState.partialSuccess;
      case VerificationStatus.unknown:
        return OperationState.unknown;
      case VerificationStatus.requiresUserAction:
        return OperationState.requiresUserAction;
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'operation_id': operationId,
        'tool_name': toolName,
        'status': status.name,
        'evidence_source': evidenceSource,
        'timestamp_ms': timestampMs,
        'data': data,
        'message': message,
        'can_proceed': canProceed,
        'requires_replanning': requiresReplanning,
        if (suggestedAlternative != null)
          'suggested_alternative': suggestedAlternative,
      };

  factory ObservationResult.fromJson(Map<String, dynamic> json) {
    return ObservationResult(
      operationId: json['operation_id'] as String? ?? '',
      toolName: json['tool_name'] as String? ?? '',
      status: VerificationStatus.values.firstWhere(
        (VerificationStatus v) => v.name == json['status'],
        orElse: () => VerificationStatus.unknown,
      ),
      evidenceSource: json['evidence_source'] as String? ?? 'unknown',
      timestampMs: json['timestamp_ms'] as int? ??
          DateTime.now().millisecondsSinceEpoch,
      data: (json['data'] as Map<String, dynamic>?) ?? <String, dynamic>{},
      message: json['message'] as String? ?? '',
      canProceed: json['can_proceed'] as bool? ?? true,
      requiresReplanning: json['requires_replanning'] as bool? ?? false,
      suggestedAlternative: json['suggested_alternative'] as String?,
    );
  }

  ObservationResult copyWith({
    String? operationId,
    String? toolName,
    VerificationStatus? status,
    String? evidenceSource,
    int? timestampMs,
    Map<String, dynamic>? data,
    String? message,
    bool? canProceed,
    bool? requiresReplanning,
    String? suggestedAlternative,
  }) {
    return ObservationResult(
      operationId: operationId ?? this.operationId,
      toolName: toolName ?? this.toolName,
      status: status ?? this.status,
      evidenceSource: evidenceSource ?? this.evidenceSource,
      timestampMs: timestampMs ?? this.timestampMs,
      data: data ?? this.data,
      message: message ?? this.message,
      canProceed: canProceed ?? this.canProceed,
      requiresReplanning: requiresReplanning ?? this.requiresReplanning,
      suggestedAlternative:
          suggestedAlternative ?? this.suggestedAlternative,
    );
  }
}
