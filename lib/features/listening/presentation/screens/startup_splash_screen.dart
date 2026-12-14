import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/services/auth_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../auth/presentation/screens/login_screen.dart';
import 'listening_screen.dart';

/// Elegant 2-second startup splash screen shown only when the app launches.
class StartupSplashScreen extends StatefulWidget {
  final Widget? nextScreen;
  final Duration duration;
  final bool popOnComplete;

  const StartupSplashScreen({
    super.key,
    this.nextScreen,
    this.duration = const Duration(milliseconds: 2000),
    this.popOnComplete = false,
  });

  @override
  State<StartupSplashScreen> createState() => _StartupSplashScreenState();
}

class _StartupSplashScreenState extends State<StartupSplashScreen>
    with TickerProviderStateMixin {
  late final AnimationController _introController;
  late final AnimationController _waveController;
  late final Animation<double> _waveRise;
  late final Animation<double> _logoOpacity;
  late final Animation<double> _logoScale;
  Timer? _navigationTimer;
  Future<bool>? _restoreFuture;
  bool? _restoredAuthenticated;
  bool _navigated = false;

  @override
  void initState() {
    super.initState();
    _introController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    _waveController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat();

    _waveRise = CurvedAnimation(
      parent: _introController,
      curve: const Interval(0.0, 0.60, curve: Curves.easeOutCubic),
    );
    _logoOpacity = CurvedAnimation(
      parent: _introController,
      curve: const Interval(0.22, 0.72, curve: Curves.easeOut),
    );
    _logoScale = Tween<double>(begin: 0.86, end: 1.0).animate(
      CurvedAnimation(
        parent: _introController,
        curve: const Interval(0.22, 0.75, curve: Curves.easeOutBack),
      ),
    );

    if (widget.nextScreen == null) {
      if (AuthService.instance.isAuthenticated) {
        _restoredAuthenticated = true;
      } else {
        _restoreFuture = AuthService.instance.restoreSession().then((bool v) {
          _restoredAuthenticated = v;
          return v;
        });
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _introController.forward();
      _navigationTimer = Timer(widget.duration, _goToMain);
    });
  }

  void _goToMain() {
    if (!mounted || _navigated) return;
    if (widget.popOnComplete) {
      _navigated = true;
      Navigator.of(context).pop();
      return;
    }

    if (widget.nextScreen != null) {
      _pushReplacementTarget(widget.nextScreen!);
      return;
    }

    if (_restoredAuthenticated != null) {
      _pushReplacementTarget(
        _restoredAuthenticated! ? const ListeningScreen() : const LoginScreen(),
      );
      return;
    }

    (_restoreFuture ?? AuthService.instance.restoreSession()).then((bool ok) {
      if (!mounted || _navigated) return;
      _pushReplacementTarget(
        ok ? const ListeningScreen() : const LoginScreen(),
      );
    });
  }

  void _pushReplacementTarget(Widget target) {
    if (!mounted || _navigated) return;
    _navigated = true;
    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 350),
        pageBuilder: (BuildContext context, Animation<double> anim,
                Animation<double> secondaryAnim) =>
            target,
        transitionsBuilder: (BuildContext context, Animation<double> anim,
            Animation<double> secondaryAnim, Widget child) {
          return FadeTransition(opacity: anim, child: child);
        },
      ),
    );
  }

  @override
  void dispose() {
    _navigationTimer?.cancel();
    _introController.dispose();
    _waveController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final TextTheme textTheme = theme.textTheme;
    final bool isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: AnimatedBuilder(
        animation: Listenable.merge(<Listenable>[_introController, _waveController]),
        builder: (BuildContext context, Widget? child) {
          return Stack(
            fit: StackFit.expand,
            children: [
              // Subtle ambient particles + rising layered waves
              CustomPaint(
                painter: _SplashWavePainter(
                  riseProgress: _waveRise.value,
                  phase: _waveController.value * 2 * math.pi,
                ),
              ),

              // Centered brand emblem, wordmark, and tagline
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FadeTransition(
                        opacity: _logoOpacity,
                        child: ScaleTransition(
                          scale: _logoScale,
                          child: Semantics(
                            label: 'CALIO AI VOICE AGENT',
                            child: Image.asset(
                              isDark
                                  ? 'assets/images/calio_lockup_dark.png'
                                  : 'assets/images/calio_lockup.png',
                              width: 270,
                              fit: BoxFit.contain,
                              errorBuilder: (_, __, ___) => Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const CalioLogoMark(size: 84),
                                  const SizedBox(height: 16),
                                  Text(
                                    'CALIO',
                                    style: textTheme.headlineMedium?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 3.0,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Company attribution footer above the wave
              Positioned(
                left: 0,
                right: 0,
                bottom: MediaQuery.of(context).size.height * 0.22,
                child: FadeTransition(
                  opacity: _logoOpacity,
                  child: const SizedBox(
                    width: double.infinity,
                    child: Center(
                      child: CaldimPoweredByBadge(logoHeight: 42),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SplashWavePainter extends CustomPainter {
  final double riseProgress;
  final double phase;

  const _SplashWavePainter({
    required this.riseProgress,
    required this.phase,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // 1. Subtle floating particles
    final Paint particlePaint = Paint()..style = PaintingStyle.fill;
    const List<({double x, double y, double r, double speed, Color color})>
        particles = [
      (x: 0.18, y: 0.32, r: 4.5, speed: 1.0, color: AppTheme.auroraCyan),
      (x: 0.82, y: 0.28, r: 6.0, speed: 0.8, color: AppTheme.indigoAccent),
      (x: 0.26, y: 0.62, r: 5.0, speed: 1.2, color: AppTheme.indigoAccent),
      (x: 0.74, y: 0.58, r: 4.0, speed: 1.1, color: AppTheme.auroraCyan),
      (x: 0.52, y: 0.22, r: 3.5, speed: 0.9, color: AppTheme.auroraCyan),
      (x: 0.64, y: 0.68, r: 5.5, speed: 0.7, color: AppTheme.indigoAccent),
    ];

    for (final p in particles) {
      final double drift = math.sin(phase * p.speed + p.x * 10) * 10;
      particlePaint.color =
          p.color.withValues(alpha: 0.16 * riseProgress.clamp(0.0, 1.0));
      canvas.drawCircle(
        Offset(size.width * p.x, size.height * p.y + drift),
        p.r,
        particlePaint,
      );
    }

    // 2. Smooth cresting wave: rises up slightly then settles into footer
    final double crestCurve = math.sin(riseProgress * math.pi) * 0.14;
    final double settledHeight = 0.16 * riseProgress + crestCurve;

    _drawWave(
      canvas: canvas,
      size: size,
      baseY: size.height * (1.0 - settledHeight * 1.15),
      amplitude: 16.0,
      phaseOffset: phase,
      shader: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          AppTheme.auroraCyan.withValues(alpha: 0.32),
          AppTheme.indigoAccent.withValues(alpha: 0.22),
        ],
      ).createShader(Rect.fromLTWH(0, size.height * 0.6, size.width, size.height * 0.4)),
    );

    _drawWave(
      canvas: canvas,
      size: size,
      baseY: size.height * (1.0 - settledHeight * 0.85),
      amplitude: 13.0,
      phaseOffset: phase + 1.8,
      shader: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          AppTheme.indigoAccent.withValues(alpha: 0.68),
          const Color(0xFF3A2D9C).withValues(alpha: 0.85),
        ],
      ).createShader(Rect.fromLTWH(0, size.height * 0.65, size.width, size.height * 0.35)),
    );
  }

  void _drawWave({
    required Canvas canvas,
    required Size size,
    required double baseY,
    required double amplitude,
    required double phaseOffset,
    required Shader shader,
  }) {
    final Path path = Path()..moveTo(0, size.height);
    path.lineTo(0, baseY);
    const int steps = 40;
    for (int i = 0; i <= steps; i++) {
      final double t = i / steps;
      final double x = size.width * t;
      final double y =
          baseY + math.sin((t * 2.2 * math.pi) + phaseOffset) * amplitude;
      path.lineTo(x, y);
    }
    path.lineTo(size.width, size.height);
    path.close();

    final Paint paint = Paint()
      ..shader = shader
      ..style = PaintingStyle.fill;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _SplashWavePainter oldDelegate) {
    return oldDelegate.riseProgress != riseProgress ||
        oldDelegate.phase != phase;
  }
}
