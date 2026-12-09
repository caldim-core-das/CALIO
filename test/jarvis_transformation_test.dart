import 'dart:async';
import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/meaning_resolver.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/models/action_execution_result.dart';
import 'package:online_siribot/features/performance/domain/models/performance_action.dart';
import 'package:online_siribot/features/performance/domain/models/spoken_meaning.dart';
import 'package:online_siribot/features/performance/domain/services/action_dispatcher.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';
import 'package:online_siribot/features/wake_word/data/services/wake_phrase_storage.dart';
import 'package:online_siribot/features/wake_word/domain/models/wake_phrase_config.dart';

class MockJarvisTtsService implements TtsService {
  final List<String> spokenTexts = <String>[];
  final StreamController<bool> _controller = StreamController<bool>.broadcast();
  bool _speaking = false;

  @override
  bool get isSpeaking => _speaking;

  @override
  Stream<bool> get isSpeakingStream => _controller.stream;

  @override
  Future<void> speak(String text) async {
    spokenTexts.add(text);
    _speaking = true;
    _controller.add(true);
  }

  void finishSpeaking() {
    _speaking = false;
    _controller.add(false);
  }

  @override
  Future<void> stop() async {
    _speaking = false;
    _controller.add(false);
  }

  @override
  void dispose() {
    _controller.close();
  }
}

class MockJarvisPlatformActionService implements PlatformActionService {
  final List<String> callLog = <String>[];
  final Map<String, dynamic> lastArgs = <String, dynamic>{};

  @override
  Future<Map<String, dynamic>> openApp({required String appName, String? packageName}) async {
    callLog.add('openApp:$appName');
    return <String, dynamic>{'success': true, 'message': 'Opened $appName'};
  }

  @override
  Future<Map<String, dynamic>> callContact({required String targetName, String? phoneNumber}) async {
    callLog.add('callContact:$targetName');
    lastArgs['callContact'] = <String, dynamic>{'target': targetName, 'number': phoneNumber};
    return <String, dynamic>{'success': true, 'message': 'Opened dialer for $targetName'};
  }

  @override
  Future<Map<String, dynamic>> sendMessage({required String targetName, required String message, String? app}) async {
    callLog.add('sendMessage:$targetName');
    lastArgs['sendMessage'] = <String, dynamic>{'target': targetName, 'message': message, 'app': app};
    return <String, dynamic>{'success': true, 'message': 'Sent message to $targetName'};
  }

  @override
  Future<Map<String, dynamic>> composeEmail({required String recipient, required String subject, required String body, String? app}) async {
    callLog.add('composeEmail:$recipient');
    lastArgs['composeEmail'] = <String, dynamic>{'recipient': recipient, 'subject': subject, 'body': body};
    return <String, dynamic>{'success': true, 'message': 'Prepared email to $recipient in your email app'};
  }

  @override
  Future<Map<String, dynamic>> playMedia({required String mediaQuery, String? app}) async {
    callLog.add('playMedia:$mediaQuery');
    return <String, dynamic>{'success': true, 'message': 'Playing $mediaQuery'};
  }

  @override
  Future<Map<String, dynamic>> controlDevice({required String settingName, Map<String, dynamic>? params}) async {
    callLog.add('controlDevice:$settingName');
    return <String, dynamic>{'success': true, 'message': 'Opened $settingName'};
  }

  @override
  Future<Map<String, dynamic>> setAlarm({required int hour, required int minutes, String? label, bool skipUi = false}) async {
    callLog.add('setAlarm:$hour:$minutes');
    return <String, dynamic>{'success': true, 'message': 'Alarm set for $hour:$minutes'};
  }

  @override
  Future<Map<String, dynamic>> showAlarms() async => <String, dynamic>{'success': true, 'message': 'Opened alarms'};

  @override
  Future<Map<String, dynamic>> searchContacts({required String name}) async {
    callLog.add('searchContacts:$name');
    if (name.toLowerCase().contains('saranya')) {
      return <String, dynamic>{
        'success': true,
        'contacts': <Map<String, String>>[
          <String, String>{'name': 'Saranya', 'phoneNumber': '+919043990252'}
        ],
        'count': 1,
        'message': 'Found 1 contact matching Saranya',
      };
    }
    return <String, dynamic>{'success': true, 'contacts': <Map<String, String>>[], 'count': 0, 'message': 'No contacts found'};
  }

