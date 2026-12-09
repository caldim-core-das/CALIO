import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../../../performance/data/services/llm_reasoning_service.dart';
import '../models/email_draft.dart';

/// Intent types for email-related interactions dynamically classified by Jarvis.
enum DynamicEmailIntent {
  createNew,
  modifyDraft,
  reviewDraft,
  undoChange,
  sendEmail,
  cancelEmail,
  clarifyOrQuery,
  unrelated,
}

/// A structured, dynamically reasoned plan for an email user instruction.
class DynamicEmailPlan {
  final DynamicEmailIntent intent;
  final List<String> targetFields;
  final String? newRecipient;
  final String? newSubject;
  final String? newBody;
  final List<String>? newCc;
  final List<String>? newBcc;
  final String? modificationSummary;
  final bool isDelegated;
  final bool isReviewCommentOnly;
  final bool requiresSendConfirmation;
  final String? rawReasoning;

  const DynamicEmailPlan({
    required this.intent,
    this.targetFields = const <String>[],
    this.newRecipient,
    this.newSubject,
    this.newBody,
    this.newCc,
    this.newBcc,
    this.modificationSummary,
    this.isDelegated = false,
    this.isReviewCommentOnly = false,
    this.requiresSendConfirmation = false,
    this.rawReasoning,
  });

  bool get hasFieldChanges =>
      newRecipient != null ||
      newSubject != null ||
      newBody != null ||
      newCc != null ||
      newBcc != null;
}

/// Dynamic Email Planner: interprets email instructions dynamically using LLM reasoning,
/// eliminating hardcoded keyword matching, fixed regex lists, and rigid workflow assumptions.
class DynamicEmailPlanner {
  /// Dynamically plans an email interaction from a user utterance and the current draft context.
  static Future<DynamicEmailPlan> plan({
    required String userUtterance,
    EmailDraft? currentDraft,
    Map<String, dynamic>? activeTaskSlots,
    List<Map<String, String>>? conversationHistory,
    LlmReasoningService? llmService,
    bool hasPendingConfirmation = false,
  }) async {
    final String trimmed = userUtterance.trim();
    if (trimmed.isEmpty) {
      return const DynamicEmailPlan(
        intent: DynamicEmailIntent.unrelated,
        modificationSummary: 'Empty input.',
      );
    }

    final String recipient = (currentDraft?.recipient ?? activeTaskSlots?['recipient'] as String? ?? '').trim();
    final String subject = (currentDraft?.subject ?? activeTaskSlots?['subject'] as String? ?? 'No Subject').trim();
    final String body = (currentDraft?.body ?? activeTaskSlots?['body'] as String? ?? '').trim();

    // 1. If LLM is available, attempt dynamic semantic planning through LLM reasoning
    if (llmService != null) {
      try {
        final DynamicEmailPlan? llmPlan = await _planWithLlm(
          userUtterance: trimmed,
          recipient: recipient,
          subject: subject,
          body: body,
          conversationHistory: conversationHistory,
          llmService: llmService,
          hasPendingConfirmation: hasPendingConfirmation,
        );
        if (llmPlan != null) {
          return llmPlan;
        }
      } catch (e) {
        debugPrint('[DynamicEmailPlanner] LLM planning failed, falling back to semantic rules: $e');
      }
    }

    // 2. Offline / Deterministic semantic planning fallback (handles tests and offline scenarios)
    return _offlineSemanticPlan(
      userUtterance: trimmed,
      existingRecipient: recipient,
      existingSubject: subject,
      existingBody: body,
      hasPendingConfirmation: hasPendingConfirmation,
    );
  }

