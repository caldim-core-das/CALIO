import 'package:flutter/foundation.dart';
import '../models/email_draft.dart';

/// Manages active email draft state, revision history, field diffing,
/// and same-draft preservation guarantees.
class EmailDraftManager {
  static const int maxRevisionsPerDraft = 20;
  static final Map<String, EmailDraft> _sharedActiveDrafts = <String, EmailDraft>{};
  static final Map<String, List<EmailDraft>> _sharedRevisionHistory = <String, List<EmailDraft>>{};

  // Keyed by "$userId:$taskId" or "$userId:active"
  final Map<String, EmailDraft> _activeDrafts;
  final Map<String, List<EmailDraft>> _revisionHistory;

  EmailDraftManager({
    Map<String, EmailDraft>? activeDrafts,
    Map<String, List<EmailDraft>>? revisionHistory,
  })  : _activeDrafts = activeDrafts ?? _sharedActiveDrafts,
        _revisionHistory = revisionHistory ?? _sharedRevisionHistory;

  /// Resets the global shared draft and history store (useful in tests).
  static void resetShared() {
    _sharedActiveDrafts.clear();
    _sharedRevisionHistory.clear();
  }

  /// Retrieves the active draft for [userId] and [taskId].
  EmailDraft? getActiveDraft(String userId, {String? taskId}) {
    if (taskId != null) {
      final EmailDraft? taskDraft = _activeDrafts['$userId:$taskId'];
      if (taskDraft != null) return taskDraft;
    }
    return _activeDrafts['$userId:active'];
  }

  /// Sets or registers an initial draft for [userId] and [taskId].
  void registerDraft(EmailDraft draft) {
    final String key = draft.taskId != null ? '${draft.userId}:${draft.taskId}' : '${draft.userId}:active';
    _activeDrafts[key] = draft;
    _activeDrafts['${draft.userId}:active'] = draft;

    final String historyKey = '${draft.userId}:${draft.id}';
    _revisionHistory.putIfAbsent(historyKey, () => <EmailDraft>[draft]);
    debugPrint('[EmailDraftManager] Registered draft ID=${draft.id} rev=${draft.revision} key=$key');
  }

  /// Prepares an updated [EmailDraft] applying only requested field changes,
  /// strictly preserving all unchanged content (recipient, CC, BCC, subject, body).
  EmailDraft prepareModification({
    required EmailDraft currentDraft,
    String? newRecipient,
    List<String>? newCc,
    List<String>? newBcc,
    String? newSubject,
    String? newBody,
  }) {
    return currentDraft.copyWith(
      recipient: (newRecipient != null && newRecipient.trim().isNotEmpty)
          ? newRecipient.trim()
          : currentDraft.recipient,
      cc: newCc ?? currentDraft.cc,
      bcc: newBcc ?? currentDraft.bcc,
      subject: (newSubject != null && newSubject.trim().isNotEmpty)
          ? newSubject.trim()
          : currentDraft.subject,
      body: (newBody != null && newBody.trim().isNotEmpty)
          ? newBody.trim()
          : currentDraft.body,
      revision: currentDraft.revision + 1,
      updatedAt: DateTime.now(),
      verificationStatus: 'unverified',
    );
  }

  /// Commits a successfully verified modification to the active state and revision history.
  void commitModification(EmailDraft updatedDraft) {
    final String key = updatedDraft.taskId != null ? '${updatedDraft.userId}:${updatedDraft.taskId}' : '${updatedDraft.userId}:active';
    _activeDrafts[key] = updatedDraft;
    _activeDrafts['${updatedDraft.userId}:active'] = updatedDraft;

    final String historyKey = '${updatedDraft.userId}:${updatedDraft.id}';
    final List<EmailDraft> history =
        _revisionHistory.putIfAbsent(historyKey, () => <EmailDraft>[]);
    history.add(updatedDraft);
    if (history.length > maxRevisionsPerDraft) {
      history.removeRange(0, history.length - maxRevisionsPerDraft);
    }

    debugPrint('[EmailDraftManager] Committed draft update: ID=${updatedDraft.id} newRev=${updatedDraft.revision} subject="${updatedDraft.subject}"');
  }

  /// Reverts to the previous revision if available ("Undo last change").
  EmailDraft? getPreviousRevision(String userId, String draftId) {
    final String historyKey = '$userId:$draftId';
    final List<EmailDraft>? history = _revisionHistory[historyKey];
    if (history == null || history.length < 2) return null;

    // Second to last is previous
    return history[history.length - 2];
  }

  /// Undoes the last modification and rolls back the active draft.
  EmailDraft? rollbackToPrevious(String userId, String draftId, {String? taskId}) {
    final EmailDraft? previous = getPreviousRevision(userId, draftId);
    if (previous == null) return null;

    final String key = taskId != null ? '$userId:$taskId' : '$userId:active';
    _activeDrafts[key] = previous;
    _activeDrafts['$userId:active'] = previous;

    // Pop the latest from history
    final String historyKey = '$userId:$draftId';
    _revisionHistory[historyKey]?.removeLast();

    debugPrint('[EmailDraftManager] Rolled back draft ID=$draftId to rev=${previous.revision}');
    return previous;
  }

  /// Clears active conversational draft context (without deleting provider draft).
  void clearDraftContext(String userId, {String? taskId}) {
    final EmailDraft? removedTaskDraft =
        taskId != null ? _activeDrafts.remove('$userId:$taskId') : null;
    final EmailDraft? removedActiveDraft = _activeDrafts.remove('$userId:active');
    if (removedTaskDraft != null) {
      _revisionHistory.remove('$userId:${removedTaskDraft.id}');
    }
    if (removedActiveDraft != null) {
      _revisionHistory.remove('$userId:${removedActiveDraft.id}');
    }
    debugPrint('[EmailDraftManager] Cleared active draft context for user=$userId (taskId=$taskId)');
  }

  /// Clears all draft state (used for testing or user account reset).
  void clearAll() {
    _activeDrafts.clear();
    _revisionHistory.clear();
  }
}
