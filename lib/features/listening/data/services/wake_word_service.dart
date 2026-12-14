import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import '../../../../core/constants/audio_constants.dart';
import '../../../../core/errors/failures.dart';
import '../../../wake_word/data/services/wake_phrase_storage.dart';
import '../../../wake_word/domain/models/wake_phrase_config.dart';

/// Contract for on-device, offline keyword spotting / wake-word detection.
abstract class WakeWordService {
  /// Whether the wake-word engine is loaded and ready.
  bool get isInitialized;

  /// Currently configured wake phrase.
  WakePhraseConfig get activeWakePhrase;

  /// Updates the active wake phrase and reloads the detection engine.
  Future<void> updateWakePhrase(WakePhraseConfig newPhrase);

  /// Stream emitting recognized wake word keywords (e.g. "HEY_SIRI").
  Stream<String> get wakeWordStream;

  /// Initializes engine bindings and loads model assets.
  Future<void> initialize();

  /// Feeds raw 16kHz 16-bit mono PCM bytes for keyword spotting.
  void processAudio(Uint8List pcmBytes);

  /// Pauses detection without releasing model memory.
  void pause();

  /// Resumes keyword spotting.
  void resume();

  /// Resets internal decoder stream state.
  void reset();

  /// Releases native engine and stream resources.
  Future<void> dispose();
}

/// Official Sherpa-ONNX implementation of on-device wake-word detection.
/// Uses the English GigaSpeech Zipformer KWS int8 model.
class SherpaOnnxWakeWordService implements WakeWordService {
  final MethodChannel _methodChannel;
  final StreamController<String> _wakeWordController =
      StreamController<String>.broadcast();
  final double softwareGain;

  sherpa_onnx.KeywordSpotter? _spotter;
  sherpa_onnx.OnlineStream? _stream;

  bool _isInitialized = false;
  bool _isPaused = false;
  final String? _customModelDir;
  int _processedFrameCount = 0;
  int _consecutiveQuietFrames = 0;
  static const int _quietResetIntervalFrames = 600;
  WakePhraseConfig _activeWakePhrase;
  final WakePhraseStorage? _wakePhraseStorage;

  SherpaOnnxWakeWordService({
    MethodChannel? methodChannel,
    String? customModelDir,
    WakePhraseConfig? initialWakePhrase,
    WakePhraseStorage? wakePhraseStorage,
    this.softwareGain = 1.0,
  })  : _methodChannel = methodChannel ??
            const MethodChannel(AudioConstants.audioMethodChannel),
        _customModelDir = customModelDir,
        _activeWakePhrase = initialWakePhrase ?? WakePhraseConfig.three,
        _wakePhraseStorage = wakePhraseStorage;

  @override
  bool get isInitialized => _isInitialized;

  @override
  WakePhraseConfig get activeWakePhrase => _activeWakePhrase;

  @override
  Stream<String> get wakeWordStream => _wakeWordController.stream;

  void _log(String message) {
    debugPrint(message);
    try {
      _methodChannel.invokeMethod<void>('logDiagnostic', <String, dynamic>{
        'message': message,
      });
    } catch (_) {
      // Ignore platform channel failures during unit tests
    }
  }

