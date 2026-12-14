import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/core/services/auth_service.dart';
import 'package:online_siribot/features/auth/presentation/screens/login_screen.dart';
import 'package:online_siribot/features/auth/presentation/screens/register_screen.dart';
import 'package:online_siribot/features/integration/oauth/oauth_token_manager.dart';

String _fakeJwt({required String sub, required Duration expiresIn}) {
  final int now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
  final int exp = now + expiresIn.inSeconds;
  String enc(Map<String, dynamic> m) => base64Url
      .encode(utf8.encode(jsonEncode(m)))
      .replaceAll('=', '');
  return '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': sub, 'exp': exp, 'role': 'user'})}.sig';
}

void main() {
  HttpOverrides? previousHttpOverrides;

  setUpAll(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDownAll(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  group('AuthService', () {
    late HttpServer server;
    late String baseUrl;
    late InMemoryTokenVaultStorage vault;
    bool refreshShouldFail401 = false;
    bool logoutCalled = false;

    setUp(() async {
      InMemoryTokenVaultStorage.resetShared();
      vault = InMemoryTokenVaultStorage();
      refreshShouldFail401 = false;
      logoutCalled = false;

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://${server.address.address}:${server.port}';
      server.listen((HttpRequest req) async {
        final String bodyRaw = await utf8.decoder.bind(req).join();
        final Map<String, dynamic> body = bodyRaw.isNotEmpty
            ? (jsonDecode(bodyRaw) as Map<String, dynamic>)
            : <String, dynamic>{};

        if (req.uri.path == '/api/v1/auth/register') {
          req.response.statusCode = 201;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'access_token': _fakeJwt(sub: 'acct_reg1', expiresIn: const Duration(minutes: 15)),
            'refresh_token': 'refresh_token_1',
            'expires_in': 900,
            'user': <String, dynamic>{
              'user_id': 'acct_reg1',
              'name': body['name'],
              'email': (body['email'] as String).toLowerCase(),
              'role': 'user',
            },
          }));
        } else if (req.uri.path == '/api/v1/auth/login') {
          if (body['password'] == 'WrongPass') {
            req.response.statusCode = 401;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({'detail': 'Invalid email or password.'}));
          } else {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(<String, dynamic>{
              'access_token': _fakeJwt(sub: 'acct_login1', expiresIn: const Duration(minutes: 15)),
              'refresh_token': 'refresh_login_1',
              'expires_in': 900,
              'user': <String, dynamic>{
                'user_id': 'acct_login1',
                'name': 'Test User',
                'email': (body['email'] as String).toLowerCase(),
                'role': 'user',
              },
            }));
          }
        } else if (req.uri.path == '/api/v1/auth/refresh') {
          if (refreshShouldFail401) {
            req.response.statusCode = 401;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({'detail': 'Session revoked.'}));
          } else {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(<String, dynamic>{
              'access_token': _fakeJwt(sub: 'acct_login1', expiresIn: const Duration(minutes: 15)),
              'refresh_token': 'refresh_rotated_2',
              'expires_in': 900,
              'user': <String, dynamic>{
                'user_id': 'acct_login1',
                'name': 'Test User',
                'email': 'test@example.com',
                'role': 'user',
              },
            }));
          }
        } else if (req.uri.path == '/api/v1/auth/logout') {
          logoutCalled = true;
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'status': 'logged_out', 'revoked': true}));
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('login persists session and restores on fresh AuthService instance', () async {
      final AuthService firstInstance = AuthService(
        tokenVault: vault,
        defaultBaseUrls: <String>[baseUrl],
      );
      final AuthUser user = await firstInstance.login(
        email: 'Test@Example.com',
        password: 'Password1234',
      );
      expect(user.userId, 'acct_login1');
      expect(firstInstance.isAuthenticated, isTrue);

      final AuthService restartedInstance = AuthService(
        tokenVault: vault,
        defaultBaseUrls: <String>[baseUrl],
      );
      final bool restored = await restartedInstance.restoreSession();
      expect(restored, isTrue);
      expect(restartedInstance.isAuthenticated, isTrue);
      expect(restartedInstance.currentUser?.email, 'test@example.com');
    });

    test('expired access token triggers refresh; revoked refresh clears session', () async {
      await vault.saveToken(
        'calio_user_session',
        OAuthTokenBundle(
          provider: 'calio_user_session',
          accessToken: _fakeJwt(sub: 'acct_login1', expiresIn: const Duration(seconds: -60)),
          refreshToken: 'refresh_old',
          expiresAt: DateTime.now().subtract(const Duration(minutes: 1)),
          userEmail: 'test@example.com',
          scopes: <String>[
            jsonEncode(const AuthUser(
              userId: 'acct_login1',
              name: 'Test User',
              email: 'test@example.com',
            ).toJson()),
          ],
        ),
      );

      final AuthService auth = AuthService(
        tokenVault: vault,
        defaultBaseUrls: <String>[baseUrl],
      );
      expect(await auth.restoreSession(), isTrue);
      expect((await vault.getToken('calio_user_session'))?.refreshToken, 'refresh_rotated_2');

      refreshShouldFail401 = true;
      final String? failed = await auth.getValidAccessToken(forceRefresh: true);
      expect(failed, isNull);
      expect(auth.isAuthenticated, isFalse);
      expect(await vault.getToken('calio_user_session'), isNull);
    });

    test('logout clears local vault and revokes server session', () async {
      final AuthService auth = AuthService(
        tokenVault: vault,
        defaultBaseUrls: <String>[baseUrl],
      );
      await auth.login(email: 'test@example.com', password: 'Password1234');
      await auth.logout();

      expect(logoutCalled, isTrue);
      expect(auth.isAuthenticated, isFalse);
      expect(await vault.getToken('calio_user_session'), isNull);
    });

    testWidgets('LoginScreen has no guest option and navigates on success', (WidgetTester tester) async {
      final AuthService auth = AuthService(
        tokenVault: vault,
        postJsonOverride: (String path, Map<String, dynamic> body, String? _) async {
          if (path == '/api/v1/auth/login' && body['password'] == 'WrongPass') {
            throw const AuthException('Invalid email or password.', statusCode: 401);
          }
          return <String, dynamic>{
            'access_token': _fakeJwt(sub: 'acct_login1', expiresIn: const Duration(minutes: 15)),
            'refresh_token': 'refresh_login_1',
            'expires_in': 900,
            'user': <String, dynamic>{
              'user_id': 'acct_login1',
              'name': 'Test User',
              'email': 'test@example.com',
              'role': 'user',
            },
          };
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LoginScreen(
            authService: auth,
            homeBuilder: (_) => const Scaffold(body: Text('HOME_READY')),
          ),
        ),
      );

      expect(find.textContaining('Guest'), findsNothing);
      await tester.enterText(find.byKey(const Key('login_email_field')), 'test@example.com');
      await tester.enterText(find.byKey(const Key('login_password_field')), 'WrongPass');
      await tester.tap(find.byKey(const Key('login_submit_button')));
      await tester.pumpAndSettle();

      expect(find.text('Invalid email or password.'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('login_password_field')), 'Password1234');
      await tester.tap(find.byKey(const Key('login_submit_button')));
      await tester.pumpAndSettle();

      expect(find.text('HOME_READY'), findsOneWidget);
    });

    testWidgets('RegisterScreen validates confirm password and registers', (WidgetTester tester) async {
      final AuthService auth = AuthService(
        tokenVault: vault,
        postJsonOverride: (String path, Map<String, dynamic> body, String? _) async {
          return <String, dynamic>{
            'access_token': _fakeJwt(sub: 'acct_reg1', expiresIn: const Duration(minutes: 15)),
            'refresh_token': 'refresh_reg_1',
            'expires_in': 900,
            'user': <String, dynamic>{
              'user_id': 'acct_reg1',
              'name': body['name'],
              'email': body['email'],
              'role': 'user',
            },
          };
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: RegisterScreen(
            authService: auth,
            homeBuilder: (_) => const Scaffold(body: Text('REGISTERED_HOME')),
          ),
        ),
      );

      await tester.enterText(find.byKey(const Key('register_name_field')), 'Priya');
      await tester.enterText(find.byKey(const Key('register_email_field')), 'priya@example.com');
      await tester.enterText(find.byKey(const Key('register_password_field')), 'Password1234');
      await tester.enterText(find.byKey(const Key('register_confirm_password_field')), 'Mismatch123');
      await tester.tap(find.byKey(const Key('register_submit_button')));
      await tester.pump();
      expect(find.text('Passwords do not match.'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('register_confirm_password_field')), 'Password1234');
      await tester.tap(find.byKey(const Key('register_submit_button')));
      await tester.pumpAndSettle();
      expect(find.text('REGISTERED_HOME'), findsOneWidget);
    });
  });
}
