import 'package:flutter/foundation.dart';
import '../../../performance/domain/services/conversation_context_tracker.dart';
import '../models/email_draft.dart';
import 'email_draft_manager.dart';

/// Bridges the active conversational task tracking in [ConversationContextTracker]
/// with structured email draft state in [EmailDraftManager].
class EmailDraftContextManager {
  final ConversationContextTracker contextTracker;
  final EmailDraftManager draftManager;

  EmailDraftContextManager({
    ConversationContextTracker? contextTracker,
    EmailDraftManager? draftManager,
  })  : contextTracker = contextTracker ?? ConversationContextTracker.instance,
        draftManager = draftManager ?? EmailDraftManager();

  static const String emailTaskType = 'email_composition';

  /// Whether an active email task exists in the current session.
  bool get hasActiveEmailTask => contextTracker.hasActiveTask &&
      contextTracker.activeTask?.taskType == emailTaskType;

  /// Retrieves the current draft linked to the active email task.
  EmailDraft? getActiveDraft(String userId) {
    final String? taskId = contextTracker.activeTask?.taskId;
    return draftManager.getActiveDraft(userId, taskId: taskId);
  }

  /// Synchronizes an active draft with the current conversational task context.
  void syncDraftWithTask(String userId, EmailDraft draft) {
    if (!contextTracker.hasActiveTask || contextTracker.activeTask?.taskType != emailTaskType) {
      contextTracker.recordActiveTask(
        emailTaskType,
        slots: <String, dynamic>{
          'recipient': draft.recipient,
          'subject': draft.subject,
          'body': draft.body,
          'draft_id': draft.id,
          'provider': draft.provider,
          'revision': draft.revision,
        },
      );
    } else {
      contextTracker.activeTask?.updateSlot('recipient', draft.recipient);
      contextTracker.activeTask?.updateSlot('subject', draft.subject);
      contextTracker.activeTask?.updateSlot('body', draft.body);
      contextTracker.activeTask?.updateSlot('draft_id', draft.id);
      contextTracker.activeTask?.updateSlot('provider', draft.provider);
      contextTracker.activeTask?.updateSlot('revision', draft.revision);
    }

    draftManager.registerDraft(draft.copyWith(taskId: contextTracker.activeTask?.taskId));
    debugPrint('[EmailDraftContextManager] Synced draft ID=${draft.id} with activeTask=${contextTracker.activeTask?.taskId}');
  }

  /// Cancels and clears the active email task context cleanly.
  void clearActiveEmailTask(String userId, {String reason = 'user_cancelled'}) {
    final String? taskId = contextTracker.activeTask?.taskId;
    draftManager.clearDraftContext(userId, taskId: taskId);
    if (hasActiveEmailTask) {
      contextTracker.cancelActiveTask(reason: reason);
    }
  }

  /// Completes the active email task after sending.
  void completeActiveEmailTask(String userId, {Map<String, dynamic>? result}) {
    final String? taskId = contextTracker.activeTask?.taskId;
    draftManager.clearDraftContext(userId, taskId: taskId);
    if (hasActiveEmailTask) {
      contextTracker.completeActiveTask();
    }
  }
}
