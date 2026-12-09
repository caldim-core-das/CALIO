/// The execution tier hierarchy defined in Jarvis Target Architecture Revision 2.2.
enum ExecutionTier {
  /// Tier 1: Official Cloud REST API authenticated via OAuth 2.0 PKCE.
  tier1CloudApi,

  /// Tier 2: Android Native Implicit Intent, App Link, or App Shortcut.
  tier2NativeIntent,

  /// Tier 3: Android Platform Assistant / System Service (MediaSession, NotificationListener, VoiceInteraction).
  tier3PlatformService,

  /// Tier 4: Assisted Co-Pilot Interaction (Deep Link + Floating Overlay + Smart Clipboard + User Tap).
  tier4AssistedCoPilot,

  /// Tier 5: Permitted Accessibility Assistive Mode (strictly non-autonomous screen reading).
  tier5AccessibilityAssistive,
}

/// Metadata describing a supported third-party application integration.
class AppIntegration {
  final String appName;
  final String packageName;
  final ExecutionTier defaultTier;
  final List<String> supportedActions;
  final String? intentAction;
  final String? uriScheme;
  final String? deepLinkTemplate;
  final bool requiresNotificationAccess;

  const AppIntegration({
    required this.appName,
    required this.packageName,
    required this.defaultTier,
    this.supportedActions = const <String>[],
    this.intentAction,
    this.uriScheme,
    this.deepLinkTemplate,
    this.requiresNotificationAccess = false,
  });
}
