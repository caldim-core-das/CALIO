import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/errors/failures.dart';
import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/core/utils/performance_logger.dart';
import 'package:online_siribot/features/listening/data/asr/asr_provider.dart';
import 'package:online_siribot/features/listening/data/asr/assemblyai_streaming_provider.dart';
import 'package:online_siribot/features/listening/data/models/audio_chunk.dart';
import 'package:online_siribot/features/listening/data/models/audio_config.dart';
import 'package:online_siribot/features/listening/data/models/speech_provider_type.dart';
import 'package:online_siribot/features/listening/data/models/transcription_result.dart';
import 'package:online_siribot/features/listening/data/services/audio_capture_service.dart';
import 'package:online_siribot/features/listening/data/services/audio_stream_processor.dart';
import 'package:online_siribot/features/listening/data/services/permission_service.dart';
import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/listening/domain/state/listening_state.dart';
import 'package:online_siribot/features/performance/domain/models/action_execution_result.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';

class _MockPermissionService implements PermissionService {
  AppPermissionStatus nextStatus = AppPermissionStatus.granted;

  @override
  Future<AppPermissionStatus> checkMicrophonePermission() async => nextStatus;

  @override
  Future<AppPermissionStatus> requestMicrophonePermission() async => nextStatus;
}

class _FakeAudioCaptureService implements AudioCaptureService {
  final StreamController<AudioCaptureStatus> _statusController =
      StreamController<AudioCaptureStatus>.broadcast();
  final StreamController<Uint8List> _audioController =
      StreamController<Uint8List>.broadcast();
  AudioCaptureStatus _status = AudioCaptureStatus.idle;
  int startCalls = 0;
  int stopCalls = 0;
  bool disposed = false;

  @override
  AudioCaptureStatus get status => _status;

  @override
  Stream<AudioCaptureStatus> get statusStream => _statusController.stream;

  @override
  Stream<Uint8List> get audioStream => _audioController.stream;

  void emitPcm(Uint8List bytes) {
    if (!disposed && !_audioController.isClosed) {
      _audioController.add(bytes);
    }
  }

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
    stopCalls++;
    _status = AudioCaptureStatus.idle;
    _statusController.add(_status);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    _status = AudioCaptureStatus.disposed;
    await _statusController.close();
    await _audioController.close();
  }
}

class _FakeAsrProvider implements AsrProvider {
  final StreamController<TranscriptionResult> _controller =
      StreamController<TranscriptionResult>.broadcast();
  bool _active = false;
  int startCount = 0;
  int stopCount = 0;
  int pauseCount = 0;
  int resumeCount = 0;
  int forceEndpointCount = 0;
  Completer<void>? forceEndpointGate;

  @override
  String get displayName => 'FakeASR';

  @override
  bool get isStreamingSupported => true;

  @override
  bool get isPaused => false;

  @override
  SpeechProviderType get providerType => SpeechProviderType.assemblyAi;

  @override
  bool get isSessionActive => _active;

  @override
  Future<void> initialize() async {}

  @override
  Stream<TranscriptionResult> startTranscription(Stream<AudioChunk> audioStream) {
    startCount++;
    _active = true;
    return _controller.stream;
  }

  void emitTranscript(TranscriptionResult result) {
    if (!_controller.isClosed) {
      _controller.add(result);
    }
  }

  @override
  void pauseTranscription() {
    pauseCount++;
  }

  @override
  void resumeTranscription() {
    resumeCount++;
  }

  @override
  Future<void> forceEndpoint() async {
    forceEndpointCount++;
    if (forceEndpointGate != null) {
      await forceEndpointGate!.future;
    }
  }

  @override
  Future<void> stopTranscription() async {
    stopCount++;
    _active = false;
  }

  @override
  Future<void> dispose() async {
    _active = false;
    await _controller.close();
  }
}

class _FakeTtsService implements TtsService {
  final StreamController<bool> _controller = StreamController<bool>.broadcast();
  bool _speaking = false;
  final List<String> spokenTexts = <String>[];
  int stopCalls = 0;
  bool disposed = false;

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