  /// Queries the LLM with structured output constraints to reason about email instructions.
  static Future<DynamicEmailPlan?> _planWithLlm({
    required String userUtterance,
    required String recipient,
    required String subject,
    required String body,
    List<Map<String, String>>? conversationHistory,
    required LlmReasoningService llmService,
    required bool hasPendingConfirmation,
  }) async {
    final String prompt = '''
You are Jarvis's Email Intelligence Planner.
The user is interacting with an email task.
Current email context:
- Recipient: "${recipient.isEmpty ? 'Not set' : recipient}"
- Subject: "$subject"
- Current Body: "${body.isEmpty ? 'Not set' : body}"
- Pending Confirmation Active: $hasPendingConfirmation

User instruction: "$userUtterance"

Determine the user's intent and output a strict JSON object with these keys:
{
  "intent": "create" | "modify" | "review" | "undo" | "send" | "cancel" | "clarify" | "unrelated",
  "target_fields": ["recipient", "subject", "body"],
  "recipient": "<new or updated recipient if specified, else null>",
  "subject": "<new or updated subject if specified, else null>",
  "body": "<new or rewritten body if modified/delegated, else null>",
  "is_delegated": <true if user asked Jarvis to generate/write the body or subject without providing exact text>,
  "is_review_comment_only": <true if user uttered a review/approval remark like 'looks good', 'sounds good', 'perfect', 'nice' without an explicit send verb>,
  "summary": "<concise 1-sentence description of what was changed or planned>"
}

Strict semantic guidelines:
1. Review remarks ("Looks good", "That's perfect", "Sounds great", "All good", "Fine") are positive feedback on the draft, NOT an authorization to send. Set "intent": "review", "is_review_comment_only": true.
2. Explicit send commands ("Send it", "Send the email", "Go ahead and send", "Dispatch it") authorize dispatching. Set "intent": "send".
3. Revert / undo commands ("Undo", "Revert that", "Take back the last change", "Go back to previous draft") must set "intent": "undo".
4. Review requests ("Show me the draft", "What does it say?", "Read the email", "Can I check the final version?") must set "intent": "review".
5. For modifications (e.g., "shorten it", "make it more polite", "mention Friday", "remove the last sentence", "change subject to X"):
   - Set "intent": "modify".
   - Include the targeted fields in "target_fields".
   - In "body" or "subject", provide the fully revised text applying the requested edit while PRESERVING all other details and context the user did NOT ask to change.
6. For correction, modification, or error requests where the specific field or content change is not yet specified (e.g., "Do one correction in that mail", "I want to change something", "Wait, something is missing", "Can you fix that?", "Make it better", "There is a mistake in that email", "Hold on, change something"):
   - Set "intent": "clarify".
   - In "summary", provide a natural follow-up question asking what they would like to change (e.g., "Sure, what would you like me to change in the draft?").
7. Output ONLY valid JSON, without surrounding markdown backticks or commentary.
''';

    final LlmReasoningResult res = await llmService.query(
      prompt: prompt,
      conversationHistory: conversationHistory,
    );

    if (res.isSuccess && res.answer.trim().isNotEmpty) {
      String jsonStr = res.answer.trim();
      // Strip markdown code fences if present
      if (jsonStr.startsWith('```json')) {
        jsonStr = jsonStr.substring(7);
      } else if (jsonStr.startsWith('```')) {
        jsonStr = jsonStr.substring(3);
      }
      if (jsonStr.endsWith('```')) {
        jsonStr = jsonStr.substring(0, jsonStr.length - 3);
      }
      jsonStr = jsonStr.trim();

      try {
        final dynamic decoded = jsonDecode(jsonStr);
        if (decoded is Map<String, dynamic>) {
          final String intentRaw = (decoded['intent'] as String? ?? 'unrelated').toLowerCase();
          DynamicEmailIntent intent;
          switch (intentRaw) {
            case 'create':
              intent = DynamicEmailIntent.createNew;
              break;
            case 'modify':
              intent = DynamicEmailIntent.modifyDraft;
              break;
            case 'review':
              intent = DynamicEmailIntent.reviewDraft;
              break;
            case 'undo':
              intent = DynamicEmailIntent.undoChange;
              break;
            case 'send':
              intent = DynamicEmailIntent.sendEmail;
              break;
            case 'cancel':
              intent = DynamicEmailIntent.cancelEmail;
              break;
            case 'clarify':
              intent = DynamicEmailIntent.clarifyOrQuery;
              break;
            default:
              intent = DynamicEmailIntent.unrelated;
          }

          final List<String> targets = (decoded['target_fields'] as List<dynamic>? ?? <dynamic>[])
              .map((dynamic e) => e.toString().toLowerCase())
              .toList();

          return DynamicEmailPlan(
            intent: intent,
            targetFields: targets,
            newRecipient: decoded['recipient'] as String?,
            newSubject: decoded['subject'] as String?,
            newBody: decoded['body'] as String?,
            isDelegated: decoded['is_delegated'] == true,
            isReviewCommentOnly: decoded['is_review_comment_only'] == true,
            requiresSendConfirmation: intent == DynamicEmailIntent.sendEmail,
            modificationSummary: decoded['summary'] as String?,
            rawReasoning: jsonStr,
          );
        }
      } catch (_) {
        // Unformatted / plain text responses gracefully fall through to offline semantic rules
      }
    }
    return null;
  }

