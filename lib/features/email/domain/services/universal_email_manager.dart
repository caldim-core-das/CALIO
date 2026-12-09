import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../../../performance/data/services/platform_action_service.dart';
import '../../data/providers/gmail_provider.dart';
import '../../data/providers/outlook_provider.dart';
import '../models/email_draft.dart';
import 'email_authorization_manager.dart';
import 'email_draft_context_manager.dart';
import 'email_draft_manager.dart';
import 'email_provider_interface.dart';
import 'email_verification_guard.dart';

/// Central Universal Email Engine for Jarvis.
/// Coordinates provider selection, draft management, same-draft voice updates,
/// verification, and intent fallback.
class UniversalEmailManager {
  final EmailAuthorizationManager authManager;
  final EmailDraftManager draftManager;
  final EmailDraftContextManager contextManager;
  final PlatformActionService platformService;

  final Map<String, EmailProviderInterface> _providers = <String, EmailProviderInterface>{};

  factory UniversalEmailManager({
    EmailAuthorizationManager? authManager,
    EmailDraftManager? draftManager,
    EmailDraftContextManager? contextManager,
    PlatformActionService? platformService,
    List<EmailProviderInterface>? initialProviders,
  }) {
    final EmailAuthorizationManager effAuth = authManager ?? EmailAuthorizationManager();
    final EmailDraftManager effDraft = draftManager ?? EmailDraftManager();
    final EmailDraftContextManager effContext =
        contextManager ?? EmailDraftContextManager(draftManager: effDraft);
    final PlatformActionService effPlatform =
        platformService ?? MethodChannelPlatformActionService();
    return UniversalEmailManager._(
      effAuth,
      effDraft,
      effContext,
      effPlatform,
      initialProviders,
    );
  }

  UniversalEmailManager._(
    this.authManager,
    this.draftManager,
    this.contextManager,
    this.platformService,
    List<EmailProviderInterface>? initialProviders,
  ) {
    if (initialProviders != null && initialProviders.isNotEmpty) {
      for (final EmailProviderInterface provider in initialProviders) {
        _providers[provider.providerName] = provider;
      }
    } else {
      // Default built-in providers
      _providers['gmail'] = GmailProvider(
        tokenManager: authManager.tokenManager,
        googleAuthService: authManager.googleAuthService,
      );
      _providers['outlook'] = OutlookProvider(tokenManager: authManager.tokenManager);
    }
  }

  /// Initiates interactive account connection for [provider] (defaults to 'gmail').
  Future<EmailOperationResult> connectAccount(String userId, {String provider = 'gmail'}) async {
    final EmailProviderInterface? p = _providers[provider];
    if (p == null) {
      return EmailOperationResult.failure(
        operation: 'connect_account',
        message: 'Provider $provider is not supported.',
        errorCode: 'UNSUPPORTED_PROVIDER',
      );
    }
    return await p.connectAccount(userId);
  }

  /// Disconnects account for [provider] and revokes stored credentials.
  Future<EmailOperationResult> disconnectAccount(String userId, {String provider = 'gmail'}) async {
    final EmailProviderInterface? p = _providers[provider];
    if (p == null) {
      return EmailOperationResult.failure(
        operation: 'disconnect_account',
        message: 'Provider $provider is not supported.',
        errorCode: 'UNSUPPORTED_PROVIDER',
      );
    }
    final String? email = await authManager.getConnectedEmail(userId, provider);
    return await p.disconnectAccount(userId, email ?? '');
  }

  /// Registers a custom or mocked provider.
  void registerProvider(EmailProviderInterface provider) {
    _providers[provider.providerName] = provider;
  }

  /// Retrieves a registered provider by name.
  EmailProviderInterface? getProvider(String providerName) => _providers[providerName];

  /// Checks whether an API provider is connected and active for [userId].
  Future<bool> hasActiveProvider(String userId) async {
    for (final EmailProviderInterface p in _providers.values) {
      if (await p.isConnected(userId)) {
        return true;
      }
    }
    return false;
  }