  void completeSpeech() {
    _speaking = false;
    _controller.add(false);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    if (_speaking) {
      _speaking = false;
      _controller.add(false);
    }
  }

  @override
  void dispose() {
    disposed = true;
    _controller.close();
  }
}

class _SlowPerformanceCoordinator implements PerformanceCoordinator {
  Completer<ActionExecutionResult>? pendingCompleter;
  int callCount = 0;

  @override
  final ConversationContextTracker contextTracker = ConversationContextTracker();

  @override
  Future<ActionExecutionResult> processAndExecute(
    String transcript, {
    String? imageBase64,
  }) async {
    callCount++;
    if (pendingCompleter != null) {
      return pendingCompleter!.future;
    }
    return const ActionExecutionResult(
      status: ActionExecutionStatus.success,
      message: 'Done',
      speechResponse: 'Done',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _loudPcmChunk({int sampleValue = 5000}) {
  final ByteData bd = ByteData(3200);
  for (int i = 0; i < 1600; i++) {
    bd.setInt16(i * 2, sampleValue, Endian.little);
  }
  return bd.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    PlatformAudioCaptureService.resetForTesting();
    PerformanceLogger.clear();
    ConversationContextTracker.resetSharedInstance();
  });

  group('P0 Memory & Resource Bounds', () {
    test('PerformanceLogger caps _history at maxHistoryEntries', () {
      for (int i = 0; i < PerformanceLogger.maxHistoryEntries + 50; i++) {
        PerformanceLogger.startTurn('utterance $i');
      }
      expect(PerformanceLogger.history.length, PerformanceLogger.maxHistoryEntries);
      expect(PerformanceLogger.history.first.rawUtterance, 'utterance 50');
      expect(PerformanceLogger.history.last.rawUtterance, 'utterance 149');
    });

    test('ConversationContextTracker bounds history and taskHistory', () {
      final ConversationContextTracker tracker = ConversationContextTracker();
      for (int i = 0; i < ConversationContextTracker.maxHistoryTurns + 20; i++) {
        tracker.recordTurn('user $i', 'assistant $i');
      }
      expect(tracker.history.length, ConversationContextTracker.maxHistoryTurns);
      expect(tracker.history.first['user'], 'user 20');

      for (int i = 0; i < ConversationContextTracker.maxTaskHistory + 15; i++) {
        tracker.startNewTask('task_$i');
        tracker.completeActiveTask();
      }
      expect(tracker.taskHistory.length, ConversationContextTracker.maxTaskHistory);
    });
  });

  group('P0 AudioCaptureService, TtsService & ASR Lifecycle', () {
    test('PlatformAudioCaptureService does not leak ref-count on permission denial and recovers on grant', () async {
      bool allowPermission = false;
      int startStreamCalls = 0;
      int stopStreamCalls = 0;

      const MethodChannel methodChannel = MethodChannel('test_audio_method_perm');
      const EventChannel eventChannel = EventChannel('test_audio_event_perm');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        switch (call.method) {
          case 'checkPermission':
            return allowPermission;
          case 'requestPermission':
            return allowPermission ? 'granted' : 'denied';
          case 'startStream':
            startStreamCalls++;
            return null;
          case 'stopStream':
          case 'cancelStream':
            stopStreamCalls++;
            return null;
        }
        return null;
      });

      final PlatformAudioCaptureService service = PlatformAudioCaptureService(
        methodChannel: methodChannel,
        eventChannel: eventChannel,
      );

      await expectLater(service.start(), throwsA(isA<PermissionFailure>()));
      expect(service.status, AudioCaptureStatus.error);
      expect(startStreamCalls, 0);

      // Now grant permission and start + stop: stopStream MUST be invoked (ref-count == 1 -> 0)
      allowPermission = true;
      await service.start();
      expect(service.status, AudioCaptureStatus.recording);
      expect(startStreamCalls, 1);

      await service.stop();
      expect(stopStreamCalls, 1);
      expect(service.status, AudioCaptureStatus.idle);

      await service.dispose();
    });

    test('PlatformAudioCaptureService.dispose cancels active stream, clears singleton, and blocks reuse', () async {
      int cancelCalls = 0;
      const MethodChannel methodChannel = MethodChannel('com.siribot.online_siribot/audio_record');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        switch (call.method) {
          case 'checkPermission':
            return true;
          case 'startStream':
            return null;
          case 'cancelStream':
          case 'stopStream':
            cancelCalls++;
            return null;
        }
        return null;
      });

      final PlatformAudioCaptureService first = PlatformAudioCaptureService.instance;
      await first.start();
      await first.dispose();

      expect(cancelCalls, 1);
      expect(first.status, AudioCaptureStatus.disposed);
      await expectLater(first.start(), throwsA(isA<AudioCaptureFailure>()));

      // Singleton accessor should return a fresh usable instance after dispose
      final PlatformAudioCaptureService second = PlatformAudioCaptureService.instance;
      expect(identical(first, second), isFalse);
      await second.dispose();
    });

    test('AssemblyAiStreamingAsrProvider.dispose preserves AsrConnectionState.disposed', () async {
      final AssemblyAiStreamingAsrProvider provider = AssemblyAiStreamingAsrProvider();
      await provider.dispose();
      expect(provider.connectionState, AsrConnectionState.disposed);
    });

    test('MethodChannelTtsService.dispose clears shared instance and ignores late native callbacks', () async {
      const MethodChannel channel = MethodChannel('com.siribot.online_siribot/tts');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async => null);

      final MethodChannelTtsService tts = MethodChannelTtsService();
      tts.dispose();

      // Late native callback should not throw StateError on closed stream
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(const MethodCall('onTtsStart', <String, dynamic>{})),
        (ByteData? _) {},
      );

      // Recreating default factory yields a fresh instance
      final MethodChannelTtsService fresh = MethodChannelTtsService();
      expect(identical(tts, fresh), isFalse);
      fresh.dispose();
    });
  });

  group('P0 ListeningController Races & Barge-In Prep', () {
    test('stopListening() is re-entrant safe when invoked concurrently', () async {
      final _FakeAudioCaptureService capture = _FakeAudioCaptureService();
      final _FakeAsrProvider asr = _FakeAsrProvider();
      final _FakeTtsService tts = _FakeTtsService();
      final _MockPermissionService perm = _MockPermissionService();
      final _SlowPerformanceCoordinator coordinator = _SlowPerformanceCoordinator();

      final ListeningController controller = ListeningController(
        audioCaptureService: capture,
        audioProcessor: AudioStreamProcessor(),
        permissionService: perm,
        asrProvider: asr,
        ttsService: tts,
        performanceCoordinator: coordinator,
        enableContinuousSession: true,
      );

      await controller.startListening();
      expect(controller.state.isListening, isTrue);

      // Emit interim transcript so stopListening() awaits forceEndpoint()
      asr.emitTranscript(TranscriptionResult(
        text: 'open youtube',
        isFinal: false,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(Duration.zero);

      final Completer<void> endpointGate = Completer<void>();
      asr.forceEndpointGate = endpointGate;

      // Trigger two concurrent stopListening calls
      final Future<void> f1 = controller.stopListening();
      final Future<void> f2 = controller.stopListening();

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(asr.forceEndpointCount, 1);

      asr.emitTranscript(TranscriptionResult(
        text: 'open youtube',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      endpointGate.complete();
      await Future.wait(<Future<void>>[f1, f2]);

      expect(coordinator.callCount, 1);
      controller.dispose();
    });

    test('interruptSpeakingAndListen() stops TTS, invalidates stale LLM response, and resumes ASR', () async {
      final _FakeAudioCaptureService capture = _FakeAudioCaptureService();
      final _FakeAsrProvider asr = _FakeAsrProvider();
      final _FakeTtsService tts = _FakeTtsService();
      final _MockPermissionService perm = _MockPermissionService();
      final _SlowPerformanceCoordinator coordinator = _SlowPerformanceCoordinator();

      final ListeningController controller = ListeningController(
        audioCaptureService: capture,
        audioProcessor: AudioStreamProcessor(),
        permissionService: perm,
        asrProvider: asr,
        ttsService: tts,
        performanceCoordinator: coordinator,
        enableContinuousSession: true,
        enableBargeIn: true,
      );

      await controller.startListening();
      asr.emitTranscript(TranscriptionResult(
        text: 'tell me a story',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(Duration.zero);

      final Completer<ActionExecutionResult> slowLlm = Completer<ActionExecutionResult>();
      coordinator.pendingCompleter = slowLlm;

      // Start turn 1 (slow LLM in flight) and simulate TTS speaking
      final Future<void> stopFuture = controller.stopListening();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tts.speak('Earlier response');
      expect(tts.isSpeaking, isTrue);

      // User interrupts!
      await controller.interruptSpeakingAndListen();
      expect(tts.isSpeaking, isFalse);
      expect(tts.stopCalls, greaterThanOrEqualTo(1));
      expect(controller.state.status, ListeningStatus.listening);

      // Complete the stale LLM request after interruption: must NOT move back to speaking
      slowLlm.complete(const ActionExecutionResult(
        status: ActionExecutionStatus.success,
        message: 'Stale story',
        speechResponse: 'Stale story',
      ));
      await stopFuture;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.state.status, ListeningStatus.listening);
      expect(controller.state.latestActionResult, isNull);
      controller.dispose();
    });

    test('Bounded PCM onset ring buffer never exceeds maxOnsetRingBufferChunks', () async {
      final _FakeAudioCaptureService capture = _FakeAudioCaptureService();
      final _FakeAsrProvider asr = _FakeAsrProvider();
      final _FakeTtsService tts = _FakeTtsService();
      final _MockPermissionService perm = _MockPermissionService();

      final ListeningController controller = ListeningController(
        audioCaptureService: capture,
        audioProcessor: AudioStreamProcessor(),
        permissionService: perm,
        asrProvider: asr,
        ttsService: tts,
        enableBargeIn: true,
      );

      await controller.startListening();
      await tts.speak('Speaking');

      final Uint8List quietChunk = _loudPcmChunk(sampleValue: 10);
      for (int i = 0; i < 30; i++) {
        capture.emitPcm(quietChunk);
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(
        controller.onsetRingBuffer.length,
        lessThanOrEqualTo(ListeningController.maxOnsetRingBufferChunks),
      );
      controller.dispose();
    });

    test('AudioConfig defaults to MIC source while preserving 16kHz mono PCM16 stream parameters', () async {
      const AudioConfig config = AudioConfig();
      expect(config.audioSource, equals('MIC'));
      expect(config.sampleRate, equals(16000));
      expect(config.bitDepth, equals(16));
      expect(config.channels, equals(1));
      expect(config.chunkDurationMs, equals(100));
      expect(config.chunkSizeBytes, equals(3200));

      final List<MethodCall> methodCalls = <MethodCall>[];
      const MethodChannel channel = MethodChannel('test_audio_mic_config_method');
      const EventChannel eventChannel = EventChannel('test_audio_mic_config_event');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        methodCalls.add(call);
        if (call.method == 'checkPermission') return true;
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final PlatformAudioCaptureService service = PlatformAudioCaptureService(
        methodChannel: channel,
        eventChannel: eventChannel,
      );
      await service.start(config: config);

      final MethodCall startCall = methodCalls.firstWhere((MethodCall c) => c.method == 'startStream');
      expect(startCall.arguments, equals(<String, dynamic>{
        'sampleRate': 16000,
        'channels': 1,
        'bitDepth': 16,
        'chunkSizeBytes': 3200,
        'audioSource': 'MIC',
      }));
      await service.stop();
    });
  });
}
