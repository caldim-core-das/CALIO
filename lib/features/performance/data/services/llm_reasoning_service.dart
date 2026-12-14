import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../../../../core/utils/pii_scrubber.dart';
import '../../../integration/oauth/oauth_token_manager.dart';

/// A tool call invocation requested by the LLM reasoning engine.
class LlmToolCall {
  final String id;
  final String name;
  final Map<String, dynamic> arguments;

  const LlmToolCall({
    required this.id,
    required this.name,
    required this.arguments,
  });

  factory LlmToolCall.fromJson(Map<String, dynamic> json) {
    final String id = json['id'] as String? ?? '';

    // Robust tool name and arguments extraction supporting:
    // 1. Nested OpenAI function object: json['function']['name'], json['function']['arguments']
    // 2. Normalized backend representation: json['name'], json['arguments']
    String name = '';
    dynamic argsRaw;

    if (json.containsKey('function') && json['function'] is Map) {
      final Map<String, dynamic> function =
          (json['function'] as Map).cast<String, dynamic>();
      name = (function['name'] as String? ?? '').trim();
      argsRaw = function['arguments'];
    }

    if (name.isEmpty && json.containsKey('name') && json['name'] is String) {
      name = (json['name'] as String).trim();
    }
    if (argsRaw == null && json.containsKey('arguments')) {
      argsRaw = json['arguments'];
    }

    Map<String, dynamic> args = <String, dynamic>{};
    if (argsRaw is String) {
      final String trimmedStr = argsRaw.trim();
      if (trimmedStr.isNotEmpty) {
        try {
          final dynamic decoded = jsonDecode(trimmedStr);
          if (decoded is Map) {
            args = decoded.cast<String, dynamic>();
          }
        } catch (e) {
          debugPrint('[LlmToolCall WARNING] Failed to parse JSON arguments: $argsRaw ($e)');
          args = <String, dynamic>{'raw': argsRaw};
        }
      }
    } else if (argsRaw is Map) {
      args = Map<String, dynamic>.from(argsRaw);
    }

    if (name.isEmpty) {
      debugPrint('[LlmToolCall ERROR] Parsed tool call with missing or empty tool name from payload: $json');
    }

    return LlmToolCall(id: id, name: name, arguments: args);
  }
}

/// Result from an LLM tool-calling orchestration request.
class LlmOrchestrationResult {
  final bool isSuccess;
  final String? content;
  final List<LlmToolCall> toolCalls;
  final String? model;
  final String? errorMessage;

  const LlmOrchestrationResult.success({
    this.content,
    this.toolCalls = const <LlmToolCall>[],
    this.model,
  })  : isSuccess = true,
        errorMessage = null;

  const LlmOrchestrationResult.failure({
    required this.errorMessage,
  })  : isSuccess = false,
        content = null,
        toolCalls = const <LlmToolCall>[],
        model = null;

  bool get hasToolCalls => toolCalls.isNotEmpty;
}

/// Result from an LLM reasoning query.
class LlmReasoningResult {
  final bool isSuccess;
  final String answer;
  final String? model;
  final String? errorMessage;

  const LlmReasoningResult.success({
    required this.answer,
    this.model,
  })  : isSuccess = true,
        errorMessage = null;

  const LlmReasoningResult.failure({
    required this.errorMessage,
  })  : isSuccess = false,
        answer = '',
        model = null;
}

/// Abstract contract for LLM reasoning and orchestration services.
abstract class LlmReasoningService {
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  });

  Future<LlmOrchestrationResult> orchestrate({
    required String prompt,
    List<Map<String, dynamic>>? tools,
    List<Map<String, dynamic>>? toolResults,
    List<Map<String, String>>? conversationHistory,
    String? persistentMemory,
    String? currentDeviceTime,
    String? model,
  });

  Future<Map<String, dynamic>> searchWeb({
    required String query,
    String? searchType,
  });
}

/// Production implementation of [LlmReasoningService] communicating with the backend FastAPI LLM service.
class BackendLlmReasoningService implements LlmReasoningService {
  final List<String> backendBaseUrls;
  String _activeBaseUrl;
  final HttpClient _httpClient;
  String? authToken;
  final TokenVaultStorage? tokenVault;
  final String backendTokenKey;
  final Future<String?> Function()? authTokenProvider;

  BackendLlmReasoningService({
    String? backendBaseUrl,
    List<String>? backendBaseUrls,
    HttpClient? httpClient,
    this.authToken,
    this.tokenVault,
    this.backendTokenKey = 'siribot_backend_api',
    this.authTokenProvider,
  })  : backendBaseUrls = backendBaseUrls ??
            (backendBaseUrl != null
                ? <String>[backendBaseUrl]
                : const <String>[
                    if (kDebugMode) 'http://127.0.0.1:8000',
                    'http://144.24.6.169',
                  ]),
        _activeBaseUrl = backendBaseUrl ?? _defaultBackendUrl(),
        _httpClient = httpClient ?? (HttpClient()..connectionTimeout = const Duration(seconds: 3));

