import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:online_siribot/features/email/data/providers/gmail_provider.dart';
import 'package:online_siribot/features/email/domain/models/email_draft.dart';
import 'package:online_siribot/features/email/domain/services/email_authorization_manager.dart';
import 'package:online_siribot/features/email/domain/services/email_provider_interface.dart';
import 'package:online_siribot/features/email/domain/services/universal_email_manager.dart';
import 'package:online_siribot/features/email/presentation/screens/connected_accounts_screen.dart';
import 'package:online_siribot/features/integration/oauth/google_auth_service.dart';
import 'package:online_siribot/features/integration/oauth/oauth_token_manager.dart';

/// Test mock adapter for Google Sign-In simulating device behavior.
class MockGoogleAuthAdapter implements GoogleAuthPlatformAdapter {
  bool initialized = false;
  String? initializedClientId;
  String? initializedServerClientId;
  bool shouldFailAuth = false;
  bool userCancelled = false;
  int authCallCount = 0;
  int silentRefreshCount = 0;
  String currentAccessToken = 'initial_valid_mock_token_123';
  String currentEmail = 'testuser@gmail.com';

  @override
  Future<void> initialize({String? clientId, String? serverClientId}) async {
    initialized = true;
    initializedClientId = clientId;
    initializedServerClientId = serverClientId;
  }

  @override
  Future<GoogleAuthResult?> authenticate({required List<String> scopes}) async {
    authCallCount++;
    if (userCancelled) return null;
    if (shouldFailAuth) throw Exception('Google Play Services auth failure');
    return GoogleAuthResult(
      email: currentEmail,
      displayName: 'Test User',
      accessToken: currentAccessToken,
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    );
  }

  @override
  Future<String?> authorizeScopesSilently({required List<String> scopes, String? email}) async {
    silentRefreshCount++;
    currentAccessToken = 'refreshed_fresh_token_456';
    return currentAccessToken;
  }

  @override
  Future<void> clearToken({required String accessToken}) async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<void> disconnect() async {
    currentAccessToken = '';
  }
}

