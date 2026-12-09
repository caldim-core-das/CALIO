import 'dart:typed_data';

/// Represents a single audio frame/chunk formatted for Cloud ASR streaming.
class AudioChunk {
  /// Raw PCM audio byte payload.
  final Uint8List bytes;

  /// Monotonically increasing sequence number (0-indexed).
  final int sequenceNumber;

  /// Time offset of this chunk from start of recording.
  final Duration timestamp;

  /// Normalized audio energy level between 0.0 (silence) and 1.0 (loudest).
  final double normalizedEnergy;

  /// Approximate decibel level relative to full scale (dBFS).
  final double dbfs;

  /// Peak amplitude in this chunk (0 to 32767 for 16-bit PCM).
  final int peak;

  /// Indicates if this is the final closing chunk of the stream.
  final bool isLast;

  const AudioChunk({
    required this.bytes,
    required this.sequenceNumber,
    required this.timestamp,
    required this.normalizedEnergy,
    required this.dbfs,
    this.peak = 0,
    this.isLast = false,
  });

  /// Length of payload in bytes.
  int get byteLength => bytes.length;

  AudioChunk copyWith({
    Uint8List? bytes,
    int? sequenceNumber,
    Duration? timestamp,
    double? normalizedEnergy,
    double? dbfs,
    int? peak,
    bool? isLast,
  }) {
    return AudioChunk(
      bytes: bytes ?? this.bytes,
      sequenceNumber: sequenceNumber ?? this.sequenceNumber,
      timestamp: timestamp ?? this.timestamp,
      normalizedEnergy: normalizedEnergy ?? this.normalizedEnergy,
      dbfs: dbfs ?? this.dbfs,
      peak: peak ?? this.peak,
      isLast: isLast ?? this.isLast,
    );
  }

  @override
  String toString() =>
      'AudioChunk(seq: $sequenceNumber, size: ${bytes.length}B, '
      'ts: ${timestamp.inMilliseconds}ms, peak: $peak, energy: ${normalizedEnergy.toStringAsFixed(2)}, isLast: $isLast)';
}
