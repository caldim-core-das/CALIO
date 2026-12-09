import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';

import '../../../listening/data/services/audio_capture_service.dart';
import '../../domain/models/wake_phrase_config.dart';
import 'acoustic_recognizer.dart';

/// State of the pronunciation calibration workflow.
enum CalibrationState {
  idle,
  recording,
  analyzing,
  sampleAccepted,
  sampleRejected,
  completed,
  error;

  bool get isRecording => this == CalibrationState.recording;
  bool get isAnalyzing => this == CalibrationState.analyzing;
  bool get isCompleted => this == CalibrationState.completed;
  bool get isRejected => this == CalibrationState.sampleRejected;
}

/// A validated pronunciation sample collected during calibration.
class CalibrationSample {
  final int index;
  final String recognizedText;
  final List<String> tokens;
  final double rms;
  final double similarity;

  const CalibrationSample({
    required this.index,
    required this.recognizedText,
    required this.tokens,
    required this.rms,
    required this.similarity,
  });

  String get tokenLine => tokens.join(' ');

  @override
  String toString() =>
      'CalibrationSample(#$index: "$recognizedText" -> tokens: $tokenLine, rms: ${rms.toStringAsFixed(4)})';
}

/// Service managing the 5-sample on-device pronunciation calibration workflow.
class PronunciationCalibrationService extends ChangeNotifier {
  static const int requiredSampleCount = 5;
  static const double minRmsThreshold = 0.005;
  static const int minSampleDurationBytes = 9600; // ~0.3s at 16kHz 16-bit mono

  final AcousticRecognizer _recognizer;
  final AudioCaptureService? _audioCaptureService;

  CalibrationState _state = CalibrationState.idle;
  String _statusMessage = 'Tap the microphone and speak your phrase clearly.';
  String? _calibratedPhrase;
  final List<CalibrationSample> _samples = [];
  List<String> _calibratedTokenLines = [];

  StreamSubscription<Uint8List>? _recordSub;
  final List<int> _capturedAudioBuffer = [];
  Timer? _recordingTimer;

  PronunciationCalibrationService({
    AcousticRecognizer? recognizer,
    AudioCaptureService? audioCaptureService,
  })  : _recognizer = recognizer ?? SherpaOnnxAcousticRecognizer(),
        _audioCaptureService = audioCaptureService;

  CalibrationState get state => _state;
  String get statusMessage => _statusMessage;
  int get sampleCount => _samples.length;
  List<CalibrationSample> get samples => List.unmodifiable(_samples);
  bool get isCalibrationComplete =>
      _state == CalibrationState.completed && _samples.length == requiredSampleCount;
  String? get calibratedPhrase => _calibratedPhrase;

  /// Returns the calibrated token string formatted for WakePhraseConfig.
  /// If multiple candidate lines were generated, they are joined by newline.
  String? get calibratedTokens =>
      _calibratedTokenLines.isNotEmpty ? _calibratedTokenLines.join('\n') : null;

  bool _disposed = false;

  void _setState(CalibrationState newState, String message) {
    if (_disposed) return;
    _state = newState;
    _statusMessage = message;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _stopRecordingTimer();
    _recordSub?.cancel();
    _recordSub = null;
    _capturedAudioBuffer.clear();
    if (_audioCaptureService != null && _audioCaptureService.status.isRecording) {
      unawaited(_audioCaptureService.stop());
    }
    super.dispose();
  }

  /// Resets calibration state completely (e.g. when text changes or user taps reset).
  void reset() {
    _stopRecordingTimer();
    _recordSub?.cancel();
    _recordSub = null;
    _capturedAudioBuffer.clear();
    _samples.clear();
    _calibratedTokenLines = [];
    _calibratedPhrase = null;
    _setState(CalibrationState.idle, 'Tap the microphone and speak your phrase clearly.');
  }

  void _stopRecordingTimer() {
    _recordingTimer?.cancel();
    _recordingTimer = null;
  }