  /// Creates an initial email draft, using connected API provider or falling back to Intent.
  Future<EmailOperationResult> createDraft({
    required String userId,
    required String recipient,
    required String subject,
    required String body,
    List<String> cc = const <String>[],
    List<String> bcc = const <String>[],
    String? preferredProvider,
  }) async {
    String targetProvider = preferredProvider ?? (await authManager.getPrimaryProvider(userId)) ?? 'intent_fallback';

    if (targetProvider == 'intent_fallback') {
      for (final EmailProviderInterface p in _providers.values) {
        if (await p.isConnected(userId)) {
          targetProvider = p.providerName;
          break;
        }
      }
    }

    if (targetProvider != 'intent_fallback' && _providers.containsKey(targetProvider)) {
      final EmailProviderInterface provider = _providers[targetProvider]!;
      final bool isConnected = await provider.isConnected(userId);

      if (isConnected) {
        final List<EmailAccount> accounts = await provider.getConnectedAccounts(userId);
        final EmailAccount account = accounts.isNotEmpty
            ? accounts.first
            : EmailAccount(
                email: 'user@$targetProvider.com',
                provider: targetProvider,
                userId: userId,
                connectedAt: DateTime.now(),
              );

        final EmailDraft initialDraft = EmailDraft(
          id: '',
          provider: targetProvider,
          accountEmail: account.email,
          userId: userId,
          recipient: recipient,
          cc: cc,
          bcc: bcc,
          subject: subject,
          body: body,
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        );

        final EmailDraft sanitized = EmailVerificationGuard.sanitizeDraft(
          initialDraft,
          senderEmail: account.email,
        );

        final EmailOperationResult result = await provider.createDraft(account, sanitized);
        if (result.isSuccess && result.draft != null) {
          contextManager.syncDraftWithTask(userId, result.draft!);
          return result;
        }
      }
    }

    // Fallback: Android ACTION_SENDTO
    debugPrint('[UniversalEmailManager] No active API provider linked. Falling back to Intent.ACTION_SENDTO.');
    final Map<String, dynamic> rawResult = await platformService.composeEmail(
      recipient: recipient,
      subject: subject,
      body: body,
      app: preferredProvider ?? 'gmail',
    );

    final int rand = math.Random().nextInt(99999);
    final EmailDraft fallbackDraft = EmailDraft(
      id: 'intent_${DateTime.now().microsecondsSinceEpoch}_$rand',
      provider: 'intent_fallback',
      accountEmail: 'local_device',
      userId: userId,
      recipient: recipient,
      cc: cc,
      bcc: bcc,
      subject: subject,
      body: body,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      verificationStatus: 'requires_user_action',
    );
    contextManager.syncDraftWithTask(userId, fallbackDraft);

    return EmailOperationResult(
      isSuccess: rawResult['success'] == true,
      operation: 'create_draft',
      draft: fallbackDraft,
      providerDraftId: fallbackDraft.id,
      message: rawResult['message'] as String? ??
          'I have prepared your email draft in your email app. Please review and tap send.',
      isVerified: false,
      requiresUserAction: true,
      rawResponse: rawResult,
    );
  }

