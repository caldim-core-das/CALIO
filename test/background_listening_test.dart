import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/background_service_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BackgroundServiceController Unit Tests', () {
    const MethodChannel channel =
        MethodChannel(BackgroundServiceController.channelName);

    late BackgroundServiceController controller;
    final List<MethodCall> methodCalls = <MethodCall>[];
    bool isServiceRunningMock = false;
    bool notificationGrantedMock = true;
    bool overlayGrantedMock = true;
    bool savedPreferenceMock = false;

    setUp(() {
      methodCalls.clear();
      isServiceRunningMock = false;
      notificationGrantedMock = true;
      overlayGrantedMock = true;
      savedPreferenceMock = false;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        methodCalls.add(call);
        switch (call.method) {
          case 'isServiceRunning':
            return isServiceRunningMock;
          case 'getSavedPreference':
            return savedPreferenceMock;
          case 'setSavedPreference':
            savedPreferenceMock = call.arguments['value'] as bool;
            return true;
          case 'checkNotificationPermission':
            return notificationGrantedMock;
          case 'requestNotificationPermission':
            return notificationGrantedMock ? 'granted' : 'denied';
          case 'checkOverlayPermission':
            return overlayGrantedMock;
          case 'requestOverlayPermission':
            return true;
          case 'startBackgroundService':
            isServiceRunningMock = true;
            return true;
          case 'stopBackgroundService':
            isServiceRunningMock = false;
            return true;
          case 'openAppSettings':
            return true;
          default:
            return null;
        }
      });

      controller = BackgroundServiceController(channel: channel);
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('Initial properties are correct before initialize()', () {
      expect(controller.isEnabled, isFalse);
      expect(controller.isRunning, isFalse);
      expect(controller.isInitialized, isFalse);
      expect(controller.errorMessage, isNull);
    });

    test('initialize() queries saved preference and service status', () async {
      savedPreferenceMock = true;
      isServiceRunningMock = true;

      await controller.initialize();

      expect(controller.isInitialized, isTrue);
      expect(controller.isEnabled, isTrue);
      expect(controller.isRunning, isTrue);
      expect(controller.hasNotificationPermission, isTrue);
      expect(controller.hasOverlayPermission, isTrue);
    });

    test('toggleBackgroundListening(true) starts service and updates preferences', () async {
      await controller.initialize();
      expect(controller.isEnabled, isFalse);

      final success = await controller.toggleBackgroundListening(true);

      expect(success, isTrue);
      expect(controller.isEnabled, isTrue);
      expect(controller.isRunning, isTrue);
      expect(controller.errorMessage, isNull);
      expect(savedPreferenceMock, isTrue);

      final startCall =
          methodCalls.firstWhere((call) => call.method == 'startBackgroundService');
      expect(startCall, isNotNull);
    });

    test('toggleBackgroundListening(false) stops service and updates preferences', () async {
      savedPreferenceMock = true;
      isServiceRunningMock = true;
      await controller.initialize();

      final success = await controller.toggleBackgroundListening(false);

      expect(success, isTrue);
      expect(controller.isEnabled, isFalse);
      expect(controller.isRunning, isFalse);
      expect(controller.errorMessage, isNull);
      expect(savedPreferenceMock, isFalse);

      final stopCall =
          methodCalls.firstWhere((call) => call.method == 'stopBackgroundService');
      expect(stopCall, isNotNull);
    });

    test('toggleBackgroundListening(true) handles notification permission denial', () async {
      notificationGrantedMock = false;
      await controller.initialize();

      final success = await controller.toggleBackgroundListening(true);

      expect(success, isFalse);
      expect(controller.isEnabled, isFalse);
      expect(controller.isRunning, isFalse);
      expect(controller.errorMessage,
          contains('Notification permission required'));
    });

    test('toggleBackgroundListening(true) handles overlay permission denial', () async {
      overlayGrantedMock = false;
      await controller.initialize();

      final success = await controller.toggleBackgroundListening(true);

      expect(success, isFalse);
      expect(controller.isEnabled, isFalse);
      expect(controller.isRunning, isFalse);
      expect(controller.errorMessage,
          contains('Overlay ("Display over other apps") permission required'));
    });
  });
}
