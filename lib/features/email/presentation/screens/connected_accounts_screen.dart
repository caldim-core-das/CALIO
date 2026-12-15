import 'package:flutter/material.dart';
import '../../../integration/oauth/oauth_token_manager.dart';
import '../../domain/models/email_draft.dart';
import '../../domain/services/universal_email_manager.dart';

/// Screen allowing the user to view and manage connected email accounts (Gmail OAuth).
class ConnectedAccountsScreen extends StatefulWidget {
  final UniversalEmailManager? emailManager;
  final String userId;

  const ConnectedAccountsScreen({
    super.key,
    this.emailManager,
    this.userId = 'default_user',
  });

  @override
  State<ConnectedAccountsScreen> createState() => _ConnectedAccountsScreenState();
}

class _ConnectedAccountsScreenState extends State<ConnectedAccountsScreen> {
  late final UniversalEmailManager _emailManager;
  bool _isLoading = true;
  bool _isActionInProgress = false;
  AuthConnectionState _connectionState = AuthConnectionState.disconnected;
  String? _connectedEmail;
  String? _errorMessage;

  bool get _isGmailConnected =>
      _connectionState != AuthConnectionState.disconnected &&
      _connectionState != AuthConnectionState.connecting;

  @override
  void initState() {
    super.initState();
    _emailManager = widget.emailManager ?? UniversalEmailManager();
    _loadConnectionState();
  }

  Future<void> _loadConnectionState() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final AuthConnectionState state =
          await _emailManager.authManager.restoreConnectionState(widget.userId, 'gmail');
      final bool connected = state != AuthConnectionState.disconnected;
      final String? email = connected
          ? await _emailManager.authManager.getConnectedEmail(widget.userId, 'gmail')
          : null;

