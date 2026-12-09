import 'dart:async';

import 'package:flutter/material.dart' hide ActionDispatcher;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/conversation_service.dart';
import 'package:online_siribot/core/services/floating_overlay_service.dart';
import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/features/listening/data/asr/asr_provider.dart';
import 'package:online_siribot/features/listening/data/models/audio_chunk.dart';
import 'package:online_siribot/features/listening/data/models/audio_config.dart';
import 'package:online_siribot/features/listening/data/models/speech_provider_type.dart';
import 'package:online_siribot/features/listening/data/models/transcription_result.dart';
import 'package:online_siribot/features/listening/data/services/audio_capture_service.dart';
import 'package:online_siribot/features/listening/data/services/permission_service.dart';
import 'package:online_siribot/features/listening/data/services/wake_word_service.dart';
import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/listening/domain/state/listening_state.dart';
import 'package:online_siribot/features/listening/presentation/screens/listening_screen.dart';
import 'package:online_siribot/features/listening/presentation/widgets/mic_button.dart';
import 'package:online_siribot/features/listening/presentation/widgets/transcript_display.dart';
import 'package:online_siribot/features/listening/presentation/widgets/voice_orb_widget.dart';
import 'package:online_siribot/features/performance/data/services/meaning_resolver.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/domain/services/action_dispatcher.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/knowledge_reasoning_engine.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';
import 'package:online_siribot/features/wake_word/domain/models/wake_phrase_config.dart';

// =============================================================================
// Mock Implementations for Background Lifecycle Tests
// =============================================================================

