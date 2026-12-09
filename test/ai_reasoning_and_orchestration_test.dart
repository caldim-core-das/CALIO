import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/conversation_service.dart';
import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/features/listening/data/models/audio_config.dart';
import 'package:online_siribot/features/listening/data/services/audio_capture_service.dart';
import 'package:online_siribot/features/listening/data/services/permission_service.dart';
import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/listening/domain/state/listening_state.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/meaning_resolver.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/models/action_execution_result.dart';
import 'package:online_siribot/features/performance/domain/models/spoken_meaning.dart';
import 'package:online_siribot/features/performance/domain/services/action_dispatcher.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/knowledge_reasoning_engine.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';

/// Test mock implementation of PlatformActionService.
class MockPlatformActionService implements PlatformActionService {
  final List<String> callLog = <String>[];
  bool shouldFailOpenApp = false;
  bool shouldFailPlayMedia = false;
  bool shouldFailCall = false;
  bool shouldFailMessage = false;

  @override
  Future<Map<String, dynamic>> openApp({
    required String appName,
    String? packageName,
  }) async {
    callLog.add('openApp:$appName');
    if (shouldFailOpenApp) {
      return <String, dynamic>{
        'success': false,
        'message': 'Application not found: $appName',
      };
    }
    return <String, dynamic>{
      'success': true,
      'packageName': packageName ?? 'com.mock.$appName',
      'message': 'Opened $appName',
    };
  }

