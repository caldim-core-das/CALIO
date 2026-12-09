import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import '../../../../core/constants/audio_constants.dart';

/// Result of an on-device acoustic speech recognition pass.
class RecognitionResult {
  final String text;
  final List<String> tokens;

  const RecognitionResult({
    required this.text,
    required this.tokens,
  });

  @override
  String toString() => 'RecognitionResult(text: "$text", tokens: $tokens)';
}

/// Abstract contract for on-device acoustic recognition.
abstract class AcousticRecognizer {
  Future<void> initialize();
  Future<RecognitionResult> recognize(Uint8List pcmBytes);
  Future<void> dispose();
}

/// Real on-device acoustic recognizer using Sherpa-ONNX Zipformer model.
class SherpaOnnxAcousticRecognizer implements AcousticRecognizer {
  final MethodChannel _methodChannel;
  final String? _customModelDir;
  sherpa_onnx.OnlineRecognizer? _recognizer;
  bool _isInitialized = false;

  SherpaOnnxAcousticRecognizer({
    MethodChannel? methodChannel,
    String? customModelDir,
  })  : _methodChannel = methodChannel ??
            const MethodChannel(AudioConstants.audioMethodChannel),
        _customModelDir = customModelDir;

  bool get isInitialized => _isInitialized;

  @override
  Future<void> initialize() async {
    if (_isInitialized) return;

    try {
      if (Platform.isAndroid) {
        try {
          DynamicLibrary.open('libonnxruntime.so');
        } catch (_) {}
        try {
          DynamicLibrary.open('libsherpa-onnx-c-api.so');
        } catch (_) {}
      } else if (Platform.isWindows) {
        final pubOrt =
            r'C:\Users\CDSHIT\AppData\Local\Pub\Cache\hosted\pub.dev\sherpa_onnx_windows-2.0.1\windows\x64\onnxruntime.dll';
        if (File(pubOrt).existsSync()) {
          try {
            DynamicLibrary.open(pubOrt);
          } catch (_) {}
        }
      }

      sherpa_onnx.initBindings();

      final String modelDirPath = await _resolveModelDirectory();
      final String encoderPath = '$modelDirPath/encoder.int8.onnx';
      final String decoderPath = '$modelDirPath/decoder.int8.onnx';
      final String joinerPath = '$modelDirPath/joiner.int8.onnx';
      final String tokensPath = '$modelDirPath/tokens.txt';

      await _extractAssetIfMissing('assets/models/kws/encoder.int8.onnx', encoderPath);
      await _extractAssetIfMissing('assets/models/kws/decoder.int8.onnx', decoderPath);
      await _extractAssetIfMissing('assets/models/kws/joiner.int8.onnx', joinerPath);
      await _extractAssetIfMissing('assets/models/kws/tokens.txt', tokensPath);

      final config = sherpa_onnx.OnlineRecognizerConfig(
        feat: const sherpa_onnx.FeatureConfig(
          sampleRate: AudioConstants.sampleRate16k,
          featureDim: 80,
        ),
        model: sherpa_onnx.OnlineModelConfig(
          transducer: sherpa_onnx.OnlineTransducerModelConfig(
            encoder: encoderPath,
            decoder: decoderPath,
            joiner: joinerPath,
          ),
          tokens: tokensPath,
          numThreads: 2,
          modelType: 'zipformer2',
        ),
        decodingMethod: 'greedy_search',
        maxActivePaths: 4,
        enableEndpoint: true,
        rule1MinTrailingSilence: 2.4,
        rule2MinTrailingSilence: 1.0,
        rule3MinUtteranceLength: 30.0,
      );

      _recognizer = sherpa_onnx.OnlineRecognizer(config);
      _isInitialized = true;
      debugPrint('[AcousticRecognizer] OnlineRecognizer initialized successfully.');
    } catch (e) {
      debugPrint('[AcousticRecognizer ERROR] Failed to initialize: $e');
      _isInitialized = false;
      rethrow;
    }
  }

  @override
  Future<RecognitionResult> recognize(Uint8List pcmBytes) async {
    if (!_isInitialized || _recognizer == null) {
      await initialize();
    }

    final sampleCount = pcmBytes.length ~/ 2;
    if (sampleCount == 0) {
      return const RecognitionResult(text: '', tokens: []);
    }

    final bd = ByteData.sublistView(pcmBytes);
    final floatSamples = Float32List(sampleCount);
    for (int i = 0; i < sampleCount; i++) {
      floatSamples[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
    }

    final stream = _recognizer!.createStream();
    try {
      stream.acceptWaveform(
        samples: floatSamples,
        sampleRate: AudioConstants.sampleRate16k,
      );
      // Append a small silence tail to ensure endpointing finishes
      stream.acceptWaveform(
        samples: Float32List(4800),
        sampleRate: AudioConstants.sampleRate16k,
      );
      stream.inputFinished();

      while (_recognizer!.isReady(stream)) {
        _recognizer!.decode(stream);
      }

      final rawResult = _recognizer!.getResult(stream);
      final rawTokens = rawResult.tokens;
      final text = rawResult.text.trim();

      // Normalize tokens: replace leading ASCII space (32) with '\u2581' for vocabulary match
      final normalizedTokens = rawTokens.map((t) {
        if (t.startsWith(' ')) {
          return '\u2581${t.substring(1)}';
        }
        return t;
      }).toList();

      debugPrint('[AcousticRecognizer] Recognized text: "$text", tokens: $normalizedTokens');
      return RecognitionResult(text: text, tokens: normalizedTokens);
    } finally {
      stream.free();
    }
  }

  @override
  Future<void> dispose() async {
    if (_recognizer != null) {
      try {
        _recognizer!.free();
      } catch (_) {}
      _recognizer = null;
    }
    _isInitialized = false;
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
    } catch (_) {}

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
      }
    } catch (_) {}
  }
}

/// Mock recognizer for deterministic automated unit testing.
class MockAcousticRecognizer implements AcousticRecognizer {
  bool _initialized = true;
  bool get isInitialized => _initialized;
  RecognitionResult Function(Uint8List pcmBytes)? onRecognize;

  MockAcousticRecognizer({this.onRecognize});

  @override
  Future<void> initialize() async {
    _initialized = true;
  }

  @override
  Future<RecognitionResult> recognize(Uint8List pcmBytes) async {
    if (onRecognize != null) {
      return onRecognize!(pcmBytes);
    }
    return const RecognitionResult(text: '', tokens: []);
  }

  @override
  Future<void> dispose() async {
    _initialized = false;
  }
}