  @override
  Future<void> initialize() async {
    if (_isInitialized) {
      _log('[WakeWordService] Already initialized; skipping redundant initialize()');
      return;
    }

    try {
      _log('[WakeWordService] Starting Sherpa-ONNX initialization pipeline...');

      if (_wakePhraseStorage != null) {
        _activeWakePhrase = await _wakePhraseStorage.loadConfig();
        _log('[WakeWordService] Active wake phrase loaded from storage: "${_activeWakePhrase.phrase}"');
      }

      // 1. Android NDK pre-load libonnxruntime.so and libsherpa-onnx-c-api.so via FFI
      if (Platform.isAndroid) {
        _log('[WakeWordService] Platform is Android. Ensuring native shared libraries are loaded in linker namespace...');
        try {
          DynamicLibrary.open('libonnxruntime.so');
          _log('[WakeWordService] DynamicLibrary.open(libonnxruntime.so) succeeded');
        } catch (e) {
          _log('[WakeWordService WARNING] DynamicLibrary.open(libonnxruntime.so) notice: $e');
        }
        try {
          DynamicLibrary.open('libsherpa-onnx-c-api.so');
          _log('[WakeWordService] DynamicLibrary.open(libsherpa-onnx-c-api.so) succeeded');
        } catch (e) {
          _log('[WakeWordService WARNING] DynamicLibrary.open(libsherpa-onnx-c-api.so) notice: $e');
        }
      }

      // 2. Initialize Dart FFI bindings
      _log('[WakeWordService] Invoking sherpa_onnx.initBindings()...');
      sherpa_onnx.initBindings();
      _log('[WakeWordService] sherpa_onnx.initBindings() completed successfully.');

      // 3. Resolve active wake phrase from storage if configured
      if (_wakePhraseStorage != null) {
        _activeWakePhrase = await _wakePhraseStorage.loadConfig();
      }

      // 4. Resolve model directory on device storage
      final String modelDirPath = await _resolveModelDirectory();
      _log('[WakeWordService] Model storage directory: $modelDirPath');

      final String encoderPath = '$modelDirPath/encoder.int8.onnx';
      final String decoderPath = '$modelDirPath/decoder.int8.onnx';
      final String joinerPath = '$modelDirPath/joiner.int8.onnx';
      final String tokensPath = '$modelDirPath/tokens.txt';
      final String fallbackKeywordsPath = '$modelDirPath/three_keywords.txt';
      final String activeKeywordsPath = '$modelDirPath/active_keywords.txt';

      // 5. Ensure all model assets are extracted to device filesystem
      await _extractAssetIfMissing('assets/models/kws/encoder.int8.onnx', encoderPath);
      await _extractAssetIfMissing('assets/models/kws/decoder.int8.onnx', decoderPath);
      await _extractAssetIfMissing('assets/models/kws/joiner.int8.onnx', joinerPath);
      await _extractAssetIfMissing('assets/models/kws/tokens.txt', tokensPath);
      await _extractAssetIfMissing('assets/models/kws/three_keywords.txt', fallbackKeywordsPath);

      // Write active keywords configuration with multi-variant aliases & responsive threshold
      final String keywordLine = _buildRuntimeKeywordsContent(_activeWakePhrase);
      final activeKeywordsFile = File(activeKeywordsPath);
      await activeKeywordsFile.writeAsString('$keywordLine\n', flush: true);

      // 6. Verify file presence and non-zero sizes on disk
      final encoderFile = File(encoderPath);
      final decoderFile = File(decoderPath);
      final joinerFile = File(joinerPath);
      final tokensFile = File(tokensPath);

      if (!await encoderFile.exists() || await encoderFile.length() == 0) {
        throw WakeWordFailure('Encoder model file missing or empty at $encoderPath');
      }
      if (!await decoderFile.exists() || await decoderFile.length() == 0) {
        throw WakeWordFailure('Decoder model file missing or empty at $decoderPath');
      }
      if (!await joinerFile.exists() || await joinerFile.length() == 0) {
        throw WakeWordFailure('Joiner model file missing or empty at $joinerPath');
      }
      if (!await tokensFile.exists() || await tokensFile.length() == 0) {
        throw WakeWordFailure('Tokens file missing or empty at $tokensPath');
      }
      if (!await activeKeywordsFile.exists() || await activeKeywordsFile.length() == 0) {
        throw WakeWordFailure('Active keywords file missing or empty at $activeKeywordsPath');
      }

      final String keywordsContent = await activeKeywordsFile.readAsString();
      _log('[WakeWordService] Verified model assets on disk:\n'
          '  Encoder: ${await encoderFile.length()} bytes\n'
          '  Decoder: ${await decoderFile.length()} bytes\n'
          '  Joiner: ${await joinerFile.length()} bytes\n'
          '  Tokens: ${await tokensFile.length()} bytes\n'
          '  Active Keyword: "${keywordsContent.trim()}" (Phrase: "${_activeWakePhrase.phrase}")');

      // 7. Build KeywordSpotterConfig matching active wake phrase
      _log('[WakeWordService] Constructing Sherpa-ONNX KeywordSpotterConfig (phrase="${_activeWakePhrase.phrase}")...');
      final config = _buildKeywordSpotterConfig(
        modelDirPath: modelDirPath,
        activeKeywordsPath: activeKeywordsPath,
        phrase: _activeWakePhrase,
      );

      // 8. Instantiate native KeywordSpotter and OnlineStream
      _log('[WakeWordService] Calling sherpa_onnx.KeywordSpotter(config)...');
      _spotter = sherpa_onnx.KeywordSpotter(config);
      _log('[WakeWordService] Native KeywordSpotter pointer: ${_spotter!.ptr}');

      _log('[WakeWordService] Creating native OnlineStream...');
      _stream = _spotter!.createStream();
      _log('[WakeWordService] Native OnlineStream pointer: ${_stream!.ptr}');

      _isInitialized = true;
      _isPaused = false;
      _processedFrameCount = 0;
      _log('[WakeWordService] *** Sherpa-ONNX KeywordSpotter successfully initialized and ready to detect "${_activeWakePhrase.phrase}" ***');
    } catch (e, stack) {
      _log('[WakeWordService ERROR] Initialization failed: $e\n$stack');
      _isInitialized = false;
      throw WakeWordFailure('Wake-word detection unavailable: $e');
    }
  }

