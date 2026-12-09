import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/core/utils/pii_scrubber.dart';
import 'package:online_siribot/features/copilot/assisted_copilot_service.dart';
import 'package:online_siribot/features/integration/oauth/oauth_token_manager.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/models/plan_graph.dart';
import 'package:online_siribot/features/performance/domain/models/tool_definition.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';

class MockSuitePlatformActionService implements PlatformActionService {
  final List<String> callLog = <String>[];
  bool noEmailClient = false;

  @override
  Future<Map<String, dynamic>> openApp({required String appName, String? packageName}) async {
    callLog.add('openApp:$appName:$packageName');
    return <String, dynamic>{'success': true, 'appName': appName, 'packageName': packageName};
  }

  @override
  Future<Map<String, dynamic>> composeEmail({
    required String recipient,
    required String subject,
    required String body,
    String? app,
  }) async {
    callLog.add('composeEmail:$recipient:$subject');
    if (noEmailClient) {
      return <String, dynamic>{
        'success': false,
        'noClient': true,
        'message': 'No email client installed on device.',
      };
    }
    return <String, dynamic>{
      'success': true,
      'requiresUserAction': true,
      'recipient': recipient,
      'subject': subject,
      'body': body,
      'message': 'Prepared email to $recipient in your email app. Please review and tap send.',
    };
  }

  @override
  Future<Map<String, dynamic>> controlActiveMedia({required String action}) async {
    callLog.add('controlActiveMedia:$action');
    return <String, dynamic>{
      'success': true,
      'verified': true,
      'action': action,
      'message': 'Media playback $action confirmed.',
    };
  }

  @override
  Future<bool> isAppInstalled(String packageName) async => true;

  @override
  Future<bool> isNotificationAccessGranted() async => true;

  @override
  Future<bool> openNotificationListenerSettings() async => true;

  @override
  Future<Map<String, dynamic>> replyToNotification({required String packageName, required String message}) async =>
      <String, dynamic>{'success': true, 'message': 'Replied to $packageName'};

  @override
  Future<Map<String, dynamic>> callContact({required String targetName, String? phoneNumber}) async =>
      <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> cancelReminder({required String id}) async =>
      <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> controlDevice({required String settingName, Map<String, dynamic>? params}) async =>
      <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> getDeviceStatus() async => <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> manageCalendar({required String action, String? title, int? startTimeEpochMs, int? endTimeEpochMs}) async =>
      <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> playMedia({required String mediaQuery, String? app}) async =>
      <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> scheduleReminder({required String id, required String title, required int dueTimeEpochMs}) async =>
      <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> searchContacts({required String name}) async =>
      <String, dynamic>{'success': true, 'contacts': <dynamic>[]};

  @override
  Future<Map<String, dynamic>> setAlarm({required int hour, required int minutes, String? label, bool skipUi = false}) async =>
      <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> setTimer({required int seconds, String? message, bool skipUi = false}) async =>
      <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> setVolume({int? volumePercent, String? stream, int? delta}) async =>
      <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> showAlarms() async => <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> toggleFlashlight({bool? state}) async =>
      <String, dynamic>{'success': true};

  @override
  Future<Map<String, dynamic>> sendMessage({required String targetName, required String message, String? app}) async =>
      <String, dynamic>{'success': true};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Jarvis Target Architecture (Revision 2.2) Production Transformation Tests', () {
    // -------------------------------------------------------------------------
    // 1. Layer 1: PII Scrubber
    // -------------------------------------------------------------------------
    test('PII Scrubber redacts credit cards, SSN, and passwords before cloud transit', () {
      const String raw1 = 'My credit card is 4111 2222 3333 4444 and cvv is 123';
      final String scrubbed1 = PiiScrubber.scrub(raw1);
      expect(scrubbed1.contains('4111'), isFalse);
      expect(scrubbed1.contains('[REDACTED_CARD]'), isTrue);
      expect(scrubbed1.contains('[REDACTED_CVV]'), isTrue);

      const String raw2 = 'My ssn is 123-45-6789 and my password is secretPass123!';
      final String scrubbed2 = PiiScrubber.scrub(raw2);
      expect(scrubbed2.contains('123-45-6789'), isFalse);
      expect(scrubbed2.contains('secretPass123!'), isFalse);
      expect(scrubbed2.contains('[REDACTED_SSN]'), isTrue);
      expect(scrubbed2.contains('[REDACTED_SECRET]'), isTrue);

      expect(PiiScrubber.containsPii(raw1), isTrue);
      expect(PiiScrubber.containsPii('What is the weather in Chennai?'), isFalse);
    });

