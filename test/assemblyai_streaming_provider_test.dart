import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/core/errors/failures.dart';
import 'package:online_siribot/features/listening/data/asr/assemblyai_streaming_provider.dart';
import 'package:online_siribot/features/listening/data/models/audio_chunk.dart';
import 'package:online_siribot/features/listening/data/models/speech_provider_type.dart';
import 'package:online_siribot/features/listening/data/models/transcription_result.dart';

/// Fake HttpClientResponse that streams a string body with a status code.
class FakeHttpClientResponse extends Stream<List<int>> implements HttpClientResponse {
  @override
  final int statusCode;
  final String _body;

  FakeHttpClientResponse(this.statusCode, this._body);

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(utf8.encode(_body)).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Fake HttpClientRequest that yields a FakeHttpClientResponse when closed.
class FakeHttpClientRequest implements HttpClientRequest {
  final int statusCode;
  final String responseBody;

  FakeHttpClientRequest(this.statusCode, this.responseBody);

  @override
  Future<HttpClientResponse> close() async {
    return FakeHttpClientResponse(statusCode, responseBody);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Fake HttpClient that routes URLs to specified status codes and bodies.
class FakeHttpClient implements HttpClient {
  int statusCode;
  String responseBody;
  Uri? lastRequestedUri;

  FakeHttpClient({this.statusCode = 200, this.responseBody = ''});

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    lastRequestedUri = url;
    return FakeHttpClientRequest(statusCode, responseBody);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Fake WebSocket for simulating AssemblyAI real-time streaming protocol.
class FakeWebSocket extends Stream<dynamic> implements WebSocket {
  final StreamController<dynamic> _incomingController = StreamController<dynamic>.broadcast();
  final List<dynamic> sentMessages = <dynamic>[];
  bool isClosed = false;
  int? closeCodeValue;
  String? closeReasonValue;

  @override
  int? get closeCode => closeCodeValue;

  @override
  String? get closeReason => closeReasonValue;

  @override
  Duration? pingInterval;

  void emitFromServer(dynamic message) {
    if (!isClosed) {
      _incomingController.add(message);
    }
  }

  void emitServerError(dynamic error) {
    if (!isClosed) {
      _incomingController.addError(error);
    }
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _incomingController.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  void add(dynamic data) {
    sentMessages.add(data);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    isClosed = true;
    closeCodeValue = code;
    closeReasonValue = reason;
    await _incomingController.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AssemblyAiStreamingAsrProvider Tests', () {
    late FakeHttpClient fakeHttpClient;
    late FakeWebSocket fakeWebSocket;
    late AssemblyAiStreamingAsrProvider provider;
    String? lastWsUrl;

    final String validTokenResponse = jsonEncode(<String, dynamic>{
      'token': 'mock_assemblyai_token_xyz',
      'expires_in': 60,
      'websocket_url': 'wss://streaming.assemblyai.com/v3/ws',
      'sample_rate': 16000,
      'speech_model': 'universal-3-6-pro',
    });

    setUp(() {
      lastWsUrl = null;
      fakeHttpClient = FakeHttpClient(
        statusCode: 200,
        responseBody: validTokenResponse,
      );
      fakeWebSocket = FakeWebSocket();

      provider = AssemblyAiStreamingAsrProvider(
        backendBaseUrl: 'http://127.0.0.1:8000',
        httpClient: fakeHttpClient,
        webSocketConnector: (String url) async {
          lastWsUrl = url;
          return fakeWebSocket;
        },
      );
    });

    tearDown(() async {
      await provider.dispose();
    });

    test('Initial properties are correct', () {
      expect(provider.providerType, equals(SpeechProviderType.assemblyAi));
      expect(provider.displayName, equals('AssemblyAI Streaming (v3)'));
      expect(provider.isStreamingSupported, isTrue);
      expect(provider.isSessionActive, isFalse);
    });

    test('startTranscription connects to backend and establishes WebSocket with token', () async {
      final StreamController<AudioChunk> audioController = StreamController<AudioChunk>();

      provider.startTranscription(audioController.stream);

      // Allow microtask ticks for token fetch and WebSocket connection
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(fakeHttpClient.lastRequestedUri?.path, equals('/api/v1/asr/token'));
      expect(provider.isSessionActive, isTrue);
      expect(lastWsUrl, contains('language_codes=%5B%22en%22%5D'));

      await audioController.close();
    });

    test('Normalizes foreign Hindi transcript to English in Turn message', () async {
      final StreamController<AudioChunk> audioController = StreamController<AudioChunk>();
      final List<TranscriptionResult> results = <TranscriptionResult>[];

      final Stream<TranscriptionResult> transcriptStream =
          provider.startTranscription(audioController.stream);
      transcriptStream.listen(results.add);

      await Future<void>.delayed(const Duration(milliseconds: 30));

      fakeWebSocket.emitFromServer(jsonEncode(<String, dynamic>{
        'type': 'Turn',
        'transcript': 'कल सरन्या',
        'end_of_turn': true,
      }));

      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(results.length, equals(1));
      expect(results.first.text, equals('Call Saranya'));
      expect(results.first.isFinal, isTrue);

      await audioController.close();
    });

    test('Parses interim and final Turn messages into TranscriptionResult', () async {
      final StreamController<AudioChunk> audioController = StreamController<AudioChunk>();
      final List<TranscriptionResult> results = <TranscriptionResult>[];

      final Stream<TranscriptionResult> transcriptStream =
          provider.startTranscription(audioController.stream);
      transcriptStream.listen(results.add);

      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Simulate AssemblyAI Begin
      fakeWebSocket.emitFromServer(jsonEncode(<String, dynamic>{'type': 'Begin'}));

      // Simulate interim Turn
      fakeWebSocket.emitFromServer(jsonEncode(<String, dynamic>{
        'type': 'Turn',
        'transcript': 'Hello world',
        'end_of_turn': false,
        'words': <dynamic>[
          <String, dynamic>{'text': 'Hello', 'start': 0, 'end': 300, 'confidence': 0.95},
          <String, dynamic>{'text': 'world', 'start': 350, 'end': 700, 'confidence': 0.98},
        ],
      }));

      // Simulate final Turn
      fakeWebSocket.emitFromServer(jsonEncode(<String, dynamic>{
        'type': 'Turn',
        'transcript': 'Hello world.',
        'end_of_turn': true,
        'words': <dynamic>[
          <String, dynamic>{'text': 'Hello', 'start': 0, 'end': 300, 'confidence': 0.99},
          <String, dynamic>{'text': 'world.', 'start': 350, 'end': 750, 'confidence': 0.99},
        ],
      }));

      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(results.length, equals(2));

      // Interim check
      expect(results[0].text, equals('Hello world'));
      expect(results[0].isFinal, isFalse);
      expect(results[0].provider, equals(SpeechProviderType.assemblyAi));
      expect(results[0].words?.length, equals(2));

      // Final check
      expect(results[1].text, equals('Hello world.'));
      expect(results[1].isFinal, isTrue);
      expect(results[1].provider, equals(SpeechProviderType.assemblyAi));

      await audioController.close();
    });

    test('Streams PCM audio bytes to WebSocket as binary frames', () async {
      final StreamController<AudioChunk> audioController = StreamController<AudioChunk>();

      provider.startTranscription(audioController.stream);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final Uint8List testPcm = Uint8List.fromList(List<int>.filled(3200, 42));
      final AudioChunk chunk = AudioChunk(
        sequenceNumber: 0,
        bytes: testPcm,
        timestamp: const Duration(milliseconds: 100),
        normalizedEnergy: 0.1,
        dbfs: -50.0,
        peak: 50,
      );

      audioController.add(chunk);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(fakeWebSocket.sentMessages.length, equals(1));
      expect(fakeWebSocket.sentMessages.first, isA<Uint8List>());
      expect((fakeWebSocket.sentMessages.first as Uint8List).length, equals(3200));

      await audioController.close();
    });

    test('Sending chunk with isLast sends Terminate text message', () async {
      final StreamController<AudioChunk> audioController = StreamController<AudioChunk>();

      provider.startTranscription(audioController.stream);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final AudioChunk lastChunk = AudioChunk(
        sequenceNumber: 1,
        bytes: Uint8List(0),
        timestamp: const Duration(milliseconds: 200),
        normalizedEnergy: 0.0,
        dbfs: -96.0,
        peak: 0,
        isLast: true,
      );

      audioController.add(lastChunk);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(fakeWebSocket.sentMessages.length, equals(1));
      final dynamic msg = fakeWebSocket.sentMessages.first;
      expect(msg, isA<String>());
      expect(jsonDecode(msg as String)['type'], equals('Terminate'));

      await audioController.close();
    });

    test('Quota exhaustion (HTTP 402) produces AsrQuotaExhaustedFailure', () async {
      fakeHttpClient.statusCode = 402;
      fakeHttpClient.responseBody = jsonEncode(<String, dynamic>{
        'detail': 'AssemblyAI streaming quota or rate limit exceeded. Strictly no paid fallback.',
      });

      final StreamController<AudioChunk> audioController =
          StreamController<AudioChunk>.broadcast();
      final Completer<dynamic> errorCompleter = Completer<dynamic>();

      final Stream<TranscriptionResult> stream =
          provider.startTranscription(audioController.stream);
      stream.listen((_) {}, onError: (dynamic e) {
        if (!errorCompleter.isCompleted) {
          errorCompleter.complete(e);
        }
      });

      final dynamic caughtError = await errorCompleter.future;

      expect(caughtError, isA<AsrQuotaExhaustedFailure>());
      expect((caughtError as AsrQuotaExhaustedFailure).message, contains('quota or free credits'));

      audioController.close();
    });

    test('AssemblyAI server Error message emits AsrStreamFailure', () async {
      final StreamController<AudioChunk> audioController = StreamController<AudioChunk>();
      dynamic caughtError;

      final Stream<TranscriptionResult> stream =
          provider.startTranscription(audioController.stream);
      stream.listen((_) {}, onError: (dynamic e) => caughtError = e);

      await Future<void>.delayed(const Duration(milliseconds: 30));

      fakeWebSocket.emitFromServer(jsonEncode(<String, dynamic>{
        'type': 'Error',
        'error': 'Account session concurrency limit reached',
      }));

      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(caughtError, isA<AsrStreamFailure>());
      expect((caughtError as AsrStreamFailure).message, contains('concurrency limit'));

      await audioController.close();
    });

    test('stopTranscription cleanly sends Terminate and resets session', () async {
      final StreamController<AudioChunk> audioController = StreamController<AudioChunk>();

      provider.startTranscription(audioController.stream);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(provider.isSessionActive, isTrue);

      await provider.stopTranscription();

      expect(provider.isSessionActive, isFalse);
      expect(fakeWebSocket.sentMessages.any((msg) =>
          msg is String && jsonDecode(msg)['type'] == 'Terminate'), isTrue);

      await audioController.close();
    });

    test('Buffers post-boundary chunks arriving before WebSocket opens and drains them', () async {
      final Completer<WebSocket> wsCompleter = Completer<WebSocket>();
      final AssemblyAiStreamingAsrProvider delayedProvider = AssemblyAiStreamingAsrProvider(
        backendBaseUrl: 'http://127.0.0.1:8000',
        httpClient: fakeHttpClient,
        webSocketConnector: (String url) => wsCompleter.future,
      );

      final StreamController<AudioChunk> audioController = StreamController<AudioChunk>();
      delayedProvider.startTranscription(audioController.stream);

      // Audio arrives BEFORE WebSocket connection completes
      final chunk1 = AudioChunk(
        bytes: Uint8List.fromList(<int>[1, 2, 3]),
        sequenceNumber: 0,
        timestamp: Duration.zero,
        normalizedEnergy: 0.5,
        dbfs: -20.0,
      );
      final chunk2 = AudioChunk(
        bytes: Uint8List.fromList(<int>[4, 5, 6]),
        sequenceNumber: 1,
        timestamp: Duration.zero,
        normalizedEnergy: 0.5,
        dbfs: -20.0,
      );
      audioController.add(chunk1);
      audioController.add(chunk2);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fakeWebSocket.sentMessages.length, equals(0)); // Socket not open yet!

      // Now complete WebSocket handshake
      wsCompleter.complete(fakeWebSocket);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Both queued chunks must have been drained!
      expect(fakeWebSocket.sentMessages.length, equals(2));
      expect(fakeWebSocket.sentMessages[0], equals(<int>[1, 2, 3]));
      expect(fakeWebSocket.sentMessages[1], equals(<int>[4, 5, 6]));

      await audioController.close();
      await delayedProvider.dispose();
    });
  });
}
