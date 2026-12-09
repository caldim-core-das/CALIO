import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Contract for streaming 24 kHz 16-bit mono PCM audio output (Gemini Live).
abstract class LiveAudioPlayerService {
  Future<bool> start();
  Future<void> writePcm(Uint8List pcmBytes);
  Future<void> stopAndFlush();
  Future<void> dispose();
}

/// Android MethodChannel implementation backed by [NativeAudioTrackPlayer].
class MethodChannelLiveAudioPlayerService implements LiveAudioPlayerService {
  static const MethodChannel _defaultChannel =
      MethodChannel('com.siribot.online_siribot/live_audio');

  final MethodChannel _channel;
  final StreamController<String> _errorController = StreamController<String>.broadcast();
  bool _isDisposed = false;
  bool _isStarted = false;

  MethodChannelLiveAudioPlayerService({MethodChannel? channel})
      : _channel = channel ?? _defaultChannel {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  Stream<String> get errors => _errorController.stream;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onPlaybackError') {
      final String msg = (call.arguments is Map)
          ? ((call.arguments as Map)['message']?.toString() ?? 'Unknown audio playback error')
          : 'Unknown audio playback error';
      debugPrint('[LiveAudioPlayerService] Native error: $msg');
      _isStarted = false;
      if (!_errorController.isClosed) {
        _errorController.add(msg);
      }
    }
    return null;
  }

  @override
  Future<bool> start() async {
    if (_isDisposed) return false;
    try {
      final bool? ok = await _channel.invokeMethod<bool>('startLivePlayback');
      _isStarted = ok ?? false;
      return _isStarted;
    } on MissingPluginException {
      _isStarted = true;
      return true;
    } catch (e) {
      debugPrint('[LiveAudioPlayerService] start error: $e');
      if (!_errorController.isClosed) {
        _errorController.add('Audio playback start failed: $e');
      }
      _isStarted = false;
      return false;
    }
  }

  @override
  Future<void> writePcm(Uint8List pcmBytes) async {
    if (_isDisposed || pcmBytes.isEmpty) return;
    if (!_isStarted) {
      final bool started = await start();
      if (!started) return;
    }
    try {
      final bool? accepted = await _channel.invokeMethod<bool>('writeLivePcm', <String, dynamic>{
        'pcm': pcmBytes,
      });
      if (accepted == false) {
        _isStarted = false;
      }
    } on MissingPluginException {
      // Test environment fallback
    } catch (e) {
      debugPrint('[LiveAudioPlayerService] writePcm error: $e');
      if (!_errorController.isClosed) {
        _errorController.add('Audio playback write failed: $e');
      }
    }
  }

  @override
  Future<void> stopAndFlush() async {
    if (_isDisposed) return;
    _isStarted = false;
    try {
      await _channel.invokeMethod<bool>('stopLivePlayback');
    } on MissingPluginException {
      // Test environment fallback
    } catch (e) {
      debugPrint('[LiveAudioPlayerService] stopAndFlush error: $e');
      if (!_errorController.isClosed) {
        _errorController.add('Audio playback stopAndFlush failed: $e');
      }
    }
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _isStarted = false;
    _channel.setMethodCallHandler(null);
    try {
      await _channel.invokeMethod<bool>('releaseLivePlayback');
    } on MissingPluginException {
      // Test environment fallback
    } catch (_) {}
    if (!_errorController.isClosed) {
      await _errorController.close();
    }
  }
}
