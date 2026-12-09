import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart';

import '../models/audio_chunk.dart';
import '../models/audio_config.dart';

/// Processes raw incoming byte streams from the microphone into uniform,
/// sequenced [AudioChunk] frames suitable for Cloud ASR streaming.
class AudioStreamProcessor {
  final AudioConfig config;

  final StreamController<AudioChunk> _chunkController =
      StreamController<AudioChunk>.broadcast();

  StreamSubscription<Uint8List>? _inputSubscription;
  final BytesBuilder _buffer = BytesBuilder(copy: true);

  int _sequenceNumber = 0;
  DateTime? _recordingStartTime;
  bool _isProcessing = false;

  AudioStreamProcessor({this.config = const AudioConfig()});

  /// The output stream of framed, sequenced chunks ready for Cloud ASR.
  Stream<AudioChunk> get chunkStream => _chunkController.stream;

  /// Whether processor is currently actively transforming an audio stream.
  bool get isProcessing => _isProcessing;

  /// Current sequence number.
  int get sequenceNumber => _sequenceNumber;

  /// Connects an incoming raw microphone stream and begins chunk framing.
  void start(Stream<Uint8List> rawAudioStream) {
    stop();

    _isProcessing = true;
    _sequenceNumber = 0;
    _recordingStartTime = DateTime.now();
    _buffer.clear();

    debugPrint('[AudioStreamProcessor] Started audio stream processor (target frame: ${config.chunkSizeBytes} bytes / ${config.chunkDurationMs}ms)');

    _inputSubscription = rawAudioStream.listen(
      _processRawBytes,
      onError: (dynamic error, StackTrace stack) {
        debugPrint('[AudioStreamProcessor ERROR] Input stream error: $error\n$stack');
        if (!_chunkController.isClosed) {
          _chunkController.addError(error);
        }
      },
      onDone: () {
        debugPrint('[AudioStreamProcessor] Input stream completed; flushing final frame');
        flush(isFinal: true);
      },
      cancelOnError: false,
    );
  }

  void _processRawBytes(Uint8List incomingBytes) {
    try {
      if (!_isProcessing || incomingBytes.isEmpty) return;

      _buffer.add(incomingBytes);
      final int targetChunkSize = config.chunkSizeBytes;

      // Emit all full frames accumulated in buffer
      while (_buffer.length >= targetChunkSize) {
        final Uint8List allBuffered = _buffer.takeBytes();
        final Uint8List frame =
            Uint8List.fromList(allBuffered.sublist(0, targetChunkSize));
        final Uint8List remainder = allBuffered.sublist(targetChunkSize);

        _buffer.add(remainder);
        _emitChunk(frame, isLast: false);
      }
    } catch (e, stack) {
      debugPrint('[AudioStreamProcessor ERROR] Error during _processRawBytes: $e\n$stack');
    }
  }

  void _emitChunk(Uint8List frameBytes, {required bool isLast}) {
    final Duration timestamp = _recordingStartTime != null
        ? DateTime.now().difference(_recordingStartTime!)
        : Duration.zero;

    final double rms = computeRms(frameBytes);
    final double dbfs = computeDbfs(rms);
    final int peak = computePeak(frameBytes);
    final double normalizedEnergy = computeNormalizedEnergy(rms);

    final AudioChunk chunk = AudioChunk(
      bytes: frameBytes,
      sequenceNumber: _sequenceNumber++,
      timestamp: timestamp,
      normalizedEnergy: normalizedEnergy,
      dbfs: dbfs,
      peak: peak,
      isLast: isLast,
    );

    // Diagnostic logging without logging raw audio or personal speech
    if (chunk.sequenceNumber <= 5 ||
        chunk.sequenceNumber % 10 == 0 ||
        peak > 1500 ||
        isLast) {
      debugPrint(
        '[AudioStreamProcessor] Frame #${chunk.sequenceNumber}: '
        'size=${frameBytes.length}B, Peak=$peak, '
        'RMS=${rms.toStringAsFixed(1)}, dBFS=${dbfs.toStringAsFixed(1)} dB, '
        'Energy=${normalizedEnergy.toStringAsFixed(3)}, isLast=$isLast',
      );
    }

    if (!_chunkController.isClosed) {
      _chunkController.add(chunk);
    }
  }

