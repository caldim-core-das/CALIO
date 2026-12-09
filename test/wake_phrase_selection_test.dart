import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/features/listening/data/models/audio_config.dart';
import 'package:online_siribot/features/listening/data/services/audio_capture_service.dart';
import 'package:online_siribot/features/listening/data/services/permission_service.dart';
import 'package:online_siribot/features/wake_word/domain/models/wake_phrase_config.dart';
import 'package:online_siribot/features/wake_word/data/services/wake_phrase_storage.dart';
import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/listening/data/services/wake_word_service.dart';
import 'package:online_siribot/features/listening/domain/state/listening_state.dart';

class MockPermissionService implements PermissionService {
  @override
  Future<AppPermissionStatus> checkMicrophonePermission() async =>
      AppPermissionStatus.granted;

  @override
  Future<AppPermissionStatus> requestMicrophonePermission() async =>
      AppPermissionStatus.granted;

  Future<bool> openAppSettings() async => true;
}

class MockAudioCaptureService implements AudioCaptureService {
  final StreamController<Uint8List> _audioStreamController =
      StreamController<Uint8List>.broadcast();
  final StreamController<AudioCaptureStatus> _statusController =
      StreamController<AudioCaptureStatus>.broadcast();

  @override
  AudioCaptureStatus get status => AudioCaptureStatus.recording;

  @override
  Stream<Uint8List> get audioStream => _audioStreamController.stream;

  @override
  Stream<AudioCaptureStatus> get statusStream => _statusController.stream;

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
    await _audioStreamController.close();
    await _statusController.close();
  }
}

class MockWakeWordService implements WakeWordService {
  final _wakeWordController = StreamController<String>.broadcast();
  WakePhraseConfig _phrase = WakePhraseConfig.three;
  bool _initialized = true;

  @override
  bool get isInitialized => _initialized;

  @override
  WakePhraseConfig get activeWakePhrase => _phrase;

  @override
  Stream<String> get wakeWordStream => _wakeWordController.stream;

  @override
  Future<void> initialize() async {
    _initialized = true;
  }

  @override
  Future<void> updateWakePhrase(WakePhraseConfig newPhrase) async {
    _phrase = newPhrase;
  }

  @override
  void processAudio(Uint8List pcmBytes) {}

  @override
  void pause() {}

  @override
  void resume() {}

  @override
  void reset() {}

  @override
  Future<void> dispose() async {
    await _wakeWordController.close();
  }

