import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/features/email/domain/services/email_authorization_manager.dart';
import 'package:online_siribot/features/email/domain/services/universal_email_manager.dart';
import 'package:online_siribot/features/email/presentation/screens/connected_accounts_screen.dart';
import 'package:online_siribot/features/integration/oauth/google_auth_service.dart';
import 'package:online_siribot/features/integration/oauth/oauth_token_manager.dart';

/// Persistent simulated storage representing Android Keystore EncryptedSharedPreferences across restarts.
class _SimulatedAndroidKeystoreVault implements TokenVaultStorage {
  final Map<String, String> diskStore;
  _SimulatedAndroidKeystoreVault(this.diskStore);

  @override
  Future<void> saveToken(String provider, OAuthTokenBundle bundle) async {
    diskStore[provider] = bundle.toJson().toString();
    _bundles[provider] = bundle;
  }

  final Map<String, OAuthTokenBundle> _bundles = <String, OAuthTokenBundle>{};

  @override
  Future<OAuthTokenBundle?> getToken(String provider) async {
    return _bundles[provider];
  }

  @override
  Future<void> deleteToken(String provider) async {
    diskStore.remove(provider);
    _bundles.remove(provider);
  }

  @override
  Future<void> clearAll() async {
    diskStore.clear();
    _bundles.clear();
  }
}

class _FakeGoogleAdapter implements GoogleAuthPlatformAdapter {
  bool failWithNetworkError = false;
  bool failWithRevoked = false;
  bool failWithTempApiError = false;
  String silentTokenToReturn = 'fresh_access_token_after_refresh';
  int disconnectCalls = 0;

  @override
  Future<void> initialize({String? clientId, String? serverClientId}) async {}

  @override
  Future<GoogleAuthResult?> authenticate({required List<String> scopes}) async {
    return GoogleAuthResult(
      email: 'rkmanikandan1606@gmail.com',
      displayName: 'Manikandan',
      accessToken: 'initial_access_token',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    );
  }

  @override
  Future<String?> authorizeScopesSilently({required List<String> scopes, String? email}) async {
    if (failWithRevoked) {
      throw const AuthRevokedException('Token revoked by user in Google Account settings.');
    }
    if (failWithNetworkError) {
      throw const AuthTemporarilyUnavailableException('SocketException: Network is unreachable');
    }
    if (failWithTempApiError) {
      throw const AuthTemporarilyUnavailableException('HTTP 503 Service Unavailable');
    }
    return silentTokenToReturn;
  }

  @override
  Future<void> clearToken({required String accessToken}) async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
  }
}

