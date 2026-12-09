import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../../core/constants/audio_constants.dart';
import '../../../../core/errors/failures.dart';
import '../models/audio_config.dart';

/// Current lifecycle status of audio capture.
enum AudioCaptureStatus {
  idle,
  starting,
  recording,
  stopping,
  disposed,
  error;

  bool get isRecording => this == AudioCaptureStatus.recording;
  bool get isIdle => this == AudioCaptureStatus.idle;
}

/// Abstract contract for microphone audio capture.
abstract class AudioCaptureService {
  AudioCaptureStatus get status;
  Stream<AudioCaptureStatus> get statusStream;
  Stream<Uint8List> get audioStream;

  Future<bool> hasPermission();
  Future<bool> requestPermission();

  Future<void> start({AudioConfig config = const AudioConfig()});
  Future<void> stop({bool force = false});
  Future<void> cancel({bool force = false});
  Future<void> dispose();
}

/// Real Android platform audio capture service using Flutter MethodChannel and EventChannel.
class PlatformAudioCaptureService implements AudioCaptureService {
  static PlatformAudioCaptureService? _instance;

  /// Singleton instance for shared audio capture across the application.
  static PlatformAudioCaptureService get instance =>
      _instance ??= PlatformAudioCaptureService._internal();

  /// Testing helper to reset the singleton instance.
  @visibleForTesting
  static void resetForTesting() {
    _instance = null;
  }

