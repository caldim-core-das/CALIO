import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'oauth_token_manager.dart';

/// Thrown when Google explicitly confirms that OAuth authorization has been revoked.
class AuthRevokedException implements Exception {
  final String message;
  const AuthRevokedException(this.message);
  @override
  String toString() => 'AuthRevokedException: $message';
}

/// Thrown when token refresh fails due to a transient network or service outage.
class AuthTemporarilyUnavailableException implements Exception {
  final String message;
  const AuthTemporarilyUnavailableException(this.message);
  @override
  String toString() => 'AuthTemporarilyUnavailableException: $message';
}

/// Normalized Google Auth result containing identity and authorization tokens.
class GoogleAuthResult {
  final String email;
  final String? displayName;
  final String accessToken;
  final DateTime expiresAt;

  const GoogleAuthResult({
    required this.email,
    this.displayName,
    required this.accessToken,
    required this.expiresAt,
  });
}

/// Abstract adapter enabling unit testing and mocking of Google Sign-In on non-Android platforms.
abstract class GoogleAuthPlatformAdapter {
  Future<void> initialize({String? clientId, String? serverClientId});
  Future<GoogleAuthResult?> authenticate({required List<String> scopes});
  Future<String?> authorizeScopesSilently({required List<String> scopes, String? email});
  Future<void> clearToken({required String accessToken});
  Future<void> signOut();
  Future<void> disconnect();
}

/// Live Google Sign-In adapter utilizing the official Flutter google_sign_in 7.x package.
class LiveGoogleSignInAdapter implements GoogleAuthPlatformAdapter {
  bool _initialized = false;

  @override
  Future<void> initialize({String? clientId, String? serverClientId}) async {
    if (_initialized) return;
    try {
      // NOTE: On Android with google_sign_in 7.x (Credential Manager):
      // - The Android OAuth client is identified by package name (com.siribot.online_siribot) & debug SHA-1.
      // - The serverClientId MUST be a Web application OAuth client ID from the same project (siribot-515907).
      // - It must NOT be the Android client ID, and never include a Client Secret.
      final String? trimmedServerId =
          (serverClientId != null && serverClientId.trim().isNotEmpty) ? serverClientId.trim() : null;

      await GoogleSignIn.instance.initialize(
        clientId: clientId,
        serverClientId: trimmedServerId,
      );
      _initialized = true;
    } catch (e) {
      debugPrint('[LiveGoogleSignInAdapter] Initialization error: $e');
    }
  }

  @override
  Future<GoogleAuthResult?> authenticate({required List<String> scopes}) async {
    try {
      final GoogleSignInAccount account = await GoogleSignIn.instance.authenticate(scopeHint: scopes);
      final GoogleSignInClientAuthorization authz = await account.authorizationClient.authorizeScopes(scopes);
      return GoogleAuthResult(
        email: account.email,
        displayName: account.displayName,
        accessToken: authz.accessToken,
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
      );
    } catch (e) {
      debugPrint('[LiveGoogleSignInAdapter] Authenticate error: $e');
      rethrow;
    }
  }

  @override
  Future<String?> authorizeScopesSilently({required List<String> scopes, String? email}) async {
    try {
      // On app restart, restore the GoogleSignInAccount silently via Credential Manager
      // before querying authorizationForScopes.
      if (GoogleSignIn.instance.supportsAuthenticate()) {
        try {
          final Future<GoogleSignInAccount?>? lightweightFuture =
              GoogleSignIn.instance.attemptLightweightAuthentication();
          if (lightweightFuture != null) {
            final GoogleSignInAccount? restored = await lightweightFuture;
            if (restored != null) {
              final GoogleSignInClientAuthorization? accountAuthz =
                  await restored.authorizationClient.authorizationForScopes(scopes);
              if (accountAuthz != null && accountAuthz.accessToken.isNotEmpty) {
                return accountAuthz.accessToken;
              }
            }
          }
        } on GoogleSignInException catch (e) {
          if (e.code == GoogleSignInExceptionCode.canceled ||
              e.description?.toLowerCase().contains('revoked') == true) {
            throw AuthRevokedException(e.description ?? 'Google authorization was revoked.');
          }
          final String desc = (e.description ?? '').toLowerCase();
          if (desc.contains('network') || desc.contains('timeout') || desc.contains('unavailable')) {
            throw AuthTemporarilyUnavailableException(e.description ?? 'Network temporarily unavailable.');
          }
        }
      }

      final GoogleSignInClientAuthorization? authz =
          await GoogleSignIn.instance.authorizationClient.authorizationForScopes(scopes);
      return authz?.accessToken;
    } on AuthRevokedException {
      rethrow;
    } on AuthTemporarilyUnavailableException {
      rethrow;
    } on SocketException catch (e) {
      throw AuthTemporarilyUnavailableException('Network error during silent refresh: $e');
    } on TimeoutException catch (e) {
      throw AuthTemporarilyUnavailableException('Timeout during silent refresh: $e');
    } catch (e) {
      final String msg = e.toString().toLowerCase();
      if (msg.contains('invalid_grant') || msg.contains('revoked')) {
        throw AuthRevokedException(e.toString());
      }
      if (msg.contains('network') || msg.contains('socket') || msg.contains('timeout')) {
        throw AuthTemporarilyUnavailableException(e.toString());
      }
      debugPrint('[LiveGoogleSignInAdapter] Silent authorization error: $e');
      return null;
    }
  }

