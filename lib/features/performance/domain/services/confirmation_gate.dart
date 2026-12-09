import 'conversation_context_tracker.dart';

/// Centralized safety gate enforcing explicit user confirmation for sensitive,
/// external, or irreversible actions in Jarvis.
class ConfirmationGate {
  final ConversationContextTracker? contextTracker;

  ConfirmationGate({this.contextTracker});

  /// Evaluates whether a tool and its action require explicit user confirmation.
  static bool isConfirmationRequired({
    required String toolName,
    Map<String, dynamic> arguments = const <String, dynamic>{},
  }) {
    final String tool = toolName.trim().toLowerCase();
    switch (tool) {
      case 'place_phone_call':
      case 'send_message':
        return true;
      case 'clear_user_memories':
        return true;
      case 'manage_user_memory':
        final String action = (arguments['action'] as String? ?? '').toLowerCase();
        return action == 'clear' || action == 'clear_all';
      case 'manage_email':
        final String action = (arguments['action'] as String? ?? '').toLowerCase();
        // Composing / sending requires confirmation; reading draft aloud does not
        return action == 'compose' || action == 'send';
      case 'manage_tasks_notes':
        final String action = (arguments['action'] as String? ?? '').toLowerCase();
        return action == 'delete' || action == 'complete';
      case 'manage_calendar':
        final String action = (arguments['action'] as String? ?? '').toLowerCase();
        return action == 'create';
      case 'manage_alarm':
      case 'set_alarm':
        final String action = (arguments['action'] as String? ?? 'set').toLowerCase();
        return action == 'set' || action == 'cancel' || action == 'update';
      default:
        return false;
    }
  }

  /// Checks if an utterance expresses affirmative user confirmation specifically for an email send action.
  /// Strict safety: "looks good", "perfect", "okay", "done" do NOT authorize sending!
  static bool isAffirmativeForEmailSend(String text) {
    if (isNegative(text)) return false;
    final String lower = text.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9\s]'), '');
    final List<String> explicitSendPhrases = <String>[
      'send', 'send it', 'send the email', 'send the mail', 'send it now',
      'yes send', 'yes send it', 'yes please send', 'go ahead and send',
      'ok send', 'okay send', 'please send', 'proceed', 'confirm', 'yes proceed',
      'yes', 'yes please', 'do it', 'yes do it',
      'aama', 'aamam', 'aamaam', 'sari', 'seri', 'seiyunga', 'seyunga',
      'anuppunga', 'anupunga', 'ஆமா', 'ஆமாம்', 'சரி', 'செய்யுங்கள்', 'அனுப்புங்க'
    ];
    for (final String phrase in explicitSendPhrases) {
      if (lower == phrase || lower.startsWith('$phrase ') || lower.endsWith(' $phrase') || lower.contains(' $phrase ')) {
        return true;
      }
    }
    return false;
  }

  /// Checks if an utterance expresses affirmative user confirmation.
  static bool isAffirmative(String text) {
    if (isNegative(text)) return false;
    final String lower = text
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (lower.isEmpty) return false;
    final List<String> affirmativePhrases = <String>[
      'yes', 'yeah', 'yep', 'sure', 'ok', 'okay', 'alright', 'fine',
      'proceed', 'send', 'send it', 'call', 'call her', 'call him', 'call them',
      'do it', 'yes do it', 'confirm', 'go ahead', 'set it', 'set the alarm',
      'please send', 'please do', 'yes proceed', 'yes send', 'yes please',
      'looks good', 'that looks good', 'sounds good', 'send the mail',
      'send the email', 'send it now', 'open and send', 'it looks good',
      'yes it looks good', 'yes that looks good', 'all good', 'looks great',
      'perfect', 'go ahead and send', 'yes please send', 'ok send', 'okay send',
      // Tamil & Tanglish affirmations
      'aama', 'aamam', 'aamaam', 'ama', 'amam', 'sari', 'seri',
      'seiyunga', 'seyunga', 'pannunga', 'ok pannunga', 'okay pannunga',
      'ஆமா', 'ஆமாம்', 'சரி', 'செய்யுங்கள்', 'பண்ணுங்க',
    ];
    for (final String phrase in affirmativePhrases) {
      if (lower == phrase ||
          lower.startsWith('$phrase ') ||
          lower.endsWith(' $phrase') ||
          lower.contains(' $phrase ')) {
        return true;
      }
    }
    return false;
  }

  /// Checks if an utterance expresses negative user cancellation.
  static bool isNegative(String text) {
    final String lower = text
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (lower.isEmpty) return false;
    final List<String> negativePhrases = <String>[
      'no', 'nope', 'dont', 'dont send', 'cancel', 'stop',
      'never mind', 'nevermind', 'discard', 'abort', 'no dont',
      'no dont send', 'do not send', 'dont send it', 'no do not',
      'do not', 'no cancel', 'hold on',
      // Tamil & Tanglish negatives
      'vendaam', 'vendam', 'venam', 'illa', 'illai',
      'வேண்டாம்', 'இல்ல', 'இல்லை',
    ];
    for (final String phrase in negativePhrases) {
      if (lower == phrase ||
          lower.startsWith('$phrase ') ||
          lower.endsWith(' $phrase') ||
          lower.contains(' $phrase ')) {
        return true;
      }
    }
    return false;
  }
}