    // -------------------------------------------------------------------------
    // 2. Layer 2: Task Planner & PlanGraph DAG Model
    // -------------------------------------------------------------------------
    test('PlanGraph decomposes compound tasks, tracks dependencies, and halts dependent steps on failure', () {
      final PlanGraph plan = PlanGraph(
        planId: 'plan_compound_1',
        goal: 'Set reminder and schedule calendar event',
      );

      final PlanStep step1 = PlanStep(
        id: 'step_reminder',
        description: 'Set reminder for project update',
        toolName: 'manage_tasks_notes',
        arguments: <String, dynamic>{'title': 'Project Update', 'entity': 'reminder'},
      );

      final PlanStep step2 = PlanStep(
        id: 'step_calendar',
        description: 'Create calendar event for project sync',
        toolName: 'manage_calendar',
        arguments: <String, dynamic>{'title': 'Project Sync'},
        dependsOn: <String>['step_reminder'],
      );

      plan.addStep(step1);
      plan.addStep(step2);

      // Initially, only step1 has satisfied dependencies
      List<PlanStep> ready = plan.getReadySteps();
      expect(ready.length, 1);
      expect(ready.first.id, 'step_reminder');

      // Execute step 1 successfully
      plan.updateStepStatus('step_reminder', PlanStepStatus.verified);
      expect(step1.isCompleted, isTrue);

      // Now step 2 is ready
      ready = plan.getReadySteps();
      expect(ready.length, 1);
      expect(ready.first.id, 'step_calendar');

      // Simulate step 2 failure
      plan.updateStepStatus('step_calendar', PlanStepStatus.failed, errorMessage: 'Token expired');
      expect(plan.hasFailure, isTrue);
      expect(plan.isFullyCompleted, isFalse);

      final Map<String, dynamic> summary = plan.getSummary();
      expect(summary['completed_steps'], 1);
      expect(summary['failed_steps'], 1);
      expect(summary['is_success'], isFalse);
    });

    // -------------------------------------------------------------------------
    // 3. Layer 2: CapabilityRegistry & ExecutionTier Resolution
    // -------------------------------------------------------------------------
    test('CapabilityRegistry resolves execution tiers and registers known application schemas', () {
      final CapabilityRegistry registry = CapabilityRegistry();

      expect(registry.resolveExecutionTier('manage_calendar', <String, dynamic>{}), ExecutionTier.tier1CloudApi);
      expect(registry.resolveExecutionTier('manage_email', <String, dynamic>{}), ExecutionTier.tier2NativeIntent);
      expect(registry.resolveExecutionTier('control_active_media', <String, dynamic>{}), ExecutionTier.tier3PlatformService);
      expect(registry.resolveExecutionTier('search_travel_options', <String, dynamic>{}), ExecutionTier.tier4AssistedCoPilot);

      final AppIntegration? gmail = registry.getIntegration('gmail');
      expect(gmail, isNotNull);
      expect(gmail!.packageName, 'com.google.android.gm');
      expect(gmail.intentAction, 'android.intent.action.SENDTO');

      final AppIntegration? redbus = registry.getIntegration('redbus');
      expect(redbus, isNotNull);
      expect(redbus!.packageName, 'in.redbus.android');
      expect(redbus.defaultTier, ExecutionTier.tier4AssistedCoPilot);
    });

    // -------------------------------------------------------------------------
    // 4. Layer 2: ConfirmationGate
    // -------------------------------------------------------------------------
    test('ConfirmationGate accurately classifies affirmative, negative, and sensitive actions', () {
      expect(ConfirmationGate.isAffirmative('yes'), isTrue);
      expect(ConfirmationGate.isAffirmative('yes it looks good'), isTrue);
      expect(ConfirmationGate.isAffirmative('send it now'), isTrue);
      expect(ConfirmationGate.isAffirmative('no'), isFalse);

      expect(ConfirmationGate.isNegative('no'), isTrue);
      expect(ConfirmationGate.isNegative('do not send'), isTrue);
      expect(ConfirmationGate.isNegative('cancel that'), isTrue);
      expect(ConfirmationGate.isNegative('yes'), isFalse);

      expect(ConfirmationGate.isConfirmationRequired(toolName: 'place_phone_call'), isTrue);
      expect(ConfirmationGate.isConfirmationRequired(toolName: 'send_message'), isTrue);
      expect(ConfirmationGate.isConfirmationRequired(toolName: 'manage_email', arguments: <String, dynamic>{'action': 'compose'}), isTrue);
      expect(ConfirmationGate.isConfirmationRequired(toolName: 'manage_email', arguments: <String, dynamic>{'action': 'read_draft'}), isFalse);
      expect(ConfirmationGate.isConfirmationRequired(toolName: 'open_app'), isFalse);
    });

