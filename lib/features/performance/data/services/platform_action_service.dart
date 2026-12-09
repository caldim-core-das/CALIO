import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Abstract service interface for device platform execution.
abstract class PlatformActionService {
  Future<Map<String, dynamic>> openApp({
    required String appName,
    String? packageName,
  });

  Future<Map<String, dynamic>> callContact({
    required String targetName,
    String? phoneNumber,
  });

  Future<Map<String, dynamic>> sendMessage({
    required String targetName,
    required String message,
    String? app,
  });

  Future<Map<String, dynamic>> composeEmail({
    required String recipient,
    required String subject,
    required String body,
    String? app,
  });

  Future<Map<String, dynamic>> playMedia({
    required String mediaQuery,
    String? app,
  });

  Future<Map<String, dynamic>> controlDevice({
    required String settingName,
    Map<String, dynamic>? params,
  });

  Future<Map<String, dynamic>> setAlarm({
    required int hour,
    required int minutes,
    String? label,
    bool skipUi = false,
  });

  Future<Map<String, dynamic>> showAlarms();

  Future<Map<String, dynamic>> searchContacts({
    required String name,
  });

  Future<Map<String, dynamic>> toggleFlashlight({
    bool? state,
  });

  Future<Map<String, dynamic>> setVolume({
    int? volumePercent,
    String? stream,
    int? delta,
  });

  Future<Map<String, dynamic>> setTimer({
    required int seconds,
    String? message,
    bool skipUi = false,
  });

  Future<Map<String, dynamic>> manageCalendar({
    required String action,
    String? title,
    int? startTimeEpochMs,
    int? endTimeEpochMs,
  });

  Future<Map<String, dynamic>> getDeviceStatus();

  Future<Map<String, dynamic>> scheduleReminder({
    required String id,
    required String title,
    required int dueTimeEpochMs,
  });

  Future<Map<String, dynamic>> cancelReminder({
    required String id,
  });

  Future<bool> isAppInstalled(String packageName);

  Future<Map<String, dynamic>> controlActiveMedia({
    required String action,
  });

  Future<bool> isNotificationAccessGranted();

  Future<bool> openNotificationListenerSettings();

  Future<Map<String, dynamic>> replyToNotification({
    required String packageName,
    required String message,
  });
}

/// Production implementation communicating with Android / iOS platform channels.
class MethodChannelPlatformActionService implements PlatformActionService {
  static const MethodChannel _channel =
      MethodChannel('com.siribot.online_siribot/background_service');

  /// When true (e.g. during integration tests), reorders MainActivity back to front
  /// after launching an external app to prevent OS process freezing.
  bool stayInForeground = false;

