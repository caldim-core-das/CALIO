import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/features/listening/presentation/screens/startup_splash_screen.dart';
import 'package:online_siribot/main.dart';

void main() {
  testWidgets('SiriBotOnlineApp initial render smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const SiriBotOnlineApp());

    // Verify 2-second startup splash renders first
    expect(find.byType(StartupSplashScreen), findsOneWidget);

    // Advance past 2s splash + 350ms fade transition
    await tester.pump(const Duration(milliseconds: 2100));
    await tester.pump(const Duration(milliseconds: 400));

    // Verify ListeningScreen renders after splash
    expect(find.text('CALIO'), findsOneWidget);
    expect(find.text('AI Voice Agent'), findsOneWidget);
    expect(find.text('TRANSCRIPTION'), findsOneWidget);
  });
}
