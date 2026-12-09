import 'package:flutter/services.dart';

/// Abstract storage contract for persistent productivity data (reminders, tasks, notes, user memory).
abstract class PersistentProductivityStorage {
  Future<String?> readString(String key);
  Future<void> writeString(String key, String? value);
}

/// In-memory implementation of [PersistentProductivityStorage] for deterministic testing.
class InMemoryProductivityStorage implements PersistentProductivityStorage {
  final Map<String, String> _store = <String, String>{};

  @override
  Future<String?> readString(String key) async {
    return _store[key];
  }

  @override
  Future<void> writeString(String key, String? value) async {
    if (value == null) {
      _store.remove(key);
    } else {
      _store[key] = value;
    }
  }

  void clear() {
    _store.clear();
  }
}

/// Production implementation of [PersistentProductivityStorage] using native Android SharedPreferences via MethodChannel.
class PlatformPreferenceProductivityStorage implements PersistentProductivityStorage {
  static const MethodChannel _channel =
      MethodChannel('com.siribot.online_siribot/background_service');

  @override
  Future<String?> readString(String key) async {
    try {
      final String? result = await _channel.invokeMethod<String>(
        'getSavedStringPreference',
        <String, dynamic>{'key': key},
      );
      return result;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      throw StateError('Failed to read preference "$key": ${e.message}');
    }
  }

  @override
  Future<void> writeString(String key, String? value) async {
    try {
      await _channel.invokeMethod<bool>(
        'setSavedStringPreference',
        <String, dynamic>{'key': key, 'value': value},
      );
    } on MissingPluginException {
      // Test environment fallback
    } on PlatformException catch (e) {
      throw StateError('Failed to write preference "$key": ${e.message}');
    }
  }
}
