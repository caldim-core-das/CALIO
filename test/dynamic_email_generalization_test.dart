import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/features/email/domain/models/email_draft.dart';
import 'package:online_siribot/features/email/domain/services/email_draft_context_manager.dart';
import 'package:online_siribot/features/email/domain/services/email_draft_manager.dart';
import 'package:online_siribot/features/email/domain/services/email_provider_interface.dart';
import 'package:online_siribot/features/email/domain/services/universal_email_manager.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';

/// Test mock platform service
class MockPlatformService extends Fake implements PlatformActionService {
  final List<Map<String, dynamic>> sentEmails = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> composeEmail({
    required String recipient,
    required String subject,
    required String body,
    String? app,
  }) async {
    final Map<String, dynamic> item = <String, dynamic>{
      'recipient': recipient,
      'subject': subject,
      'body': body,
      'app': app,
    };
    sentEmails.add(item);
    return <String, dynamic>{
      'success': true,
      'message': 'Draft prepared for $recipient',
    };
  }
}

/// Controllable mock Gmail provider for testing API draft persistence
class MockGmailProvider implements EmailProviderInterface {
  final Map<String, EmailDraft> remoteDrafts = <String, EmailDraft>{};
  final List<String> sentDraftIds = <String>[];
  int createCalls = 0;
  int updateCalls = 0;

  @override
  String get providerName => 'gmail';

  @override
  Future<bool> isConnected(String userId) async => true;

  @override
  Future<List<EmailAccount>> getConnectedAccounts(String userId) async {
    return <EmailAccount>[
      EmailAccount(
        email: 'user@gmail.com',
        provider: 'gmail',
        userId: userId,
        connectedAt: DateTime.now(),
      ),
    ];
  }

  @override
  Future<EmailOperationResult> connectAccount(String userId, {Map<String, dynamic>? credentials}) async =>
      EmailOperationResult.success(operation: 'connect', message: 'Connected');

  @override
  Future<EmailOperationResult> disconnectAccount(String userId, String email) async =>
      EmailOperationResult.success(operation: 'disconnect', message: 'Disconnected');

  @override
  Future<EmailOperationResult> createDraft(EmailAccount account, EmailDraft draft) async {
    createCalls++;
    final String id = 'gmail-draft-${DateTime.now().microsecondsSinceEpoch}';
    final EmailDraft created = draft.copyWith(
      id: id,
      provider: 'gmail',
      accountEmail: account.email,
      verificationStatus: 'verified',
    );
    remoteDrafts[id] = created;
    return EmailOperationResult.success(
      operation: 'create_draft',
      draft: created,
      providerDraftId: id,
      message: 'Created Gmail draft $id',
    );
  }

  @override
  Future<EmailOperationResult> getDraft(EmailAccount account, String draftId) async {
    final EmailDraft? d = remoteDrafts[draftId];
    if (d == null) {
      return EmailOperationResult.failure(operation: 'get_draft', message: 'Not found');
    }
    return EmailOperationResult.success(operation: 'get_draft', draft: d, message: 'Retrieved draft');
  }

  @override
  Future<EmailOperationResult> updateDraft(EmailAccount account, String draftId, EmailDraft updatedDraft) async {
    updateCalls++;
    final EmailDraft updated = updatedDraft.copyWith(
      id: draftId,
      provider: 'gmail',
      accountEmail: account.email,
      verificationStatus: 'verified',
    );
    remoteDrafts[draftId] = updated;
    return EmailOperationResult.success(
      operation: 'update_draft',
      draft: updated,
      providerDraftId: draftId,
      message: 'Updated draft $draftId',
    );
  }

  @override
  Future<EmailOperationResult> deleteDraft(EmailAccount account, String draftId) async {
    remoteDrafts.remove(draftId);
    return EmailOperationResult.success(operation: 'delete_draft', providerDraftId: draftId, message: 'Deleted draft');
  }

  @override
  Future<EmailOperationResult> sendDraft(EmailAccount account, String draftId) async {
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
      message: 'Listed drafts',
    );
  }
}

/// Scripted LLM service that supports dynamic planning & responses
class ScriptedDynamicLlmService implements LlmReasoningService {
  final Map<String, String> responses;
  final List<LlmOrchestrationResult> orchestrationQueue;

