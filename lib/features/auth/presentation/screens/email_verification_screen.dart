import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/services/auth_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../listening/presentation/screens/listening_screen.dart';

class EmailVerificationScreen extends StatefulWidget {
  final String email;
  final String? emailMasked;
  final int initialCooldownSeconds;
  final AuthService? authService;
  final WidgetBuilder? homeBuilder;

  const EmailVerificationScreen({
    super.key,
    required this.email,
    this.emailMasked,
    this.initialCooldownSeconds = 60,
    this.authService,
    this.homeBuilder,
  });

  @override
  State<EmailVerificationScreen> createState() =>
      _EmailVerificationScreenState();
}

class _EmailVerificationScreenState extends State<EmailVerificationScreen> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _otpController = TextEditingController();

  bool _isSubmitting = false;
  bool _isResending = false;
  String? _errorMessage;
  String? _infoMessage;
  late int _cooldownRemaining;
  Timer? _cooldownTimer;

  AuthService get _auth => widget.authService ?? AuthService.instance;

  String get _displayEmail {
    if (widget.emailMasked != null && widget.emailMasked!.trim().isNotEmpty) {
      return widget.emailMasked!.trim();
    }
    return _maskEmail(widget.email);
  }

  @override
  void initState() {
    super.initState();
    _cooldownRemaining = widget.initialCooldownSeconds.clamp(0, 600);
    _startCooldownTimer();
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _otpController.dispose();
    super.dispose();
  }

  void _startCooldownTimer() {
    _cooldownTimer?.cancel();
    if (_cooldownRemaining <= 0) return;
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (Timer timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldownRemaining <= 1) {
        timer.cancel();
        setState(() => _cooldownRemaining = 0);
      } else {
        setState(() => _cooldownRemaining -= 1);
      }
    });
  }

  String _maskEmail(String email) {
    final String clean = email.trim().toLowerCase();
    final int at = clean.indexOf('@');
    if (at <= 0) return '***';
    final String local = clean.substring(0, at);
    final String domain = clean.substring(at + 1);
    if (local.length == 1) return '*@$domain';
    if (local.length == 2) return '${local[0]}*@$domain';
    final int stars = (local.length - 2).clamp(1, 4);
    return '${local[0]}${'*' * stars}${local[local.length - 1]}@$domain';
  }

  Future<void> _submitOtp() async {
    if (_isSubmitting) return;
    setState(() {
      _errorMessage = null;
      _infoMessage = null;
    });

    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() => _isSubmitting = true);
    try {
      await _auth.verifyEmail(
        email: widget.email,
        otp: _otpController.text.trim(),
      );
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: widget.homeBuilder ?? (_) => const ListeningScreen(),
        ),
        (Route<dynamic> route) => false,
      );
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _errorMessage = 'Unable to verify code. Please try again.',
      );
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  Future<void> _resendOtp() async {
    if (_isResending || _cooldownRemaining > 0) return;
    setState(() {
      _isResending = true;
      _errorMessage = null;
      _infoMessage = null;
    });
    try {
      final VerificationChallenge challenge = await _auth.resendVerification(
        email: widget.email,
      );
      if (!mounted) return;
      setState(() {
        _cooldownRemaining = challenge.cooldownSeconds.clamp(1, 600);
        _infoMessage = 'A new 6-digit verification code has been sent.';
      });
      _startCooldownTimer();
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _errorMessage = 'Unable to resend verification code right now.',
      );
    } finally {
      if (mounted) {
        setState(() => _isResending = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Verify Email'),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: Card(
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                        side: BorderSide(
                          color:
                              colorScheme.outlineVariant.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Form(
                          key: _formKey,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Icon(
                                Icons.mark_email_read_outlined,
                                size: 40,
                                color: colorScheme.primary,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'Check your inbox',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'We sent a 6-digit verification code to $_displayEmail. Enter it below within 10 minutes to activate your CALIO account.',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 20),
                              TextFormField(
                                key: const Key('otp_code_field'),
                                controller: _otpController,
                                autofocus: true,
                                keyboardType: TextInputType.number,
                                textInputAction: TextInputAction.done,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.headlineSmall?.copyWith(
                                  letterSpacing: 8,
                                  fontWeight: FontWeight.w700,
                                ),
                                inputFormatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                  LengthLimitingTextInputFormatter(6),
                                ],
                                onFieldSubmitted: (_) => _submitOtp(),
                                decoration: InputDecoration(
                                  labelText: '6-digit verification code',
                                  hintText: '000000',
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                ),
                                validator: (String? value) {
                                  final String v = (value ?? '').trim();
                                  if (v.length != 6 ||
                                      !RegExp(r'^\d{6}$').hasMatch(v)) {
                                    return 'Enter the 6-digit code sent to your email';
                                  }
                                  return null;
                                },
                              ),
                              if (_errorMessage != null) ...[
                                const SizedBox(height: 12),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colorScheme.errorContainer
                                        .withValues(alpha: 0.7),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    _errorMessage!,
                                    key: const Key('otp_error_text'),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onErrorContainer,
                                    ),
                                  ),
                                ),
                              ],
                              if (_infoMessage != null) ...[
                                const SizedBox(height: 12),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colorScheme.primaryContainer
                                        .withValues(alpha: 0.55),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    _infoMessage!,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onPrimaryContainer,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 20),
                              FilledButton(
                                key: const Key('verify_otp_button'),
                                onPressed: _isSubmitting ? null : _submitOtp,
                                style: FilledButton.styleFrom(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 15),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                ),
                                child: _isSubmitting
                                    ? const SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Text('Verify Email'),
                              ),
                              const SizedBox(height: 12),
                              TextButton(
                                key: const Key('resend_otp_button'),
                                onPressed:
                                    (_isResending || _cooldownRemaining > 0)
                                        ? null
                                        : _resendOtp,
                                child: Text(
                                  _isResending
                                      ? 'Sending...'
                                      : _cooldownRemaining > 0
                                          ? 'Resend code in ${_cooldownRemaining}s'
                                          : 'Resend verification code',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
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
    );
  }
}
