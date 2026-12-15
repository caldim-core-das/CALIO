import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../features/integration/oauth/oauth_token_manager.dart';

class AuthUser {
  final String userId;
  final String name;
  final String email;
  final String role;

  const AuthUser({
    required this.userId,
    required this.name,
    required this.email,
    this.role = 'user',
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'user_id': userId,
        'name': name,
        'email': email,
        'role': role,
      };

  factory AuthUser.fromJson(Map<String, dynamic> json) => AuthUser(
        userId: json['user_id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        email: json['email'] as String? ?? '',
        role: json['role'] as String? ?? 'user',
      );
}

class AuthException implements Exception {
  final String message;
  final int? statusCode;

  const AuthException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

class EmailVerificationRequiredException extends AuthException {
  final String emailMasked;

  const EmailVerificationRequiredException(
    super.message, {
    required this.emailMasked,
  }) : super(statusCode: 403);
}

class AccountLinkRequiredException extends AuthException {
  final String emailMasked;

  const AccountLinkRequiredException(
    super.message, {
    required this.emailMasked,
  }) : super(statusCode: 409);
}

class GoogleAuthOutcome {
  final AuthUser? user;
  final VerificationChallenge? verificationChallenge;

  const GoogleAuthOutcome._({
    this.user,
    this.verificationChallenge,
  });

  bool get requiresVerification => verificationChallenge != null;

  factory GoogleAuthOutcome.authenticated(AuthUser user) =>
      GoogleAuthOutcome._(user: user);

  factory GoogleAuthOutcome.verificationRequired(VerificationChallenge challenge) =>
      GoogleAuthOutcome._(verificationChallenge: challenge);
}

class VerificationChallenge {
  final bool verificationRequired;
  final String emailMasked;
  final int expiresIn;
  final int cooldownSeconds;
  final String message;

  const VerificationChallenge({
    required this.verificationRequired,
    required this.emailMasked,
    required this.expiresIn,
    required this.cooldownSeconds,
    required this.message,
  });

  factory VerificationChallenge.fromJson(Map<String, dynamic> json) =>
      VerificationChallenge(
        verificationRequired: json['verification_required'] as bool? ?? true,
        emailMasked: json['email_masked'] as String? ?? '',
        expiresIn: (json['expires_in'] as num?)?.toInt() ?? 600,
        cooldownSeconds: (json['cooldown_seconds'] as num?)?.toInt() ?? 60,
        message: json['message'] as String? ?? '',
      );
}

/// Manages mandatory user registration, login, session restoration, refresh
/// rotation, and logout using Android Keystore-backed [SecureTokenVaultStorage].
class AuthService extends ChangeNotifier {
  AuthService._internal({
    TokenVaultStorage? tokenVault,
    HttpClient? httpClient,
    List<String>? defaultBaseUrls,
    this.sessionStorageKey = 'calio_user_session',
    Future<Map<String, dynamic>> Function(
      String path,
      Map<String, dynamic> body,
      String? bearerToken,
    )? postJsonOverride,
  })  : _tokenVault = tokenVault ?? SecureTokenVaultStorage(),
        _httpClient =
            httpClient ?? (HttpClient()..connectionTimeout = const Duration(seconds: 6)),
        _defaultBaseUrls = defaultBaseUrls ??
            const <String>[
              if (kDebugMode) 'http://127.0.0.1:8000' else 'https://144.24.6.169',
            ],
        _postJsonOverride = postJsonOverride;

  factory AuthService({
    TokenVaultStorage? tokenVault,
    HttpClient? httpClient,
    List<String>? defaultBaseUrls,
    String sessionStorageKey = 'calio_user_session',
    @visibleForTesting
    Future<Map<String, dynamic>> Function(
      String path,
      Map<String, dynamic> body,
      String? bearerToken,
    )? postJsonOverride,
  }) {
    return AuthService._internal(
      tokenVault: tokenVault,
      httpClient: httpClient,
      defaultBaseUrls: defaultBaseUrls,
      sessionStorageKey: sessionStorageKey,
      postJsonOverride: postJsonOverride,
    );
  }

  static final AuthService instance = AuthService._internal();

  final TokenVaultStorage _tokenVault;
  final HttpClient _httpClient;
  final List<String> _defaultBaseUrls;
  final String sessionStorageKey;
  final Future<Map<String, dynamic>> Function(
    String path,
    Map<String, dynamic> body,
    String? bearerToken,
  )? _postJsonOverride;

  AuthUser? _currentUser;
  String? _accessToken;
  String? _refreshToken;
  DateTime? _accessExpiresAt;
  Future<String?>? _refreshInFlight;

  AuthUser? get currentUser => _currentUser;
  bool get isAuthenticated => _currentUser != null && _refreshToken != null;

  /// Restores a previously persisted session from [SecureTokenVaultStorage].
  /// Returns `true` if a valid (or successfully refreshed) session is active.
  Future<bool> restoreSession() async {
    OAuthTokenBundle? stored;
    try {
      stored = await _tokenVault.getToken(sessionStorageKey);
    } on MissingPluginException {
      return false;
    } catch (e) {
      debugPrint('[AuthService] restoreSession storage error: $e');
      return false;
    }

    if (stored == null) {
      _currentUser = null;
      _accessToken = null;
      _refreshToken = null;
      _accessExpiresAt = null;
      return false;
    }

    if (stored.accessToken.trim().isEmpty ||
        (stored.refreshToken?.trim().isEmpty ?? true)) {
      await _clearLocalState(notify: false);
      return false;
    }

    final AuthUser? parsedUser = _decodeUserFromBundle(stored);
    if (parsedUser == null || parsedUser.userId.isEmpty) {
      await _clearLocalState(notify: false);
      return false;
    }

    _currentUser = parsedUser;
    _accessToken = stored.accessToken.trim();
    _refreshToken = stored.refreshToken!.trim();
    _accessExpiresAt = stored.expiresAt;

    if (!_isAccessExpired()) {
      notifyListeners();
      return true;
    }

    final String? refreshed = await getValidAccessToken(forceRefresh: true);
    return refreshed != null && refreshed.isNotEmpty;
  }

  Future<VerificationChallenge> register({
    required String name,
    required String email,
    required String password,
  }) async {
    final Map<String, dynamic> data = await _postJson(
      '/api/v1/auth/register',
      body: <String, dynamic>{
        'name': name.trim(),
        'email': email.trim(),
        'password': password,
      },
    );
    return VerificationChallenge.fromJson(data);
  }

  Future<AuthUser> verifyEmail({
    required String email,
    required String otp,
  }) async {
    final Map<String, dynamic> data = await _postJson(
      '/api/v1/auth/verify-email',
      body: <String, dynamic>{
        'email': email.trim(),
        'otp': otp.trim(),
      },
    );
    return _applySessionPayload(data);
  }

  Future<VerificationChallenge> resendVerification({
    required String email,
  }) async {
    final Map<String, dynamic> data = await _postJson(
      '/api/v1/auth/resend-verification',
      body: <String, dynamic>{
        'email': email.trim(),
      },
    );
    return VerificationChallenge.fromJson(data);
  }

  Future<AuthUser> login({
    required String email,
    required String password,
  }) async {
    final Map<String, dynamic> data = await _postJson(
      '/api/v1/auth/login',
      body: <String, dynamic>{
        'email': email.trim(),
        'password': password,
      },
    );
    return _applySessionPayload(data);
  }

  Future<GoogleAuthOutcome> signInWithGoogle({
    required String idToken,
    String mode = 'auto',
  }) async {
    final Map<String, dynamic> data = await _postJson(
      '/api/v1/auth/google',
      body: <String, dynamic>{
        'id_token': idToken.trim(),
        'mode': mode,
      },
    );
    if (data['verification_required'] == true) {
      return GoogleAuthOutcome.verificationRequired(
        VerificationChallenge.fromJson(data),
      );
    }
    final AuthUser user = await _applySessionPayload(data);
    return GoogleAuthOutcome.authenticated(user);
  }

  Future<AuthUser> linkGoogleAccount({
    required String idToken,
  }) async {
    final String? access = await getValidAccessToken();
    if (access == null || access.isEmpty) {
      throw const AuthException('Please sign in first to link your Google account.');
    }
    final Map<String, dynamic> data = await _postJson(
      '/api/v1/auth/google/link',
      body: <String, dynamic>{'id_token': idToken.trim()},
      bearerToken: access,
    );
    return AuthUser.fromJson(data);
  }

  /// Returns a valid Bearer access token, automatically rotating the refresh
  /// token when the access token is expired or [forceRefresh] is requested.
  /// Clears the local session and returns `null` if the refresh session is revoked/expired.
  Future<String?> getValidAccessToken({bool forceRefresh = false}) async {
    if (!forceRefresh && _accessToken != null && !_isAccessExpired()) {
      return _accessToken;
    }

    if (_refreshToken == null || _refreshToken!.isEmpty) {
      final bool restored = await restoreSession();
      if (!restored) return null;
      if (!forceRefresh && _accessToken != null && !_isAccessExpired()) {
        return _accessToken;
      }
    }

    return _refreshInFlight ??= _refreshAccessToken().whenComplete(() {
      _refreshInFlight = null;
    });
  }

  Future<void> logout() async {
    final String? refresh = _refreshToken;
    final String? access = _accessToken;
    await _clearLocalState(notify: true);
    try {
      await _tokenVault.deleteToken('gmail:default_user');
    } on MissingPluginException {
      // Headless unit test environment
    } catch (e) {
      debugPrint('[AuthService] clear Gmail token error (ignored): $e');
    }

    if (refresh == null && access == null) return;
    try {
      await _postJson(
        '/api/v1/auth/logout',
        body: <String, dynamic>{
          if (refresh != null && refresh.isNotEmpty) 'refresh_token': refresh,
        },
        bearerToken: access,
      );
    } catch (e) {
      debugPrint('[AuthService] logout server revoke error (ignored): $e');
    }
  }

  Future<String?> _refreshAccessToken() async {
    final String? refresh = _refreshToken;
    if (refresh == null || refresh.isEmpty) return null;

    try {
      final Map<String, dynamic> data = await _postJson(
        '/api/v1/auth/refresh',
        body: <String, dynamic>{'refresh_token': refresh},
      );
      await _applySessionPayload(data);
      return _accessToken;
    } on AuthException catch (e) {
      if (e.statusCode == 401 || e.statusCode == 403) {
        await _clearLocalState(notify: true);
      }
      return null;
    } catch (e) {
      debugPrint('[AuthService] refresh error: $e');
      return null;
    }
  }

  Future<AuthUser> _applySessionPayload(Map<String, dynamic> data) async {
    final String access = (data['access_token'] as String? ?? '').trim();
    final String refresh = (data['refresh_token'] as String? ?? '').trim();
    final int expiresIn = (data['expires_in'] as num?)?.toInt() ?? 900;
    final Map<String, dynamic> userJson =
        (data['user'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    final AuthUser user = AuthUser.fromJson(userJson);

    if (access.isEmpty || refresh.isEmpty || user.userId.isEmpty) {
      throw const AuthException('Invalid authentication response from server.');
    }

    final DateTime expiresAt = DateTime.now().add(Duration(seconds: expiresIn));
    _currentUser = user;
    _accessToken = access;
    _refreshToken = refresh;
    _accessExpiresAt = expiresAt;

    final OAuthTokenBundle bundle = OAuthTokenBundle(
      provider: sessionStorageKey,
      accessToken: access,
      refreshToken: refresh,
      expiresAt: expiresAt,
      userEmail: user.email,
      scopes: <String>[jsonEncode(user.toJson())],
    );
    await _tokenVault.saveToken(sessionStorageKey, bundle);
    notifyListeners();
    return user;
  }

  Future<void> _clearLocalState({required bool notify}) async {
    _currentUser = null;
    _accessToken = null;
    _refreshToken = null;
    _accessExpiresAt = null;
    try {
      await _tokenVault.deleteToken(sessionStorageKey);
    } on MissingPluginException {
      // Headless unit test environment
    } catch (e) {
      debugPrint('[AuthService] clearLocalState error: $e');
    }
    if (notify) {
      notifyListeners();
    }
  }

  bool _isAccessExpired() {
    if (_accessToken == null || _accessToken!.isEmpty) return true;
    final DateTime? exp = _accessExpiresAt ?? _extractJwtExpiry(_accessToken!);
    if (exp == null) return true;
    return DateTime.now().isAfter(exp.subtract(const Duration(seconds: 60)));
  }

  AuthUser? _decodeUserFromBundle(OAuthTokenBundle bundle) {
    if (bundle.scopes.isNotEmpty) {
      try {
        final Map<String, dynamic> decoded =
            jsonDecode(bundle.scopes.first) as Map<String, dynamic>;
        return AuthUser.fromJson(decoded);
      } catch (_) {}
    }
    return _extractUserFromJwt(bundle.accessToken);
  }

  AuthUser? _extractUserFromJwt(String jwt) {
    try {
      final List<String> parts = jwt.split('.');
      if (parts.length != 3) return null;
      final String normalized = base64Url.normalize(parts[1]);
      final Map<String, dynamic> payload =
          jsonDecode(utf8.decode(base64Url.decode(normalized)))
              as Map<String, dynamic>;
      final String sub = payload['sub'] as String? ?? '';
      if (sub.isEmpty) return null;
      return AuthUser(
        userId: sub,
        name: payload['name'] as String? ?? 'CALIO User',
        email: payload['email'] as String? ?? '',
        role: payload['role'] as String? ?? 'user',
      );
    } catch (_) {
      return null;
    }
  }

  DateTime? _extractJwtExpiry(String jwt) {
    try {
      final List<String> parts = jwt.split('.');
      if (parts.length != 3) return null;
      final String normalized = base64Url.normalize(parts[1]);
      final Map<String, dynamic> payload =
          jsonDecode(utf8.decode(base64Url.decode(normalized)))
              as Map<String, dynamic>;
      final int? exp = (payload['exp'] as num?)?.toInt();
      if (exp == null) return null;
      return DateTime.fromMillisecondsSinceEpoch(exp * 1000, isUtc: true).toLocal();
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> _postJson(
    String path, {
    required Map<String, dynamic> body,
    String? bearerToken,
  }) async {
    if (_postJsonOverride != null) {
      return _postJsonOverride(path, body, bearerToken);
    }
    Object? lastNetworkError;
    for (final String base in _defaultBaseUrls) {
      try {
        final Uri uri = Uri.parse('$base$path');
        final HttpClientRequest req =
            await _httpClient.postUrl(uri).timeout(const Duration(seconds: 6));
        req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        if (bearerToken != null && bearerToken.isNotEmpty) {
          req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
        }
        req.add(utf8.encode(jsonEncode(body)));
        final HttpClientResponse res =
            await req.close().timeout(const Duration(seconds: 8));
        final String raw = await res.transform(utf8.decoder).join();
        final Map<String, dynamic> decoded = raw.isNotEmpty
            ? (jsonDecode(raw) as Map<String, dynamic>)
            : <String, dynamic>{};

        if (res.statusCode >= 200 && res.statusCode < 300) {
          return decoded;
        }

        final String detail = _extractErrorMessage(decoded, res.statusCode);
        if (res.statusCode == 403 && decoded['verification_required'] == true) {
          throw EmailVerificationRequiredException(
            detail,
            emailMasked: decoded['email_masked'] as String? ?? '',
          );
        }
        if (res.statusCode == 409 && decoded['account_link_required'] == true) {
          throw AccountLinkRequiredException(
            detail,
            emailMasked: decoded['email_masked'] as String? ?? '',
          );
        }
        throw AuthException(detail, statusCode: res.statusCode);
      } on AuthException {
        rethrow;
      } catch (e) {
        lastNetworkError = e;
        debugPrint('[AuthService] Request failed on $base$path: $e');
      }
    }
    throw AuthException(
      'Unable to reach CALIO server. Check your internet connection. ($lastNetworkError)',
    );
  }

  String _extractErrorMessage(Map<String, dynamic> decoded, int statusCode) {
    final dynamic detail = decoded['detail'];
    if (detail is String && detail.trim().isNotEmpty) {
      return detail.trim();
    }
    if (detail is List && detail.isNotEmpty) {
      final dynamic first = detail.first;
      if (first is Map && first['msg'] is String) {
        return first['msg'] as String;
      }
    }
    return 'Authentication failed (HTTP $statusCode).';
  }
}
