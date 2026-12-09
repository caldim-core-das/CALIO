import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/conversation_service.dart';
import 'package:online_siribot/features/listening/data/models/audio_config.dart';
import 'package:online_siribot/features/listening/data/services/audio_capture_service.dart';
import 'package:online_siribot/features/listening/data/services/permission_service.dart';
import 'package:online_siribot/features/listening/data/services/wake_word_service.dart';
import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/listening/domain/state/listening_state.dart';
import 'package:online_siribot/features/performance/data/services/meaning_resolver.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/models/action_execution_result.dart';
import 'package:online_siribot/features/performance/domain/models/performance_action.dart';
import 'package:online_siribot/features/performance/domain/models/spoken_meaning.dart';
import 'package:online_siribot/features/performance/domain/services/action_dispatcher.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';
import 'package:online_siribot/features/wake_word/domain/models/wake_phrase_config.dart';

/// Test mock implementation of PlatformActionService for deterministic testing.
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
      'message': 'Opened alarms',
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

class MockWakeWordService implements WakeWordService {
  @override
  bool get isInitialized => true;

  @override
  WakePhraseConfig get activeWakePhrase => WakePhraseConfig.three;

  @override
  Stream<String> get wakeWordStream => const Stream<String>.empty();

  @override
  Future<void> initialize() async {}

  @override
  void pause() {}

  @override
  void processAudio(Uint8List pcmBytes) {}

  @override
  void reset() {}

  @override
  void resume() {}

  @override
  Future<void> updateWakePhrase(WakePhraseConfig newPhrase) async {}

