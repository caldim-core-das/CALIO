import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../domain/models/wake_phrase_config.dart';

/// Contract for persisting and retrieving the user's selected wake phrase.
abstract class WakePhraseStorage {
  static final WakePhraseStorage instance = PreferencesWakePhraseStorage();

  WakePhraseConfig get activeConfig;
  Future<WakePhraseConfig> loadConfig({bool reload = false});
  Future<void> saveConfig(WakePhraseConfig config);
  Future<void> resetToDefault();
}

/// SharedPreferences implementation of WakePhraseStorage using background_service channel.
class PreferencesWakePhraseStorage implements WakePhraseStorage {
  static const String channelName = 'com.siribot.online_siribot/background_service';
  static const String prefsKey = 'active_wake_phrase_config';

  final MethodChannel _channel;
  WakePhraseConfig _cachedConfig = WakePhraseConfig.jarvis;
  bool _isLoaded = false;

  PreferencesWakePhraseStorage({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  @override
  WakePhraseConfig get activeConfig => _cachedConfig;

  @override
  Future<WakePhraseConfig> loadConfig({bool reload = false}) async {
    if (_isLoaded && !reload) {
      return _cachedConfig;
    }

    try {
      final String? jsonStr = await _channel.invokeMethod<String>(
        'getSavedStringPreference',
        <String, dynamic>{'key': prefsKey},
      );

      if (jsonStr != null && jsonStr.trim().isNotEmpty) {
        final Map<String, dynamic> json =
            jsonDecode(jsonStr) as Map<String, dynamic>;
        _cachedConfig = WakePhraseConfig.fromJson(json);
        _isLoaded = true;
        debugPrint('[WakePhraseStorage] Loaded wake phrase: "${_cachedConfig.phrase}" (id: ${_cachedConfig.id})');
        return _cachedConfig;
      }
    } catch (e) {
      debugPrint('[WakePhraseStorage NOTICE] Using default wake phrase: $e');
    }

    _cachedConfig = WakePhraseConfig.jarvis;
    _isLoaded = true;
    return _cachedConfig;
  }

  @override
  Future<void> saveConfig(WakePhraseConfig config) async {
    try {
      final String jsonStr = jsonEncode(config.toJson());
      await _channel.invokeMethod<bool>(
        'setSavedStringPreference',
        <String, dynamic>{
          'key': prefsKey,
          'value': jsonStr,
        },
      );
      _cachedConfig = config;
      _isLoaded = true;
      debugPrint('[WakePhraseStorage] Saved active wake phrase: "${config.phrase}"');
    } catch (e) {
      debugPrint('[WakePhraseStorage ERROR] Error saving wake phrase config: $e');
      _cachedConfig = config;
      _isLoaded = true;
    }
  }

  @override
  Future<void> resetToDefault() async {
    await saveConfig(WakePhraseConfig.jarvis);
  }
}