  ScriptedDynamicLlmService({
    Map<String, String>? responses,
    List<LlmOrchestrationResult>? queue,
  })  : responses = responses ?? <String, String>{},
        orchestrationQueue = queue ?? <LlmOrchestrationResult>[];

  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    final String lower = prompt.toLowerCase();
    for (final MapEntry<String, String> entry in responses.entries) {
      if (lower.contains(entry.key.toLowerCase())) {
        return LlmReasoningResult.success(answer: entry.value);
      }
    }
    return const LlmReasoningResult.success(answer: 'Understood and processed.');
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
    if (orchestrationQueue.isNotEmpty) {
      return orchestrationQueue.removeAt(0);
    }
    return const LlmOrchestrationResult.success(content: 'Understood.');
  }

  @override
  Future<Map<String, dynamic>> searchWeb({required String query, String? searchType}) async =>
      <String, dynamic>{'success': true, 'results': <dynamic>[]};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Jarvis Dynamic Email Engine — Generalization & Intelligence Tests', () {
    late EmailDraftManager draftManager;
    late ConversationContextTracker contextTracker;
    late EmailDraftContextManager draftContextManager;
    late MockPlatformService platformService;
    late MockGmailProvider gmailProvider;
    late UniversalEmailManager emailManager;
    late CapabilityRegistry registry;
    late OperationLedger ledger;

    setUp(() {
      ConversationContextTracker.resetSharedInstance();
      contextTracker = ConversationContextTracker.instance;
      contextTracker.startNewSession('generalization_session');
      draftManager = EmailDraftManager();
      draftContextManager = EmailDraftContextManager(
        contextTracker: contextTracker,
        draftManager: draftManager,
      );
      platformService = MockPlatformService();
      gmailProvider = MockGmailProvider();
      emailManager = UniversalEmailManager(
        draftManager: draftManager,
        contextManager: draftContextManager,
        platformService: platformService,
        initialProviders: <EmailProviderInterface>[gmailProvider],
      );
      registry = CapabilityRegistry(
        platformService: platformService,
        emailManager: emailManager,
      );
      ledger = OperationLedger();
    });

    tearDown(() {
      contextTracker.endSession();
      ConversationContextTracker.resetSharedInstance();
      draftManager.clearAll();
    });

    // -------------------------------------------------------------------------
    // Test 1: Unfamiliar wording — "Elaborate a bit on our progress"
    // -------------------------------------------------------------------------
    test('1. Dynamic body elaboration with unfamiliar phrasing ("Elaborate a bit on our progress")', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedDynamicLlmService(
          responses: <String, String>{
            'elaborate':
                '{"intent": "modify", "target_fields": ["body"], "body": "We have completed the core backend architecture and all 70 unit tests are passing.", "summary": "Elaborated on progress details in the draft body."}',
          },
        ),
      );

      // Setup initial draft
      final EmailOperationResult init = await emailManager.createDraft(
        userId: 'default_user',
        recipient: 'stakeholders@example.com',
        subject: 'Weekly Status',
        body: 'Development is progressing smoothly.',
      );
      expect(init.isSuccess, isTrue);
      final String draftId = init.providerDraftId!;

      contextTracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'send',
          'recipient': 'stakeholders@example.com',
          'subject': 'Weekly Status',
          'body': 'Development is progressing smoothly.',
          'draft_id': draftId,
          'app': 'gmail',
        },
        confirmationPrompt: 'Send draft?',
      );

      // Unfamiliar instruction that was NOT part of any hardcoded list
      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Can you elaborate a bit on our progress in the draft?');

      expect(outcome.isSuccess, isTrue);
      expect(outcome.requiresConfirmation, isTrue);

      final EmailDraft? updated = draftManager.getActiveDraft('default_user');
      expect(updated, isNotNull);
      expect(updated!.id, equals(draftId)); // Same draft ID!
      expect(updated.recipient, equals('stakeholders@example.com')); // Untouched!
      expect(updated.subject, equals('Weekly Status')); // Untouched!
      expect(updated.revision, equals(2));
      expect(gmailProvider.updateCalls, equals(1));
    });

    // -------------------------------------------------------------------------
    // Test 2: Unfamiliar wording — "Tone down the urgency"
    // -------------------------------------------------------------------------
    test('2. Dynamic tone adjustment with unfamiliar phrasing ("Tone down the urgency")', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedDynamicLlmService(
          responses: <String, String>{
            'tone down':
                '{"intent": "modify", "target_fields": ["body"], "body": "I hope you are having a pleasant week. When you get a chance, please take a look at the attached roadmap.", "summary": "Toned down the urgency of the draft body."}',
          },
        ),
      );

      final EmailOperationResult init = await emailManager.createDraft(
        userId: 'default_user',
        recipient: 'team@example.com',
        subject: 'URGENT: Code Freeze Today',
        body: 'You MUST submit all PRs immediately by 2 PM without delay!',
      );
      final String draftId = init.providerDraftId!;

      contextTracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'send',
          'recipient': 'team@example.com',
          'subject': 'URGENT: Code Freeze Today',
          'body': 'You MUST submit all PRs immediately by 2 PM without delay!',
          'draft_id': draftId,
        },
        confirmationPrompt: 'Send draft?',
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Tone down the urgency, make it sound friendly and polite');

      expect(outcome.isSuccess, isTrue);
      expect(outcome.requiresConfirmation, isTrue);

      final EmailDraft? updated = draftManager.getActiveDraft('default_user');
      expect(updated!.id, equals(draftId));
      expect(updated.revision, equals(2));
      expect(updated.body, isNot(contains('MUST submit all PRs immediately')));
    });

    // -------------------------------------------------------------------------
    // Test 3: Structural text removal — "Remove that last sentence"
    // -------------------------------------------------------------------------
    test('3. Structural removal ("Remove that last sentence") alters only target text', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedDynamicLlmService(), // Offline semantic fallback
      );

      final EmailOperationResult init = await emailManager.createDraft(
        userId: 'default_user',
        recipient: 'client@example.com',
        subject: 'Project Handover',
        body: 'The deliverables have been uploaded to Drive. Testing is complete. Also note that Friday is an optional holiday.',
      );
      final String draftId = init.providerDraftId!;

      contextTracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'send',
          'recipient': 'client@example.com',
          'subject': 'Project Handover',
          'body': 'The deliverables have been uploaded to Drive. Testing is complete. Also note that Friday is an optional holiday.',
          'draft_id': draftId,
        },
        confirmationPrompt: 'Send draft?',
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Remove that last sentence');

      expect(outcome.isSuccess, isTrue);
      final EmailDraft? updated = draftManager.getActiveDraft('default_user');
      expect(updated!.id, equals(draftId));
      expect(updated.revision, equals(2));
      expect(updated.body, contains('The deliverables have been uploaded to Drive. Testing is complete.'));
      expect(updated.body, isNot(contains('Friday is an optional holiday')));
    });

    // -------------------------------------------------------------------------
    // Test 4: Targeted fact removal — "Drop the mention of Friday"
    // -------------------------------------------------------------------------
    test('4. Targeted phrase removal ("Drop the mention of Friday")', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedDynamicLlmService(),
      );

      final EmailOperationResult init = await emailManager.createDraft(
        userId: 'default_user',
        recipient: 'director@example.com',
        subject: 'Sprint Schedule',
        body: 'We are completing the sprint this week. The demo will take place on Friday afternoon.',
      );
      final String draftId = init.providerDraftId!;

      contextTracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'send',
          'recipient': 'director@example.com',
          'subject': 'Sprint Schedule',
          'body': 'We are completing the sprint this week. The demo will take place on Friday afternoon.',
          'draft_id': draftId,
        },
        confirmationPrompt: 'Send draft?',
      );

      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Drop the mention of Friday afternoon');

      expect(outcome.isSuccess, isTrue);
      final EmailDraft? updated = draftManager.getActiveDraft('default_user');
      expect(updated!.id, equals(draftId));
      expect(updated.revision, equals(2));
      expect(updated.body, contains('We are completing the sprint this week.'));
      expect(updated.body, isNot(contains('Friday afternoon')));
    });

    // -------------------------------------------------------------------------
    // Test 5: Dynamic Undo with natural phrasing ("Take back that last change")
    // -------------------------------------------------------------------------
    test('5. Dynamic Undo ("Take back that last change") safely restores previous revision', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedDynamicLlmService(),
      );

      final EmailOperationResult init = await emailManager.createDraft(
        userId: 'default_user',
        recipient: 'partner@example.com',
        subject: 'Original Good Subject',
        body: 'Original Clean Body',
      );
      final String draftId = init.providerDraftId!;

      // Apply a modification (Rev 2)
      await emailManager.updateDraft(
        userId: 'default_user',
        newSubject: 'Mistaken Changed Subject',
      );

      final EmailDraft? rev2 = draftManager.getActiveDraft('default_user');
      expect(rev2!.revision, equals(2));
      expect(rev2.subject, equals('Mistaken Changed Subject'));

      contextTracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'send',
          'recipient': 'partner@example.com',
          'subject': 'Mistaken Changed Subject',
          'body': 'Original Clean Body',
          'draft_id': draftId,
        },
        confirmationPrompt: 'Send draft?',
      );

      // Natural undo request
      final ToolOrchestrationOutcome outcome =
          await orchestrator.process(prompt: 'Take back that last change, go back to previous version');

      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('reverted to the previous draft'));

      final EmailDraft? restored = draftManager.getActiveDraft('default_user');
      expect(restored!.id, equals(draftId)); // Same draft ID!
      expect(restored.revision, equals(1)); // Restored revision 1!
      expect(restored.subject, equals('Original Good Subject')); // Restored subject!
      expect(restored.body, equals('Original Clean Body'));
    });

    // -------------------------------------------------------------------------
    // Test 6: Diverse Review Feedback ("Looks great", "That's perfect") NEVER triggers send
    // -------------------------------------------------------------------------
    test('6. Diverse review feedback phrases NEVER trigger send; explicit "Send it" sends', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedDynamicLlmService(),
      );

      final EmailOperationResult init = await emailManager.createDraft(
        userId: 'default_user',
        recipient: 'vp@example.com',
        subject: 'Quarterly Review',
        body: 'Here are the quarterly metrics for review.',
      );
      final String draftId = init.providerDraftId!;

      contextTracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'send',
          'recipient': 'vp@example.com',
          'subject': 'Quarterly Review',
          'body': 'Here are the quarterly metrics for review.',
          'draft_id': draftId,
        },
        confirmationPrompt: 'Send draft?',
      );

      // Review remark 1: "That looks great"
      final ToolOrchestrationOutcome review1 = await orchestrator.process(prompt: 'That looks great');
      expect(review1.isSuccess, isTrue);
      expect(review1.requiresConfirmation, isTrue);
      expect(gmailProvider.sentDraftIds.isEmpty, isTrue); // MUST NOT SEND!

      // Review remark 2: "That's perfect"
      final ToolOrchestrationOutcome review2 = await orchestrator.process(prompt: "That's perfect");
      expect(review2.isSuccess, isTrue);
      expect(review2.requiresConfirmation, isTrue);
      expect(gmailProvider.sentDraftIds.isEmpty, isTrue); // MUST NOT SEND!

      // Review remark 3: "All good"
      final ToolOrchestrationOutcome review3 = await orchestrator.process(prompt: 'All good');
      expect(review3.isSuccess, isTrue);
      expect(review3.requiresConfirmation, isTrue);
      expect(gmailProvider.sentDraftIds.isEmpty, isTrue); // MUST NOT SEND!

      // Now explicit authorization: "Go ahead and send it"
      final ToolOrchestrationOutcome sendOutcome = await orchestrator.process(prompt: 'Go ahead and send it');
      expect(sendOutcome.isSuccess, isTrue);
      expect(gmailProvider.sentDraftIds.length, equals(1)); // SENT!
      expect(gmailProvider.sentDraftIds.first, equals(draftId));
      expect(contextTracker.hasPendingConfirmation, isFalse);
    });

    // -------------------------------------------------------------------------
    // Test 7: Multi-turn modification chain on same draft ID
    // -------------------------------------------------------------------------
    test('7. Multi-turn modification chain maintains draft ID and preserves untouched fields', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedDynamicLlmService(),
      );

      // Turn 1: Initial draft
      final EmailOperationResult init = await emailManager.createDraft(
        userId: 'default_user',
        recipient: 'initial_lead@example.com',
        subject: 'Alpha Release',
        body: 'Alpha testing will begin next Monday.',
      );
      final String draftId = init.providerDraftId!;

      contextTracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'send',
          'recipient': 'initial_lead@example.com',
          'subject': 'Alpha Release',
          'body': 'Alpha testing will begin next Monday.',
          'draft_id': draftId,
        },
        confirmationPrompt: 'Send draft?',
      );

      // Turn 2: Modify subject
      await orchestrator.process(prompt: 'Actually, change the subject to Beta Release');
      EmailDraft? d2 = draftManager.getActiveDraft('default_user');
      expect(d2!.id, equals(draftId));
      expect(d2.revision, equals(2));
      expect(d2.subject, equals('Beta Release')); // Updated
      expect(d2.recipient, equals('initial_lead@example.com')); // Preserved
      expect(d2.body, equals('Alpha testing will begin next Monday.')); // Preserved

      // Turn 3: Modify recipient
      await orchestrator.process(prompt: 'Change recipient to new_lead@example.com');
      EmailDraft? d3 = draftManager.getActiveDraft('default_user');
      expect(d3!.id, equals(draftId));
      expect(d3.revision, equals(3));
      expect(d3.recipient, equals('new_lead@example.com')); // Updated
      expect(d3.subject, equals('Beta Release')); // Preserved
      expect(d3.body, equals('Alpha testing will begin next Monday.')); // Preserved

      // Turn 4: Make body more polite
      await orchestrator.process(prompt: 'Make the email body more polite');
      EmailDraft? d4 = draftManager.getActiveDraft('default_user');
      expect(d4!.id, equals(draftId));
      expect(d4.revision, equals(4));
      expect(d4.recipient, equals('new_lead@example.com')); // Preserved
      expect(d4.subject, equals('Beta Release')); // Preserved
      expect(d4.body, contains('Alpha testing will begin next Monday.'));
      expect(d4.body.toLowerCase(), contains('pleasant day'));

      // Verify Gmail provider was called 3 times for update on the SAME draft ID
      expect(gmailProvider.updateCalls, equals(3));
      expect(gmailProvider.createCalls, equals(1));
    });

    // -------------------------------------------------------------------------
    // Test 8: "Do one correction in that mail" retains pending confirmation and asks for clarification
    // -------------------------------------------------------------------------
    test('8. "Do one correction in that mail" keeps pending confirmation active and prompts for clarification', () async {
      final ToolOrchestrator orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        ledger: ledger,
        contextTracker: contextTracker,
        llmService: ScriptedDynamicLlmService(),
      );

      // Turn 1: Initial draft
      final EmailOperationResult init = await emailManager.createDraft(
        userId: 'default_user',
        recipient: 'manager@example.com',
        subject: 'Weekly Status',
        body: 'Work is in progress.',
      );
      final String draftId = init.providerDraftId!;

      contextTracker.setPendingConfirmation(
        actionName: 'manage_email',
        arguments: <String, dynamic>{
          'action': 'send',
          'recipient': 'manager@example.com',
          'subject': 'Weekly Status',
          'body': 'Work is in progress.',
          'draft_id': draftId,
        },
        confirmationPrompt: 'Send draft?',
      );

      // Turn 2: User says "Do one correction in that mail" without slots
      final ToolOrchestrationOutcome clarifyOutcome = await orchestrator.process(
        prompt: 'Do one correction in that mail',
      );

      expect(clarifyOutcome.isSuccess, isTrue);
      expect(clarifyOutcome.requiresConfirmation, isTrue);
      expect(contextTracker.hasPendingConfirmation, isTrue); // Confirmation MUST NOT be cleared as intent_shift!
      expect(clarifyOutcome.speechResponse.toLowerCase(), contains('change'));

      // Turn 3: User provides the slot: "Change the subject to Sprint Review"
      final ToolOrchestrationOutcome updateOutcome = await orchestrator.process(
        prompt: 'Change the subject to Sprint Review',
      );

      expect(updateOutcome.isSuccess, isTrue);
      expect(updateOutcome.requiresConfirmation, isTrue);
      expect(contextTracker.hasPendingConfirmation, isTrue);

      final EmailDraft? updatedDraft = draftManager.getActiveDraft('default_user');
      expect(updatedDraft!.id, equals(draftId)); // Same draft ID!
      expect(updatedDraft.subject, equals('Sprint Review'));
      expect(updatedDraft.recipient, equals('manager@example.com')); // Preserved
      expect(updatedDraft.body, equals('Work is in progress.')); // Preserved

      // Turn 4: Now user authorizes sending: "Send it"
      final ToolOrchestrationOutcome sendOutcome = await orchestrator.process(prompt: 'Send it');
      expect(sendOutcome.isSuccess, isTrue);
      expect(gmailProvider.sentDraftIds, contains(draftId));
      expect(contextTracker.hasPendingConfirmation, isFalse);
    });
  });
}
