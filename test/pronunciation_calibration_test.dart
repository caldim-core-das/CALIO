import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/features/wake_word/data/services/acoustic_recognizer.dart';
import 'package:online_siribot/features/wake_word/data/services/pronunciation_calibration_service.dart';
import 'package:online_siribot/features/wake_word/data/services/wake_phrase_storage.dart';
import 'package:online_siribot/features/wake_word/domain/models/wake_phrase_config.dart';
import 'package:online_siribot/features/wake_word/presentation/screens/wake_word_screen.dart';

Uint8List _createPcmAudio({int sampleCount = 16000, double amplitude = 0.5}) {
  final bytes = Uint8List(sampleCount * 2);
  final bd = ByteData.sublistView(bytes);
  for (int i = 0; i < sampleCount; i++) {
    final sampleVal = (amplitude * 32767.0).toInt();
    bd.setInt16(i * 2, sampleVal, Endian.little);
  }
  return bytes;
}

class FakeWakePhraseStorage implements WakePhraseStorage {
  WakePhraseConfig _config = WakePhraseConfig.three;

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
    _config = WakePhraseConfig.three;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PronunciationCalibrationService Unit Tests', () {
    test('Initial state is idle with 0 samples', () {
      final service = PronunciationCalibrationService(
        recognizer: MockAcousticRecognizer(),
      );

      expect(service.state, equals(CalibrationState.idle));
      expect(service.sampleCount, equals(0));
      expect(service.isCalibrationComplete, isFalse);
      expect(service.calibratedTokens, isNull);
    });

    test('Rejects sample if recording is too short', () async {
      final service = PronunciationCalibrationService(
        recognizer: MockAcousticRecognizer(),
      );

      // Duration under 0.3s (under 9600 bytes)
      final shortBytes = _createPcmAudio(sampleCount: 2000, amplitude: 0.5);
      final accepted = await service.processSampleBytes('Lokesh', shortBytes);

      expect(accepted, isFalse);
      expect(service.state, equals(CalibrationState.sampleRejected));
      expect(service.statusMessage, contains('too short'));
      expect(service.sampleCount, equals(0));
    });

    test('Rejects sample if audio energy / RMS is below minimum threshold', () async {
      final service = PronunciationCalibrationService(
        recognizer: MockAcousticRecognizer(),
      );

      // Silent / very low amplitude audio (RMS ~0.0001)
      final quietBytes = _createPcmAudio(sampleCount: 16000, amplitude: 0.0001);
      final accepted = await service.processSampleBytes('Lokesh', quietBytes);

      expect(accepted, isFalse);
      expect(service.state, equals(CalibrationState.sampleRejected));
      expect(service.statusMessage, contains('too quiet'));
      expect(service.sampleCount, equals(0));
    });

    test('Rejects sample if recognition output is empty or unclear', () async {
      final mockRec = MockAcousticRecognizer(
        onRecognize: (_) => const RecognitionResult(text: '', tokens: []),
      );
      final service = PronunciationCalibrationService(recognizer: mockRec);

      final audio = _createPcmAudio(sampleCount: 16000, amplitude: 0.5);
      final accepted = await service.processSampleBytes('Lokesh', audio);

      expect(accepted, isFalse);
      expect(service.state, equals(CalibrationState.sampleRejected));
      expect(service.statusMessage, contains('Unclear pronunciation'));
      expect(service.sampleCount, equals(0));
    });

    test('Rejects sample if spoken phrase is completely unrelated', () async {
      // User entered "Batman", but spoken output was "FRIDAY"
      final mockRec = MockAcousticRecognizer(
        onRecognize: (_) => const RecognitionResult(
          text: 'FRIDAY',
          tokens: ['▁F', 'RI', 'DAY'],
        ),
      );
      final service = PronunciationCalibrationService(recognizer: mockRec);

      final audio = _createPcmAudio(sampleCount: 16000, amplitude: 0.5);
      final accepted = await service.processSampleBytes('Batman', audio);

      expect(accepted, isFalse);
      expect(service.state, equals(CalibrationState.sampleRejected));
      expect(service.statusMessage, contains('did not match'));
      expect(service.sampleCount, equals(0));
    });

    test('Rejects sample if token is not in model vocabulary', () async {
      final mockRec = MockAcousticRecognizer(
        onRecognize: (_) => const RecognitionResult(
          text: 'LOKESH',
          tokens: ['▁LO', 'UNKNOWN_TOKEN_999'],
        ),
      );
      final service = PronunciationCalibrationService(recognizer: mockRec);

      final audio = _createPcmAudio(sampleCount: 16000, amplitude: 0.5);
      final accepted = await service.processSampleBytes('Lokesh', audio);

      expect(accepted, isFalse);
      expect(service.state, equals(CalibrationState.sampleRejected));
      expect(service.statusMessage, contains('unsupported acoustic token'));
      expect(service.sampleCount, equals(0));
    });

