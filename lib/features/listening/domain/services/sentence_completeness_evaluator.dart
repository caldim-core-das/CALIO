import '../../../performance/domain/services/confirmation_gate.dart';

/// Linguistic and semantic evaluator that determines whether a recognized speech
/// utterance represents a syntactically and semantically complete user command,
/// or an incomplete speech fragment requiring further continuation.
class SentenceCompletenessEvaluator {
  const SentenceCompletenessEvaluator._();

  /// Trailing prepositions that require a complement / object.
  static const Set<String> _trailingPrepositions = <String>{
    'to', 'for', 'with', 'about', 'at', 'in', 'on', 'from', 'of', 'by',
    'into', 'onto', 'upon', 'via', 'towards', 'toward', 'through',
    'against', 'during', 'between', 'under', 'over', 'behind',
  };

  /// Trailing coordinating or subordinating conjunctions.
  static const Set<String> _trailingConjunctions = <String>{
    'and', 'or', 'but', 'because', 'if', 'then', 'so', 'as', 'while',
    'though', 'although', 'unless', 'either', 'neither', 'nor', 'yet',
  };

  /// Trailing determiners, articles, and possessives that require a following noun.
  static const Set<String> _trailingDeterminers = <String>{
    'a', 'an', 'the', 'my', 'your', 'his', 'her', 'their', 'our', 'its',
    'this', 'that', 'these', 'those', 'some', 'any', 'every', 'each',
  };

  /// Trailing modals and infinitive markers.
  static const Set<String> _trailingModalsAndInfinitives = <String>{
    'to', 'will', 'would', 'shall', 'should', 'can', 'could', 'may',
    'might', 'must',
  };

  /// Transitive command verbs that demand a direct object in imperative sentences.
  static const Set<String> _transitiveImperativeVerbs = <String>{
    'open', 'launch', 'start', 'play', 'show', 'call', 'dial',
    'text', 'message', 'email', 'mail', 'send', 'set', 'create',
    'add', 'schedule', 'search', 'find', 'calculate', 'explain',
    'define', 'remind',
  };

  /// Incomplete sentence starter patterns (e.g. "I want to send an email to", "Can you help me with", "Please open").
  static final List<RegExp> _incompletePatterns = <RegExp>[
    // "I want to send an email to", "Send an email to", "Compose a mail to"
    RegExp(r'^(?:i\s+(?:want|need|wish)\s+to\s+)?(?:send|compose|write|draft)\s+(?:an?\s+)?(?:e-?mail|mail|message|text)\s+(?:to|for)\s*$', caseSensitive: false),
    // "Send this to my", "Send that to"
    RegExp(r'^(?:send|forward|share|show)\s+(?:this|it|that)\s+to(?:\s+my)?\s*$', caseSensitive: false),
    // "Please open", "Can you open", "Just launch"
    RegExp(r'^(?:please\s+|can\s+you\s+(?:please\s+)?|could\s+you\s+(?:please\s+)?|just\s+)?(?:open|launch|start|play)\s*$', caseSensitive: false),
    // "I need you to", "I want you to", "I want to"
    RegExp(r'^(?:i\s+(?:need|want)\s+you\s+to|i\s+(?:need|want|wish)\s+to|i\x27d\s+like\s+to)\s*$', caseSensitive: false),
    // "Can you help me with", "Help me with"
    RegExp(r'^(?:can\s+you\s+(?:please\s+)?|could\s+you\s+(?:please\s+)?|please\s+)?help\s+(?:me\s+)?with\s*$', caseSensitive: false),
    // "Tell me about", "Look up information about"
    RegExp(r'^(?:tell|inform)\s+me\s+about\s*$', caseSensitive: false),
    // "Remind me to"
    RegExp(r'^(?:remind\s+me\s+to)\s*$', caseSensitive: false),
    // "What is the", "Where is the", "Who is the", "Why is the"
    RegExp(r'^(?:what|where|who|why|when|how)\s+(?:is|are|was|were|does|do|did)\s+(?:the|a|an)\s*$', caseSensitive: false),
  ];

