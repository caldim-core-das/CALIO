import '../../../listening/domain/services/sentence_completeness_evaluator.dart';
import '../models/spoken_meaning.dart';

/// Result of evaluating an utterance through the local Fast-Path classifier.
class FastPathResult {
  final bool isHit;
  final SpokenMeaning? meaning;
  final String? matchedAction;

  const FastPathResult({
    required this.isHit,
    this.meaning,
    this.matchedAction,
  });

  const FastPathResult.miss()
      : isHit = false,
        meaning = null,
        matchedAction = null;
}

/// Dynamic semantic fast-path evaluating unambiguous local device actions (app launching,
/// hardware toggles, clock time) to eliminate unnecessary 2-second cloud LLM latency
/// while preserving full dynamic NLU for complex queries.
class FastPathClassifier {
  /// Evaluates whether an utterance can be resolved deterministically on the local device.
  static FastPathResult evaluate(String utterance) {
    final String clean = utterance.trim();
    if (clean.isEmpty) return const FastPathResult.miss();

    final String lower = clean.toLowerCase();

    // 0. Incomplete sentence fragment exclusion: Never fast-path or execute incomplete utterances
    if (SentenceCompletenessEvaluator.isIncomplete(clean)) {
      return const FastPathResult.miss();
    }

    // 1. Chained or compound task exclusion: if the utterance contains task conjunctions,
    // it MUST route to the cloud Task Planner / Brain!
    if (lower.contains(' and send ') ||
        lower.contains(' and compose ') ||
        lower.contains(' and message ') ||
        lower.contains(' and write ') ||
        lower.contains(' and tell ') ||
        lower.contains(' and play ') ||
        lower.contains(' and remind ') ||
        lower.contains(' and schedule ')) {
      return const FastPathResult.miss();
    }

    // 2. Simple App Launching: "open <app>", "launch <app>", "start <app>"
    final RegExp appOpenRegex = RegExp(
      r'^(?:please\s+)?(?:open|launch|start)\s+(?:the\s+)?([a-zA-Z0-9\s._-]+)$',
      caseSensitive: false,
    );
    final Match? appMatch = appOpenRegex.firstMatch(clean);
    if (appMatch != null) {
      final String candidate = appMatch.group(1)!.replaceAll('.', '').trim();
      final String candidateLower = candidate.toLowerCase();

      // Exclude generic/ambiguous keywords that require cloud reasoning
      const Set<String> nonAppKeywords = <String>{
        'email', 'mail', 'my email', 'gmail and send', 'camera',
        'settings', 'wifi', 'bluetooth', 'flashlight', 'volume'
      };

      final bool isDescriptivePhrase = candidateLower.contains(' where ') ||
          candidateLower.contains(' that ') ||
          candidateLower.contains(' which ') ||
          candidateLower.split(RegExp(r'\s+')).length > 3;

      if (!isDescriptivePhrase && !nonAppKeywords.contains(candidateLower) && candidate.isNotEmpty && candidate.length > 1) {
        return FastPathResult(
          isHit: true,
          matchedAction: 'open_app',
          meaning: SpokenMeaning(
            rawText: clean,
            intent: IntentType.appOpen,
            slots: <String, MeaningSlot>{
              'app_name': MeaningSlot(key: 'app_name', value: candidateLower),
            },
          ),
        );
      }
    }

    // 4. Flashlight / Torch hardware control
    if (lower == 'turn on flashlight' ||
        lower == 'turn on the flashlight' ||
        lower == 'turn on torch' ||
        lower == 'flashlight on' ||
        lower == 'torch on') {
      return FastPathResult(
        isHit: true,
        matchedAction: 'flashlight_on',
        meaning: SpokenMeaning(
          rawText: clean,
          intent: IntentType.deviceControl,
          slots: const <String, MeaningSlot>{
            'setting_target': MeaningSlot(key: 'setting_target', value: 'flashlight'),
            'setting_state': MeaningSlot(key: 'setting_state', value: 'true'),
          },
        ),
      );
    }

    if (lower == 'turn off flashlight' ||
        lower == 'turn off the flashlight' ||
        lower == 'turn off torch' ||
        lower == 'flashlight off' ||
        lower == 'torch off') {
      return FastPathResult(
        isHit: true,
        matchedAction: 'flashlight_off',
        meaning: SpokenMeaning(
          rawText: clean,
          intent: IntentType.deviceControl,
          slots: const <String, MeaningSlot>{
            'setting_target': MeaningSlot(key: 'setting_target', value: 'flashlight'),
            'setting_state': MeaningSlot(key: 'setting_state', value: 'false'),
          },
        ),
      );
    }

    // 5. Explicit Volume level controls
    final RegExp volumeRegex = RegExp(r'^(?:set\s+)?volume\s+(?:to\s+)?(\d{1,3})(?:%)?$', caseSensitive: false);
    final Match? volMatch = volumeRegex.firstMatch(clean);
    if (volMatch != null) {
      final int level = int.tryParse(volMatch.group(1)!) ?? 50;
      final int bounded = level.clamp(0, 100);
      return FastPathResult(
        isHit: true,
        matchedAction: 'set_volume',
        meaning: SpokenMeaning(
          rawText: clean,
          intent: IntentType.deviceControl,
          slots: <String, MeaningSlot>{
            'setting_target': const MeaningSlot(key: 'setting_target', value: 'volume'),
            'setting_value': MeaningSlot(key: 'setting_value', value: bounded.toString()),
          },
        ),
      );
    }

    // 6. Device status query
    if (lower == 'what is my battery percentage' ||
        lower == 'check battery' ||
        lower == 'battery status' ||
        lower == 'device status') {
      return FastPathResult(
        isHit: true,
        matchedAction: 'device_status',
        meaning: SpokenMeaning(
          rawText: clean,
          intent: IntentType.deviceControl,
          slots: const <String, MeaningSlot>{
            'setting_target': MeaningSlot(key: 'setting_target', value: 'status'),
          },
        ),
      );
    }

    // 7. Unambiguous Alarm setting for today: "Set alarm for 5 PM today", "Set an alarm for 7 AM", "Wake me up at 6:30 AM"
    // Note: "tomorrow" is excluded from fast-path so it routes through date-aware orchestration.
    final RegExp alarmRegex = RegExp(
      r'^(?:please\s+)?(?:set\s+(?:an?\s+)?alarm\s+(?:for\s+)?|wake\s+me\s+up\s+at\s+)(\d{1,2})(?::(\d{2}))?\s*(am|pm)?(?:\s+(?:today|tonight))?$',
      caseSensitive: false,
    );
    final Match? alarmMatch = alarmRegex.firstMatch(clean);
    if (alarmMatch != null) {
      int hour = int.parse(alarmMatch.group(1)!);
      final int minutes = alarmMatch.group(2) != null ? int.parse(alarmMatch.group(2)!) : 0;
      final String? period = alarmMatch.group(3)?.toUpperCase();
      if (period == 'PM' && hour < 12) {
        hour += 12;
      } else if (period == 'AM' && hour == 12) {
        hour = 0;
      }
      final String formattedTime =
          '${hour % 12 == 0 ? 12 : hour % 12}:${minutes.toString().padLeft(2, '0')} ${hour >= 12 ? 'PM' : 'AM'}';
      return FastPathResult(
        isHit: true,
        matchedAction: 'set_alarm',
        meaning: SpokenMeaning(
          rawText: clean,
          intent: IntentType.alarmSet,
          slots: <String, MeaningSlot>{
            'hour': MeaningSlot(key: 'hour', value: hour.toString()),
            'minutes': MeaningSlot(key: 'minutes', value: minutes.toString()),
            'formatted_time': MeaningSlot(key: 'formatted_time', value: formattedTime),
          },
        ),
      );
    }

    // 8. Bare email initiation (without subject/body):
    // e.g. "Send an email to sarah@example.com", "I want to send a mail to my manager"
    final RegExp emailInitRegex = RegExp(
      r'^(?:i\s+(?:want|need|would\s+like)\s+to\s+|please\s+|can\s+you\s+)?(?:send|compose|write|draft)\s+(?:an?\s+)?(?:e-?mail|mail)\s+to\s+(.+)$',
      caseSensitive: false,
    );
    final Match? emailInitMatch = emailInitRegex.firstMatch(clean);
    if (emailInitMatch != null &&
        !lower.contains(' subject ') &&
        !lower.contains(' body ') &&
        !lower.contains(' saying ') &&
        !lower.contains(' about ')) {
      final String target = emailInitMatch.group(1)!.trim();
      final bool isEmailAddr =
          RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(target);
      if (isEmailAddr) {
        return FastPathResult(
          isHit: true,
          matchedAction: 'email_initiation',
          meaning: SpokenMeaning(
            rawText: clean,
            intent: IntentType.normalConversation,
            slots: <String, MeaningSlot>{
              'recipient': MeaningSlot(key: 'recipient', value: target),
              'response': MeaningSlot(
                key: 'response',
                value: 'Sure, I\'ll draft an email to $target. What should the subject line be?',
              ),
            },
          ),
        );
      } else if (target.split(RegExp(r'\s+')).length <= 3) {
        return FastPathResult(
          isHit: true,
          matchedAction: 'email_initiation',
          meaning: SpokenMeaning(
            rawText: clean,
            intent: IntentType.normalConversation,
            slots: <String, MeaningSlot>{
              'target_hint': MeaningSlot(key: 'target_hint', value: target),
              'response': const MeaningSlot(
                key: 'response',
                value: "Sure, I can help with that email. What is the recipient's email address?",
              ),
            },
          ),
        );
      }
    }

    return const FastPathResult.miss();
  }
}