  @override
  Future<void> clearToken({required String accessToken}) async {
    try {
      await GoogleSignIn.instance.authorizationClient.clearAuthorizationToken(accessToken: accessToken);
    } catch (e) {
      debugPrint('[LiveGoogleSignInAdapter] Clear token error: $e');
    }
  }

  @override
  Future<void> signOut() async {
    try {
      await GoogleSignIn.instance.signOut();
    } catch (e) {
      debugPrint('[LiveGoogleSignInAdapter] SignOut error: $e');
    }
  }

  @override
  Future<void> disconnect() async {
    try {
      await GoogleSignIn.instance.disconnect();
    } catch (e) {
      debugPrint('[LiveGoogleSignInAdapter] Disconnect error: $e');
    }
  }
}

/// Service managing Google OAuth authentication, token lifecycles, and Gmail authorization.
/// Reuses the existing [OAuthTokenManager] and [TokenVaultStorage] to prevent duplicate token stores.
class GoogleAuthService {
  final OAuthTokenManager tokenManager;
  final GoogleAuthPlatformAdapter adapter;
  final String androidClientId;
  final String? serverClientId;
  final List<String> scopes;

  static const String defaultAndroidClientId =
      '459000628275-6evhanmdij13mvtpffr4csd6cm435m35.apps.googleusercontent.com';
  static const String defaultGmailComposeScope =
      'https://www.googleapis.com/auth/gmail.compose';

  /// Web application OAuth Client ID from Google Cloud project siribot-515907.
  /// Android Credential Manager requires a Web client ID as the audience/serverClientId.
  static const String defaultServerClientId =
      '459000628275-q4tlmilk5vpsto2k12hrclju5fvpc08l.apps.googleusercontent.com';

  GoogleAuthService({
    OAuthTokenManager? tokenManager,
    GoogleAuthPlatformAdapter? adapter,
    this.androidClientId = defaultAndroidClientId,
    String? serverClientId,
    List<String>? scopes,
  })  : tokenManager = tokenManager ?? OAuthTokenManager(),
        adapter = adapter ?? LiveGoogleSignInAdapter(),
        serverClientId = serverClientId ??
            (defaultServerClientId.trim().isNotEmpty ? defaultServerClientId.trim() : null),
        scopes = scopes ?? const <String>[defaultGmailComposeScope];

  /// Checks if Google / Gmail has a persisted connected account for [userId].
  Future<bool> isConnected(String userId) async {
    return await tokenManager.isConnected('gmail:$userId');
  }

  /// Evaluates the current [AuthConnectionState] without clearing stored credentials on expiry or network errors.
  Future<AuthConnectionState> getConnectionState(String userId) async {
    final OAuthTokenBundle? bundle = await tokenManager.vault.getToken('gmail:$userId');
    if (bundle == null) return AuthConnectionState.disconnected;
    if (!bundle.isExpired) return AuthConnectionState.connected;
    return AuthConnectionState.tokenRefreshRequired;
  }

  /// Restores and verifies the persisted Gmail connection on app startup or screen resume.
  /// Only transitions to [AuthConnectionState.disconnected] when no account is stored
  /// or Google explicitly confirms authorization has been revoked.
  Future<AuthConnectionState> restoreConnectionState({required String userId}) async {
    final OAuthTokenBundle? bundle = await tokenManager.vault.getToken('gmail:$userId');
    if (bundle == null) {
      return AuthConnectionState.disconnected;
    }

    if (!bundle.isExpired) {
      return AuthConnectionState.connected;
    }

    try {
      final String? token = await getValidAccessToken(userId: userId, forceRefresh: false);
      if (token != null && token.isNotEmpty) {
        return AuthConnectionState.connected;
      }
      return AuthConnectionState.tokenRefreshRequired;
    } on AuthRevokedException {
      await tokenManager.vault.deleteToken('gmail:$userId');
      return AuthConnectionState.disconnected;
    } on AuthTemporarilyUnavailableException {
      return AuthConnectionState.temporarilyUnavailable;
    } catch (_) {
      return AuthConnectionState.temporarilyUnavailable;
    }
  }

