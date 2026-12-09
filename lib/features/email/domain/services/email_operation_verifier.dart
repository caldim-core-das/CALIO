import '../../../verification/observation_result.dart';
import '../models/email_draft.dart';

/// Verifies email operations against actual provider responses and Android sandbox constraints.
/// Generates truthful [ObservationResult] instances with explicit evidence sources.
class EmailOperationVerifier {
  /// Verifies an [EmailOperationResult] produced by an [EmailProviderInterface] or intent fallback.
  static ObservationResult verify({
    required String operationId,
    required EmailOperationResult operationResult,
    String? expectedDraftId,
    int? expectedRevision,
  }) {
    final int now = DateTime.now().millisecondsSinceEpoch;

    // 1. Intent Fallback
    if (operationResult.requiresUserAction) {
      return ObservationResult(
        operationId: operationId,
        toolName: 'manage_email',
        status: VerificationStatus.requiresUserAction,
        evidenceSource: 'intent_dispatch',
        timestampMs: now,
        data: operationResult.toJson(),
        message: operationResult.message,
        canProceed: true,
        requiresReplanning: false,
      );
    }

    // 2. Provider API Failure
    if (!operationResult.isSuccess) {
      return ObservationResult(
        operationId: operationId,
        toolName: 'manage_email',
        status: VerificationStatus.failure,
        evidenceSource: 'provider_api_error',
        timestampMs: now,
        data: operationResult.toJson(),
        message: operationResult.message,
        canProceed: false,
        requiresReplanning: true,
        suggestedAlternative: 'retry_with_fallback',
      );
    }

    // 3. Provider API Success by Operation Type:
    switch (operationResult.operation) {
      case 'create_draft':
        final String? draftId = operationResult.providerDraftId;
        final bool hasValidId = draftId != null && draftId.isNotEmpty;
        return ObservationResult(
          operationId: operationId,
          toolName: 'manage_email',
          status: hasValidId ? VerificationStatus.success : VerificationStatus.unknown,
          evidenceSource: 'provider_api_draft_created',
          timestampMs: now,
          data: operationResult.toJson(),
          message: operationResult.message,
          canProceed: hasValidId,
          requiresReplanning: !hasValidId,
        );

      case 'update_draft':
        final String? updatedId = operationResult.providerDraftId;
        // Verify same-draft ID consistency
        final bool isSameDraft = expectedDraftId == null || expectedDraftId == updatedId;
        final bool isSuccess = isSameDraft && updatedId != null && updatedId.isNotEmpty;

        return ObservationResult(
          operationId: operationId,
          toolName: 'manage_email',
          status: isSuccess ? VerificationStatus.success : VerificationStatus.failure,
          evidenceSource: 'provider_api_draft_updated',
          timestampMs: now,
          data: operationResult.toJson(),
          message: isSuccess
              ? operationResult.message
              : 'Draft ID inconsistency detected during update: expected $expectedDraftId but got $updatedId.',
          canProceed: isSuccess,
          requiresReplanning: !isSuccess,
        );

      case 'get_draft':
        return ObservationResult(
          operationId: operationId,
          toolName: 'manage_email',
          status: VerificationStatus.success,
          evidenceSource: 'provider_api_draft_retrieved',
          timestampMs: now,
          data: operationResult.toJson(),
          message: operationResult.message,
          canProceed: true,
        );

      case 'delete_draft':
        return ObservationResult(
          operationId: operationId,
          toolName: 'manage_email',
          status: VerificationStatus.success,
          evidenceSource: 'provider_api_draft_deleted',
          timestampMs: now,
          data: operationResult.toJson(),
          message: operationResult.message,
          canProceed: true,
        );

      case 'send_draft':
        return ObservationResult(
          operationId: operationId,
          toolName: 'manage_email',
          status: VerificationStatus.success,
          evidenceSource: 'provider_api_email_sent',
          timestampMs: now,
          data: operationResult.toJson(),
          message: operationResult.message,
          canProceed: true,
        );

      default:
        return ObservationResult(
          operationId: operationId,
          toolName: 'manage_email',
          status: VerificationStatus.success,
          evidenceSource: 'provider_api_success',
          timestampMs: now,
          data: operationResult.toJson(),
          message: operationResult.message,
          canProceed: true,
        );
    }
  }
}