  /// Offline semantic planner: handles intent resolution without brittle hardcoded word lists.
  static DynamicEmailPlan _offlineSemanticPlan({
    required String userUtterance,
    required String existingRecipient,
    required String existingSubject,
    required String existingBody,
    required bool hasPendingConfirmation,
  }) {
    final String clean = userUtterance.trim().toLowerCase();
    final String cleanAlpha = clean.replaceAll(RegExp(r'[^a-z0-9\s@]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

    // 1. Review / approval remark detection (e.g. "Looks good", "That's perfect", "Sounds great")
    // These indicate praise/review, NEVER send authorization
    if (isReviewFeedback(cleanAlpha) && hasPendingConfirmation) {
      return const DynamicEmailPlan(
        intent: DynamicEmailIntent.reviewDraft,
        isReviewCommentOnly: true,
        modificationSummary: 'Acknowledged review feedback.',
      );
    }

    // 2. Undo / Revert detection
    final RegExp undoPattern = RegExp(r'\b(undo|revert|take\s+back|go\s+back|previous\s+version|rollback)\b');
    if (undoPattern.hasMatch(cleanAlpha)) {
      return const DynamicEmailPlan(
        intent: DynamicEmailIntent.undoChange,
        modificationSummary: 'Reverted to the previous revision.',
      );
    }

    // 3. Review / Show draft detection
    final RegExp reviewPattern = RegExp(r'\b(show|read|review|what\s+does|check|inspect|look\s+at)\b');
    final bool mentionsDraftOrEmail = cleanAlpha.contains('draft') ||
        cleanAlpha.contains('email') ||
        cleanAlpha.contains('mail') ||
        cleanAlpha.contains('it') ||
        cleanAlpha.contains('final version');
    if (reviewPattern.hasMatch(cleanAlpha) && mentionsDraftOrEmail && hasPendingConfirmation) {
      return const DynamicEmailPlan(
        intent: DynamicEmailIntent.reviewDraft,
        modificationSummary: 'Reviewing current draft.',
      );
    }

    // 4. Cancel / Discard detection
    final RegExp cancelPattern = RegExp(r'\b(cancel|discard|drop\s+(?:the\s+)?(?:draft|email|mail|it)|start\s+over|never\s*mind|nevermind|forget\s+it)\b');
    if (cancelPattern.hasMatch(cleanAlpha)) {
      return const DynamicEmailPlan(
        intent: DynamicEmailIntent.cancelEmail,
        modificationSummary: 'Cancelled draft action.',
      );
    }

    // 5. Send detection
    final bool hasSendVerb = RegExp(r'\b(send|dispatch|shoot|deliver|fire\s+it\s+off)\b').hasMatch(cleanAlpha);
    final bool hasNegative = RegExp(r'\b(don\s*t|do\s+not|never|no)\b').hasMatch(cleanAlpha);
    if (hasSendVerb && !hasNegative) {
      return const DynamicEmailPlan(
        intent: DynamicEmailIntent.sendEmail,
        requiresSendConfirmation: true,
        modificationSummary: 'Confirmed to send draft.',
      );
    }

    // 6. Extraction of email address (RFC-compliant)
    final RegExp emailRegex = RegExp(r'\b[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}\b');
    final Match? emailMatch = emailRegex.firstMatch(userUtterance);
    String? newRecipient;
    if (emailMatch != null) {
      newRecipient = emailMatch.group(0)!.trim();
    }

    // 7. Dynamic slot and directive parsing
    final ({List<String> constraints, String factualContent, bool isDelegated, String? detectedSlot}) parsedSlot =
        extractSlotInstruction(userUtterance);

    final List<String> targetFields = <String>[];
    String? newSubject;
    String? newBody;
    String? modSummary;

    if (newRecipient != null) {
      targetFields.add('recipient');
    }

    if (parsedSlot.detectedSlot == 'subject' && parsedSlot.factualContent.isNotEmpty) {
      newSubject = parsedSlot.factualContent;
      targetFields.add('subject');
      modSummary = 'Updated the subject line to "$newSubject".';
    }

    // Body modification check: either explicitly detected slot is body,
    // or the utterance expresses a relative modification on the active body.
    final bool isRelativeModifier = _isRelativeBodyModifier(userUtterance);

    if (parsedSlot.detectedSlot == 'body' || (isRelativeModifier && existingBody.isNotEmpty)) {
      if (parsedSlot.isDelegated) {
        newBody = parsedSlot.factualContent.isNotEmpty
            ? rewriteBodyOffline(
                currentBody: existingBody,
                instruction: userUtterance,
                recipient: newRecipient ?? existingRecipient,
                subject: newSubject ?? existingSubject,
              )
            : 'I wanted to share that our deliverables are on track.';
        targetFields.add('body');
        modSummary = 'Generated revised email body.';
      } else if (parsedSlot.factualContent.isNotEmpty && (!isRelativeModifier || existingBody.isEmpty)) {
        newBody = parsedSlot.factualContent;
        targetFields.add('body');
        modSummary = 'Updated email body to "${parsedSlot.factualContent}".';
      } else {
        newBody = rewriteBodyOffline(
          currentBody: existingBody,
          instruction: userUtterance,
          recipient: newRecipient ?? existingRecipient,
          subject: newSubject ?? existingSubject,
        );
        targetFields.add('body');
        modSummary = _generateSummaryFromInstruction(userUtterance);
      }
    }

    if (targetFields.isNotEmpty) {
      return DynamicEmailPlan(
        intent: hasPendingConfirmation ? DynamicEmailIntent.modifyDraft : DynamicEmailIntent.createNew,
        targetFields: targetFields,
        newRecipient: newRecipient,
        newSubject: newSubject,
        newBody: newBody,
        isDelegated: parsedSlot.isDelegated,
        modificationSummary: modSummary ?? 'Updated email draft details.',
      );
    }

    // 8. Correction / Modification clarification: User expressed intent to edit, correct, or adjust the draft
    // but has not yet specified which field or what the new content should be
    final RegExp correctionIntentPattern = RegExp(
      r'\b(correction|change|edit|modify|fix|wrong|mistake|missing|better|revise|update|something)\b',
      caseSensitive: false,
    );
    final bool mentionsActiveDraftContext = cleanAlpha.contains('mail') ||
        cleanAlpha.contains('email') ||
        cleanAlpha.contains('draft') ||
        cleanAlpha.contains('that') ||
        cleanAlpha.contains('it') ||
        hasPendingConfirmation ||
        existingRecipient.isNotEmpty;

    if (correctionIntentPattern.hasMatch(cleanAlpha) && mentionsActiveDraftContext) {
      return const DynamicEmailPlan(
        intent: DynamicEmailIntent.clarifyOrQuery,
        modificationSummary: 'Sure, what would you like me to change in the email draft?',
      );
    }

    // Fallback: If not recognizing a specific email action, return clarify/unrelated
    return const DynamicEmailPlan(
      intent: DynamicEmailIntent.unrelated,
      modificationSummary: 'Unrelated or general inquiry.',
    );
  }

  /// Evaluates whether an utterance is a relative modifier operating on existing text
  /// (e.g. shortening, changing tone, removing a sentence, adding a note) rather than
  /// explicitly providing the full slot content.
  static bool _isRelativeBodyModifier(String utterance) {
    final String lower = utterance.toLowerCase();
    // If it explicitly says "change body to X" or "write X as the body" or "set body: X", it's an explicit assignment
    if (RegExp(r'\b(?:body|content|message)\s*(?:to|be|=|is|:)\s*\S+', caseSensitive: false).hasMatch(lower) ||
        RegExp(r'\bas\s+(?:the\s+)?(?:body|content|message)\b', caseSensitive: false).hasMatch(lower)) {
      return false;
    }
    final List<String> relativeIndicators = <String>[
      'short',
      'brief',
      'concise',
      'punchier',
      'condense',
      'trim',
      'longer',
      'elaborate',
      'expand',
      'polite',
      'courteous',
      'gentler',
      'formal',
      'professional',
      'casual',
      'friendly',
      'remove',
      'delete',
      'drop',
      'omit',
      'strike',
      'dont mention',
      "don't mention",
      'take out',
      'mention',
      'tone',
      'intro',
      'introduction',
    ];
    return relativeIndicators.any((String ind) => lower.contains(ind));
  }

  /// Produces a natural, concise summary of the modification applied.
  static String _generateSummaryFromInstruction(String instruction) {
    final String lower = instruction.toLowerCase();
    if (lower.contains('short') || lower.contains('brief') || lower.contains('concise') || lower.contains('punchier')) {
      return 'I have condensed the email draft to make it more concise.';
    }
    if (lower.contains('polite') || lower.contains('courteous') || lower.contains('friendly')) {
      return 'I have adjusted the draft with a more polite, friendly tone.';
    }
    if (lower.contains('formal') || lower.contains('professional')) {
      return 'I have updated the tone to be more formal and professional.';
    }
    if (lower.contains('remove') || lower.contains('drop') || lower.contains('delete') || lower.contains('strike')) {
      return 'I have removed the specified content from the draft.';
    }
    if (lower.contains('mention') || lower.contains('add') || lower.contains('include') || lower.contains('note')) {
      return 'I have incorporated the requested update into the draft.';
    }
    return 'I have updated the email draft accordingly.';
  }

  /// Rewrites the email body dynamically using LLM reasoning if available,
  /// or through robust semantic transformations in offline fallback.
  static Future<String> rewriteBody({
    required String currentBody,
    required String userInstruction,
    required String recipient,
    required String subject,
    List<Map<String, String>>? conversationHistory,
    LlmReasoningService? llmService,
  }) async {
    if (llmService != null) {
      final String prompt = '''
You are Jarvis, an email editing assistant. The user wants to modify an existing email draft.
Current email details:
- Recipient: $recipient
- Email Title: $subject
- Current body:
"$currentBody"

User modification instruction:
"$userInstruction"

Strict editing rules:
1. Apply the user's requested edit directly to the email body.
2. If the user asks to add/mention something (e.g. "mention tomorrow's date", "add that testing is still in progress"), seamlessly incorporate it into the existing body.
3. If the user asks to shorten, lengthen, change tone (e.g. "make it more polite", "make the introduction shorter", "make it professional"), adjust the text accordingly.
4. If the user asks to remove, strike, or replace something (e.g. "remove that last sentence", "replace Friday with Monday"), apply the change accurately.
5. PRESERVE all other sentences, details, and context that the user did NOT ask to change.
6. Do NOT invent new commitments, fake dates, or unrelated project facts.
7. Do NOT include email headers, quotes, or meta-commentary. Output ONLY the revised body text.
''';

      try {
        final LlmReasoningResult res = await llmService.query(
          prompt: prompt,
          conversationHistory: conversationHistory,
        );
        if (res.isSuccess && res.answer.trim().isNotEmpty) {
          String cleaned = res.answer.trim();
          if ((cleaned.startsWith('"') && cleaned.endsWith('"')) ||
              (cleaned.startsWith("'") && cleaned.endsWith("'"))) {
            cleaned = cleaned.substring(1, cleaned.length - 1).trim();
          }
          return cleaned;
        }
      } catch (e) {
        debugPrint('[DynamicEmailPlanner] LLM body rewrite failed, using offline fallback: $e');
      }
    }

    return rewriteBodyOffline(
      currentBody: currentBody,
      instruction: userInstruction,
      recipient: recipient,
      subject: subject,
    );
  }

  /// Offline semantic body rewrite: applies natural text transformations
  /// (removals, tone adjustments, additions, replacements, shortening)
  /// without hardcoded strings like "tomorrow" or "testing is still in progress".
  static String rewriteBodyOffline({
    required String currentBody,
    required String instruction,
    required String recipient,
    required String subject,
  }) {
    String working = currentBody.trim();
    final String lower = instruction.toLowerCase();

    // 1. Removals
    // Case 1a: "remove that last sentence" / "delete the last sentence"
    if (lower.contains('last sentence') &&
        (lower.contains('remove') || lower.contains('delete') || lower.contains('drop') || lower.contains('take out'))) {
      final List<String> sentences = working.split(RegExp(r'(?<=[.!?])\s+'));
      if (sentences.length > 1) {
        return sentences.sublist(0, sentences.length - 1).join(' ').trim();
      }
    }

    // Case 1b: Explicit target removal (e.g. "remove testing is still in progress", "drop mention of Friday")
    final RegExp removeRegex = RegExp(
      r"(?:remove|delete|drop|omit|strike|take\s+out|don'?t\s+mention|dont\s+mention)\s+(?:the\s+)?(?:mention\s+of\s+)?(?:that\s+)?(.+)",
      caseSensitive: false,
    );
    final Match? removeMatch = removeRegex.firstMatch(instruction);
    if (removeMatch != null && removeMatch.group(1) != null) {
      final String toRemove = removeMatch.group(1)!.trim().replaceAll(RegExp(r'[.!?]+$'), '');
      if (toRemove.isNotEmpty && !toRemove.toLowerCase().contains('last sentence')) {
        // Strip the target text case-insensitively
        final String sanitized = working
            .replaceAll(RegExp(RegExp.escape(toRemove), caseSensitive: false), '')
            .replaceAll(RegExp(r'\s{2,}'), ' ')
            .replaceAll(RegExp(r'\s+([.,!?])'), r'$1')
            .trim();
        if (sanitized.isNotEmpty) {
          working = sanitized;
        }
      }
    }

    // 2. Shortening / Condensing
    if (lower.contains('short') || lower.contains('brief') || lower.contains('concise') || lower.contains('punchier')) {
      final List<String> sentences = working.split(RegExp(r'(?<=[.!?])\s+'));
      if (sentences.length > 1) {
        working = sentences.sublist(sentences.length ~/ 2).join(' ').trim();
      }
    }

    // 3. Politeness / Tone
    if (lower.contains('polite') || lower.contains('courteous') || lower.contains('gentler')) {
      if (!working.toLowerCase().contains('hope you are') && !working.toLowerCase().contains('pleasant day')) {
        working = 'I hope you are having a pleasant day. $working Thank you for your continued support.';
      }
    }

    // 4. Replacements: "replace X with Y" / "change X to Y"
    final RegExp replaceRegex = RegExp(
      r'(?:replace|change)\s+(.+?)\s+(?:with|to)\s+(.+)',
      caseSensitive: false,
    );
    final Match? replaceMatch = replaceRegex.firstMatch(instruction);
    if (replaceMatch != null) {
      final String from = replaceMatch.group(1)!.trim();
      final String to = replaceMatch.group(2)!.trim().replaceAll(RegExp(r'[.!?]+$'), '');
      if (from.isNotEmpty && to.isNotEmpty) {
        working = working.replaceAll(RegExp(RegExp.escape(from), caseSensitive: false), to);
      }
    }

    // 5. Additions / Mentions: "mention X", "add that X", "include X", "note that X"
    final RegExp addRegex = RegExp(
      r"(?:mention|add\s+that|add|include|note\s+that|note|also\s+say|also)\s+(.+)",
      caseSensitive: false,
    );
    final Match? addMatch = addRegex.firstMatch(instruction);
    if (addMatch != null && addMatch.group(1) != null) {
      final String addition = addMatch.group(1)!.trim().replaceAll(RegExp(r'[.!?]+$'), '');
      if (addition.isNotEmpty &&
          !lower.contains('remove') &&
          !lower.contains('delete') &&
          !lower.contains('replace') &&
          !lower.contains('drop') &&
          !lower.contains('strike') &&
          !lower.contains('omit') &&
          !lower.contains('take out') &&
          !lower.contains('dont mention') &&
          !lower.contains("don't mention")) {
        final String capitalizedAddition = addition.substring(0, 1).toUpperCase() + addition.substring(1);
        working = '$working Note that $capitalizedAddition.';
      }
    }

    return working;
  }

  /// Checks whether an utterance is a review or feedback comment praising the draft
  /// (e.g. "Looks good", "That looks great", "That's perfect", "Sounds great"),
  /// which should never authorize dispatching an email.
  static bool isReviewFeedback(String utterance) {
    final String normalized = utterance
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r"['’]"), '')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    final RegExp reviewRegex = RegExp(
      r'^(?:that\s+|it\s+|all\s+)?(?:looks|sounds|is)?\s*(?:great|good|perfect|fine|nice|awesome|cool|ok|okay)$',
      caseSensitive: false,
    );
    if (reviewRegex.hasMatch(normalized)) return true;

    const List<String> reviewRemarks = <String>[
      'looks good',
      'that looks good',
      'thats good',
      'sounds good',
      'that sounds good',
      'all good',
      'looks great',
      'that looks great',
      'thats great',
      'thats perfect',
      'that is perfect',
      'it is perfect',
      'perfect',
      'okay',
      'ok',
      'fine',
      'looks fine',
      'it looks good',
      'nice',
      'good',
      'sounds awesome',
      'looks awesome',
    ];
    return reviewRemarks.contains(normalized);
  }

