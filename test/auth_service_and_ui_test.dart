import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/core/services/auth_service.dart';
import 'package:online_siribot/core/services/google_identity_service.dart';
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
            'verification_required': true,
            'email_masked': 'r***i@example.com',
            'expires_in': 600,
            'cooldown_seconds': 60,
            'message': 'Verification code sent.',
          }));
        } else if (req.uri.path == '/api/v1/auth/verify-email') {
          if (body['otp'] != '123456') {
            req.response.statusCode = 400;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({'detail': 'Invalid verification code.'}));
          } else {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(<String, dynamic>{
              'access_token': _fakeJwt(sub: 'acct_reg1', expiresIn: const Duration(minutes: 15)),
              'refresh_token': 'refresh_token_1',
              'expires_in': 900,
              'user': <String, dynamic>{
                'user_id': 'acct_reg1',
                'name': 'Verified User',
                'email': (body['email'] as String).toLowerCase(),
                'role': 'user',
              },
            }));
          }
        } else if (req.uri.path == '/api/v1/auth/resend-verification') {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'verification_required': true,
            'email_masked': 'r***i@example.com',
            'expires_in': 600,
            'cooldown_seconds': 60,
            'message': 'Replacement code sent.',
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

    test('register leaves account unverified until verifyEmail succeeds', () async {
      final AuthService auth = AuthService(
        tokenVault: vault,
        defaultBaseUrls: <String>[baseUrl],
      );
      final VerificationChallenge challenge = await auth.register(
        name: 'Ravi',
        email: 'ravi@example.com',
        password: 'Password1234',
      );
      expect(challenge.verificationRequired, isTrue);
      expect(auth.isAuthenticated, isFalse);
      expect(await vault.getToken('calio_user_session'), isNull);

      final AuthUser verified = await auth.verifyEmail(
        email: 'ravi@example.com',
        otp: '123456',
      );
      expect(verified.userId, 'acct_reg1');
      expect(auth.isAuthenticated, isTrue);
      expect(await vault.getToken('calio_user_session'), isNotNull);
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

    testWidgets('LoginScreen routes unverified account to EmailVerificationScreen', (WidgetTester tester) async {
      final AuthService auth = AuthService(
        tokenVault: vault,
        postJsonOverride: (String path, Map<String, dynamic> body, String? _) async {
          if (path == '/api/v1/auth/login') {
            throw const EmailVerificationRequiredException(
              'Please verify your email address before signing in.',
              emailMasked: 't***t@example.com',
            );
          }
          if (path == '/api/v1/auth/resend-verification') {
            return <String, dynamic>{
              'verification_required': true,
              'email_masked': 't***t@example.com',
              'expires_in': 600,
              'cooldown_seconds': 60,
              'message': 'Code sent.',
            };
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

      await tester.enterText(find.byKey(const Key('login_email_field')), 'test@example.com');
      await tester.enterText(find.byKey(const Key('login_password_field')), 'Password1234');
      await tester.tap(find.byKey(const Key('login_submit_button')));
      await tester.pumpAndSettle();

      expect(find.text('Check your inbox'), findsOneWidget);
      expect(find.textContaining('t***t@example.com'), findsOneWidget);
      expect(auth.isAuthenticated, isFalse);

      await tester.enterText(find.byKey(const Key('otp_code_field')), '123456');
      await tester.tap(find.byKey(const Key('verify_otp_button')));
      await tester.pumpAndSettle();

      expect(find.text('HOME_READY'), findsOneWidget);
      expect(auth.isAuthenticated, isTrue);
    });

    testWidgets('RegisterScreen validates confirm password, routes to OTP, handles errors and verifies', (WidgetTester tester) async {
      final AuthService auth = AuthService(
        tokenVault: vault,
        postJsonOverride: (String path, Map<String, dynamic> body, String? _) async {
          if (path == '/api/v1/auth/register') {
            return <String, dynamic>{
              'verification_required': true,
              'email_masked': 'p***a@example.com',
              'expires_in': 600,
              'cooldown_seconds': 2,
              'message': 'Code sent.',
            };
          }
          if (path == '/api/v1/auth/resend-verification') {
            return <String, dynamic>{
              'verification_required': true,
              'email_masked': 'p***a@example.com',
              'expires_in': 600,
              'cooldown_seconds': 60,
              'message': 'Code resent.',
            };
          }
          if (body['otp'] != '654321') {
            throw const AuthException('Invalid verification code.', statusCode: 400);
          }
          return <String, dynamic>{
            'access_token': _fakeJwt(sub: 'acct_reg1', expiresIn: const Duration(minutes: 15)),
            'refresh_token': 'refresh_reg_1',
            'expires_in': 900,
            'user': <String, dynamic>{
              'user_id': 'acct_reg1',
              'name': 'Priya',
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
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Check your inbox'), findsOneWidget);
      expect(find.textContaining('p***a@example.com'), findsOneWidget);
      expect(find.text('REGISTERED_HOME'), findsNothing);
      expect(auth.isAuthenticated, isFalse);

      // Invalid OTP shows error
      await tester.enterText(find.byKey(const Key('otp_code_field')), '000000');
      await tester.tap(find.byKey(const Key('verify_otp_button')));
      await tester.pump();
      expect(find.text('Invalid verification code.'), findsOneWidget);

      // Wait for 2s cooldown and test resend
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.byKey(const Key('resend_otp_button')));
      await tester.pump();
      expect(find.textContaining('A new 6-digit verification code has been sent.'), findsOneWidget);

      // Valid OTP verifies and navigates home
      await tester.enterText(find.byKey(const Key('otp_code_field')), '654321');
      await tester.tap(find.byKey(const Key('verify_otp_button')));
      await tester.pumpAndSettle();
      expect(find.text('REGISTERED_HOME'), findsOneWidget);
      expect(auth.isAuthenticated, isTrue);
    });

    testWidgets('LoginScreen Continue with Google handles success, cancellation, backend error, and duplicate taps', (WidgetTester tester) async {
      int backendCalls = 0;
      final Completer<Map<String, dynamic>> inFlight = Completer<Map<String, dynamic>>();

      final AuthService auth = AuthService(
        tokenVault: vault,
        postJsonOverride: (String path, Map<String, dynamic> body, String? _) async {
          if (path == '/api/v1/auth/google') {
            backendCalls++;
            if (body['mode'] != 'login') {
              throw Exception('Expected mode=login from LoginScreen');
            }
            if (body['id_token'] == 'token_not_found') {
              throw const AuthException(
                'Your account does not exist. Please create an account first.',
                statusCode: 404,
              );
            }
            if (body['id_token'] == 'token_conflict') {
              throw const AccountLinkRequiredException(
                'An account with this email already exists. Sign in with your password to link Google.',
                emailMasked: 'a***e@gmail.com',
              );
            }
            if (body['id_token'] == 'token_slow') {
              return inFlight.future;
            }
          }
          return <String, dynamic>{
            'access_token': _fakeJwt(sub: 'acct_g1', expiresIn: const Duration(minutes: 15)),
            'refresh_token': 'refresh_g1',
            'expires_in': 900,
            'user': <String, dynamic>{
              'user_id': 'acct_g1',
              'name': 'Google User',
              'email': 'google.user@gmail.com',
              'role': 'user',
            },
          };
        },
      );

      // 1. Cancellation
      final GoogleIdentityService cancelGoogle = GoogleIdentityService(
        serverClientId: 'test-client-id',
        signInOverride: () async => throw const GoogleIdentityCancelledException(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: LoginScreen(
            authService: auth,
            googleIdentityService: cancelGoogle,
            homeBuilder: (_) => const Scaffold(body: Text('GOOGLE_HOME')),
          ),
        ),
      );
      expect(find.byKey(const Key('login_google_button')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('login_google_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('login_google_button')));
      await tester.pumpAndSettle();
      expect(find.text('Google sign-in was cancelled.'), findsOneWidget);
      expect(auth.isAuthenticated, isFalse);

      // 2. Backend conflict error
      final GoogleIdentityService conflictGoogle = GoogleIdentityService(
        serverClientId: 'test-client-id',
        signInOverride: () async => const GoogleIdentityResult(
          idToken: 'token_conflict',
          email: 'alice@gmail.com',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: LoginScreen(
            authService: auth,
            googleIdentityService: conflictGoogle,
            homeBuilder: (_) => const Scaffold(body: Text('GOOGLE_HOME')),
          ),
        ),
      );
      await tester.ensureVisible(find.byKey(const Key('login_google_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('login_google_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Sign in with your password to link Google'), findsOneWidget);

      // 3. Loading state + duplicate-tap prevention + navigation on success
      backendCalls = 0;
      final GoogleIdentityService slowGoogle = GoogleIdentityService(
        serverClientId: 'test-client-id',
        signInOverride: () async => const GoogleIdentityResult(
          idToken: 'token_slow',
          email: 'google.user@gmail.com',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: LoginScreen(
            authService: auth,
            googleIdentityService: slowGoogle,
            homeBuilder: (_) => const Scaffold(body: Text('GOOGLE_HOME')),
          ),
        ),
      );
      await tester.ensureVisible(find.byKey(const Key('login_google_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('login_google_button')));
      await tester.pump();
      // Second tap while loading must be ignored
      await tester.tap(find.byKey(const Key('login_google_button')));
      await tester.pump();
      expect(backendCalls, 1);

      inFlight.complete(<String, dynamic>{
        'access_token': _fakeJwt(sub: 'acct_g1', expiresIn: const Duration(minutes: 15)),
        'refresh_token': 'refresh_g1',
        'expires_in': 900,
        'user': <String, dynamic>{
          'user_id': 'acct_g1',
          'name': 'Google User',
          'email': 'google.user@gmail.com',
          'role': 'user',
        },
      });
      await tester.pumpAndSettle();
      expect(find.text('GOOGLE_HOME'), findsOneWidget);
      expect(auth.isAuthenticated, isTrue);
    });

    testWidgets('RegisterScreen renders Continue with Google, confirms before creating, and navigates on success', (WidgetTester tester) async {
      int registerCalls = 0;
      final AuthService auth = AuthService(
        tokenVault: vault,
        postJsonOverride: (String path, Map<String, dynamic> body, String? _) async {
          if (path == '/api/v1/auth/google') {
            registerCalls++;
          }
          return <String, dynamic>{
            'access_token': _fakeJwt(sub: 'acct_greg1', expiresIn: const Duration(minutes: 15)),
            'refresh_token': 'refresh_greg1',
            'expires_in': 900,
            'user': <String, dynamic>{
              'user_id': 'acct_greg1',
              'name': 'Google Reg',
              'email': 'greg@gmail.com',
              'role': 'user',
            },
          };
        },
      );
      final GoogleIdentityService okGoogle = GoogleIdentityService(
        serverClientId: 'test-client-id',
        signInOverride: () async => const GoogleIdentityResult(
          idToken: 'token_reg_ok',
          email: 'greg@gmail.com',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: RegisterScreen(
            authService: auth,
            googleIdentityService: okGoogle,
            homeBuilder: (_) => const Scaffold(body: Text('GOOGLE_REG_HOME')),
          ),
        ),
      );

      expect(find.byKey(const Key('register_google_button')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('register_google_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('register_google_button')));
      await tester.pumpAndSettle();

      // Confirmation dialog appears before calling backend
      expect(find.text('Create CALIO Account?'), findsOneWidget);
      expect(find.textContaining('greg@gmail.com'), findsOneWidget);
      expect(registerCalls, 0);

      // Cancelling does not create account
      await tester.tap(find.byKey(const Key('google_signup_cancel_button')));
      await tester.pumpAndSettle();
      expect(registerCalls, 0);
      expect(auth.isAuthenticated, isFalse);

      // Confirming creates account and navigates home
      await tester.tap(find.byKey(const Key('register_google_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('google_signup_confirm_button')));
      await tester.pumpAndSettle();
      expect(registerCalls, 1);
      expect(find.text('GOOGLE_REG_HOME'), findsOneWidget);
      expect(auth.isAuthenticated, isTrue);
    });
  });
}
