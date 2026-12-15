import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../../features/integration/oauth/oauth_token_manager.dart';
import 'auth_service.dart';

class GoogleIdentityCancelledException extends AuthException {
  const GoogleIdentityCancelledException([
    super.message = 'Google sign-in was cancelled.',
  ]);
}

class GoogleIdentityResult {
  final String idToken;
  final String email;

  const GoogleIdentityResult({
    required this.idToken,
    required this.email,
  });
}

/// Handles native Google identity sign-in (ID token only, no Gmail/Drive scopes)
/// for CALIO account registration and login.
class GoogleIdentityService {
  GoogleIdentityService({
    String? serverClientId,
    Future<GoogleIdentityResult> Function()? signInOverride,
    TokenVaultStorage? tokenVault,
  })  : _serverClientId = (serverClientId ?? _envServerClientId).trim(),
        _signInOverride = signInOverride,
        _tokenVault = tokenVault;

  static const String _envServerClientId = String.fromEnvironment(
    'GOOGLE_SERVER_CLIENT_ID',
    defaultValue: '',
  );

  static const List<String> _gmailScopes = <String>[
    'https://www.googleapis.com/auth/gmail.compose',
  ];

  static final GoogleIdentityService instance = GoogleIdentityService();

  static Future<void>? _initFuture;
  static String? _initializedServerClientId;

  final String _serverClientId;
  final Future<GoogleIdentityResult> Function()? _signInOverride;
  final TokenVaultStorage? _tokenVault;
  GoogleSignInAccount? _lastAccount;

  Future<void> _ensureInitialized() async {
    if (_serverClientId.isEmpty) {
      throw const AuthException(
        'Google sign-in is not configured for this build.',
      );
    }

    if (_initFuture != null && _initializedServerClientId == _serverClientId) {
      await _initFuture;
      return;
    }

    _initializedServerClientId = _serverClientId;
    _initFuture = GoogleSignIn.instance.initialize(
      serverClientId: _serverClientId,
    );
    try {
      await _initFuture;
    } catch (e) {
      _initFuture = null;
      _initializedServerClientId = null;
      debugPrint('[GoogleIdentityService] initialize failed: $e');
      throw const AuthException(
        'Google sign-in is not configured for this device.',
      );
    }
  }

  Future<GoogleIdentityResult> authenticateForIdToken() async {
    if (_signInOverride != null) {
      return _signInOverride();
    }

    await _ensureInitialized();

    try {
      final GoogleSignInAccount account =
          await GoogleSignIn.instance.authenticate();
      _lastAccount = account;
      final String? idToken = account.authentication.idToken?.trim();
      if (idToken == null || idToken.isEmpty) {
        throw const AuthException(
          'Google did not return an ID token. Check your Web OAuth client configuration.',
        );
      }
      return GoogleIdentityResult(
        idToken: idToken,
        email: account.email.trim(),
      );
    } on AuthException {
      rethrow;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled ||
          e.code == GoogleSignInExceptionCode.interrupted) {
        throw const GoogleIdentityCancelledException();
      }
      if (e.code == GoogleSignInExceptionCode.clientConfigurationError) {
        throw const AuthException(
          'Google sign-in is not configured for this app build.',
        );
      }
      debugPrint('[GoogleIdentityService] GoogleSignInException: ${e.code}');
      throw const AuthException(
        'Unable to sign in with Google right now. Please try again.',
      );
    } catch (e) {
      debugPrint('[GoogleIdentityService] Unexpected error: $e');
      throw const AuthException(
        'Unable to sign in with Google right now. Please try again.',
      );
    }
  }

  /// Automatically authorizes Gmail compose access using the already-authenticated
  /// Google account so users do not have to connect Gmail separately.
  /// Failures (e.g. user skips Gmail permission or non-Gmail account) never block login.
  Future<void> autoConnectGmail({String userId = 'default_user'}) async {
    if (_signInOverride != null) return;
    final GoogleSignInAccount? account = _lastAccount;
    if (account == null) return;

    try {
      final GoogleSignInClientAuthorization authz =
          await account.authorizationClient.authorizeScopes(_gmailScopes);
      final TokenVaultStorage vault = _tokenVault ?? SecureTokenVaultStorage();
      await vault.saveToken(
        'gmail:$userId',
        OAuthTokenBundle(
          provider: 'gmail',
          accessToken: authz.accessToken,
          refreshToken: null,
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          userEmail: account.email.trim(),
          scopes: _gmailScopes,
        ),
      );
      debugPrint('[GoogleIdentityService] Auto-connected Gmail for ${account.email}');
    } on MissingPluginException {
      // Headless unit test environment
    } catch (e) {
      debugPrint('[GoogleIdentityService] Auto-connect Gmail skipped: $e');
    }
  }
}
