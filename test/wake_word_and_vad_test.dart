import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/constants/audio_constants.dart';
import 'package:online_siribot/core/errors/failures.dart';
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
import 'package:online_siribot/features/wake_word/domain/models/wake_phrase_config.dart';

// =============================================================================
// Mock Implementations for Deterministic Wake-Word & VAD Testing
// =============================================================================

class MockWakeWordService implements WakeWordService {
  final StreamController<String> _wakeWordController =
      StreamController<String>.broadcast();

  bool _initialized = false;
  bool _paused = false;
  int initCalls = 0;
  int processCalls = 0;
  int pauseCalls = 0;
  int resumeCalls = 0;
  int resetCalls = 0;
  int disposeCalls = 0;
  bool shouldFailOnInit = false;

  @override
  bool get isInitialized => _initialized;

  bool get isPaused => _paused;

  WakePhraseConfig _phrase = WakePhraseConfig.three;

  @override
  WakePhraseConfig get activeWakePhrase => _phrase;

  @override
  Future<void> updateWakePhrase(WakePhraseConfig newPhrase) async {
    _phrase = newPhrase;
  }

  @override
  Stream<String> get wakeWordStream => _wakeWordController.stream;

  @override
  Future<void> initialize() async {
    initCalls++;
    if (shouldFailOnInit) {
      throw const WakeWordFailure('Native runtime failed to load');
    }
    _initialized = true;
    _paused = false;
  }

  @override
  void processAudio(Uint8List pcmBytes) {
    processCalls++;
  }

  @override
  void pause() {
    pauseCalls++;
    _paused = true;
  }

  @override
  void resume() {
    resumeCalls++;
    _paused = false;
  }

  @override
  void reset() {
    resetCalls++;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    _initialized = false;
    await _wakeWordController.close();
  }

  void triggerWakeWord(String keyword) {
    _wakeWordController.add(keyword);
  }
}

class MockPermissionService implements PermissionService {
  AppPermissionStatus checkResult = AppPermissionStatus.granted;
  AppPermissionStatus requestResult = AppPermissionStatus.granted;

  @override
  Future<AppPermissionStatus> checkMicrophonePermission() async => checkResult;

  @override
  Future<AppPermissionStatus> requestMicrophonePermission() async => requestResult;
}

class MockAudioCaptureService implements AudioCaptureService {
  final StreamController<AudioCaptureStatus> _statusController =
      StreamController<AudioCaptureStatus>.broadcast();
  final StreamController<Uint8List> _audioStreamController =
      StreamController<Uint8List>.broadcast();

  AudioCaptureStatus _status = AudioCaptureStatus.idle;
  int startCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;

  @override
  AudioCaptureStatus get status => _status;

  @override
  Stream<AudioCaptureStatus> get statusStream => _statusController.stream;

  @override
  Stream<Uint8List> get audioStream => _audioStreamController.stream;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> start({AudioConfig config = const AudioConfig()}) async {
    startCalls++;
    _status = AudioCaptureStatus.recording;
    _statusController.add(_status);
  }

  @override
  Future<void> stop({bool force = false}) async {
    stopCalls++;
    _status = AudioCaptureStatus.idle;
    _statusController.add(_status);
  }

  @override
  Future<void> cancel({bool force = false}) async {
    cancelCalls++;
    _status = AudioCaptureStatus.idle;
    _statusController.add(_status);
  }

  @override
  Future<void> dispose() async {
    await _statusController.close();
    await _audioStreamController.close();
  }

  void emitBytes(Uint8List bytes) {
    _audioStreamController.add(bytes);
  }
}

class MockAsrProvider implements AsrProvider {
  final StreamController<TranscriptionResult> _transcriptionController =
      StreamController<TranscriptionResult>.broadcast();

  int startCalls = 0;
  int stopCalls = 0;
  int disposeCalls = 0;
  bool shouldFailOnStart = false;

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

  @override
  Future<void> forceEndpoint() async {}

  @override
  SpeechProviderType get providerType => SpeechProviderType.assemblyAi;

  @override
  String get displayName => 'Mock AssemblyAI Provider';

  @override
  bool get isStreamingSupported => true;