  /// Retrieves the connected Gmail address for [userId].
  Future<String?> getConnectedEmail(String userId) async {
    final OAuthTokenBundle? bundle = await tokenManager.vault.getToken('gmail:$userId');
    return bundle?.userEmail;
  }

  /// Initiates interactive Google Sign-In and authorization for [scopes].
  /// Stores credentials into [tokenManager.vault].
  Future<OAuthTokenBundle?> signIn({required String userId}) async {
    try {
      if (serverClientId == null || serverClientId!.isEmpty) {
        throw const GoogleSignInException(
          code: GoogleSignInExceptionCode.clientConfigurationError,
          description:
              'A Web application OAuth Client ID (serverClientId) from Google Cloud project siribot-515907 must be configured for Android Credential Manager.',
        );
      }

      await adapter.initialize(
        clientId: androidClientId,
        serverClientId: serverClientId,
      );

      final GoogleAuthResult? result = await adapter.authenticate(scopes: scopes);
      if (result == null) {
        debugPrint('[GoogleAuthService] Sign-in cancelled or returned null.');
        return null;
      }

      final OAuthTokenBundle bundle = OAuthTokenBundle(
        provider: 'gmail',
        accessToken: result.accessToken,
        refreshToken: null, // Managed transparently on Android via Google Play Services
        expiresAt: result.expiresAt,
        scopes: scopes,
        userEmail: result.email,
      );

      await tokenManager.vault.saveToken('gmail:$userId', bundle);
      debugPrint('[GoogleAuthService] Successfully connected Gmail account: ${result.email} for user: $userId');
      return bundle;
    } catch (e) {
      debugPrint('[GoogleAuthService] Sign-in failed: $e');
      rethrow;
    }
  }

  /// Retrieves a valid access token, performing silent refresh if near expiry or forced.
  /// Preserves the connected account on transient network errors; only clears credentials if revoked.
  Future<String?> getValidAccessToken({required String userId, bool forceRefresh = false}) async {
    final OAuthTokenBundle? bundle = await tokenManager.vault.getToken('gmail:$userId');
    if (bundle == null) return null;

    if (!forceRefresh && !bundle.isExpired) {
      return bundle.accessToken;
    }

    debugPrint('[GoogleAuthService] Token expired or refresh forced. Attempting silent refresh for $userId...');
    try {
      if (serverClientId != null && serverClientId!.isNotEmpty) {
        await adapter.initialize(clientId: androidClientId, serverClientId: serverClientId);
      }

      if (forceRefresh && bundle.accessToken.isNotEmpty) {
        await adapter.clearToken(accessToken: bundle.accessToken);
      }

      final String? refreshedToken = await adapter.authorizeScopesSilently(
        scopes: scopes,
        email: bundle.userEmail,
      );

      if (refreshedToken != null && refreshedToken.isNotEmpty) {
        final OAuthTokenBundle updatedBundle = OAuthTokenBundle(
          provider: 'gmail',
          accessToken: refreshedToken,
          refreshToken: bundle.refreshToken,
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          scopes: scopes,
          userEmail: bundle.userEmail,
        );
        await tokenManager.vault.saveToken('gmail:$userId', updatedBundle);
        debugPrint('[GoogleAuthService] Refreshed access token successfully for $userId.');
        return refreshedToken;
      }
    } on AuthRevokedException {
      debugPrint('[GoogleAuthService] Authorization explicitly revoked by Google for $userId.');
      await tokenManager.vault.deleteToken('gmail:$userId');
      rethrow;
    } on AuthTemporarilyUnavailableException {
      debugPrint('[GoogleAuthService] Silent refresh temporarily unavailable (network/service). Keeping account connected.');
      rethrow;
    } catch (e) {
      debugPrint('[GoogleAuthService] Silent token refresh failed: $e');
    }

    return bundle.isExpired ? null : bundle.accessToken;
  }

  /// Removes an invalid token from cache.
  Future<void> clearCachedToken({required String accessToken}) async {
    await adapter.clearToken(accessToken: accessToken);
  }

  /// Disconnects the user account, revokes OAuth permissions, and deletes stored credentials.
  Future<void> disconnect({required String userId}) async {
    try {
      await adapter.disconnect();
    } catch (e) {
      debugPrint('[GoogleAuthService] Disconnect error: $e');
    }
    await tokenManager.vault.deleteToken('gmail:$userId');
    debugPrint('[GoogleAuthService] Disconnected and purged token for user: $userId');
  }

  /// Signs out of the Google session without full revocation.
  Future<void> signOut({required String userId}) async {
    try {
      await adapter.signOut();
    } catch (e) {
      debugPrint('[GoogleAuthService] SignOut error: $e');
    }
    await tokenManager.vault.deleteToken('gmail:$userId');
  }
}
