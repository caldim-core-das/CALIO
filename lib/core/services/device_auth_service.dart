import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../features/integration/oauth/oauth_token_manager.dart';

/// Silently provisions and caches an anonymous per-device JWT token from the
/// backend so each phone has isolated server memories and rate limits without
/// requiring a user login screen.
class DeviceAuthService {
  DeviceAuthService._internal({
    TokenVaultStorage? tokenVault,
    HttpClient? httpClient,
    List<String>? defaultBaseUrls,
    this.backendTokenKey = 'siribot_backend_api',
  })  : _tokenVault = tokenVault ?? SecureTokenVaultStorage(),
        _httpClient =
            httpClient ?? (HttpClient()..connectionTimeout = const Duration(seconds: 4)),
        _defaultBaseUrls = defaultBaseUrls ??
            const <String>[
              'http://127.0.0.1:8000',
              'http://192.168.1.138:8000',
              'http://10.26.145.59:8000',
            ];

  factory DeviceAuthService({
    TokenVaultStorage? tokenVault,
    HttpClient? httpClient,
    List<String>? defaultBaseUrls,
    String backendTokenKey = 'siribot_backend_api',
  }) {
    return DeviceAuthService._internal(
      tokenVault: tokenVault,
      httpClient: httpClient,
      defaultBaseUrls: defaultBaseUrls,
      backendTokenKey: backendTokenKey,
    );
  }

  static final DeviceAuthService instance = DeviceAuthService._internal();

  final TokenVaultStorage _tokenVault;
  final HttpClient _httpClient;
  final List<String> _defaultBaseUrls;
  final String backendTokenKey;

  Future<String?>? _inFlight;
  String? _cachedInMemoryToken;

  /// Returns a valid per-device Bearer JWT, registering a new anonymous device
  /// with the backend if none is stored yet. Returns `null` if offline or in
  /// headless test environments without platform storage/network.
  Future<String?> ensureDeviceToken({
    List<String>? backendBaseUrls,
    bool forceRefresh = false,
  }) {
    if (!forceRefresh &&
        _cachedInMemoryToken != null &&
        !_isJwtExpired(_cachedInMemoryToken!)) {
      return Future<String?>.value(_cachedInMemoryToken);
    }

    return _inFlight ??= _ensureInternal(
      backendBaseUrls: backendBaseUrls ?? _defaultBaseUrls,
      forceRefresh: forceRefresh,
    ).whenComplete(() {
      _inFlight = null;
    });
  }

  Future<String?> _ensureInternal({
    required List<String> backendBaseUrls,
    required bool forceRefresh,
  }) async {
    OAuthTokenBundle? existing;
    try {
      existing = await _tokenVault.getToken(backendTokenKey);
    } on MissingPluginException {
      return null;
    } catch (e) {
      debugPrint('[DeviceAuthService] Storage read error: $e');
    }

    final bool hasValidExisting = existing != null &&
        existing.accessToken.trim().isNotEmpty &&
        !existing.isExpired &&
        !_isJwtExpired(existing.accessToken);

    if (hasValidExisting && !forceRefresh) {
      final bool expiringSoon = existing.expiresAt != null &&
          existing.expiresAt!.difference(DateTime.now()) <
              const Duration(hours: 24);
      if (!expiringSoon) {
        _cachedInMemoryToken = existing.accessToken.trim();
        return _cachedInMemoryToken;
      }
      // Try proactive refresh to keep the same device_id
      final String? refreshed = await _requestToken(
        backendBaseUrls: backendBaseUrls,
        path: '/api/v1/auth/device/refresh',
        bearerForRefresh: existing.accessToken.trim(),
      );
      if (refreshed != null) return refreshed;
      _cachedInMemoryToken = existing.accessToken.trim();
      return _cachedInMemoryToken;
    }

    if (forceRefresh && hasValidExisting) {
      final String? refreshed = await _requestToken(
        backendBaseUrls: backendBaseUrls,
        path: '/api/v1/auth/device/refresh',
        bearerForRefresh: existing.accessToken.trim(),
      );
      if (refreshed != null) return refreshed;
    }

    return _requestToken(
      backendBaseUrls: backendBaseUrls,
      path: '/api/v1/auth/device',
    );
  }

  Future<String?> _requestToken({
    required List<String> backendBaseUrls,
    required String path,
    String? bearerForRefresh,
  }) async {
    for (final String base in backendBaseUrls) {
      try {
        final Uri uri = Uri.parse('$base$path');
        final HttpClientRequest req = await _httpClient
            .postUrl(uri)
            .timeout(const Duration(seconds: 4));
        req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        if (bearerForRefresh != null && bearerForRefresh.isNotEmpty) {
          req.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer $bearerForRefresh',
          );
        }
        final HttpClientResponse res =
            await req.close().timeout(const Duration(seconds: 4));
        final String body = await res.transform(utf8.decoder).join();
        if (res.statusCode == 200 || res.statusCode == 201) {
          final dynamic decoded = jsonDecode(body);
          if (decoded is Map<String, dynamic>) {
            final String? token = decoded['access_token'] as String?;
            final int expiresIn =
                (decoded['expires_in'] as num?)?.toInt() ?? (30 * 24 * 3600);
            if (token != null && token.trim().isNotEmpty) {
              final String cleaned = token.trim();
              _cachedInMemoryToken = cleaned;
              try {
                await _tokenVault.saveToken(
                  backendTokenKey,
                  OAuthTokenBundle(
                    provider: backendTokenKey,
                    accessToken: cleaned,
                    expiresAt: DateTime.now().add(Duration(seconds: expiresIn)),
                  ),
                );
              } catch (_) {}
              debugPrint(
                '[DeviceAuthService] Active device token ready (device_id=${decoded['device_id']})',
              );
              return cleaned;
            }
          }
        }
      } catch (e) {
        debugPrint('[DeviceAuthService] Failed $path on $base: $e');
      }
    }
    return null;
  }

  static bool _isJwtExpired(String token) {
    try {
      final List<String> parts = token.split('.');
      if (parts.length != 3) return false;
      final String normalized = base64Url.normalize(parts[1]);
      final dynamic payload = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (payload is! Map<String, dynamic>) return false;
      final dynamic exp = payload['exp'];
      if (exp is! num) return false;
      final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      return nowSec >= exp.toInt();
    } catch (_) {
      return false;
    }
  }
}