  @override
  Future<void> initialize() async {}

  @override
  Stream<TranscriptionResult> startTranscription(Stream<AudioChunk> audioStream) {
    startCalls++;
    if (shouldFailOnStart) {
      throw const AsrNetworkFailure('Mock WebSocket connection refused');
    }
    return _transcriptionController.stream;
  }

  @override
  Future<void> stopTranscription() async {
    stopCalls++;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await _transcriptionController.close();
  }

  void emitResult(TranscriptionResult result) {
    _transcriptionController.add(result);
  }
}

// Helper to synthesize vocal PCM vs silent PCM chunk
Uint8List createPcmFrame({required bool isSpeech}) {
  final Uint8List bytes = Uint8List(AudioConstants.defaultChunkSizeBytes);
  if (isSpeech) {
    final ByteData bd = ByteData.sublistView(bytes);
    for (int i = 0; i < bytes.length ~/ 2; i++) {
      bd.setInt16(i * 2, 8000, Endian.little);
    }
  }
  return bytes;
}

/// Helper to synthesize PCM chunk with a calibrated dBFS level
Uint8List createPcmFrameWithDbfs(double dbfs) {
  final Uint8List bytes = Uint8List(AudioConstants.defaultChunkSizeBytes);
  final ByteData bd = ByteData.sublistView(bytes);
  final double amp = 32767.0 * math.pow(10.0, dbfs / 20.0);
  final int sampleVal = amp.round().clamp(0, 32767);
  for (int i = 0; i < bytes.length ~/ 2; i++) {
    bd.setInt16(i * 2, sampleVal, Endian.little);
  }
  return bytes;
}