  @override
  Future<void> dispose() async {}
}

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

  group('1. SpokenMeaning Domain Model Tests', () {
    test('JSON serialization & deserialization preserves all fields', () {
      final SpokenMeaning meaning = SpokenMeaning(
        rawText: 'open youtube and play Tamil songs',
        intent: IntentType.mediaPlay,
        intentConfidence: 0.95,
        slots: const <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: 'youtube'),
          'media_query': MeaningSlot(key: 'media_query', value: 'Tamil songs'),
        },
        executionNotes: 'Sequential playback',
      );

      final Map<String, dynamic> json = meaning.toJson();
      expect(json['intent'], 'mediaPlay');
      expect(json['raw_text'], 'open youtube and play Tamil songs');
      expect(json['slots']['app_name']['value'], 'youtube');

      final SpokenMeaning deserialized = SpokenMeaning.fromJson(json);
      expect(deserialized.intent, IntentType.mediaPlay);
      expect(deserialized.getSlot('app_name'), 'youtube');
      expect(deserialized.getSlot('media_query'), 'Tamil songs');
      expect(deserialized.isAmbiguous, isFalse);
    });

    test('IntentType.fromString handles unknown and edge cases safely', () {
      expect(IntentType.fromString('mediaPlay'), IntentType.mediaPlay);
      expect(IntentType.fromString('communicationCall'), IntentType.communicationCall);
      expect(IntentType.fromString('appOpen'), IntentType.appOpen);
      expect(IntentType.fromString('invalidIntent'), IntentType.unknown);
      expect(IntentType.fromString(null), IntentType.unknown);
    });
  });

  group('2. MeaningResolver Semantic Understanding Tests', () {
    late MeaningResolver resolver;

    setUp(() {
      resolver = MeaningResolver();
    });

    test('Ambiguous bare command words request clarification', () {
      final SpokenMeaning callMeaning = resolver.parseLocally('call');
      expect(callMeaning.isAmbiguous, isTrue);
      expect(callMeaning.clarificationPrompt, 'Whom would you like to call?');

      final SpokenMeaning msgMeaning = resolver.parseLocally('message');
      expect(msgMeaning.isAmbiguous, isTrue);
      expect(msgMeaning.clarificationPrompt, 'Whom would you like to message?');

      final SpokenMeaning playMeaning = resolver.parseLocally('play');
      expect(playMeaning.isAmbiguous, isTrue);
      expect(playMeaning.clarificationPrompt, 'What would you like to play?');

      final SpokenMeaning openMeaning = resolver.parseLocally('open');
      expect(openMeaning.isAmbiguous, isTrue);
      expect(openMeaning.clarificationPrompt, 'Which application would you like to open?');
    });

    test('App open commands extracted accurately', () {
      final SpokenMeaning openWhatsApp = resolver.parseLocally('open WhatsApp');
      expect(openWhatsApp.intent, IntentType.appOpen);
      expect(openWhatsApp.getSlot('app_name'), 'whatsapp');

      final SpokenMeaning launchChrome = resolver.parseLocally('launch Chrome');
      expect(launchChrome.intent, IntentType.appOpen);
      expect(launchChrome.getSlot('app_name'), 'chrome');
    });

    test('Call contact commands extracted accurately across English and Tanglish', () {
      final SpokenMeaning callMom = resolver.parseLocally('call Mom');
      expect(callMom.intent, IntentType.communicationCall);
      expect(callMom.getSlot('target_name'), 'mom');

      final SpokenMeaning dialNumber = resolver.parseLocally('dial 9876543210');
      expect(dialNumber.intent, IntentType.communicationCall);
      expect(dialNumber.getSlot('target_name'), '9876543210');

      final SpokenMeaning tanglishCall = resolver.parseLocally('Amma ku call pannu');
      expect(tanglishCall.intent, IntentType.communicationCall);
      expect(tanglishCall.getSlot('target_name')?.toLowerCase(), 'amma');
    });

    test('Message sending commands extracted with target and message body', () {
      final SpokenMeaning msg =
          resolver.parseLocally('send message to John saying I will be late');
      expect(msg.intent, IntentType.communicationMessage);
      expect(msg.getSlot('target_name'), 'john');
      expect(msg.getSlot('message_body'), 'i will be late');

      final SpokenMeaning waMsg =
          resolver.parseLocally('whatsapp Priya see you tomorrow');
      expect(waMsg.intent, IntentType.communicationMessage);
      expect(waMsg.getSlot('target_name'), 'priya');
      expect(waMsg.getSlot('message_body'), 'see you tomorrow');
      expect(waMsg.getSlot('app_name'), 'whatsapp');
    });

    test('Composite sequential open & play extracted accurately', () {
      final SpokenMeaning composite =
          resolver.parseLocally('open YouTube and play Murugan bakthi songs');
      expect(composite.intent, IntentType.mediaPlay);
      expect(composite.getSlot('app_name'), 'youtube');
      expect(composite.getSlot('media_query'), 'murugan bakthi songs');
    });

    test('Device control settings commands extracted accurately', () {
      final SpokenMeaning wifi = resolver.parseLocally('turn on wifi');
      expect(wifi.intent, IntentType.deviceControl);
      expect(wifi.getSlot('setting_target'), 'wifi');

      final SpokenMeaning camera = resolver.parseLocally('open camera');
      expect(camera.intent, IntentType.deviceControl);
      expect(camera.getSlot('setting_target'), 'camera');
    });
  });

  group('3. ActionDispatcher & Sequential Execution Tests', () {
    late MockPlatformActionService mockPlatform;
    late ActionDispatcher dispatcher;

    setUp(() {
      mockPlatform = MockPlatformActionService();
      dispatcher = ActionDispatcher(platformActionService: mockPlatform);
    });

    test('Plans and executes single openApp action successfully', () async {
      const SpokenMeaning meaning = SpokenMeaning(
        rawText: 'open WhatsApp',
        intent: IntentType.appOpen,
        slots: <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: 'whatsapp'),
        },
      );

      final PerformanceAction action = dispatcher.planAction(meaning);
      expect(action.actionType, PerformanceActionType.openApp);
      expect(action.steps.length, 1);

      final ActionExecutionResult result = await dispatcher.execute(action);
      expect(result.status, ActionExecutionStatus.success);
      expect(result.message, 'Opened whatsapp');
      expect(mockPlatform.callLog, contains('openApp:whatsapp'));
    });

    test('Plans and executes composite sequential action (Step 1: Open, Step 2: Play)', () async {
      const SpokenMeaning meaning = SpokenMeaning(
        rawText: 'open YouTube and play Murugan bakthi songs',
        intent: IntentType.mediaPlay,
        slots: <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: 'youtube'),
          'media_query': MeaningSlot(key: 'media_query', value: 'Murugan bakthi songs'),
        },
      );

      final PerformanceAction action = dispatcher.planAction(meaning);
      expect(action.actionType, PerformanceActionType.compositeSequence);
      expect(action.isSequential, isTrue);
      expect(action.steps.length, 2);
      expect(action.steps[0].actionType, PerformanceActionType.openApp);
      expect(action.steps[1].actionType, PerformanceActionType.playMedia);

      final ActionExecutionResult result = await dispatcher.execute(action);
      expect(result.status, ActionExecutionStatus.success);
      expect(result.stepResults.length, 2);
      expect(result.stepResults[0].status, ActionExecutionStatus.success);
      expect(result.stepResults[1].status, ActionExecutionStatus.success);
      expect(mockPlatform.callLog, <String>[
        'openApp:youtube',
        'playMedia:Murugan bakthi songs:youtube',
      ]);
    });

    test('Sequential action aborts and reports failure if Step 1 fails', () async {
      mockPlatform.shouldFailOpenApp = true;

      const SpokenMeaning meaning = SpokenMeaning(
        rawText: 'open YouTube and play Murugan bakthi songs',
        intent: IntentType.mediaPlay,
        slots: <String, MeaningSlot>{
          'app_name': MeaningSlot(key: 'app_name', value: 'youtube'),
          'media_query': MeaningSlot(key: 'media_query', value: 'Murugan bakthi songs'),
        },
      );

      final PerformanceAction action = dispatcher.planAction(meaning);
      final ActionExecutionResult result = await dispatcher.execute(action);

      expect(result.status, ActionExecutionStatus.failure);
      expect(result.stepResults.length, 1);
      expect(result.stepResults[0].status, ActionExecutionStatus.failure);
      // Step 2 was not called because Step 1 failed
      expect(mockPlatform.callLog, <String>['openApp:youtube']);
    });

    test('Ambiguous meaning produces clarificationRequired without executing platform calls', () async {
      const SpokenMeaning ambiguous = SpokenMeaning(
        rawText: 'call',
        intent: IntentType.communicationCall,
        isAmbiguous: true,
        clarificationPrompt: 'Whom would you like to call?',
      );

      final PerformanceAction action = dispatcher.planAction(ambiguous);
      expect(action.actionType, PerformanceActionType.clarify);

      final ActionExecutionResult result = await dispatcher.execute(action);
      expect(result.status, ActionExecutionStatus.clarificationRequired);
      expect(result.message, 'Whom would you like to call?');
      expect(mockPlatform.callLog, isEmpty);
    });
  });

  group('4. PerformanceCoordinator End-to-End Pipeline Tests', () {
    late MockPlatformActionService mockPlatform;
    late PerformanceCoordinator coordinator;

    setUp(() {
      mockPlatform = MockPlatformActionService();
      coordinator = PerformanceCoordinator(
        actionDispatcher: ActionDispatcher(platformActionService: mockPlatform),
      );
    });

    test('End-to-end command execution produces verified success result', () async {
      final ActionExecutionResult result =
          await coordinator.processAndExecute('open YouTube and play Murugan bakthi songs');

      expect(result.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:youtube'));
      expect(mockPlatform.callLog, contains('playMedia:murugan bakthi songs:youtube'));
    });

    test('End-to-end bare command produces clarification result', () async {
      final ActionExecutionResult result =
          await coordinator.processAndExecute('play');

      expect(result.isClarification, isTrue);
      expect(result.message, 'What would you like to play?');
      expect(mockPlatform.callLog, isEmpty);
    });
  });

  group('5. ListeningController & Performance Intelligence Integration Tests', () {
    late MockPlatformActionService mockPlatform;
    late PerformanceCoordinator coordinator;
    late ConversationService conversationService;

    setUp(() {
      mockPlatform = MockPlatformActionService();
      coordinator = PerformanceCoordinator(
        actionDispatcher: ActionDispatcher(platformActionService: mockPlatform),
      );
      conversationService = ConversationService();
      conversationService.clearInMemory();
    });

    test('Finalizing listening session executes action, records history, and returns to wakeWordMonitoring', () async {
      final MockWakeWordService mockWakeWord = MockWakeWordService();
      final MockAudioCaptureService mockCapture = MockAudioCaptureService();
      final MockPermissionService mockPerm = MockPermissionService();

      final ListeningController controller = ListeningController(
        audioCaptureService: mockCapture,
        permissionService: mockPerm,
        wakeWordService: mockWakeWord,
        conversationService: conversationService,
        performanceCoordinator: coordinator,
        initialState: const ListeningState(
          status: ListeningStatus.listening,
          finalTranscript: 'open YouTube and play Murugan bakthi songs',
        ),
      );

      // Stop listening (e.g. after 2-second silence)
      await controller.stopListening();

      // 1. Action was executed on mock platform
      expect(mockPlatform.callLog, contains('openApp:youtube'));
      expect(mockPlatform.callLog, contains('playMedia:murugan bakthi songs:youtube'));

      // 2. Conversation history contains the executed command and action summary
      expect(conversationService.conversations.length, 1);
      final ConversationItem historyItem = conversationService.conversations.first;
      expect(historyItem.text, 'open YouTube and play Murugan bakthi songs');
      expect(historyItem.actionStatus, 'success');
      expect(historyItem.actionSummary, isNotNull);

      // 3. Controller state cleanly returned to wakeWordMonitoring without breaking lifecycle
      expect(controller.state.status, ListeningStatus.wakeWordMonitoring);
      expect(controller.state.latestActionResult?.isSuccess, isTrue);
    });
  });

  group('6. Master Intelligence & Semantic Evolution Tests', () {
    late MockPlatformActionService mockPlatform;
    late ActionDispatcher dispatcher;
    late MeaningResolver resolver;
    late ConversationContextTracker contextTracker;
    late PerformanceCoordinator coordinator;

    setUp(() {
      contextTracker = ConversationContextTracker();
      contextTracker.clear();
      mockPlatform = MockPlatformActionService();
      dispatcher = ActionDispatcher(
        platformActionService: mockPlatform,
        contextTracker: contextTracker,
      );
      resolver = MeaningResolver(contextTracker: contextTracker);
      coordinator = PerformanceCoordinator(
        meaningResolver: resolver,
        actionDispatcher: dispatcher,
      );
    });

    test('Semantic Game Intent: "open carrom board game" maps to game app open', () async {
      final SpokenMeaning meaning = resolver.parseLocally('open carrom board game');
      expect(meaning.intent, IntentType.appOpen);
      expect(meaning.getSlot('app_name'), 'carrom board game');
      expect(meaning.getSlot('semantic_concept'), 'game');

      final ActionExecutionResult result =
          await coordinator.processAndExecute('open carrom board game');
      expect(result.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:carrom board game'));
    });

    test('Semantic Game Intent: "I want to play carrom" maps to game app open rather than media play', () async {
      final SpokenMeaning meaning = resolver.parseLocally('I want to play carrom');
      expect(meaning.intent, IntentType.appOpen);
      expect(meaning.getSlot('app_name'), 'carrom');

      final ActionExecutionResult result =
          await coordinator.processAndExecute('I want to play carrom');
      expect(result.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:carrom'));
    });

    test('Semantic Transit Intent: "open the app where I book bus tickets" resolves to redbus', () async {
      final SpokenMeaning meaning = resolver.parseLocally('open the app where I book bus tickets');
      expect(meaning.intent, IntentType.appOpen);
      expect(meaning.getSlot('app_name'), 'redbus');
      expect(meaning.getSlot('semantic_concept'), 'bus_tickets');

      final ActionExecutionResult result =
          await coordinator.processAndExecute('open the app where I book bus tickets');
      expect(result.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:redbus'));
    });

    test('Semantic Email Intent: "open my email" resolves to Gmail', () async {
      final SpokenMeaning meaning = resolver.parseLocally('open my email');
      expect(meaning.intent, IntentType.appOpen);
      expect(meaning.getSlot('app_name'), 'gmail');

      final ActionExecutionResult result =
          await coordinator.processAndExecute('open my email');
      expect(result.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:gmail'));
    });

    test('Semantic Grocery Intent: "find an app for ordering groceries" resolves to groceries concept', () async {
      final SpokenMeaning meaning =
          resolver.parseLocally('find an app for ordering groceries');
      expect(meaning.intent, IntentType.appOpen);
      expect(meaning.getSlot('app_name'), 'groceries');
      expect(meaning.getSlot('semantic_concept'), 'groceries');
    });

    test('Android Alarm Creation: "set an alarm for 5 PM" parses 24-hr time and requests confirmation', () async {
      final SpokenMeaning meaning = resolver.parseLocally('set an alarm for 5 PM');
      expect(meaning.intent, IntentType.alarmSet);
      expect(meaning.getSlot('hour'), '17');
      expect(meaning.getSlot('minutes'), '0');
      expect(meaning.getSlot('formatted_time'), '5:00 PM');

      final ActionExecutionResult result =
          await coordinator.processAndExecute('set an alarm for 5 PM');
      expect(result.isSuccess, isTrue);
      expect(result.speechResponse, 'Would you like me to set an alarm for 5:00 PM today?');
    });

    test('Android Alarm Creation: "wake me up at 7:30 AM" parses morning time and requests confirmation', () async {
      final SpokenMeaning meaning = resolver.parseLocally('wake me up at 7:30 AM');
      expect(meaning.intent, IntentType.alarmSet);
      expect(meaning.getSlot('hour'), '7');
      expect(meaning.getSlot('minutes'), '30');
      expect(meaning.getSlot('formatted_time'), '7:30 AM');

      final ActionExecutionResult result =
          await coordinator.processAndExecute('wake me up at 7:30 AM');
      expect(result.isSuccess, isTrue);
      expect(result.speechResponse, 'Would you like me to set an alarm for 7:30 AM today?');
    });

    test('Contextual Intelligence: Follow-up command "search React tutorials" inherits active app YouTube', () async {
      // Step 1: User says "open YouTube"
      final ActionExecutionResult res1 =
          await coordinator.processAndExecute('open YouTube');
      expect(res1.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:youtube'));
      expect(contextTracker.activeAppName, 'youtube');

      // Step 2: User says "search React tutorials" without repeating "on YouTube"
      final ActionExecutionResult res2 =
          await coordinator.processAndExecute('search React tutorials');
      expect(res2.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('playMedia:react tutorials:youtube'));
    });

    test('Clarification Selection: Answering pending candidates launches the selected application', () async {
      // Setup pending clarification candidates
      contextTracker.recordPendingCandidates(<String>['bigbasket', 'Blinkit', 'Zepto']);
      expect(contextTracker.pendingCandidates, hasLength(3));

      // User says "Blinkit"
      final SpokenMeaning meaning = await resolver.interpret('Blinkit');
      expect(meaning.intent, IntentType.appOpen);
      expect(meaning.getSlot('app_name'), 'Blinkit');

      final ActionExecutionResult result =
          await coordinator.processAndExecute('Blinkit');
      expect(result.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('openApp:Blinkit'));
    });
  });
}