  @override
  Future<void> updateWakePhrase(WakePhraseConfig newPhrase) async {
    _activeWakePhrase = newPhrase;
    if (!_isInitialized) {
      _log('[WakeWordService] updateWakePhrase called before init; configured phrase set to "${newPhrase.phrase}"');
      return;
    }

    _log('[WakeWordService] Updating wake phrase to "${newPhrase.phrase}" (${newPhrase.toKeywordLine()})...');

    try {
      _isPaused = true;
      if (_stream != null) {
        _stream!.free();
        _stream = null;
      }
      if (_spotter != null) {
        _spotter!.free();
        _spotter = null;
      }

      final String modelDirPath = await _resolveModelDirectory();
      final String activeKeywordsPath = '$modelDirPath/active_keywords.txt';
      await File(activeKeywordsPath)
          .writeAsString('${_buildRuntimeKeywordsContent(newPhrase)}\n', flush: true);

      final config = _buildKeywordSpotterConfig(
        modelDirPath: modelDirPath,
        activeKeywordsPath: activeKeywordsPath,
        phrase: newPhrase,
      );

      _spotter = sherpa_onnx.KeywordSpotter(config);
      _stream = _spotter!.createStream();
      _isPaused = false;
      _log('[WakeWordService] KeywordSpotter re-created successfully with "${newPhrase.phrase}"');
    } catch (e, stack) {
      _log('[WakeWordService ERROR] Failed to update wake phrase: $e\n$stack');
      _isPaused = false;
    }
  }

  static const double _runtimeKeywordsThreshold = 0.12;
  static const Map<String, List<String>> _predefinedAliases = <String, List<String>>{
    'alexa': <String>[
      '▁A LE X A',
      '▁A L E X A',
      '▁A LE K S A',
      '▁A L E K S A',
    ],
    'jarvis': <String>[
      '▁JA R VI S',
      '▁JA R V I S',
      '▁JA R V IS',
      '▁JA R V ES',
      '▁JA R VE S',
      '▁JA R V US',
    ],
    'computer': <String>[
      '▁COMP U TER',
      '▁COM P U TER',
      '▁CO M P U TER',
      '▁C O M P U TER',
      '▁COMP U T ER',
    ],
    'hey_siri': <String>[
      '▁HE Y ▁S I RI',
      '▁HE Y ▁S Y RI',
      '▁HE Y ▁S E R I',
      '▁HE Y ▁SE R I',
      '▁HE Y ▁SE RI',
    ],
    'three': <String>[
      '▁THREE',
      '▁TH RE E',
      '▁TH R E E',
      '▁T H R E E',
    ],
  };