    test('Accepts valid samples and increments count up to 5', () async {
      final mockRec = MockAcousticRecognizer(
        onRecognize: (_) => const RecognitionResult(
          text: 'LOOK IS',
          tokens: ['▁LOOK', '▁IS'],
        ),
      );
      final service = PronunciationCalibrationService(recognizer: mockRec);
      final audio = _createPcmAudio(sampleCount: 16000, amplitude: 0.5);

      for (int i = 1; i <= 4; i++) {
        final accepted = await service.processSampleBytes('Lokesh', audio);
        expect(accepted, isTrue);
        expect(service.sampleCount, equals(i));
        expect(service.state, equals(CalibrationState.sampleAccepted));
        expect(service.isCalibrationComplete, isFalse);
      }

      // 5th sample completes calibration
      final fifthAccepted = await service.processSampleBytes('Lokesh', audio);
      expect(fifthAccepted, isTrue);
      expect(service.sampleCount, equals(5));
      expect(service.state, equals(CalibrationState.completed));
      expect(service.isCalibrationComplete, isTrue);
      expect(service.calibratedTokens, equals('▁LOOK ▁IS'));
    });

    test('Derives dominant candidate paths when minor pronunciation variants occur', () async {
      int callIdx = 0;
      final mockRec = MockAcousticRecognizer(
        onRecognize: (_) {
          callIdx++;
          if (callIdx == 3) {
            // Sample 3 is "LOCUS"
            return const RecognitionResult(
              text: 'LOCUS',
              tokens: ['▁LO', 'C', 'US'],
            );
          }
          // Samples 1, 2, 4, 5 are "LOOK IS"
          return const RecognitionResult(
            text: 'LOOK IS',
            tokens: ['▁LOOK', '▁IS'],
          );
        },
      );
      final service = PronunciationCalibrationService(recognizer: mockRec);
      final audio = _createPcmAudio(sampleCount: 16000, amplitude: 0.5);

      for (int i = 0; i < 5; i++) {
        final ok = await service.processSampleBytes('Lokesh', audio);
        expect(ok, isTrue);
      }

      expect(service.isCalibrationComplete, isTrue);
      final lines = service.calibratedTokens!.split('\n');
      expect(lines.length, equals(2));
      expect(lines[0], equals('▁LOOK ▁IS'));
      expect(lines[1], equals('▁LO C US'));

      // All candidate tokens are in tokens.txt
      for (final line in lines) {
        for (final tok in line.split(' ')) {
          expect(BpeTokenizer.isTokenInVocab(tok), isTrue);
        }
      }
    });

    test('Rejects calibration when 5 samples are mutually inconsistent', () async {
      // 5 samples all starting with 'AS' to pass initial phonetic similarity with 'Assistant',
      // but each producing a totally disjoint token sequence with 0 overlap.
      final results = [
        const RecognitionResult(text: 'AS SIS TANT', tokens: ['▁AS', '▁S', 'IS', '▁T', 'ANT']),
        const RecognitionResult(text: 'AS SET', tokens: ['▁AS', '▁SE', 'T']),
        const RecognitionResult(text: 'AS SIGN', tokens: ['▁AS', '▁S', 'IG', 'N']),
        const RecognitionResult(text: 'AS PECT', tokens: ['▁AS', 'PE', 'C', 'T']),
        const RecognitionResult(text: 'AS SORT', tokens: ['▁AS', '▁SO', 'R', 'T']),
      ];

      final service = PronunciationCalibrationService(
        recognizer: MockAcousticRecognizer(),
      );

      for (final res in results) {
        service.addRecognitionResult('Assistant', res, 0.05);
      }

      expect(service.sampleCount, equals(5));
      expect(service.isCalibrationComplete, isFalse);
      expect(service.state, equals(CalibrationState.sampleRejected));
      expect(service.statusMessage, contains('inconsistent'));
    });

