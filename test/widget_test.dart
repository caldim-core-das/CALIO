import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/features/listening/presentation/screens/startup_splash_screen.dart';
import 'package:online_siribot/main.dart';

void main() {
  testWidgets('SiriBotOnlineApp initial render smoke test', (WidgetTester tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.siribot.online_siribot/secure_vault'),
      (MethodCall call) async => null,
    );
    await tester.pumpWidget(const SiriBotOnlineApp());

    // Verify 2-second startup splash renders first
    expect(find.byType(StartupSplashScreen), findsOneWidget);

    // Advance past 2s splash and complete 350ms fade transition
    await tester.pump(const Duration(milliseconds: 2100));
    await tester.pump(const Duration(milliseconds: 400));

    // Verify mandatory LoginScreen renders when unauthenticated
    expect(find.text('Sign in to CALIO'), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
  });
}
