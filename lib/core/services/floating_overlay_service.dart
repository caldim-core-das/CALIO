import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Dart service for controlling and synchronizing with the Android native
/// Floating Voice Orb Overlay (TYPE_APPLICATION_OVERLAY).
class FloatingOverlayService {
  static const String channelName = 'com.siribot.online_siribot/overlay';
  final MethodChannel _channel;

  VoidCallback? _onOrbTap;
  VoidCallback? _onCancel;
  bool _isOverlayShowing = false;

  FloatingOverlayService({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  bool get isOverlayShowing => _isOverlayShowing;

  /// Initializes callbacks from native overlay touch events.
  void init({VoidCallback? onOrbTap, VoidCallback? onCancel}) {
    _onOrbTap = onOrbTap;
    _onCancel = onCancel;

    _channel.setMethodCallHandler((MethodCall call) async {
      switch (call.method) {
        case 'onOverlayTap':
          debugPrint('[FloatingOverlayService] onOverlayTap received from native overlay');
          _onOrbTap?.call();
          break;
        case 'onOverlayCancel':
          debugPrint('[FloatingOverlayService] onOverlayCancel received from native overlay');
          _isOverlayShowing = false;
          _onCancel?.call();
          break;
        default:
          break;
      }
    });
  }

  /// Displays the native floating voice orb overlay.
  Future<bool> showOverlay() async {
    _isOverlayShowing = true;
    try {
      final bool? result = await _channel.invokeMethod<bool>('showOverlay');
      _isOverlayShowing = result ?? false;
      return _isOverlayShowing;
    } catch (e) {
      debugPrint('[FloatingOverlayService] Error showing overlay: $e');
      _isOverlayShowing = false;
      return false;
    }
  }

  /// Updates live transcription, audio energy, or status text in the floating overlay.
  Future<void> updateOverlay({
    String? transcript,
    bool isFinal = false,
    double energy = 0.0,
    String? status,
  }) async {
    if (!_isOverlayShowing) return;
    try {
      await _channel.invokeMethod<bool>('updateOverlay', <String, dynamic>{
        'transcript': transcript,
        'isFinal': isFinal,
        'energy': energy,
        'status': status,
      });
    } catch (e) {
      debugPrint('[FloatingOverlayService] Error updating overlay: $e');
    }
  }

  /// Hides the floating overlay window.
  Future<void> hideOverlay() async {
    _isOverlayShowing = false;
    try {
      await _channel.invokeMethod<bool>('hideOverlay');
    } catch (e) {
      debugPrint('[FloatingOverlayService] Error hiding overlay: $e');
    } finally {
      _isOverlayShowing = false;
    }
  }
}
