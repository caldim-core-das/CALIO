import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';
import 'package:online_siribot/features/wake_word/data/services/wake_phrase_storage.dart';
import 'package:online_siribot/features/wake_word/domain/models/wake_phrase_config.dart';

class MockAudioCaptureService implements AudioCaptureService {
  final StreamController<AudioCaptureStatus> _statusCtrl = StreamController<AudioCaptureStatus>.broadcast();
  final StreamController<Uint8List> _audioCtrl = StreamController<Uint8List>.broadcast();
  AudioCaptureStatus currentStatus = AudioCaptureStatus.recording;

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
  Future<AppPermissionStatus> checkMicrophonePermission() async => AppPermissionStatus.granted;

  @override
  Future<AppPermissionStatus> requestMicrophonePermission() async => AppPermissionStatus.granted;
}

class MockAsrProvider implements AsrProvider {
  final StreamController<TranscriptionResult> _controller = StreamController<TranscriptionResult>.broadcast();
  int stopCallCount = 0;
  bool _isSessionActive = false;

  @override
  SpeechProviderType get providerType => SpeechProviderType.assemblyAi;

  @override
  String get displayName => 'Mock AssemblyAI';

  @override
  bool get isStreamingSupported => true;

  @override
  Future<void> initialize() async {}

  @override
  Stream<TranscriptionResult> startTranscription(Stream<AudioChunk> audioStream) {
    _isSessionActive = true;
    return _controller.stream;
  }

  @override
  Future<void> stopTranscription() async {
    _isSessionActive = false;
    stopCallCount++;
  }

  @override
  Future<void> forceEndpoint() async {}

  @override
  Future<void> dispose() async {
    await _controller.close();
  }

  @override
  bool get isSessionActive => _isSessionActive;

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

  void emitTranscript(String text, {bool isFinal = true}) {
    _controller.add(TranscriptionResult(
      text: text,
      isFinal: isFinal,
      provider: SpeechProviderType.assemblyAi,
    ));
  }
}

class MockWakeWordService implements WakeWordService {
  final StreamController<String> _kwsController = StreamController<String>.broadcast();
  bool _isPaused = false;
  WakePhraseConfig _phrase = WakePhraseConfig.jarvis;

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
  }

  @override
  void reset() {}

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

class TestableTtsService implements TtsService {
  final StreamController<bool> _speakingController = StreamController<bool>.broadcast();
  bool _speaking = false;
  final List<String> spokenHistory = <String>[];
  int stopCallCount = 0;

  @override
  bool get isSpeaking => _speaking;

  @override
  Stream<bool> get isSpeakingStream => _speakingController.stream;

  @override
  Future<void> speak(String text) async {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return;
    spokenHistory.add(trimmed);
    _speaking = true;
    _speakingController.add(true);
  }

  void simulateSpeechCompleted() {
    if (_speaking) {
      _speaking = false;
      _speakingController.add(false);
    }
  }

  @override
  Future<void> stop() async {
    stopCallCount++;
    if (_speaking) {
      _speaking = false;
      _speakingController.add(false);
    }
  }

  @override
  void dispose() {
    _speakingController.close();
  }
}

class MockWakePhraseStorage implements WakePhraseStorage {
  WakePhraseConfig config = WakePhraseConfig.jarvis;

  @override
  WakePhraseConfig get activeConfig => config;

  @override
  Future<void> resetToDefault() async {
    config = WakePhraseConfig.jarvis;
  }

  @override
  Future<WakePhraseConfig> loadConfig({bool reload = false}) async => config;

  @override
  Future<void> saveConfig(WakePhraseConfig newConfig) async {
    config = newConfig;
  }
}

