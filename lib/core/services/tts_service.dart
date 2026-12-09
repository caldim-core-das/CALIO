import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Abstract service interface for Text-To-Speech (TTS) audio output.
abstract class TtsService {
  Future<void> speak(String text);
  Future<void> stop();
  bool get isSpeaking;
  Stream<bool> get isSpeakingStream;
  void dispose();
}

/// Production implementation of [TtsService] communicating with Android native TextToSpeech engine.
class MethodChannelTtsService implements TtsService {
  static const MethodChannel _defaultChannel =
      MethodChannel('com.siribot.online_siribot/tts');

  static MethodChannelTtsService? _sharedInstance;

  factory MethodChannelTtsService({MethodChannel? channel}) {
    if (channel != null) {
      return MethodChannelTtsService._internal(channel);
    }
    return _sharedInstance ??= MethodChannelTtsService._internal(_defaultChannel);
  }

  final MethodChannel _channel;
  final StreamController<bool> _speakingController =
      StreamController<bool>.broadcast();
  bool _isSpeaking = false;
  bool _isDisposed = false;
  String? _lastSpokenText;
  Timer? _safetyTimer;

  MethodChannelTtsService._internal(this._channel) {
    _channel.setMethodCallHandler(_handleNativeMethodCall);
  }

  void _emitSpeaking(bool speaking) {
    if (!_isDisposed && !_speakingController.isClosed) {
      _speakingController.add(speaking);
    }
  }

  Future<dynamic> _handleNativeMethodCall(MethodCall call) async {
    if (_isDisposed) return;
    switch (call.method) {
      case 'onTtsStart':
        debugPrint('[TtsService] Native onTtsStart received: ${call.arguments}');
        _isSpeaking = true;
        _emitSpeaking(true);
        break;
      case 'onTtsDone':
        debugPrint('[TtsService] Native onTtsDone received: ${call.arguments}');
        final dynamic args = call.arguments;
        final bool isStopped = args is Map && (args['stopped'] == true || args['interrupted'] == true);
        if (isStopped) {
          debugPrint('[TtsService] Speech stopped/interrupted natively. Resetting speaking flag without emitting done transition.');
          _isSpeaking = false;
          _lastSpokenText = null;
          _safetyTimer?.cancel();
          _safetyTimer = null;
          return;
        }
        _completeSpeaking();
        break;
      case 'onTtsError':
        debugPrint('[TtsService ERROR] Native onTtsError received: ${call.arguments}');
        _completeSpeaking();
        break;
      default:
        break;
    }
  }

  void _completeSpeaking() {
    _safetyTimer?.cancel();
    _safetyTimer = null;
    if (_isSpeaking) {
      _isSpeaking = false;
      _lastSpokenText = null;
      _emitSpeaking(false);
    }
  }

  @override
  bool get isSpeaking => _isSpeaking;

  @override
  Stream<bool> get isSpeakingStream => _speakingController.stream;

  @override
  Future<void> speak(String text) async {
    if (_isDisposed) return;
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return;

    // Deduplicate identical active consecutive speech to avoid speaking repetitions
    if (_isSpeaking && _lastSpokenText == trimmed) return;

    _lastSpokenText = trimmed;
    _isSpeaking = true;
    _emitSpeaking(true);

    _safetyTimer?.cancel();
    // Extreme safety timeout (120s) ONLY as a safeguard in case the OS unexpectedly
    // kills the TTS engine without firing callbacks. Never an estimated speech timer or short arbitrary duration.
    _safetyTimer = Timer(const Duration(seconds: 120), () {
      if (_isSpeaking && _lastSpokenText == trimmed) {
        debugPrint('[TtsService] Extreme safety timeout reached (120s); completing speaking state.');
        _completeSpeaking();
      }
    });

    try {
      await _channel.invokeMethod('speak', <String, dynamic>{'text': trimmed}).timeout(const Duration(milliseconds: 1500));
    } on MissingPluginException {
      // Test environment or desktop fallback
      debugPrint('[TtsService] Mock speak: "$trimmed"');
      _completeSpeaking();
    } catch (e) {
      debugPrint('[TtsService ERROR] speak failed: $e');
      _completeSpeaking();
    }
  }

  @override
  Future<void> stop() async {
    _completeSpeaking();
    try {
      await _channel.invokeMethod('stopTts').timeout(const Duration(milliseconds: 500));
    } catch (_) {}
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _isSpeaking = false;
    _lastSpokenText = null;
    _safetyTimer?.cancel();
    _safetyTimer = null;
    _channel.setMethodCallHandler(null);
    if (identical(_sharedInstance, this)) {
      _sharedInstance = null;
    }
    if (!_speakingController.isClosed) {
      _speakingController.close();
    }
  }
}