  @override
  Future<Map<String, dynamic>> toggleFlashlight({bool? state}) async => <String, dynamic>{'success': true, 'message': 'Flashlight toggled'};

  @override
  Future<Map<String, dynamic>> setVolume({int? volumePercent, String? stream, int? delta}) async => <String, dynamic>{'success': true, 'message': 'Volume set'};

  @override
  Future<Map<String, dynamic>> setTimer({required int seconds, String? message, bool skipUi = false}) async => <String, dynamic>{'success': true, 'message': 'Timer set'};

  @override
  Future<Map<String, dynamic>> manageCalendar({required String action, String? title, int? startTimeEpochMs, int? endTimeEpochMs}) async => <String, dynamic>{'success': true, 'message': 'Calendar updated'};

  @override
  Future<Map<String, dynamic>> getDeviceStatus() async => <String, dynamic>{'success': true, 'message': 'Battery is at 85%'};

  @override
  Future<Map<String, dynamic>> scheduleReminder({required String id, required String title, required int dueTimeEpochMs}) async => <String, dynamic>{'success': true, 'message': 'Scheduled'};

  @override
  Future<Map<String, dynamic>> cancelReminder({required String id}) async => <String, dynamic>{'success': true, 'message': 'Cancelled'};

  @override
  Future<bool> isAppInstalled(String packageName) async => true;

  @override
  Future<Map<String, dynamic>> controlActiveMedia({required String action}) async =>
      <String, dynamic>{'success': true, 'action': action, 'message': 'Media controlled: $action'};

  @override
  Future<bool> isNotificationAccessGranted() async => true;

  @override
  Future<bool> openNotificationListenerSettings() async => true;

  @override
  Future<Map<String, dynamic>> replyToNotification({required String packageName, required String message}) async =>
      <String, dynamic>{'success': true, 'message': 'Replied to $packageName'};
}

class MockJarvisLlmReasoningService implements LlmReasoningService {
  LlmOrchestrationResult? nextOrchResult;
  LlmReasoningResult? nextQueryResult;

  @override
  Future<LlmOrchestrationResult> orchestrate({
    required String prompt,
    List<Map<String, dynamic>>? tools,
    List<Map<String, dynamic>>? toolResults,
    List<Map<String, String>>? conversationHistory,
    String? persistentMemory,
    String? currentDeviceTime,
    String? model,
  }) async {
    if (nextOrchResult != null) return nextOrchResult!;
    return LlmOrchestrationResult.success(
      content: 'I have processed your request: $prompt',
      model: model ?? 'llama-3.3-70b-versatile',
    );
  }

  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    if (nextQueryResult != null) return nextQueryResult!;
    return LlmReasoningResult.success(
      answer: 'General intelligence answer.',
      model: model ?? 'llama-3.3-70b-versatile',
    );
  }

  @override
  Future<Map<String, dynamic>> searchWeb({
    required String query,
    String? searchType,
  }) async => <String, dynamic>{'success': true, 'results': <dynamic>[]};
}

class MockJarvisWakePhraseStorage implements WakePhraseStorage {
  WakePhraseConfig _config = WakePhraseConfig.jarvis;

  @override
  WakePhraseConfig get activeConfig => _config;

  @override
  Future<WakePhraseConfig> loadConfig({bool reload = false}) async => _config;

  @override
  Future<void> saveConfig(WakePhraseConfig config) async {
    _config = config;
  }

  @override
  Future<void> resetToDefault() async {
    _config = WakePhraseConfig.jarvis;
  }
}

