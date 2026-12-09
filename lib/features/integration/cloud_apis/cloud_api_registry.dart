import '../oauth/oauth_token_manager.dart';
import 'google_calendar_service.dart';

/// Central registry managing all headless Tier 1 Cloud API connectors for Jarvis.
class CloudApiRegistry {
  final OAuthTokenManager tokenManager;
  final GoogleCalendarService calendarService;

  CloudApiRegistry({
    OAuthTokenManager? tokenManager,
    GoogleCalendarService? calendarService,
  })  : tokenManager = tokenManager ?? OAuthTokenManager(),
        calendarService = calendarService ??
            GoogleCalendarService(
              tokenManager: tokenManager ?? OAuthTokenManager(),
            );

  /// Checks if a cloud provider is linked and authenticated.
  Future<bool> isProviderLinked(String provider) async {
    return await tokenManager.isConnected(provider);
  }

  /// Disconnects and revokes tokens for a cloud provider.
  Future<void> disconnectProvider(String provider) async {
    await tokenManager.disconnect(provider);
  }
}