  /// Starts recording a single pronunciation sample from the microphone.
  /// Automatically stops and processes after [durationSeconds].
  Future<void> startRecordingSample(
    String phrase, {
    double durationSeconds = 2.0,
  }) async {
    final validationError = BpeTokenizer.validatePhrase(phrase);
    if (validationError != null) {
      _setState(CalibrationState.error, validationError);
      return;
    }

    if (_state.isRecording || _state.isAnalyzing) {
      debugPrint('[PronunciationCalibration] Already recording or analyzing, ignoring request.');
      return;
    }

    if (_calibratedPhrase != null && _calibratedPhrase != phrase.trim().toUpperCase()) {
      reset();
    }
    _calibratedPhrase = phrase.trim().toUpperCase();

    final audioService = _audioCaptureService ?? PlatformAudioCaptureService.instance;
    _capturedAudioBuffer.clear();
    _setState(
      CalibrationState.recording,
      'Listening for sample ${sampleCount + 1}/$requiredSampleCount... Speak now.',
    );

    try {
      await audioService.start();

      _recordSub = audioService.audioStream.listen((chunk) {
        _capturedAudioBuffer.addAll(chunk);
      });

      _recordingTimer = Timer(Duration(milliseconds: (durationSeconds * 1000).toInt()), () async {
        await stopAndProcessSample(phrase);
      });
    } catch (e) {
      _setState(CalibrationState.error, 'Microphone error: $e');
    }
  }

  /// Stops recording and processes the captured PCM audio buffer.
  Future<bool> stopAndProcessSample(String phrase) async {
    _stopRecordingTimer();
    await _recordSub?.cancel();
    _recordSub = null;

    final audioService = _audioCaptureService ?? PlatformAudioCaptureService.instance;
    try {
      await audioService.stop();
    } catch (_) {}

    final pcmBytes = Uint8List.fromList(_capturedAudioBuffer);
    _capturedAudioBuffer.clear();

    return processSampleBytes(phrase, pcmBytes);
  }

  /// Processes raw 16kHz 16-bit mono PCM bytes for one calibration sample.
  Future<bool> processSampleBytes(String phrase, Uint8List pcmBytes) async {
    final trimmedPhrase = phrase.trim();
    if (_calibratedPhrase != null && _calibratedPhrase != trimmedPhrase.toUpperCase()) {
      reset();
    }
    _calibratedPhrase = trimmedPhrase.toUpperCase();

    // 1. Check duration / byte count
    if (pcmBytes.length < minSampleDurationBytes) {
      _setState(
        CalibrationState.sampleRejected,
        'Recording too short. Please speak the phrase clearly.',
      );
      return false;
    }

    // 2. Check audio energy / RMS
    final sampleCountInt = pcmBytes.length ~/ 2;
    final bd = ByteData.sublistView(pcmBytes);
    double sumSquares = 0.0;
    for (int i = 0; i < sampleCountInt; i++) {
      final s = bd.getInt16(i * 2, Endian.little) / 32768.0;
      sumSquares += s * s;
    }
    final rms = math.sqrt(sumSquares / sampleCountInt);

    if (rms < minRmsThreshold) {
      _setState(
        CalibrationState.sampleRejected,
        'Audio too quiet (RMS: ${rms.toStringAsFixed(4)}). Speak closer to the microphone.',
      );
      return false;
    }

    // 3. Acoustic recognition
    _setState(CalibrationState.analyzing, 'Analyzing pronunciation sample...');
    RecognitionResult result;
    try {
      result = await _recognizer.recognize(pcmBytes);
    } catch (e) {
      _setState(CalibrationState.error, 'Recognition failed: $e');
      return false;
    }

    return addRecognitionResult(trimmedPhrase, result, rms);
  }

