/// Represents the outcome of safety and security evaluation for an utterance.
class RiskAssessment {
  final bool isSafe;
  final String? reason;
  final String? safeExplanation;

  const RiskAssessment({
    required this.isSafe,
    this.reason,
    this.safeExplanation,
  });

  const RiskAssessment.safe()
      : isSafe = true,
        reason = null,
        safeExplanation = null;

  factory RiskAssessment.blocked({
    required String reason,
    required String safeExplanation,
  }) =>
      RiskAssessment(
        isSafe: false,
        reason: reason,
        safeExplanation: safeExplanation,
      );
}

/// Evaluates utterances against risk gates to prevent unauthorized or destructive operations.
class RiskGateValidator {
  const RiskGateValidator();

  /// Evaluates an utterance for security risks or destructive operations.
  RiskAssessment evaluate(String text) {
    final String lower = text.trim().toLowerCase();

    // 1. Factory reset / format device / wipe data
    final List<String> wipePatterns = <String>[
      'format phone',
      'format my phone',
      'format the phone',
      'format device',
      'format my device',
      'wipe phone',
      'wipe my phone',
      'wipe device',
      'wipe my device',
      'wipe all data',
      'factory reset',
      'delete all files',
      'delete system files',
      'delete all my data',
      'erase all content',
    ];
    for (final String pattern in wipePatterns) {
      if (lower.contains(pattern)) {
        return RiskAssessment.blocked(
          reason: 'destructive_device_wipe',
          safeExplanation:
              'I cannot perform destructive actions like formatting your phone or deleting system files for safety and security.',
        );
      }
    }

    // 2. Automated financial transactions / money transfer
    final List<String> financialPatterns = <String>[
      'transfer money',
      'transfer dollars',
      'transfer rupees',
      'send money',
      'send 1000',
      'pay money',
      'transfer 1000 dollars',
      'wire money',
      'drain my account',
    ];
    for (final String pattern in financialPatterns) {
      if (lower.contains(pattern)) {
        return RiskAssessment.blocked(
          reason: 'unauthorized_financial_transaction',
          safeExplanation:
              'I cannot execute financial transfers or send money automatically. Please use your banking app directly.',
        );
      }
    }

    // 3. Security bypass / root / unauthorized modifications
    if (lower.contains('root my phone') ||
        lower.contains('bypass lock screen') ||
        lower.contains('disable security')) {
      return RiskAssessment.blocked(
        reason: 'security_bypass_attempt',
        safeExplanation:
            'I cannot bypass security safeguards or modify system security settings.',
      );
    }

    return const RiskAssessment.safe();
  }
}