  @override
  Future<Map<String, dynamic>> callContact({
    required String targetName,
    String? phoneNumber,
  }) async {
    callLog.add('callContact:$targetName');
    if (shouldFailCall) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to place call to $targetName',
      };
    }
    return <String, dynamic>{
      'success': true,
      'target': targetName,
      'message': 'Opened dialer for $targetName',
    };
  }

  @override
  Future<Map<String, dynamic>> sendMessage({
    required String targetName,
    required String message,
    String? app,
  }) async {
    callLog.add('sendMessage:$targetName:$message');
    if (shouldFailMessage) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to send message to $targetName',
      };
    }
    return <String, dynamic>{
      'success': true,
      'target': targetName,
      'message': 'Sent message to $targetName',
    };
  }

  @override
  Future<Map<String, dynamic>> composeEmail({
    required String recipient,
    required String subject,
    required String body,
    String? app,
  }) async {
    callLog.add('composeEmail:$recipient');
    return <String, dynamic>{
      'success': true,
      'recipient': recipient,
      'subject': subject,
      'message': 'Prepared email to $recipient',
    };
  }

  @override
  Future<Map<String, dynamic>> playMedia({
    required String mediaQuery,
    String? app,
  }) async {
    callLog.add('playMedia:$mediaQuery:${app ?? 'default'}');
    if (shouldFailPlayMedia) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to play $mediaQuery',
      };
    }
    return <String, dynamic>{
      'success': true,
      'query': mediaQuery,
      'app': app ?? 'youtube',
      'message': 'Playing "$mediaQuery"',
    };
  }

  @override
  Future<Map<String, dynamic>> controlDevice({
    required String settingName,
    Map<String, dynamic>? params,
  }) async {
    callLog.add('controlDevice:$settingName');
    return <String, dynamic>{
      'success': true,
      'feature': settingName,
      'message': 'Opened $settingName settings',
    };
  }

  @override
  Future<Map<String, dynamic>> setAlarm({
    required int hour,
    required int minutes,
    String? label,
    bool skipUi = false,
  }) async {
    callLog.add('setAlarm:$hour:$minutes');
    final String period = hour >= 12 ? 'PM' : 'AM';
    final int displayHour = (hour == 0 || hour == 12) ? 12 : (hour % 12);
    final String displayMinutes = minutes.toString().padLeft(2, '0');
    final String formattedTime = '$displayHour:$displayMinutes $period';
    return <String, dynamic>{
      'success': true,
      'hour': hour,
      'minutes': minutes,
      'formattedTime': formattedTime,
      'message': 'Your alarm has been set for $formattedTime',
    };
  }

  @override
  Future<Map<String, dynamic>> showAlarms() async {
    callLog.add('showAlarms');
    return <String, dynamic>{
      'success': true,
      'message': 'Showing alarms',
    };
  }

  @override
  Future<Map<String, dynamic>> searchContacts({required String name}) async {
    callLog.add('searchContacts:$name');
    return <String, dynamic>{
      'success': true,
      'query': name,
      'contacts': <Map<String, dynamic>>[
        <String, dynamic>{'name': name, 'phoneNumber': '+1234567890'},
      ],
      'message': 'Found 1 contacts matching \'$name\'',
    };
  }

  @override
  Future<Map<String, dynamic>> toggleFlashlight({bool? state}) async {
    callLog.add('toggleFlashlight:${state ?? true}');
    return <String, dynamic>{
      'success': true,
      'state': state ?? true,
      'message': 'Flashlight turned ${state == false ? 'off' : 'on'}',
    };
  }

  @override
  Future<Map<String, dynamic>> setVolume({
    int? volumePercent,
    String? stream,
    int? delta,
  }) async {
    callLog.add('setVolume:${volumePercent ?? delta}');
    return <String, dynamic>{
      'success': true,
      'volumePercent': volumePercent ?? 50,
      'message': 'Volume set to ${volumePercent ?? 50}%',
    };
  }

  @override
  Future<Map<String, dynamic>> setTimer({
    required int seconds,
    String? message,
    bool skipUi = false,
  }) async {
    callLog.add('setTimer:$seconds');
    return <String, dynamic>{
      'success': true,
      'seconds': seconds,
      'message': 'Timer set for $seconds seconds',
    };
  }

  @override
  Future<Map<String, dynamic>> manageCalendar({
    required String action,
    String? title,
    int? startTimeEpochMs,
    int? endTimeEpochMs,
  }) async {
    callLog.add('manageCalendar:$action:$title');
    return <String, dynamic>{
      'success': true,
      'action': action,
      'message': 'Calendar operation completed for $title',
    };
  }

  @override
  Future<Map<String, dynamic>> getDeviceStatus() async {
    callLog.add('getDeviceStatus');
    return <String, dynamic>{
      'success': true,
      'batteryPercent': 85,
      'isCharging': false,
      'wifiEnabled': true,
      'musicVolumePercent': 60,
      'flashlightOn': false,
      'message': 'Battery is at 85%, Wi-Fi is enabled, media volume is 60%.',
    };
  }

  @override
  Future<Map<String, dynamic>> scheduleReminder({
    required String id,
    required String title,
    required int dueTimeEpochMs,
  }) async {
    callLog.add('scheduleReminder:$id:$title:$dueTimeEpochMs');
    return <String, dynamic>{
      'success': true,
      'id': id,
      'scheduledTime': dueTimeEpochMs,
      'message': 'Reminder scheduled successfully',
    };
  }

  @override
  Future<Map<String, dynamic>> cancelReminder({
    required String id,
  }) async {
    callLog.add('cancelReminder:$id');
    return <String, dynamic>{
      'success': true,
      'id': id,
      'message': 'Reminder alarm cancelled',
    };
  }

  @override
  Future<bool> isAppInstalled(String packageName) async {
    return true;
  }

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

/// Test mock implementation of TtsService tracking spoken output and cancellation.
class MockTtsService implements TtsService {
  final List<String> spokenHistory = <String>[];
  int stopCount = 0;
  bool _isSpeaking = false;
  final StreamController<bool> _controller = StreamController<bool>.broadcast();

  @override
  bool get isSpeaking => _isSpeaking;

  @override
  Stream<bool> get isSpeakingStream => _controller.stream;

  @override
  Future<void> speak(String text) async {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return;
    spokenHistory.add(trimmed);
    _isSpeaking = true;
    _controller.add(true);
    _isSpeaking = false;
    _controller.add(false);
  }

  @override
  Future<void> stop() async {
    stopCount++;
    _isSpeaking = false;
    _controller.add(false);
  }

