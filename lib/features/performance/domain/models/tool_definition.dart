import 'dart:async';

/// Defines an executable capability/tool registered in the SiriBot capability registry.
class ToolDefinition {
  final String name;
  final String description;
  final String domain; // 'conversation', 'device_control', 'internet', 'productivity'
  final Map<String, dynamic> parameters;
  final List<String> requiredPermissions;
  final bool isConfirmationRequired;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> arguments) execute;
  final String Function(Map<String, dynamic> arguments)? confirmationPromptBuilder;
  final String Function(Map<String, dynamic> result)? executionSummaryBuilder;

  const ToolDefinition({
    required this.name,
    required this.description,
    required this.domain,
    required this.parameters,
    this.requiredPermissions = const <String>[],
    this.isConfirmationRequired = false,
    required this.execute,
    this.confirmationPromptBuilder,
    this.executionSummaryBuilder,
  });

  /// Extracts the list of required parameter names from the JSON Schema.
  List<String> get requiredParameters {
    final dynamic req = parameters['required'];
    if (req is List) {
      return req.map((dynamic e) => e.toString()).toList();
    }
    return const <String>[];
  }

  /// Extracts the map of parameter properties from the JSON Schema.
  Map<String, dynamic> get parameterProperties {
    final dynamic props = parameters['properties'];
    if (props is Map<String, dynamic>) {
      return props;
    }
    return const <String, dynamic>{};
  }

  /// Validates whether the given arguments satisfy all required parameters.
  bool validateArguments(Map<String, dynamic> args) {
    for (final String param in requiredParameters) {
      final dynamic val = args[param];
      if (val == null) return false;
      if (val is String && val.trim().isEmpty) return false;
    }
    return true;
  }

  /// Identifies which required parameters are missing from the given arguments.
  List<String> getMissingParameters(Map<String, dynamic> args) {
    final List<String> missing = <String>[];
    for (final String param in requiredParameters) {
      final dynamic val = args[param];
      if (val == null || (val is String && val.trim().isEmpty)) {
        missing.add(param);
      }
    }
    return missing;
  }

  /// Generates a human-friendly confirmation prompt dynamically.
  String generateConfirmationPrompt(Map<String, dynamic> args) {
    if (confirmationPromptBuilder != null) {
      return confirmationPromptBuilder!(args);
    }
    final String readableName = name.replaceAll('_', ' ');
    return 'Would you like me to proceed with $readableName?';
  }

  /// Converts this tool definition to an OpenAI-compatible function calling tool spec.
  Map<String, dynamic> toOpenAiToolSpec() {
    return <String, dynamic>{
      'type': 'function',
      'function': <String, dynamic>{
        'name': name,
        'description': description,
        'parameters': parameters,
      },
    };
  }
}