  /// Evaluates whether an utterance is clearly incomplete.
  static bool isIncomplete(String text) {
    final String clean = text.trim();
    if (clean.isEmpty) return true;

    // 0. Pure short affirmative/negative confirmations (e.g. "Yes", "Yes, do it", "Aama", "Sari", "No")
    //    must NEVER be flagged incomplete; avoid matching partial clauses ending in prepositions like "send ... to".
    final List<String> roughWords = clean.toLowerCase().split(RegExp(r'\s+'));
    if (roughWords.length <= 3 &&
        !_trailingPrepositions.contains(roughWords.last) &&
        !_trailingConjunctions.contains(roughWords.last) &&
        !_trailingDeterminers.contains(roughWords.last) &&
        (ConfirmationGate.isAffirmative(clean) || ConfirmationGate.isNegative(clean))) {
      return false;
    }

    // 1. Trailing suspensive punctuation (e.g. "...", "..", "-")
    if (clean.endsWith('...') || clean.endsWith('..') || clean.endsWith('-') || clean.endsWith('—')) {
      return true;
    }

    // 2. Pattern-based structural checks
    final String cleanLower = clean.toLowerCase();
    for (final RegExp pat in _incompletePatterns) {
      if (pat.hasMatch(cleanLower)) {
        return true;
      }
    }

    // 3. Tokenize words (stripping internal punctuation)
    final List<String> words = cleanLower
        .replaceAll(RegExp(r'[^\w\s]'), '')
        .split(RegExp(r'\s+'))
        .where((String w) => w.isNotEmpty)
        .toList();

    if (words.isEmpty) return true;

    final String lastWord = words.last;

    // 4. Trailing preposition
    if (_trailingPrepositions.contains(lastWord)) {
      return true;
    }

    // 5. Trailing conjunction
    if (_trailingConjunctions.contains(lastWord)) {
      return true;
    }

    // 6. Trailing determiner / article / possessive
    if (_trailingDeterminers.contains(lastWord)) {
      return true;
    }

    // 7. Trailing modal / infinitive marker
    if (_trailingModalsAndInfinitives.contains(lastWord)) {
      return true;
    }

    // 8. Transitive command verb with no complement (e.g. "Please open", "Launch", "Play")
    if (_transitiveImperativeVerbs.contains(lastWord)) {
      // If words are only polite modifiers + transitive verb (e.g. "Please open", "Can you play")
      if (words.length <= 4) {
        if (words.contains('dont') || words.contains('not')) {
          return false;
        }
        // Noun-like words ("email", "mail", "message", "call", "text") preceded by
        // a determiner/possessive or another verb (e.g. "open my email", "check mail")
        // are complete direct objects, not incomplete trailing verbs.
        if (words.length >= 2) {
          final String prev = words[words.length - 2];
          const Set<String> determinersOrVerbs = <String>{
            'my', 'the', 'a', 'an', 'your', 'this', 'that', 'new', 'all',
            'open', 'check', 'read', 'delete', 'clear', 'send',
          };
          if (determinersOrVerbs.contains(prev)) {
            return false;
          }
        }
        return true;
      }
    }

    // 9. Trailing "you" or "me" after modal/auxiliary (e.g. "Can you", "Could you", "Tell me")
    if (lastWord == 'you' && words.length >= 2) {
      final String prev = words[words.length - 2];
      if (prev == 'can' || prev == 'could' || prev == 'would' || prev == 'will' || prev == 'should') {
        return true;
      }
    }
    if (lastWord == 'me' && words.length >= 2) {
      final String prev = words[words.length - 2];
      if (prev == 'tell' || prev == 'help' || prev == 'remind' || prev == 'show' || prev == 'give') {
        return true;
      }
    }

    return false;
  }

  /// Convenience helper: true if the utterance is complete.
  static bool isComplete(String text) => !isIncomplete(text);

  /// Generates a natural, friendly spoken recovery prompt for an abandoned incomplete fragment.
  static String generateRecoveryPrompt(String incompleteFragment) {
    final String clean = incompleteFragment.trim().toLowerCase();
    if (clean.contains('email') || clean.contains('mail')) {
      return "Whom would you like to send the email to?";
    }
    if (clean.contains('open') || clean.contains('launch')) {
      return "Which application would you like to open?";
    }
    if (clean.contains('play')) {
      return "What would you like to play?";
    }
    if (clean.contains('call') || clean.contains('dial')) {
      return "Whom would you like to call?";
    }
    if (clean.contains('message') || clean.contains('text')) {
      return "Whom would you like to message?";
    }
    if (clean.contains('alarm')) {
      return "What time would you like to set the alarm for?";
    }
    return "I'm listening. Please go ahead and complete what you'd like to do.";
  }
}

/// Utility for merging successive ASR segments in the same conversational turn
/// ensuring zero word loss and zero duplicated words.
class TranscriptSegmentMerger {
  const TranscriptSegmentMerger._();

  static String merge(String previous, String incoming) {
    String prev = previous.trim();
    final String inc = incoming.trim();
    if (prev.isEmpty) return inc;
    if (inc.isEmpty) return prev;

    // Strip trailing suspensive ellipsis or dashes from previous segment before merging
    prev = prev.replaceAll(RegExp(r'(\.\.\.+|\.\.+|\-+$)'), '').trimRight();
    if (prev.isEmpty) return inc;

    final String prevLower = prev.toLowerCase();
    final String incLower = inc.toLowerCase();

    // If incoming already starts with or contains previous, incoming is the fuller transcript
    if (incLower.startsWith(prevLower)) {
      return inc;
    }
    if (prevLower == incLower || prevLower.endsWith(incLower)) {
      return prev;
    }

    // Word-level suffix/prefix overlap check
    final List<String> prevWords = prev.split(RegExp(r'\s+'));
    final List<String> incWords = inc.split(RegExp(r'\s+'));

    final int maxOverlap = prevWords.length < incWords.length ? prevWords.length : incWords.length;
    for (int k = maxOverlap; k >= 1; k--) {
      final List<String> prevSuffix = prevWords.sublist(prevWords.length - k);
      final List<String> incPrefix = incWords.sublist(0, k);

      final String s1 = prevSuffix.join(' ').toLowerCase().replaceAll(RegExp(r'[^\w\s]'), '');
      final String s2 = incPrefix.join(' ').toLowerCase().replaceAll(RegExp(r'[^\w\s]'), '');

      if (s1 == s2) {
        final String nonOverlappingInc = incWords.sublist(k).join(' ');
        if (nonOverlappingInc.isEmpty) {
          return prev;
        }
        return '$prev $nonOverlappingInc';
      }
    }

    return '$prev $inc';
  }
}