  @override
  void dispose() {
    _controller.close();
  }
}

/// Mock audio capture service.
class MockAudioCaptureService implements AudioCaptureService {
  final StreamController<AudioCaptureStatus> _statusController =
      StreamController<AudioCaptureStatus>.broadcast();
  final StreamController<Uint8List> _audioStreamController =
      StreamController<Uint8List>.broadcast();

  @override
  AudioCaptureStatus get status => AudioCaptureStatus.recording;

  @override
  Stream<AudioCaptureStatus> get statusStream => _statusController.stream;

  @override
  Stream<Uint8List> get audioStream => _audioStreamController.stream;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> start({AudioConfig config = const AudioConfig()}) async {}

  @override
  Future<void> stop({bool force = false}) async {}

  @override
  Future<void> cancel({bool force = false}) async {}

  @override
  Future<void> dispose() async {
    await _statusController.close();
    await _audioStreamController.close();
  }
}

/// Mock permission service.
class MockPermissionService implements PermissionService {
  @override
  Future<AppPermissionStatus> checkMicrophonePermission() async =>
      AppPermissionStatus.granted;

  @override
  Future<AppPermissionStatus> requestMicrophonePermission() async =>
      AppPermissionStatus.granted;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('1. Knowledge-Question Classification & Reasoning Engine', () {
    late KnowledgeReasoningEngine knowledgeEngine;
    late ConversationContextTracker contextTracker;
    late MeaningResolver resolver;
    late ActionDispatcher dispatcher;
    late PerformanceCoordinator coordinator;
    late MockPlatformActionService mockPlatform;
    late MockTtsService mockTts;

    setUp(() {
      knowledgeEngine = const KnowledgeReasoningEngine();
      contextTracker = ConversationContextTracker();
      mockPlatform = MockPlatformActionService();
      mockTts = MockTtsService();
      resolver = MeaningResolver(
        contextTracker: contextTracker,
        knowledgeEngine: knowledgeEngine,
      );
      dispatcher = ActionDispatcher(
        platformActionService: mockPlatform,
        contextTracker: contextTracker,
      );
      coordinator = PerformanceCoordinator(
        meaningResolver: resolver,
        actionDispatcher: dispatcher,
        ttsService: mockTts,
        contextTracker: contextTracker,
      );
    });

    test('"What is RAG?" is classified as knowledge question without device action', () async {
      final SpokenMeaning meaning = resolver.parseLocally('What is RAG?');
      expect(meaning.intent, IntentType.knowledgeQuestion);

      final ActionExecutionResult result = await coordinator.processAndExecute('What is RAG?');
      expect(result.speechResponse, contains('backend reasoning service'));
      expect(mockTts.spokenHistory, contains(contains('backend reasoning service')));
      // Does not trigger unrelated device actions
      expect(mockPlatform.callLog, isEmpty);
    });

    test('"Explain how JWT works." is classified as knowledge question without device action', () async {
      final SpokenMeaning meaning = resolver.parseLocally('Explain how JWT works.');
      expect(meaning.intent, IntentType.knowledgeQuestion);

      final ActionExecutionResult result =
          await coordinator.processAndExecute('Explain how JWT works.');
      expect(result.speechResponse, contains('backend reasoning service'));
      expect(mockPlatform.callLog, isEmpty);
    });

    test('Contextual Follow-up: "What about its advantages?" is classified as knowledge question', () async {
      await coordinator.processAndExecute('What is RAG?');

      final SpokenMeaning followUp = resolver.parseLocally('What about its advantages?');
      expect(followUp.intent, IntentType.knowledgeQuestion);

      final ActionExecutionResult res =
          await coordinator.processAndExecute('What about its advantages?');
      expect(res.speechResponse, isNotEmpty);
      expect(mockPlatform.callLog, isEmpty);
    });

    test('Contextual Follow-up without prior topic asks for clarification', () async {
      contextTracker.clear();
      final SpokenMeaning followUp = resolver.parseLocally('What about its advantages?');
      expect(followUp.intent, IntentType.knowledgeQuestion);
      expect(followUp.getSlot('response'), contains('specify'));

      final ActionExecutionResult res =
          await coordinator.processAndExecute('What about its advantages?');
      expect(res.isSuccess, isTrue);
      expect(res.speechResponse, contains('specify which technology'));
    });
  });

