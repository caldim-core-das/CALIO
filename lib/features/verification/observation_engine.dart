import 'observation_result.dart';

/// The Jarvis Observation Engine: evaluates raw tool execution outputs against
/// real Android sandbox limitations and returns empirically verified ObservationResults.
class ObservationEngine {
  /// Evaluates an executed action and arguments, producing a structured ObservationResult
  /// with explicit evidence source, truthful status, and replanning directives.
  static ObservationResult evaluate({
    required String operationId,
    required String toolName,
    required Map<String, dynamic> toolArguments,
    required Map<String, dynamic> rawResult,
  }) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final String cleanTool = toolName.trim().toLowerCase();
    final bool isSuccess =
        rawResult['success'] == true || rawResult['status'] == 'success';

    // 1. Explicit error / failure handling across any tool
    if (!isSuccess) {
      final String errMsg = rawResult['message'] as String? ??
          'Execution of $toolName encountered an error.';
      return ObservationResult(
        operationId: operationId,
        toolName: toolName,
        status: VerificationStatus.failure,
        evidenceSource: 'platform_return_value',
        timestampMs: now,
        data: rawResult,
        message: errMsg,
        canProceed: false,
        requiresReplanning: true,
        suggestedAlternative: _suggestAlternative(cleanTool, rawResult),
      );
    }

    // 2. Tool-specific evidence source and observation classification:

    // 2a. Communication: Email (manage_email)
    if (cleanTool == 'manage_email') {
      final String action =
          (toolArguments['action'] as String? ?? rawResult['action'] as String? ?? 'compose').toLowerCase();
      final bool isApiManaged = rawResult['is_api_managed'] == true ||
          rawResult['provider'] == 'gmail' ||
          rawResult['provider'] == 'outlook';

      if (isApiManaged) {
        if (action == 'send') {
          return ObservationResult(
            operationId: operationId,
            toolName: toolName,
            status: VerificationStatus.success,
            evidenceSource: 'provider_api_email_sent',
            timestampMs: now,
            data: rawResult,
            message: rawResult['message'] as String? ?? 'Sent email successfully.',
            canProceed: true,
          );
        } else if (action == 'update') {
          return ObservationResult(
            operationId: operationId,
            toolName: toolName,
            status: VerificationStatus.success,
            evidenceSource: 'provider_api_draft_updated',
            timestampMs: now,
            data: rawResult,
            message: rawResult['message'] as String? ?? 'Updated email draft successfully.',
            canProceed: true,
          );
        } else if (action == 'delete') {
          return ObservationResult(
            operationId: operationId,
            toolName: toolName,
            status: VerificationStatus.success,
            evidenceSource: 'provider_api_draft_deleted',
            timestampMs: now,
            data: rawResult,
            message: rawResult['message'] as String? ?? 'Deleted email draft successfully.',
            canProceed: true,
          );
        } else if (action == 'read_draft') {
          return ObservationResult(
            operationId: operationId,
            toolName: toolName,
            status: VerificationStatus.success,
            evidenceSource: 'provider_api_draft_retrieved',
            timestampMs: now,
            data: rawResult,
            message: rawResult['message'] as String? ?? 'Draft reviewed successfully.',
            canProceed: true,
          );
        } else {
          return ObservationResult(
            operationId: operationId,
            toolName: toolName,
            status: VerificationStatus.success,
            evidenceSource: 'provider_api_draft_created',
            timestampMs: now,
            data: rawResult,
            message: rawResult['message'] as String? ?? 'Created email draft successfully.',
            canProceed: true,
          );
        }
      } else {
        // ACTION_SENDTO launches Gmail/email app with prefilled fields.
        // It requires the physical user to review and tap send.
        // Jarvis NEVER claims the email was sent.
        if (action == 'read_draft') {
          return ObservationResult(
            operationId: operationId,
            toolName: toolName,
            status: VerificationStatus.success,
            evidenceSource: 'platform_return_value',
            timestampMs: now,
            data: rawResult,
            message: rawResult['message'] as String? ??
                'Draft reviewed successfully.',
          );
        } else {
          final String recipient = (toolArguments['recipient'] as String? ??
                  rawResult['recipient'] as String? ??
                  'the recipient')
              .trim();
          final String msg = rawResult['message'] as String? ??
              'I have prepared your email draft to $recipient. Please review and tap send.';
          return ObservationResult(
            operationId: operationId,
            toolName: toolName,
            status: VerificationStatus.requiresUserAction,
            evidenceSource: 'intent_dispatch',
            timestampMs: now,
            data: rawResult,
            message: msg,
            canProceed: true,
            requiresReplanning: false,
          );
        }
      }
    }

