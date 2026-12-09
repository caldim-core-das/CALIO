import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/floating_overlay_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FloatingOverlayService Unit Tests', () {
    const MethodChannel channel =
        MethodChannel(FloatingOverlayService.channelName);

    late FloatingOverlayService service;
    final List<MethodCall> methodCalls = <MethodCall>[];
    bool showOverlayResultMock = true;

    setUp(() {
      methodCalls.clear();
      showOverlayResultMock = true;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        methodCalls.add(call);
        switch (call.method) {
          case 'showOverlay':
            return showOverlayResultMock;
          case 'updateOverlay':
            return true;
          case 'hideOverlay':
            return true;
          case 'isOverlayVisible':
            return true;
          default:
            return null;
        }
      });

      service = FloatingOverlayService(channel: channel);
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('Initial state is not showing', () {
      expect(service.isOverlayShowing, isFalse);
    });

    test('showOverlay() invokes method channel and sets isOverlayShowing', () async {
      final success = await service.showOverlay();

      expect(success, isTrue);
      expect(service.isOverlayShowing, isTrue);
      expect(methodCalls.any((call) => call.method == 'showOverlay'), isTrue);
    });

    test('updateOverlay() sends arguments when overlay is showing', () async {
      await service.showOverlay();

      await service.updateOverlay(
        transcript: 'Hello World',
        isFinal: true,
        energy: 0.75,
        status: 'listening',
      );

      final updateCall =
          methodCalls.firstWhere((call) => call.method == 'updateOverlay');
      expect(updateCall.arguments['transcript'], equals('Hello World'));
      expect(updateCall.arguments['isFinal'], isTrue);
      expect(updateCall.arguments['energy'], equals(0.75));
      expect(updateCall.arguments['status'], equals('listening'));
    });

    test('updateOverlay() does nothing if overlay is not showing', () async {
      await service.updateOverlay(transcript: 'Ignored');

      expect(methodCalls.any((call) => call.method == 'updateOverlay'), isFalse);
    });

    test('hideOverlay() invokes hideOverlay and resets isOverlayShowing', () async {
      await service.showOverlay();
      expect(service.isOverlayShowing, isTrue);

      await service.hideOverlay();

      expect(service.isOverlayShowing, isFalse);
      expect(methodCalls.any((call) => call.method == 'hideOverlay'), isTrue);
    });

    test('Receiving onOverlayTap from native invokes callback', () async {
      bool orbTapped = false;
      service.init(onOrbTap: () => orbTapped = true);

      // Simulate native channel call to Dart
      final ByteData message =
          const StandardMethodCodec().encodeMethodCall(const MethodCall('onOverlayTap'));
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(FloatingOverlayService.channelName, message, (ByteData? reply) {});

      expect(orbTapped, isTrue);
    });

    test('Receiving onOverlayCancel from native invokes callback and resets showing', () async {
      bool cancelTapped = false;
      await service.showOverlay();
      service.init(onCancel: () => cancelTapped = true);

      final ByteData message =
          const StandardMethodCodec().encodeMethodCall(const MethodCall('onOverlayCancel'));
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(FloatingOverlayService.channelName, message, (ByteData? reply) {});

      expect(cancelTapped, isTrue);
      expect(service.isOverlayShowing, isFalse);
    });
  });
}