class MockLlmService implements LlmReasoningService {
  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    final String pLower = prompt.toLowerCase();
    if (pLower.contains('rag') || pLower.contains('retrieval')) {
      return const LlmReasoningResult.success(
        answer: 'RAG, or Retrieval-Augmented Generation, enhances LLM responses by retrieving relevant documents from an external knowledge base.',
      );
    }
    return const LlmReasoningResult.success(
      answer: 'General dynamic answer from mock LLM.',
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
    return const LlmOrchestrationResult.success(
      content: 'I have processed your request.',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockPlatformActionService implements PlatformActionService {
  final List<String> callLog = <String>[];

  @override
  Future<Map<String, dynamic>> openApp({
    required String appName,
    String? packageName,
  }) async {
    callLog.add('openApp:$appName');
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
    return <String, dynamic>{
      'success': true,
      'message': 'Opened dialer for $targetName',
    };
  }

  @override
  Future<Map<String, dynamic>> sendMessage({
    required String targetName,
    required String message,
    String? app,
  }) async {
    callLog.add('sendMessage:$targetName');
    return <String, dynamic>{
      'success': true,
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
    callLog.add('playMedia:$mediaQuery');
    return <String, dynamic>{
      'success': true,
      'message': 'Playing "$mediaQuery"',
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
    return <String, dynamic>{
      'success': true,
      'message': 'Alarm set for $hour:$minutes',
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
  Future<Map<String, dynamic>> controlDevice({
    required String settingName,
    Map<String, dynamic>? params,
  }) async {
    callLog.add('controlDevice:$settingName');
    return <String, dynamic>{
      'success': true,
      'message': 'Opened $settingName settings',
    };
  }

  @override
  Future<Map<String, dynamic>> searchContacts({required String name}) async {
    callLog.add('searchContacts:$name');
    return <String, dynamic>{'success': true, 'message': 'Found contact $name'};
  }

  @override
  Future<Map<String, dynamic>> toggleFlashlight({bool? state}) async {
    callLog.add('toggleFlashlight:$state');
    return <String, dynamic>{'success': true, 'message': 'Flashlight toggled'};
  }

  @override
  Future<Map<String, dynamic>> setVolume({int? volumePercent, String? stream, int? delta}) async {
    callLog.add('setVolume:$volumePercent');
    return <String, dynamic>{'success': true, 'message': 'Volume set to $volumePercent%'};
  }

  @override
  Future<Map<String, dynamic>> setTimer({required int seconds, String? message, bool skipUi = false}) async {
    callLog.add('setTimer:$seconds');
    return <String, dynamic>{'success': true, 'message': 'Timer set'};
  }

  @override
  Future<Map<String, dynamic>> manageCalendar({required String action, String? title, int? startTimeEpochMs, int? endTimeEpochMs}) async {
    callLog.add('manageCalendar:$action');
    return <String, dynamic>{'success': true, 'message': 'Calendar updated'};
  }

  @override
  Future<Map<String, dynamic>> getDeviceStatus() async {
    callLog.add('getDeviceStatus');
    return <String, dynamic>{'success': true, 'message': 'Device status normal'};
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

class MockTtsService implements TtsService {
  final List<String> spokenHistory = <String>[];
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
  }

  void finishSpeaking() {
    _isSpeaking = false;
    _controller.add(false);
  }

  @override
  Future<void> stop() async {
    _isSpeaking = false;
    _controller.add(false);
  }

  @override
  void dispose() {
    _controller.close();
  }
}

class MockAudioCaptureService implements AudioCaptureService {
  final StreamController<AudioCaptureStatus> _statusCtrl =
      StreamController<AudioCaptureStatus>.broadcast();
  final StreamController<Uint8List> _audioCtrl =
      StreamController<Uint8List>.broadcast();
  AudioCaptureStatus currentStatus = AudioCaptureStatus.recording;
  bool shouldFailStart = false;

  @override
  AudioCaptureStatus get status => currentStatus;

  @override
  Stream<AudioCaptureStatus> get statusStream => _statusCtrl.stream;

  @override
  Stream<Uint8List> get audioStream => _audioCtrl.stream;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> start({AudioConfig config = const AudioConfig()}) async {
    if (shouldFailStart) {
      currentStatus = AudioCaptureStatus.error;
      throw Exception('AudioRecord capture failure');
    }
    currentStatus = AudioCaptureStatus.recording;
  }

  @override
  Future<void> stop({bool force = false}) async {
    currentStatus = AudioCaptureStatus.idle;
  }

  @override
  Future<void> cancel({bool force = false}) async {
    currentStatus = AudioCaptureStatus.idle;
  }

  @override
  Future<void> dispose() async {
    await _statusCtrl.close();
    await _audioCtrl.close();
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

class MockWakeWordService implements WakeWordService {
  final StreamController<String> _kwsController =
      StreamController<String>.broadcast();
  bool _isPaused = false;
  int resetCount = 0;
  int resumeCount = 0;
  WakePhraseConfig _phrase = WakePhraseConfig.three;

  @override
  bool get isInitialized => true;

  bool get isPaused => _isPaused;

  @override
  WakePhraseConfig get activeWakePhrase => _phrase;

  @override
  Stream<String> get wakeWordStream => _kwsController.stream;

  @override
  Future<void> initialize() async {}

  @override
  void processAudio(Uint8List audioData) {}

  @override
  void pause() {
    _isPaused = true;
  }

  @override
  void resume() {
    _isPaused = false;
    resumeCount++;
  }

  @override
  void reset() {
    resetCount++;
  }

  @override
  Future<void> updateWakePhrase(WakePhraseConfig newPhrase) async {
    _phrase = newPhrase;
  }

  @override
  Future<void> dispose() async {
    await _kwsController.close();
  }

  void triggerWakeWord(String keyword) {
    _kwsController.add(keyword);
  }
}

class MockAsrProvider implements AsrProvider {
  final StreamController<TranscriptionResult> _controller =
      StreamController<TranscriptionResult>.broadcast();
  int stopTranscriptionCount = 0;

  @override
  SpeechProviderType get providerType => SpeechProviderType.assemblyAi;

  @override
  String get displayName => 'Mock AssemblyAI';

  @override
  bool get isStreamingSupported => true;

  @override
  Future<void> initialize() async {}

  @override
  Stream<TranscriptionResult> startTranscription(Stream<AudioChunk> audioStream) =>
      _controller.stream;

  @override
  Future<void> stopTranscription() async {
    stopTranscriptionCount++;
  }

  @override
  Future<void> forceEndpoint() async {}

  @override
  Future<void> dispose() async {
    await _controller.close();
  }

  @override
  bool isSessionActive = false;

  @override
  bool isPaused = false;

  @override
  void pauseTranscription() {
    isPaused = true;
  }

  @override
  void resumeTranscription() {
    isPaused = false;
  }

  void emitResult(TranscriptionResult result) {
    _controller.add(result);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Background Wake-Word Response UI Lifecycle Tests', () {
    const MethodChannel overlayChannel =
        MethodChannel(FloatingOverlayService.channelName);
    const MethodChannel bgChannel =
        MethodChannel('com.siribot.online_siribot/background_service');

    late List<MethodCall> overlayCalls;
    late List<MethodCall> bgCalls;
    late FloatingOverlayService overlayService;
    late MockTtsService mockTts;
    late MockAudioCaptureService mockAudio;
    late MockWakeWordService mockWakeWord;
    late MockAsrProvider mockAsr;
    late ConversationContextTracker contextTracker;
    late ConversationService conversationService;
    late PerformanceCoordinator coordinator;
    late ListeningController controller;

    setUp(() {
      overlayCalls = <MethodCall>[];
      bgCalls = <MethodCall>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(overlayChannel, (MethodCall call) async {
        overlayCalls.add(call);
        switch (call.method) {
          case 'showOverlay':
            return true;
          case 'updateOverlay':
            return true;
          case 'hideOverlay':
            return true;
          case 'isOverlayVisible':
            return true;
          default:
            return null;
        }
      });

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(bgChannel, (MethodCall call) async {
        bgCalls.add(call);
        switch (call.method) {
          case 'speak':
            return true;
          case 'stopTts':
            return true;
          case 'getSavedStringPreference':
            return null;
          case 'setSavedStringPreference':
            return true;
          default:
            return null;
        }
      });

      overlayService = FloatingOverlayService(channel: overlayChannel);
      mockTts = MockTtsService();
      mockAudio = MockAudioCaptureService();
      mockWakeWord = MockWakeWordService();
      mockAsr = MockAsrProvider();
      contextTracker = ConversationContextTracker();
      conversationService = ConversationService(channel: bgChannel);
      conversationService.clearInMemory();

      final meaningResolver = MeaningResolver(
        contextTracker: contextTracker,
        knowledgeEngine: KnowledgeReasoningEngine(
          llmService: MockLlmService(),
        ),
      );
      final dispatcher = ActionDispatcher(
        platformActionService: MockPlatformActionService(),
        contextTracker: contextTracker,
      );
      coordinator = PerformanceCoordinator(
        meaningResolver: meaningResolver,
        actionDispatcher: dispatcher,
        ttsService: mockTts,
        contextTracker: contextTracker,
      );

      controller = ListeningController(
        audioCaptureService: mockAudio,
        permissionService: MockPermissionService(),
        wakeWordService: mockWakeWord,
        asrProvider: mockAsr,
        floatingOverlayService: overlayService,
        ttsService: mockTts,
        performanceCoordinator: coordinator,
        conversationService: conversationService,
        contextTracker: contextTracker,
        enableContinuousSession: false,
        speakGreeting: false,
      );
      controller.isAppInBackground = true;
    });

    tearDown(() {
      controller.dispose();
      mockTts.dispose();
      mockAudio.dispose();
      mockWakeWord.dispose();
      ListeningController.instance = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(overlayChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(bgChannel, null);
    });

    test('1 & 2: Wake-word detection in background shows floating overlay orb', () async {
      await controller.startWakeWordMonitoring();
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      // Trigger wake word in background
      mockWakeWord.triggerWakeWord('Three');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(overlayCalls.any((call) => call.method == 'showOverlay'), isTrue);
      expect(controller.state.status, equals(ListeningStatus.listening));
    });

    test('3 & 7: Orb remains visible during listening, processing, and speaking, then returns to ready', () async {
      await controller.startWakeWordMonitoring();
      mockWakeWord.triggerWakeWord('Three');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      overlayCalls.clear();

      // Simulate incoming user speech: "How are you?"
      mockAsr.emitResult(TranscriptionResult(
        text: 'How are you?',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // User stops speaking -> stopListening() invoked
      await controller.stopListening();

      // Verify overlay was NOT hidden prematurely during processing/speaking!
      expect(overlayCalls.any((call) => call.method == 'hideOverlay'), isFalse);

      // Verify overlay received 'stopping' (processing) update
      expect(
        overlayCalls.any((call) =>
            call.method == 'updateOverlay' &&
            call.arguments['status'] == 'stopping'),
        isTrue,
      );

      // Verify overlay received assistant response with 'speaking' status
      expect(
        overlayCalls.any((call) =>
            call.method == 'updateOverlay' &&
            call.arguments['status'] == 'speaking' &&
            call.arguments['transcript'] != null),
        isTrue,
      );

      // Verify TTS is currently speaking the response
      expect(mockTts.spokenHistory, isNotEmpty);
      expect(mockTts.isSpeaking, isTrue);

      // TTS finishes speaking -> TTS completion event removes floating orb and response text
      overlayCalls.clear();
      mockTts.finishSpeaking();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(overlayCalls.any((call) => call.method == 'hideOverlay'), isTrue);
      expect(overlayService.isOverlayShowing, isFalse);
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
    });

    test('4 & 5 & 6: Recognized command and complete response are stored and spoken', () async {
      await controller.startWakeWordMonitoring();
      mockWakeWord.triggerWakeWord('Three');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      mockAsr.emitResult(TranscriptionResult(
        text: 'What is RAG?',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      await controller.stopListening();

      // 4. Recognized user command in finalTranscript
      expect(controller.state.finalTranscript, equals('What is RAG?'));

      // 5. Complete assistant response in latestActionResult
      expect(controller.state.latestActionResult, isNotNull);
      expect(controller.state.latestActionResult!.isSuccess, isTrue);
      expect(
        controller.state.latestActionResult!.message,
        contains('Retrieval-Augmented Generation'),
      );

      // 6. Same response spoken via native TTS
      expect(
        mockTts.spokenHistory.last,
        contains('Retrieval-Augmented Generation'),
      );
    });

    test('8: State transition to wakeWordMonitoring preserves last response and transcript', () async {
      await controller.startWakeWordMonitoring();
      mockWakeWord.triggerWakeWord('Three');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      mockAsr.emitResult(TranscriptionResult(
        text: 'How are you?',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      await controller.stopListening();
      mockTts.finishSpeaking();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // After stopListening completes, state transitions to wakeWordMonitoring
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      // Final transcript and latest response are NOT reset or hidden
      expect(controller.state.finalTranscript, equals('How are you?'));
      expect(controller.state.latestActionResult, isNotNull);
      expect(controller.state.latestActionResult!.message, contains('ready to assist you'));
    });

    test('9: syncLatestConversation restores command and response when reopening the app', () async {
      // Simulate completed conversation in persistence
      await conversationService.addConversation('What is machine learning?');
      await conversationService.updateLatestAction(
        actionStatus: 'success',
        actionSummary: 'Machine learning is a subset of artificial intelligence.',
      );

      // Create a fresh controller with empty initial state (simulating app reopen)
      final freshController = ListeningController(
        conversationService: conversationService,
        initialState: const ListeningState(),
      );

      expect(freshController.state.finalTranscript, isEmpty);
      expect(freshController.state.latestActionResult, isNull);

      // Reopening app calls syncLatestConversation()
      await freshController.syncLatestConversation();

      // State is synchronized with latest conversation
      expect(freshController.state.finalTranscript, equals('What is machine learning?'));
      expect(freshController.state.latestActionResult, isNotNull);
      expect(
        freshController.state.latestActionResult!.message,
        equals('Machine learning is a subset of artificial intelligence.'),
      );

      freshController.dispose();
    });

    testWidgets('ListeningScreen UI reflects command, response, and active orb lifecycle',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      controller.isAppInBackground = false;
      await controller.startWakeWordMonitoring();

      await tester.pumpWidget(
        MaterialApp(
          home: ListeningScreen(controller: controller),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Initially in standby
      expect(find.byType(MicButton), findsOneWidget);
      expect(find.byType(VoiceOrbWidget), findsNothing);

      // Trigger wake word
      mockWakeWord.triggerWakeWord('Three');
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Orb is visible during listening
      expect(find.byType(VoiceOrbWidget), findsOneWidget);
      expect(find.byType(MicButton), findsNothing);

      // Emit speech hypothesis
      mockAsr.emitResult(TranscriptionResult(
        text: 'Hello SiriBot',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Stop listening to process and speak
      await tester.runAsync(() async {
        await controller.stopListening();
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // While TTS is speaking, orb remains visible!
      expect(mockTts.isSpeaking, isTrue);
      expect(find.byType(VoiceOrbWidget), findsOneWidget);
      expect(find.text('Speaking response...'), findsOneWidget);

      // Transcription box displays command
      expect(find.byType(TranscriptDisplay), findsOneWidget);
      expect(find.text('Hello SiriBot'), findsOneWidget);

      // Assistant response card is visible
      expect(find.text('CALIO Response'), findsOneWidget);

      // TTS finishes speaking
      mockTts.finishSpeaking();
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Orb returns to ready/listening standby (MicButton)
      expect(find.byType(MicButton), findsOneWidget);
      expect(find.byType(VoiceOrbWidget), findsNothing);
      expect(find.text('Waiting to hear "${controller.wakeWordPhrase}"...'), findsOneWidget);

      // Response and command remain visible in UI!
      expect(find.text('Hello SiriBot'), findsOneWidget);
      expect(find.text('CALIO Response'), findsOneWidget);
    });

    test('Exact sequence: Alexa -> What is RAG? -> response spoken and displayed -> speech completes -> orb and response disappear -> wake-word monitoring resumes', () async {
      controller.isAppInBackground = true;
      await controller.startWakeWordMonitoring();

      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(mockWakeWord.isPaused, isFalse);

      // 1. Wake-word detected -> show floating orb
      mockWakeWord.triggerWakeWord('Three');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(overlayCalls.any((call) => call.method == 'showOverlay'), isTrue);
      expect(overlayService.isOverlayShowing, isTrue);

      // 2. Listening -> keep orb visible
      expect(controller.state.status, equals(ListeningStatus.listening));

      // User asks "What is RAG?"
      mockAsr.emitResult(TranscriptionResult(
        text: 'What is RAG?',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // 3. Processing -> keep orb visible
      // stopListening() starts processing
      await controller.stopListening();

      // 4. TTS starts -> display the EXACT complete response text being spoken directly below the floating orb
      expect(mockTts.spokenHistory, isNotEmpty);
      final String spokenResponse = mockTts.spokenHistory.last;
      expect(spokenResponse, contains('Retrieval-Augmented Generation'));

      final MethodCall speakingOverlayCall = overlayCalls.lastWhere(
        (call) => call.method == 'updateOverlay' && call.arguments['status'] == 'speaking',
      );
      // Verify EXACT complete response text is passed to overlay directly
      expect(speakingOverlayCall.arguments['transcript'], equals(spokenResponse));

      // 5. During TTS playback -> keep both orb and response text visible
      expect(mockTts.isSpeaking, isTrue);
      expect(overlayService.isOverlayShowing, isTrue);

      // 6. TTS completion event -> remove the response text and floating orb
      overlayCalls.clear();
      mockTts.finishSpeaking();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(overlayCalls.any((call) => call.method == 'hideOverlay'), isTrue);
      expect(overlayService.isOverlayShowing, isFalse);

      // 7. Return to background wake-word monitoring without stopping the foreground service
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(mockWakeWord.isPaused, isFalse);

      // User can say "Alexa" again immediately
      mockWakeWord.triggerWakeWord('Three');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(overlayService.isOverlayShowing, isTrue);
      expect(controller.state.status, equals(ListeningStatus.listening));
    });

    test('Exact sequence: Alexa -> Open WhatsApp -> WhatsApp opens -> orb remains only for active response lifecycle, then disappears -> wake-word monitoring resumes', () async {
      controller.isAppInBackground = true;
      await controller.startWakeWordMonitoring();

      // 1. User says "Alexa" from background / home screen -> floating orb appears
      mockWakeWord.triggerWakeWord('Three');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(overlayService.isOverlayShowing, isTrue);

      // 2. User says "Open WhatsApp"
      mockAsr.emitResult(TranscriptionResult(
        text: 'Open WhatsApp',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // 3. Processing & execution
      await controller.stopListening();

      // Verify WhatsApp launch action was executed
      expect(controller.state.latestActionResult, isNotNull);
      expect(controller.state.latestActionResult!.message, contains('Opened whatsapp'));

      // 4. TTS starts speaking and overlay displays exact spoken text on top of WhatsApp
      final String expectedResponse = controller.state.latestActionResult!.speechResponse ??
          controller.state.latestActionResult!.message;
      expect(mockTts.spokenHistory.last, equals(expectedResponse));
      final MethodCall actionSpeakingCall = overlayCalls.lastWhere(
        (call) => call.method == 'updateOverlay' && call.arguments['status'] == 'speaking',
      );
      expect(actionSpeakingCall.arguments['transcript'], equals(expectedResponse));

      // 5. During TTS playback -> orb and response text remain visible on top of WhatsApp
      expect(mockTts.isSpeaking, isTrue);
      expect(overlayService.isOverlayShowing, isTrue);

      // 6. Speech completes -> TTS completion event removes the orb and response text
      overlayCalls.clear();
      mockTts.finishSpeaking();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(overlayCalls.any((call) => call.method == 'hideOverlay'), isTrue);
      expect(overlayService.isOverlayShowing, isFalse);

      // 7. Wake-word monitoring resumes while WhatsApp remains open
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(mockWakeWord.isPaused, isFalse);

      // User can say "Alexa" again immediately from WhatsApp
      mockWakeWord.triggerWakeWord('Three');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(overlayService.isOverlayShowing, isTrue);
      expect(controller.state.status, equals(ListeningStatus.listening));
    });

    test('Truthful error state is displayed on floating overlay when audio capture cannot resume after action execution', () async {
      controller.isAppInBackground = true;
      await controller.startWakeWordMonitoring();

      mockWakeWord.triggerWakeWord('Three');
      await Future<void>.delayed(const Duration(milliseconds: 50));

      mockAsr.emitResult(TranscriptionResult(
        text: 'Open WhatsApp',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Simulate audio capture failure during app transition
      mockAudio.currentStatus = AudioCaptureStatus.idle;
      mockAudio.shouldFailStart = true;

      await controller.stopListening();
      mockTts.finishSpeaking();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // State must be truthful error, NOT ready
      expect(controller.state.status, equals(ListeningStatus.error));
      expect(controller.state.errorMessage, contains('Wake-word detection unavailable'));

      // Overlay must reflect truthful error, not ready orb
      final MethodCall lastCall = overlayCalls.lastWhere((MethodCall c) => c.method == 'updateOverlay');
      expect(lastCall.arguments['status'], equals('error'));
      expect(lastCall.arguments['transcript'], equals('Wake-word detection unavailable'));
    });

    test('Regression: Long multi-sentence spoken answer keeps floating orb visible during entire playback, dismissing only after native TTS completion callback', () async {
      controller.isAppInBackground = true;
      await controller.startWakeWordMonitoring();

      // 1. Wake-up from background
      mockWakeWord.triggerWakeWord('Three');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(overlayService.isOverlayShowing, isTrue);

      // 2. User asks for comprehensive explanation
      mockAsr.emitResult(TranscriptionResult(
        text: 'What is RAG?',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // 3. Finalize listening session and dispatch
      await controller.stopListening();

      // Complete multi-sentence explanation is passed to TTS and floating overlay
      expect(mockTts.spokenHistory, isNotEmpty);
      final String longExplanation = mockTts.spokenHistory.last;
      expect(longExplanation, contains('Retrieval-Augmented Generation'));
      expect(longExplanation.length, greaterThanOrEqualTo(100));

      final MethodCall speakingCall = overlayCalls.lastWhere(
        (call) => call.method == 'updateOverlay' && call.arguments['status'] == 'speaking',
      );
      expect(speakingCall.arguments['transcript'], equals(longExplanation));

      // 4. During long playback: verify orb and response text stay visible
      expect(mockTts.isSpeaking, isTrue);
      expect(overlayService.isOverlayShowing, isTrue);
      // Wake-word monitoring must NOT resume yet while assistant is talking
      expect(controller.state.status, isNot(equals(ListeningStatus.wakeWordMonitoring)));

      // 5. Native TextToSpeech onDone completion callback fires
      overlayCalls.clear();
      mockTts.finishSpeaking();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // 6. Only after completion callback: orb disappears and wake-word monitoring resumes
      expect(overlayCalls.any((call) => call.method == 'hideOverlay'), isTrue);
      expect(overlayService.isOverlayShowing, isFalse);
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(mockWakeWord.isPaused, isFalse);
    });

    test('Regression: cancelListening during active TTS immediately dismisses overlay and restores wake-word monitoring', () async {
      controller.isAppInBackground = true;
      await controller.startWakeWordMonitoring();

      mockWakeWord.triggerWakeWord('Three');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      mockAsr.emitResult(TranscriptionResult(
        text: 'What is RAG?',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      await controller.stopListening();
      expect(mockTts.isSpeaking, isTrue);
      expect(overlayService.isOverlayShowing, isTrue);

      // User cancels midway
      overlayCalls.clear();
      await controller.cancelListening();

      expect(mockTts.isSpeaking, isFalse);
      expect(overlayCalls.any((call) => call.method == 'hideOverlay'), isTrue);
      expect(overlayService.isOverlayShowing, isFalse);
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
    });
  });
}