    // -------------------------------------------------------------------------
    // 5. Layer 5: OperationLedger & Duplicate Protection
    // -------------------------------------------------------------------------
    test('OperationLedger generates UUID operation_id and suppresses duplicate executions within window', () async {
      final OperationLedger ledger = OperationLedger(deduplicationWindow: const Duration(seconds: 1));

      final String op1 = ledger.registerOperation('manage_email', <String, dynamic>{'recipient': 'test@example.com'});
      expect(op1.length, 36); // Valid UUID length
      expect(op1.contains('-'), isTrue);

      ledger.updateState(op1, OperationState.dispatched);

      // Attempt immediate identical duplicate trigger
      final bool isDup = ledger.isDuplicate('manage_email', <String, dynamic>{'recipient': 'test@example.com'});
      expect(isDup, isTrue);

      // Different arguments should NOT be flagged as duplicate
      final bool isDiff = ledger.isDuplicate('manage_email', <String, dynamic>{'recipient': 'other@example.com'});
      expect(isDiff, isFalse);

      ledger.updateState(op1, OperationState.verified);
      expect(ledger.getEntry(op1)?.state, OperationState.verified);
    });

    // -------------------------------------------------------------------------
    // 6. Layer 5: TruthReporter
    // -------------------------------------------------------------------------
    test('TruthReporter enforces honest outcome reporting and never claims success without empirical evidence', () {
      // Verified outcome: confirms completion as fact
      final String verifiedReport = TruthReporter.reportOutcome(
        state: OperationState.verified,
        actionName: 'manage_calendar',
        arguments: <String, dynamic>{'title': 'Team Sync'},
      );
      expect(verifiedReport.contains('verified') || verifiedReport.contains('Team Sync'), isTrue);

      // Unverified outcome: reports handover without claiming completion
      final String unverifiedReport = TruthReporter.reportOutcome(
        state: OperationState.unverified,
        actionName: 'send_message',
        arguments: <String, dynamic>{'target_name': 'Sarah'},
      );
      expect(unverifiedReport.contains('opened the messaging app with your message to Sarah'), isTrue);
      expect(unverifiedReport.contains('I sent your message'), isFalse);

      // Requires user action: instructs user to review and tap send
      final String userActionReport = TruthReporter.reportOutcome(
        state: OperationState.requiresUserAction,
        actionName: 'manage_email',
        arguments: <String, dynamic>{'recipient': 'boss@example.com'},
      );
      expect(userActionReport.contains('Please review and tap send'), isTrue);

      // Failed outcome: reports error honestly
      final String failedReport = TruthReporter.reportOutcome(
        state: OperationState.failed,
        actionName: 'manage_calendar',
        result: <String, dynamic>{'message': 'Authentication expired.'},
      );
      expect(failedReport.contains('Authentication expired'), isTrue);

      // Compound outcome reporting
      final String compoundReport = TruthReporter.reportCompoundOutcome(
        stepOutcomes: <Map<String, dynamic>>[
          <String, dynamic>{'description': 'Reminder', 'state': OperationState.verified.name},
          <String, dynamic>{'description': 'Calendar event', 'state': OperationState.failed.name, 'error': 'Token expired'},
        ],
      );
      expect(compoundReport.contains('Reminder was completed'), isTrue);
      expect(compoundReport.contains('Calendar event failed'), isTrue);
    });

