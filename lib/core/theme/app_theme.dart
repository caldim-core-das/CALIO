import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Persists and broadcasts the user's selected [ThemeMode] (Dark or Light).
class ThemeController extends ChangeNotifier {
  ThemeController._();
  static final ThemeController instance = ThemeController._();

  static const MethodChannel _channel =
      MethodChannel('com.siribot.online_siribot/background_service');
  static const String _prefsKey = 'app_theme_mode';

  ThemeMode _themeMode = ThemeMode.light;
  ThemeMode get themeMode => _themeMode;
  bool get isDark => _themeMode == ThemeMode.dark;

  Future<void> loadSavedTheme() async {
    try {
      final String? saved = await _channel.invokeMethod<String>(
        'getSavedStringPreference',
        <String, dynamic>{'key': _prefsKey},
      );
      if (saved == 'light' && _themeMode != ThemeMode.light) {
        _themeMode = ThemeMode.light;
        notifyListeners();
      } else if (saved == 'dark' && _themeMode != ThemeMode.dark) {
        _themeMode = ThemeMode.dark;
        notifyListeners();
      }
    } catch (_) {
      // Keep default dark theme in headless tests or when plugin is unavailable.
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    try {
      await _channel.invokeMethod<bool>(
        'setSavedStringPreference',
        <String, dynamic>{
          'key': _prefsKey,
          'value': mode == ThemeMode.light ? 'light' : 'dark',
        },
      );
    } catch (_) {
      // Ignore persistence failures in headless tests.
    }
  }

  Future<void> toggleTheme() async {
    await setThemeMode(isDark ? ThemeMode.light : ThemeMode.dark);
  }
}

/// Unified design tokens and Material 3 theme definitions for SiriBot Online.
class AppTheme {
  AppTheme._();

  // Signature palette
  static const Color obsidianBg = Color(0xFF0A0C12);
  static const Color midnightSurface = Color(0xFF121521);
  static const Color elevatedCard = Color(0xFF171B2A);
  static const Color indigoAccent = Color(0xFF8B7CFF);
  static const Color auroraCyan = Color(0xFF38BDF8);
  static const Color emeraldSuccess = Color(0xFF34D399);
  static const Color amberWarning = Color(0xFFFBBF24);
  static const Color coralError = Color(0xFFF87171);

  static ThemeData get dark {
    final ColorScheme scheme = ColorScheme.fromSeed(
      seedColor: indigoAccent,
      brightness: Brightness.dark,
      surface: midnightSurface,
      primary: indigoAccent,
      secondary: auroraCyan,
      error: coralError,
    ).copyWith(
      surface: midnightSurface,
      surfaceContainerHighest: elevatedCard,
      outlineVariant: const Color(0xFF282E42),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: obsidianBg,
      appBarTheme: AppBarTheme(
        backgroundColor: obsidianBg,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: const TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
          color: Colors.white,
        ),
      ),
      cardTheme: CardThemeData(
        color: elevatedCard,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: Colors.white.withValues(alpha: 0.08),
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: midnightSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: elevatedCard,
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13.5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: elevatedCard,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.09)),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: Colors.white.withValues(alpha: 0.08),
        thickness: 1,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((Set<WidgetState> states) {
          if (states.contains(WidgetState.selected)) return Colors.white;
          return const Color(0xFF94A3B8);
        }),
        trackColor: WidgetStateProperty.resolveWith((Set<WidgetState> states) {
          if (states.contains(WidgetState.selected)) return indigoAccent;
          return const Color(0xFF23283B);
        }),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
    );
  }

  static ThemeData get light {
    final ColorScheme scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF4F46E5),
      brightness: Brightness.light,
      surface: Colors.white,
      primary: const Color(0xFF4F46E5),
      secondary: const Color(0xFF0284C7),
      error: const Color(0xFFDC2626),
    ).copyWith(
      surface: Colors.white,
      surfaceContainerHighest: const Color(0xFFF1F5F9),
      outlineVariant: const Color(0xFFE2E8F0),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: const Color(0xFFF7F8FC),
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFFF7F8FC),
        foregroundColor: Color(0xFF0F172A),
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
          color: Color(0xFF0F172A),
        ),
      ),
      cardTheme: CardThemeData(
        color: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: Colors.white,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: Color(0xFFE2E8F0),
        thickness: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }
}