class MockLlmService implements LlmReasoningService {
  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    return const LlmReasoningResult.success(answer: 'Mock response');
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
    return const LlmOrchestrationResult.success(content: 'Mock orchestration');
  }

  @override
  Future<Map<String, dynamic>> searchWeb({required String query, String? searchType}) async {
    return <String, dynamic>{'results': <dynamic>[]};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Go to Sleep — Floating Orb and Voice Acknowledgment Regression Suite', () {
    const MethodChannel overlayChannel = MethodChannel(FloatingOverlayService.channelName);
    late List<MethodCall> overlayCalls;
    late FloatingOverlayService overlayService;
    late MockAudioCaptureService audioCaptureService;
    late MockPermissionService permissionService;
    late MockAsrProvider asrProvider;
    late MockWakeWordService wakeWordService;
    late TestableTtsService ttsService;
    late MockWakePhraseStorage wakePhraseStorage;
    late ConversationContextTracker contextTracker;
    late PerformanceCoordinator performanceCoordinator;
    late ListeningController controller;

    setUp(() {
      overlayCalls = <MethodCall>[];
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
            return overlayCalls.any((c) => c.method == 'showOverlay') &&
                overlayCalls.lastWhere((c) => c.method == 'showOverlay' || c.method == 'hideOverlay').method == 'showOverlay';
          default:
            return null;
        }
      });

      overlayService = FloatingOverlayService(channel: overlayChannel);
      audioCaptureService = MockAudioCaptureService();
      permissionService = MockPermissionService();
      asrProvider = MockAsrProvider();
      wakeWordService = MockWakeWordService();
      ttsService = TestableTtsService();
      wakePhraseStorage = MockWakePhraseStorage();
      contextTracker = ConversationContextTracker();

      performanceCoordinator = PerformanceCoordinator(
        contextTracker: contextTracker,
        ttsService: ttsService,
        llmService: MockLlmService(),
      );

      controller = ListeningController(
        audioCaptureService: audioCaptureService,
        permissionService: permissionService,
        asrProvider: asrProvider,
        wakeWordService: wakeWordService,
        ttsService: ttsService,
        wakePhraseStorage: wakePhraseStorage,
        performanceCoordinator: performanceCoordinator,
        floatingOverlayService: overlayService,
        contextTracker: contextTracker,
        enableContinuousSession: true,
        speakGreeting: false,
      );
    });

    tearDown(() {
      controller.dispose();
      audioCaptureService.dispose();
      asrProvider.dispose();
      wakeWordService.dispose();
      ttsService.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(overlayChannel, null);
    });

    Future<void> simulateUserSpeech(String text) async {
      asrProvider.emitTranscript(text);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await controller.stopListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    test('1 & 2: When user says "Go to sleep", Jarvis speaks exact farewell and TTS plays before teardown', () async {
      await controller.startWakeWordMonitoring();
      expect(controller.state.status, ListeningStatus.wakeWordMonitoring);

      // 1. Wake word triggers session
      wakeWordService.triggerWakeWord('Jarvis');
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(controller.state.isSessionActive, isTrue);

      // 2. User speaks "Go to sleep"
      final int stopCountBeforeSleep = ttsService.stopCallCount;
      await simulateUserSpeech('Go to sleep.');

      // 3. Verify exact acknowledgment speech is triggered
      expect(ttsService.spokenHistory, contains("I'm going to sleep now. Say Jarvis whenever you need me."));
      expect(controller.state.status, ListeningStatus.returningToSleep);
      expect(ttsService.isSpeaking, isTrue);

      // 4. Sleep initiation must NOT stop TTS while acknowledgment speech is actively playing!
      expect(ttsService.stopCallCount, stopCountBeforeSleep);

      // 5. Simulate TTS finishes playback
      ttsService.simulateSpeechCompleted();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 6. After speech finishes, standby is restored
      expect(controller.state.status, ListeningStatus.wakeWordMonitoring);
      expect(controller.state.isSessionActive, isFalse);
    });

    test('3: Floating Jarvis orb disappears completely from the screen on sleep', () async {
      await controller.startWakeWordMonitoring();

      // Put controller in background mode
      controller.isAppInBackground = true;

      // Wake word triggers in background -> shows floating overlay
      wakeWordService.triggerWakeWord('Jarvis');
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(overlayCalls.any((call) => call.method == 'showOverlay'), isTrue);
      expect(overlayService.isOverlayShowing, isTrue);

      overlayCalls.clear();

      // User says "Go to sleep"
      await simulateUserSpeech('Go to sleep');

      // While TTS speaks farewell, overlay shows farewell
      expect(ttsService.isSpeaking, isTrue);
      expect(overlayCalls.any((call) => call.method == 'updateOverlay' && call.arguments['status'] == 'returningToSleep'), isTrue);

      // TTS finishes
      ttsService.simulateSpeechCompleted();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Floating orb must disappear completely!
      expect(overlayCalls.any((call) => call.method == 'hideOverlay'), isTrue);
      expect(overlayService.isOverlayShowing, isFalse);
    });

    test('4: Stop active listening and unnecessary audio processing immediately upon sleep command', () async {
      await controller.startWakeWordMonitoring();
      wakeWordService.triggerWakeWord('Jarvis');
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(asrProvider.isSessionActive, isTrue);
      final int initialStopCount = asrProvider.stopCallCount;

      // Spoken sleep command
      await simulateUserSpeech('That is all, go to sleep');

      // ASR must be stopped immediately (not waiting for TTS to finish!)
      expect(asrProvider.isSessionActive, isFalse);
      expect(asrProvider.stopCallCount, greaterThan(initialStopCount));
    });

    test('5: Keep only the required wake-word monitoring active in standby', () async {
      await controller.startWakeWordMonitoring();
      wakeWordService.triggerWakeWord('Jarvis');
      await Future<void>.delayed(const Duration(milliseconds: 100));

      await simulateUserSpeech('Sleep jarvis');
      ttsService.simulateSpeechCompleted();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Wake-word service must be running, not paused
      expect(controller.state.status, ListeningStatus.wakeWordMonitoring);
      expect(wakeWordService.isPaused, isFalse);
      expect(controller.state.isSessionActive, isFalse);
      expect(contextTracker.isSessionActive, isFalse);
    });

    test('6: Restore floating orb when Jarvis is activated again after sleep', () async {
      await controller.startWakeWordMonitoring();
      controller.isAppInBackground = true;

      // Turn 1: Wake -> Sleep
      wakeWordService.triggerWakeWord('Jarvis');
      await Future<void>.delayed(const Duration(milliseconds: 100));

      await simulateUserSpeech('Go to sleep');
      ttsService.simulateSpeechCompleted();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(overlayService.isOverlayShowing, isFalse);
      overlayCalls.clear();

      // Turn 2: Reactivated again after sleep
      wakeWordService.triggerWakeWord('Jarvis');
      await Future<void>.delayed(const Duration(milliseconds: 100));

      // Floating orb must be restored!
      expect(overlayCalls.any((call) => call.method == 'showOverlay'), isTrue);
      expect(overlayService.isOverlayShowing, isTrue);
      expect(controller.state.status, ListeningStatus.listening);
    });
  });
}
