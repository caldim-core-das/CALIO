import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/constants/audio_constants.dart';
import 'package:online_siribot/core/errors/failures.dart';
import 'package:online_siribot/features/listening/data/asr/asr_provider.dart';
import 'package:online_siribot/features/listening/data/asr/candidates/azure_speech_candidate.dart';
import 'package:online_siribot/features/listening/data/asr/candidates/deepgram_candidate.dart';
import 'package:online_siribot/features/listening/data/asr/candidates/google_stt_candidate.dart';
import 'package:online_siribot/features/listening/data/models/audio_chunk.dart';
import 'package:online_siribot/features/listening/data/models/audio_config.dart';
import 'package:online_siribot/features/listening/data/models/speech_provider_type.dart';
import 'package:online_siribot/features/listening/data/models/transcription_result.dart';
import 'package:online_siribot/features/listening/data/services/audio_capture_service.dart';
import 'package:online_siribot/features/listening/data/services/audio_stream_processor.dart';
import 'package:online_siribot/features/listening/data/services/permission_service.dart';
import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/listening/domain/state/listening_state.dart';

// =============================================================================
// Mock Implementations for Deterministic Testing
// =============================================================================

class MockPermissionService implements PermissionService {
  AppPermissionStatus checkResult = AppPermissionStatus.granted;
  AppPermissionStatus requestResult = AppPermissionStatus.granted;

  int checkCalls = 0;
  int requestCalls = 0;

  @override
  Future<AppPermissionStatus> checkMicrophonePermission() async {
    checkCalls++;
    return checkResult;
  }

  @override
  Future<AppPermissionStatus> requestMicrophonePermission() async {
    requestCalls++;
    return requestResult;
  }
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
  int disposeCalls = 0;
  bool shouldFailOnStart = false;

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
    if (shouldFailOnStart) {
      _status = AudioCaptureStatus.error;
      _statusController.add(_status);
      throw const AudioCaptureFailure('Hardware initialization failed');
    }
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
    disposeCalls++;
    _status = AudioCaptureStatus.disposed;
    await _statusController.close();
    await _audioStreamController.close();
  }

  void emitBytes(Uint8List bytes) {
    _audioStreamController.add(bytes);
  }

  void emitError(dynamic error) {
    _audioStreamController.addError(error);
  }
}

class MockAsrProvider implements AsrProvider {
  final StreamController<TranscriptionResult> _transcriptionController =
      StreamController<TranscriptionResult>.broadcast();

  int startCalls = 0;
  int stopCalls = 0;
  int disposeCalls = 0;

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
  SpeechProviderType get providerType => SpeechProviderType.deepgram;

  @override
  String get displayName => 'Mock ASR Provider';

  @override
  bool get isStreamingSupported => true;

  @override
  Future<void> initialize() async {}

  @override
  Stream<TranscriptionResult> startTranscription(Stream<AudioChunk> audioStream) {
    startCalls++;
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

  void emitError(dynamic error) {
    _transcriptionController.addError(error);
  }
}

// =============================================================================
// Test Suites
// =============================================================================

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. Initial State & Configuration Tests', () {
    test('Default ListeningState has expected idle properties', () {
      const state = ListeningState();
      expect(state.status, equals(ListeningStatus.idle));
      expect(state.isIdle, isTrue);
      expect(state.isListening, isFalse);
      expect(state.hasError, isFalse);
      expect(state.audioEnergy, equals(0.0));
      expect(state.interimTranscript, equals(''));
      expect(state.finalTranscript, equals(''));
      expect(state.errorMessage, isNull);
      expect(state.canRetry, isFalse);
      expect(state.formattedDuration, equals('00:00'));
    });