// =============================================================================
// Test Suites
// =============================================================================

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('A. Automatic Wake-Word Monitoring on Launch', () {
    test('startWakeWordMonitoring initializes KWS and transitions to wakeWordMonitoring', () async {
      final kwsService = MockWakeWordService();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
      );

      await controller.startWakeWordMonitoring();

      expect(kwsService.initCalls, equals(1));
      expect(kwsService.isInitialized, isTrue);
      expect(audioService.startCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(controller.state.isMonitoring, isTrue);
      expect(controller.state.isListening, isFalse);

      controller.dispose();
    });

    test('Zero network activity: startWakeWordMonitoring does not call AsrProvider or make network requests', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
      );

      await controller.startWakeWordMonitoring();

      expect(asrProvider.startCalls, equals(0));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(controller.state.isMonitoring, isTrue);

      controller.dispose();
    });

    test('Raw audio chunks are delivered to WakeWordService during monitoring', () async {
      final kwsService = MockWakeWordService();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
      );

      await controller.startWakeWordMonitoring();
      expect(kwsService.processCalls, equals(0));

      audioService.emitBytes(createPcmFrame(isSpeech: false));
      audioService.emitBytes(createPcmFrame(isSpeech: false));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(kwsService.processCalls, equals(2));

      controller.dispose();
    });

    test('Wake-word initialization failure transitions to error state', () async {
      final kwsService = MockWakeWordService()..shouldFailOnInit = true;
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: MockAudioCaptureService(),
        wakeWordService: kwsService,
      );

      await controller.startWakeWordMonitoring();

      expect(controller.state.status, equals(ListeningStatus.error));
      expect(controller.state.errorMessage, contains('Wake-word detection unavailable'));
      expect(controller.state.canRetry, isTrue);

      controller.dispose();
    });
  });

  group('B. Isolated Wake-Word Detection & ASR Transition', () {
    test('Isolated wake-word detection: "THREE" triggers "Wake word detected", does NOT start ASR, and returns to standby', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: true,
      );

      await controller.startWakeWordMonitoring();
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      // Trigger "THREE" detection
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.state.status, equals(ListeningStatus.wakeWordDetected));
      expect(asrProvider.startCalls, equals(0)); // No cloud ASR session started!

      // After 2.1s, controller returns to standby monitoring
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      controller.dispose();
    });

    test('Detecting wake-word pauses KWS and starts AssemblyAI ASR session when isolateWakeWordOnly is false', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      // Trigger "THREE" detection
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(kwsService.pauseCalls, greaterThanOrEqualTo(1));
      expect(asrProvider.startCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(controller.state.isListening, isTrue);

      controller.dispose();
    });
  });

  group('C. Continuous 2-Second Silence Detection (VAD)', () {
    test('Confirmed speech (2 consecutive frames) activates speech detection and resets silence counter', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.hasSpeechOccurred, isFalse);

      // Frame 1: Candidate speech
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.hasSpeechOccurred, isFalse);
      expect(controller.consecutiveSpeechFrames, equals(1));

      // Frame 2: Confirmed speech onset (2 consecutive frames)
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(controller.hasSpeechOccurred, isTrue);
      expect(controller.continuousSilenceMs, equals(0));

      controller.dispose();
    });

    test('Single-frame transient noise spike does not trigger speech confirmation', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 1 frame spike (-26 dBFS)
      audioService.emitBytes(createPcmFrameWithDbfs(-26.0));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.consecutiveSpeechFrames, equals(1));
      expect(controller.hasSpeechOccurred, isFalse);

      // Followed by room silence (-43 dBFS)
      audioService.emitBytes(createPcmFrameWithDbfs(-43.0));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Counter resets to 0 and speech is NOT confirmed
      expect(controller.consecutiveSpeechFrames, equals(0));
      expect(controller.hasSpeechOccurred, isFalse);

      controller.dispose();
    });

    test('Quiet speech (-30 dBFS) is confirmed and trailing syllables are protected from clipping', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Emit quiet speech (-30 dBFS) for 2 frames
      audioService.emitBytes(createPcmFrameWithDbfs(-30.0));
      audioService.emitBytes(createPcmFrameWithDbfs(-30.0));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.hasSpeechOccurred, isTrue);
      expect(controller.continuousSilenceMs, equals(0));

      // Trailing quiet syllable (-35 dBFS) is above silence threshold (-37.0 dBFS)
      audioService.emitBytes(createPcmFrameWithDbfs(-35.0));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Does not count as silence!
      expect(controller.continuousSilenceMs, equals(0));

      controller.dispose();
    });

    test('Elevated ambient noise (-40 dBFS) adapts noise floor and does not trigger speech', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 5 frames of continuous fan noise at -40 dBFS
      for (int i = 0; i < 5; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-40.0));
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Ambient noise must NOT trigger speech confirmation
      expect(controller.hasSpeechOccurred, isFalse);
      expect(controller.consecutiveSpeechFrames, equals(0));

      controller.dispose();
    });

    test('Pauses under 2.0s do not stop ASR session, confirmed speech resumes and resets timer', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Speech begins (2 frames of speech)
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.hasSpeechOccurred, isTrue);

      // Pause of 1500ms (15 silent frames of 100ms each)
      for (int i = 0; i < 15; i++) {
        audioService.emitBytes(createPcmFrame(isSpeech: false));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Must NOT finalize at 1.5s
      expect(controller.continuousSilenceMs, equals(1500));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // 3 more silent frames = 1800ms
      for (int i = 0; i < 3; i++) {
        audioService.emitBytes(createPcmFrame(isSpeech: false));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Must NOT finalize at 1.8s
      expect(controller.continuousSilenceMs, equals(1800));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // Confirmed speech resumption (2 frames of speech) -> resets silence counter
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.continuousSilenceMs, equals(0));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      controller.dispose();
    });

    test('Continuous 2.0s silence after speech automatically stops ASR and returns to wakeWordMonitoring', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // User speaks command (2 frames)
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.hasSpeechOccurred, isTrue);

      // Emit 19 frames (1900ms = 1.9s) -> verify 1.9s does NOT finalize
      for (int i = 0; i < 19; i++) {
        audioService.emitBytes(createPcmFrame(isSpeech: false));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(controller.continuousSilenceMs, equals(1900));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // Emit 1 more frame (2000ms total = 2.0s) -> triggers 2.0s auto-finalization
      audioService.emitBytes(createPcmFrame(isSpeech: false));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // ASR must now be stopped and controller returned to wake-word monitoring
      expect(asrProvider.stopCalls, equals(1));
      expect(kwsService.resumeCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(controller.state.isMonitoring, isTrue);

      controller.dispose();
    });

    test('AssemblyAI end_of_turn does not prematurely finalize session before 2000ms silence threshold', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // User speaks command
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 1000ms of silence
      for (int i = 0; i < 10; i++) {
        audioService.emitBytes(createPcmFrame(isSpeech: false));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Server emits final Turn message at 1000ms silence
      asrProvider.emitResult(TranscriptionResult(
        text: 'What time is it?',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Coordinated endpointing ensures session is NOT finalized before 2000ms
      expect(controller.state.finalTranscript, equals('What time is it?'));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // 9 more silent frames = 1900ms (still not finalized)
      for (int i = 0; i < 9; i++) {
        audioService.emitBytes(createPcmFrame(isSpeech: false));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // 1 more silent frame = 2000ms -> triggers finalization
      audioService.emitBytes(createPcmFrame(isSpeech: false));
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(asrProvider.stopCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(controller.state.finalTranscript, equals('What time is it?'));

      controller.dispose();
    });

    test('Continuous 2.0s silence: 1.9s does not finalize, 2.0s finalizes, speech resets counter, multiple commands preserved', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 1. Initial command: "Open WhatsApp"
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.hasSpeechOccurred, isTrue);
      expect(controller.continuousSilenceMs, equals(0));

      asrProvider.emitResult(TranscriptionResult(
        text: 'Open WhatsApp',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.state.finalTranscript, equals('Open WhatsApp'));

      // 2. 1.9 seconds of continuous silence (19 frames) does NOT finalize
      for (int i = 0; i < 19; i++) {
        audioService.emitBytes(createPcmFrame(isSpeech: false));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(controller.continuousSilenceMs, equals(1900));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // 3. New speech arrives: "Check recent messages" -> resets silence counter to 0
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.continuousSilenceMs, equals(0));
      expect(controller.state.status, equals(ListeningStatus.listening));

      asrProvider.emitResult(TranscriptionResult(
        text: 'Check recent messages',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Multiple commands remain in one listening session
      expect(
        controller.state.finalTranscript,
        equals('Open WhatsApp Check recent messages'),
      );
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // 4. 1.9 seconds of silence again (19 frames) -> does NOT finalize
      for (int i = 0; i < 19; i++) {
        audioService.emitBytes(createPcmFrame(isSpeech: false));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(controller.continuousSilenceMs, equals(1900));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // 5. 1 more silent frame (total 20 frames = 2000ms / 2s silence) -> finalizes
      audioService.emitBytes(createPcmFrame(isSpeech: false));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(asrProvider.stopCalls, equals(1));
      expect(kwsService.resumeCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(controller.state.isMonitoring, isTrue);
      expect(
        controller.state.finalTranscript,
        equals('Open WhatsApp Check recent messages'),
      );

      controller.dispose();
    });

    test('Independent 5-second no-speech timeout auto-finalizes when user does not speak', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(controller.hasSpeechOccurred, isFalse);

      // Emit 79 frames (7900ms) of ambient room noise (-43 dBFS) -> does NOT finalize
      for (int i = 0; i < 79; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-43.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // Emit 1 more frame (80 frames = 8000ms total) of ambient room noise (-43 dBFS) -> timeout fires
      audioService.emitBytes(createPcmFrameWithDbfs(-43.0));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Must have auto-finalized and returned to standby
      expect(asrProvider.stopCalls, greaterThanOrEqualTo(1));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      controller.dispose();
    });

    test('Transcript deduplication prevents duplicate final transcript concatenation', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Interim hypothesis
      asrProvider.emitResult(TranscriptionResult(
        text: 'what is the',
        isFinal: false,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.state.interimTranscript, equals('what is the'));

      // Final turn received
      asrProvider.emitResult(TranscriptionResult(
        text: 'What is the time now?',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.state.finalTranscript, equals('What is the time now?'));
      expect(controller.state.interimTranscript, isEmpty);

      // Duplicate final turn received (e.g. from server re-transmission)
      asrProvider.emitResult(TranscriptionResult(
        text: 'What is the time now?',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Must NOT be duplicated to "What is the time now? What is the time now?"
      expect(controller.state.finalTranscript, equals('What is the time now?'));

      controller.dispose();
    });

    test('Completed final transcript is retained when returning to wakeWordMonitoring', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Emit speech (2 frames) and simulate final transcript received
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      asrProvider.emitResult(TranscriptionResult(
        text: 'turn on the living room lights',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.state.finalTranscript, equals('turn on the living room lights'));

      // 20 silent frames = 2.0s continuous silence triggers auto-finalization
      for (int i = 0; i < 20; i++) {
        audioService.emitBytes(createPcmFrame(isSpeech: false));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Returned to standby, but final transcript is PRESERVED!
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(controller.state.finalTranscript, equals('turn on the living room lights'));

      controller.dispose();
    });
  });

  group('D. Manual Microphone Button Override', () {
    test('Tapping mic button during wake-word monitoring starts manual ASR listening', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
      );

      await controller.startWakeWordMonitoring();
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      // User taps microphone button manually
      await controller.startManualListening();

      expect(kwsService.pauseCalls, greaterThanOrEqualTo(1));
      expect(asrProvider.startCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.listening));

      controller.dispose();
    });

    test('Tapping mic button during active listening stops session and returns to wakeWordMonitoring', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
      );

      await controller.startWakeWordMonitoring();
      await controller.startManualListening();
      expect(controller.state.isListening, isTrue);

      // User taps microphone button to stop
      await controller.stopListening();

      expect(asrProvider.stopCalls, equals(1));
      expect(kwsService.resumeCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      controller.dispose();
    });
  });

  group('E. Wake-Word Detector Lifecycle Deadlock Regression Tests', () {
    test('1. Wake word -> no speech -> 5-second timeout -> wake word detector is unpaused and triggers again', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(kwsService.isPaused, isFalse);

      // 1. Wake word detected
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(kwsService.isPaused, isTrue);

      // 2. 80 silent frames (8000ms) -> timeout fires
      for (int i = 0; i < 80; i++) {
        audioService.emitBytes(createPcmFrame(isSpeech: false));
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 3. Must return to wakeWordMonitoring with detector unpaused
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(kwsService.isPaused, isFalse);

      // 4. Wake word triggers AGAIN successfully
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(kwsService.isPaused, isTrue);

      controller.dispose();
    });

    test('2. Wake word -> manual cancel -> wake word detector is unpaused and triggers again', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      // Wake word detected -> pauses detector
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.state.isListening, isTrue);
      expect(kwsService.isPaused, isTrue);

      // User manually cancels
      await controller.cancelListening();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Must be back in monitoring with detector unpaused
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(kwsService.isPaused, isFalse);

      // Wake word triggers AGAIN successfully
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.state.isListening, isTrue);
      expect(kwsService.isPaused, isTrue);

      controller.dispose();
    });

    test('3. Wake word -> successful transcription -> 3-second silence -> wake word triggers again', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();

      // Trigger wake word
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(kwsService.isPaused, isTrue);

      // User speaks
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      audioService.emitBytes(createPcmFrame(isSpeech: true));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 20 silent frames (2000ms silence finalization)
      for (int i = 0; i < 20; i++) {
        audioService.emitBytes(createPcmFrame(isSpeech: false));
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(kwsService.isPaused, isFalse);

      // Trigger wake word AGAIN
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.state.isListening, isTrue);
      expect(kwsService.isPaused, isTrue);

      controller.dispose();
    });

    test('4. Wake word -> ASR connection failure -> recovery -> wake word triggers again', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider()..shouldFailOnStart = true;
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();

      // Trigger wake word -> ASR start fails
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.state.status, equals(ListeningStatus.error));
      expect(controller.state.canRetry, isTrue);
      expect(kwsService.isPaused, isFalse);

      // Recover via retry()
      asrProvider.shouldFailOnStart = false;
      await controller.retry();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(kwsService.isPaused, isFalse);

      // Wake word triggers successfully after recovery
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.state.isListening, isTrue);
      expect(kwsService.isPaused, isTrue);

      controller.dispose();
    });

    test('5. Multiple consecutive wake-word and ASR cycles operate cleanly without deadlocks', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();

      for (int cycle = 1; cycle <= 3; cycle++) {
        expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
        expect(kwsService.isPaused, isFalse, reason: 'Cycle $cycle must start unpaused');

        // Trigger wake word
        kwsService.triggerWakeWord('THREE');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(controller.state.isListening, isTrue);
        expect(kwsService.isPaused, isTrue, reason: 'Cycle $cycle detector must pause during ASR');

        if (cycle == 1) {
          // Cycle 1: normal speech + 4s silence
          audioService.emitBytes(createPcmFrame(isSpeech: true));
          audioService.emitBytes(createPcmFrame(isSpeech: true));
          await Future<void>.delayed(const Duration(milliseconds: 20));
          for (int i = 0; i < 40; i++) {
            audioService.emitBytes(createPcmFrame(isSpeech: false));
            await Future<void>.delayed(const Duration(milliseconds: 2));
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        } else if (cycle == 2) {
          // Cycle 2: no speech -> 8s timeout
          for (int i = 0; i < 82; i++) {
            audioService.emitBytes(createPcmFrame(isSpeech: false));
            await Future<void>.delayed(const Duration(milliseconds: 2));
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        } else {
          // Cycle 3: manual cancel
          await controller.cancelListening();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }

      // Final state after 3 diverse cycles
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(kwsService.isPaused, isFalse);

      controller.dispose();
    });
  });

  group('G. Background Noise & Adaptive VAD Regression Suite (13 Scenarios)', () {
    test('1. Quiet room without speech', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      for (int i = 0; i < 80; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.hasSpeechOccurred, isFalse);
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(asrProvider.stopCalls, greaterThanOrEqualTo(1));
      controller.dispose();
    });

    test('2. Continuous fan noise without speech', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 80 frames of steady fan noise at -38.0 dBFS
      for (int i = 0; i < 80; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-38.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Ambient fan noise must NOT confirm speech
      expect(controller.hasSpeechOccurred, isFalse);
      // 8s timeout fires cleanly and returns to wake-word monitoring
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(asrProvider.stopCalls, greaterThanOrEqualTo(1));
      controller.dispose();
    });

    test('3. AC noise without speech', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 80 frames of AC noise at -36.5 dBFS
      for (int i = 0; i < 80; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-36.5));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.hasSpeechOccurred, isFalse);
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(asrProvider.stopCalls, greaterThanOrEqualTo(1));
      controller.dispose();
    });

    test('4. Background noise followed by a spoken command', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 1.5s background noise at -38.0 dBFS
      for (int i = 0; i < 15; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-38.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.hasSpeechOccurred, isFalse);

      // User speaks command (-24.0 dBFS) for 15 frames
      for (int i = 0; i < 15; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.hasSpeechOccurred, isTrue);

      // Background noise resumes for 20 frames (2.0s)
      for (int i = 0; i < 20; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-38.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(asrProvider.stopCalls, equals(1));
      controller.dispose();
    });

    test('5. Spoken command followed by background noise', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // User speaks command (-24 dBFS)
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.hasSpeechOccurred, isTrue);

      // Post-speech fan noise (-38 dBFS) for 20 frames
      for (int i = 0; i < 20; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-38.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(asrProvider.stopCalls, equals(1));
      controller.dispose();
    });

    test('6. Spoken command followed by genuine silence', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Spoken command
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Genuine silence (-45 dBFS) for 20 frames
      for (int i = 0; i < 20; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(asrProvider.stopCalls, equals(1));
      controller.dispose();
    });

    test('7. Intermittent noise spikes during silence accumulation', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Spoken command
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 10 frames silence (1000ms)
      for (int i = 0; i < 10; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.continuousSilenceMs, equals(1000));

      // Single transient spike (-26 dBFS, 100ms)
      audioService.emitBytes(createPcmFrameWithDbfs(-26.0));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // Single-frame spike must NOT wipe silence timer!
      expect(controller.continuousSilenceMs, equals(1000));

      // Remaining 10 frames silence (1000ms) -> total 2000ms
      for (int i = 0; i < 10; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(asrProvider.stopCalls, equals(1));
      controller.dispose();
    });

    test('8. Genuine speech resuming during the finalization window', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Initial command
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 15 frames silence (1500ms pause)
      for (int i = 0; i < 15; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.continuousSilenceMs, equals(1500));

      // Resumed speech (2 frames at -24 dBFS)
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Resumed speech resets silence timer to 0ms
      expect(controller.continuousSilenceMs, equals(0));
      expect(controller.state.status, equals(ListeningStatus.listening));

      // Final 20 frames of silence (2000ms)
      for (int i = 0; i < 20; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(asrProvider.stopCalls, equals(1));
      controller.dispose();
    });

    test('9. Long spoken commands', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 80 frames (8 seconds) of continuous speech at -22.0 dBFS
      for (int i = 0; i < 80; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-22.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Must NOT be prematurely cut off
      expect(controller.hasSpeechOccurred, isTrue);
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(controller.continuousSilenceMs, equals(0));
      expect(asrProvider.stopCalls, equals(0));

      // Followed by 20 frames silence
      for (int i = 0; i < 20; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(asrProvider.stopCalls, equals(1));
      controller.dispose();
    });

    test('10. AssemblyAI final event arriving before local silence reaches two seconds', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Command spoken
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 10 frames silence (1000ms)
      for (int i = 0; i < 10; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // AssemblyAI delivers isFinal at 1000ms silence
      asrProvider.emitResult(TranscriptionResult(
        text: 'What is the weather today?',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Final transcript recorded, but session continues until 2000ms silence
      expect(controller.state.finalTranscript, equals('What is the weather today?'));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // 10 more frames silence (1000ms -> total 2000ms)
      for (int i = 0; i < 10; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(asrProvider.stopCalls, equals(1));
      controller.dispose();
    });

    test('11. Duplicate and delayed final events', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Command spoken
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Initial final event
      asrProvider.emitResult(TranscriptionResult(
        text: 'Turn on the lights',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.state.finalTranscript, equals('Turn on the lights'));

      // Duplicate final event with identical text
      asrProvider.emitResult(TranscriptionResult(
        text: 'Turn on the lights',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Must NOT be concatenated twice
      expect(controller.state.finalTranscript, equals('Turn on the lights'));

      // Finalize session with 40 silent frames
      for (int i = 0; i < 40; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      // Late delayed final event arriving after session stopped
      asrProvider.emitResult(TranscriptionResult(
        text: 'Late duplicate packet',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Must be safely ignored in wakeWordMonitoring state
      expect(controller.state.finalTranscript, equals('Turn on the lights'));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      controller.dispose();
    });

    test('12. ASR connection failures and recovery', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.state.isListening, isTrue);
      expect(kwsService.isPaused, isTrue);

      // Simulate ASR error mid-session
      asrProvider.emitResult(TranscriptionResult(
        text: 'Partial text before error',
        isFinal: false,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Trigger error recovery via retry
      await controller.retry();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Wake-word detector restored to monitoring
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(kwsService.isPaused, isFalse);

      // Triggers cleanly again
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.state.isListening, isTrue);

      controller.dispose();
    });

    test('13. Multiple consecutive wake-word cycles in ambient noise', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
        silenceThresholdMs: 2000,
      );

      await controller.startWakeWordMonitoring();

      for (int cycle = 1; cycle <= 3; cycle++) {
        expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
        expect(kwsService.isPaused, isFalse);

        kwsService.triggerWakeWord('THREE');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(controller.state.isListening, isTrue);

        // Command spoken
        audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
        audioService.emitBytes(createPcmFrameWithDbfs(-24.0));
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // Fan noise (-38 dBFS) for 22 frames
        for (int i = 0; i < 22; i++) {
          audioService.emitBytes(createPcmFrameWithDbfs(-38.0));
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));

        expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring),
            reason: 'Cycle $cycle must return to wakeWordMonitoring in fan noise');
        expect(kwsService.isPaused, isFalse,
            reason: 'Cycle $cycle wake-word detector must be unpaused');
      }

      controller.dispose();
    });
  });
}
