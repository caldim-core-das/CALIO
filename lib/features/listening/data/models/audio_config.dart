import '../../../../core/constants/audio_constants.dart';

/// Audio recording configuration suitable for Cloud ASR engines.
class AudioConfig {
  final int sampleRate;
  final int bitDepth;
  final int channels;
  final int chunkDurationMs;
  final String audioSource;

  const AudioConfig({
    this.sampleRate = AudioConstants.sampleRate16k,
    this.bitDepth = AudioConstants.bitDepth16Bit,
    this.channels = AudioConstants.channelCountMono,
    this.chunkDurationMs = AudioConstants.defaultChunkDurationMs,
    this.audioSource = 'MIC',
  });

  /// Calculates expected chunk size in bytes.
  int get chunkSizeBytes =>
      (sampleRate * chunkDurationMs ~/ 1000) * (bitDepth ~/ 8) * channels;

  @override
  String toString() =>
      'AudioConfig(sampleRate: ${sampleRate}Hz, bitDepth: $bitDepth-bit, '
      'channels: $channels, chunkDurationMs: ${chunkDurationMs}ms, '
      'chunkSizeBytes: $chunkSizeBytes bytes, audioSource: $audioSource)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AudioConfig &&
          runtimeType == other.runtimeType &&
          sampleRate == other.sampleRate &&
          bitDepth == other.bitDepth &&
          channels == other.channels &&
          chunkDurationMs == other.chunkDurationMs &&
          audioSource == other.audioSource;

  @override
  int get hashCode =>
      sampleRate.hashCode ^
      bitDepth.hashCode ^
      channels.hashCode ^
      chunkDurationMs.hashCode ^
      audioSource.hashCode;
}