/// Mock HttpClient for simulating Gmail REST API responses.
class MockGmailHttpClient implements HttpClient {
  int requestCount = 0;
  int statusCodeToReturn = 200;
  Map<String, dynamic> responseJsonToReturn = <String, dynamic>{};
  String lastMethod = '';
  Uri? lastUri;
  String? lastAuthHeader;
  String? lastRequestBody;

  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    lastMethod = 'POST';
    lastUri = url;
    return _createMockRequest();
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    lastMethod = 'GET';
    lastUri = url;
    return _createMockRequest();
  }

  @override
  Future<HttpClientRequest> putUrl(Uri url) async {
    lastMethod = 'PUT';
    lastUri = url;
    return _createMockRequest();
  }

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) async {
    lastMethod = 'DELETE';
    lastUri = url;
    return _createMockRequest();
  }

  HttpClientRequest _createMockRequest() {
    requestCount++;
    return _MockHttpRequest(this);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpRequest implements HttpClientRequest {
  final MockGmailHttpClient client;
  final HttpHeaders _headers = _MockHttpHeaders();
  final StringBuffer _bodyBuffer = StringBuffer();

  _MockHttpRequest(this.client);

  @override
  HttpHeaders get headers => _headers;

  @override
  void write(Object? obj) {
    _bodyBuffer.write(obj);
  }

  @override
  Future<HttpClientResponse> close() async {
    client.lastAuthHeader = _headers.value(HttpHeaders.authorizationHeader);
    client.lastRequestBody = _bodyBuffer.toString();
    return _MockHttpResponse(client.statusCodeToReturn, jsonEncode(client.responseJsonToReturn));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpHeaders implements HttpHeaders {
  final Map<String, String> _headers = <String, String>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _headers[name.toLowerCase()] = value.toString();
  }

  @override
  String? value(String name) => _headers[name.toLowerCase()];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpResponse implements HttpClientResponse {
  @override
  final int statusCode;
  final String _responseBody;

  _MockHttpResponse(this.statusCode, this._responseBody);

  @override
  Stream<S> transform<S>(StreamTransformer<List<int>, S> streamTransformer) {
    return Stream<List<int>>.value(utf8.encode(_responseBody)).transform(streamTransformer);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Jarvis Google OAuth & Gmail API Integration Tests', () {
    late TokenVaultStorage vault;
    late OAuthTokenManager tokenManager;
    late MockGoogleAuthAdapter mockAdapter;
    late GoogleAuthService authService;
    late MockGmailHttpClient mockHttp;
    late GmailProvider gmailProvider;
    late UniversalEmailManager emailManager;

    setUp(() {
      InMemoryTokenVaultStorage.resetShared();
      vault = InMemoryTokenVaultStorage();
      tokenManager = OAuthTokenManager(vault: vault);
      mockAdapter = MockGoogleAuthAdapter();
      authService = GoogleAuthService(
        tokenManager: tokenManager,
        adapter: mockAdapter,
        serverClientId: 'mock_server_client_id_web_123.apps.googleusercontent.com',
      );
      mockHttp = MockGmailHttpClient();
      gmailProvider = GmailProvider(
        tokenManager: tokenManager,
        googleAuthService: authService,
        httpClient: mockHttp,
      );
      final EmailAuthorizationManager authManager = EmailAuthorizationManager(
        tokenManager: tokenManager,
        googleAuthService: authService,
      );
      emailManager = UniversalEmailManager(
        authManager: authManager,
        initialProviders: <EmailProviderInterface>[gmailProvider],
      );
    });

    test('1. Android Client ID, Web Server Client ID, and Scope configuration verification', () {
      expect(
        GoogleAuthService.defaultAndroidClientId,
        equals('459000628275-6evhanmdij13mvtpffr4csd6cm435m35.apps.googleusercontent.com'),
      );
      expect(
        GoogleAuthService.defaultServerClientId,
        equals('459000628275-q4tlmilk5vpsto2k12hrclju5fvpc08l.apps.googleusercontent.com'),
      );
      expect(
        GoogleAuthService.defaultGmailComposeScope,
        equals('https://www.googleapis.com/auth/gmail.compose'),
      );
      expect(GmailProvider.composeScope, equals('https://www.googleapis.com/auth/gmail.compose'));
    });

    test('2. Google Sign-In authentication lifecycle and TokenVault persistence', () async {
      expect(await authService.isConnected('user_1'), isFalse);

      final OAuthTokenBundle? bundle = await authService.signIn(userId: 'user_1');
      expect(bundle, isNotNull);
      expect(bundle!.accessToken, equals('initial_valid_mock_token_123'));
      expect(bundle.userEmail, equals('testuser@gmail.com'));
      expect(bundle.scopes, contains('https://www.googleapis.com/auth/gmail.compose'));

      // Check vault persistence
      expect(await authService.isConnected('user_1'), isTrue);
      expect(await authService.getConnectedEmail('user_1'), equals('testuser@gmail.com'));

      // Disconnect lifecycle
      await authService.disconnect(userId: 'user_1');
      expect(await authService.isConnected('user_1'), isFalse);
      expect(await vault.getToken('gmail:user_1'), isNull);
    });

    test('3. Google Sign-In user cancellation handling', () async {
      mockAdapter.userCancelled = true;
      final OAuthTokenBundle? bundle = await authService.signIn(userId: 'user_cancelled');
      expect(bundle, isNull);
      expect(await authService.isConnected('user_cancelled'), isFalse);
    });

    test('4. Automatic token refresh when token is expired or force-refreshed', () async {
      // Store an expired token
      final OAuthTokenBundle expiredBundle = OAuthTokenBundle(
        provider: 'gmail',
        accessToken: 'expired_old_token',
        expiresAt: DateTime.now().subtract(const Duration(minutes: 5)),
        userEmail: 'testuser@gmail.com',
      );
      await vault.saveToken('gmail:refresh_user', expiredBundle);

      expect(expiredBundle.isExpired, isTrue);

      final String? freshToken = await authService.getValidAccessToken(userId: 'refresh_user');
      expect(freshToken, equals('refreshed_fresh_token_456'));
      expect(mockAdapter.silentRefreshCount, equals(1));

      final OAuthTokenBundle? updatedBundle = await vault.getToken('gmail:refresh_user');
      expect(updatedBundle?.accessToken, equals('refreshed_fresh_token_456'));
      expect(updatedBundle?.isExpired, isFalse);
    });

    test('5. GmailProvider createDraft uses RFC 2822 and verifies draft creation', () async {
      await authService.signIn(userId: 'user_test');

      mockHttp.statusCodeToReturn = 200;
      mockHttp.responseJsonToReturn = <String, dynamic>{
        'id': 'draft_created_999',
        'message': <String, dynamic>{'id': 'msg_888'},
      };

      final EmailAccount account = EmailAccount(
        email: 'testuser@gmail.com',
        provider: 'gmail',
        userId: 'user_test',
        connectedAt: DateTime.now(),
      );

      final EmailDraft draftToCreate = EmailDraft(
        id: '',
        provider: 'gmail',
        accountEmail: 'testuser@gmail.com',
        userId: 'user_test',
        recipient: 'manager@example.com',
        cc: const <String>['cc@example.com'],
        bcc: const <String>['bcc@example.com'],
        subject: 'Weekly Status',
        body: 'Project is on track.',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );

      final EmailOperationResult result = await gmailProvider.createDraft(account, draftToCreate);

      expect(result.isSuccess, isTrue);
      expect(result.providerDraftId, equals('draft_created_999'));
      expect(result.draft?.verificationStatus, equals('verified'));
      expect(mockHttp.lastMethod, equals('POST'));
      expect(mockHttp.lastUri.toString(), equals('https://gmail.googleapis.com/gmail/v1/users/me/drafts'));
      expect(mockHttp.lastAuthHeader, equals('Bearer initial_valid_mock_token_123'));
      expect(mockHttp.lastRequestBody, contains('"raw":'));
    });

    test('6. GmailProvider getDraft retrieves and decodes RFC 2822 payload', () async {
      await authService.signIn(userId: 'user_test');

      final String encodedBody = GmailProvider.encodeRfc2822(
        to: 'boss@example.com',
        subject: 'Q4 Review',
        body: 'Here is the Q4 review content.',
      );

      mockHttp.statusCodeToReturn = 200;
      mockHttp.responseJsonToReturn = <String, dynamic>{
        'id': 'draft_retrieved_123',
        'message': <String, dynamic>{
          'id': 'msg_123',
          'payload': <String, dynamic>{
            'headers': <dynamic>[
              <String, dynamic>{'name': 'To', 'value': 'boss@example.com'},
              <String, dynamic>{'name': 'Subject', 'value': 'Q4 Review'},
            ],
            'body': <String, dynamic>{
              'data': encodedBody,
            },
          },
        },
      };

      final EmailAccount account = EmailAccount(
        email: 'testuser@gmail.com',
        provider: 'gmail',
        userId: 'user_test',
        connectedAt: DateTime.now(),
      );

      final EmailOperationResult result = await gmailProvider.getDraft(account, 'draft_retrieved_123');

      expect(result.isSuccess, isTrue);
      expect(result.draft?.recipient, equals('boss@example.com'));
      expect(result.draft?.subject, equals('Q4 Review'));
      expect(result.draft?.body, contains('Here is the Q4 review content.'));
    });

    test('7. GmailProvider updateDraft preserves untouched fields and updates provider', () async {
      await authService.signIn(userId: 'user_test');

      mockHttp.statusCodeToReturn = 200;
      mockHttp.responseJsonToReturn = <String, dynamic>{
        'id': 'draft_updated_456',
        'message': <String, dynamic>{'id': 'msg_456'},
      };

      final EmailAccount account = EmailAccount(
        email: 'testuser@gmail.com',
        provider: 'gmail',
        userId: 'user_test',
        connectedAt: DateTime.now(),
      );

      final EmailDraft draftToUpdate = EmailDraft(
        id: 'draft_updated_456',
        provider: 'gmail',
        accountEmail: 'testuser@gmail.com',
        userId: 'user_test',
        recipient: 'manager@example.com',
        subject: 'Updated Subject',
        body: 'Updated Body content.',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );

      final EmailOperationResult result = await gmailProvider.updateDraft(account, 'draft_updated_456', draftToUpdate);

      expect(result.isSuccess, isTrue);
      expect(result.draft?.id, equals('draft_updated_456'));
      expect(result.draft?.subject, equals('Updated Subject'));
      expect(mockHttp.lastMethod, equals('PUT'));
      expect(mockHttp.lastUri.toString(), equals('https://gmail.googleapis.com/gmail/v1/users/me/drafts/draft_updated_456'));
    });

    test('8. Automatic 401 retry with silent token refresh', () async {
      await authService.signIn(userId: 'user_test');

      // First call returns 401 Unauthorized
      mockHttp.statusCodeToReturn = 401;
      mockHttp.responseJsonToReturn = <String, dynamic>{
        'error': <String, dynamic>{'message': 'Invalid Credentials'},
      };

      final EmailAccount account = EmailAccount(
        email: 'testuser@gmail.com',
        provider: 'gmail',
        userId: 'user_test',
        connectedAt: DateTime.now(),
      );

      final EmailOperationResult result = await gmailProvider.deleteDraft(account, 'draft_to_delete');

      // The provider attempted silent refresh
      expect(mockAdapter.silentRefreshCount, equals(1));
      expect(result.isSuccess, isFalse);
    });

    test('9. HTTP 403 Forbidden maps to clear permission error', () async {
      await authService.signIn(userId: 'user_test');

      mockHttp.statusCodeToReturn = 403;
      mockHttp.responseJsonToReturn = <String, dynamic>{
        'error': <String, dynamic>{'message': 'Access Not Configured'},
      };

      final EmailAccount account = EmailAccount(
        email: 'testuser@gmail.com',
        provider: 'gmail',
        userId: 'user_test',
        connectedAt: DateTime.now(),
      );

      final EmailOperationResult result = await gmailProvider.getDraft(account, 'draft_forbidden');
      expect(result.isSuccess, isFalse);
      expect(result.errorCode, equals('FORBIDDEN'));
      expect(result.message, contains('gmail.compose scope is granted'));
    });

    testWidgets('10. ConnectedAccountsScreen renders connection state and triggers actions', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ConnectedAccountsScreen(
            emailManager: emailManager,
            userId: 'user_ui',
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Initially not connected
      expect(find.text('Google / Gmail'), findsOneWidget);
      expect(find.text('Not connected'), findsOneWidget);
      expect(find.text('Connect Google Account'), findsOneWidget);

      // Tap connect
      await tester.tap(find.text('Connect Google Account'));
      await tester.pumpAndSettle();

      // Now connected
      expect(find.text('Connected'), findsOneWidget);
      expect(find.text('testuser@gmail.com'), findsOneWidget);
      expect(find.text('Disconnect'), findsOneWidget);

      // Tap disconnect -> shows confirmation dialog
      await tester.tap(find.text('Disconnect'));
      await tester.pumpAndSettle();

      expect(find.text('Disconnect Gmail?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
      await tester.pumpAndSettle();

      // Disconnected
      expect(find.text('Not connected'), findsOneWidget);
    });

    test('11. Google Sign-In requires serverClientId on Android Credential Manager', () async {
      final GoogleAuthService unconfiguredService = GoogleAuthService(
        tokenManager: tokenManager,
        adapter: mockAdapter,
        serverClientId: '',
      );
      expect(
        () => unconfiguredService.signIn(userId: 'test_user'),
        throwsA(isA<GoogleSignInException>()),
      );
    });
  });
}