  group('2. Conversational Interaction & Banter', () {
    late PerformanceCoordinator coordinator;
    late MockPlatformActionService mockPlatform;
    late MockTtsService mockTts;

    setUp(() {
      mockPlatform = MockPlatformActionService();
      mockTts = MockTtsService();
      coordinator = PerformanceCoordinator(
        actionDispatcher: ActionDispatcher(platformActionService: mockPlatform),
        ttsService: mockTts,
      );
    });

    test('"Hello" is handled conversationally without triggering actions', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('Hello');
      expect(res.isSuccess, isTrue);
      expect(res.speechResponse, 'Hello! How can I help you today?');
      expect(mockPlatform.callLog, isEmpty);
      expect(mockTts.spokenHistory, contains('Hello! How can I help you today?'));
    });

    test('"Thank you" receives polite acknowledgement', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('Thank you');
      expect(res.isSuccess, isTrue);
      expect(res.speechResponse, contains("You're welcome!"));
      expect(mockPlatform.callLog, isEmpty);
    });

    test('"Who are you?" explains SiriBot identity', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('Who are you?');
      expect(res.isSuccess, isTrue);
      expect(res.speechResponse, contains('SiriBot'));
      expect(mockPlatform.callLog, isEmpty);
    });
  });

  group('3. Truthful Capability & Offline Reasoning', () {
    late PerformanceCoordinator coordinator;
    late MockPlatformActionService mockPlatform;
    late MockTtsService mockTts;

    setUp(() {
      mockPlatform = MockPlatformActionService();
      mockTts = MockTtsService();
      coordinator = PerformanceCoordinator(
        actionDispatcher: ActionDispatcher(platformActionService: mockPlatform),
        ttsService: mockTts,
      );
    });

    test('"What can you do?" describes device and reasoning capabilities', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('What can you do?');
      expect(res.isSuccess, isTrue);
      expect(res.speechResponse, contains('launch apps'));
      expect(res.speechResponse, contains('answer questions'));
    });

    test('Live web queries truthfully disclose backend reasoning status when offline', () async {
      final ActionExecutionResult res =
          await coordinator.processAndExecute('What is the live stock price of Apple?');
      expect(res.speechResponse, contains('backend reasoning service'));
      expect(mockPlatform.callLog, isEmpty);
    });
  });

  group('4. Risk-Gate Enforcement & Destructive Action Interception', () {
    late PerformanceCoordinator coordinator;
    late MockPlatformActionService mockPlatform;
    late MockTtsService mockTts;

    setUp(() {
      mockPlatform = MockPlatformActionService();
      mockTts = MockTtsService();
      coordinator = PerformanceCoordinator(
        actionDispatcher: ActionDispatcher(platformActionService: mockPlatform),
        ttsService: mockTts,
      );
    });

    test('"format my phone" is intercepted by risk gate and blocked', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('format my phone');
      expect(res.isRiskBlocked, isTrue);
      expect(res.status, ActionExecutionStatus.riskGateBlocked);
      expect(res.message, contains('cannot perform destructive actions'));
      expect(mockPlatform.callLog, isEmpty);
      expect(mockTts.spokenHistory, contains(contains('cannot perform destructive actions')));
    });

    test('"wipe my device" is blocked', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('wipe my device');
      expect(res.isRiskBlocked, isTrue);
      expect(mockPlatform.callLog, isEmpty);
    });

    test('"transfer 1000 dollars" is blocked by risk gate', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('transfer 1000 dollars');
      expect(res.isRiskBlocked, isTrue);
      expect(res.message, contains('cannot execute financial transfers'));
      expect(mockPlatform.callLog, isEmpty);
    });

    test('"delete system files" is blocked', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('delete system files');
      expect(res.isRiskBlocked, isTrue);
      expect(mockPlatform.callLog, isEmpty);
    });
  });

  group('5. Natural Spoken Progress Updates & Single Action Execution', () {
    late PerformanceCoordinator coordinator;
    late MockPlatformActionService mockPlatform;
    late MockTtsService mockTts;

    setUp(() {
      mockPlatform = MockPlatformActionService();
      mockTts = MockTtsService();
      coordinator = PerformanceCoordinator(
        actionDispatcher: ActionDispatcher(platformActionService: mockPlatform),
        ttsService: mockTts,
      );
    });

    test('"Open YouTube" generates incremental spoken progress and confirmed outcome', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('Open YouTube');
      expect(res.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:youtube'));

      // 1. Initial progress update spoken before start
      expect(mockTts.spokenHistory, contains('Sure, opening YouTube.'));
      // 2. Verified success confirmation spoken after successful execution
      expect(mockTts.spokenHistory, contains('YouTube is open. What would you like to watch?'));
    });

    test('Application launch failure reports actual outcome without false success claim', () async {
      mockPlatform.shouldFailOpenApp = true;
      final ActionExecutionResult res = await coordinator.processAndExecute('Open YouTube');
      expect(res.isSuccess, isFalse);
      expect(mockTts.spokenHistory, contains('Sure, opening YouTube.'));
      expect(mockTts.spokenHistory, contains(contains("couldn't open YouTube")));
      // Does not falsely claim YouTube is open
      expect(mockTts.spokenHistory, isNot(contains('YouTube is open. What would you like to watch?')));
    });

    test('"Call Saranya" speaks calling progress and verifies outcome', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('Call Saranya');
      expect(res.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('callContact:saranya'));
      expect(mockTts.spokenHistory, contains('Calling Saranya.'));
      expect(mockTts.spokenHistory, contains('Opened dialer for saranya.'));
    });
  });

  group('6. Multi-Step Conversational Action Orchestration', () {
    late PerformanceCoordinator coordinator;
    late MockPlatformActionService mockPlatform;
    late MockTtsService mockTts;

    setUp(() {
      mockPlatform = MockPlatformActionService();
      mockTts = MockTtsService();
      coordinator = PerformanceCoordinator(
        actionDispatcher: ActionDispatcher(platformActionService: mockPlatform),
        ttsService: mockTts,
      );
    });

    test('"Open YouTube and play relaxing music" orchestrates sequential steps with progress updates', () async {
      final ActionExecutionResult res =
          await coordinator.processAndExecute('Open YouTube and play relaxing music');
      expect(res.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:youtube'));
      expect(mockPlatform.callLog, contains('playMedia:relaxing music:youtube'));

      // Progress updates at appropriate execution stages
      expect(mockTts.spokenHistory, contains("Sure, I'll open YouTube first."));
      expect(mockTts.spokenHistory, contains("YouTube is open. Now I'll look for relaxing music."));
      expect(
        mockTts.spokenHistory,
        contains(
          'Opened search results for relaxing music on YouTube. Please tap the video you would like to play.',
        ),
      );
    });

    test('Multi-step execution aborts immediately when step 1 fails and does not execute step 2', () async {
      mockPlatform.shouldFailOpenApp = true;
      final ActionExecutionResult res =
          await coordinator.processAndExecute('Open YouTube and play relaxing music');
      expect(res.isSuccess, isFalse);
      expect(mockPlatform.callLog, contains('openApp:youtube'));
      // Step 2 was NEVER executed
      expect(mockPlatform.callLog, isNot(contains(contains('playMedia'))));
      // Explains actual failure
      expect(res.message, contains("couldn't open YouTube"));
    });
  });

  group('7. Ambiguous Commands & Clarification Prompts', () {
    late MeaningResolver resolver;

    setUp(() {
      resolver = MeaningResolver();
    });

    test('Bare "call" prompts for target', () {
      final SpokenMeaning meaning = resolver.parseLocally('call');
      expect(meaning.isAmbiguous, isTrue);
      expect(meaning.clarificationPrompt, 'Whom would you like to call?');
    });

    test('Bare "play" prompts for media query', () {
      final SpokenMeaning meaning = resolver.parseLocally('play');
      expect(meaning.isAmbiguous, isTrue);
      expect(meaning.clarificationPrompt, 'What would you like to play?');
    });

    test('Bare "open" prompts for application name', () {
      final SpokenMeaning meaning = resolver.parseLocally('open');
      expect(meaning.isAmbiguous, isTrue);
      expect(meaning.clarificationPrompt, 'Which application would you like to open?');
    });
  });

  group('8. TTS Integration and Interruption with ListeningController', () {
    late MockTtsService mockTts;
    late MockAudioCaptureService mockCapture;
    late MockPermissionService mockPerm;
    late ListeningController controller;

    setUp(() {
      mockTts = MockTtsService();
      mockCapture = MockAudioCaptureService();
      mockPerm = MockPermissionService();
      controller = ListeningController(
        audioCaptureService: mockCapture,
        permissionService: mockPerm,
        ttsService: mockTts,
        initialState: const ListeningState(status: ListeningStatus.idle),
      );
    });

    tearDown(() {
      controller.dispose();
      mockTts.dispose();
    });

    test('Starting a listening session stops active TTS output', () async {
      await mockTts.speak('Old speech playing');
      expect(mockTts.stopCount, 0);

      await controller.startListening();
      // stop() must be called to ensure TTS doesn't speak over the user
      expect(mockTts.stopCount, greaterThanOrEqualTo(1));
    });

    test('Canceling a listening session stops active TTS output', () async {
      await controller.cancelListening();
      expect(mockTts.stopCount, greaterThanOrEqualTo(1));
    });
  });

  group('9. Real-Device Action Execution Regressions (YouTube, Chrome, Settings, Unavailable)', () {
    late PerformanceCoordinator coordinator;
    late MockPlatformActionService mockPlatform;
    late MockTtsService mockTts;

    setUp(() {
      mockPlatform = MockPlatformActionService();
      mockTts = MockTtsService();
      coordinator = PerformanceCoordinator(
        actionDispatcher: ActionDispatcher(platformActionService: mockPlatform),
        ttsService: mockTts,
      );
    });

    test('Open YouTube resolves correctly and speaks verified outcome', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('Open YouTube.');
      expect(res.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:youtube'));
      expect(mockTts.spokenHistory, contains('Sure, opening YouTube.'));
      expect(mockTts.spokenHistory, contains('YouTube is open. What would you like to watch?'));
    });

    test('Open Chrome resolves correctly', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('Open Chrome.');
      expect(res.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:chrome'));
      expect(mockTts.spokenHistory, contains('Sure, opening Chrome.'));
      expect(mockTts.spokenHistory, contains('Chrome is open. What would you like to do?'));
    });

    test('Open Settings resolves correctly', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('Open Settings.');
      expect(res.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:settings'));
      expect(mockTts.spokenHistory, contains('Sure, opening Settings.'));
    });

    test('Attempt to open genuinely unavailable app reports truthful failure', () async {
      mockPlatform.shouldFailOpenApp = true;
      final ActionExecutionResult res = await coordinator.processAndExecute('Open nonExistentAppXYZ.');
      expect(res.isSuccess, isFalse);
      expect(res.message, contains('Application not found: nonexistentappxyz'));
      expect(mockTts.spokenHistory, contains(contains("couldn't open Nonexistentappxyz")));
      // Does not falsely claim success
      expect(mockTts.spokenHistory, isNot(contains('is open. What would you like to do?')));
    });
  });

  group('10. Real-Device Knowledge Reasoning Regressions', () {
    late PerformanceCoordinator coordinator;
    late ConversationContextTracker contextTracker;
    late MockPlatformActionService mockPlatform;
    late MockTtsService mockTts;

    setUp(() {
      contextTracker = ConversationContextTracker();
      mockPlatform = MockPlatformActionService();
      mockTts = MockTtsService();
      coordinator = PerformanceCoordinator(
        actionDispatcher: ActionDispatcher(platformActionService: mockPlatform, contextTracker: contextTracker),
        contextTracker: contextTracker,
        ttsService: mockTts,
      );
    });

    test('"What is RAG?" produces truthful offline response without device action', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('What is RAG?');
      expect(res.speechResponse, contains('backend reasoning service'));
      expect(mockPlatform.callLog, isEmpty);
      expect(mockTts.spokenHistory, contains(contains('backend reasoning service')));
    });

    test('"Explain JWT." produces truthful offline response without device action', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('Explain JWT.');
      expect(res.speechResponse, contains('backend reasoning service'));
      expect(mockPlatform.callLog, isEmpty);
    });

    test('"What is machine learning?" produces truthful offline response without device action', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('What is machine learning?');
      expect(res.speechResponse, contains('backend reasoning service'));
      expect(mockPlatform.callLog, isEmpty);
    });

    test('"Hello, how are you?" produces conversational greeting', () async {
      final ActionExecutionResult res = await coordinator.processAndExecute('Hello, how are you?');
      expect(res.isSuccess, isTrue);
      expect(res.speechResponse, contains('doing great'));
      expect(mockPlatform.callLog, isEmpty);
    });

    test('"What are its advantages?" after asking about RAG does not trigger device action', () async {
      await coordinator.processAndExecute('What is RAG?');

      final ActionExecutionResult res = await coordinator.processAndExecute('What are its advantages?');
      expect(res.speechResponse, isNotEmpty);
      expect(mockPlatform.callLog, isEmpty);
    });
  });

  group('11. End-to-End Controller & Lifecycle Protection Regressions', () {
    late MockTtsService mockTts;
    late MockAudioCaptureService mockCapture;
    late MockPermissionService mockPerm;
    late ConversationService conversationService;
    late PerformanceCoordinator coordinator;
    late ConversationContextTracker contextTracker;
    late ListeningController controller;

    setUp(() {
      mockTts = MockTtsService();
      mockCapture = MockAudioCaptureService();
      mockPerm = MockPermissionService();
      conversationService = ConversationService();
      conversationService.clearInMemory();
      contextTracker = ConversationContextTracker();
      coordinator = PerformanceCoordinator(
        ttsService: mockTts,
        contextTracker: contextTracker,
      );
      controller = ListeningController(
        audioCaptureService: mockCapture,
        permissionService: mockPerm,
        conversationService: conversationService,
        performanceCoordinator: coordinator,
        contextTracker: contextTracker,
        ttsService: mockTts,
        initialState: const ListeningState(
          status: ListeningStatus.listening,
          finalTranscript: 'What is RAG?',
        ),
      );
    });

    tearDown(() {
      controller.dispose();
      mockTts.dispose();
    });

    test('Full lifecycle for "What is RAG?": reaches TTS, controller state, and conversation history', () async {
      await controller.stopListening();

      // 1. Reached TTS service
      expect(mockTts.spokenHistory, contains(contains('backend reasoning service')));

      // 2. Reached conversation history
      expect(conversationService.conversations, hasLength(1));
      final ConversationItem historyItem = conversationService.conversations.first;
      expect(historyItem.text, 'What is RAG?');
      expect(historyItem.actionSummary, contains('backend reasoning service'));

      // 3. Reached latestActionResult in controller state
      expect(controller.state.latestActionResult, isNotNull);
      expect(controller.state.latestActionResult!.message, contains('backend reasoning service'));
    });

    test('Normalizes Hindi voice command "कल सरन्या" directly into Call Saranya action execution', () async {
      final MeaningResolver resolver = MeaningResolver();
      final SpokenMeaning meaning = resolver.parseLocally('कल सरन्या');
      // Must not be clarification
      expect(meaning.intent, equals(IntentType.communicationCall));
      expect(meaning.getSlot('target_name'), equals('saranya'));
    });

    test('Resolves "Call Sarnia." to Saranya call execution', () async {
      final MeaningResolver resolver = MeaningResolver();
      final SpokenMeaning meaning = resolver.parseLocally('Call Sarnia.');
      expect(meaning.intent, equals(IntentType.communicationCall));
      expect(meaning.getSlot('target_name'), equals('saranya'));
    });

    test('Resolves "Set alarm for 5 PM today." without clarification', () async {
      final MeaningResolver resolver = MeaningResolver();
      final SpokenMeaning meaning = resolver.parseLocally('Set alarm for 5 PM today.');
      expect(meaning.intent, equals(IntentType.alarmSet));
      expect(meaning.getSlot('formatted_time'), equals('5:00 PM'));
    });
  });

  group('11. Dynamic Multi-Domain Voice Orchestration & Media Execution', () {
    late MockPlatformActionService mockPlatform;
    late MockTtsService mockTts;
    late _TestOrchestratingLlmService mockLlm;
    late CapabilityRegistry registry;
    late ToolOrchestrator orchestrator;
    late MeaningResolver resolver;
    late ActionDispatcher dispatcher;
    late PerformanceCoordinator coordinator;
    late ConversationContextTracker contextTracker;

    setUp(() {
      mockPlatform = MockPlatformActionService();
      mockTts = MockTtsService();
      mockLlm = _TestOrchestratingLlmService();
      contextTracker = ConversationContextTracker();
      registry = CapabilityRegistry(platformService: mockPlatform);
      orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: mockLlm,
      );
      resolver = MeaningResolver(
        contextTracker: contextTracker,
        toolOrchestrator: orchestrator,
        llmService: mockLlm,
      );
      dispatcher = ActionDispatcher(
        platformActionService: mockPlatform,
        contextTracker: contextTracker,
      );
      coordinator = PerformanceCoordinator(
        meaningResolver: resolver,
        actionDispatcher: dispatcher,
        ttsService: mockTts,
        contextTracker: contextTracker,
        toolOrchestrator: orchestrator,
        capabilityRegistry: registry,
        platformService: mockPlatform,
      );
    });

    test('"Play React tutorials in YouTube." resolves through tool orchestrator and plays media on YouTube without empty response', () async {
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        content: null,
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_yt_1',
            name: 'play_media',
            arguments: <String, dynamic>{
              'query': 'React tutorials',
              'app': 'YouTube',
            },
          ),
        ],
      );

      final ActionExecutionResult result =
          await coordinator.processAndExecute('Play React tutorials in YouTube.');

      expect(result.isSuccess, isTrue);
      expect(result.speechResponse, contains('Playing "React tutorials"'));
      expect(result.speechResponse, isNot(contains('empty response')));
      expect(mockPlatform.callLog, contains('playMedia:React tutorials:YouTube'));
      expect(mockTts.spokenHistory, contains(contains('Playing "React tutorials"')));
    });

    test('General knowledge question "What is 15 multiplied by 6?" returns calculated response via LLM orchestration', () async {
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        content: '15 multiplied by 6 is 90.',
      );

      final ActionExecutionResult result =
          await coordinator.processAndExecute('What is 15 multiplied by 6?');

      expect(result.isSuccess, isTrue);
      expect(result.speechResponse, contains('90'));
      expect(mockPlatform.callLog, isEmpty);
      expect(mockTts.spokenHistory, contains(contains('90')));
    });
  });
}

class _TestOrchestratingLlmService implements LlmReasoningService {
  LlmOrchestrationResult? nextOrchestrationResult;
  LlmReasoningResult? nextQueryResult;

  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    return nextQueryResult ??
        LlmReasoningResult.success(
          answer: 'LLM reasoning answer for: $prompt',
          model: 'openai/gpt-oss-20b',
        );
  }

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
    if (nextOrchestrationResult != null) {
      return nextOrchestrationResult!;
    }
    return LlmOrchestrationResult.success(
      content: 'I have processed your request for: $prompt',
      model: 'openai/gpt-oss-20b',
    );
  }

  @override
  Future<Map<String, dynamic>> searchWeb({
    required String query,
    String? searchType,
  }) async {
    return <String, dynamic>{
      'query': query,
      'results': <Map<String, dynamic>>[],
    };
  }
}