  factory PlatformAudioCaptureService({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) {
    if (methodChannel == null && eventChannel == null) {
      return instance;
    }
    return PlatformAudioCaptureService._internal(
      methodChannel: methodChannel,
      eventChannel: eventChannel,
    );
  }

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;

  final StreamController<AudioCaptureStatus> _statusController =
      StreamController<AudioCaptureStatus>.broadcast();
  final StreamController<Uint8List> _audioStreamController =
      StreamController<Uint8List>.broadcast();

  StreamSubscription<dynamic>? _platformStreamSub;
  AudioCaptureStatus _status = AudioCaptureStatus.idle;
  int _receivedChunkCount = 0;
  int _clientRefCount = 0;
  bool _isDisposed = false;

  PlatformAudioCaptureService._internal({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  })  : _methodChannel = methodChannel ??
            const MethodChannel(AudioConstants.audioMethodChannel),
        _eventChannel = eventChannel ??
            const EventChannel(AudioConstants.audioStreamEventChannel);

  @override
  AudioCaptureStatus get status => _status;

  @override
  Stream<AudioCaptureStatus> get statusStream => _statusController.stream;

  @override
  Stream<Uint8List> get audioStream => _audioStreamController.stream;

  void _setStatus(AudioCaptureStatus newStatus) {
    if (_status != newStatus && !_isDisposed && !_statusController.isClosed) {
      _status = newStatus;
      _statusController.add(newStatus);
      debugPrint('[AudioCaptureService] Status changed: $newStatus');
    }
  }

  @override
  Future<bool> hasPermission() async {
    try {
      final bool? result =
          await _methodChannel.invokeMethod<bool>('checkPermission');
      debugPrint('[AudioCaptureService] checkPermission returned: $result');
      return result ?? false;
    } on PlatformException catch (e) {
      debugPrint('[AudioCaptureService ERROR] hasPermission PlatformException: $e');
      return false;
    }
  }

  @override
  Future<bool> requestPermission() async {
    try {
      final String? result =
          await _methodChannel.invokeMethod<String>('requestPermission');
      debugPrint('[AudioCaptureService] requestPermission returned: $result');
      return result == 'granted';
    } on PlatformException catch (e) {
      debugPrint('[AudioCaptureService ERROR] requestPermission PlatformException: $e');
      return false;
    }
  }

  @override
  Future<void> start({AudioConfig config = const AudioConfig()}) async {
    if (_isDisposed) {
      throw const AudioCaptureFailure('Cannot start disposed AudioCaptureService');
    }
    if (_status == AudioCaptureStatus.recording ||
        _status == AudioCaptureStatus.starting) {
      _clientRefCount++;
      debugPrint('[AudioCaptureService] Already starting or recording (clients: $_clientRefCount); sharing active stream');
      return;
    }

    _setStatus(AudioCaptureStatus.starting);
    _receivedChunkCount = 0;

    debugPrint('[AudioCaptureService] start() requested: sampleRate=${config.sampleRate}Hz, channels=${config.channels}, chunkSize=${config.chunkSizeBytes}B');

    try {
      final bool permitted = await hasPermission();
      if (!permitted) {
        final bool granted = await requestPermission();
        if (!granted) {
          _setStatus(AudioCaptureStatus.error);
          throw const PermissionFailure('Microphone permission was denied.');
        }
      }

      // Subscribe to native PCM byte stream
      await _platformStreamSub?.cancel();
      _platformStreamSub = _eventChannel
          .receiveBroadcastStream()
          .listen(
            (dynamic event) {
              if (_isDisposed || _audioStreamController.isClosed) return;
              _receivedChunkCount++;
              if (event is Uint8List) {
                if (_receivedChunkCount <= 5 || _receivedChunkCount % 10 == 0) {
                  debugPrint(
                    '[AudioCaptureService] EventChannel event #$_receivedChunkCount: '
                    '${event.length} bytes (buffer offset: ${event.offsetInBytes})',
                  );
                }
                _audioStreamController.add(event);
              } else if (event is List<int>) {
                final Uint8List bytes = Uint8List.fromList(event);
                if (_receivedChunkCount <= 5 || _receivedChunkCount % 10 == 0) {
                  debugPrint(
                    '[AudioCaptureService] EventChannel List<int> event #$_receivedChunkCount: '
                    '${bytes.length} bytes',
                  );
                }
                _audioStreamController.add(bytes);
              } else {
                debugPrint('[AudioCaptureService WARNING] Unexpected event type: ${event.runtimeType}');
              }
            },
            onError: (dynamic error, StackTrace stack) {
              if (_isDisposed || _audioStreamController.isClosed) return;
              debugPrint('[AudioCaptureService ERROR] Native audio stream error: $error\n$stack');
              _setStatus(AudioCaptureStatus.error);
              _audioStreamController.addError(
                AudioCaptureFailure('Native audio stream error: $error', error),
              );
            },
            onDone: () {
              debugPrint('[AudioCaptureService] Native audio stream completed');
              if (_status == AudioCaptureStatus.recording) {
                _setStatus(AudioCaptureStatus.idle);
              }
            },
            cancelOnError: false,
          );

      debugPrint('[AudioCaptureService] Subscribed to EventChannel. Invoking startStream on native side...');

      // Tell native side to start AudioRecord
      await _methodChannel.invokeMethod<void>('startStream', <String, dynamic>{
        'sampleRate': config.sampleRate,
        'channels': config.channels,
        'bitDepth': config.bitDepth,
        'chunkSizeBytes': config.chunkSizeBytes,
        'audioSource': config.audioSource,
      });

      _clientRefCount = 1;
      _setStatus(AudioCaptureStatus.recording);
      debugPrint('[AudioCaptureService] Native startStream completed successfully. Recording active.');
    } on PlatformException catch (e, stack) {
      await _platformStreamSub?.cancel();
      _platformStreamSub = null;
      _setStatus(AudioCaptureStatus.error);
      debugPrint('[AudioCaptureService ERROR] Failed to start native audio capture: ${e.message}\n$stack');
      throw AudioCaptureFailure('Failed to start native audio capture: ${e.message}', e);
    } catch (e, stack) {
      await _platformStreamSub?.cancel();
      _platformStreamSub = null;
      _setStatus(AudioCaptureStatus.error);
      debugPrint('[AudioCaptureService ERROR] Unexpected error starting audio capture: $e\n$stack');
      if (e is Failure) rethrow;
      throw AudioCaptureFailure('Unexpected error starting audio capture', e);
    }
  }

  @override
  Future<void> stop({bool force = false}) async {
    if (_isDisposed) return;
    if (!force) {
      _clientRefCount = math.max(0, _clientRefCount - 1);
      if (_clientRefCount > 0) {
        debugPrint('[AudioCaptureService] stop() called but $_clientRefCount active clients remain; keeping stream active');
        return;
      }
    } else {
      _clientRefCount = 0;
    }

    if (_status != AudioCaptureStatus.recording &&
        _status != AudioCaptureStatus.starting) {
      return;
    }

    _setStatus(AudioCaptureStatus.stopping);
    debugPrint('[AudioCaptureService] stop() called (received $_receivedChunkCount chunks total)');

    try {
      await _methodChannel.invokeMethod<void>('stopStream');
      debugPrint('[AudioCaptureService] Native stopStream completed');
    } on PlatformException catch (e) {
      debugPrint('[AudioCaptureService ERROR] stopStream PlatformException: $e');
    } finally {
      await _platformStreamSub?.cancel();
      _platformStreamSub = null;
      _setStatus(AudioCaptureStatus.idle);
    }
  }

  @override
  Future<void> cancel({bool force = false}) async {
    if (_isDisposed) return;
    if (!force) {
      _clientRefCount = math.max(0, _clientRefCount - 1);
      if (_clientRefCount > 0) {
        debugPrint('[AudioCaptureService] cancel() called but $_clientRefCount active clients remain; keeping stream active');
        return;
      }
    } else {
      _clientRefCount = 0;
    }

    if (_status == AudioCaptureStatus.idle) return;

    _setStatus(AudioCaptureStatus.stopping);
    debugPrint('[AudioCaptureService] cancel() called (received $_receivedChunkCount chunks total)');

    try {
      await _methodChannel.invokeMethod<void>('cancelStream');
      debugPrint('[AudioCaptureService] Native cancelStream completed');
    } on PlatformException catch (e) {
      debugPrint('[AudioCaptureService ERROR] cancelStream PlatformException: $e');
    } finally {
      await _platformStreamSub?.cancel();
      _platformStreamSub = null;
      _setStatus(AudioCaptureStatus.idle);
    }
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    debugPrint('[AudioCaptureService] dispose() called');

    try {
      if (_status == AudioCaptureStatus.recording ||
          _status == AudioCaptureStatus.starting) {
        await cancel(force: true);
      }
    } catch (_) {}

    _isDisposed = true;
    _clientRefCount = 0;
    _status = AudioCaptureStatus.disposed;
    if (identical(_instance, this)) {
      _instance = null;
    }

    await _platformStreamSub?.cancel();
    _platformStreamSub = null;

    if (!_statusController.isClosed) {
      _statusController.add(AudioCaptureStatus.disposed);
      await _statusController.close();
    }
    if (!_audioStreamController.isClosed) {
      await _audioStreamController.close();
    }
  }
}