    // 2b. Communication: Phone Call (place_phone_call)
    if (cleanTool == 'place_phone_call') {
      final String target = (toolArguments['target_name'] as String? ??
              rawResult['target_name'] as String? ??
              'the contact')
          .trim();
      final String msg = rawResult['message'] as String? ??
          'Opened phone dialer for $target. Please tap call to connect.';
      return ObservationResult(
        operationId: operationId,
        toolName: toolName,
        status: VerificationStatus.requiresUserAction,
        evidenceSource: 'intent_dispatch',
        timestampMs: now,
        data: rawResult,
        message: msg,
        canProceed: true,
        requiresReplanning: false,
      );
    }

    // 2c. Communication: Messaging (send_message)
    if (cleanTool == 'send_message') {
      final String target = (toolArguments['target_name'] as String? ??
              rawResult['target_name'] as String? ??
              'your contact')
          .trim();
      final String app = (toolArguments['app'] as String? ?? 'messaging app');
      final String msg = rawResult['message'] as String? ??
          'Opened $app with your message to $target. Please review and tap send.';
      return ObservationResult(
        operationId: operationId,
        toolName: toolName,
        status: VerificationStatus.requiresUserAction,
        evidenceSource: 'intent_dispatch',
        timestampMs: now,
        data: rawResult,
        message: msg,
        canProceed: true,
        requiresReplanning: false,
      );
    }

    // 2d. Contact Search (search_contacts)
    if (cleanTool == 'search_contacts') {
      final dynamic contacts = rawResult['contacts'];
      final bool hasContacts =
          contacts is List && contacts.isNotEmpty;
      if (hasContacts) {
        final Map<String, dynamic> first =
            contacts.first as Map<String, dynamic>;
        final String name = first['name'] as String? ?? 'contact';
        return ObservationResult(
          operationId: operationId,
          toolName: toolName,
          status: VerificationStatus.success,
          evidenceSource: 'platform_return_value',
          timestampMs: now,
          data: rawResult,
          message: rawResult['message'] as String? ?? 'Found contact $name.',
          canProceed: true,
          requiresReplanning: false,
        );
      } else {
        // Query executed successfully but zero contacts matched
        final String query = (toolArguments['name'] as String? ??
                toolArguments['name_query'] as String? ??
                'query')
            .trim();
        return ObservationResult(
          operationId: operationId,
          toolName: toolName,
          status: VerificationStatus.failure,
          evidenceSource: 'platform_return_value',
          timestampMs: now,
          data: rawResult,
          message: 'No contact found matching "$query".',
          canProceed: false,
          requiresReplanning: true,
          suggestedAlternative:
              'Ask the user for the phone number or try an alternative name query.',
        );
      }
    }

    // 2e. Media Playback (play_media)
    if (cleanTool == 'play_media') {
      final String query = (toolArguments['media_query'] as String? ??
              toolArguments['query'] as String? ??
              rawResult['query'] as String? ??
              'media')
          .trim();
      final String baseMsg = rawResult['message'] as String? ?? 'Opened media player for "$query"';
      final String cleanBase = baseMsg.endsWith('.') ? baseMsg.substring(0, baseMsg.length - 1) : baseMsg;
      final String msg = cleanBase.contains('cannot be directly observed')
          ? cleanBase
          : '$cleanBase. Playback state in third-party application cannot be directly observed without active NotificationListener.';
      return ObservationResult(
        operationId: operationId,
        toolName: toolName,
        status: VerificationStatus.unknown,
        evidenceSource: 'intent_dispatch',
        timestampMs: now,
        data: rawResult,
        message: msg,
        canProceed: true,
        requiresReplanning: false,
      );
    }

    // 2f. Media Transport Control (control_active_media)
    if (cleanTool == 'control_active_media') {
      final bool isSessionVerified = rawResult['verified'] == true;
      final String action =
          (toolArguments['action'] as String? ?? 'command').trim();
      if (isSessionVerified) {
        return ObservationResult(
          operationId: operationId,
          toolName: toolName,
          status: VerificationStatus.success,
          evidenceSource: 'media_session_callback',
          timestampMs: now,
          data: rawResult,
          message: rawResult['message'] as String? ??
              'Executed $action on active media session.',
          canProceed: true,
          requiresReplanning: false,
        );
      } else {
        return ObservationResult(
          operationId: operationId,
          toolName: toolName,
          status: VerificationStatus.unknown,
          evidenceSource: 'intent_dispatch',
          timestampMs: now,
          data: rawResult,
          message: rawResult['message'] as String? ??
              'Dispatched $action media key event to system audio manager.',
          canProceed: true,
          requiresReplanning: false,
        );
      }
    }

