/// Utility for client-side best-effort Personally Identifiable Information (PII)
/// and credential redaction before transmitting user text to cloud reasoning endpoints.
class PiiScrubber {
  // Credit card pattern: 13 to 16 digits, with optional spaces or dashes
  static final RegExp _creditCardRegex = RegExp(
    r'\b(?:\d{4}[ -]?){3}\d{4}\b|\b(?:\d{4}[ -]?){2}\d{5}\b',
  );

  // US SSN pattern: 3-2-4 format
  static final RegExp _ssnRegex = RegExp(
    r'\b\d{3}-\d{2}-\d{4}\b',
  );

  // Explicit credential patterns: "password is ...", "pin is 1234", "api_key=..."
  static final RegExp _credentialRegex = RegExp(
    r'(\b(?:password|passwd|pin|secret|api[_-]?key)\s*(?:is|:|=)\s*)([^\s,;]+)',
    caseSensitive: false,
  );

  // CVV pattern: 3 or 4 digits following cvv/cvc
  static final RegExp _cvvRegex = RegExp(
    r'(\b(?:cvv|cvc|security code)\s*(?:is|:|=)?\s*)(\d{3,4})\b',
    caseSensitive: false,
  );

  // Bearer / JWT token pattern
  static final RegExp _jwtRegex = RegExp(
    r'\b(?:Bearer\s+)?eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b',
  );

  // Email address pattern
  static final RegExp _emailRegex = RegExp(
    r'\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b',
  );

  // Phone number pattern (>=10 digits with optional +country code and separators)
  static final RegExp _phoneRegex = RegExp(
    r'(?<!\w)(?:\+\d{1,3}[\s.-]?)?(?:\(?\d{3}\)?[\s.-]?\d{3}[\s.-]?\d{4})(?!\w)',
  );

  /// Performs best-effort scrubbing of sensitive personal identifiers, cards, and secrets.
  /// Returns the sanitized string.
  static String scrub(String input) {
    if (input.isEmpty) return input;

    String sanitized = input;

    // Redact JWT / Bearer tokens
    sanitized = sanitized.replaceAllMapped(_jwtRegex, (_) => '[REDACTED_TOKEN]');

    // Redact credit cards
    sanitized = sanitized.replaceAllMapped(_creditCardRegex, (match) => '[REDACTED_CARD]');

    // Redact SSN
    sanitized = sanitized.replaceAllMapped(_ssnRegex, (match) => '[REDACTED_SSN]');

    // Redact CVV (preserving prefix safely via capture group)
    sanitized = sanitized.replaceAllMapped(_cvvRegex, (match) {
      return '${match.group(1) ?? ''}[REDACTED_CVV]';
    });

    // Redact credentials (preserving prefix safely via capture group)
    sanitized = sanitized.replaceAllMapped(_credentialRegex, (match) {
      return '${match.group(1) ?? ''}[REDACTED_SECRET]';
    });

    // Redact email addresses
    sanitized = sanitized.replaceAllMapped(_emailRegex, (_) => '[REDACTED_EMAIL]');

    // Redact phone numbers
    sanitized = sanitized.replaceAllMapped(_phoneRegex, (_) => '[REDACTED_PHONE]');

    return sanitized;
  }

  /// Checks whether a given string contains sensitive PII patterns.
  static bool containsPii(String input) {
    if (input.isEmpty) return false;
    return _creditCardRegex.hasMatch(input) ||
        _ssnRegex.hasMatch(input) ||
        _cvvRegex.hasMatch(input) ||
        _credentialRegex.hasMatch(input) ||
        _jwtRegex.hasMatch(input) ||
        _emailRegex.hasMatch(input) ||
        _phoneRegex.hasMatch(input);
  }
}