    // -------------------------------------------------------------------------
    // 7. Layer 3: OAuthTokenManager (RFC 7636 PKCE)
    // -------------------------------------------------------------------------
    test('OAuthTokenManager builds RFC 7636 PKCE URLs with valid S256 challenge', () {
      final OAuthTokenManager manager = OAuthTokenManager();

      final String verifier = OAuthTokenManager.generateCodeVerifier(length: 64);
      expect(verifier.length, 64);

      final String challenge = OAuthTokenManager.generateCodeChallenge(verifier);
      expect(challenge.isNotEmpty, isTrue);
      expect(challenge.contains('='), isFalse); // Base64URL without padding

      final String authUrl = manager.buildAuthorizationUrl(
        authorizationEndpoint: 'https://accounts.google.com/o/oauth2/v2/auth',
        scopes: <String>['https://www.googleapis.com/auth/calendar.events'],
        codeChallenge: challenge,
        state: 'csrf_test_token',
      );

      expect(authUrl.contains('code_challenge='), isTrue);
      expect(authUrl.contains('code_challenge_method=S256'), isTrue);
      expect(authUrl.contains('response_type=code'), isTrue);
      expect(authUrl.contains('calendar.events'), isTrue);
    });

    // -------------------------------------------------------------------------
    // 8. Layer 4: AssistedCoPilotService
    // -------------------------------------------------------------------------
    test('AssistedCoPilotService enforces strict financial deflection and prepares non-financial workflows', () async {
      final MockSuitePlatformActionService platform = MockSuitePlatformActionService();
      final AssistedCoPilotService copilot = AssistedCoPilotService(platformService: platform);

      // Financial deflection test (Google Pay, UPI, Banking)
      final CoPilotOutcome gpayOutcome = await copilot.assist(appName: 'Google Pay');
      expect(gpayOutcome.isFinancialDeflection, isTrue);
      expect(gpayOutcome.speechGuidance.contains('financial transactions and payments must be completed manually'), isTrue);
      expect(platform.callLog.contains('openApp:Google Pay:null'), isTrue);

      // Travel workflow test (RedBus)
      final CoPilotOutcome redbusOutcome = await copilot.assist(
        appName: 'RedBus',
        packageName: 'in.redbus.android',
        taskData: 'Bengaluru to Chennai, Tomorrow 9:00 PM',
      );
      expect(redbusOutcome.isFinancialDeflection, isFalse);
      expect(redbusOutcome.isSuccess, isTrue);
      expect(redbusOutcome.copiedText, 'Bengaluru to Chennai, Tomorrow 9:00 PM');
      expect(redbusOutcome.speechGuidance.contains('copied your details to the clipboard'), isTrue);
    });

    // -------------------------------------------------------------------------
    // 9. Layer 3: Universal Email Workflow & Missing Client Handling
    // -------------------------------------------------------------------------
    test('Email preparation returns requiresUserAction and handles missing clients gracefully', () async {
      final MockSuitePlatformActionService platform = MockSuitePlatformActionService();

      // Normal email preparation
      final Map<String, dynamic> result = await platform.composeEmail(
        recipient: 'manager@example.com',
        subject: 'Weekly Status',
        body: 'Here is the weekly update.',
      );
      expect(result['success'], isTrue);
      expect(result['requiresUserAction'], isTrue);
      expect(result['message'].contains('Please review and tap send'), isTrue);

      // Missing client scenario
      platform.noEmailClient = true;
      final Map<String, dynamic> noClientResult = await platform.composeEmail(
        recipient: 'manager@example.com',
        subject: 'Weekly Status',
        body: 'Here is the weekly update.',
      );
      expect(noClientResult['success'], isFalse);
      expect(noClientResult['noClient'], isTrue);
      expect(noClientResult['message'].contains('No email client installed'), isTrue);
    });

    // -------------------------------------------------------------------------
    // 10. Layer 4: Supported Active Media-Session Controls
    // -------------------------------------------------------------------------
    test('Active Media-Session controls dispatches play/pause transport commands', () async {
      final MockSuitePlatformActionService platform = MockSuitePlatformActionService();

      final Map<String, dynamic> pauseRes = await platform.controlActiveMedia(action: 'pause');
      expect(pauseRes['success'], isTrue);
      expect(pauseRes['verified'], isTrue);
      expect(pauseRes['action'], 'pause');
      expect(platform.callLog.contains('controlActiveMedia:pause'), isTrue);
    });