  void simulateKeyword(String keyword) {
    _wakeWordController.add(keyword);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Wake Phrase Selection & Direct Trigger Tests', () {
    test('Predefined wake phrases have valid labels and identifiers', () {
      expect(WakePhraseConfig.predefinedChoices.length, equals(5));
      final names = WakePhraseConfig.predefinedChoices.map((p) => p.phrase).toList();
      expect(names, containsAll(['Three', 'Hey Siri', 'Jarvis', 'Alexa', 'Computer']));
      expect(WakePhraseConfig.three.id, equals('three'));
      expect(WakePhraseConfig.three.isCustom, isFalse);
    });

    test('All predefined wake phrases use exactly 0.2500 common threshold', () {
      expect(WakePhraseConfig.commonKeywordsThreshold, equals(0.25));
      expect(WakePhraseConfig.COMMON_KEYWORDS_THRESHOLD, equals(0.25));

      for (final phrase in WakePhraseConfig.predefinedChoices) {
        expect(
          phrase.threshold,
          equals(0.25),
          reason: '${phrase.phrase} must use common threshold 0.25',
        );
      }
    });

    test('Predefined wake phrases preserve existing keyword scores', () {
      expect(WakePhraseConfig.three.score, equals(1.0));
      expect(WakePhraseConfig.heySiri.score, equals(1.5));
      expect(WakePhraseConfig.jarvis.score, equals(1.5));
      expect(WakePhraseConfig.alexa.score, equals(1.5));
      expect(WakePhraseConfig.computer.score, equals(1.5));
    });

    test('Custom wake phrase uses exactly 0.2500 common threshold', () {
      final customConfig = WakePhraseConfig.custom(phrase: 'Jarvis online');
      expect(customConfig.isCustom, isTrue);
      expect(customConfig.phrase, equals('Jarvis online'));
      expect(customConfig.threshold, equals(0.25));
      expect(customConfig.score, equals(1.5));
    });

    test('Every generated keyword line contains #0.2500 threshold', () {
      for (final config in WakePhraseConfig.predefinedChoices) {
        final kwLine = config.toKeywordLine();
        final lines = kwLine.split('\n');
        for (final line in lines) {
          expect(line, contains('#0.2500'),
              reason: 'Keyword line "$line" must specify #0.2500');
        }
      }

      final custom = WakePhraseConfig.custom(phrase: 'Computer start');
      for (final line in custom.toKeywordLine().split('\n')) {
        expect(line, contains('#0.2500'));
      }
    });

    test('Hey Siri registers both phonetic variants with #0.2500 and @HEY_SIRI', () {
      final heySiriLine = WakePhraseConfig.heySiri.toKeywordLine();
      final lines = heySiriLine.split('\n');

      expect(lines.length, equals(2));
      expect(lines[0], equals('▁HE Y ▁S I RI :1.5 #0.2500 @HEY_SIRI'));
      expect(lines[1], equals('▁HE Y ▁S Y RI :1.5 #0.2500 @HEY_SIRI'));
      expect(WakePhraseConfig.heySiri.keywordId, equals('HEY_SIRI'));
    });

    test('Custom wake phrase validates word count and unsupported characters', () {
      expect(BpeTokenizer.validatePhrase('Jarvis online'), isNull);
      expect(BpeTokenizer.validatePhrase('Hello Computer'), isNull);
      expect(BpeTokenizer.validatePhrase('One Two Three Four'), isNull);
      expect(BpeTokenizer.validatePhrase('One Two Three Four Five'), isNotNull);
      expect(BpeTokenizer.validatePhrase(''), isNotNull);
      expect(BpeTokenizer.validatePhrase('Jarvis#123'), isNotNull);
      expect(BpeTokenizer.validatePhrase('Hi!'), isNotNull);
    });

    test('WakePhraseStorage default is Jarvis', () async {
      final storage = WakePhraseStorage.instance;
      final config = await storage.loadConfig();
      expect(config.phrase, equals('Jarvis'));
    });

    test('Selecting and saving a phrase updates active keyword configuration in storage', () async {
      final log = <MethodCall>[];
      const channel = MethodChannel('test_storage_channel');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
        log.add(methodCall);
        if (methodCall.method == 'setSavedStringPreference') {
          return true;
        }
        if (methodCall.method == 'getSavedStringPreference') {
          return null;
        }
        return null;
      });

      final storage = PreferencesWakePhraseStorage(channel: channel);
      await storage.saveConfig(WakePhraseConfig.jarvis);

      expect(storage.activeConfig.phrase, equals('Jarvis'));
      expect(storage.activeConfig.threshold, equals(0.25));
      expect(storage.activeConfig.toKeywordLine(), equals('▁JA R VI S :1.5 #0.2500 @JARVIS'));

      // Also verify saving custom phrase
      final custom = WakePhraseConfig.custom(phrase: 'Hello Computer');
      await storage.saveConfig(custom);
      expect(storage.activeConfig.phrase, equals('Hello Computer'));
      expect(storage.activeConfig.threshold, equals(0.25));
      expect(storage.activeConfig.toKeywordLine(), contains('#0.2500'));
    });

    test('Wake-word event triggers immediate listening without speaker verification', () async {
      final mockWakeService = MockWakeWordService();
      final mockPermission = MockPermissionService();
      final mockAudio = MockAudioCaptureService();

      final controller = ListeningController(
        wakeWordService: mockWakeService,
        permissionService: mockPermission,
        audioCaptureService: mockAudio,
        isolateWakeWordOnly: true,
      );

      await controller.startWakeWordMonitoring();
      expect(controller.state.status, equals(ListeningStatus.wakeWordMonitoring));

      // Simulate wake word trigger (e.g. JARVIS)
      mockWakeService.simulateKeyword('JARVIS');
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // State transitions directly without speaker verification check
      expect(
        controller.state.status == ListeningStatus.wakeWordDetected ||
            controller.state.status == ListeningStatus.connecting ||
            controller.state.status == ListeningStatus.listening,
        isTrue,
      );

      controller.dispose();
      await mockWakeService.dispose();
      await mockAudio.dispose();
    });

    test('Lokesh diagnostic case generates both literal and acoustic vowel candidates', () {
      final candidates = BpeTokenizer.generateCandidates('Lokesh');
      expect(candidates.isNotEmpty, isTrue);
      // Literal spelling candidate: ▁LO KE SH
      expect(candidates, contains('▁LO KE SH'));
      // Acoustic vowel candidate: ▁LO CA SH (open syllable face vowel [eɪ] + velar C)
      expect(candidates, contains('▁LO CA SH'));

      final config = WakePhraseConfig.custom(phrase: 'Lokesh');
      expect(config.threshold, equals(0.25));
      expect(config.score, equals(1.5));
      expect(config.keywordId, equals('LOKESH'));

      final lines = config.toKeywordLine().split('\n');
      expect(lines.length, equals(2));
      expect(lines[0], equals('▁LO KE SH :1.5 #0.2500 @LOKESH'));
      expect(lines[1], equals('▁LO CA SH :1.5 #0.2500 @LOKESH'));
    });

    test('Consonant digraph protection prevents tearing SH, TH, CH, PH across subwords', () {
      // PUSH: naive greedy tore into US + H
      final pushCands = BpeTokenizer.generateCandidates('Push');
      expect(pushCands.any((c) => c.contains('SH')), isTrue);
      expect(pushCands.any((c) => c.contains(' H')), isFalse);

      // SMITH: naive greedy tore into IT + H
      final smithCands = BpeTokenizer.generateCandidates('Smith');
      expect(smithCands.any((c) => c.contains('TH')), isTrue);
      expect(smithCands.any((c) => c.contains(' H')), isFalse);

      // DEATH: naive greedy tore into AT + H
      final deathCands = BpeTokenizer.generateCandidates('Death');
      expect(deathCands.any((c) => c.contains('TH')), isTrue);
      expect(deathCands.any((c) => c.contains(' H')), isFalse);

      // ALPHA: PH must remain intact or map to acoustic F
      final alphaCands = BpeTokenizer.generateCandidates('Alpha');
      expect(alphaCands.any((c) => c.contains('PH') || c.contains('F')), isTrue);
      expect(alphaCands.any((c) => c.contains(' P ')), isFalse);
    });

    test('Diverse 20 custom phrases generate valid candidate sequences in tokens.txt', () {
      const testPhrases = [
        'Lokesh',
        'Robot',
        'Batman',
        'Friday',
        'Marvel',
        'Samantha',
        'Alpha',
        'Delta',
        'Echo',
        'Shadow',
        'Hunter',
        'Winston',
        'Taylor',
        'Falcon',
        'Nova',
        'Phoenix',
        'Cyber',
        'Sonic',
        'Matrix',
        'Titan',
      ];

      for (final phrase in testPhrases) {
        final validationError = BpeTokenizer.validatePhrase(phrase);
        expect(validationError, isNull,
            reason: '$phrase must pass BPE phrase validation');

        final candidates = BpeTokenizer.generateCandidates(phrase);
        expect(candidates.isNotEmpty, isTrue,
            reason: '$phrase must produce at least one candidate line');
        expect(candidates.length, lessThanOrEqualTo(3),
            reason: '$phrase must produce at most 3 candidate lines');

        final config = WakePhraseConfig.custom(phrase: phrase);
        expect(config.threshold, equals(0.25));
        expect(config.score, equals(1.5));

        final lines = config.toKeywordLine().split('\n');
        expect(lines.length, equals(candidates.length));
        for (final line in lines) {
          expect(line, contains('#0.2500'));
          expect(line, contains(':1.5'));
          expect(line, contains('@${config.keywordId}'));
        }
      }
    });
  });
}
