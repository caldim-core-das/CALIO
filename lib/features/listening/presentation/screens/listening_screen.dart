import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/services/background_service_controller.dart';
import '../../../../core/services/auth_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../auth/presentation/screens/login_screen.dart';
import '../../../email/presentation/screens/connected_accounts_screen.dart';
import 'conversation_history_screen.dart';
import 'startup_splash_screen.dart';
import '../../../performance/data/services/screen_accessibility_service.dart';
import '../../../performance/domain/models/action_execution_result.dart';
import '../../../wake_word/presentation/screens/wake_word_screen.dart';
import '../../domain/controller/listening_controller.dart';
import '../../domain/state/listening_state.dart';
import '../widgets/candidate_selector.dart';
import '../widgets/error_banner.dart';
import '../widgets/mic_button.dart';
import '../widgets/transcript_display.dart';
import '../widgets/voice_orb_widget.dart';

/// Professional Voice Listening screen for SiriBot Online (Phase 1).
class ListeningScreen extends StatefulWidget {
  final ListeningController? controller;
  final BackgroundServiceController? backgroundServiceController;

  const ListeningScreen({
    super.key,
    this.controller,
    this.backgroundServiceController,
  });

  @override
  State<ListeningScreen> createState() => _ListeningScreenState();
}

class _ListeningScreenState extends State<ListeningScreen>
    with WidgetsBindingObserver {
  late final ListeningController _controller;
  late final BackgroundServiceController _bgController;
  bool _ownsController = false;
  bool _ownsBgController = false;
  bool _isAccessibilityEnabled = false;
  bool _wasPaused = false;
  DateTime? _pausedAt;
  bool _isShowingResumeSplash = false;
  final MethodChannelScreenAccessibilityService _screenAccessibility =
      MethodChannelScreenAccessibilityService();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.controller != null) {
      _controller = widget.controller!;
    } else {
      _controller = ListeningController.instance;
      _ownsController = false;
    }

    if (widget.backgroundServiceController != null) {
      _bgController = widget.backgroundServiceController!;
    } else {
      _bgController = BackgroundServiceController();
      _ownsBgController = true;
    }
    _bgController.initialize();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _controller.loadUseGeminiLivePreference();
      _controller.syncLatestConversation();
      _controller.startWakeWordMonitoring();
      _refreshAccessibilityStatus();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    final bool inBackground = state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached;
    _controller.isAppInBackground = inBackground;

    if (state == AppLifecycleState.paused) {
      _wasPaused = true;
      _pausedAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final bool shouldShowSplash = _wasPaused &&
          !_isShowingResumeSplash &&
          _pausedAt != null &&
          DateTime.now().difference(_pausedAt!) >=
              const Duration(milliseconds: 800) &&
          !_controller.state.isSessionActive &&
          !_controller.state.isListening &&
          _controller.state.status != ListeningStatus.requestingPermission;
      _wasPaused = false;
      _pausedAt = null;
      if (shouldShowSplash && mounted) {
        _showResumeSplash();
      }
    }

    if (!inBackground) {
      // Returned to visible application: hide floating overlay, sync conversation, and refresh permissions
      _controller.hideOverlay();
      _controller.syncLatestConversation();
      _bgController.checkPermissions();
      _refreshAccessibilityStatus();
    }
  }

  Future<void> _showResumeSplash() async {
    if (_isShowingResumeSplash || !mounted) return;
    _isShowingResumeSplash = true;
    try {
      await Navigator.of(context).push(
        PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: const Duration(milliseconds: 350),
          pageBuilder: (BuildContext context, Animation<double> anim,
                  Animation<double> secondaryAnim) =>
              const StartupSplashScreen(popOnComplete: true),
          transitionsBuilder: (BuildContext context, Animation<double> anim,
              Animation<double> secondaryAnim, Widget child) {
            return FadeTransition(opacity: anim, child: child);
          },
        ),
      );
    } finally {
      _isShowingResumeSplash = false;
    }
  }

  Future<void> _refreshAccessibilityStatus() async {
    final bool? enabled = await _screenAccessibility.checkAccessibilityEnabled();
    if (enabled != null && mounted && enabled != _isAccessibilityEnabled) {
      setState(() {
        _isAccessibilityEnabled = enabled;
      });
    }
    if (enabled == false) {
      final bool pausedForPayment =
          await _screenAccessibility.consumePausedForPaymentFlag();
      if (pausedForPayment && mounted) {
        Future<void>.delayed(const Duration(milliseconds: 2200), () {
          if (!mounted || _isAccessibilityEnabled) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text(
                'Screen Assistant was auto-paused for your payment app.',
              ),
              duration: const Duration(seconds: 6),
              action: SnackBarAction(
                label: 'Re-enable',
                onPressed: () => _screenAccessibility.openAccessibilitySettings(),
              ),
            ),
          );
        });
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsController && !_bgController.isEnabled) {
      _controller.dispose();
    }
    if (_ownsBgController) {
      _bgController.dispose();
    }
    super.dispose();
  }

  String _statusLabel(ListeningState state) {
    if (_controller.ttsService.isSpeaking || state.status == ListeningStatus.speaking) {
      return 'Speaking response...';
    }
    switch (state.status) {
      case ListeningStatus.sleeping:
      case ListeningStatus.wakeWordMonitoring:
      case ListeningStatus.idle:
        return 'Waiting to hear "${_controller.wakeWordPhrase}"...';
      case ListeningStatus.waking:
      case ListeningStatus.wakeWordDetected:
        return 'Waking up...';
      case ListeningStatus.connecting:
        return _controller.useGeminiLive
            ? 'Connecting to CALIO...'
            : 'Connecting to Voice...';
      case ListeningStatus.listening:
        return 'Listening for your command...';
      case ListeningStatus.thinking:
      case ListeningStatus.stopping:
        return 'Thinking...';
      case ListeningStatus.executing:
        return 'Executing action...';
      case ListeningStatus.awaitingInput:
        return 'Listening for your next turn...';
      case ListeningStatus.awaitingConfirmation:
        return 'Waiting for confirmation...';
      case ListeningStatus.speaking:
        return 'Speaking response...';
      case ListeningStatus.returningToSleep:
        return 'Going to sleep...';
      case ListeningStatus.transcribing:
        return 'Command received';
      case ListeningStatus.requestingPermission:
        return 'Initializing microphone...';
      case ListeningStatus.permissionDenied:
        return 'Microphone permission required.';
      case ListeningStatus.error:
        if (state.errorMessage != null &&
            state.errorMessage!.contains('Wake-word')) {
          return 'Wake-word detection unavailable.';
        }
        return _controller.useGeminiLive
            ? 'CALIO connection error.'
            : 'Voice connection error.';
    }
  }

  Color _statusColor(BuildContext context, ListeningState state) {
    final colorScheme = Theme.of(context).colorScheme;
    if (_controller.ttsService.isSpeaking || state.status == ListeningStatus.speaking) {
      return colorScheme.primary;
    }
    switch (state.status) {
      case ListeningStatus.listening:
      case ListeningStatus.awaitingInput:
      case ListeningStatus.waking:
      case ListeningStatus.wakeWordDetected:
        return colorScheme.error;
      case ListeningStatus.connecting:
      case ListeningStatus.thinking:
      case ListeningStatus.speaking:
      case ListeningStatus.wakeWordMonitoring:
      case ListeningStatus.sleeping:
        return colorScheme.primary;
      case ListeningStatus.permissionDenied:
      case ListeningStatus.error:
        return colorScheme.error;
      case ListeningStatus.executing:
      case ListeningStatus.awaitingConfirmation:
      case ListeningStatus.returningToSleep:
      case ListeningStatus.requestingPermission:
      case ListeningStatus.stopping:
      case ListeningStatus.transcribing:
        return colorScheme.secondary;
      case ListeningStatus.idle:
        return colorScheme.outline;
    }
  }

  void _showBatteryGuideDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (BuildContext ctx) {
        return AlertDialog(
          title: const Text('Vivo Battery Guidance'),
          content: const Text(
            'On Vivo and Funtouch OS devices, background tasks may be automatically suspended by the system battery manager.\n\n'
            'To ensure CALIO continuously listens in the background, set Battery usage to "Unrestricted" in App Info.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Close'),
            ),
            FilledButton.tonal(
              onPressed: () {
                Navigator.of(ctx).pop();
                _bgController.openAppSettings();
              },
              child: const Text('Open App Settings'),
            ),
          ],
        );
      },
    );
  }

  List<({String label, String url})> _extractSourceLinks(String rawMessage) {
    final List<({String label, String url})> links = <({String label, String url})>[];
    for (final String line in rawMessage.split('\n')) {
      final RegExpMatch? match = RegExp(r'(https?://\S+)').firstMatch(line);
      if (match != null) {
        final String url = match.group(1)!.trim();
        final String prefix = line.substring(0, match.start).replaceAll(RegExp(r':\s*$'), '').trim();
        final String label = prefix.isNotEmpty ? prefix : Uri.tryParse(url)?.host ?? 'Source';
        links.add((label: label, url: url));
      }
    }
    return links;
  }

  Future<void> _openSourceUrl(String url) async {
    try {
      const MethodChannel channel = MethodChannel('com.siribot.online_siribot/background_service');
      await channel.invokeMethod<bool>('openUrl', <String, dynamic>{'url': url});
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: url));
    }
  }

  Widget _buildAssistantResponseCard(
    BuildContext context,
    ActionExecutionResult result,
    ColorScheme colorScheme,
    TextTheme textTheme,
  ) {
    final String primaryText =
        (result.speechResponse != null && result.speechResponse!.trim().isNotEmpty)
            ? result.speechResponse!.trim()
            : result.message.trim();
    final List<({String label, String url})> sourceLinks = _extractSourceLinks(result.message);
    if (primaryText.isEmpty && sourceLinks.isEmpty) return const SizedBox.shrink();

    final bool isSuccess = result.isSuccess;
    final bool isRiskBlocked = result.isRiskBlocked;
    final bool isClarification = result.isClarification;

    final Color accentColor = isRiskBlocked
        ? colorScheme.error
        : (isClarification
            ? const Color(0xFFFFB74D)
            : (isSuccess ? const Color(0xFF81C784) : colorScheme.error));

    final bool useCalioLogo = !isRiskBlocked && !isClarification && isSuccess;

    final IconData icon = isRiskBlocked
        ? Icons.shield_outlined
        : (isClarification
            ? Icons.help_outline_rounded
            : Icons.error_outline_rounded);

    final String label = isRiskBlocked
        ? 'Security Safeguard'
        : (isClarification
            ? 'Clarification Needed'
            : (isSuccess ? 'CALIO Response' : 'Action Failed'));

    return GlassSurfaceCard(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(16),
      borderRadius: BorderRadius.circular(20),
      borderColor: accentColor.withValues(alpha: 0.35),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: EdgeInsets.all(useCalioLogo ? 4 : 6),
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: useCalioLogo
                    ? const CalioLogoMark(size: 18)
                    : Icon(icon, size: 15, color: accentColor),
              ),
              const SizedBox(width: 8),
              Text(
                label,
                style: textTheme.labelSmall?.copyWith(
                  color: accentColor,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (primaryText.isNotEmpty)
            SelectableText(
              primaryText,
              style: textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurface,
                height: 1.45,
              ),
            ),
          if (sourceLinks.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: sourceLinks.map((({String label, String url}) link) {
                return ActionChip(
                  avatar: const Icon(Icons.open_in_new_rounded, size: 14),
                  label: Text(
                    link.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall,
                  ),
                  onPressed: () => _openSourceUrl(link.url),
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;

    return ListenableBuilder(
      listenable: _controller,
      builder: (BuildContext context, Widget? child) {
        final ListeningState state = _controller.state;

        return Scaffold(
          appBar: AppBar(
            title: Row(
              children: [
                const CalioLogoMark(size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'CALIO',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.4,
                        ),
                      ),
                      Text(
                        'AI Voice Agent',
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurface.withValues(alpha: 0.55),
                          letterSpacing: 0.6,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: 'Reset session',
                onPressed: (state.isListening || state.isConnecting)
                    ? () => _controller.cancelListening()
                    : () => _controller.clearTranscript(),
              ),
              PopupMenuButton<String>(
                icon: const Icon(Icons.menu),
                tooltip: 'Menu',
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                onSelected: (String value) async {
                  if (value == 'conversation') {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (BuildContext context) =>
                            const ConversationHistoryScreen(),
                      ),
                    );
                  } else if (value == 'wake_word') {
                    _controller.pauseWakeWordMonitoring();
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (BuildContext context) =>
                            WakeWordScreen(listeningController: _controller),
                      ),
                    );
                    await _controller.resumeWakeWordMonitoring();
                  } else if (value == 'accounts') {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (BuildContext context) =>
                            ConnectedAccountsScreen(
                              emailManager: _controller.emailManager,
                            ),
                      ),
                    );
                  } else if (value == 'toggle_background') {
                    final bool next = !_bgController.isEnabled;
                    await _bgController.toggleBackgroundListening(next);
                  } else if (value == 'accessibility') {
                    if (!_isAccessibilityEnabled && context.mounted) {
                      final bool? proceed = await showDialog<bool>(
                        context: context,
                        builder: (BuildContext ctx) => AlertDialog(
                          title: const Text('Enable Screen Assistant'),
                          content: const Text(
                            'Screen Assistant lets CALIO read and tap buttons in other apps. '
                            'To keep your transactions safe, CALIO automatically turns it off whenever you open GPay, PhonePe, Paytm, or banking apps.',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.of(ctx).pop(false),
                              child: const Text('Cancel'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.of(ctx).pop(true),
                              child: const Text('Open Settings'),
                            ),
                          ],
                        ),
                      );
                      if (proceed == true) {
                        await _screenAccessibility.openAccessibilitySettings();
                      }
                    } else {
                      await _screenAccessibility.openAccessibilitySettings();
                    }
                  } else if (value == 'battery_guide') {
                    if (context.mounted) {
                      _showBatteryGuideDialog(context);
                    }
                  } else if (value == 'toggle_theme') {
                    await ThemeController.instance.toggleTheme();
                  } else if (value == 'toggle_gemini_live') {
                    final bool next = !_controller.useGeminiLive;
                    _controller.setUseGeminiLive(next);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            next
                                ? 'CALIO Live Voice enabled'
                                : 'Switched to Classic Voice',
                          ),
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    }
                  } else if (value == 'logout') {
                    await AuthService.instance.logout();
                    if (context.mounted) {
                      Navigator.of(context).pushAndRemoveUntil(
                        MaterialPageRoute<void>(
                          builder: (_) => const LoginScreen(),
                        ),
                        (Route<dynamic> route) => false,
                      );
                    }
                  }
                },
                itemBuilder: (BuildContext context) =>
                    <PopupMenuEntry<String>>[
                  if (AuthService.instance.currentUser != null) ...[
                    PopupMenuItem<String>(
                      enabled: false,
                      value: 'account_header',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            AuthService.instance.currentUser!.name,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: colorScheme.onSurface,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            AuthService.instance.currentUser!.email,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const PopupMenuDivider(),
                  ],
                  const PopupMenuItem<String>(
                    value: 'conversation',
                    child: Text('Conversation'),
                  ),
                  const PopupMenuItem<String>(
                    value: 'wake_word',
                    child: Text('Wake Word'),
                  ),
                  const PopupMenuItem<String>(
                    value: 'accounts',
                    child: Text('Connected Accounts'),
                  ),
                  PopupMenuItem<String>(
                    value: 'toggle_background',
                    child: ListenableBuilder(
                      listenable: _bgController,
                      builder: (BuildContext context, Widget? _) {
                        final bool isEnabled = _bgController.isEnabled;
                        final bool isRunning = _bgController.isRunning;
                        final String statusText = isEnabled
                            ? (isRunning ? 'Active' : 'Starting...')
                            : 'Off';
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Flexible(
                              child: Text(
                                'Background Listening',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              statusText,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: isEnabled && isRunning
                                    ? AppTheme.emeraldSuccess
                                    : colorScheme.outline,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'accessibility',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Flexible(
                          child: Text(
                            'Screen Assistant',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _isAccessibilityEnabled ? 'On' : 'Enable',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: _isAccessibilityEnabled
                                ? AppTheme.emeraldSuccess
                                : colorScheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'battery_guide',
                    child: Text('Battery Guidance'),
                  ),
                  PopupMenuItem<String>(
                    value: 'toggle_theme',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Flexible(
                          child: Text(
                            'Theme',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          Theme.of(context).brightness == Brightness.dark
                              ? 'Dark'
                              : 'Light',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: colorScheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem<String>(
                    value: 'toggle_gemini_live',
                    child: Text(
                      _controller.useGeminiLive
                          ? 'Voice Engine: CALIO Live (On)'
                          : 'Voice Engine: CALIO Live (Off)',
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem<String>(
                    value: 'logout',
                    child: Row(
                      children: [
                        Icon(
                          Icons.logout_rounded,
                          size: 18,
                          color: colorScheme.error,
                        ),
                        const SizedBox(width: 10),
                        Text(
                          'Logout',
                          style: TextStyle(
                            color: colorScheme.error,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(1.0),
              child: Divider(
                height: 1.0,
                color: colorScheme.outlineVariant.withValues(alpha: 0.3),
              ),
            ),
          ),
          body: Container(
            width: double.infinity,
            height: double.infinity,
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0, 0.72),
                radius: 0.95,
                colors: [
                  colorScheme.primary.withValues(alpha: 0.08),
                  theme.scaffoldBackgroundColor,
                ],
              ),
            ),
            child: SafeArea(
              child: Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 16,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Candidate Providers evaluation row (legacy ASR only)
                  if (!_controller.useGeminiLive) ...[
                    Row(
                      children: [
                        Text(
                          'ASR Candidate:',
                          style: textTheme.labelMedium?.copyWith(
                            color: colorScheme.outline,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: CandidateSelector(
                            selected: state.activeCandidate,
                            onSelected: (candidate) =>
                                _controller.selectCandidate(candidate),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                  ],

                  // Error Banner if present
                  if (state.hasError && state.errorMessage != null)
                    ErrorBanner(
                      errorMessage: state.errorMessage!,
                      canRetry: state.canRetry,
                      isPermissionDenied: state.isPermissionDenied,
                      onRetry: () => _controller.retry(),
                    ),

                  const SizedBox(height: 6),

                  // Transcripts Card (Interim + Final)
                  TranscriptDisplay(
                    interimTranscript: state.interimTranscript,
                    finalTranscript: state.finalTranscript,
                    isListening: state.isListening,
                    onClear: () => _controller.clearTranscript(),
                  ),

                  // SiriBot Assistant Response Card (AI Reasoning & Action feedback)
                  if (state.latestActionResult != null)
                    _buildAssistantResponseCard(
                      context,
                      state.latestActionResult!,
                      colorScheme,
                      textTheme,
                    ),

                  const SizedBox(height: 16),

                  // Status indicator badge
                  Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: _statusColor(context, state).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: _statusColor(context, state).withValues(alpha: 0.3),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (state.isListening || state.isConnecting)
                            Container(
                              width: 8,
                              height: 8,
                              margin: const EdgeInsets.only(right: 8),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: colorScheme.error,
                              ),
                            ),
                          Flexible(
                            child: Text(
                              _statusLabel(state),
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.labelMedium?.copyWith(
                                color: _statusColor(context, state),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 16),

                  // Central Interaction: Voice Orb (active) or Mic Button (standby)
                  Center(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 350),
                      switchInCurve: Curves.easeOutBack,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder:
                          (Widget child, Animation<double> animation) {
                        return ScaleTransition(
                          scale: animation,
                          child: FadeTransition(
                            opacity: animation,
                            child: child,
                          ),
                        );
                      },
                      child: (state.isListening ||
                              state.isConnecting ||
                              state.isSessionActive ||
                              state.status == ListeningStatus.wakeWordDetected ||
                              state.status == ListeningStatus.waking ||
                              state.status == ListeningStatus.thinking ||
                              state.status == ListeningStatus.speaking ||
                              state.status == ListeningStatus.awaitingInput ||
                              state.status == ListeningStatus.awaitingConfirmation ||
                              state.status == ListeningStatus.stopping ||
                              state.status == ListeningStatus.transcribing ||
                              state.status == ListeningStatus.returningToSleep ||
                              _controller.ttsService.isSpeaking)
                          ? VoiceOrbWidget(
                              key: const ValueKey('voice_orb_active'),
                              audioEnergy: state.audioEnergy,
                              onTap: () => _controller.stopListening(),
                            )
                          : MicButton(
                              key: const ValueKey('mic_button_standby'),
                              isListening: false,
                              audioEnergy: 0.0,
                              onTap: () {
                                if (state.hasError) {
                                    _controller.retry();
                                } else {
                                  _controller.startManualListening();
                                }
                              },
                            ),
                    ),
                  ),

                  const SizedBox(height: 16),

                  // Cancel button when active
                  if (state.isListening ||
                      state.isConnecting ||
                      state.isSessionActive ||
                      state.status == ListeningStatus.wakeWordDetected ||
                      state.status == ListeningStatus.waking ||
                      state.status == ListeningStatus.thinking ||
                      state.status == ListeningStatus.speaking ||
                      state.status == ListeningStatus.awaitingInput ||
                      state.status == ListeningStatus.awaitingConfirmation ||
                      state.status == ListeningStatus.stopping ||
                      state.status == ListeningStatus.transcribing ||
                      state.status == ListeningStatus.returningToSleep ||
                      _controller.ttsService.isSpeaking)
                    Center(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.close_rounded, size: 16),
                        label: const Text('Cancel'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: colorScheme.onSurface.withValues(alpha: 0.75),
                          side: BorderSide(
                            color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 8,
                          ),
                        ),
                        onPressed: () => _controller.cancelListening(),
                      ),
                    ),
                ],
              ),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(top: 6, bottom: 36),
                    child: SizedBox(
                      width: double.infinity,
                      child: Center(
                        child: CaldimPoweredByBadge(logoHeight: 38),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