void main() {
  group('Gmail Persistent OAuth Connection Regression Suite', () {
    testWidgets('1. Connect Gmail -> navigate to another screen -> return: still connected',
        (WidgetTester tester) async {
      final Map<String, String> disk = <String, String>{};
      final _SimulatedAndroidKeystoreVault vault = _SimulatedAndroidKeystoreVault(disk);
      final _FakeGoogleAdapter adapter = _FakeGoogleAdapter();
      final OAuthTokenManager tokenManager = OAuthTokenManager(vault: vault);
      final GoogleAuthService authService = GoogleAuthService(tokenManager: tokenManager, adapter: adapter);
      final EmailAuthorizationManager authManager =
          EmailAuthorizationManager(tokenManager: tokenManager, googleAuthService: authService);
      final UniversalEmailManager emailManager = UniversalEmailManager(authManager: authManager);

      await emailManager.connectAccount('default_user', provider: 'gmail');

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (BuildContext context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ConnectedAccountsScreen(emailManager: emailManager),
                    ),
                  );
                },
                child: const Text('Open Connected Accounts'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Connected Accounts'));
      await tester.pumpAndSettle();
      expect(find.text('rkmanikandan1606@gmail.com'), findsOneWidget);
      expect(find.text('Connected'), findsOneWidget);

      // Navigate back and reopen
      Navigator.of(tester.element(find.byType(ConnectedAccountsScreen))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Connected Accounts'));
      await tester.pumpAndSettle();

      expect(find.text('rkmanikandan1606@gmail.com'), findsOneWidget);
      expect(find.text('Connected'), findsOneWidget);
    });

    test('2 & 3. Connect Gmail -> close app / restart device -> reopen: restores connection from persistent vault',
        () async {
      final SecureTokenVaultStorage sharedStore = SecureTokenVaultStorage();
      await sharedStore.clearAll();
      final _FakeGoogleAdapter adapter = _FakeGoogleAdapter();

      // Session 1: User signs in
      final OAuthTokenManager tm1 = OAuthTokenManager(vault: sharedStore);
      final GoogleAuthService auth1 = GoogleAuthService(tokenManager: tm1, adapter: adapter);
      await auth1.signIn(userId: 'default_user');
      expect(await auth1.isConnected('default_user'), isTrue);

      // Session 2: Simulate full app restart / device reboot (new instances reading from persistent vault)
      final OAuthTokenManager tm2 = OAuthTokenManager(vault: SecureTokenVaultStorage());
      final GoogleAuthService auth2 = GoogleAuthService(tokenManager: tm2, adapter: adapter);
      final AuthConnectionState restored = await auth2.restoreConnectionState(userId: 'default_user');

      expect(restored, AuthConnectionState.connected);
      expect(await auth2.getConnectedEmail('default_user'), 'rkmanikandan1606@gmail.com');
    });

    test('4. Access token expires -> silent refresh succeeds -> account remains connected', () async {
      final SecureTokenVaultStorage vault = SecureTokenVaultStorage();
      await vault.clearAll();
      final _FakeGoogleAdapter adapter = _FakeGoogleAdapter();
      final OAuthTokenManager tm = OAuthTokenManager(vault: vault);
      final GoogleAuthService auth = GoogleAuthService(tokenManager: tm, adapter: adapter);

      // Save an already-expired access token with refreshToken == null (Android Play Services model)
      await vault.saveToken(
        'gmail:default_user',
        OAuthTokenBundle(
          provider: 'gmail',
          accessToken: 'expired_token',
          refreshToken: null,
          expiresAt: DateTime.now().subtract(const Duration(minutes: 10)),
          scopes: const <String>[GoogleAuthService.defaultGmailComposeScope],
          userEmail: 'rkmanikandan1606@gmail.com',
        ),
      );

      // Before refresh: still marked connected (never drops to disconnected on expiry)
      expect(await tm.isConnected('gmail:default_user'), isTrue);
      expect(await auth.getConnectionState('default_user'), AuthConnectionState.tokenRefreshRequired);

      // Restore triggers silent refresh
      final AuthConnectionState state = await auth.restoreConnectionState(userId: 'default_user');
      expect(state, AuthConnectionState.connected);
      final String? fresh = await auth.getValidAccessToken(userId: 'default_user');
      expect(fresh, 'fresh_access_token_after_refresh');
    });

    test('5 & 6. Internet disconnects or Gmail API temporarily fails -> account remains connected', () async {
      final SecureTokenVaultStorage vault = SecureTokenVaultStorage();
      await vault.clearAll();
      final _FakeGoogleAdapter adapter = _FakeGoogleAdapter();
      final OAuthTokenManager tm = OAuthTokenManager(vault: vault);
      final GoogleAuthService auth = GoogleAuthService(tokenManager: tm, adapter: adapter);

      await vault.saveToken(
        'gmail:default_user',
        OAuthTokenBundle(
          provider: 'gmail',
          accessToken: 'expired_token',
          refreshToken: null,
          expiresAt: DateTime.now().subtract(const Duration(minutes: 5)),
          scopes: const <String>[GoogleAuthService.defaultGmailComposeScope],
          userEmail: 'rkmanikandan1606@gmail.com',
        ),
      );

      // Simulate offline / network outage
      adapter.failWithNetworkError = true;
      final AuthConnectionState offlineState = await auth.restoreConnectionState(userId: 'default_user');
      expect(offlineState, AuthConnectionState.temporarilyUnavailable);
      expect(await auth.isConnected('default_user'), isTrue);
      expect(await auth.getConnectedEmail('default_user'), 'rkmanikandan1606@gmail.com');

      // Simulate temporary 503 API failure
      adapter.failWithNetworkError = false;
      adapter.failWithTempApiError = true;
      final AuthConnectionState apiErrState = await auth.restoreConnectionState(userId: 'default_user');
      expect(apiErrState, AuthConnectionState.temporarilyUnavailable);
      expect(await auth.isConnected('default_user'), isTrue);

      // Internet/API recovers -> reconnects seamlessly without user sign-in
      adapter.failWithTempApiError = false;
      final AuthConnectionState recoveredState = await auth.restoreConnectionState(userId: 'default_user');
      expect(recoveredState, AuthConnectionState.connected);
    });

    test('7 & 8. Explicit disconnect clears credentials and stays disconnected on reopen', () async {
      final SecureTokenVaultStorage vault = SecureTokenVaultStorage();
      await vault.clearAll();
      final _FakeGoogleAdapter adapter = _FakeGoogleAdapter();
      final OAuthTokenManager tm = OAuthTokenManager(vault: vault);
      final GoogleAuthService auth = GoogleAuthService(tokenManager: tm, adapter: adapter);

      await auth.signIn(userId: 'default_user');
      expect(await auth.isConnected('default_user'), isTrue);

      // Explicit disconnect
      await auth.disconnect(userId: 'default_user');
      expect(adapter.disconnectCalls, 1);
      expect(await auth.isConnected('default_user'), isFalse);

      // Reopen app -> must NOT auto-reconnect
      final OAuthTokenManager tmReopen = OAuthTokenManager(vault: SecureTokenVaultStorage());
      final GoogleAuthService authReopen = GoogleAuthService(tokenManager: tmReopen, adapter: adapter);
      final AuthConnectionState state = await authReopen.restoreConnectionState(userId: 'default_user');
      expect(state, AuthConnectionState.disconnected);
      expect(await authReopen.getConnectedEmail('default_user'), isNull);
    });

    test('9. External Google authorization revocation is detected and requests reconnection', () async {
      final SecureTokenVaultStorage vault = SecureTokenVaultStorage();
      await vault.clearAll();
      final _FakeGoogleAdapter adapter = _FakeGoogleAdapter();
      final OAuthTokenManager tm = OAuthTokenManager(vault: vault);
      final GoogleAuthService auth = GoogleAuthService(tokenManager: tm, adapter: adapter);

      await vault.saveToken(
        'gmail:default_user',
        OAuthTokenBundle(
          provider: 'gmail',
          accessToken: 'revoked_token',
          refreshToken: null,
          expiresAt: DateTime.now().subtract(const Duration(minutes: 5)),
          scopes: const <String>[GoogleAuthService.defaultGmailComposeScope],
          userEmail: 'rkmanikandan1606@gmail.com',
        ),
      );

      adapter.failWithRevoked = true;
      final AuthConnectionState state = await auth.restoreConnectionState(userId: 'default_user');
      expect(state, AuthConnectionState.disconnected);
      expect(await auth.isConnected('default_user'), isFalse);
    });
  });
}