  /// Modifies an existing draft, updating the exact same provider draft without creating duplicates.
  Future<EmailOperationResult> updateDraft({
    required String userId,
    String? draftId,
    String? newRecipient,
    List<String>? newCc,
    List<String>? newBcc,
    String? newSubject,
    String? newBody,
  }) async {
    EmailDraft? currentDraft = draftManager.getActiveDraft(userId);
    currentDraft ??= contextManager.getActiveDraft(userId);
    if (currentDraft == null) {
      return EmailOperationResult.failure(
        operation: 'update_draft',
        message: 'No active email draft found to modify.',
        errorCode: 'NO_ACTIVE_DRAFT',
      );
    }

    // Check if current draft was created via Intent fallback
    if (currentDraft.provider == 'intent_fallback') {
      return EmailOperationResult.failure(
        operation: 'update_draft',
        message:
            'This draft was prepared externally via Android intent without an API connection. Please make the modification directly in your email app or connect your Gmail account.',
        errorCode: 'INTENT_FALLBACK_UNSUPPORTED',
      );
    }

    final EmailProviderInterface? provider = _providers[currentDraft.provider];
    if (provider == null) {
      return EmailOperationResult.failure(
        operation: 'update_draft',
        message: 'Email provider "${currentDraft.provider}" is unavailable.',
        errorCode: 'PROVIDER_UNAVAILABLE',
      );
    }

    // Prepare updated draft: strictly preserves unchanged fields!
    final EmailDraft updatedDraft = draftManager.prepareModification(
      currentDraft: currentDraft,
      newRecipient: newRecipient,
      newCc: newCc,
      newBcc: newBcc,
      newSubject: newSubject,
      newBody: newBody,
    );

    final EmailDraft sanitized = EmailVerificationGuard.sanitizeDraft(
      updatedDraft,
      senderEmail: currentDraft.accountEmail,
    );

    final EmailAccount account = EmailAccount(
      email: currentDraft.accountEmail,
      provider: currentDraft.provider,
      userId: userId,
      connectedAt: currentDraft.createdAt,
    );

    final String targetDraftId =
        (draftId != null && draftId.trim().isNotEmpty) ? draftId.trim() : currentDraft.id;

    // 1. Submit update to provider
    final EmailOperationResult updateResult =
        await provider.updateDraft(account, targetDraftId, sanitized);

    if (!updateResult.isSuccess) {
      return updateResult;
    }

    // 2. Retrieve updated draft from provider to double-verify saved content
    final EmailOperationResult verifyResult =
        await provider.getDraft(account, targetDraftId);

    final EmailDraft verifiedDraft = (verifyResult.isSuccess && verifyResult.draft != null)
        ? verifyResult.draft!.copyWith(revision: updatedDraft.revision)
        : updateResult.draft ?? updatedDraft;

    // 3. Commit modification locally and sync context
    draftManager.commitModification(verifiedDraft);
    contextManager.syncDraftWithTask(userId, verifiedDraft);

    return EmailOperationResult.success(
      operation: 'update_draft',
      draft: verifiedDraft,
      providerDraftId: targetDraftId,
      message: 'Done. I\'ve updated the draft.',
    );
  }

  /// Retrieves the current draft.
  Future<EmailOperationResult> getDraft({
    required String userId,
    String? draftId,
  }) async {
    EmailDraft? localDraft = draftManager.getActiveDraft(userId);
    localDraft ??= contextManager.getActiveDraft(userId);
    if (localDraft == null) {
      return EmailOperationResult.failure(
        operation: 'get_draft',
        message: 'No active email draft found.',
        errorCode: 'NOT_FOUND',
      );
    }

    if (localDraft.provider == 'intent_fallback') {
      return EmailOperationResult.success(
        operation: 'get_draft',
        draft: localDraft,
        message: 'Draft (prepared in external app): To: ${localDraft.recipient}, Subject: "${localDraft.subject}".',
      );
    }

    final EmailProviderInterface? provider = _providers[localDraft.provider];
    if (provider == null) {
      return EmailOperationResult.success(
        operation: 'get_draft',
        draft: localDraft,
        message: 'Draft to ${localDraft.recipient}. Subject: ${localDraft.subject}.',
      );
    }

    final EmailAccount account = EmailAccount(
      email: localDraft.accountEmail,
      provider: localDraft.provider,
      userId: userId,
      connectedAt: localDraft.createdAt,
    );

    final String targetDraftId =
        (draftId != null && draftId.trim().isNotEmpty) ? draftId.trim() : localDraft.id;

    return await provider.getDraft(account, targetDraftId);
  }

