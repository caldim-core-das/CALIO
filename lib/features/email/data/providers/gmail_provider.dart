import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../../../integration/oauth/google_auth_service.dart';
import '../../../integration/oauth/oauth_token_manager.dart';
import '../../domain/models/email_draft.dart';
import '../../domain/services/email_provider_interface.dart';

class _HttpResult {
  final int statusCode;
  final String body;
  final Map<String, dynamic> json;

  const _HttpResult({
    required this.statusCode,
    required this.body,
    required this.json,
  });
}

/// Implementation of [EmailProviderInterface] for Google Gmail REST API v1.
/// Implements RFC 2822 MIME message formatting, base64url encoding,
/// automatic 401 token refresh, and same-draft update semantics.
class GmailProvider implements EmailProviderInterface {
  final OAuthTokenManager tokenManager;
  final GoogleAuthService? googleAuthService;
  final HttpClient _httpClient;
  static const String providerId = 'gmail';
  static const String composeScope = 'https://www.googleapis.com/auth/gmail.compose';
  static const String baseUrl = 'https://gmail.googleapis.com/gmail/v1/users/me';

  GmailProvider({
    OAuthTokenManager? tokenManager,
    this.googleAuthService,
    HttpClient? httpClient,
  })  : tokenManager = tokenManager ?? OAuthTokenManager(),
        _httpClient = httpClient ?? (HttpClient()..connectionTimeout = const Duration(seconds: 15));

  @override
  String get providerName => providerId;

  @override
  Future<bool> isConnected(String userId) async {
    return await tokenManager.isConnected('$providerId:$userId');
  }

  @override
  Future<List<EmailAccount>> getConnectedAccounts(String userId) async {
    final OAuthTokenBundle? bundle = await tokenManager.vault.getToken('$providerId:$userId');
    if (bundle == null) return const <EmailAccount>[];

    return <EmailAccount>[
      EmailAccount(
        email: bundle.userEmail ?? 'user@gmail.com',
        provider: providerId,
        userId: userId,
        isPrimary: true,
        connectedAt: bundle.expiresAt.subtract(const Duration(hours: 1)),
      ),
    ];
  }

  @override
  Future<EmailOperationResult> connectAccount(
    String userId, {
    Map<String, dynamic>? credentials,
  }) async {
    try {
      if (credentials != null && credentials.containsKey('access_token')) {
        final OAuthTokenBundle bundle = OAuthTokenBundle(
          provider: providerId,
          accessToken: credentials['access_token'] as String,
          refreshToken: credentials['refresh_token'] as String?,
          expiresAt: DateTime.now().add(Duration(seconds: credentials['expires_in'] as int? ?? 3600)),
          scopes: const <String>[composeScope],
          userEmail: credentials['user_email'] as String?,
        );
        await tokenManager.vault.saveToken('$providerId:$userId', bundle);
        return EmailOperationResult.success(
          operation: 'connect_account',
          message: 'Connected Gmail account successfully (${bundle.userEmail ?? "default"}).',
        );
      } else if (googleAuthService != null) {
        final OAuthTokenBundle? bundle = await googleAuthService!.signIn(userId: userId);
        if (bundle != null) {
          await tokenManager.vault.saveToken('$providerId:$userId', bundle);
          return EmailOperationResult.success(
            operation: 'connect_account',
            message: 'Connected Gmail account successfully (${bundle.userEmail ?? "default"}).',
          );
        }
        return EmailOperationResult.failure(
          operation: 'connect_account',
          message: 'Google Sign-In was cancelled or failed.',
          errorCode: 'SIGN_IN_CANCELLED',
        );
      }
      return EmailOperationResult.failure(
        operation: 'connect_account',
        message: 'No valid OAuth credentials provided for Gmail connection.',
        errorCode: 'MISSING_CREDENTIALS',
      );
    } catch (e) {
      final String lower = e.toString().toLowerCase();
      if (lower.contains('canceled') || lower.contains('cancelled')) {
        return EmailOperationResult.failure(
          operation: 'connect_account',
          message: 'Google sign-in was cancelled.',
          errorCode: 'SIGN_IN_CANCELLED',
        );
      }
      if (lower.contains('network') || lower.contains('socket') || lower.contains('timeout')) {
        return EmailOperationResult.failure(
          operation: 'connect_account',
          message: 'Unable to connect right now. Please check your internet connection and try again.',
          errorCode: 'NETWORK_ERROR',
        );
      }
      return EmailOperationResult.failure(
        operation: 'connect_account',
        message: 'Unable to connect your Google account right now. Please try again.',
        errorCode: 'AUTH_FAILED',
      );
    }
  }

