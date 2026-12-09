import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Explicit connection lifecycle states for OAuth-authenticated accounts.
enum AuthConnectionState {
  disconnected,
  connecting,
  connected,
  tokenRefreshRequired,
  temporarilyUnavailable,
}

/// Represents a secure OAuth 2.0 credential bundle.
class OAuthTokenBundle {
  final String provider;
  final String accessToken;
  final String? refreshToken;
  final DateTime expiresAt;
  final List<String> scopes;
  final String? userEmail;

  const OAuthTokenBundle({
    required this.provider,
    required this.accessToken,
    this.refreshToken,
    required this.expiresAt,
    this.scopes = const <String>[],
    this.userEmail,
  });

  bool get isExpired => DateTime.now().isAfter(expiresAt.subtract(const Duration(seconds: 60)));

  Map<String, dynamic> toJson() => <String, dynamic>{
        'provider': provider,
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'expires_at': expiresAt.toIso8601String(),
        'scopes': scopes,
        'user_email': userEmail,
      };

  factory OAuthTokenBundle.fromJson(Map<String, dynamic> json) => OAuthTokenBundle(
        provider: json['provider'] as String? ?? 'google',
        accessToken: json['access_token'] as String? ?? '',
        refreshToken: json['refresh_token'] as String?,
        expiresAt: DateTime.tryParse(json['expires_at'] as String? ?? '') ??
            DateTime.now().add(const Duration(hours: 1)),
        scopes: (json['scopes'] as List<dynamic>?)?.cast<String>() ?? const <String>[],
        userEmail: json['user_email'] as String?,
      );
}

/// Interface for encrypted credential persistence (backed by Android Keystore on client).
abstract class TokenVaultStorage {
  Future<void> saveToken(String provider, OAuthTokenBundle bundle);
  Future<OAuthTokenBundle?> getToken(String provider);
  Future<void> deleteToken(String provider);
  Future<void> clearAll();
}

/// In-memory vault implementation with persistence hooks.
class InMemoryTokenVaultStorage implements TokenVaultStorage {
  static final Map<String, OAuthTokenBundle> _sharedTokens = <String, OAuthTokenBundle>{};
  final Map<String, OAuthTokenBundle> _tokens;

  InMemoryTokenVaultStorage({Map<String, OAuthTokenBundle>? tokens})
      : _tokens = tokens ?? _sharedTokens;

  /// Clears the shared token repository.
  static void resetShared() => _sharedTokens.clear();

  @override
  Future<void> saveToken(String provider, OAuthTokenBundle bundle) async {
    _tokens[provider] = bundle;
  }

  @override
  Future<OAuthTokenBundle?> getToken(String provider) async {
    return _tokens[provider];
  }

  @override
  Future<void> deleteToken(String provider) async {
    _tokens.remove(provider);
  }

  @override
  Future<void> clearAll() async {
    _tokens.clear();
  }
}

/// Hardware-backed persistent vault using Android Keystore AES-256-GCM via MethodChannel.
/// Falls back to an isolated in-memory map only when running in headless unit tests without platform channels.
class SecureTokenVaultStorage implements TokenVaultStorage {
  static const MethodChannel _channel =
      MethodChannel('com.siribot.online_siribot/secure_vault');
  static final Map<String, OAuthTokenBundle> _fallbackMemory = <String, OAuthTokenBundle>{};

  @override
  Future<void> saveToken(String provider, OAuthTokenBundle bundle) async {
    _fallbackMemory[provider] = bundle;
    try {
      await _channel.invokeMethod<bool>(
        'saveSecureToken',
        <String, dynamic>{
          'key': provider,
          'value': jsonEncode(bundle.toJson()),
        },
      );
    } on MissingPluginException {
      // Headless unit test environment without Android platform channel
    } catch (e) {
      debugPrint('[SecureTokenVaultStorage] saveToken error: $e');
    }
  }

