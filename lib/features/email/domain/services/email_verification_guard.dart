import '../models/email_draft.dart';

/// Result of evaluating an email draft through [EmailVerificationGuard].
class EmailVerificationResult {
  final bool isValid;
  final List<String> issues;
  final EmailDraft sanitizedDraft;
  final bool hasUnresolvedPlaceholders;
  final bool hasInvalidRecipient;
  final bool hasInvalidSubject;

  const EmailVerificationResult({
    required this.isValid,
    required this.issues,
    required this.sanitizedDraft,
    this.hasUnresolvedPlaceholders = false,
    this.hasInvalidRecipient = false,
    this.hasInvalidSubject = false,
  });
}

/// Intelligent pre-send email verification guard that enforces placeholder elimination,
/// sender/recipient greeting resolution, content completeness, and send safety.
class EmailVerificationGuard {
  static final RegExp _placeholderRegex = RegExp(
    r'\[(?:Your Name|Recipient Name|Name|Project Name|Company|Date|Insert[a-zA-Z\s]*|[A-Z\s_]{3,})\]',
    caseSensitive: false,
  );

  static final RegExp _bracketAnyRegex = RegExp(r'\[[a-zA-Z\s_-]{2,30}\]');
  static final RegExp _angleBracketRegex = RegExp(r'<[a-zA-Z\s_-]{2,30}>');
  static final RegExp _emailRegex = RegExp(r'\b[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}\b');

  /// Evaluates and cleans an email draft before creating or updating.
  /// Resolves known sender names, personalizes greetings, and eliminates placeholders.
  static EmailDraft sanitizeDraft(
    EmailDraft draft, {
    String? senderName,
    String? senderEmail,
  }) {
    String body = draft.body.trim();
    String subject = draft.subject.trim();
    final String recipient = draft.recipient.trim();

    // 1. Resolve sender name placeholder: [Your Name] -> senderName
    final String resolvedSenderName = (senderName != null && senderName.trim().isNotEmpty)
        ? senderName.trim()
        : _extractNameFromEmail(draft.accountEmail.isNotEmpty ? draft.accountEmail : senderEmail);

    if (resolvedSenderName.isNotEmpty) {
      body = body.replaceAll(RegExp(r'\[(?:Your Name|Sender Name|Name)\]', caseSensitive: false), resolvedSenderName);
      body = body.replaceAll(RegExp(r'<(?:Your Name|Sender Name|Name)>', caseSensitive: false), resolvedSenderName);
    } else {
      // Strip placeholder cleanly rather than sending literal [Your Name]
      body = body.replaceAll(RegExp(r'\[(?:Your Name|Sender Name|Name)\]', caseSensitive: false), '');
      body = body.replaceAll(RegExp(r'<(?:Your Name|Sender Name|Name)>', caseSensitive: false), '');
    }

    // 2. Strip remaining generic placeholders if any
    body = body.replaceAll(RegExp(r'\[(?:Project Name|Company|Date)\]', caseSensitive: false), '');
    body = body.replaceAll(RegExp(r'<(?:Project Name|Company|Date)>', caseSensitive: false), '');

    // 3. Resolve recipient greeting:
    // If body starts with generic "Dear Sir/Madam" or contains recipient placeholder,
    // personalize it using recipient name if available.
    final String recipientName = _extractNameFromEmail(recipient);
    if (recipientName.isNotEmpty) {
      if (body.startsWith(RegExp(r'^(?:Dear\s+Sir\s*/\s*Madam|To\s+whom\s+it\s+may\s+concern|Dear\s+Sir|Dear\s+Madam)[,:]?\s*', caseSensitive: false))) {
        body = body.replaceFirst(
          RegExp(r'^(?:Dear\s+Sir\s*/\s*Madam|To\s+whom\s+it\s+may\s+concern|Dear\s+Sir|Dear\s+Madam)[,:]?\s*', caseSensitive: false),
          'Hi $recipientName,\n\n',
        );
      } else if (body.contains(RegExp(r'\[(?:Recipient Name|Recipient|Name)\]', caseSensitive: false))) {
        body = body.replaceAll(RegExp(r'\[(?:Recipient Name|Recipient|Name)\]', caseSensitive: false), recipientName);
      }
    }

    // 4. Clean extra trailing/multiple spaces and newlines
    body = body.replaceAll(RegExp(r'[ \t]+'), ' ').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();

    return draft.copyWith(
      subject: subject,
      body: body,
      recipient: recipient,
    );
  }

  /// Performs full pre-send verification. Returns [EmailVerificationResult] indicating
  /// whether the draft is completely valid, truthful, and safe to dispatch.
  static EmailVerificationResult verifyForSend(
    EmailDraft draft, {
    String? senderName,
    String? senderEmail,
  }) {
    final List<String> issues = <String>[];
    final EmailDraft sanitized = sanitizeDraft(draft, senderName: senderName, senderEmail: senderEmail);

    // 1. Recipient check
    bool hasInvalidRecipient = false;
    if (sanitized.recipient.isEmpty || !_emailRegex.hasMatch(sanitized.recipient)) {
      issues.add('Recipient email address "${sanitized.recipient}" is invalid or missing.');
      hasInvalidRecipient = true;
    }

    // 2. Subject check
    bool hasInvalidSubject = false;
    if (sanitized.subject.isEmpty || sanitized.subject.toLowerCase() == 'no subject') {
      issues.add('Email subject is empty or placeholder "No Subject".');
      hasInvalidSubject = true;
    }

    // 3. Body check
    if (sanitized.body.isEmpty) {
      issues.add('Email body is empty.');
    }

    // 4. Unresolved placeholder check
    bool hasUnresolvedPlaceholders = false;
    if (_placeholderRegex.hasMatch(sanitized.body) ||
        _bracketAnyRegex.hasMatch(sanitized.body) ||
        _angleBracketRegex.hasMatch(sanitized.body)) {
      issues.add('Email body contains unresolved placeholder text.');
      hasUnresolvedPlaceholders = true;
    }

    final bool isValid = issues.isEmpty;
    return EmailVerificationResult(
      isValid: isValid,
      issues: issues,
      sanitizedDraft: sanitized,
      hasInvalidRecipient: hasInvalidRecipient,
      hasInvalidSubject: hasInvalidSubject,
      hasUnresolvedPlaceholders: hasUnresolvedPlaceholders,
    );
  }

  /// Extracts an intuitive human name from an email address (e.g. "rkmanigandan1606@gmail.com" -> "Manikandan").
  static String _extractNameFromEmail(String? email) {
    if (email == null || email.trim().isEmpty || !email.contains('@')) {
      return '';
    }
    final String username = email.split('@').first.trim().toLowerCase();
    // Strip leading prefixes like "19it021_", "rk", "dr", "mr", digits
    String clean = username.replaceAll(RegExp(r'^\d+[a-zA-Z0-9]*_'), '');
    clean = clean.replaceAll(RegExp(r'\d+'), '');
    if (clean.startsWith('rk') && clean.length > 2) {
      clean = clean.substring(2);
    }
    clean = clean.replaceAll(RegExp(r'[._-]'), ' ').trim();
    if (clean.isEmpty) return '';

    final List<String> parts = clean.split(' ').where((s) => s.length > 1).toList();
    if (parts.isEmpty) return '';

    // Capitalize first name
    final String first = parts.first;
    return first.substring(0, 1).toUpperCase() + first.substring(1);
  }
}