      if (mounted) {
        setState(() {
          _connectionState = state;
          _connectedEmail = email;
          _isLoading = false;
        });
      }
    } catch (e) {
      // Preserve connected email if already known; do not drop to disconnected on transient errors
      final String? existingEmail =
          await _emailManager.authManager.getConnectedEmail(widget.userId, 'gmail');
      if (mounted) {
        setState(() {
          if (existingEmail != null) {
            _connectionState = AuthConnectionState.temporarilyUnavailable;
            _connectedEmail = existingEmail;
          }
          _errorMessage = 'Unable to check account connection right now. Please try again.';
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _handleConnectGmail() async {
    setState(() {
      _isActionInProgress = true;
      _connectionState = AuthConnectionState.connecting;
      _errorMessage = null;
    });

    try {
      final EmailOperationResult result = await _emailManager.connectAccount(widget.userId, provider: 'gmail');
      if (mounted) {
        if (result.isSuccess) {
          await _loadConnectionState();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(result.message),
                backgroundColor: Colors.green.shade700,
              ),
            );
          }
        } else {
          setState(() {
            _errorMessage = result.message;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(result.message),
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        final String raw = e.toString();
        final String lower = raw.toLowerCase();
        String err;
        if (raw.contains('serverClientId') || raw.contains('clientConfigurationError')) {
          _showWebClientIdGuideDialog();
          err = 'Google sign-in is not configured for this build.';
        } else if (lower.contains('canceled') || lower.contains('cancelled')) {
          err = 'Google sign-in was cancelled.';
        } else {
          err = 'Unable to connect your Google account right now. Please try again.';
        }
        setState(() {
          _errorMessage = err;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(err),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isActionInProgress = false;
        });
        await _loadConnectionState();
      }
    }
  }

  void _showWebClientIdGuideDialog() {
    showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Row(
          children: <Widget>[
            Icon(Icons.info_outline, color: Colors.blue),
            SizedBox(width: 8),
            Text('Web Client ID Required'),
          ],
        ),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                'Google Sign-In 7.x uses Android Credential Manager, which requires a Web Application OAuth Client ID from Google Cloud project "siribot-515907".',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              SizedBox(height: 12),
              Text('How to create it:'),
              SizedBox(height: 6),
              Text('1. Open Google Cloud Console > APIs & Services > Credentials.'),
              Text('2. Click "+ CREATE CREDENTIALS" > "OAuth client ID".'),
              Text('3. Application type: Select "Web application".'),
              Text('4. Name: e.g. "Jarvis Web Client". Click "CREATE".'),
              Text('5. Copy the generated Web Client ID (ends with .apps.googleusercontent.com).'),
              SizedBox(height: 12),
              Text(
                'Note: Never copy or share the Client Secret. Only the public Web Client ID is used.',
                style: TextStyle(fontStyle: FontStyle.italic),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Got It'),
          ),
        ],
      ),
    );
  }

  Future<void> _handleDisconnectGmail() async {
    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Disconnect Gmail?'),
        content: const Text(
          'Jarvis will revoke access and delete stored credentials from your device. '
          'Future email composition will fall back to external Android intents.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Disconnect'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() {
      _isActionInProgress = true;
      _errorMessage = null;
    });

    try {
      final EmailOperationResult result = await _emailManager.disconnectAccount(widget.userId, provider: 'gmail');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(result.message),
            backgroundColor: Colors.grey.shade800,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Disconnection error: $e'),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isActionInProgress = false;
        });
        await _loadConnectionState();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Connected Accounts'),
        actions: <Widget>[
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Refresh',
            onPressed: _isLoading || _isActionInProgress ? null : _loadConnectionState,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              children: <Widget>[
                // Gmail Integration Card
                Card(
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(
                      color: _isGmailConnected
                          ? const Color(0xFF34D399).withValues(alpha: 0.45)
                          : colorScheme.outlineVariant.withValues(alpha: 0.55),
                      width: 1.2,
                    ),
                  ),
                  color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.85),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: colorScheme.primary.withValues(alpha: 0.12),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.mail_rounded,
                                color: colorScheme.primary,
                                size: 28,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Row(
                                    children: <Widget>[
                                      Text(
                                        'Google / Gmail',
                                        style: textTheme.titleMedium?.copyWith(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                       if (_isGmailConnected)
                                         Container(
                                           padding: const EdgeInsets.symmetric(
                                             horizontal: 8,
                                             vertical: 2,
                                           ),
                                           decoration: BoxDecoration(
                                             color: (_connectionState == AuthConnectionState.connected
                                                     ? Colors.green
                                                     : Colors.orange)
                                                 .withValues(alpha: 0.18),
                                             borderRadius: BorderRadius.circular(12),
                                             border: Border.all(
                                               color: (_connectionState == AuthConnectionState.connected
                                                       ? Colors.green
                                                       : Colors.orange)
                                                   .withValues(alpha: 0.6),
                                             ),
                                           ),
                                           child: Row(
                                             mainAxisSize: MainAxisSize.min,
                                             children: <Widget>[
                                               Icon(
                                                 _connectionState == AuthConnectionState.connected
                                                     ? Icons.check_circle_rounded
                                                     : Icons.sync_problem_rounded,
                                                 color: _connectionState == AuthConnectionState.connected
                                                     ? Colors.green
                                                     : Colors.orange,
                                                 size: 13,
                                               ),
                                               const SizedBox(width: 4),
                                               Text(
                                                 _connectionState == AuthConnectionState.connected
                                                     ? 'Connected'
                                                     : _connectionState == AuthConnectionState.tokenRefreshRequired
                                                         ? 'Token Refreshing'
                                                         : 'Temporarily Unavailable',
                                                 style: TextStyle(
                                                   color: _connectionState == AuthConnectionState.connected
                                                       ? Colors.green
                                                       : Colors.orange,
                                                   fontSize: 11,
                                                   fontWeight: FontWeight.w600,
                                                 ),
                                               ),
                                             ],
                                           ),
                                         ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    _isGmailConnected
                                        ? (_connectedEmail ?? 'Connected with Google')
                                        : 'Not connected',
                                    style: textTheme.bodySmall?.copyWith(
                                      color: _isGmailConnected
                                          ? colorScheme.onSurface
                                          : colorScheme.outline,
                                      fontWeight: _isGmailConnected
                                          ? FontWeight.w500
                                          : FontWeight.normal,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        const Divider(height: 1),
                        const SizedBox(height: 12),
                        Text(
                          _isGmailConnected
                            ? 'Jarvis is authenticated to create, update, review, and delete drafts directly via the official Gmail REST API.'
                            : 'Connect your Gmail account so Jarvis can manage drafts and execute voice email commands directly.',
                          style: textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            height: 1.4,
                          ),
                        ),
                        if (_isGmailConnected) ...<Widget>[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              children: <Widget>[
                                Icon(Icons.shield_outlined, size: 14, color: colorScheme.primary),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Scope: https://www.googleapis.com/auth/gmail.compose',
                                    style: textTheme.labelSmall?.copyWith(
                                      fontFamily: 'monospace',
                                      fontSize: 10,
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: <Widget>[
                            if (_isActionInProgress)
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 16),
                                child: SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(strokeWidth: 2.5),
                                ),
                              )
                            else if (_isGmailConnected)
                              OutlinedButton.icon(
                                icon: const Icon(Icons.link_off_rounded, size: 18),
                                label: const Text('Disconnect'),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: colorScheme.error,
                                  side: BorderSide(color: colorScheme.error.withValues(alpha: 0.5)),
                                ),
                                onPressed: _handleDisconnectGmail,
                              )
                            else
                              FilledButton.icon(
                                icon: const Icon(Icons.login_rounded, size: 18),
                                label: const Text('Connect Google Account'),
                                onPressed: _handleConnectGmail,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),

                if (_errorMessage != null) ...<Widget>[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: colorScheme.errorContainer.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colorScheme.error.withValues(alpha: 0.4)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Icon(Icons.error_outline_rounded, size: 20, color: colorScheme.error),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _errorMessage!,
                            style: textTheme.bodySmall?.copyWith(color: colorScheme.onErrorContainer),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 20),

                // Security & Privacy Notice Card
                Card(
                  elevation: 0,
                  color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.25),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(
                      color: colorScheme.outlineVariant.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Icon(Icons.lock_outline_rounded, size: 18, color: colorScheme.primary),
                            const SizedBox(width: 8),
                            Text(
                              'Security & Permissions Notice',
                              style: textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '• Minimum Permissions: Jarvis requests only the gmail.compose scope. It does not read your full mailbox or inbox.\n'
                          '• Explicit Send Confirmation: Jarvis will NEVER send an email without your explicit confirmation (e.g., "Yes, send it").\n'
                          '• Local Credential Storage: Tokens are managed by Google Play Services and secured locally on your device.',
                          style: textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
