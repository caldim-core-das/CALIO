import 'observation_result.dart';
import 'operation_ledger.dart';

/// Formats and speaks accurate, truthful outcome reports based on empirical ledger state.
class TruthReporter {
  /// Transforms an operation state and metadata into an honest spoken response.
  static String reportOutcome({
    required OperationState state,
    required String actionName,
    Map<String, dynamic> arguments = const <String, dynamic>{},
    Map<String, dynamic>? result,
    ObservationResult? observation,
    String? fallbackMessage,
  }) {
    if (observation != null) {
      return reportObservation(observation, fallbackMessage: fallbackMessage);
    }
    switch (state) {
      case OperationState.verified:
        return _formatVerifiedReport(actionName, arguments, result, fallbackMessage);

      case OperationState.unverified:
      case OperationState.unknown:
        return _formatUnverifiedReport(actionName, arguments, result, fallbackMessage);

      case OperationState.partialSuccess:
        return _formatPartialSuccessReport(actionName, arguments, result, fallbackMessage);

      case OperationState.requiresUserAction:
        return _formatRequiresUserActionReport(actionName, arguments, result, fallbackMessage);

      case OperationState.failed:
        return _formatFailedReport(actionName, result?['message'] as String? ?? fallbackMessage);

      case OperationState.initialized:
      case OperationState.dispatched:
      case OperationState.verifying:
        return fallbackMessage ?? 'Working on your request...';
    }
  }

  /// Formats an ObservationResult directly into an honest, evidence-based spoken response.
  static String reportObservation(
    ObservationResult observation, {
    String? fallbackMessage,
  }) {
    if (observation.message.isNotEmpty) {
      return observation.message;
    }
    return reportOutcome(
      state: observation.toOperationState(),
      actionName: observation.toolName,
      arguments: observation.data,
      result: observation.data,
      fallbackMessage: fallbackMessage,
    );
  }

  static String _formatVerifiedReport(
    String action,
    Map<String, dynamic> args,
    Map<String, dynamic>? result,
    String? fallback,
  ) {
    if (result != null && result['message'] is String && (result['message'] as String).isNotEmpty) {
      return result['message'] as String;
    }
    switch (action.toLowerCase()) {
      case 'manage_calendar':
        final String title = args['title'] as String? ?? 'Event';
        return 'I have scheduled and verified "$title" on your calendar.';
      case 'manage_tasks_notes':
        final String title = args['title'] as String? ?? 'item';
        return 'I have saved and confirmed your reminder for "$title".';
      case 'manage_alarm':
        return 'Your alarm has been set and confirmed.';
      default:
        return fallback ?? 'Action completed and verified successfully.';
    }
  }

  static String _formatUnverifiedReport(
    String action,
    Map<String, dynamic> args,
    Map<String, dynamic>? result,
    String? fallback,
  ) {
    switch (action.toLowerCase()) {
      case 'send_message':
        final String target = args['target_name'] as String? ?? 'your contact';
        return 'I have opened the messaging app with your message to $target.';
      case 'control_active_media':
        final String cmd = args['action'] as String? ?? 'command';
        return 'Sent $cmd to active media player.';
      default:
        return fallback ?? 'Action dispatched to application.';
    }
  }

  static String _formatPartialSuccessReport(
    String action,
    Map<String, dynamic> args,
    Map<String, dynamic>? result,
    String? fallback,
  ) {
    if (result != null && result['message'] is String && (result['message'] as String).isNotEmpty) {
      return result['message'] as String;
    }
    return fallback ?? 'Step completed partially. Additional action required.';
  }

  static String _formatRequiresUserActionReport(
    String action,
    Map<String, dynamic> args,
    Map<String, dynamic>? result,
    String? fallback,
  ) {
    if (result != null && result['message'] is String && (result['message'] as String).isNotEmpty) {
      return result['message'] as String;
    }
    switch (action.toLowerCase()) {
      case 'manage_email':
        final String recipient = args['recipient'] as String? ?? 'the recipient';
        return 'I have prepared your email draft to $recipient. Please review and tap send.';
      case 'search_travel_options':
        final String dest = args['destination'] as String? ?? 'your destination';
        return 'I have opened the travel app for $dest. Please select your seats and confirm booking.';
      default:
        return fallback ?? 'I have prepared the details. Please review and tap confirm.';
    }
  }

  static String _formatFailedReport(String action, String? error) {
    if (error != null && error.isNotEmpty) {
      return error;
    }
    return 'I was unable to complete the request. Please check your settings and try again.';
  }

  /// Formats a compound task outcome report detailing partial successes and failures.
  static String reportCompoundOutcome({
    required List<Map<String, dynamic>> stepOutcomes,
  }) {
    if (stepOutcomes.isEmpty) {
      return 'No actions were executed.';
    }

    final int total = stepOutcomes.length;
    final int verifiedCount = stepOutcomes.where((s) => s['state'] == OperationState.verified.name).length;
    final int userActionCount = stepOutcomes.where((s) => s['state'] == OperationState.requiresUserAction.name).length;
    final int failedCount = stepOutcomes.where((s) => s['state'] == OperationState.failed.name).length;

    if (failedCount == 0 && userActionCount == 0 && verifiedCount == total) {
      return 'All tasks were completed and verified successfully.';
    }

    final List<String> parts = <String>[];
    for (final Map<String, dynamic> step in stepOutcomes) {
      final String desc = step['description'] as String? ?? step['action'] as String? ?? 'Step';
      final String state = step['state'] as String? ?? '';
      if (state == OperationState.verified.name) {
        parts.add('$desc was completed');
      } else if (state == OperationState.requiresUserAction.name) {
        parts.add('$desc was prepared for your review');
      } else if (state == OperationState.partialSuccess.name) {
        parts.add('$desc partially succeeded');
      } else if (state == OperationState.unknown.name || state == OperationState.unverified.name) {
        parts.add('$desc was dispatched');
      } else if (state == OperationState.failed.name) {
        final String err = step['error'] as String? ?? 'encountered an error';
        parts.add('$desc failed ($err)');
      }
    }

    return parts.join(', but ') + '.';
  }
}