  /// Builds runtime Sherpa-ONNX keyword lines with verified phonetic/BPE variants
  /// and a responsive detection threshold so predefined and custom wake words
  /// trigger reliably on natural speech.
  String _buildRuntimeKeywordsContent(WakePhraseConfig phrase) {
    final double effectiveScore = math.max(phrase.score, 1.8);
    final double effectiveThreshold =
        math.min(phrase.threshold, _runtimeKeywordsThreshold);

    final Set<String> tokenLines = <String>{};
    for (final String line in phrase.tokenizedKeyword.split('\n')) {
      final String trimmed = line.trim();
      if (_areAllTokensValid(trimmed)) {
        tokenLines.add(trimmed);
      }
    }

    final List<String>? aliases = _predefinedAliases[phrase.id];
    if (aliases != null) {
      for (final String alias in aliases) {
        if (_areAllTokensValid(alias)) {
          tokenLines.add(alias);
        }
      }
    } else if (phrase.isCustom) {
      for (final String variant in _buildCustomTokenVariants(phrase.phrase)) {
        if (_areAllTokensValid(variant)) {
          tokenLines.add(variant);
        }
      }
    }

    if (tokenLines.isEmpty) {
      tokenLines.add(phrase.tokenizedKeyword.trim());
    }

    return tokenLines
        .take(8)
        .map((String tok) =>
            '$tok :${effectiveScore.toStringAsFixed(1)} #${effectiveThreshold.toStringAsFixed(4)} @${phrase.keywordId}')
        .join('\n');
  }

