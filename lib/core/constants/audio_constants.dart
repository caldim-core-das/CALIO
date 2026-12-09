/// Constants for audio capture and cloud ASR processing.
class AudioConstants {
  AudioConstants._();

  /// Standard sampling rate required by modern cloud ASR engines (16 kHz).
  static const int sampleRate16k = 16000;

  /// Standard bit depth for PCM audio (16-bit signed integer).
  static const int bitDepth16Bit = 16;

  /// Single channel (mono) voice recording.
  static const int channelCountMono = 1;

  /// Default frame/chunk duration for real-time cloud streaming (100 ms).
  static const int defaultChunkDurationMs = 100;

  /// Bytes per sample for 16-bit PCM: 2 bytes.
  static const int bytesPerSample = 2;

  /// Number of bytes in a 100ms chunk at 16kHz 16-bit mono:
  /// 16000 samples/sec * 0.100 sec * 2 bytes/sample * 1 channel = 3200 bytes.
  static const int defaultChunkSizeBytes =
      (sampleRate16k * defaultChunkDurationMs ~/ 1000) *
      bytesPerSample *
      channelCountMono;

  /// Baseline threshold in dBFS below which audio is considered silence.
  /// (Default fallback; ListeningController employs adaptive dual-threshold estimation).
  static const double silenceThresholdDbfs = -38.2;

  /// Method and Event channel identifiers for Android platform audio capture.
  static const String audioMethodChannel =
      'com.siribot.online_siribot/audio_record';
  static const String audioStreamEventChannel =
      'com.siribot.online_siribot/audio_stream';
}
