import 'dart:async';
import 'package:flutter/material.dart';

import 'core/services/device_auth_service.dart';
import 'core/theme/app_theme.dart';
import 'features/email/domain/services/email_authorization_manager.dart';
import 'features/listening/presentation/screens/startup_splash_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Restore persisted theme & Gmail connection state on startup without blocking first frame.
  unawaited(ThemeController.instance.loadSavedTheme());
  unawaited(DeviceAuthService.instance.ensureDeviceToken());
  unawaited(EmailAuthorizationManager().restoreConnectionState('default_user', 'gmail'));
  runApp(const SiriBotOnlineApp());
}

class SiriBotOnlineApp extends StatelessWidget {
  const SiriBotOnlineApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ThemeController.instance,
      builder: (BuildContext context, Widget? _) {
        return MaterialApp(
          title: 'CALIO',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: ThemeController.instance.themeMode,
          home: const StartupSplashScreen(),
        );
      },
    );
  }
}
