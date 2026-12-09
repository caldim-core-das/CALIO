import 'package:flutter/foundation.dart';
import '../../../integration/oauth/google_auth_service.dart';
import '../../../integration/oauth/oauth_token_manager.dart';

/// Manages OAuth tokens, account credentials, and connection lifecycles
/// for email providers connected to Jarvis.
class EmailAuthorizationManager {
  final OAuthTokenManager tokenManager;
  final GoogleAuthService googleAuthService;

  factory EmailAuthorizationManager({
    OAuthTokenManager? tokenManager,
    GoogleAuthService? googleAuthService,
  }) {
    final OAuthTokenManager effectiveTokenManager = tokenManager ?? OAuthTokenManager();
    final GoogleAuthService effectiveGoogleAuthService = googleAuthService ??
        GoogleAuthService(tokenManager: effectiveTokenManager);
    return EmailAuthorizationManager._(effectiveTokenManager, effectiveGoogleAuthService);
  }

  EmailAuthorizationManager._(this.tokenManager, this.googleAuthService);

  /// Checks if [provider] ('gmail', 'outlook') has an active connection for [userId].
  Future<bool> isProviderConnected(String userId, String provider) async {
    return await tokenManager.isConnected('$provider:$userId');
  }

  /// Returns the granular [AuthConnectionState] for [provider] and [userId].
  Future<AuthConnectionState> getConnectionState(String userId, String provider) async {
    if (provider == 'gmail') {
      return await googleAuthService.getConnectionState(userId);
    }
    final bool connected = await isProviderConnected(userId, provider);
    return connected ? AuthConnectionState.connected : AuthConnectionState.disconnected;
  }

  /// Restores persisted credentials and refreshes expired tokens silently if needed.
  Future<AuthConnectionState> restoreConnectionState(String userId, String provider) async {
    if (provider == 'gmail') {
      return await googleAuthService.restoreConnectionState(userId: userId);
    }
    final bool connected = await isProviderConnected(userId, provider);
    return connected ? AuthConnectionState.connected : AuthConnectionState.disconnected;
  }

  /// Checks if any email provider is connected for [userId].
  Future<bool> isAnyProviderConnected(String userId) async {
    final bool hasGmail = await isProviderConnected(userId, 'gmail');
    if (hasGmail) return true;
    final bool hasOutlook = await isProviderConnected(userId, 'outlook');
    return hasOutlook;
  }

  /// Returns the primary connected provider ('gmail' > 'outlook' > null) for [userId].
  Future<String?> getPrimaryProvider(String userId) async {
    if (await isProviderConnected(userId, 'gmail')) return 'gmail';
    if (await isProviderConnected(userId, 'outlook')) return 'outlook';
    return null;
  }

  /// Retrieves the connected email address for [provider] and [userId].
  Future<String?> getConnectedEmail(String userId, String provider) async {
    final OAuthTokenBundle? bundle = await tokenManager.vault.getToken('$provider:$userId');
    return bundle?.userEmail;
  }

  /// Stores verified OAuth credentials for [provider] and [userId].
  Future<void> saveCredentials(
    String userId,
    String provider, {
    required String accessToken,
    String? refreshToken,
    int expiresInSeconds = 3600,
    String? userEmail,
    List<String> scopes = const <String>[],
  }) async {
    final OAuthTokenBundle bundle = OAuthTokenBundle(
      provider: provider,
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: DateTime.now().add(Duration(seconds: expiresInSeconds)),
      scopes: scopes,
      userEmail: userEmail,
    );
    await tokenManager.vault.saveToken('$provider:$userId', bundle);
    debugPrint('[EmailAuthorizationManager] Stored credentials for $provider:$userId (email: $userEmail)');
  }

  /// Disconnects and revokes stored credentials for [provider] and [userId].
  Future<void> disconnect(String userId, String provider) async {
    if (provider == 'gmail') {
      await googleAuthService.disconnect(userId: userId);
    } else {
      await tokenManager.vault.deleteToken('$provider:$userId');
    }
    debugPrint('[EmailAuthorizationManager] Disconnected $provider for user: $userId');
  }

  /// Disconnects all email providers for [userId].
  Future<void> disconnectAll(String userId) async {
    await disconnect(userId, 'gmail');
    await disconnect(userId, 'outlook');
  }
}