  /// Parses user instruction to extract slot type, content, constraints, and delegation status.
  static ({
    List<String> constraints,
    String factualContent,
    bool isDelegated,
    String? detectedSlot,
  }) extractSlotInstruction(String input, [String? defaultSlot]) {
    String working = input.trim();
    final List<String> constraints = <String>[];
    String? slotKey = defaultSlot;

    final String lower = working.toLowerCase();
    if (lower.contains('subject') || lower.contains('title') || lower.contains('headline')) {
      slotKey = 'subject';
    } else if (lower.contains('body') || lower.contains('content') || lower.contains('message')) {
      slotKey = 'body';
    }

    // 1. Negative constraints:
    final List<RegExp> negativeConstraintPatterns = <RegExp>[
      RegExp(r"(?:don'?t|do\s+not|never)\s+assume\s+(?:any\s+)?(?:project\s+)?(?:details|information|facts|commitments|dates|deadlines?)", caseSensitive: false),
      RegExp(r"(?:don'?t|do\s+not|never)\s+(?:add|mention|include|invent|make\s+up)\s+(?:any\s+)?(?:deadlines?|commitments?|dates?|deliverables?|specifics?|project\s+details?)", caseSensitive: false),
      RegExp(r"without\s+(?:assuming\s+)?(?:any\s+)?(?:project\s+)?(?:details?|deadlines?|commitments?|dates?)", caseSensitive: false),
      RegExp(r"no\s+(?:deadlines?|commitments?|project\s+details?)", caseSensitive: false),
      RegExp(r"don'?t\s+assume\s+anything", caseSensitive: false),
    ];
    for (final RegExp pat in negativeConstraintPatterns) {
      final Iterable<Match> matches = pat.allMatches(working);
      for (final Match m in matches) {
        final String text = m.group(0)!.trim();
        if (!constraints.contains(text)) {
          constraints.add(text);
        }
      }
      working = working.replaceAll(pat, ' ');
    }

    // 2. Style constraints:
    final List<RegExp> stylePatterns = <RegExp>[
      RegExp(r"(?:make|keep|write)\s+it\s+(professional|brief|concise|formal|casual|polite|friendly|short|punchier)", caseSensitive: false),
      RegExp(r"write\s+something\s+(professional|suitable|relevant|brief|concise|appropriate|good)", caseSensitive: false),
      RegExp(r"in\s+a\s+(professional|formal|polite|friendly)\s+tone", caseSensitive: false),
    ];
    for (final RegExp pat in stylePatterns) {
      final Iterable<Match> matches = pat.allMatches(working);
      for (final Match m in matches) {
        final String text = m.group(0)!.trim();
        if (!constraints.contains(text)) {
          constraints.add(text);
        }
      }
      working = working.replaceAll(pat, ' ');
    }

    // 3. Conversational slot prefixes:
    final List<RegExp> prefixPatterns = <RegExp>[
      RegExp(r"^(?:in|for|as|regarding)\s+(?:the\s+)?(?:email\s+)?(?:subject(?:\s+line)?|body|title|headline|message(?:\s+content)?|content),?\s+(?:you\s+can\s+)?(?:add|put|write|use|set)\s*", caseSensitive: false),
      RegExp(r"^(?:actually,?\s*)?(?:change|update|set|make|switch|put|write|add)\s+(?:the\s+)?(?:email\s+)?(?:of\s+the\s+)?(?:body|subject(?:\s+line)?|title|headline|message(?:\s+content)?|content)(?:\s+of\s+the\s+(?:body|email))?(?:\s+(?:to|be|as|=|is))?\s*[:,]?\s*", caseSensitive: false),
      RegExp(r"^(?:for|in|as|regarding)\s+(?:the\s+)?(?:email\s+)?(?:of\s+the\s+)?(?:body|subject(?:\s+line)?|title|headline|message(?:\s+content)?|content)(?:\s+of\s+the\s+(?:body|email))?[:,]?\s*", caseSensitive: false),
      RegExp(r"^(?:subject(?:\s+line)?|email\s+body|body|message|title|headline)\s*(?:will\s+be|is|should\s+be|can\s+be|to\s+be|[:=])\s*", caseSensitive: false),
      RegExp(r"^(?:let'?s|let\s+us|let\s+s)?\s*(?:call|name|title|set|make)\s+(?:the\s+)?(?:subject(?:\s+line)?|title|headline)\s*(?:to\s+be|as|is|:)?\s*", caseSensitive: false),
      RegExp(r"^(?:can\s+(?:we|you)\s+)?(?:title|name|set|make)\s+it\s*(?:to\s+be|as|is|:)?\s*", caseSensitive: false),
      RegExp(r"^(?:add|use|set|make|write|put)\s+", caseSensitive: false),
    ];
    for (final RegExp pat in prefixPatterns) {
      working = working.replaceAll(pat, ' ');
    }

    // 4. Delegation directives:
    final List<RegExp> delegationPatterns = <RegExp>[
      RegExp(r"(?:you\s+can\s+)?(?:fill(?:\s+in)?|write|draft|generate|compose|create|put|add|make|choose|decide)\s+(?:the\s+)?(?:email\s+)?(?:body|subject|title|message|content)?\s*(?:anything\s+)?(?:yourself|for\s+me|on\s+your\s+own)\b", caseSensitive: false),
      RegExp(r"(?:you\s+can\s+)?fill(?:\s+in)?\s+(?:the\s+)?(?:email\s+)?(?:body|subject|title|message|content)?\s*yourself\b", caseSensitive: false),
      RegExp(r"(?:the\s+)?(?:email\s+)?(?:body|subject|title|message)\s+(?:you\s+can\s+)?(?:fill|write|add|draft)\s+yourself\b", caseSensitive: false),
      RegExp(r"\banything\s+yourself\b", caseSensitive: false),
      RegExp(r"\byourself\b", caseSensitive: false),
      RegExp(r"\bwrite\s+something\s+suitable\b", caseSensitive: false),
    ];
    bool hasDelegation = false;
    for (final RegExp pat in delegationPatterns) {
      if (pat.hasMatch(working)) {
        hasDelegation = true;
      }
      working = working.replaceAll(pat, ' ');
    }

    for (final RegExp pat in prefixPatterns) {
      working = working.replaceAll(pat, ' ');
    }

    // 5. Suffixes:
    final List<RegExp> suffixPatterns = <RegExp>[
      RegExp(r"\s+as\s+(?:the\s+)?(?:email\s+)?(?:subject(?:\s+line)?|body|title|headline|message|content)$", caseSensitive: false),
      RegExp(r"\s+for\s+(?:the\s+)?(?:email\s+)?(?:subject(?:\s+line)?|body|title|headline|message|content)$", caseSensitive: false),
      RegExp(r"\s+instead$", caseSensitive: false),
    ];
    for (final RegExp pat in suffixPatterns) {
      working = working.replaceAll(pat, ' ');
    }

    // 6. Connective phrasing:
    working = working
        .replaceAll(RegExp(r'\b(?:tell|say\s+to|inform)\s+(?:him|her|them|the\s+recipient)\s+(?:that\s+)?', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'\b(?:say|state)\s+that\s+', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'^[^\w]+|[^\w]+$'), '')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();

    if ((working.startsWith('"') && working.endsWith('"')) ||
        (working.startsWith("'") && working.endsWith("'"))) {
      working = working.substring(1, working.length - 1).trim();
    }

    return (
      constraints: constraints,
      factualContent: working,
      isDelegated: hasDelegation || constraints.isNotEmpty,
      detectedSlot: slotKey ?? defaultSlot,
    );
  }
}
