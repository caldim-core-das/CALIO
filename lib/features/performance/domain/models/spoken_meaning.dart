/// Supported semantic intent types recognized by the performance engine.
enum IntentType {
  appOpen,
  communicationCall,
  communicationMessage,
  mediaPlay,
  deviceControl,
  alarmSet,
  clarification,
  knowledgeQuestion,
  normalConversation,
  toolOrchestration,
  unsafeAction,
  sleep,
  unknown;

  static IntentType fromString(String? name) {
    if (name == null) return IntentType.unknown;
    return IntentType.values.firstWhere(
      (IntentType e) => e.name == name,
      orElse: () => IntentType.unknown,
    );
  }
}

/// A parsed semantic slot key-value pair.
class MeaningSlot {
  final String key;
  final String value;

  const MeaningSlot({required this.key, required this.value});

  Map<String, dynamic> toJson() => <String, dynamic>{
        'key': key,
        'value': value,
      };

  factory MeaningSlot.fromJson(Map<String, dynamic> json) => MeaningSlot(
        key: json['key'] as String? ?? '',
        value: json['value'] as String? ?? '',
      );
}

/// Rich semantic representation of a spoken utterance.
class SpokenMeaning {
  final String rawText;
  final IntentType intent;
  final double intentConfidence;
  final Map<String, MeaningSlot> slots;
  final String? executionNotes;
  final bool isAmbiguous;
  final String? clarificationPrompt;

  const SpokenMeaning({
    required this.rawText,
    required this.intent,
    this.intentConfidence = 1.0,
    this.slots = const <String, MeaningSlot>{},
    this.executionNotes,
    this.isAmbiguous = false,
    this.clarificationPrompt,
  });

  String? getSlot(String key) => slots[key]?.value;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'raw_text': rawText,
        'intent': intent.name,
        'intent_confidence': intentConfidence,
        'slots': slots.map(
          (String k, MeaningSlot v) => MapEntry<String, dynamic>(k, v.toJson()),
        ),
        if (executionNotes != null) 'execution_notes': executionNotes,
        'is_ambiguous': isAmbiguous,
        if (clarificationPrompt != null)
          'clarification_prompt': clarificationPrompt,
      };

  factory SpokenMeaning.fromJson(Map<String, dynamic> json) {
    final Map<String, dynamic>? rawSlots =
        json['slots'] as Map<String, dynamic>?;
    final Map<String, MeaningSlot> parsedSlots = <String, MeaningSlot>{};
    if (rawSlots != null) {
      rawSlots.forEach((String k, dynamic v) {
        if (v is Map<String, dynamic>) {
          parsedSlots[k] = MeaningSlot.fromJson(v);
        }
      });
    }

    return SpokenMeaning(
      rawText: json['raw_text'] as String? ?? '',
      intent: IntentType.fromString(json['intent'] as String?),
      intentConfidence:
          (json['intent_confidence'] as num?)?.toDouble() ?? 1.0,
      slots: parsedSlots,
      executionNotes: json['execution_notes'] as String?,
      isAmbiguous: json['is_ambiguous'] as bool? ?? false,
      clarificationPrompt: json['clarification_prompt'] as String?,
    );
  }
}