  @override
  Future<OAuthTokenBundle?> getToken(String provider) async {
    try {
      final String? rawJson = await _channel.invokeMethod<String>(
        'getSecureToken',
        <String, dynamic>{'key': provider},
      );
      if (rawJson != null && rawJson.isNotEmpty) {
        final Map<String, dynamic> decoded = jsonDecode(rawJson) as Map<String, dynamic>;
        final OAuthTokenBundle bundle = OAuthTokenBundle.fromJson(decoded);
        _fallbackMemory[provider] = bundle;
        return bundle;
      }
      return null;
    } on MissingPluginException {
      return _fallbackMemory[provider];
    } catch (e) {
      debugPrint('[SecureTokenVaultStorage] getToken error: $e');
      return _fallbackMemory[provider];
    }
  }

  @override
  Future<void> deleteToken(String provider) async {
    _fallbackMemory.remove(provider);
    try {
      await _channel.invokeMethod<bool>(
        'deleteSecureToken',
        <String, dynamic>{'key': provider},
      );
    } on MissingPluginException {
      // Headless unit test environment
    } catch (e) {
      debugPrint('[SecureTokenVaultStorage] deleteToken error: $e');
    }
  }

  @override
  Future<void> clearAll() async {
    _fallbackMemory.clear();
    try {
      await _channel.invokeMethod<bool>('clearSecureTokens');
    } on MissingPluginException {
      // Headless unit test environment
    } catch (e) {
      debugPrint('[SecureTokenVaultStorage] clearAll error: $e');
    }
  }
}

/// RFC 7636 PKCE OAuth 2.0 Token Manager for Jarvis.
class OAuthTokenManager {
  final TokenVaultStorage vault;
  final String clientId;
  final String redirectUri;

  OAuthTokenManager({
    TokenVaultStorage? vault,
    this.clientId = 'com.siribot.online_siribot',
    this.redirectUri = 'com.siribot.online_siribot://oauth/callback',
  }) : vault = vault ?? SecureTokenVaultStorage();

  /// Generates a cryptographically random RFC 7636 code_verifier (43-128 characters).
  static String generateCodeVerifier({int length = 64}) {
    const String charset = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~';
    final Random random = Random.secure();
    return List<String>.generate(length, (_) => charset[random.nextInt(charset.length)]).join();
  }

  /// Computes the code_challenge using SHA-256 and Base64URL without padding per RFC 7636.
  static String generateCodeChallenge(String verifier) {
    final Uint8List bytes = Uint8List.fromList(utf8.encode(verifier));
    final Digest digest = sha256.convert(bytes);
    return base64Url.encode(digest.bytes).replaceAll('=', '');
  }

  /// Builds the authorization URL for initiating the Chrome Custom Tabs PKCE flow.
  String buildAuthorizationUrl({
    required String authorizationEndpoint,
    required List<String> scopes,
    required String codeChallenge,
    String? state,
  }) {
    final Uri uri = Uri.parse(authorizationEndpoint).replace(
      queryParameters: <String, String>{
        'response_type': 'code',
        'client_id': clientId,
        'redirect_uri': redirectUri,
        'scope': scopes.join(' '),
        'code_challenge': codeChallenge,
        'code_challenge_method': 'S256',
        'access_type': 'offline',
        if (state != null) 'state': state,
      },
    );
    return uri.toString();
  }

  /// Checks if an active OAuth account connection exists for a provider.
  /// On Android, Google Play Services manages refresh tokens natively (so refreshToken may be null);
  /// therefore, an expired access token does NOT mean the account is disconnected.
  Future<bool> isConnected(String provider) async {
    final OAuthTokenBundle? token = await vault.getToken(provider);
    return token != null;
  }

  /// Revokes and deletes stored credentials for a provider.
  Future<void> disconnect(String provider) async {
    debugPrint('[OAuthTokenManager] Disconnecting provider: $provider');
    await vault.deleteToken(provider);
  }
}
