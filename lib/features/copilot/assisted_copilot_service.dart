import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../performance/data/services/platform_action_service.dart';

/// Result from an Assisted Co-Pilot interaction.
class CoPilotOutcome {
  final bool isSuccess;
  final bool isFinancialDeflection;
  final String appName;
  final String? copiedText;
  final String speechGuidance;

  const CoPilotOutcome({
    required this.isSuccess,
    this.isFinancialDeflection = false,
    required this.appName,
    this.copiedText,
    required this.speechGuidance,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'success': isSuccess,
        'financial_deflection': isFinancialDeflection,
        'app_name': appName,
        'copied_text': copiedText,
        'message': speechGuidance,
        'requires_user_action': true,
      };
}

/// Assisted Co-Pilot Service for Tier 4 app interactions in Jarvis.
/// Combines deep-link navigation, smart clipboard pasting, floating overlay cards,
/// and strict financial/credential deflection.
class AssistedCoPilotService {
  final PlatformActionService platformService;

  static const List<String> financialKeywords = <String>[
    'gpay', 'google pay', 'phonepe', 'paytm', 'bhim', 'upi',
    'bank', 'banking', 'transfer money', 'pay money', 'send money',
    'credit card', 'debit card', 'netbanking',
  ];

  AssistedCoPilotService({PlatformActionService? platformService})
      : platformService = platformService ?? MethodChannelPlatformActionService();

  /// Checks if a task domain involves financial payments or sensitive authentication.
  static bool isFinancialOrSensitive(String query) {
    final String lower = query.trim().toLowerCase();
    for (final String keyword in financialKeywords) {
      if (lower.contains(keyword)) return true;
    }
    return false;
  }

  /// Executes an assisted co-pilot workflow for travel, food, ride-booking, or shopping.
  Future<CoPilotOutcome> assist({
    required String appName,
    String? packageName,
    String? taskData,
    String? customGuidance,
  }) async {
    final String cleanApp = appName.trim();

    // 1. Strict Financial Deflection Gate
    if (isFinancialOrSensitive(cleanApp) || (taskData != null && isFinancialOrSensitive(taskData))) {
      debugPrint('[AssistedCoPilot] Strict financial deflection triggered for: $cleanApp');
      final Map<String, dynamic> launch = await platformService.openApp(
        appName: cleanApp,
        packageName: packageName,
      );
      return CoPilotOutcome(
        isSuccess: launch['success'] == true,
        isFinancialDeflection: true,
        appName: cleanApp,
        speechGuidance:
            'I have opened $cleanApp. For your security, financial transactions and payments must be completed manually by you.',
      );
    }

    // 2. Smart Clipboard Pre-Fill
    if (taskData != null && taskData.trim().isNotEmpty) {
      try {
        await Clipboard.setData(ClipboardData(text: taskData.trim()));
        debugPrint('[AssistedCoPilot] Copied task data to clipboard: $taskData');
      } catch (e) {
        debugPrint('[AssistedCoPilot] Clipboard copy warning: $e');
      }
    }

    // 3. Launch Target Application
    final Map<String, dynamic> launchResult = await platformService.openApp(
      appName: cleanApp,
      packageName: packageName,
    );

    final bool launched = launchResult['success'] == true;
    final String guidance = customGuidance ??
        (taskData != null
            ? 'I have opened $cleanApp and copied your details to the clipboard. You can paste them and review before confirming.'
            : 'I have opened $cleanApp. Please review and continue.');

    return CoPilotOutcome(
      isSuccess: launched,
      isFinancialDeflection: false,
      appName: cleanApp,
      copiedText: taskData,
      speechGuidance: guidance,
    );
  }
}
