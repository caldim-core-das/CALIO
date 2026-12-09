import 'speech_provider_type.dart';

/// Represents a single word in a transcription result.
class WordTiming {
  final String word;
  final Duration startOffset;
  final Duration endOffset;
  final double? confidence;

  const WordTiming({
    required this.word,
    required this.startOffset,
    required this.endOffset,
    this.confidence,
  });

  @override
  String toString() =>
      'WordTiming("$word", ${startOffset.inMilliseconds}-${endOffset.inMilliseconds}ms)';
}

/// Provider-independent transcription output from a Cloud ASR stream.
class TranscriptionResult {
  /// Recognized text content.
  final String text;

  /// True if this segment is confirmed/finalized; false if interim/hypothesized.
  final bool isFinal;

  /// Confidence score between 0.0 and 1.0, if provided by the engine.
  final double? confidence;

  /// Stability score between 0.0 and 1.0 for interim hypotheses.
  final double? stability;

  /// Which speech provider produced this result.
  final SpeechProviderType provider;

  /// Wall-clock timestamp when result was emitted.
  final DateTime timestamp;

  /// Optional word-level timing and confidence breakdown.
  final List<WordTiming>? words;

  TranscriptionResult({
    required this.text,
    required this.isFinal,
    this.confidence,
    this.stability,
    required this.provider,
    DateTime? timestamp,
    this.words,
  }) : timestamp = timestamp ?? DateTime.now();

  /// Creates an empty initial result.
  factory TranscriptionResult.empty(SpeechProviderType provider) {
    return TranscriptionResult(
      text: '',
      isFinal: false,
      provider: provider,
    );
  }

  @override
  String toString() =>
      'TranscriptionResult(provider: ${provider.name}, isFinal: $isFinal, '
      'confidence: ${confidence?.toStringAsFixed(2)}, text: "$text")';
}