  bool _areAllTokensValid(String line) {
    if (line.isEmpty) return false;
    final List<String> parts =
        line.split(RegExp(r'\s+')).where((String p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return false;
    return parts.every(BpeTokenizer.isTokenInVocab);
  }

  List<String> _buildCustomTokenVariants(String phrase) {
    final List<String> words = phrase
        .trim()
        .toUpperCase()
        .split(RegExp(r'\s+'))
        .where((String w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return const <String>[];

    // 1. Forward BPE via BpeTokenizer
    final String forward = BpeTokenizer.tokenize(phrase);

    // 2. Reverse-greedy BPE (captures suffix tokens like IS/ES/ER/TER/RI)
    final List<String> reverseWords = <String>[];
    for (final String word in words) {
      final String prefixed = '\u2581$word';
      final List<String> rev = <String>[];
      int end = prefixed.length;
      while (end > 0) {
        String? matched;
        for (int start = 0; start < end; start++) {
          final String sub = prefixed.substring(start, end);
          if (BpeTokenizer.isTokenInVocab(sub)) {
            matched = sub;
            end = start;
            break;
          }
        }
        if (matched == null) {
          end--;
        } else {
          rev.insert(0, matched);
        }
      }
      if (rev.isNotEmpty) {
        reverseWords.add(rev.join(' '));
      }
    }
    final String reverse = reverseWords.join(' ');

    // 3. Fine-grained character-level BPE fallback
    final List<String> charTokens = <String>[];
    for (final String word in words) {
      final String first = '\u2581${word[0]}';
      if (BpeTokenizer.isTokenInVocab(first)) {
        charTokens.add(first);
        for (int i = 1; i < word.length; i++) {
          final String ch = word[i];
          if (BpeTokenizer.isTokenInVocab(ch)) {
            charTokens.add(ch);
          }
        }
      }
    }
    final String fineGrained = charTokens.join(' ');

    return <String>{
      if (forward.isNotEmpty) forward,
      if (reverse.isNotEmpty) reverse,
      if (fineGrained.isNotEmpty) fineGrained,
    }.toList();
  }

  sherpa_onnx.KeywordSpotterConfig _buildKeywordSpotterConfig({
    required String modelDirPath,
    required String activeKeywordsPath,
    required WakePhraseConfig phrase,
  }) {
    final double effectiveScore = math.max(phrase.score, 1.8);
    final double effectiveThreshold =
        math.min(phrase.threshold, _runtimeKeywordsThreshold);
    return sherpa_onnx.KeywordSpotterConfig(
      feat: const sherpa_onnx.FeatureConfig(
        sampleRate: AudioConstants.sampleRate16k,
        featureDim: 80,
      ),
      model: sherpa_onnx.OnlineModelConfig(
        transducer: sherpa_onnx.OnlineTransducerModelConfig(
          encoder: '$modelDirPath/encoder.int8.onnx',
          decoder: '$modelDirPath/decoder.int8.onnx',
          joiner: '$modelDirPath/joiner.int8.onnx',
        ),
        tokens: '$modelDirPath/tokens.txt',
        numThreads: 2,
        provider: 'cpu',
        debug: false,
      ),
      keywordsFile: activeKeywordsPath,
      keywordsScore: effectiveScore,
      keywordsThreshold: effectiveThreshold,
      numTrailingBlanks: 2,
      maxActivePaths: 12,
    );
  }

  Future<String> _resolveModelDirectory() async {
    if (_customModelDir != null) {
      final dir = Directory(_customModelDir);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir.path;
    }

    String? storageDir;
    try {
      storageDir = await _methodChannel.invokeMethod<String>('getAppStorageDir');
      _log('[WakeWordService] getAppStorageDir returned: $storageDir');
    } catch (e) {
      _log('[WakeWordService] getAppStorageDir exception (fallback to temp): $e');
    }

    storageDir ??= Directory.systemTemp.path;
    final dir = Directory('$storageDir/sherpa_kws_models');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir.path;
  }

  Future<void> _extractAssetIfMissing(String assetPath, String targetPath) async {
    final File targetFile = File(targetPath);
    try {
      final ByteData data = await rootBundle.load(assetPath);
      final Uint8List bytes =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);

      bool needsUpdate = !await targetFile.exists() || (await targetFile.length()) != bytes.length;
      if (!needsUpdate && bytes.length < 10000) {
        final existingBytes = await targetFile.readAsBytes();
        needsUpdate = !listEquals(existingBytes, bytes);
      }

      if (needsUpdate) {
        await targetFile.writeAsBytes(bytes, flush: true);
        _log('[WakeWordService] Extracted/updated asset: $assetPath -> $targetPath (${bytes.length} bytes)');
      } else {
        _log('[WakeWordService] Asset already present: $targetPath (${bytes.length} bytes)');
      }
    } catch (e) {
      if (!await targetFile.exists()) {
        _log('[WakeWordService ERROR] Failed to extract asset $assetPath: $e');
        throw WakeWordFailure('Missing required model asset $assetPath: $e');
      }
    }
  }

  @override
  void processAudio(Uint8List pcmBytes) {
    if (!_isInitialized) {
      if (_processedFrameCount % 50 == 0) {
        _log('[WakeWordService WARNING] processAudio() called but WakeWordService is NOT initialized');
      }
      return;
    }
    if (_isPaused) {
      return;
    }
    if (_spotter == null || _stream == null || pcmBytes.isEmpty) {
      _log('[WakeWordService WARNING] processAudio(): spotter/stream is null or bytes empty');
      return;
    }

    try {
      final ByteData bd = ByteData.sublistView(pcmBytes);
      final int sampleCount = pcmBytes.length ~/ 2;
      if (sampleCount == 0) return;

      final Float32List floatSamples = Float32List(sampleCount);
      double minSample = 0.0;
      double maxSample = 0.0;
      double sumSquares = 0.0;
      int clippedCount = 0;

      for (int i = 0; i < sampleCount; i++) {
        final double raw = bd.getInt16(i * 2, Endian.little) / 32768.0;
        final double scaled = raw * softwareGain;
        if (scaled > 1.0 || scaled < -1.0) {
          clippedCount++;
        }
        final double s = scaled.clamp(-1.0, 1.0);
        floatSamples[i] = s;
        sumSquares += s * s;
        if (s < minSample) minSample = s;
        if (s > maxSample) maxSample = s;
      }

      final double rms = math.sqrt(sumSquares / sampleCount);
      _processedFrameCount++;

      // 1. Check readiness BEFORE acceptWaveform
      final bool readyBefore = _spotter!.isReady(_stream!);

      // 2. Feed float32 samples to native Sherpa-ONNX stream
      _stream!.acceptWaveform(
        samples: floatSamples,
        sampleRate: AudioConstants.sampleRate16k,
      );

      // 3. Check readiness AFTER acceptWaveform
      final bool readyAfter = _spotter!.isReady(_stream!);

      // 4. Decode loop: decode every chunk that is ready
      int decodeSteps = 0;
      while (_spotter!.isReady(_stream!)) {
        _spotter!.decode(_stream!);
        decodeSteps++;
        _log('[WakeWordService] decode() executed (step #$decodeSteps, frame #$_processedFrameCount)');
      }

      // 5. Readiness after decode loop drains chunks
      final bool readyEnd = _spotter!.isReady(_stream!);

      // 6. Check keyword detection result
      final sherpa_onnx.KeywordResult result = _spotter!.getResult(_stream!);
      final String detectedKeyword = result.keyword;

      // Diagnostic logging: log every frame for first 5 frames, then every 20 frames,
      // or whenever a decode cycle occurred, or when a keyword was detected.
      final bool shouldLog = _processedFrameCount <= 5 ||
          _processedFrameCount % 20 == 0 ||
          decodeSteps > 0 ||
          detectedKeyword.isNotEmpty;

      if (shouldLog) {
        _log('[WakeWordService] Frame #$_processedFrameCount: '
            'samples=$sampleCount (${pcmBytes.length}B), '
            'Gain=${softwareGain.toStringAsFixed(1)}x, Clipped=$clippedCount, '
            'RMS=${(rms * 1000).toStringAsFixed(1)}m, '
            'PeakRange=[${minSample.toStringAsFixed(3)}, ${maxSample.toStringAsFixed(3)}], '
            'readyBefore=$readyBefore, readyAfter=$readyAfter, '
            'decodes=$decodeSteps, readyEnd=$readyEnd, '
            'result="$detectedKeyword"');
      }

      if (clippedCount > 0 && (_processedFrameCount % 10 == 0 || clippedCount > sampleCount * 0.05)) {
        _log('[WakeWordService WARNING] Frame #$_processedFrameCount clipping detected: $clippedCount / $sampleCount samples clipped at gain ${softwareGain.toStringAsFixed(1)}x');
      }

      // 7. Handle keyword match or periodic quiet-state reset to prevent long-running drift
      if (detectedKeyword.isNotEmpty) {
        _consecutiveQuietFrames = 0;
        _log('[WakeWordService] *** KEYWORD DETECTED: $detectedKeyword *** '
            'Keyword="$detectedKeyword", Frame=#$_processedFrameCount, DecodeSteps=$decodeSteps');
        _spotter!.reset(_stream!);
        if (!_wakeWordController.isClosed) {
          _wakeWordController.add(detectedKeyword);
        }
      } else if (rms < 0.008) {
        _consecutiveQuietFrames++;
        if (_consecutiveQuietFrames >= _quietResetIntervalFrames) {
          _consecutiveQuietFrames = 0;
          _spotter!.reset(_stream!);
        }
      } else {
        _consecutiveQuietFrames = 0;
      }
    } catch (e, stack) {
      _log('[WakeWordService ERROR] processAudio error: $e\n$stack');
    }
  }

  @override
  void pause() {
    _log('[WakeWordService] pause() called. Pausing detection.');
    _isPaused = true;
    if (_spotter != null && _stream != null) {
      _spotter!.reset(_stream!);
    }
  }

  @override
  void resume() {
    _log('[WakeWordService] resume() called. Resuming detection.');
    if (_spotter != null && _stream != null) {
      _spotter!.reset(_stream!);
    }
    _isPaused = false;
  }

  @override
  void reset() {
    _log('[WakeWordService] reset() called.');
    if (_spotter != null && _stream != null) {
      _spotter!.reset(_stream!);
    }
  }

  @override
  Future<void> dispose() async {
    _log('[WakeWordService] dispose() called. Releasing native resources.');
    _isPaused = true;
    _isInitialized = false;

    if (_stream != null) {
      try {
        _stream!.free();
      } catch (e) {
        _log('[WakeWordService] Error freeing stream: $e');
      }
      _stream = null;
    }

    if (_spotter != null) {
      try {
        _spotter!.free();
      } catch (e) {
        _log('[WakeWordService] Error freeing spotter: $e');
      }
      _spotter = null;
    }

    if (!_wakeWordController.isClosed) {
      await _wakeWordController.close();
    }
  }
}
