import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../../../integration/oauth/oauth_token_manager.dart';
import '../../domain/models/email_draft.dart';
import '../../domain/services/email_provider_interface.dart';

/// Architecture-ready implementation of [EmailProviderInterface] for Microsoft Graph API.
/// Scoped to Microsoft Graph permissions: `Mail.ReadWrite`, `Mail.Send`.
/// Note: Marked as 'Architecture-Ready' until end-to-end Microsoft account tests are performed.
class OutlookProvider implements EmailProviderInterface {
  final OAuthTokenManager tokenManager;
  final HttpClient _httpClient;
  static const String providerId = 'outlook';
  static const String graphBaseUrl = 'https://graph.microsoft.com/v1.0/me';

  OutlookProvider({
    OAuthTokenManager? tokenManager,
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
        email: bundle.userEmail ?? 'user@outlook.com',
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
          scopes: const <String>['Mail.ReadWrite', 'Mail.Send'],
          userEmail: credentials['user_email'] as String?,
        );
        await tokenManager.vault.saveToken('$providerId:$userId', bundle);
        return EmailOperationResult.success(
          operation: 'connect_account',
          message: 'Connected Outlook account successfully (${bundle.userEmail ?? "default"}).',
        );
      }
      return EmailOperationResult.failure(
        operation: 'connect_account',
        message: 'No credentials provided for Outlook connection.',
        errorCode: 'MISSING_CREDENTIALS',
      );
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'connect_account',
        message: 'Failed to connect Outlook account: $e',
        errorCode: 'AUTH_FAILED',
      );
    }
  }

  @override
  Future<EmailOperationResult> disconnectAccount(String userId, String email) async {
    await tokenManager.vault.deleteToken('$providerId:$userId');
    return EmailOperationResult.success(
      operation: 'disconnect_account',
      message: 'Disconnected Outlook account $email.',
    );
  }

  Future<String?> _getValidAccessToken(String userId) async {
    final OAuthTokenBundle? bundle = await tokenManager.vault.getToken('$providerId:$userId');
    if (bundle == null) return null;
    return bundle.accessToken;
  }

  @override
  Future<EmailOperationResult> createDraft(EmailAccount account, EmailDraft draft) async {
    final String? token = await _getValidAccessToken(account.userId);
    if (token == null) {
      return EmailOperationResult.failure(
        operation: 'create_draft',
        message: 'Outlook account is not connected.',
        errorCode: 'UNAUTHORIZED',
      );
    }

    final Uri uri = Uri.parse('$graphBaseUrl/messages');
    try {
      final HttpClientRequest req = await _httpClient.postUrl(uri);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');

      final Map<String, dynamic> payload = <String, dynamic>{
        'subject': draft.subject,
        'body': <String, dynamic>{
          'contentType': 'Text',
          'content': draft.body,
        },
        'toRecipients': <Map<String, dynamic>>[
          <String, dynamic>{
            'emailAddress': <String, dynamic>{'address': draft.recipient},
          },
        ],
        'isDraft': true,
      };

      req.write(jsonEncode(payload));
      final HttpClientResponse res = await req.close();
      final String responseBody = await res.transform(utf8.decoder).join();
      final Map<String, dynamic> json = responseBody.isNotEmpty ? jsonDecode(responseBody) as Map<String, dynamic> : <String, dynamic>{};

      if (res.statusCode == 201) {
        final String draftId = json['id'] as String? ?? '';
        final EmailDraft verified = draft.copyWith(
          id: draftId,
          provider: providerId,
          accountEmail: account.email,
          verificationStatus: 'verified',
        );
        return EmailOperationResult.success(
          operation: 'create_draft',
          draft: verified,
          providerDraftId: draftId,
          message: 'Created Outlook draft successfully (ID: $draftId).',
          rawResponse: json,
        );
      } else {
        return EmailOperationResult.failure(
          operation: 'create_draft',
          message: 'Outlook API error (${res.statusCode}): $responseBody',
          errorCode: 'HTTP_${res.statusCode}',
          rawResponse: json,
        );
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'create_draft',
        message: 'Network error communicating with Microsoft Graph: $e',
        errorCode: 'NETWORK_ERROR',
      );
    }
  }

  @override
  Future<EmailOperationResult> getDraft(EmailAccount account, String draftId) async {
    final String? token = await _getValidAccessToken(account.userId);
    if (token == null) {
      return EmailOperationResult.failure(
        operation: 'get_draft',
        message: 'Outlook account is not connected.',
        errorCode: 'UNAUTHORIZED',
      );
    }

    final Uri uri = Uri.parse('$graphBaseUrl/messages/$draftId');
    try {
      final HttpClientRequest req = await _httpClient.getUrl(uri);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');

      final HttpClientResponse res = await req.close();
      final String responseBody = await res.transform(utf8.decoder).join();
      final Map<String, dynamic> json = responseBody.isNotEmpty ? jsonDecode(responseBody) as Map<String, dynamic> : <String, dynamic>{};

      if (res.statusCode == 200) {
        final List<dynamic>? toList = json['toRecipients'] as List<dynamic>?;
        final String to = (toList != null && toList.isNotEmpty)
            ? (toList.first['emailAddress']?['address'] as String? ?? '')
            : '';
        final String subject = json['subject'] as String? ?? '';
        final String body = json['body']?['content'] as String? ?? '';

        final EmailDraft draft = EmailDraft(
          id: draftId,
          provider: providerId,
          accountEmail: account.email,
          userId: account.userId,
          recipient: to,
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
          message: 'Retrieved Outlook draft $draftId.',
          rawResponse: json,
        );
      } else {
        return EmailOperationResult.failure(
          operation: 'get_draft',
          message: 'Outlook API error (${res.statusCode}): $responseBody',
          errorCode: 'HTTP_${res.statusCode}',
          rawResponse: json,
        );
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'get_draft',
        message: 'Network error retrieving Outlook draft: $e',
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
    final String? token = await _getValidAccessToken(account.userId);
    if (token == null) {
      return EmailOperationResult.failure(
        operation: 'update_draft',
        message: 'Outlook account is not connected.',
        errorCode: 'UNAUTHORIZED',
      );
    }

    final Uri uri = Uri.parse('$graphBaseUrl/messages/$draftId');
    try {
      final HttpClientRequest req = await _httpClient.patchUrl(uri);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');

      final Map<String, dynamic> payload = <String, dynamic>{
        'subject': updatedDraft.subject,
        'body': <String, dynamic>{
          'contentType': 'Text',
          'content': updatedDraft.body,
        },
        if (updatedDraft.recipient.isNotEmpty)
          'toRecipients': <Map<String, dynamic>>[
            <String, dynamic>{
              'emailAddress': <String, dynamic>{'address': updatedDraft.recipient},
            },
          ],
      };

      req.write(jsonEncode(payload));
      final HttpClientResponse res = await req.close();
      final String responseBody = await res.transform(utf8.decoder).join();
      final Map<String, dynamic> json = responseBody.isNotEmpty ? jsonDecode(responseBody) as Map<String, dynamic> : <String, dynamic>{};

      if (res.statusCode == 200) {
        final EmailDraft verified = updatedDraft.copyWith(
          id: draftId,
          provider: providerId,
          accountEmail: account.email,
          verificationStatus: 'verified',
          updatedAt: DateTime.now(),
        );

        return EmailOperationResult.success(
          operation: 'update_draft',
          draft: verified,
          providerDraftId: draftId,
          message: 'Updated Outlook draft $draftId successfully.',
          rawResponse: json,
        );
      } else {
        return EmailOperationResult.failure(
          operation: 'update_draft',
          message: 'Outlook API error (${res.statusCode}): $responseBody',
          errorCode: 'HTTP_${res.statusCode}',
          rawResponse: json,
        );
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'update_draft',
        message: 'Network error updating Outlook draft: $e',
        errorCode: 'NETWORK_ERROR',
      );
    }
  }

  @override
  Future<EmailOperationResult> deleteDraft(EmailAccount account, String draftId) async {
    final String? token = await _getValidAccessToken(account.userId);
    if (token == null) {
      return EmailOperationResult.failure(
        operation: 'delete_draft',
        message: 'Outlook account is not connected.',
        errorCode: 'UNAUTHORIZED',
      );
    }

    final Uri uri = Uri.parse('$graphBaseUrl/messages/$draftId');
    try {
      final HttpClientRequest req = await _httpClient.deleteUrl(uri);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');

      final HttpClientResponse res = await req.close();
      if (res.statusCode == 204 || res.statusCode == 200) {
        return EmailOperationResult.success(
          operation: 'delete_draft',
          providerDraftId: draftId,
          message: 'Deleted Outlook draft $draftId successfully.',
        );
      } else {
        final String responseBody = await res.transform(utf8.decoder).join();
        return EmailOperationResult.failure(
          operation: 'delete_draft',
          message: 'Failed to delete Outlook draft: $responseBody',
          errorCode: 'HTTP_${res.statusCode}',
        );
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'delete_draft',
        message: 'Network error deleting Outlook draft: $e',
        errorCode: 'NETWORK_ERROR',
      );
    }
  }

  @override
  Future<EmailOperationResult> sendDraft(EmailAccount account, String draftId) async {
    final String? token = await _getValidAccessToken(account.userId);
    if (token == null) {
      return EmailOperationResult.failure(
        operation: 'send_draft',
        message: 'Outlook account is not connected.',
        errorCode: 'UNAUTHORIZED',
      );
    }

    final Uri uri = Uri.parse('$graphBaseUrl/messages/$draftId/send');
    try {
      final HttpClientRequest req = await _httpClient.postUrl(uri);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');

      final HttpClientResponse res = await req.close();
      if (res.statusCode == 202 || res.statusCode == 200) {
        return EmailOperationResult.success(
          operation: 'send_draft',
          providerDraftId: draftId,
          message: 'Sent Outlook draft $draftId successfully.',
        );
      } else {
        final String responseBody = await res.transform(utf8.decoder).join();
        return EmailOperationResult.failure(
          operation: 'send_draft',
          message: 'Failed to send Outlook draft: $responseBody',
          errorCode: 'HTTP_${res.statusCode}',
        );
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'send_draft',
        message: 'Network error sending Outlook draft: $e',
        errorCode: 'NETWORK_ERROR',
      );
    }
  }

  @override
  Future<EmailOperationResult> listDrafts(EmailAccount account, {int maxResults = 10}) async {
    final String? token = await _getValidAccessToken(account.userId);
    if (token == null) {
      return EmailOperationResult.failure(
        operation: 'list_drafts',
        message: 'Outlook account is not connected.',
        errorCode: 'UNAUTHORIZED',
      );
    }

    final Uri uri = Uri.parse('$graphBaseUrl/mailFolders/Drafts/messages?\$top=$maxResults');
    try {
      final HttpClientRequest req = await _httpClient.getUrl(uri);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');

      final HttpClientResponse res = await req.close();
      final String responseBody = await res.transform(utf8.decoder).join();
      final Map<String, dynamic> json = responseBody.isNotEmpty ? jsonDecode(responseBody) as Map<String, dynamic> : <String, dynamic>{};

      if (res.statusCode == 200) {
        final List<dynamic> raw = (json['value'] as List<dynamic>?) ?? <dynamic>[];
        final List<EmailDraft> drafts = <EmailDraft>[];
        for (final dynamic item in raw) {
          final String id = item['id'] as String? ?? '';
          if (id.isNotEmpty) {
            drafts.add(EmailDraft(
              id: id,
              provider: providerId,
              accountEmail: account.email,
              userId: account.userId,
              recipient: '',
              subject: item['subject'] as String? ?? '',
              body: '',
              createdAt: DateTime.now(),
              updatedAt: DateTime.now(),
            ));
          }
        }
        return EmailOperationResult.success(
          operation: 'list_drafts',
          drafts: drafts,
          message: 'Found ${drafts.length} Outlook drafts.',
          rawResponse: json,
        );
      } else {
        return EmailOperationResult.failure(
          operation: 'list_drafts',
          message: 'Outlook API error listing drafts: $responseBody',
          errorCode: 'HTTP_${res.statusCode}',
        );
      }
    } catch (e) {
      return EmailOperationResult.failure(
        operation: 'list_drafts',
        message: 'Network error listing Outlook drafts: $e',
        errorCode: 'NETWORK_ERROR',
      );
    }
  }
}
