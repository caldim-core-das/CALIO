import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Interface for reading the active Android screen and performing tap/scroll
/// actions via [SiriBotAccessibilityService].
abstract class ScreenAccessibilityService {
  Future<bool> isAccessibilityEnabled();
  Future<Map<String, dynamic>> openAccessibilitySettings();
  Future<Map<String, dynamic>> readScreen();
  Future<Map<String, dynamic>> tapScreenItem({
    int? index,
    String? query,
    int? x,
    int? y,
  });
  Future<Map<String, dynamic>> scrollScreen({String direction = 'down'});
}

class MethodChannelScreenAccessibilityService implements ScreenAccessibilityService {
  static const MethodChannel _channel =
      MethodChannel('com.siribot.online_siribot/background_service');

  @override
  Future<bool> isAccessibilityEnabled() async {
    return (await checkAccessibilityEnabled()) ?? false;
  }

  /// Returns `true`/`false` on Android, or `null` if the platform channel is
  /// unavailable (e.g., in headless unit/widget tests).
  Future<bool?> checkAccessibilityEnabled() async {
    try {
      final dynamic res = await _channel.invokeMethod('isAccessibilityEnabled');
      return res is bool ? res : null;
    } on MissingPluginException {
      return null;
    } catch (e) {
      debugPrint('[ScreenAccessibility] isAccessibilityEnabled error: $e');
      return null;
    }
  }

  /// Returns `true` once if Screen Assistant was automatically paused because
  /// the user opened a payment or banking app.
  Future<bool> consumePausedForPaymentFlag() async {
    try {
      final dynamic res =
          await _channel.invokeMethod('consumeAccessibilityPausedForPayment');
      return res == true;
    } on MissingPluginException {
      return false;
    } catch (e) {
      debugPrint('[ScreenAccessibility] consumePausedForPaymentFlag error: $e');
      return false;
    }
  }

  @override
  Future<Map<String, dynamic>> openAccessibilitySettings() async {
    try {
      final dynamic res = await _channel.invokeMethod('openAccessibilitySettings');
      return res is Map
          ? Map<String, dynamic>.from(res)
          : <String, dynamic>{'success': true};
    } catch (e) {
      return <String, dynamic>{'success': false, 'error': e.toString()};
    }
  }

  @override
  Future<Map<String, dynamic>> readScreen() async {
    try {
      final dynamic res = await _channel.invokeMethod('readScreen');
      return res is Map
          ? Map<String, dynamic>.from(res)
          : <String, dynamic>{'success': false, 'error': 'Invalid response'};
    } catch (e) {
      return <String, dynamic>{'success': false, 'error': e.toString()};
    }
  }

  @override
  Future<Map<String, dynamic>> tapScreenItem({
    int? index,
    String? query,
    int? x,
    int? y,
  }) async {
    try {
      final dynamic res = await _channel.invokeMethod('tapScreenItem', <String, dynamic>{
        if (index != null) 'index': index,
        if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
        if (x != null) 'x': x,
        if (y != null) 'y': y,
      });
      return res is Map
          ? Map<String, dynamic>.from(res)
          : <String, dynamic>{'success': false, 'error': 'Invalid response'};
    } catch (e) {
      return <String, dynamic>{'success': false, 'error': e.toString()};
    }
  }

  @override
  Future<Map<String, dynamic>> scrollScreen({String direction = 'down'}) async {
    try {
      final dynamic res = await _channel.invokeMethod('scrollScreen', <String, dynamic>{
        'direction': direction,
      });
      return res is Map
          ? Map<String, dynamic>.from(res)
          : <String, dynamic>{'success': false, 'error': 'Invalid response'};
    } catch (e) {
      return <String, dynamic>{'success': false, 'error': e.toString()};
    }
  }
}
