import 'package:flutter/services.dart';

import '../../../../core/constants/audio_constants.dart';

/// Status of microphone permission.
enum AppPermissionStatus {
  granted,
  denied,
  permanentlyDenied,
  undetermined;

  bool get isGranted => this == AppPermissionStatus.granted;
}

/// Abstract interface for microphone permission handling.
abstract class PermissionService {
  Future<AppPermissionStatus> checkMicrophonePermission();
  Future<AppPermissionStatus> requestMicrophonePermission();
}

/// Extended runtime permission interface for permission-gated Android tools.
abstract class AndroidToolPermissionService implements PermissionService {
  Future<AppPermissionStatus> checkAndroidPermission(String permission);
  Future<AppPermissionStatus> requestAndroidPermission(String permission);
}

/// Platform channel implementation for Android runtime permissions.
class PlatformPermissionService implements AndroidToolPermissionService {
  final MethodChannel _channel;

  PlatformPermissionService({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(AudioConstants.audioMethodChannel);

  @override
  Future<AppPermissionStatus> checkMicrophonePermission() async {
    try {
      final bool? isGranted = await _channel.invokeMethod<bool>('checkPermission');
      return (isGranted ?? false)
          ? AppPermissionStatus.granted
          : AppPermissionStatus.denied;
    } on PlatformException {
      return AppPermissionStatus.denied;
    } on MissingPluginException {
      // In non-Android or mock test environment, return undetermined.
      return AppPermissionStatus.undetermined;
    }
  }

  @override
  Future<AppPermissionStatus> requestMicrophonePermission() async {
    try {
      final String? result = await _channel.invokeMethod<String>('requestPermission');
      switch (result) {
        case 'granted':
          return AppPermissionStatus.granted;
        case 'permanentlyDenied':
          return AppPermissionStatus.permanentlyDenied;
        case 'denied':
        default:
          return AppPermissionStatus.denied;
      }
    } on PlatformException {
      return AppPermissionStatus.denied;
    } on MissingPluginException {
      return AppPermissionStatus.denied;
    }
  }

  @override
  Future<AppPermissionStatus> checkAndroidPermission(String permission) async {
    if (permission == 'RECORD_AUDIO') {
      return checkMicrophonePermission();
    }
    try {
      final bool? isGranted = await _channel.invokeMethod<bool>(
        'checkAndroidPermission',
        <String, dynamic>{'permission': permission},
      );
      return (isGranted ?? false)
          ? AppPermissionStatus.granted
          : AppPermissionStatus.denied;
    } on PlatformException {
      return AppPermissionStatus.denied;
    } on MissingPluginException {
      return AppPermissionStatus.undetermined;
    }
  }

  @override
  Future<AppPermissionStatus> requestAndroidPermission(String permission) async {
    if (permission == 'RECORD_AUDIO') {
      return requestMicrophonePermission();
    }
    try {
      final String? result = await _channel.invokeMethod<String>(
        'requestAndroidPermission',
        <String, dynamic>{'permission': permission},
      );
      switch (result) {
        case 'granted':
          return AppPermissionStatus.granted;
        case 'permanentlyDenied':
          return AppPermissionStatus.permanentlyDenied;
        case 'denied':
        default:
          return AppPermissionStatus.denied;
      }
    } on PlatformException {
      return AppPermissionStatus.denied;
    } on MissingPluginException {
      return AppPermissionStatus.denied;
    }
  }
}