  /// Validates and records a recognition result for the current sample.
  bool addRecognitionResult(
    String phrase,
    RecognitionResult result,
    double rms,
  ) {
    final text = result.text.trim();
    final tokens = result.tokens;

    // 1. Non-empty check
    if (text.isEmpty || tokens.isEmpty) {
      _setState(
        CalibrationState.sampleRejected,
        'Unclear pronunciation. Please repeat your phrase clearly.',
      );
      return false;
    }

    // 2. Vocabulary validity check
    for (final t in tokens) {
      if (!BpeTokenizer.isTokenInVocab(t)) {
        _setState(
          CalibrationState.sampleRejected,
          'Sample contains unsupported acoustic token: "$t". Please repeat clearly.',
        );
        return false;
      }
    }

    // 3. Phonetic and letter alignment with entered phrase
    final sim = computeSimilarity(phrase, text);
    final initialMatches = matchesInitialSound(phrase, text);

    if (sim < 0.40 && !initialMatches) {
      _setState(
        CalibrationState.sampleRejected,
        'Spoken audio ("$text") did not match "$phrase". Please speak your wake phrase.',
      );
      return false;
    }

    // 4. Accept sample
    final sample = CalibrationSample(
      index: _samples.length + 1,
      recognizedText: text,
      tokens: List.unmodifiable(tokens),
      rms: rms,
      similarity: sim,
    );
    _samples.add(sample);

    debugPrint('[PronunciationCalibration] Accepted sample $sample');

    if (_samples.length < requiredSampleCount) {
      _setState(
        CalibrationState.sampleAccepted,
        'Sample ${_samples.length}/$requiredSampleCount accepted! Speak again.',
      );
      return true;
    } else {
      // 5 samples collected -> finalize consistency
      final success = _finalizeCalibration(phrase);
      if (success) {
        _setState(
          CalibrationState.completed,
          'Calibration complete! Ready to save custom wake word.',
        );
        return true;
      } else {
        _setState(
          CalibrationState.sampleRejected,
          'Pronunciation was inconsistent across samples. Please calibrate again.',
        );
        return false;
      }
    }
  }

  /// Finalizes calibration by deriving stable acoustic keyword paths across the 5 samples.
  bool _finalizeCalibration(String phrase) {
    if (_samples.length < requiredSampleCount) return false;

    // Count frequency of unique token lines
    final Map<String, int> frequencies = {};
    for (final s in _samples) {
      final line = s.tokenLine;
      frequencies[line] = (frequencies[line] ?? 0) + 1;
    }

    final sortedEntries = frequencies.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    debugPrint('[PronunciationCalibration] Finalizing token frequencies: $frequencies');

    // Check consistency: dominant path must have count >= 2, or top 2 paths must cover >= 3 samples
    final topCount = sortedEntries.first.value;
    final topTwoCount = sortedEntries.take(2).fold(0, (sum, e) => sum + e.value);

    if (topCount < 2 && topTwoCount < 3) {
      debugPrint('[PronunciationCalibration] Failed consistency check: topCount=$topCount, topTwo=$topTwoCount');
      return false;
    }

    // Select candidate paths: take top 1 or 2 (at most 3) paths
    final List<String> candidates = [];
    for (final entry in sortedEntries) {
      if (entry.value >= 1 && candidates.length < 2) {
        candidates.add(entry.key);
      }
    }

    // Validate that candidate tokens are non-empty and non-trivial
    for (final c in candidates) {
      final toks = c.split(' ');
      if (toks.isEmpty || (toks.length == 1 && toks[0].length < 3)) {
        debugPrint('[PronunciationCalibration] Candidate "$c" rejected as overly broad or trivial');
        return false;
      }
    }

    _calibratedTokenLines = List<String>.from(candidates);
    debugPrint('[PronunciationCalibration] Derived calibrated candidate lines: $_calibratedTokenLines');
    return _calibratedTokenLines.isNotEmpty;
  }

  /// Longest Common Subsequence similarity between phrase and recognized text.
  static double computeSimilarity(String phrase, String recognized) {
    final p = phrase.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    final r = recognized.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    if (p.isEmpty || r.isEmpty) return 0.0;

    final m = p.length;
    final n = r.length;
    final dp = List.generate(m + 1, (_) => List.filled(n + 1, 0));

    for (int i = 1; i <= m; i++) {
      for (int j = 1; j <= n; j++) {
        if (p[i - 1] == r[j - 1]) {
          dp[i][j] = dp[i - 1][j - 1] + 1;
        } else {
          dp[i][j] = math.max(dp[i - 1][j], dp[i][j - 1]);
        }
      }
    }

    final lcs = dp[m][n];
    return (2.0 * lcs) / (m + n);
  }

  /// Checks if initial letter / sound class matches.
  static bool matchesInitialSound(String phrase, String recognized) {
    final p = phrase.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    final r = recognized.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    if (p.isEmpty || r.isEmpty) return false;
    return p[0] == r[0];
  }
}
