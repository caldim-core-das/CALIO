import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/listening/domain/state/listening_state.dart';
import 'wake_word_and_vad_test.dart';

/// Helper to generate a 100ms 16kHz PCM frame with varying energy (non-stationary speech vs stationary noise).
Uint8List createPcmFrameWithVariance(double meanDbfs, {double variance = 0.0}) {
  final Uint8List bytes = Uint8List(3200);
  final ByteData bd = ByteData.sublistView(bytes);
  final double amp = 32767.0 * math.pow(10.0, meanDbfs / 20.0);

  for (int i = 0; i < bytes.length ~/ 2; i++) {
    // Add sinusoidal speech modulation if variance > 0
    final double mod = variance > 0 ? math.sin(i * 0.05) * variance : 0.0;
    final int sampleVal = (amp * (1.0 + mod)).round().clamp(-32768, 32767);
    bd.setInt16(i * 2, sampleVal, Endian.little);
  }
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VAD Endpointing & Audio Lifecycle Tests', () {
    test('1. Speak and then remain silent: finalizes at ~1000ms and advances pipeline', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.state.status, equals(ListeningStatus.listening));

      // User speaks command ("What is RAG?") at -22 dBFS for 3 frames (300ms)
      for (int i = 0; i < 3; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-22.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.hasSpeechOccurred, isTrue);
      expect(controller.continuousSilenceMs, equals(0));

      // User stops speaking: 7 frames (700ms) of room silence (-45 dBFS)
      for (int i = 0; i < 7; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // At 700ms, speech silence has not reached 1000ms threshold; must still be listening
      expect(controller.continuousSilenceMs, equals(700));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // 11 more frames (1100ms) -> total 1800ms silence
      for (int i = 0; i < 11; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // End of utterance detected! Advances through pipeline and returns to wake-word monitoring
      expect(asrProvider.stopCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(kwsService.isPaused, isFalse);

      controller.dispose();
    });

    test('2. Speak and let background fan noise continue: finalizes despite constant fan noise', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.state.status, equals(ListeningStatus.listening));

      // Continuous ambient fan noise (-34.0 dBFS) present in background
      for (int i = 0; i < 5; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-34.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // User speaks command over the fan noise (-20.0 dBFS)
      for (int i = 0; i < 4; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-20.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.hasSpeechOccurred, isTrue);

      // User stops speaking; fan noise continues steadily at -34.0 dBFS for 1800ms
      for (int i = 0; i < 18; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-34.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));

      // Background fan noise alone does NOT prevent endpointing!
      // Utterance successfully finalizes at ~1000ms after speech ended
      expect(asrProvider.stopCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(kwsService.isPaused, isFalse);

      controller.dispose();
    });

    test('3. Speak while people are talking nearby: finalizes when near-field speaker stops', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Distant nearby background chatter at -36.0 dBFS
      for (int i = 0; i < 4; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-36.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      // User speaks command directly into phone (-21.0 dBFS)
      for (int i = 0; i < 5; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-21.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.hasSpeechOccurred, isTrue);

      // User finishes speaking; distant chatter continues at -36.0 dBFS for 1800ms
      for (int i = 0; i < 18; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-36.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));

      // Distant conversation does NOT prevent near-field command finalization
      expect(asrProvider.stopCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      controller.dispose();
    });

    test('4. Background noise without any user speech: 5s timeout cleanly auto-finalizes to standby', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.state.status, equals(ListeningStatus.listening));

      // Constant background noise at -36.0 dBFS for 4.5 seconds (45 frames)
      for (int i = 0; i < 45; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-36.0));
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Background noise alone must NOT be treated as user speech
      expect(controller.hasSpeechOccurred, isFalse);
      expect(controller.state.status, equals(ListeningStatus.listening));

      // 35 more frames (total 80 frames = 8000ms timeout)
      for (int i = 0; i < 35; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-36.0));
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 8-second no-speech timeout fires; cleanly transitions to standby
      expect(controller.hasSpeechOccurred, isFalse);
      expect(asrProvider.stopCalls, greaterThanOrEqualTo(1));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(kwsService.isPaused, isFalse);

      controller.dispose();
    });

    test('5. Speak slowly with natural pauses: pauses do not cut off speech, finalizes only after last word', () async {
      final kwsService = MockWakeWordService();
      final asrProvider = MockAsrProvider();
      final audioService = MockAudioCaptureService();
      final controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: audioService,
        wakeWordService: kwsService,
        asrProvider: asrProvider,
        isolateWakeWordOnly: false,
      );

      await controller.startWakeWordMonitoring();
      kwsService.triggerWakeWord('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 1. User speaks first word: "Call" (-22.0 dBFS, 2 frames)
      audioService.emitBytes(createPcmFrameWithDbfs(-22.0));
      audioService.emitBytes(createPcmFrameWithDbfs(-22.0));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.hasSpeechOccurred, isTrue);

      // 2. Natural pause between words: 500ms (5 frames of -45 dBFS silence)
      for (int i = 0; i < 5; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Must NOT be prematurely cut off during natural 500ms pause!
      expect(controller.continuousSilenceMs, equals(500));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // 3. User speaks second word: "Saranya" (-20.0 dBFS, 2 frames)
      audioService.emitBytes(createPcmFrameWithDbfs(-20.0));
      audioService.emitBytes(createPcmFrameWithDbfs(-20.0));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Resumed speech resets silence timer
      expect(controller.continuousSilenceMs, equals(0));
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(asrProvider.stopCalls, equals(0));

      // 4. User finishes entire command: 18 frames (1800ms) silence
      for (int i = 0; i < 18; i++) {
        audioService.emitBytes(createPcmFrameWithDbfs(-45.0));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Finalizes cleanly only after user completely finishes speaking
      expect(asrProvider.stopCalls, equals(1));
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(kwsService.isPaused, isFalse);

      controller.dispose();
    });
  });
}