  @override
  Future<Map<String, dynamic>> openApp({
    required String appName,
    String? packageName,
  }) async {
    debugPrint('[PlatformActionService] [OPEN_APP] Invoking native openApp: appName="$appName", packageName=$packageName');
    try {
      final dynamic result = await _channel.invokeMethod('openApp', <String, dynamic>{
        'appName': appName,
        'packageName': packageName,
        if (stayInForeground) 'stayInForeground': true,
      });
      debugPrint('[PlatformActionService] [OPEN_APP_RESULT] Raw result from native: $result');
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'message': 'Opened $appName',
      };
    } catch (e) {
      debugPrint('[PlatformActionService ERROR] Failed to invoke openApp: $e');
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to open $appName: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> callContact({
    required String targetName,
    String? phoneNumber,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('callContact', <String, dynamic>{
        'targetName': targetName,
        'phoneNumber': phoneNumber,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'target': targetName,
        'message': 'Opened dialer for $targetName',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to call $targetName: $e',
      };
    }
  }

  Future<Map<String, dynamic>> sendMessageWithRecipient({
    required String targetName,
    required String message,
    String? app,
    String? phoneNumber,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('sendMessage', <String, dynamic>{
        'targetName': targetName,
        'phoneNumber': phoneNumber,
        'message': message,
        'app': app,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'requiresUserAction': true,
        'message': 'Prepared message to $targetName. Please review and tap Send.',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to prepare message: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> sendMessage({
    required String targetName,
    required String message,
    String? app,
  }) =>
      sendMessageWithRecipient(
        targetName: targetName,
        message: message,
        app: app,
      );

  @override
  Future<Map<String, dynamic>> composeEmail({
    required String recipient,
    required String subject,
    required String body,
    String? app,
  }) async {
    final String cleanRecipient = recipient.trim();
    if (cleanRecipient.isEmpty) {
      return <String, dynamic>{
        'success': false,
        'message': 'Cannot prepare email without a recipient address.',
      };
    }
    try {
      final dynamic result = await _channel.invokeMethod('composeEmail', <String, dynamic>{
        'recipient': cleanRecipient,
        'subject': subject.trim(),
        'body': body.trim(),
        if (app != null && app.trim().isNotEmpty) 'app': app.trim().toLowerCase(),
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'recipient': cleanRecipient,
        'subject': subject,
        'message': 'Prepared email to $cleanRecipient in your email app. Please review and tap send.',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to compose email: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> playMedia({
    required String mediaQuery,
    String? app,
  }) async {
    try {
      print('[PlatformActionService] [PLAY_MEDIA] Invoking native playMedia: query="$mediaQuery", app="$app"');
      final dynamic result = await _channel.invokeMethod('playMedia', <String, dynamic>{
        'mediaQuery': mediaQuery,
        'app': app,
      });
      print('[PlatformActionService] [PLAY_MEDIA_RESULT] Raw result from native: $result');
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'message': 'Playing "$mediaQuery"',
      };
    } catch (e) {
      print('[PlatformActionService] [PLAY_MEDIA_ERROR] Exception: $e');
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to play media: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> controlDevice({
    required String settingName,
    Map<String, dynamic>? params,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('controlDevice', <String, dynamic>{
        'settingName': settingName,
        'params': params,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'message': 'Opened $settingName settings',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to control $settingName: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> setAlarm({
    required int hour,
    required int minutes,
    String? label,
    bool skipUi = false,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('setAlarm', <String, dynamic>{
        'hour': hour,
        'minutes': minutes,
        'label': label,
        'skipUi': skipUi,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      final String period = hour >= 12 ? 'PM' : 'AM';
      final int displayHour = (hour == 0 || hour == 12) ? 12 : (hour % 12);
      final String displayMinutes = minutes.toString().padLeft(2, '0');
      final String formattedTime = '$displayHour:$displayMinutes $period';
      return <String, dynamic>{
        'success': true,
        'message': 'Your alarm has been set for $formattedTime',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to set alarm: $e',
      };
    }
  }

  Future<Map<String, dynamic>> cancelAlarm({
    int? hour,
    int? minutes,
    String? label,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('cancelAlarm', <String, dynamic>{
        if (hour != null) 'hour': hour,
        if (minutes != null) 'minutes': minutes,
        if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': false,
        'message': 'Unable to verify alarm cancellation.',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to cancel alarm: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> showAlarms() async {
    try {
      await _channel.invokeMethod('showAlarms');
      return <String, dynamic>{
        'success': true,
        'message': 'Opened alarms',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to show alarms: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> searchContacts({
    required String name,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('searchContacts', <String, dynamic>{
        'name': name,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'query': name,
        'contacts': <Map<String, dynamic>>[],
        'message': 'Searched contacts for $name',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to search contacts: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> toggleFlashlight({
    bool? state,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('toggleFlashlight', <String, dynamic>{
        if (state != null) 'state': state,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'state': state ?? true,
        'message': 'Flashlight toggled',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to toggle flashlight: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> setVolume({
    int? volumePercent,
    String? stream,
    int? delta,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('setVolume', <String, dynamic>{
        if (volumePercent != null) 'volumePercent': volumePercent,
        if (stream != null) 'stream': stream,
        if (delta != null) 'delta': delta,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'message': 'Volume adjusted',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to adjust volume: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> setTimer({
    required int seconds,
    String? message,
    bool skipUi = false,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('setTimer', <String, dynamic>{
        'seconds': seconds,
        'message': message ?? 'Timer',
        'skipUi': skipUi,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'seconds': seconds,
        'message': 'Timer set for $seconds seconds',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to set timer: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> manageCalendar({
    required String action,
    String? title,
    int? startTimeEpochMs,
    int? endTimeEpochMs,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('manageCalendar', <String, dynamic>{
        'action': action,
        if (title != null) 'title': title,
        if (startTimeEpochMs != null) 'startTimeEpochMs': startTimeEpochMs,
        if (endTimeEpochMs != null) 'endTimeEpochMs': endTimeEpochMs,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'action': action,
        'message': 'Calendar operation completed',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed calendar operation: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> getDeviceStatus() async {
    try {
      final dynamic result = await _channel.invokeMethod('getDeviceStatus');
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'message': 'Device status retrieved',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to get device status: $e',
      };
    }
  }

  @override
  Future<bool> isAppInstalled(String packageName) async {
    try {
      final bool? installed = await _channel.invokeMethod<bool>(
        'isAppInstalled',
        <String, dynamic>{'packageName': packageName},
      );
      return installed ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Map<String, dynamic>> scheduleReminder({
    required String id,
    required String title,
    required int dueTimeEpochMs,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('scheduleReminder', <String, dynamic>{
        'id': id,
        'title': title,
        'dueTimeEpochMs': dueTimeEpochMs,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'id': id,
        'scheduledTime': dueTimeEpochMs,
        'message': 'Reminder scheduled',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'id': id,
        'message': 'Failed to schedule reminder: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> cancelReminder({
    required String id,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('cancelReminder', <String, dynamic>{
        'id': id,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{
        'success': true,
        'id': id,
        'message': 'Reminder cancelled',
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'id': id,
        'message': 'Failed to cancel reminder: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> controlActiveMedia({required String action}) async {
    try {
      final dynamic result = await _channel.invokeMethod('controlActiveMedia', <String, dynamic>{
        'action': action,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{'success': true, 'action': action, 'message': 'Media command sent.'};
    } catch (e) {
      return <String, dynamic>{'success': false, 'message': 'Failed to control media: $e'};
    }
  }

  @override
  Future<bool> isNotificationAccessGranted() async {
    try {
      final dynamic result = await _channel.invokeMethod('isNotificationAccessGranted');
      return result == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> openNotificationListenerSettings() async {
    try {
      final dynamic result = await _channel.invokeMethod('openNotificationListenerSettings');
      return result == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Map<String, dynamic>> replyToNotification({
    required String packageName,
    required String message,
  }) async {
    try {
      final dynamic result = await _channel.invokeMethod('replyToNotification', <String, dynamic>{
        'packageName': packageName,
        'message': message,
      });
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{'success': true, 'message': 'Reply sent.'};
    } catch (e) {
      return <String, dynamic>{'success': false, 'message': 'Failed to reply: $e'};
    }
  }
}
