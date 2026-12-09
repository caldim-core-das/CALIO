import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/features/email/data/providers/gmail_provider.dart';
import 'package:online_siribot/features/email/data/providers/outlook_provider.dart';
import 'package:online_siribot/features/email/domain/models/email_draft.dart';
import 'package:online_siribot/features/email/domain/services/email_authorization_manager.dart';
import 'package:online_siribot/features/email/domain/services/email_draft_context_manager.dart';
import 'package:online_siribot/features/email/domain/services/email_draft_manager.dart';
import 'package:online_siribot/features/email/domain/services/email_operation_verifier.dart';
import 'package:online_siribot/features/email/domain/services/email_provider_interface.dart';
import 'package:online_siribot/features/email/domain/services/universal_email_manager.dart';
import 'package:online_siribot/features/integration/oauth/oauth_token_manager.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';

class MockPlatformActionService implements PlatformActionService {
  final List<String> callLog = <String>[];
  bool shouldSucceed = true;

  @override
  Future<Map<String, dynamic>> composeEmail({
    required String recipient,
    required String subject,
    required String body,
    String? app,
  }) async {
    callLog.add('composeEmail:$recipient:$subject');
    return <String, dynamic>{
      'success': shouldSucceed,
      'recipient': recipient,
      'subject': subject,
      'body': body,
      'message': 'Prepared email to $recipient in your email application. Please review and tap send.',
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockLlmService implements LlmReasoningService {
  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    final String lower = prompt.toLowerCase();
    if (lower.contains('tomorrow')) {
      return const LlmReasoningResult.success(
        answer: 'The development is almost completed. Testing is still in progress and tomorrow\'s date has been noted.',
      );
    }
    if (lower.contains('shorter')) {
      return const LlmReasoningResult.success(
        answer: 'Testing is in progress. We finish by Friday.',
      );
    }
    if (lower.contains('polite')) {
      return const LlmReasoningResult.success(
        answer: 'I hope you are well. Testing is in progress and progressing smoothly.',
      );
    }
    return const LlmReasoningResult.success(answer: 'Updated email draft text.');
  }

  @override
  Future<LlmOrchestrationResult> orchestrate({
    required String prompt,
    List<Map<String, dynamic>>? tools,
    List<Map<String, dynamic>>? toolResults,
    List<Map<String, dynamic>>? conversationHistory,
    String? persistentMemory,
    String? currentDeviceTime,
    String? model,
  }) async {
    return const LlmOrchestrationResult.success(content: 'Processed');
  }

  @override
  Future<Map<String, dynamic>> searchWeb({required String query, String? searchType}) async {
    return <String, dynamic>{};
  }
}

/// A controllable mock provider simulating real Gmail REST API behavior in memory.
class ControllableMockGmailProvider implements EmailProviderInterface {
  final Map<String, EmailDraft> remoteDrafts = <String, EmailDraft>{};
  final List<String> sentDraftIds = <String>[];
  final List<String> deletedDraftIds = <String>[];
  bool isAuthValid = true;
  int updateCallCount = 0;
  int createCallCount = 0;

  @override
  String get providerName => 'gmail';

  @override
  Future<bool> isConnected(String userId) async => isAuthValid;

  @override
  Future<List<EmailAccount>> getConnectedAccounts(String userId) async {
    if (!isAuthValid) return const <EmailAccount>[];
    return <EmailAccount>[
      EmailAccount(
        email: 'manager_user@gmail.com',
        provider: 'gmail',
        userId: userId,
        connectedAt: DateTime.now(),
      ),
    ];
  }

  @override
  Future<EmailOperationResult> connectAccount(String userId, {Map<String, dynamic>? credentials}) async {
    isAuthValid = true;
    return EmailOperationResult.success(
      operation: 'connect_account',
      message: 'Connected Gmail successfully.',
    );
  }

  @override
  Future<EmailOperationResult> disconnectAccount(String userId, String email) async {
    isAuthValid = false;
    return EmailOperationResult.success(
      operation: 'disconnect_account',
      message: 'Disconnected Gmail.',
    );
  }

  @override
  Future<EmailOperationResult> createDraft(EmailAccount account, EmailDraft draft) async {
    if (!isAuthValid) {
      return EmailOperationResult.failure(
        operation: 'create_draft',
        message: 'Unauthorized',
        errorCode: 'UNAUTHORIZED',
      );
    }
    createCallCount++;
    final String draftId = 'r-gmail-${DateTime.now().millisecondsSinceEpoch}-$createCallCount';
    final EmailDraft created = draft.copyWith(
      id: draftId,
      provider: 'gmail',
      accountEmail: account.email,
      verificationStatus: 'verified',
    );
    remoteDrafts[draftId] = created;
    return EmailOperationResult.success(
      operation: 'create_draft',
      draft: created,
      providerDraftId: draftId,
      message: 'Created Gmail draft successfully (ID: $draftId).',
    );
  }

  @override
  Future<EmailOperationResult> getDraft(EmailAccount account, String draftId) async {
    if (!isAuthValid) {
      return EmailOperationResult.failure(
        operation: 'get_draft',
        message: 'Unauthorized',
        errorCode: 'UNAUTHORIZED',
      );
    }
    final EmailDraft? draft = remoteDrafts[draftId];
    if (draft == null) {
      return EmailOperationResult.failure(
        operation: 'get_draft',
        message: 'Draft $draftId not found.',
        errorCode: 'NOT_FOUND',
      );
    }
    return EmailOperationResult.success(
      operation: 'get_draft',
      draft: draft,
      providerDraftId: draftId,
      message: 'Retrieved Gmail draft $draftId.',
    );
  }

  @override
  Future<EmailOperationResult> updateDraft(EmailAccount account, String draftId, EmailDraft updatedDraft) async {
    if (!isAuthValid) {
      return EmailOperationResult.failure(
        operation: 'update_draft',
        message: 'Unauthorized',
        errorCode: 'UNAUTHORIZED',
      );
    }
    updateCallCount++;
    final EmailDraft verified = updatedDraft.copyWith(
      id: draftId,
      provider: 'gmail',
      accountEmail: account.email,
      verificationStatus: 'verified',
    );
    remoteDrafts[draftId] = verified;
    return EmailOperationResult.success(
      operation: 'update_draft',
      draft: verified,
      providerDraftId: draftId,
      message: 'Updated Gmail draft $draftId successfully.',
    );
  }

  @override
  Future<EmailOperationResult> deleteDraft(EmailAccount account, String draftId) async {
    remoteDrafts.remove(draftId);
    deletedDraftIds.add(draftId);
    return EmailOperationResult.success(
      operation: 'delete_draft',
      providerDraftId: draftId,
      message: 'Deleted Gmail draft $draftId.',
    );
  }

  @override
  Future<EmailOperationResult> sendDraft(EmailAccount account, String draftId) async {
    if (!remoteDrafts.containsKey(draftId)) {
      return EmailOperationResult.failure(
        operation: 'send_draft',
        message: 'Draft $draftId not found.',
        errorCode: 'NOT_FOUND',
      );
    }
    remoteDrafts.remove(draftId);
    sentDraftIds.add(draftId);
    return EmailOperationResult.success(
      operation: 'send_draft',
      providerDraftId: draftId,
      message: 'Sent Gmail draft $draftId successfully.',
    );
  }

  @override
  Future<EmailOperationResult> listDrafts(EmailAccount account, {int maxResults = 10}) async {
    return EmailOperationResult.success(
      operation: 'list_drafts',
      drafts: remoteDrafts.values.toList(),
      message: 'Found ${remoteDrafts.length} drafts.',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Universal Email Engine — Comprehensive Suite', () {
    late InMemoryTokenVaultStorage tokenVault;
    late OAuthTokenManager tokenManager;
    late EmailAuthorizationManager authManager;
    late EmailDraftManager draftManager;
    late ConversationContextTracker contextTracker;
    late EmailDraftContextManager draftContextManager;
    late MockPlatformActionService platformService;
    late ControllableMockGmailProvider gmailProvider;
    late UniversalEmailManager emailManager;
    late CapabilityRegistry capabilityRegistry;
    late ToolOrchestrator toolOrchestrator;

    setUp(() {
      tokenVault = InMemoryTokenVaultStorage();
      tokenManager = OAuthTokenManager(vault: tokenVault);
      authManager = EmailAuthorizationManager(tokenManager: tokenManager);
      draftManager = EmailDraftManager();
      contextTracker = ConversationContextTracker();
      draftContextManager = EmailDraftContextManager(
        contextTracker: contextTracker,
        draftManager: draftManager,
      );
      platformService = MockPlatformActionService();
      gmailProvider = ControllableMockGmailProvider();

      emailManager = UniversalEmailManager(
        authManager: authManager,
        draftManager: draftManager,
        contextManager: draftContextManager,
        platformService: platformService,
        initialProviders: <EmailProviderInterface>[gmailProvider],
      );

      capabilityRegistry = CapabilityRegistry(
        platformService: platformService,
        emailManager: emailManager,
      );

      toolOrchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        llmService: MockLlmService(),
        contextTracker: contextTracker,
      );
    });

    tearDown(() {
      contextTracker.endSession();
      draftManager.clearAll();
    });

    // -------------------------------------------------------------------------
    // 1. Gmail RFC 2822 & MIME Construction
    // -------------------------------------------------------------------------
    test('1. GmailProvider RFC 2822 encoding produces valid Base64URL string', () {
      final String encoded = GmailProvider.encodeRfc2822(
        to: 'manager@example.com',
        cc: <String>['assistant@example.com'],
        bcc: <String>['archive@example.com'],
        subject: 'Project Status Report',
        body: 'Testing is in progress. Everything on track.',
      );

      expect(encoded.isNotEmpty, isTrue);
      // Valid Base64URL must not contain '+' or '/' or '='
      expect(encoded.contains('+'), isFalse);
      expect(encoded.contains('/'), isFalse);
      expect(encoded.contains('='), isFalse);

      final String decoded = GmailProvider.decodeBase64Url(encoded);
      expect(decoded, contains('To: manager@example.com'));
      expect(decoded, contains('Cc: assistant@example.com'));
      expect(decoded, contains('Bcc: archive@example.com'));
      expect(decoded, contains('Subject: Project Status Report'));
      expect(decoded, contains('Testing is in progress. Everything on track.'));
    });

    // -------------------------------------------------------------------------
    // 2. Same-Draft Modification & Field Preservation
    // -------------------------------------------------------------------------
    test('2 & 3. Multiple consecutive modifications update the EXACT SAME draft ID and preserve untouched fields', () async {
      contextTracker.startNewSession('test_session_1');

      // 1. Initial creation
      final EmailOperationResult createResult = await emailManager.createDraft(
        userId: 'alice_1',
        recipient: 'manager@example.com',
        subject: 'Project Progress',
        body: 'The development is almost completed.',
        cc: <String>['lead@example.com'],
      );

      expect(createResult.isSuccess, isTrue);
      final String initialDraftId = createResult.providerDraftId!;
      expect(initialDraftId.startsWith('r-gmail-'), isTrue);
      expect(gmailProvider.createCallCount, 1);
      expect(gmailProvider.updateCallCount, 0);

      final EmailDraft draft1 = emailManager.draftManager.getActiveDraft('alice_1')!;
      expect(draft1.id, initialDraftId);
      expect(draft1.revision, 1);
      expect(draft1.recipient, 'manager@example.com');
      expect(draft1.cc, contains('lead@example.com'));
      expect(draft1.subject, 'Project Progress');
      expect(draft1.body, 'The development is almost completed.');

      // 2. Consecutive Modification 1: "Mention tomorrow's date" (modifies body only)
      final EmailOperationResult mod1Result = await emailManager.updateDraft(
        userId: 'alice_1',
        newBody: 'The development is almost completed. Please note tomorrow\'s date.',
      );

      expect(mod1Result.isSuccess, isTrue);
      expect(mod1Result.providerDraftId, equals(initialDraftId)); // SAME DRAFT ID!
      expect(gmailProvider.updateCallCount, 1);
      expect(gmailProvider.createCallCount, 1); // No new draft created!

      final EmailDraft draft2 = emailManager.draftManager.getActiveDraft('alice_1')!;
      expect(draft2.id, initialDraftId);
      expect(draft2.revision, 2);
      expect(draft2.recipient, 'manager@example.com'); // PRESERVED!
      expect(draft2.cc, contains('lead@example.com')); // PRESERVED!
      expect(draft2.subject, 'Project Progress'); // PRESERVED!
      expect(draft2.body, contains('tomorrow\'s date'));

      // 3. Consecutive Modification 2: "Make introduction shorter" (modifies body only)
      final EmailOperationResult mod2Result = await emailManager.updateDraft(
        userId: 'alice_1',
        newBody: 'Testing is in progress.',
      );

      expect(mod2Result.isSuccess, isTrue);
      expect(mod2Result.providerDraftId, equals(initialDraftId)); // STILL SAME DRAFT ID!
      expect(gmailProvider.updateCallCount, 2);
      expect(gmailProvider.createCallCount, 1);

      final EmailDraft draft3 = emailManager.draftManager.getActiveDraft('alice_1')!;
      expect(draft3.id, initialDraftId);
      expect(draft3.revision, 3);
      expect(draft3.recipient, 'manager@example.com'); // PRESERVED!
      expect(draft3.subject, 'Project Progress'); // PRESERVED!
      expect(draft3.body, 'Testing is in progress.');

      // 4. Consecutive Modification 3: "Change the subject" (modifies subject only)
      final EmailOperationResult mod3Result = await emailManager.updateDraft(
        userId: 'alice_1',
        newSubject: 'Urgent Sprint Update',
      );

      expect(mod3Result.isSuccess, isTrue);
      expect(mod3Result.providerDraftId, equals(initialDraftId)); // STILL SAME DRAFT ID!
      expect(gmailProvider.updateCallCount, 3);

      final EmailDraft draft4 = emailManager.draftManager.getActiveDraft('alice_1')!;
      expect(draft4.id, initialDraftId);
      expect(draft4.revision, 4);
      expect(draft4.subject, 'Urgent Sprint Update'); // UPDATED!
      expect(draft4.recipient, 'manager@example.com'); // PRESERVED!
      expect(draft4.body, 'Testing is in progress.'); // PRESERVED!
    });

    // -------------------------------------------------------------------------
    // 3. Undo / Rollback Revision Management
    // -------------------------------------------------------------------------
    test('4. Undo restores previous revision safely without overwriting draft identity', () async {
      contextTracker.startNewSession('test_session_undo');

      await emailManager.createDraft(
        userId: 'bob',
        recipient: 'team@example.com',
        subject: 'V1 Subject',
        body: 'V1 Body',
      );

      await emailManager.updateDraft(
        userId: 'bob',
        newBody: 'V2 Body with mistakes',
      );

      final EmailDraft v2 = emailManager.draftManager.getActiveDraft('bob')!;
      expect(v2.revision, 2);
      expect(v2.body, 'V2 Body with mistakes');

      final EmailOperationResult undoResult = await emailManager.undoLastModification(userId: 'bob');
      expect(undoResult.isSuccess, isTrue);
      final EmailDraft restored = emailManager.draftManager.getActiveDraft('bob')!;
      expect(restored.revision, 1);
      expect(restored.body, 'V1 Body'); // Successfully restored V1!
      expect(restored.subject, 'V1 Subject');
    });

    // -------------------------------------------------------------------------
    // 4. Sending Safety & Confirmation Gate
    // -------------------------------------------------------------------------
    test('5. Review comments (Looks good, All good, Perfect) do NOT trigger email sending', () async {
      contextTracker.startNewSession('test_session_safety');

      // Create draft via tool orchestrator
      contextTracker.recordActiveTask('email_composition', slots: <String, dynamic>{
        'recipient': 'ceo@company.com',
        'subject': 'Quarterly Report',
        'body': 'Here are the quarterly figures.',
      });

      final ToolOrchestrationOutcome turn1 = await toolOrchestrator.process(
        prompt: 'Check the email body',
      );
      expect(turn1.isSuccess, isTrue);
      expect(turn1.requiresConfirmation, isTrue);

      // User says "Looks good"
      final ToolOrchestrationOutcome turn2 = await toolOrchestrator.process(
        prompt: 'Looks good',
      );

      expect(turn2.isSuccess, isTrue);
      // MUST NOT send the email!
      expect(gmailProvider.sentDraftIds, isEmpty);
      expect(turn2.speechResponse, contains('Glad it looks good'));
      expect(turn2.speechResponse, contains('Send it'));

      // User says "That's perfect"
      final ToolOrchestrationOutcome turn3 = await toolOrchestrator.process(
        prompt: "That's perfect",
      );
      expect(turn3.isSuccess, isTrue);
      expect(gmailProvider.sentDraftIds, isEmpty);

      // User says "Send it" -> affirmative confirmation triggers sending the draft
      final ToolOrchestrationOutcome turn4 = await toolOrchestrator.process(
        prompt: 'Send it',
      );
      // ignore: avoid_print
      print('DEBUG TURN 4: isSuccess=${turn4.isSuccess}, speech="${turn4.speechResponse}"');
      expect(turn4.isSuccess, isTrue);
      expect(gmailProvider.sentDraftIds, hasLength(1));
    });

    // -------------------------------------------------------------------------
    // 5. User & Session Isolation
    // -------------------------------------------------------------------------
    test('6. User and Session Isolation: User A cannot see or modify User B drafts', () async {
      await emailManager.createDraft(
        userId: 'user_A',
        recipient: 'boss_A@example.com',
        subject: 'Secret A',
        body: 'Details A',
      );

      await emailManager.createDraft(
        userId: 'user_B',
        recipient: 'boss_B@example.com',
        subject: 'Secret B',
        body: 'Details B',
      );

      final EmailDraft? draftA = emailManager.draftManager.getActiveDraft('user_A');
      final EmailDraft? draftB = emailManager.draftManager.getActiveDraft('user_B');

      expect(draftA, isNotNull);
      expect(draftB, isNotNull);
      expect(draftA!.id, isNot(equals(draftB!.id)));
      expect(draftA.recipient, 'boss_A@example.com');
      expect(draftB.recipient, 'boss_B@example.com');

      // Modifying user A does not touch user B
      await emailManager.updateDraft(
        userId: 'user_A',
        newSubject: 'Modified Secret A',
      );

      expect(emailManager.draftManager.getActiveDraft('user_A')!.subject, 'Modified Secret A');
      expect(emailManager.draftManager.getActiveDraft('user_B')!.subject, 'Secret B');
    });

    // -------------------------------------------------------------------------
    // 6. Truthful Observation Verifier
    // -------------------------------------------------------------------------
    test('7. EmailOperationVerifier truthfully classifies API success, failure, and intent fallback', () {
      // 1. API draft created
      final ObservationResult r1 = EmailOperationVerifier.verify(
        operationId: 'op_1',
        operationResult: EmailOperationResult.success(
          operation: 'create_draft',
          providerDraftId: 'r-gmail-123',
          message: 'Draft created',
        ),
      );
      expect(r1.status, VerificationStatus.success);
      expect(r1.evidenceSource, 'provider_api_draft_created');

      // 2. API draft updated
      final ObservationResult r2 = EmailOperationVerifier.verify(
        operationId: 'op_2',
        expectedDraftId: 'r-gmail-123',
        operationResult: EmailOperationResult.success(
          operation: 'update_draft',
          providerDraftId: 'r-gmail-123',
          message: 'Draft updated',
        ),
      );
      expect(r2.status, VerificationStatus.success);
      expect(r2.evidenceSource, 'provider_api_draft_updated');

      // 3. Draft ID mismatch during update -> Failure
      final ObservationResult r3 = EmailOperationVerifier.verify(
        operationId: 'op_3',
        expectedDraftId: 'r-gmail-123',
        operationResult: EmailOperationResult.success(
          operation: 'update_draft',
          providerDraftId: 'r-gmail-DIFFERENT',
          message: 'Draft updated',
        ),
      );
      expect(r3.status, VerificationStatus.failure);

      // 4. Fallback Intent
      final ObservationResult r4 = EmailOperationVerifier.verify(
        operationId: 'op_4',
        operationResult: const EmailOperationResult(
          isSuccess: true,
          operation: 'create_draft',
          requiresUserAction: true,
          message: 'Prepared email in external app',
        ),
      );
      expect(r4.status, VerificationStatus.requiresUserAction);
      expect(r4.evidenceSource, 'intent_dispatch');

      // 5. Network / API failure
      final ObservationResult r5 = EmailOperationVerifier.verify(
        operationId: 'op_5',
        operationResult: EmailOperationResult.failure(
          operation: 'update_draft',
          message: 'Rate limit exceeded',
        ),
      );
      expect(r5.status, VerificationStatus.failure);
      expect(r5.evidenceSource, 'provider_api_error');
    });

    // -------------------------------------------------------------------------
    // 7. Backward Compatibility Fallback
    // -------------------------------------------------------------------------
    test('8. Intent fallback is used cleanly when no email provider account is connected', () async {
      gmailProvider.isAuthValid = false; // Disconnect provider

      final EmailOperationResult result = await emailManager.createDraft(
        userId: 'unconnected_user',
        recipient: 'friend@example.com',
        subject: 'Catchup',
        body: 'Are you free for lunch?',
      );

      expect(result.requiresUserAction, isTrue);
      expect(result.providerDraftId?.startsWith('intent_'), isTrue);
      expect(platformService.callLog, contains('composeEmail:friend@example.com:Catchup'));

      // ObservationEngine classification
      final ObservationResult obs = ObservationEngine.evaluate(
        operationId: 'op_fb',
        toolName: 'manage_email',
        toolArguments: <String, dynamic>{'action': 'compose', 'recipient': 'friend@example.com'},
        rawResult: result.toJson(),
      );
      expect(obs.status, VerificationStatus.requiresUserAction);
      expect(obs.evidenceSource, 'intent_dispatch');
    });

    // -------------------------------------------------------------------------
    // 8. Architecture-Ready Outlook Provider
    // -------------------------------------------------------------------------
    test('9. OutlookProvider implements EmailProviderInterface with Microsoft Graph specs', () {
      final OutlookProvider outlook = OutlookProvider(tokenManager: tokenManager);
      expect(outlook.providerName, 'outlook');
      expect(outlook, isA<EmailProviderInterface>());
    });
  });
}