    // 2g. Alarms (manage_alarm)
    if (cleanTool == 'manage_alarm') {
      final bool isAlarmVerified = rawResult['verified'] == true;
      final String msg =
          rawResult['message'] as String? ?? 'Alarm has been configured.';
      return ObservationResult(
        operationId: operationId,
        toolName: toolName,
        status: isAlarmVerified
            ? VerificationStatus.success
            : VerificationStatus.unknown,
        evidenceSource: isAlarmVerified
            ? 'system_service_query'
            : 'intent_dispatch',
        timestampMs: now,
        data: rawResult,
        message: msg,
        canProceed: true,
        requiresReplanning: false,
      );
    }

    // 2h. App Launching (open_app)
    if (cleanTool == 'open_app') {
      final String appName = (toolArguments['app_name'] as String? ??
              rawResult['appName'] as String? ??
              'Application')
          .trim();
      return ObservationResult(
        operationId: operationId,
        toolName: toolName,
        status: VerificationStatus.requiresUserAction,
        evidenceSource: 'intent_dispatch',
        timestampMs: now,
        data: rawResult,
        message: rawResult['message'] as String? ?? 'Opened $appName',
        canProceed: true,
        requiresReplanning: false,
      );
    }

    // 2i. Travel & Assisted Co-Pilot (search_travel_options)
    if (cleanTool == 'search_travel_options') {
      final String dest = (toolArguments['destination'] as String? ??
              'your destination')
          .trim();
      return ObservationResult(
        operationId: operationId,
        toolName: toolName,
        status: VerificationStatus.requiresUserAction,
        evidenceSource: 'intent_dispatch',
        timestampMs: now,
        data: rawResult,
        message: rawResult['message'] as String? ??
            'I have opened travel options for $dest. Please select seats and confirm booking.',
        canProceed: true,
        requiresReplanning: false,
      );
    }

    // 2j. Direct Platform Services (flashlight, volume, tasks/notes, calendar, web_search, device_status, user memory)
    if (cleanTool == 'control_device_setting' ||
        cleanTool == 'get_device_status' ||
        cleanTool == 'manage_tasks_notes' ||
        cleanTool == 'manage_calendar' ||
        cleanTool == 'web_search' ||
        cleanTool.contains('user_memor')) {
      final bool isAmbiguous = rawResult['is_ambiguous'] == true;
      final bool requiresUserAction = rawResult['requiresUserAction'] == true;
      final bool isPartial = rawResult['partial'] == true;
      final String msg =
          rawResult['message'] as String? ?? 'Action executed successfully.';
      return ObservationResult(
        operationId: operationId,
        toolName: toolName,
        status: (isAmbiguous || requiresUserAction)
            ? VerificationStatus.requiresUserAction
            : (isPartial
                ? VerificationStatus.partialSuccess
                : VerificationStatus.success),
        evidenceSource: 'platform_return_value',
        timestampMs: now,
        data: rawResult,
        message: msg,
        canProceed: !isAmbiguous,
        requiresReplanning: isPartial || isAmbiguous,
        suggestedAlternative: isPartial
            ? 'Proceed with remaining steps or refine search query.'
            : (isAmbiguous ? 'Ask user to clarify which memory to target.' : null),
      );
    }

    // 2k. Generic fallback based on standard result flags
    if (rawResult['requiresUserAction'] == true) {
      return ObservationResult(
        operationId: operationId,
        toolName: toolName,
        status: VerificationStatus.requiresUserAction,
        evidenceSource: 'intent_dispatch',
        timestampMs: now,
        data: rawResult,
        message: rawResult['message'] as String? ??
            'Prepared action on device. Please review and confirm.',
      );
    }

    if (rawResult['partial'] == true) {
      return ObservationResult(
        operationId: operationId,
        toolName: toolName,
        status: VerificationStatus.partialSuccess,
        evidenceSource: 'platform_return_value',
        timestampMs: now,
        data: rawResult,
        message: rawResult['message'] as String? ??
            'Step succeeded partially. Additional action required.',
        requiresReplanning: true,
      );
    }

    if (rawResult['verified'] == true) {
      return ObservationResult(
        operationId: operationId,
        toolName: toolName,
        status: VerificationStatus.success,
        evidenceSource: 'platform_return_value',
        timestampMs: now,
        data: rawResult,
        message: rawResult['message'] as String? ??
            'Action verified and completed successfully.',
      );
    }

    return ObservationResult(
      operationId: operationId,
      toolName: toolName,
      status: VerificationStatus.unknown,
      evidenceSource: 'platform_return_value',
      timestampMs: now,
      data: rawResult,
      message: rawResult['message'] as String? ?? 'Action dispatched.',
    );
  }

  static String? _suggestAlternative(
      String cleanTool, Map<String, dynamic> rawResult) {
    if (cleanTool == 'search_contacts') {
      return 'Ask user for phone number or try alternative name query';
    }
    if (cleanTool == 'web_search') {
      return 'Try alternative search keywords or broader location query';
    }
    if (cleanTool == 'open_app') {
      return 'Check if alternative app is installed or launch web version';
    }
    return null;
  }
}
