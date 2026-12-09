import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Manages the state, permissions, and lifecycle of the Android Background Service
/// for continuous SiriBot wake-word monitoring.
class BackgroundServiceController extends ChangeNotifier {
  static const String channelName = 'com.siribot.online_siribot/background_service';
  final MethodChannel _channel;

  bool _isEnabled = false;
  bool _isRunning = false;
  bool _hasNotificationPermission = true;
  bool _hasOverlayPermission = true;
  String? _errorMessage;
  bool _isInitialized = false;

  BackgroundServiceController({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  bool get isEnabled => _isEnabled;
  bool get isRunning => _isRunning;
  bool get hasNotificationPermission => _hasNotificationPermission;
  bool get hasOverlayPermission => _hasOverlayPermission;
  String? get errorMessage => _errorMessage;
  bool get isInitialized => _isInitialized;

  /// Initializes controller: queries saved preference and current service status.
  Future<void> initialize() async {
    if (_isInitialized) return;
    try {
      final bool? saved = await _channel.invokeMethod<bool>('getSavedPreference', {
        'key': 'background_listening_enabled',
      });
      _isEnabled = saved ?? false;

      final bool? running = await _channel.invokeMethod<bool>('isServiceRunning');
      _isRunning = running ?? false;

      await checkPermissions();

      if (_isEnabled && !_isRunning) {
        debugPrint('[BackgroundServiceController] Background listening was previously enabled; restoring service...');
        final bool? started = await _channel.invokeMethod<bool>('startBackgroundService');
        _isRunning = started ?? true;
      }

      _isInitialized = true;
      notifyListeners();
    } catch (e) {
      debugPrint('[BackgroundServiceController] Error initializing: $e');
    }
  }

  /// Checks notification and overlay permissions on Android.
  Future<void> checkPermissions() async {
    try {
      final bool? notif = await _channel.invokeMethod<bool>('checkNotificationPermission');
      _hasNotificationPermission = notif ?? true;

      final bool? overlay = await _channel.invokeMethod<bool>('checkOverlayPermission');
      _hasOverlayPermission = overlay ?? true;

      notifyListeners();
    } catch (e) {
      debugPrint('[BackgroundServiceController] Error checking permissions: $e');
    }
  }

  /// Toggles Background Listening ON or OFF.
  Future<bool> toggleBackgroundListening(bool enable) async {
    _errorMessage = null;

    if (enable) {
      // 1. Check & request notification permission if needed
      await checkPermissions();
      if (!_hasNotificationPermission) {
        final String? result = await _channel.invokeMethod<String>('requestNotificationPermission');
        if (result != 'granted') {
          _errorMessage = 'Notification permission required for background service.';
          _isEnabled = false;
          notifyListeners();
          return false;
        }
        _hasNotificationPermission = true;
      }

      // 2. Check & request overlay permission if needed
      if (!_hasOverlayPermission) {
        await requestOverlayPermission();
        await checkPermissions();
        if (!_hasOverlayPermission) {
          _errorMessage =
              'Overlay ("Display over other apps") permission required to show floating orb.';
          _isEnabled = false;
          notifyListeners();
          return false;
        }
      }

      // 3. Start Android foreground service
      try {
        final bool? started = await _channel.invokeMethod<bool>('startBackgroundService');
        if (started == true) {
          _isEnabled = true;
          _isRunning = true;
          _errorMessage = null;
          await _channel.invokeMethod<bool>('setSavedPreference', {
            'key': 'background_listening_enabled',
            'value': true,
          });
          notifyListeners();
          return true;
        } else {
          _errorMessage = 'Could not start background service.';
          _isEnabled = false;
          _isRunning = false;
          notifyListeners();
          return false;
        }
      } on PlatformException catch (e) {
        _errorMessage = 'Failed to start background service: ${e.message}';
        _isEnabled = false;
        _isRunning = false;
        notifyListeners();
        return false;
      }
    } else {
      // Disable background service
      try {
        await _channel.invokeMethod<bool>('stopBackgroundService');
        _isEnabled = false;
        _isRunning = false;
        _errorMessage = null;
        await _channel.invokeMethod<bool>('setSavedPreference', {
          'key': 'background_listening_enabled',
          'value': false,
        });
        notifyListeners();
        return true;
      } on PlatformException catch (e) {
        _errorMessage = 'Failed to stop background service: ${e.message}';
        notifyListeners();
        return false;
      }
    }
  }

  /// Opens system overlay permission settings screen.
  Future<void> requestOverlayPermission() async {
    try {
      await _channel.invokeMethod<bool>('requestOverlayPermission');
    } catch (e) {
      debugPrint('[BackgroundServiceController] Error requesting overlay permission: $e');
    }
  }

  /// Opens application details settings screen.
  Future<void> openAppSettings() async {
    try {
      await _channel.invokeMethod<bool>('openAppSettings');
    } catch (e) {
      debugPrint('[BackgroundServiceController] Error opening app settings: $e');
    }
  }
}