    test('Changing phrase in service or reset() clears samples and sets count to 0', () async {
      String text = 'LOOK IS';
      List<String> tokens = ['▁LOOK', '▁IS'];

      final mockRec = MockAcousticRecognizer(
        onRecognize: (_) => RecognitionResult(
          text: text,
          tokens: tokens,
        ),
      );
      final service = PronunciationCalibrationService(recognizer: mockRec);
      final audio = _createPcmAudio(sampleCount: 16000, amplitude: 0.5);

      await service.processSampleBytes('Lokesh', audio);
      await service.processSampleBytes('Lokesh', audio);
      expect(service.sampleCount, equals(2));

      // Reset
      service.reset();
      expect(service.sampleCount, equals(0));
      expect(service.state, equals(CalibrationState.idle));
      expect(service.calibratedTokens, isNull);

      // Re-recording for different phrase with matching recognition
      text = 'FRIDAY';
      tokens = ['▁F', 'RI', 'DAY'];
      await service.processSampleBytes('Friday', audio);
      expect(service.sampleCount, equals(1));
      expect(service.calibratedPhrase, equals('FRIDAY'));
    });
  });

  group('WakePhraseConfig & Storage Calibration Integration Tests', () {
    test('WakePhraseConfig.custom incorporates calibrated tokens and common threshold', () {
      const calibrated = '▁LOOK ▁IS\n▁LO C US';
      final config = WakePhraseConfig.custom(
        phrase: 'Lokesh',
        tokenizedKeyword: calibrated,
      );

      expect(config.phrase, equals('Lokesh'));
      expect(config.isCustom, isTrue);
      expect(config.tokenizedKeyword, equals(calibrated));
      expect(config.score, equals(1.5));
      expect(config.threshold, equals(0.25));

      final lines = config.toKeywordLine().split('\n');
      expect(lines.length, equals(2));
      expect(lines[0], equals('▁LOOK ▁IS :1.5 #0.2500 @LOKESH'));
      expect(lines[1], equals('▁LO C US :1.5 #0.2500 @LOKESH'));
    });

    test('WakePhraseConfig JSON serialization preserves calibrated multi-line tokens', () {
      const calibrated = '▁LOOK ▁IS\n▁LO C US';
      final config = WakePhraseConfig.custom(
        phrase: 'Lokesh',
        tokenizedKeyword: calibrated,
      );

      final json = config.toJson();
      final restored = WakePhraseConfig.fromJson(json);

      expect(restored.phrase, equals('Lokesh'));
      expect(restored.tokenizedKeyword, equals(calibrated));
      expect(restored.threshold, equals(0.25));
      expect(restored.score, equals(1.5));
      expect(restored.isCustom, isTrue);
      expect(restored.toKeywordLine(), equals(config.toKeywordLine()));
    });
  });

  group('WakeWordScreen UI Calibration Workflow Widget Tests', () {
    testWidgets('Save button is disabled when Custom Phrase is selected without calibration',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final storage = FakeWakePhraseStorage();
      final service = PronunciationCalibrationService(
        recognizer: MockAcousticRecognizer(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: WakeWordScreen(
            wakePhraseStorage: storage,
            calibrationService: service,
          ),
        ),
      );

      // Initially Three is selected -> Save is enabled
      final saveFinder = find.widgetWithText(ElevatedButton, 'Save Wake Word');
      await tester.ensureVisible(saveFinder);
      expect(saveFinder, findsOneWidget);
      expect(tester.widget<ElevatedButton>(saveFinder).onPressed, isNotNull);

      // Tap Custom Phrase
      final customTile = find.text('Custom Phrase');
      await tester.ensureVisible(customTile);
      await tester.tap(customTile);
      await tester.pumpAndSettle();

      // Enter phrase "Friday"
      final textField = find.byType(TextField);
      expect(textField, findsOneWidget);
      await tester.enterText(textField, 'Friday');
      await tester.pumpAndSettle();

      // Pronunciation section is visible with 0/5
      expect(find.text('Pronunciation'), findsOneWidget);
      expect(find.text('Speak your wake phrase 5 times clearly.'), findsOneWidget);
      expect(find.text('0/5'), findsOneWidget);

      // Save button MUST be disabled because calibration is not complete
      await tester.ensureVisible(saveFinder);
      expect(tester.widget<ElevatedButton>(saveFinder).onPressed, isNull);
    });

    testWidgets('Completing 5 calibration samples enables Save button and persists custom phrase',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final storage = FakeWakePhraseStorage();
      final mockRec = MockAcousticRecognizer(
        onRecognize: (_) => const RecognitionResult(
          text: 'LOOK IS',
          tokens: ['▁LOOK', '▁IS'],
        ),
      );
      final service = PronunciationCalibrationService(recognizer: mockRec);

      await tester.pumpWidget(
        MaterialApp(
          home: WakeWordScreen(
            wakePhraseStorage: storage,
            calibrationService: service,
          ),
        ),
      );

      // Select Custom Phrase
      final customTile = find.text('Custom Phrase');
      await tester.ensureVisible(customTile);
      await tester.tap(customTile);
      await tester.pumpAndSettle();

      // Enter phrase "Lokesh"
      await tester.enterText(find.byType(TextField), 'Lokesh');
      await tester.pumpAndSettle();

      final saveFinder = find.widgetWithText(ElevatedButton, 'Save Wake Word');
      await tester.ensureVisible(saveFinder);
      expect(tester.widget<ElevatedButton>(saveFinder).onPressed, isNull);

      // Simulate 5 successful samples directly through the service
      final audio = _createPcmAudio(sampleCount: 16000, amplitude: 0.5);
      for (int i = 0; i < 5; i++) {
        await service.processSampleBytes('Lokesh', audio);
      }
      await tester.pumpAndSettle();

      // Progress is 5/5, Calibrated state
      expect(find.text('5/5'), findsOneWidget);
      expect(find.text('Calibration complete! Ready to save custom wake word.'), findsOneWidget);

      // Save button is now ENABLED!
      await tester.ensureVisible(saveFinder);
      expect(tester.widget<ElevatedButton>(saveFinder).onPressed, isNotNull);

      // Tap Save
      await tester.tap(saveFinder);
      await tester.pumpAndSettle();

      // Verify active config in storage
      expect(storage.activeConfig.phrase, equals('Lokesh'));
      expect(storage.activeConfig.isCustom, isTrue);
      expect(storage.activeConfig.threshold, equals(0.25));
      expect(storage.activeConfig.score, equals(1.5));
      expect(storage.activeConfig.toKeywordLine(), contains('▁LOOK ▁IS :1.5 #0.2500 @LOKESH'));
    });

    testWidgets('Editing custom phrase text resets progress back to 0/5 and disables Save',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final storage = FakeWakePhraseStorage();
      final mockRec = MockAcousticRecognizer(
        onRecognize: (_) => const RecognitionResult(
          text: 'LOOK IS',
          tokens: ['▁LOOK', '▁IS'],
        ),
      );
      final service = PronunciationCalibrationService(recognizer: mockRec);

      await tester.pumpWidget(
        MaterialApp(
          home: WakeWordScreen(
            wakePhraseStorage: storage,
            calibrationService: service,
          ),
        ),
      );

      final customTile = find.text('Custom Phrase');
      await tester.ensureVisible(customTile);
      await tester.tap(customTile);
      await tester.pumpAndSettle();

      final textField = find.byType(TextField);
      await tester.enterText(textField, 'Lokesh');
      await tester.pumpAndSettle();

      final audio = _createPcmAudio(sampleCount: 16000, amplitude: 0.5);
      for (int i = 0; i < 5; i++) {
        await service.processSampleBytes('Lokesh', audio);
      }
      await tester.pumpAndSettle();

      expect(find.text('5/5'), findsOneWidget);
      final saveFinder = find.widgetWithText(ElevatedButton, 'Save Wake Word');
      await tester.ensureVisible(saveFinder);
      expect(tester.widget<ElevatedButton>(saveFinder).onPressed, isNotNull);

      // User changes text to "Friday"
      await tester.enterText(textField, 'Friday');
      await tester.pumpAndSettle();

      // Progress reset to 0/5
      expect(find.text('0/5'), findsOneWidget);
      await tester.ensureVisible(saveFinder);
      expect(tester.widget<ElevatedButton>(saveFinder).onPressed, isNull);
    });

    testWidgets('Selecting a predefined phrase preserves Save button functionality immediately',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final storage = FakeWakePhraseStorage();
      final service = PronunciationCalibrationService(
        recognizer: MockAcousticRecognizer(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: WakeWordScreen(
            wakePhraseStorage: storage,
            calibrationService: service,
          ),
        ),
      );

      // Select Jarvis
      final jarvisTile = find.text('Jarvis');
      await tester.ensureVisible(jarvisTile);
      await tester.tap(jarvisTile);
      await tester.pumpAndSettle();

      final saveFinder = find.widgetWithText(ElevatedButton, 'Save Wake Word');
      await tester.ensureVisible(saveFinder);
      expect(tester.widget<ElevatedButton>(saveFinder).onPressed, isNotNull);

      await tester.tap(saveFinder);
      await tester.pumpAndSettle();

      expect(storage.activeConfig.phrase, equals('Jarvis'));
      expect(storage.activeConfig.threshold, equals(0.25));
      expect(storage.activeConfig.score, equals(1.5));
    });
  });
}