  /// Sends the draft ONLY after explicit affirmative confirmation.
  Future<EmailOperationResult> sendDraft({
    required String userId,
    String? draftId,
    required bool explicitConfirmationGranted,
    String? recipient,
    String? subject,
    String? body,
  }) async {
    if (!explicitConfirmationGranted) {
      return EmailOperationResult.failure(
        operation: 'send_draft',
        message: 'Email sending aborted: Explicit confirmation was not granted.',
        errorCode: 'CONFIRMATION_REQUIRED',
      );
    }

    EmailDraft? currentDraft = draftManager.getActiveDraft(userId);
    currentDraft ??= contextManager.getActiveDraft(userId);
    if (currentDraft == null) {
      if (recipient != null && recipient.isNotEmpty) {
        final String? primaryProvider = await authManager.getPrimaryProvider(userId);
        if (primaryProvider != null && _providers.containsKey(primaryProvider)) {
          final EmailProviderInterface provider = _providers[primaryProvider]!;
          if (await provider.isConnected(userId)) {
            final EmailOperationResult createRes = await createDraft(
              userId: userId,
              recipient: recipient,
              subject: subject ?? 'No Subject',
              body: body ?? '',
              preferredProvider: primaryProvider,
            );
            if (createRes.isSuccess && createRes.draft != null) {
              final List<EmailAccount> accounts = await provider.getConnectedAccounts(userId);
              final EmailAccount account = accounts.isNotEmpty
                  ? accounts.first
                  : EmailAccount(
                      email: createRes.draft!.accountEmail,
                      provider: primaryProvider,
                      userId: userId,
                      connectedAt: DateTime.now(),
                    );
              final EmailOperationResult sendRes = await provider.sendDraft(account, createRes.draft!.id);
              if (sendRes.isSuccess) {
                contextManager.completeActiveEmailTask(userId, result: sendRes.toJson());
              }
              return sendRes;
            }
          }
        }
        final Map<String, dynamic> rawResult = await platformService.composeEmail(
          recipient: recipient,
          subject: subject ?? 'No Subject',
          body: body ?? '',
          app: 'gmail',
        );
        contextManager.completeActiveEmailTask(userId, result: rawResult);
        return EmailOperationResult(
          isSuccess: rawResult['success'] == true,
          operation: 'send_draft',
          message: rawResult['message'] as String? ?? 'I have opened your email draft.',
          isVerified: false,
          requiresUserAction: true,
          rawResponse: rawResult,
        );
      }
      return EmailOperationResult.failure(
        operation: 'send_draft',
        message: 'No active email draft found to send.',
        errorCode: 'NO_ACTIVE_DRAFT',
      );
    }

    if (currentDraft.provider == 'intent_fallback') {
      final Map<String, dynamic> rawResult = await platformService.composeEmail(
        recipient: currentDraft.recipient,
        subject: currentDraft.subject,
        body: currentDraft.body,
        app: 'gmail',
      );
      contextManager.completeActiveEmailTask(userId, result: rawResult);
      return EmailOperationResult(
        isSuccess: rawResult['success'] == true,
        operation: 'send_draft',
        draft: currentDraft,
        providerDraftId: currentDraft.id,
        message: rawResult['message'] as String? ??
            'I have opened your email draft in your email app. Please review and tap send.',
        isVerified: false,
        requiresUserAction: true,
        rawResponse: rawResult,
      );
    }

    final EmailProviderInterface? provider = _providers[currentDraft.provider];
    if (provider == null) {
      return EmailOperationResult.failure(
        operation: 'send_draft',
        message: 'Provider ${currentDraft.provider} is unavailable.',
        errorCode: 'PROVIDER_UNAVAILABLE',
      );
    }

    final EmailAccount account = EmailAccount(
      email: currentDraft.accountEmail,
      provider: currentDraft.provider,
      userId: userId,
      connectedAt: currentDraft.createdAt,
    );

    final String targetDraftId =
        (draftId != null && draftId.trim().isNotEmpty) ? draftId.trim() : currentDraft.id;

    // Final verification before dispatching:
    // Retrieve latest draft from provider and verify complete content, placeholders, and recipient
    final EmailOperationResult latestRes = await provider.getDraft(account, targetDraftId);
    final EmailDraft verifiedDraft = (latestRes.isSuccess && latestRes.draft != null)
        ? latestRes.draft!
        : currentDraft;

    final String? userEmail = await authManager.getConnectedEmail(userId, currentDraft.provider);
    final EmailVerificationResult verification = EmailVerificationGuard.verifyForSend(
      verifiedDraft,
      senderEmail: userEmail ?? currentDraft.accountEmail,
    );

    if (!verification.isValid) {
      return EmailOperationResult.failure(
        operation: 'send_draft',
        message: 'Cannot send email: ${verification.issues.join(". ")}',
        errorCode: 'VERIFICATION_FAILED',
      );
    }

    // If sanitization resolved unresolved placeholders, push the clean draft to provider before sending
    if (verification.sanitizedDraft.body != verifiedDraft.body ||
        verification.sanitizedDraft.subject != verifiedDraft.subject) {
      await provider.updateDraft(account, targetDraftId, verification.sanitizedDraft);
      draftManager.commitModification(verification.sanitizedDraft);
    }

    final EmailOperationResult sendResult = await provider.sendDraft(account, targetDraftId);
    if (sendResult.isSuccess) {
      contextManager.completeActiveEmailTask(userId, result: sendResult.toJson());
    }
    return sendResult;
  }