  @override
  Future<EmailOperationResult> disconnectAccount(String userId, String email) async {
    if (googleAuthService != null) {
      await googleAuthService!.disconnect(userId: userId);
    } else {
      await tokenManager.vault.deleteToken('$providerId:$userId');
    }
    return EmailOperationResult.success(
      operation: 'disconnect_account',
      message: 'Disconnected Gmail account $email.',
    );
  }

  /// Encodes email fields into an RFC 2822 MIME message string and Base64URL encodes it.
  static String encodeRfc2822({
    required String to,
    List<String> cc = const <String>[],
    List<String> bcc = const <String>[],
    required String subject,
    required String body,
  }) {
    final StringBuffer buffer = StringBuffer();
    buffer.writeln('To: $to');
    if (cc.isNotEmpty) {
      buffer.writeln('Cc: ${cc.join(", ")}');
    }
    if (bcc.isNotEmpty) {
      buffer.writeln('Bcc: ${bcc.join(", ")}');
    }
    buffer.writeln('Subject: $subject');
    buffer.writeln('Content-Type: text/plain; charset="utf-8"');
    buffer.writeln('Content-Transfer-Encoding: 8bit');
    buffer.writeln();
    buffer.write(body);

    final List<int> bytes = utf8.encode(buffer.toString());
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Decodes base64url content back to UTF-8 text.
  static String decodeBase64Url(String input) {
    try {
      String normalized = input.replaceAll('-', '+').replaceAll('_', '/');
      while (normalized.length % 4 != 0) {
        normalized += '=';
      }
      return utf8.decode(base64.decode(normalized));
    } catch (_) {
      return '';
    }
  }

  Future<String?> _getValidAccessToken(String userId, {bool forceRefresh = false}) async {
    if (googleAuthService != null) {
      return await googleAuthService!.getValidAccessToken(userId: userId, forceRefresh: forceRefresh);
    }
    final OAuthTokenBundle? bundle = await tokenManager.vault.getToken('$providerId:$userId');
    if (bundle == null) return null;
    return bundle.accessToken;
  }

  Future<_HttpResult> _executeHttpRequest({
    required String method,
    required Uri uri,
    required String token,
    Map<String, dynamic>? jsonPayload,
  }) async {
    final HttpClientRequest req = method == 'POST'
        ? await _httpClient.postUrl(uri)
        : method == 'PUT'
            ? await _httpClient.putUrl(uri)
            : method == 'DELETE'
                ? await _httpClient.deleteUrl(uri)
                : await _httpClient.getUrl(uri);

    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    if (jsonPayload != null) {
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      req.write(jsonEncode(jsonPayload));
    }

    final HttpClientResponse res = await req.close();
    final String responseBody = await res.transform(utf8.decoder).join();
    final Map<String, dynamic> json = responseBody.isNotEmpty
        ? (jsonDecode(responseBody) as Map<String, dynamic>? ?? <String, dynamic>{})
        : <String, dynamic>{};

    return _HttpResult(statusCode: res.statusCode, body: responseBody, json: json);
  }

  Future<_HttpResult> _sendWithAuthRetry({
    required String userId,
    required String method,
    required Uri uri,
    Map<String, dynamic>? jsonPayload,
  }) async {
    String? token;
    try {
      token = await _getValidAccessToken(userId);
    } on AuthRevokedException catch (e) {
      return _HttpResult(
        statusCode: 401,
        body: '{"error": {"message": "${e.message}"}}',
        json: <String, dynamic>{
          'error': <String, dynamic>{'message': e.message}
        },
      );
    } on AuthTemporarilyUnavailableException catch (e) {
      return _HttpResult(
        statusCode: 503,
        body: '{"error": {"message": "${e.message}"}}',
        json: <String, dynamic>{
          'error': <String, dynamic>{'message': e.message}
        },
      );
    }
    if (token == null) {
      return const _HttpResult(
        statusCode: 401,
        body: '{"error": {"message": "Gmail account is not connected or token expired."}}',
        json: <String, dynamic>{
          'error': <String, dynamic>{'message': 'Gmail account is not connected or token expired.'}
        },
      );
    }

    _HttpResult result = await _executeHttpRequest(
      method: method,
      uri: uri,
      token: token,
      jsonPayload: jsonPayload,
    );

    // If 401, attempt silent token refresh once
    if (result.statusCode == 401 && googleAuthService != null) {
      debugPrint('[GmailProvider] HTTP 401 received. Attempting silent token refresh...');
      try {
        final String? freshToken = await _getValidAccessToken(userId, forceRefresh: true);
        if (freshToken != null && freshToken.isNotEmpty && freshToken != token) {
          debugPrint('[GmailProvider] Token refreshed successfully. Retrying request...');
          result = await _executeHttpRequest(
            method: method,
            uri: uri,
            token: freshToken,
            jsonPayload: jsonPayload,
          );
        }
      } on AuthRevokedException catch (e) {
        return _HttpResult(
          statusCode: 401,
          body: '{"error": {"message": "${e.message}"}}',
          json: <String, dynamic>{
            'error': <String, dynamic>{'message': e.message}
          },
        );
      } on AuthTemporarilyUnavailableException catch (e) {
        return _HttpResult(
          statusCode: 503,
          body: '{"error": {"message": "${e.message}"}}',
          json: <String, dynamic>{
            'error': <String, dynamic>{'message': e.message}
          },
        );
      }
    }

    return result;
  }

  EmailOperationResult _mapHttpError(String operation, _HttpResult result) {
    final String errorDetail = result.json['error']?['message'] as String? ?? result.body;
    if (result.statusCode == 401) {
      return EmailOperationResult.failure(
        operation: operation,
        message: 'Gmail authorization has expired or was revoked. Please reconnect your Google account.',
        errorCode: 'UNAUTHORIZED',
        rawResponse: result.json,
      );
    } else if (result.statusCode == 403) {
      return EmailOperationResult.failure(
        operation: operation,
        message: 'Gmail permission denied ($errorDetail). Please ensure gmail.compose scope is granted in your Google consent screen.',
        errorCode: 'FORBIDDEN',
        rawResponse: result.json,
      );
    } else if (result.statusCode == 429) {
      return EmailOperationResult.failure(
        operation: operation,
        message: 'Gmail rate limit reached. Please wait a moment and try again.',
        errorCode: 'RATE_LIMIT_EXCEEDED',
        rawResponse: result.json,
      );
    } else {
      return EmailOperationResult.failure(
        operation: operation,
        message: 'Gmail API error (${result.statusCode}): $errorDetail',
        errorCode: 'HTTP_${result.statusCode}',
        rawResponse: result.json,
      );
    }
  }

  @override
  Future<EmailOperationResult> createDraft(EmailAccount account, EmailDraft draft) async {
    final String raw = encodeRfc2822(
      to: draft.recipient,
      cc: draft.cc,
      bcc: draft.bcc,
      subject: draft.subject,
      body: draft.body,
    );

    final Uri uri = Uri.parse('$baseUrl/drafts');
    try {
      final _HttpResult res = await _sendWithAuthRetry(
        userId: account.userId,
        method: 'POST',
        uri: uri,
        jsonPayload: <String, dynamic>{
          'message': <String, dynamic>{'raw': raw},
        },
      );

      if (res.statusCode == 200 || res.statusCode == 201) {
        final String draftId = res.json['id'] as String? ?? '';
        final String? messageId = (res.json['message'] as Map<String, dynamic>?)?['id'] as String?;
        final EmailDraft verifiedDraft = draft.copyWith(
          id: draftId,
          messageId: messageId,
          provider: providerId,
          accountEmail: account.email,
          verificationStatus: 'verified',
          updatedAt: DateTime.now(),
        );

        return EmailOperationResult.success(
          operation: 'create_draft',
          draft: verifiedDraft,
          providerDraftId: draftId,
          message: 'Created Gmail draft successfully (ID: $draftId).',
          rawResponse: res.json,
        );
      } else {
        return _mapHttpError('create_draft', res);
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'create_draft',
        message: 'Network error communicating with Gmail: $e',
        errorCode: 'NETWORK_ERROR',
      );
    }
  }

  @override
  Future<EmailOperationResult> getDraft(EmailAccount account, String draftId) async {
    final Uri uri = Uri.parse('$baseUrl/drafts/$draftId?format=full');
    try {
      final _HttpResult res = await _sendWithAuthRetry(
        userId: account.userId,
        method: 'GET',
        uri: uri,
      );

      if (res.statusCode == 200) {
        final Map<String, dynamic>? message = res.json['message'] as Map<String, dynamic>?;
        final Map<String, dynamic>? payload = message?['payload'] as Map<String, dynamic>?;
        final List<dynamic>? headers = payload?['headers'] as List<dynamic>?;

        String to = '';
        String subject = '';
        final List<String> cc = <String>[];
        final List<String> bcc = <String>[];

        if (headers != null) {
          for (final dynamic h in headers) {
            final String name = (h['name'] as String? ?? '').toLowerCase();
            final String val = h['value'] as String? ?? '';
            if (name == 'to') to = val;
            if (name == 'subject') subject = val;
            if (name == 'cc') cc.addAll(val.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty));
            if (name == 'bcc') bcc.addAll(val.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty));
          }
        }

        String body = '';
        final String? rawData = payload?['body']?['data'] as String?;
        if (rawData != null && rawData.isNotEmpty) {
          body = decodeBase64Url(rawData);
        } else if (message?['snippet'] != null) {
          body = message!['snippet'] as String;
        }

        final EmailDraft draft = EmailDraft(
          id: draftId,
          messageId: message?['id'] as String?,
          provider: providerId,
          accountEmail: account.email,
          userId: account.userId,
          recipient: to,
          cc: cc,
          bcc: bcc,
          subject: subject,
          body: body,
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
          verificationStatus: 'verified',
        );

        return EmailOperationResult.success(
          operation: 'get_draft',
          draft: draft,
          providerDraftId: draftId,
          message: 'Retrieved Gmail draft $draftId.',
          rawResponse: res.json,
        );
      } else {
        return _mapHttpError('get_draft', res);
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'get_draft',
        message: 'Network error retrieving Gmail draft: $e',
        errorCode: 'NETWORK_ERROR',
      );
    }
  }

  @override
  Future<EmailOperationResult> updateDraft(
    EmailAccount account,
    String draftId,
    EmailDraft updatedDraft,
  ) async {
    final String raw = encodeRfc2822(
      to: updatedDraft.recipient,
      cc: updatedDraft.cc,
      bcc: updatedDraft.bcc,
      subject: updatedDraft.subject,
      body: updatedDraft.body,
    );

    final Uri uri = Uri.parse('$baseUrl/drafts/$draftId');
    try {
      final _HttpResult res = await _sendWithAuthRetry(
        userId: account.userId,
        method: 'PUT',
        uri: uri,
        jsonPayload: <String, dynamic>{
          'id': draftId,
          'message': <String, dynamic>{'raw': raw},
        },
      );

      if (res.statusCode == 200) {
        final String updatedId = res.json['id'] as String? ?? draftId;
        final String? messageId = (res.json['message'] as Map<String, dynamic>?)?['id'] as String?;

        final EmailDraft verified = updatedDraft.copyWith(
          id: updatedId,
          messageId: messageId,
          provider: providerId,
          accountEmail: account.email,
          verificationStatus: 'verified',
          updatedAt: DateTime.now(),
        );

        return EmailOperationResult.success(
          operation: 'update_draft',
          draft: verified,
          providerDraftId: updatedId,
          message: 'Updated Gmail draft $updatedId successfully.',
          rawResponse: res.json,
        );
      } else {
        return _mapHttpError('update_draft', res);
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'update_draft',
        message: 'Network error updating Gmail draft: $e',
        errorCode: 'NETWORK_ERROR',
      );
    }
  }

  @override
  Future<EmailOperationResult> deleteDraft(EmailAccount account, String draftId) async {
    final Uri uri = Uri.parse('$baseUrl/drafts/$draftId');
    try {
      final _HttpResult res = await _sendWithAuthRetry(
        userId: account.userId,
        method: 'DELETE',
        uri: uri,
      );

      if (res.statusCode == 204 || res.statusCode == 200) {
        return EmailOperationResult.success(
          operation: 'delete_draft',
          providerDraftId: draftId,
          message: 'Deleted Gmail draft $draftId successfully.',
        );
      } else {
        return _mapHttpError('delete_draft', res);
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'delete_draft',
        message: 'Network error deleting Gmail draft: $e',
        errorCode: 'NETWORK_ERROR',
      );
    }
  }

  @override
  Future<EmailOperationResult> sendDraft(EmailAccount account, String draftId) async {
    final Uri uri = Uri.parse('$baseUrl/drafts/send');
    try {
      final _HttpResult res = await _sendWithAuthRetry(
        userId: account.userId,
        method: 'POST',
        uri: uri,
        jsonPayload: <String, dynamic>{
          'id': draftId,
        },
      );

      if (res.statusCode == 200) {
        return EmailOperationResult.success(
          operation: 'send_draft',
          providerDraftId: draftId,
          message: 'Sent Gmail draft $draftId successfully.',
          rawResponse: res.json,
        );
      } else {
        return _mapHttpError('send_draft', res);
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'send_draft',
        message: 'Network error sending Gmail draft: $e',
        errorCode: 'NETWORK_ERROR',
      );
    }
  }

  @override
  Future<EmailOperationResult> listDrafts(EmailAccount account, {int maxResults = 10}) async {
    final Uri uri = Uri.parse('$baseUrl/drafts?maxResults=$maxResults');
    try {
      final _HttpResult res = await _sendWithAuthRetry(
        userId: account.userId,
        method: 'GET',
        uri: uri,
      );

      if (res.statusCode == 200) {
        final List<dynamic> rawDrafts = (res.json['drafts'] as List<dynamic>?) ?? <dynamic>[];
        final List<EmailDraft> drafts = <EmailDraft>[];
        for (final dynamic item in rawDrafts) {
          final String id = item['id'] as String? ?? '';
          if (id.isNotEmpty) {
            drafts.add(EmailDraft(
              id: id,
              provider: providerId,
              accountEmail: account.email,
              userId: account.userId,
              recipient: '',
              subject: '',
              body: '',
              createdAt: DateTime.now(),
              updatedAt: DateTime.now(),
            ));
          }
        }
        return EmailOperationResult.success(
          operation: 'list_drafts',
          drafts: drafts,
          message: 'Found ${drafts.length} drafts.',
          rawResponse: res.json,
        );
      } else {
        return _mapHttpError('list_drafts', res);
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'list_drafts',
        message: 'Network error listing drafts: $e',
        errorCode: 'NETWORK_ERROR',
      );
    }
  }
}