  /// Flushes remaining bytes in buffer when recording stops.
  void flush({bool isFinal = false}) {
    if (_buffer.isNotEmpty) {
      final Uint8List remainingBytes = _buffer.takeBytes();
      if (remainingBytes.isNotEmpty) {
        _emitChunk(Uint8List.fromList(remainingBytes), isLast: isFinal);
      }
    } else if (isFinal && _isProcessing) {
      // Emit an empty final chunk if buffer was empty
      _emitChunk(Uint8List(0), isLast: true);
    }
    _isProcessing = false;
  }

  /// Cancels processing immediately and discards any buffered data.
  void cancel() {
    _inputSubscription?.cancel();
    _inputSubscription = null;
    _buffer.clear();
    _isProcessing = false;
    _sequenceNumber = 0;
    _recordingStartTime = null;
    debugPrint('[AudioStreamProcessor] Processor cancelled and buffer cleared');
  }

  /// Gracefully stops processing and flushes final frame.
  void stop() {
    _inputSubscription?.cancel();
    _inputSubscription = null;
    flush(isFinal: true);
    _recordingStartTime = null;
    debugPrint('[AudioStreamProcessor] Processor stopped');
  }

  /// Disposes stream controller and frees resources.
  Future<void> dispose() async {
    cancel();
    if (!_chunkController.isClosed) {
      await _chunkController.close();
    }
  }

  // ---------------------------------------------------------------------------
  // Static Audio Measurement Helpers
  // ---------------------------------------------------------------------------

  /// Computes Root Mean Square (RMS) of 16-bit linear PCM audio samples.
  /// Uses [ByteData.sublistView] to be 100% robust against any byte offset alignment.
  static double computeRms(Uint8List pcmBytes) {
    if (pcmBytes.length < 2) return 0.0;

    final ByteData bd = ByteData.sublistView(pcmBytes);
    final int sampleCount = pcmBytes.length ~/ 2;
    if (sampleCount == 0) return 0.0;

    double sumSquares = 0.0;
    for (int i = 0; i < sampleCount; i++) {
      final double sample = bd.getInt16(i * 2, Endian.little).toDouble();
      sumSquares += sample * sample;
    }

    return math.sqrt(sumSquares / sampleCount);
  }

  /// Computes peak absolute amplitude in 16-bit linear PCM (0 to 32767).
  static int computePeak(Uint8List pcmBytes) {
    if (pcmBytes.length < 2) return 0;

    final ByteData bd = ByteData.sublistView(pcmBytes);
    final int sampleCount = pcmBytes.length ~/ 2;
    int maxPeak = 0;
    for (int i = 0; i < sampleCount; i++) {
      final int absSample = bd.getInt16(i * 2, Endian.little).abs();
      if (absSample > maxPeak) {
        maxPeak = absSample;
      }
    }
    return maxPeak;
  }

  /// Computes decibels relative to Full Scale (dBFS) for 16-bit PCM.
  /// Full scale for 16-bit signed is 32767.0.
  static double computeDbfs(double rms) {
    if (rms <= 0.0001) return -96.0; // Floor threshold
    const double maxPcm16 = 32767.0;
    final double db = 20.0 * math.log(rms / maxPcm16) / math.ln10;
    return db.clamp(-96.0, 0.0);
  }

  /// Normalizes RMS to a [0.0, 1.0] range for responsive UI indicators.
  static double computeNormalizedEnergy(double rms) {
    if (rms <= 0.0) return 0.0;
    // Ambient noise baseline around 40, normal voice around 500-4000
    const double minRms = 40.0;
    const double maxRms = 6000.0;

    if (rms <= minRms) return 0.0;
    final double normalized = (rms - minRms) / (maxRms - minRms);
    return normalized.clamp(0.0, 1.0);
  }
}