  /// Deletes the draft from the provider and clears active context.
  Future<EmailOperationResult> deleteDraft({
    required String userId,
    String? draftId,
  }) async {
    EmailDraft? currentDraft = draftManager.getActiveDraft(userId);
    currentDraft ??= contextManager.getActiveDraft(userId);
    if (currentDraft == null) {
      return EmailOperationResult.failure(
        operation: 'delete_draft',
        message: 'No active draft found to delete.',
        errorCode: 'NOT_FOUND',
      );
    }

    contextManager.clearActiveEmailTask(userId, reason: 'user_deleted');

    if (currentDraft.provider != 'intent_fallback' && _providers.containsKey(currentDraft.provider)) {
      final EmailAccount account = EmailAccount(
        email: currentDraft.accountEmail,
        provider: currentDraft.provider,
        userId: userId,
        connectedAt: currentDraft.createdAt,
      );
      final String targetDraftId =
          (draftId != null && draftId.trim().isNotEmpty) ? draftId.trim() : currentDraft.id;
      return await _providers[currentDraft.provider]!.deleteDraft(account, targetDraftId);
    }

    return EmailOperationResult.success(
      operation: 'delete_draft',
      message: 'Draft cleared successfully.',
    );
  }

  /// Rolls back the active draft to the previous revision.
  Future<EmailOperationResult> undoLastModification({required String userId}) async {
    EmailDraft? currentDraft = draftManager.getActiveDraft(userId);
    currentDraft ??= contextManager.getActiveDraft(userId);
    if (currentDraft == null) {
      return EmailOperationResult.failure(
        operation: 'undo_draft',
        message: 'No active draft found to undo.',
        errorCode: 'NO_ACTIVE_DRAFT',
      );
    }

    final EmailDraft? previous = draftManager.rollbackToPrevious(userId, currentDraft.id);
    if (previous == null) {
      return EmailOperationResult.failure(
        operation: 'undo_draft',
        message: 'No previous revision available to undo.',
        errorCode: 'NO_PREVIOUS_REVISION',
      );
    }

    if (currentDraft.provider != 'intent_fallback' && _providers.containsKey(currentDraft.provider)) {
      final EmailAccount account = EmailAccount(
        email: currentDraft.accountEmail,
        provider: currentDraft.provider,
        userId: userId,
        connectedAt: currentDraft.createdAt,
      );
      await _providers[currentDraft.provider]!.updateDraft(account, currentDraft.id, previous);
    }

    contextManager.syncDraftWithTask(userId, previous);
    return EmailOperationResult.success(
      operation: 'undo_draft',
      draft: previous,
      message: 'Reverted draft to previous revision (rev ${previous.revision}).',
    );
  }
}