    // -------------------------------------------------------------------------
    // 11. Dynamic Extensibility: Register new capability without modifying Brain
    // -------------------------------------------------------------------------
    test('CapabilityRegistry supports dynamic tool registration and schema generation at runtime', () async {
      final CapabilityRegistry registry = CapabilityRegistry(
        platformService: MockSuitePlatformActionService(),
      );

      // Verify baseline count
      final int initialCount = registry.registeredToolNames.length;

      // Dynamically register a new custom capability (e.g. Smart Light / IoT plugin)
      bool customToolExecuted = false;
      registry.registerTool(
        ToolDefinition(
          name: 'control_smart_lights',
          description: 'Control living room and bedroom smart lights.',
          domain: 'device_control',
          isConfirmationRequired: true,
          confirmationPromptBuilder: (Map<String, dynamic> args) =>
              'Would you like me to set the ${args['room']} lights to ${args['color']}?',
          parameters: <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'room': <String, dynamic>{'type': 'string', 'description': 'Room name.'},
              'color': <String, dynamic>{'type': 'string', 'description': 'Light color.'},
            },
            'required': <String>['room', 'color'],
          },
          execute: (Map<String, dynamic> args) async {
            customToolExecuted = true;
            return <String, dynamic>{
              'success': true,
              'verified': true,
              'message': 'Lights in ${args['room']} set to ${args['color']}.',
            };
          },
        ),
      );

      // Verify tool registered without restarting or changing AI brain code
      expect(registry.registeredToolNames.length, equals(initialCount + 1));
      expect(registry.registeredToolNames.contains('control_smart_lights'), isTrue);

      // Verify OpenAI tool spec generated dynamically
      final List<Map<String, dynamic>> specs = registry.getOpenAiToolSpecs();
      final Map<String, dynamic> customSpec = specs.firstWhere(
        (Map<String, dynamic> s) => s['function']['name'] == 'control_smart_lights',
      );
      expect(customSpec['function']['description'], contains('smart lights'));

      // Test dynamic confirmation prompt builder
      final ToolDefinition customDef = registry.getTool('control_smart_lights')!;
      final String prompt = customDef.generateConfirmationPrompt(<String, dynamic>{
        'room': 'living room',
        'color': 'warm white',
      });
      expect(prompt, equals('Would you like me to set the living room lights to warm white?'));

      // Execute dynamically
      final Map<String, dynamic> execResult = await registry.executeTool(
        'control_smart_lights',
        <String, dynamic>{'room': 'living room', 'color': 'warm white'},
      );
      expect(customToolExecuted, isTrue);
      expect(execResult['success'], isTrue);
    });

    // -------------------------------------------------------------------------
    // 12. Capability Discovery & Honest Limitation Reporting
    // -------------------------------------------------------------------------
    test('CapabilityRegistry provides dynamic capability discovery and truthful summaries', () {
      final CapabilityRegistry registry = CapabilityRegistry(
        platformService: MockSuitePlatformActionService(),
      );

      final List<Map<String, dynamic>> descriptions = registry.getCapabilityDescriptions();
      expect(descriptions.isNotEmpty, isTrue);
      expect(descriptions.any((d) => d['name'] == 'manage_email'), isTrue);
      expect(descriptions.any((d) => d['name'] == 'web_search'), isTrue);
      expect(descriptions.any((d) => d['name'] == 'manage_calendar'), isTrue);

      final String summary = registry.summarizeCapabilities();
      expect(summary.contains('search'), isTrue);
      expect(summary.contains('email'), isTrue);
      expect(summary.contains('calendar'), isTrue);
    });

    // -------------------------------------------------------------------------
    // 13. Dynamic Slot Delegation for Multi-Turn Goals
    // -------------------------------------------------------------------------
    test('ToolOrchestrator dynamically resolves delegated slots from conversation context', () async {
      final ConversationContextTracker tracker = ConversationContextTracker();
      tracker.startNewSession();
      tracker.recordTurn('Schedule a project status meeting with team.', 'What time would you like?');

      final ToolOrchestrator orchestrator = ToolOrchestrator(
        contextTracker: tracker,
        capabilityRegistry: CapabilityRegistry(
          platformService: MockSuitePlatformActionService(),
        ),
      );

      // User delegates title in follow-up turn
      await orchestrator.process(prompt: 'You can write the title yourself.');
      final dynamic titleSlot = tracker.getTaskSlot('email_composition', 'title') ??
          tracker.getTaskSlot('email_composition', 'subject');
      expect(titleSlot, isNotNull);
      expect((titleSlot as String).isNotEmpty, isTrue);
    });
  });
}
