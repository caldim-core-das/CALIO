import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';

class MockHttpClient implements HttpClient {
  final Future<HttpClientRequest> Function(Uri url) onPostUrl;

  MockHttpClient(this.onPostUrl);

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> postUrl(Uri url) => onPostUrl(url);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockHttpClientRequest implements HttpClientRequest {
  final HttpHeaders _headers = _MockHttpHeaders();
  final List<List<int>> _body = <List<int>>[];
  final HttpClientResponse response;

  MockHttpClientRequest(this.response);

  @override
  HttpHeaders get headers => _headers;

  @override
  void write(Object? obj) {
    if (obj != null) {
      _body.add(utf8.encode(obj.toString()));
    }
  }

  @override
  Future<HttpClientResponse> close() async {
    return response;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockHttpClientResponse extends StreamView<List<int>> implements HttpClientResponse {
  @override
  final int statusCode;
  final String responseBody;

  MockHttpClientResponse(this.statusCode, this.responseBody)
      : super(Stream<List<int>>.value(utf8.encode(responseBody)));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpHeaders implements HttpHeaders {
  ContentType? _contentType;

  @override
  set contentType(ContentType? contentType) {
    _contentType = contentType;
  }

  @override
  ContentType? get contentType => _contentType;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('BackendLlmReasoningService Unit Tests', () {
    test('Successful query returns LlmReasoningResult.success with answer', () async {
      final MockHttpClientResponse mockResponse = MockHttpClientResponse(
        200,
        jsonEncode(<String, dynamic>{
          'answer': '2 plus 2 is 4.',
          'model': 'openai/gpt-oss-20b',
          'prompt': 'What is 2 plus 2?',
          'status': 'success',
        }),
      );

      final MockHttpClient mockClient = MockHttpClient((Uri uri) async {
        expect(uri.path, '/api/v1/reason');
        return MockHttpClientRequest(mockResponse);
      });

      final BackendLlmReasoningService service = BackendLlmReasoningService(
        backendBaseUrl: 'http://127.0.0.1:8000',
        httpClient: mockClient,
      );

      final LlmReasoningResult result = await service.query(prompt: 'What is 2 plus 2?');
      expect(result.isSuccess, isTrue);
      expect(result.answer, '2 plus 2 is 4.');
      expect(result.model, 'openai/gpt-oss-20b');
    });

    test('HTTP error from backend returns truthful error failure', () async {
      final MockHttpClientResponse mockResponse = MockHttpClientResponse(
        502,
        jsonEncode(<String, dynamic>{'detail': 'Upstream Groq error'}),
      );

      final MockHttpClient mockClient = MockHttpClient((Uri uri) async {
        return MockHttpClientRequest(mockResponse);
      });

      final BackendLlmReasoningService service = BackendLlmReasoningService(
        backendBaseUrl: 'http://127.0.0.1:8000',
        httpClient: mockClient,
      );

      final LlmReasoningResult result = await service.query(prompt: 'What is RAG?');
      expect(result.isSuccess, isFalse);
      expect(result.errorMessage, contains('having trouble connecting to my reasoning service'));
    });

    test('Network/Socket error returns truthful error message', () async {
      final MockHttpClient mockClient = MockHttpClient((Uri uri) async {
        throw const SocketException('Connection refused');
      });

      final BackendLlmReasoningService service = BackendLlmReasoningService(
        backendBaseUrl: 'http://127.0.0.1:8000',
        httpClient: mockClient,
      );

      final LlmReasoningResult result = await service.query(prompt: 'What is time?');
      expect(result.isSuccess, isFalse);
      expect(result.errorMessage, contains('having trouble connecting to my reasoning service'));
    });

    test('Empty prompt returns failure without sending network request', () async {
      final BackendLlmReasoningService service = BackendLlmReasoningService();
      final LlmReasoningResult result = await service.query(prompt: '   ');
      expect(result.isSuccess, isFalse);
      expect(result.errorMessage, contains('Prompt cannot be empty'));
    });
  });
}