void main() {
  group('Jarvis Transformation Comprehensive Tests', () {
    late MockJarvisTtsService mockTts;
    late MockJarvisPlatformActionService mockPlatform;
    late MockJarvisLlmReasoningService mockLlm;
    late ConversationContextTracker contextTracker;
    late CapabilityRegistry capabilityRegistry;
    late ToolOrchestrator toolOrchestrator;
    late MeaningResolver meaningResolver;
    late ActionDispatcher actionDispatcher;

    setUp(() {
      mockTts = MockJarvisTtsService();
      mockPlatform = MockJarvisPlatformActionService();
      mockLlm = MockJarvisLlmReasoningService();
      contextTracker = ConversationContextTracker();
      capabilityRegistry = CapabilityRegistry(platformService: mockPlatform);
      toolOrchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        llmService: mockLlm,
        contextTracker: contextTracker,
      );
      meaningResolver = MeaningResolver(
        contextTracker: contextTracker,
        toolOrchestrator: toolOrchestrator,
        llmService: mockLlm,
      );
      actionDispatcher = ActionDispatcher(
        platformActionService: mockPlatform,
        contextTracker: contextTracker,
      );
    });

    tearDown(() {
      mockTts.dispose();
    });

    // =========================================================================
    // 1. Wake word & Greeting
    // =========================================================================
    test('1. Default wake word is Jarvis', () {
      final storage = MockJarvisWakePhraseStorage();
      expect(storage.activeConfig.phrase, 'Jarvis');
      expect(storage.activeConfig.id, 'jarvis');
      expect(storage.activeConfig.tokenizedKeyword, contains('JA R VI S'));
    });

    // =========================================================================
    // 2. Sleep Command Handling
    // =========================================================================
    test('2. Natural language sleep commands are accurately identified', () {
      expect(MeaningResolver.isExplicitSleepCommand('Go to sleep'), isTrue);
      expect(MeaningResolver.isExplicitSleepCommand('Jarvis, sleep'), isTrue);
      expect(MeaningResolver.isExplicitSleepCommand('That\'s all, go to sleep'), isTrue);
      expect(MeaningResolver.isExplicitSleepCommand('Stop the active conversation'), isTrue);
      expect(MeaningResolver.isExplicitSleepCommand('Stop listening'), isTrue);
      expect(MeaningResolver.isExplicitSleepCommand('You can sleep now'), isTrue);

      // Ordinary speech containing "sleep" must NOT trigger sleep intent
      expect(MeaningResolver.isExplicitSleepCommand('I am going to sleep late tonight'), isFalse);
      expect(MeaningResolver.isExplicitSleepCommand('How much sleep do I need?'), isFalse);
      expect(MeaningResolver.isExplicitSleepCommand('Track my sleep quality'), isFalse);
    });

    test('2b. Sleep command resolves to IntentType.sleep and PerformanceActionType.sleep', () async {
      final SpokenMeaning meaning = await meaningResolver.interpret('Go to sleep');
      expect(meaning.intent, IntentType.sleep);

      final PerformanceAction action = actionDispatcher.planAction(meaning);
      expect(action.actionType, PerformanceActionType.sleep);

      final ActionExecutionResult res = await actionDispatcher.execute(action);
      expect(res.status, ActionExecutionStatus.success);
      expect(res.platformResult?['isSleep'], isTrue);
    });

    // =========================================================================
    // 3. Centralized Confirmation Gating
    // =========================================================================
    test('3. Consequential tools require explicit user confirmation before executing', () async {
      // Mock LLM returning place_phone_call tool call
      mockLlm.nextOrchResult = const LlmOrchestrationResult.success(
        model: 'llama-3.3-70b-versatile',
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_1',
            name: 'place_phone_call',
            arguments: <String, dynamic>{
              'target_name': 'Saranya',
              'phone_number': '+919043990252',
            },
          ),
        ],
      );

      final ToolOrchestrationOutcome outcome1 = await toolOrchestrator.process(prompt: 'Call Saranya');
      // Must request confirmation and NOT execute immediately!
      expect(outcome1.requiresConfirmation, isTrue);
      expect(outcome1.speechResponse, contains('Saranya'));
      expect(outcome1.speechResponse, contains('+919043990252'));
      expect(mockPlatform.callLog, isEmpty); // Nothing executed yet!
      expect(contextTracker.hasPendingConfirmation, isTrue);

      // User confirms in next turn: "Yes, proceed"
      final ToolOrchestrationOutcome outcome2 = await toolOrchestrator.process(prompt: 'Yes, proceed');
      expect(outcome2.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('callContact:Saranya')); // Executed now!
      expect(contextTracker.hasPendingConfirmation, isFalse);
    });

    test('3b. User rejection cancels pending consequential action safely', () async {
      mockLlm.nextOrchResult = const LlmOrchestrationResult.success(
        model: 'llama-3.3-70b-versatile',
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_2',
            name: 'send_message',
            arguments: <String, dynamic>{
              'target_name': 'Boss',
              'message': 'Running late',
            },
          ),
        ],
      );

      await toolOrchestrator.process(prompt: 'Send message to Boss');
      expect(contextTracker.hasPendingConfirmation, isTrue);

      // User rejects: "No, don't send"
      final ToolOrchestrationOutcome cancelOutcome = await toolOrchestrator.process(prompt: 'No, cancel that');
      expect(cancelOutcome.speechResponse, contains('Cancelled'));
      expect(mockPlatform.callLog, isEmpty); // Not executed!
      expect(contextTracker.hasPendingConfirmation, isFalse);
    });

    // =========================================================================
    // 4. Email Operations Workflow
    // =========================================================================
    test('4. Email capability: compose, read draft, and confirmed send', () async {
      // 1. Compose email tool
      final Map<String, dynamic> composeRes = await capabilityRegistry.executeTool('manage_email', <String, dynamic>{
        'action': 'read_draft',
        'recipient': 'manager@example.com',
        'subject': 'Project Kickoff Update',
        'body': 'We have officially started the new AI initiative.',
      });
      expect(composeRes['success'], isTrue);
      expect(composeRes['action'], 'read_draft');
      expect(composeRes['message'], contains('manager@example.com'));
      expect(composeRes['message'], contains('Project Kickoff Update'));

      // 2. Mock LLM requesting send with confirmation gating
      mockLlm.nextOrchResult = const LlmOrchestrationResult.success(
        model: 'llama-3.3-70b-versatile',
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'email_call_1',
            name: 'manage_email',
            arguments: <String, dynamic>{
              'action': 'send',
              'recipient': 'manager@example.com',
              'subject': 'Project Kickoff Update',
              'body': 'We have officially started the new AI initiative.',
            },
          ),
        ],
      );

      final ToolOrchestrationOutcome outcome = await toolOrchestrator.process(prompt: 'Send the email');
      expect(outcome.requiresConfirmation, isTrue);
      expect(outcome.speechResponse, contains('manager@example.com'));
      expect(mockPlatform.callLog, isEmpty);

      // Confirm
      await toolOrchestrator.process(prompt: 'Yes, send it');
      expect(mockPlatform.callLog, contains('composeEmail:manager@example.com'));
    });

    // =========================================================================
    // 5. Travel Assistance (RedBus)
    // =========================================================================
    test('5. Travel search queries options and launches RedBus truthfully', () async {
      final Map<String, dynamic> travelRes = await capabilityRegistry.executeTool('search_travel_options', <String, dynamic>{
        'source': 'Hosur',
        'destination': 'Madurai',
        'date': 'tomorrow',
        'mode': 'bus',
      });
      expect(travelRes['success'], isTrue);
      expect(travelRes['source'], 'Hosur');
      expect(travelRes['destination'], 'Madurai');
      expect(travelRes['appLaunched'], isTrue);
      expect(travelRes['message'], contains('RedBus'));
      expect(mockPlatform.callLog, contains('openApp:RedBus'));
    });

    // =========================================================================
    // 6. Contextual Multi-Turn Session Tracking
    // =========================================================================
    test('6. Session lifecycle creates isolated sessions and clears on end', () {
      contextTracker.startNewSession('test_session_1');
      expect(contextTracker.isSessionActive, isTrue);
      expect(contextTracker.sessionId, 'test_session_1');

      contextTracker.recordTurn('What is Flutter?', 'Flutter is a UI toolkit.');
      expect(contextTracker.history.length, 1);
      expect(contextTracker.lastUserQuery, 'What is Flutter?');

      contextTracker.endSession();
      expect(contextTracker.isSessionActive, isFalse);
      expect(contextTracker.hasPendingConfirmation, isFalse);
    });

    // =========================================================================
    // 7. General Intelligence & Calculations
    // =========================================================================
    test('7. General intelligence questions are answered conversationally', () async {
      mockLlm.nextOrchResult = const LlmOrchestrationResult.success(
        content: 'Quantum computing uses quantum bits or qubits that can exist in multiple states simultaneously.',
        model: 'llama-3.3-70b-versatile',
      );

      final ToolOrchestrationOutcome outcome = await toolOrchestrator.process(
        prompt: 'Explain quantum computing simply.',
      );
      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('qubits'));
    });
  });
}
