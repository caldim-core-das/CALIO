import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';

import 'package:online_siribot/core/errors/failures.dart';
import 'package:online_siribot/features/listening/data/asr/assemblyai_streaming_provider.dart';
import 'package:online_siribot/features/listening/data/models/audio_chunk.dart';
import 'package:online_siribot/features/listening/data/models/transcription_result.dart';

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

class FakeHttpClient implements HttpClient {
  int statusCode;
  String responseBody;
  int getUrlCallCount = 0;

  FakeHttpClient({this.statusCode = 200, this.responseBody = ''});

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    getUrlCallCount++;
    return FakeHttpClientRequest(statusCode, responseBody);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeWebSocket extends Stream<dynamic> implements WebSocket {
  final StreamController<dynamic> _incomingController = StreamController<dynamic>.broadcast();
  final List<dynamic> sentMessages = <dynamic>[];
  bool isClosed = false;
  int? closeCodeValue;
  String? closeReasonValue;
  int closeCallCount = 0;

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
    if (data is String && data.contains('"Terminate"')) {
      // Simulate AssemblyAI v3 sending Termination message before socket close
      Future<void>.delayed(const Duration(milliseconds: 5), () {
        emitFromServer(jsonEncode(<String, dynamic>{'type': 'Termination'}));
      });
    }
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    isClosed = true;
    closeCallCount++;
    closeCodeValue = code;
    closeReasonValue = reason;
    await _incomingController.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AssemblyAI Concurrency & Session Lifecycle Invariant Tests', () {
    late FakeHttpClient fakeHttpClient;
    late List<FakeWebSocket> createdSockets;
    late AssemblyAiStreamingAsrProvider provider;

    final String validTokenResponse = jsonEncode(<String, dynamic>{
      'token': 'mock_assemblyai_token_invariant',
      'expires_in': 60,
      'websocket_url': 'wss://streaming.assemblyai.com/v3/ws',
      'sample_rate': 16000,
      'speech_model': 'universal-3-6-pro',
    });

    setUp(() {
      createdSockets = <FakeWebSocket>[];
      fakeHttpClient = FakeHttpClient(
        statusCode: 200,
        responseBody: validTokenResponse,
      );

      provider = AssemblyAiStreamingAsrProvider(
        backendBaseUrl: 'http://127.0.0.1:8000',
        httpClient: fakeHttpClient,
        webSocketConnector: (String url) async {
          final FakeWebSocket ws = FakeWebSocket();
          createdSockets.add(ws);
          return ws;
        },
      );
    });

    tearDown(() async {
      await provider.dispose();
    });

    test('Strict Invariant: Exactly ONE active WebSocket exists per pipeline', () async {
      final StreamController<AudioChunk> audio1 = StreamController<AudioChunk>();
      provider.startTranscription(audio1.stream);

      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(createdSockets.length, equals(1));
      expect(provider.isSessionActive, isTrue);

      await audio1.close();
    });

    test('Session Reuse: Continuous conversation reuses active WebSocket without creating duplicate connections', () async {
      final StreamController<AudioChunk> turn1Audio = StreamController<AudioChunk>();
      provider.startTranscription(turn1Audio.stream);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(createdSockets.length, equals(1));
      expect(fakeHttpClient.getUrlCallCount, equals(1));
      expect(provider.isSessionActive, isTrue);

      // Assistant speaks TTS: pause transcription
      provider.pauseTranscription();
      expect(provider.isPaused, isTrue);
      expect(provider.isSessionActive, isTrue);

      // Turn 2 begins: startTranscription on active session must REUSE existing socket
      final StreamController<AudioChunk> turn2Audio = StreamController<AudioChunk>();
      provider.startTranscription(turn2Audio.stream);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Invariant: NO new token fetch and NO new WebSocket connector call!
      expect(createdSockets.length, equals(1), reason: 'Must reuse existing WebSocket!');
      expect(fakeHttpClient.getUrlCallCount, equals(1), reason: 'Must NOT fetch new token on turn 2!');
      expect(provider.isPaused, isFalse);

      await turn1Audio.close();
      await turn2Audio.close();
    });

    test('Audio frames are NOT sent over WebSocket while transcription is paused', () async {
      final StreamController<AudioChunk> audioController = StreamController<AudioChunk>();
      provider.startTranscription(audioController.stream);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final FakeWebSocket socket = createdSockets.first;
      expect(socket.sentMessages.length, equals(0));

      // Send chunk while active
      audioController.add(AudioChunk(
        bytes: Uint8List.fromList(<int>[1, 2, 3]),
        sequenceNumber: 0,
        timestamp: Duration.zero,
        normalizedEnergy: 0.2,
        dbfs: -40.0,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(socket.sentMessages.length, equals(1));

      // Pause transcription (e.g. while TTS is speaking)
      provider.pauseTranscription();

      // Audio from speaker should be ignored!
      audioController.add(AudioChunk(
        bytes: Uint8List.fromList(<int>[99, 99, 99]),
        sequenceNumber: 1,
        timestamp: const Duration(milliseconds: 100),
        normalizedEnergy: 0.8,
        dbfs: -20.0,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(socket.sentMessages.length, equals(1), reason: 'Paused chunk must be suppressed to prevent echo!');

      // Resume transcription for next turn
      provider.resumeTranscription();
      audioController.add(AudioChunk(
        bytes: Uint8List.fromList(<int>[4, 5, 6]),
        sequenceNumber: 2,
        timestamp: const Duration(milliseconds: 200),
        normalizedEnergy: 0.3,
        dbfs: -35.0,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(socket.sentMessages.length, equals(2));

      await audioController.close();
    });

    test('Awaited Serialized Termination: Old socket is closed before new socket is created when session is stopped', () async {
      final StreamController<AudioChunk> audio1 = StreamController<AudioChunk>();
      provider.startTranscription(audio1.stream);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(createdSockets.length, equals(1));
      final FakeWebSocket firstSocket = createdSockets.first;
      expect(firstSocket.isClosed, isFalse);

      // Explicitly stop session
      await provider.stopTranscription();
      expect(firstSocket.isClosed, isTrue);
      expect(provider.isSessionActive, isFalse);

      // Start completely new session
      final StreamController<AudioChunk> audio2 = StreamController<AudioChunk>();
      provider.startTranscription(audio2.stream);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(createdSockets.length, equals(2));
      expect(createdSockets[1].isClosed, isFalse);

      await audio1.close();
      await audio2.close();
    });

    test('Handles 1008 concurrency error with 60-second backoff and blocks immediate reconnection', () async {
      final StreamController<AudioChunk> audio1 = StreamController<AudioChunk>();
      dynamic caughtError;

      final Stream<TranscriptionResult> stream = provider.startTranscription(audio1.stream);
      final StreamSubscription<TranscriptionResult> sub =
          stream.listen((_) {}, onError: (dynamic e) => caughtError = e);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final FakeWebSocket socket = createdSockets.first;
      // Server emits 1008 concurrency error
      socket.emitFromServer(jsonEncode(<String, dynamic>{
        'type': 'Error',
        'error': 'Unauthorized Connection: Too many concurrent sessions',
      }));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(caughtError, isA<AsrConcurrencyFailure>());
      expect((caughtError as AsrConcurrencyFailure).backoffDuration.inSeconds, equals(60));
      expect(provider.isConcurrencyBackoffActive, isTrue);

      // Attempting to start transcription during cooldown immediately throws AsrConcurrencyFailure
      final StreamController<AudioChunk> audio2 = StreamController<AudioChunk>();
      expect(
        () => provider.startTranscription(audio2.stream),
        throwsA(isA<AsrConcurrencyFailure>()),
      );

      await sub.cancel();
      audio1.close();
      audio2.close();
    });

    test('Rapid concurrent startTranscription calls share single WebSocket connection', () async {
      final StreamController<AudioChunk> audio1 = StreamController<AudioChunk>();
      final StreamController<AudioChunk> audio2 = StreamController<AudioChunk>();

      // Call startTranscription twice rapidly while connection is in-flight
      provider.startTranscription(audio1.stream);
      provider.startTranscription(audio2.stream);

      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Strictly exactly ONE socket must be created!
      expect(createdSockets.length, equals(1));
      expect(provider.isSessionActive, isTrue);

      await audio1.close();
      await audio2.close();
    });

    test('Properly awaits server Termination message before closing socket', () async {
      final StreamController<AudioChunk> audio1 = StreamController<AudioChunk>();
      provider.startTranscription(audio1.stream);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final FakeWebSocket socket = createdSockets.first;
      expect(socket.isClosed, isFalse);

      await provider.stopTranscription();

      // Verify Terminate was sent to server
      expect(
        socket.sentMessages.any((dynamic m) => m is String && m.contains('"Terminate"')),
        isTrue,
      );
      // Verify socket was closed after Termination handshake
      expect(socket.isClosed, isTrue);
      expect(provider.isSessionActive, isFalse);

      await audio1.close();
    });
  });
}