    test('AudioConfig calculates expected frame bytes for 16kHz mono', () {
      const config = AudioConfig();
      expect(config.sampleRate, equals(16000));
      expect(config.bitDepth, equals(16));
      expect(config.channels, equals(1));
      expect(config.chunkDurationMs, equals(100));
      // 16000 * 0.1 * 2 * 1 = 3200 bytes
      expect(config.chunkSizeBytes, equals(AudioConstants.defaultChunkSizeBytes));
      expect(config.chunkSizeBytes, equals(3200));
    });
  });

  group('2. Microphone Permission Handling Tests', () {
    test('Permission granted starts audio recording directly', () async {
      final permService = MockPermissionService();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: permService,
        audioCaptureService: audioService,
      );

      await controller.startListening();

      expect(permService.checkCalls, equals(1));
      expect(permService.requestCalls, equals(0));
      expect(audioService.startCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(controller.state.isListening, isTrue);

      controller.dispose();
    });

    test('Permission denied initially but granted on request succeeds', () async {
      final permService = MockPermissionService()
        ..checkResult = AppPermissionStatus.denied
        ..requestResult = AppPermissionStatus.granted;
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: permService,
        audioCaptureService: audioService,
      );

      await controller.startListening();

      expect(permService.checkCalls, equals(1));
      expect(permService.requestCalls, equals(1));
      expect(audioService.startCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.listening));

      controller.dispose();
    });

    test('Permission denied on request transitions to permissionDenied with retry', () async {
      final permService = MockPermissionService()
        ..checkResult = AppPermissionStatus.denied
        ..requestResult = AppPermissionStatus.denied;
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: permService,
        audioCaptureService: audioService,
      );

      await controller.startListening();

      expect(permService.checkCalls, equals(1));
      expect(permService.requestCalls, equals(1));
      expect(audioService.startCalls, equals(0));
      expect(controller.state.status, equals(ListeningStatus.permissionDenied));
      expect(controller.state.isPermissionDenied, isTrue);
      expect(controller.state.canRetry, isTrue);
      expect(controller.state.errorMessage, isNotNull);

      controller.dispose();
    });

    test('Permanently denied permission disables retry', () async {
      final permService = MockPermissionService()
        ..checkResult = AppPermissionStatus.denied
        ..requestResult = AppPermissionStatus.permanentlyDenied;
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: permService,
        audioCaptureService: audioService,
      );

      await controller.startListening();

      expect(controller.state.status, equals(ListeningStatus.permissionDenied));
      expect(controller.state.canRetry, isFalse);

      controller.dispose();
    });
  });

  group('3. Audio Stream Processor & Chunk Framing Tests', () {
    test('Buffers irregular chunks into exact 3200-byte frames', () async {
      final processor = AudioStreamProcessor(config: const AudioConfig());
      final rawController = StreamController<Uint8List>.broadcast();

      final List<AudioChunk> emittedChunks = <AudioChunk>[];
      processor.chunkStream.listen(emittedChunks.add);
      processor.start(rawController.stream);

      // Send 3 pieces: 1000 bytes, 2000 bytes, 500 bytes (total 3500 bytes)
      rawController.add(Uint8List(1000));
      rawController.add(Uint8List(2000));
      rawController.add(Uint8List(500));

      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Should have emitted exactly 1 full frame (3200 bytes)
      // and buffered remainder of 300 bytes
      expect(emittedChunks.length, equals(1));
      expect(emittedChunks[0].bytes.length, equals(3200));
      expect(emittedChunks[0].sequenceNumber, equals(0));
      expect(emittedChunks[0].isLast, isFalse);

      // Now stop -> flushes remainder of 300 bytes as final chunk
      processor.stop();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(emittedChunks.length, equals(2));
      expect(emittedChunks[1].bytes.length, equals(300));
      expect(emittedChunks[1].sequenceNumber, equals(1));
      expect(emittedChunks[1].isLast, isTrue);

      await processor.dispose();
      await rawController.close();
    });

    test('RMS and normalized energy calculation on silent and vocal audio', () {
      // 1. Silent PCM (all zeroes)
      final Uint8List silence = Uint8List(3200);
      final double silentRms = AudioStreamProcessor.computeRms(silence);
      final double silentEnergy = AudioStreamProcessor.computeNormalizedEnergy(silentRms);
      final double silentDbfs = AudioStreamProcessor.computeDbfs(silentRms);

      expect(silentRms, equals(0.0));
      expect(silentEnergy, equals(0.0));
      expect(silentDbfs, equals(-96.0));

      // 2. Audible PCM with non-zero samples (amplitude 8000)
      final Uint8List vocalBytes = Uint8List(3200);
      final ByteData bd = ByteData.sublistView(vocalBytes);
      for (int i = 0; i < vocalBytes.length ~/ 2; i++) {
        bd.setInt16(i * 2, 8000, Endian.little);
      }

      final double vocalRms = AudioStreamProcessor.computeRms(vocalBytes);
      final double vocalEnergy = AudioStreamProcessor.computeNormalizedEnergy(vocalRms);
      final double vocalDbfs = AudioStreamProcessor.computeDbfs(vocalRms);

      expect(vocalRms, equals(8000.0));
      expect(vocalEnergy, greaterThan(0.5));
      expect(vocalDbfs, greaterThan(-15.0));
    });

    test('Cancel discards buffered data immediately', () async {
      final processor = AudioStreamProcessor(config: const AudioConfig());
      final rawController = StreamController<Uint8List>.broadcast();

      final List<AudioChunk> emitted = <AudioChunk>[];
      processor.chunkStream.listen(emitted.add);
      processor.start(rawController.stream);

      // Send 500 bytes (less than 3200 frame)
      rawController.add(Uint8List(500));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(emitted.length, equals(0));

      // Cancel should discard buffered 500 bytes
      processor.cancel();
      expect(processor.isProcessing, isFalse);

      await processor.dispose();
      await rawController.close();
    });
  });

  group('4. Audio Capture Lifecycle (Start, Stop, Cancel)', () {
    test('Stop gracefully closes recording and resets to idle', () async {
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        audioCaptureService: audioService,
        permissionService: MockPermissionService(),
      );

      await controller.startListening();
      expect(controller.state.isListening, isTrue);

      await controller.stopListening();
      expect(audioService.stopCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.idle));
      expect(controller.state.audioEnergy, equals(0.0));

      controller.dispose();
    });

    test('Cancel discards recording and clears interim transcript', () async {
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        audioCaptureService: audioService,
        permissionService: MockPermissionService(),
        initialState: const ListeningState(interimTranscript: 'some words...'),
      );

      await controller.startListening();
      await controller.cancelListening();

      expect(audioService.cancelCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.idle));
      expect(controller.state.interimTranscript, equals(''));

      controller.dispose();
    });
  });

  group('5. Interim and Final Transcription Handling', () {
    test('Interim transcript updates live text', () async {
      final audioService = MockAudioCaptureService();
      final asrProvider = MockAsrProvider();
      final controller = ListeningController(
        audioCaptureService: audioService,
        permissionService: MockPermissionService(),
        asrProvider: asrProvider,
      );

      await controller.startListening();

      asrProvider.emitResult(TranscriptionResult(
        text: 'hello',
        isFinal: false,
        provider: SpeechProviderType.deepgram,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(controller.state.interimTranscript, equals('hello'));
      expect(controller.state.finalTranscript, equals(''));

      // Subsequent interim replaces previous interim
      asrProvider.emitResult(TranscriptionResult(
        text: 'hello world',
        isFinal: false,
        provider: SpeechProviderType.deepgram,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(controller.state.interimTranscript, equals('hello world'));

      controller.dispose();
    });

    test('Final transcript commits text and clears interim', () async {
      final audioService = MockAudioCaptureService();
      final asrProvider = MockAsrProvider();
      final controller = ListeningController(
        audioCaptureService: audioService,
        permissionService: MockPermissionService(),
        asrProvider: asrProvider,
      );

      await controller.startListening();

      // Interim
      asrProvider.emitResult(TranscriptionResult(
        text: 'open camera',
        isFinal: false,
        provider: SpeechProviderType.deepgram,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Finalized
      asrProvider.emitResult(TranscriptionResult(
        text: 'open camera',
        isFinal: true,
        confidence: 0.98,
        provider: SpeechProviderType.deepgram,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(controller.state.finalTranscript, equals('open camera'));
      expect(controller.state.interimTranscript, equals(''));

      // Second sentence appends
      asrProvider.emitResult(TranscriptionResult(
        text: 'please',
        isFinal: true,
        provider: SpeechProviderType.deepgram,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(controller.state.finalTranscript, equals('open camera please'));

      controller.dispose();
    });
  });

  group('6. Error & Retry States', () {
    test('Audio capture failure transitions to error state with retry', () async {
      final audioService = MockAudioCaptureService()..shouldFailOnStart = true;
      final controller = ListeningController(
        audioCaptureService: audioService,
        permissionService: MockPermissionService(),
      );

      await controller.startListening();

      expect(controller.state.status, equals(ListeningStatus.error));
      expect(controller.state.hasError, isTrue);
      expect(controller.state.canRetry, isTrue);
      expect(controller.state.errorMessage, isNotNull);

      // Test Retry recovery
      audioService.shouldFailOnStart = false;
      await controller.retry();

      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(controller.state.hasError, isFalse);

      controller.dispose();
    });

    test('ASR concurrency failure enforces cooldown, blocks immediate retry, and sets canRetry=false', () async {
      final audioService = MockAudioCaptureService();
      final asrProvider = MockAsrProvider();
      final controller = ListeningController(
        audioCaptureService: audioService,
        permissionService: MockPermissionService(),
        asrProvider: asrProvider,
      );

      await controller.startListening();

      // Emit AsrConcurrencyFailure
      asrProvider.emitError(const AsrConcurrencyFailure(
        'Unauthorized Connection: Too many concurrent sessions',
        null,
        Duration(seconds: 30),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(controller.state.status, equals(ListeningStatus.error));
      expect(controller.state.hasError, isTrue);
      expect(controller.state.canRetry, isFalse, reason: 'canRetry must be false during active cooldown!');
      expect(controller.state.errorMessage, contains('Too many concurrent sessions'));
      expect(controller.state.errorMessage, contains('Cooldown active'));

      controller.dispose();
    });
  });

  group('7. Candidate Speech Providers', () {
    test('Candidate providers instantiate and produce valid endpoints', () {
      const azure = AzureSpeechCandidate(region: 'eastus');
      expect(azure.providerType, equals(SpeechProviderType.azureSpeech));
      expect(azure.endpointUrl.contains('eastus'), isTrue);

      const google = GoogleSttCandidate(projectId: 'siribot-online');
      expect(google.providerType, equals(SpeechProviderType.googleCloudStt));
      expect(google.grpcEndpoint, equals('speech.googleapis.com:443'));

      const deepgram = DeepgramCandidate(model: 'nova-2');
      expect(deepgram.providerType, equals(SpeechProviderType.deepgram));
      expect(deepgram.buildStreamingUri().toString().contains('model=nova-2'), isTrue);
    });

    test('Candidate provider raises UnintegratedProviderException when invoked', () {
      const candidate = DeepgramCandidate();
      bool threwExpected = false;
      try {
        candidate.startTranscription(const Stream<AudioChunk>.empty());
      } on UnintegratedProviderException catch (e) {
        threwExpected = true;
        expect(e.providerName, equals('Deepgram'));
      }
      expect(threwExpected, isTrue);
    });
  });

  group('8. Resource Disposal Safety', () {
    test('Disposing controller cleanly closes audio service and processor', () {
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        audioCaptureService: audioService,
        permissionService: MockPermissionService(),
      );

      controller.dispose();

      expect(audioService.disposeCalls, equals(1));
      expect(controller.isDisposed, isTrue);
    });
  });
}
