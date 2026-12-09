import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/listening/domain/state/listening_state.dart';
import 'package:online_siribot/features/listening/presentation/screens/listening_screen.dart';
import 'package:online_siribot/features/listening/presentation/widgets/voice_orb_widget.dart';

import 'wake_word_and_vad_test.dart';

class MockVoiceOrbTtsService implements TtsService {
  final StreamController<bool> _controller = StreamController<bool>.broadcast();
  bool _speaking = false;

  @override
  bool get isSpeaking => _speaking;

  @override
  Stream<bool> get isSpeakingStream => _controller.stream;

  @override
  Future<void> speak(String text) async {}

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

void main() {
  group('VoiceOrbWidget Unit & Widget Tests', () {
    testWidgets('VoiceOrbWidget renders without error and handles tap',
        (WidgetTester tester) async {
      bool tapped = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: VoiceOrbWidget(
                audioEnergy: 0.5,
                onTap: () {
                  tapped = true;
                },
              ),
            ),
          ),
        ),
      );

      expect(find.byType(VoiceOrbWidget), findsOneWidget);
      expect(find.bySemanticsLabel('Stop listening'), findsOneWidget);

      await tester.tap(find.byType(VoiceOrbWidget));
      expect(tapped, isTrue);
    });

    testWidgets('VoiceOrbWidget reacts dynamically to audio energy',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: VoiceOrbWidget(
                audioEnergy: 0.0,
                onTap: _noop,
              ),
            ),
          ),
        ),
      );

      expect(find.byType(VoiceOrbWidget), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: VoiceOrbWidget(
                audioEnergy: 1.0,
                onTap: _noop,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.byType(VoiceOrbWidget), findsOneWidget);
    });
  });

  group('Voice Orb Lifecycle Integration Tests in ListeningScreen', () {
    late MockAsrProvider mockAsr;
    late MockWakeWordService mockWakeWord;
    late MockAudioCaptureService mockAudioCapture;
    late MockPermissionService mockPermission;
    late MockVoiceOrbTtsService mockTts;
    late ListeningController controller;

    setUp(() {
      mockAsr = MockAsrProvider();
      mockWakeWord = MockWakeWordService();
      mockAudioCapture = MockAudioCaptureService();
      mockPermission = MockPermissionService();
      mockTts = MockVoiceOrbTtsService();
      controller = ListeningController(
        asrProvider: mockAsr,
        wakeWordService: mockWakeWord,
        audioCaptureService: mockAudioCapture,
        permissionService: mockPermission,
        ttsService: mockTts,
      );
    });

    tearDown(() {
      controller.dispose();
      mockWakeWord.dispose();
      mockAudioCapture.dispose();
      mockTts.dispose();
    });

    testWidgets('Standby wakeWordMonitoring: Orb is hidden, MicButton is visible',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await controller.startWakeWordMonitoring();

      await tester.pumpWidget(
        MaterialApp(
          home: ListeningScreen(controller: controller),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Check status label
      expect(find.text('Waiting to hear "${controller.wakeWordPhrase}"...'), findsOneWidget);

      // MicButton is visible in standby
      expect(find.byKey(const ValueKey('mic_button_standby')), findsOneWidget);

      // VoiceOrb is hidden in standby
      expect(find.byKey(const ValueKey('voice_orb_active')), findsNothing);
    });

    testWidgets('Wake word detected: Orb immediately displays and animates',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await controller.startWakeWordMonitoring();

      await tester.pumpWidget(
        MaterialApp(
          home: ListeningScreen(controller: controller),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Simulate wake word detected
      mockWakeWord.triggerWakeWord('THREE');
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // VoiceOrb is active & visible
      expect(find.byKey(const ValueKey('voice_orb_active')), findsOneWidget);
      expect(find.byKey(const ValueKey('mic_button_standby')), findsNothing);
      expect(
        controller.state.isListening ||
            controller.state.isConnecting ||
            controller.state.status == ListeningStatus.wakeWordDetected,
        isTrue,
      );

      // Cleanly stop session so timers don't leak
      controller.dispose();
    });

    testWidgets('Active listening: Orb remains visible, tap stops listening',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await controller.startManualListening();

      await tester.pumpWidget(
        MaterialApp(
          home: ListeningScreen(controller: controller),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // In active listening state
      expect(controller.state.status, equals(ListeningStatus.listening));
      expect(find.byKey(const ValueKey('voice_orb_active')), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);

      // Tap the Voice Orb to stop listening
      await tester.tap(find.byKey(const ValueKey('voice_orb_active')));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // After stopping, returns to wakeWordMonitoring standby
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(find.text('Waiting to hear "${controller.wakeWordPhrase}"...'), findsOneWidget);
      expect(find.byKey(const ValueKey('mic_button_standby')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice_orb_active')), findsNothing);
    });

    testWidgets('Cancel button stops listening and restores standby UI',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await controller.startManualListening();

      await tester.pumpWidget(
        MaterialApp(
          home: ListeningScreen(controller: controller),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byKey(const ValueKey('voice_orb_active')), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);

      // Tap Cancel
      await tester.ensureVisible(find.text('Cancel'));
      await tester.tap(find.text('Cancel'));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Returns to standby
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));
      expect(find.byKey(const ValueKey('mic_button_standby')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice_orb_active')), findsNothing);
    });
  });
}

void _noop() {}