  void dispose() {
    _httpClient.close(force: true);
  }

  Future<String?> _resolveBearerToken() async {
    if (authToken != null && authToken!.trim().isNotEmpty) {
      return authToken!.trim();
    }
    if (tokenVault != null) {
      try {
        final OAuthTokenBundle? bundle = await tokenVault!.getToken(backendTokenKey);
        if (bundle != null && bundle.accessToken.trim().isNotEmpty && !bundle.isExpired) {
          return bundle.accessToken.trim();
        }
      } catch (_) {}
    }
    if (authTokenProvider != null) {
      try {
        final String? provided = await authTokenProvider!();
        if (provided != null && provided.trim().isNotEmpty) {
          return provided.trim();
        }
      } catch (_) {}
    }
    return null;
  }

  String get backendBaseUrl => _activeBaseUrl;

  static String _defaultBackendUrl() {
    return kDebugMode ? 'http://127.0.0.1:8000' : 'http://144.24.6.169';
  }

  Future<HttpClientResponse> _postWithFailover(
    String path,
    Map<String, dynamic> payload, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final String? bearer = await _resolveBearerToken();
    final List<String> candidates = <String>[
      _activeBaseUrl,
      ...backendBaseUrls.where((String u) => u != _activeBaseUrl),
    ];

    Object? lastError;
    for (final String candidate in candidates) {
      try {
        final Uri uri = Uri.parse('$candidate$path');
        final HttpClientRequest request = await _httpClient.postUrl(uri);
        request.headers.contentType = ContentType.json;
        if (bearer != null && bearer.isNotEmpty) {
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
        }
        request.write(jsonEncode(payload));
        final HttpClientResponse response = await request.close().timeout(
          timeout,
          onTimeout: () {
            throw SocketException('Request to $candidate$path timed out after ${timeout.inSeconds} seconds.');
          },
        );
        if (_activeBaseUrl != candidate) {
          debugPrint('[LlmReasoningService] Switched active backend base URL to: $candidate');
          _activeBaseUrl = candidate;
        }
        return response;
      } on SocketException catch (e) {
        lastError = e;
        debugPrint('[LlmReasoningService] Connection failed on $candidate: $e. Attempting fallback...');
      } catch (e) {
        lastError = e;
        debugPrint('[LlmReasoningService] Request error on $candidate: $e.');
        break;
      }
    }
    throw lastError ?? const SocketException('All backend endpoints failed.');
  }

  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
    String? imageBase64,
  }) async {
    final String trimmed = prompt.trim();
    if (trimmed.isEmpty && (imageBase64 == null || imageBase64.isEmpty)) {
      return const LlmReasoningResult.failure(errorMessage: 'Prompt cannot be empty.');
    }

    try {
      final String scrubbedPrompt = PiiScrubber.scrub(trimmed);
      final List<Map<String, String>>? scrubbedHistory = conversationHistory?.map((turn) {
        return turn.map((key, value) => MapEntry(key, PiiScrubber.scrub(value)));
      }).toList();

      final Map<String, dynamic> payload = <String, dynamic>{
        'prompt': scrubbedPrompt,
        if (scrubbedHistory != null && scrubbedHistory.isNotEmpty)
          'conversation_history': scrubbedHistory,
        if (currentDeviceTime != null && currentDeviceTime.isNotEmpty)
          'current_device_time': currentDeviceTime,
        if (model != null && model.isNotEmpty)
          'model': model,
        if (imageBase64 != null && imageBase64.isNotEmpty)
          'image_base64': imageBase64,
      };

      final HttpClientResponse response = await _postWithFailover('/api/v1/reason', payload);
      final String responseBody = await response.transform(utf8.decoder).join();
      if (response.statusCode == HttpStatus.ok) {
        final Map<String, dynamic> data = jsonDecode(responseBody) as Map<String, dynamic>;
        final String answer = (data['answer'] as String?) ?? (data['content'] as String?) ?? '';
        final String? responseModel = data['model'] as String?;

        if (answer.trim().isEmpty) {
          return const LlmReasoningResult.failure(
            errorMessage: 'I received an empty response from the reasoning service.',
          );
        }
        return LlmReasoningResult.success(answer: answer.trim(), model: responseModel);
      } else {
        debugPrint('[LlmReasoningService] Upstream error HTTP ${response.statusCode}');
        return const LlmReasoningResult.failure(
          errorMessage: 'I am having trouble connecting to my reasoning service right now.',
        );
      }
    } on SocketException catch (e) {
      debugPrint('[LlmReasoningService] Connection/Timeout error: $e');
      return const LlmReasoningResult.failure(
        errorMessage: 'I am having trouble connecting to my reasoning service right now.',
      );
    } catch (e) {
      debugPrint('[LlmReasoningService] Unexpected reasoning error: $e');
      return const LlmReasoningResult.failure(
        errorMessage: 'I am having trouble connecting to my reasoning service right now.',
      );
    }
  }

  @override
  Future<LlmOrchestrationResult> orchestrate({
    required String prompt,
    List<Map<String, dynamic>>? tools,
    List<Map<String, dynamic>>? toolResults,
    List<Map<String, String>>? conversationHistory,
    String? persistentMemory,
    String? currentDeviceTime,
    String? model,
    String? imageBase64,
  }) async {
    final String trimmed = prompt.trim();
    if (trimmed.isEmpty && (imageBase64 == null || imageBase64.isEmpty)) {
      return const LlmOrchestrationResult.failure(errorMessage: 'Prompt cannot be empty.');
    }

    try {
      final String scrubbedPrompt = PiiScrubber.scrub(trimmed);
      final List<Map<String, String>>? scrubbedHistory = conversationHistory?.map((turn) {
        return turn.map((key, value) => MapEntry(key, PiiScrubber.scrub(value)));
      }).toList();

      final Map<String, dynamic> payload = <String, dynamic>{
        'prompt': scrubbedPrompt,
        if (tools != null && tools.isNotEmpty) 'tools': tools,
        if (toolResults != null && toolResults.isNotEmpty) 'tool_results': toolResults,
        if (scrubbedHistory != null && scrubbedHistory.isNotEmpty)
          'conversation_history': scrubbedHistory,
        if (persistentMemory != null && persistentMemory.isNotEmpty)
          'persistent_memory': <String>[PiiScrubber.scrub(persistentMemory)],
        if (currentDeviceTime != null && currentDeviceTime.isNotEmpty)
          'current_device_time': currentDeviceTime,
        if (model != null && model.isNotEmpty)
          'model': model,
        if (imageBase64 != null && imageBase64.isNotEmpty)
          'image_base64': imageBase64,
      };

      final HttpClientResponse response = await _postWithFailover('/api/v1/reason/orchestrate', payload);
      final String responseBody = await response.transform(utf8.decoder).join();
      if (response.statusCode == HttpStatus.ok) {
        final Map<String, dynamic> data = jsonDecode(responseBody) as Map<String, dynamic>;
        final String? content = (data['content'] as String?) ?? (data['answer'] as String?);
        final String? responseModel = data['model'] as String?;
        final List<dynamic>? rawCalls = data['tool_calls'] as List<dynamic>?;

        final List<LlmToolCall> calls = <LlmToolCall>[];
        if (rawCalls != null) {
          for (final dynamic item in rawCalls) {
            if (item is Map) {
              calls.add(LlmToolCall.fromJson(Map<String, dynamic>.from(item)));
            }
          }
        }

        return LlmOrchestrationResult.success(
          content: content,
          toolCalls: calls,
          model: responseModel,
        );
      } else {
        debugPrint('[LlmReasoningService] Upstream orchestrate error HTTP ${response.statusCode}');
        return const LlmOrchestrationResult.failure(
          errorMessage: 'I am having trouble connecting to my orchestration service right now.',
        );
      }
    } on SocketException catch (e) {
      debugPrint('[LlmReasoningService] Orchestrate connection error: $e');
      return const LlmOrchestrationResult.failure(
        errorMessage: 'I am having trouble connecting to my orchestration service right now.',
      );
    } catch (e) {
      debugPrint('[LlmReasoningService] Unexpected orchestrate error: $e');
      return const LlmOrchestrationResult.failure(
        errorMessage: 'I am having trouble connecting to my orchestration service right now.',
      );
    }
  }

  @override
  Future<Map<String, dynamic>> searchWeb({
    required String query,
    String? searchType,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) {
      return <String, dynamic>{
        'success': false,
        'message': 'Search query cannot be empty.',
      };
    }

    try {
      final Map<String, dynamic> payload = <String, dynamic>{
        'query': PiiScrubber.scrub(trimmed),
        if (searchType != null && searchType.isNotEmpty) 'search_type': searchType,
      };

      final HttpClientResponse response = await _postWithFailover(
        '/api/v1/reason/search',
        payload,
        timeout: const Duration(seconds: 20),
      );

      final String responseBody = await response.transform(utf8.decoder).join();
      if (response.statusCode == HttpStatus.ok) {
        return jsonDecode(responseBody) as Map<String, dynamic>;
      } else {
        return <String, dynamic>{
          'success': false,
          'message': 'Search service returned HTTP ${response.statusCode}',
        };
      }
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Failed to connect to search service: $e',
      };
    }
  }

  /// Best-effort sync of local user memories to backend SQLite so deleted/updated
  /// memories never reappear in Groq mode.
  Future<void> syncMemoriesWithBackend(List<String> memories) async {
    try {
      final HttpClientResponse response = await _postWithFailover(
        '/api/v1/live/memory',
        <String, dynamic>{'memories': memories},
        timeout: const Duration(seconds: 5),
      );
      await response.drain<void>();
    } catch (e) {
      debugPrint('[BackendLlmReasoningService] Memory sync warning: $e');
    }
  }
}
