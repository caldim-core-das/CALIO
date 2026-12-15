import 'package:flutter/material.dart';

import '../../../../core/services/auth_service.dart';
import '../../../../core/services/google_identity_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../listening/presentation/screens/listening_screen.dart';
import '../widgets/google_continue_button.dart';
import 'email_verification_screen.dart';
import 'register_screen.dart';

class LoginScreen extends StatefulWidget {
  final AuthService? authService;
  final GoogleIdentityService? googleIdentityService;
  final WidgetBuilder? homeBuilder;

  const LoginScreen({
    super.key,
    this.authService,
    this.googleIdentityService,
    this.homeBuilder,
  });

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  bool _obscurePassword = true;
  bool _isSubmitting = false;
  bool _isGoogleSubmitting = false;
  String? _errorMessage;

  AuthService get _auth => widget.authService ?? AuthService.instance;
  GoogleIdentityService get _google =>
      widget.googleIdentityService ?? GoogleIdentityService.instance;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSubmitting || _isGoogleSubmitting) return;
    setState(() => _errorMessage = null);

    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() => _isSubmitting = true);
    try {
      await _auth.login(
        email: _emailController.text.trim(),
        password: _passwordController.text,
      );
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: widget.homeBuilder ?? (_) => const ListeningScreen(),
        ),
        (Route<dynamic> route) => false,
      );
    } on EmailVerificationRequiredException catch (e) {
      if (!mounted) return;
      final String email = _emailController.text.trim();
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => EmailVerificationScreen(
            email: email,
            emailMasked: e.emailMasked,
            initialCooldownSeconds: 0,
            authService: _auth,
            homeBuilder: widget.homeBuilder,
          ),
        ),
      );
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Unable to sign in. Please try again.');
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  Future<void> _submitGoogle() async {
    if (_isSubmitting || _isGoogleSubmitting) return;
    setState(() {
      _errorMessage = null;
      _isGoogleSubmitting = true;
    });
    try {
      final GoogleIdentityResult identity =
          await _google.authenticateForIdToken();
      final GoogleAuthOutcome outcome = await _auth.signInWithGoogle(
        idToken: identity.idToken,
        mode: 'login',
      );
      if (!mounted) return;
      if (outcome.requiresVerification) {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => EmailVerificationScreen(
              email: identity.email,
              emailMasked: outcome.verificationChallenge?.emailMasked,
              initialCooldownSeconds:
                  outcome.verificationChallenge?.cooldownSeconds ?? 60,
              authService: _auth,
              homeBuilder: widget.homeBuilder,
            ),
          ),
        );
        return;
      }
      await _google.autoConnectGmail();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: widget.homeBuilder ?? (_) => const ListeningScreen(),
        ),
        (Route<dynamic> route) => false,
      );
    } on GoogleIdentityCancelledException catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _errorMessage = 'Unable to sign in with Google. Please try again.',
      );
    } finally {
      if (mounted) {
        setState(() => _isGoogleSubmitting = false);
      }
    }
  }

  void _openRegister() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RegisterScreen(
          authService: _auth,
          googleIdentityService: widget.googleIdentityService,
          homeBuilder: widget.homeBuilder,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      body: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -0.5),
            radius: 1.1,
            colors: [
              colorScheme.primary.withValues(alpha: 0.10),
              theme.scaffoldBackgroundColor,
            ],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Center(
                            child: Image.asset(
                              isDark
                                  ? 'assets/images/calio_lockup_dark.png'
                                  : 'assets/images/calio_lockup.png',
                              height: 64,
                              fit: BoxFit.contain,
                              errorBuilder: (_, __, ___) => Text(
                                'CALIO',
                                style: theme.textTheme.headlineMedium?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 1.5,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 24),
                          Card(
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                              side: BorderSide(
                                color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Form(
                                key: _formKey,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Text(
                                      'Sign in to CALIO',
                                      style: theme.textTheme.titleLarge?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      'Your personal memories and assistant settings stay private to your account.',
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                    const SizedBox(height: 20),
                                    if (_errorMessage != null) ...[
                                      Container(
                                        padding: const EdgeInsets.all(12),
                                        decoration: BoxDecoration(
                                          color: colorScheme.errorContainer,
                                          borderRadius: BorderRadius.circular(12),
                                        ),
                                        child: Text(
                                          _errorMessage!,
                                          style: theme.textTheme.bodySmall?.copyWith(
                                            color: colorScheme.onErrorContainer,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 16),
                                    ],
                                    TextFormField(
                                      key: const Key('login_email_field'),
                                      controller: _emailController,
                                      keyboardType: TextInputType.emailAddress,
                                      textInputAction: TextInputAction.next,
                                      autofillHints: const [AutofillHints.email],
                                      decoration: const InputDecoration(
                                        labelText: 'Email',
                                        prefixIcon: Icon(Icons.email_outlined),
                                        border: OutlineInputBorder(),
                                      ),
                                      validator: (String? value) {
                                        final String v = (value ?? '').trim();
                                        if (v.isEmpty) return 'Email is required.';
                                        if (!v.contains('@') || !v.contains('.')) {
                                          return 'Enter a valid email address.';
                                        }
                                        return null;
                                      },
                                    ),
                                    const SizedBox(height: 16),
                                    TextFormField(
                                      key: const Key('login_password_field'),
                                      controller: _passwordController,
                                      obscureText: _obscurePassword,
                                      textInputAction: TextInputAction.done,
                                      autofillHints: const [AutofillHints.password],
                                      onFieldSubmitted: (_) => _submit(),
                                      decoration: InputDecoration(
                                        labelText: 'Password',
                                        prefixIcon: const Icon(Icons.lock_outline),
                                        border: const OutlineInputBorder(),
                                        suffixIcon: IconButton(
                                          onPressed: () {
                                            setState(() => _obscurePassword = !_obscurePassword);
                                          },
                                          icon: Icon(
                                            _obscurePassword
                                                ? Icons.visibility_outlined
                                                : Icons.visibility_off_outlined,
                                          ),
                                        ),
                                      ),
                                      validator: (String? value) {
                                        if ((value ?? '').isEmpty) {
                                          return 'Password is required.';
                                        }
                                        return null;
                                      },
                                    ),
                                    const SizedBox(height: 22),
                                    FilledButton(
                                      key: const Key('login_submit_button'),
                                      onPressed: _isSubmitting ? null : _submit,
                                      style: FilledButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(vertical: 14),
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(12),
                                        ),
                                      ),
                                      child: _isSubmitting
                                          ? const SizedBox(
                                              width: 20,
                                              height: 20,
                                              child: CircularProgressIndicator(strokeWidth: 2),
                                            )
                                          : const Text('Sign In'),
                                    ),
                                    const SizedBox(height: 14),
                                    Row(
                                      children: [
                                        const Expanded(child: Divider()),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 10),
                                          child: Text(
                                            'or',
                                            style: theme.textTheme.bodySmall?.copyWith(
                                              color: colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ),
                                        const Expanded(child: Divider()),
                                      ],
                                    ),
                                    const SizedBox(height: 14),
                                    GoogleContinueButton(
                                      key: const Key('login_google_button'),
                                      isLoading: _isGoogleSubmitting,
                                      onPressed: (_isSubmitting || _isGoogleSubmitting)
                                          ? null
                                          : _submitGoogle,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                'New to CALIO?',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                              TextButton(
                                key: const Key('open_register_button'),
                                onPressed: _isSubmitting ? null : _openRegister,
                                child: const Text('Create account'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(bottom: 20, top: 4),
                child: Center(child: CaldimPoweredByBadge()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
