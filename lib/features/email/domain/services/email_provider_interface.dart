import '../models/email_draft.dart';

/// Provider-independent abstraction defining the required operations
/// for any email service connected to Jarvis.
abstract class EmailProviderInterface {
  /// Unique provider identifier (e.g. 'gmail', 'outlook').
  String get providerName;

  /// Whether a valid authorized connection exists for [userId].
  Future<bool> isConnected(String userId);

  /// Retrieves all connected email accounts for [userId].
  Future<List<EmailAccount>> getConnectedAccounts(String userId);

  /// Connects and authorizes an account for [userId].
  Future<EmailOperationResult> connectAccount(
    String userId, {
    Map<String, dynamic>? credentials,
  });

  /// Disconnects and revokes authorization for [email].
  Future<EmailOperationResult> disconnectAccount(String userId, String email);

  /// Creates a new draft on the remote provider.
  Future<EmailOperationResult> createDraft(
    EmailAccount account,
    EmailDraft draft,
  );

  /// Retrieves an existing draft by its provider [draftId].
  Future<EmailOperationResult> getDraft(
    EmailAccount account,
    String draftId,
  );

  /// Lists recent drafts from the remote provider.
  Future<EmailOperationResult> listDrafts(
    EmailAccount account, {
    int maxResults = 10,
  });

  /// Updates an existing draft on the remote provider with [updatedDraft].
  /// Implementations must update the existing draft resource without creating duplicates.
  Future<EmailOperationResult> updateDraft(
    EmailAccount account,
    String draftId,
    EmailDraft updatedDraft,
  );

  /// Deletes a draft from the remote provider.
  Future<EmailOperationResult> deleteDraft(
    EmailAccount account,
    String draftId,
  );

  /// Sends a draft after explicit confirmation has been granted.
  Future<EmailOperationResult> sendDraft(
    EmailAccount account,
    String draftId,
  );
}