/// Reusable elevated glass/surface container matching SiriBot's visual language.
class GlassSurfaceCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final BorderRadiusGeometry borderRadius;
  final Color? borderColor;
  final Color? backgroundColor;

  const GlassSurfaceCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
    this.borderColor,
    this.backgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color fill = backgroundColor ??
        (isDark
            ? AppTheme.elevatedCard.withValues(alpha: 0.85)
            : Colors.white);
    final Color stroke = borderColor ??
        (isDark
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.black.withValues(alpha: 0.07));

    return Container(
      margin: margin,
      padding: padding,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: borderRadius,
        border: Border.all(color: stroke, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.05),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: child,
    );
  }
}

/// CALIO emblem rendering the exact brand icon with dark/light asset variants.
class CalioLogoMark extends StatelessWidget {
  final double size;

  const CalioLogoMark({super.key, this.size = 36});

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox(
      width: size,
      height: size,
      child: Image.asset(
        isDark
            ? 'assets/images/calio_icon_dark.png'
            : 'assets/images/calio_icon.png',
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => CustomPaint(painter: _CalioLogoPainter()),
      ),
    );
  }
}

class _CalioLogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = Offset(size.width / 2, size.height / 2);
    final double r = size.width * 0.42;

    // Outer subtle circular frame
    final Paint ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.065
      ..shader = const SweepGradient(
        colors: <Color>[
          AppTheme.auroraCyan,
          AppTheme.indigoAccent,
          Color(0xFF1D4ED8),
          AppTheme.auroraCyan,
        ],
      ).createShader(Rect.fromCircle(center: center, radius: r));
    canvas.drawCircle(center, r * 0.94, ringPaint);

    // 3 interlocking curved triangular ribbon lobes
    for (int i = 0; i < 3; i++) {
      final double angle = -math.pi / 2 + (i * 2 * math.pi / 3);
      final double nextAngle = angle + (2 * math.pi / 3);
      final Offset p1 = Offset(
        center.dx + r * 0.88 * math.cos(angle),
        center.dy + r * 0.88 * math.sin(angle),
      );
      final Offset p2 = Offset(
        center.dx + r * 0.88 * math.cos(nextAngle),
        center.dy + r * 0.88 * math.sin(nextAngle),
      );
      final double midAngle = (angle + nextAngle) / 2;
      final Offset ctrl = Offset(
        center.dx + r * 0.28 * math.cos(midAngle),
        center.dy + r * 0.28 * math.sin(midAngle),
      );

      final Path lobe = Path()
        ..moveTo(p1.dx, p1.dy)
        ..quadraticBezierTo(ctrl.dx, ctrl.dy, p2.dx, p2.dy);

      final Paint ribbonPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = size.width * 0.095
        ..strokeCap = StrokeCap.round
        ..color = i == 0
            ? AppTheme.auroraCyan
            : (i == 1 ? AppTheme.indigoAccent : const Color(0xFF3B82F6));
      canvas.drawPath(lobe, ribbonPaint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Displays the unmodified CALDIM company logo with an understated "by" label.
class CaldimPoweredByBadge extends StatelessWidget {
  final double logoHeight;

  const CaldimPoweredByBadge({
    super.key,
    this.logoHeight = 40.0,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool isDark = theme.brightness == Brightness.dark;
    final ColorScheme colorScheme = theme.colorScheme;

    final Widget logoImage = Image.asset(
      'assets/images/caldim_logo.png',
      height: logoHeight,
      fit: BoxFit.contain,
      alignment: Alignment.center,
      errorBuilder: (_, __, ___) => Text(
        'CALDIM',
        textAlign: TextAlign.center,
        style: theme.textTheme.labelMedium?.copyWith(
          color: colorScheme.onSurface.withValues(alpha: 0.72),
          fontWeight: FontWeight.w700,
          letterSpacing: 1.5,
        ),
      ),
    );

    return Semantics(
      label: 'by CALDIM',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            'by',
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: colorScheme.onSurface.withValues(alpha: 0.52),
              fontSize: 11,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: 6),
          if (isDark)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.25),
                ),
              ),
              child: logoImage,
            )
          else
            logoImage,
        ],
      ),
    );
  }
}
