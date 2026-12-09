import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';

import '../../../../core/errors/failures.dart';
import '../../../../core/utils/english_text_normalizer.dart';
import '../models/audio_chunk.dart';
import '../models/speech_provider_type.dart';
import '../models/transcription_result.dart';
import 'asr_provider.dart';

/// Function signature for creating WebSocket connections (allows mocking in unit tests).
typedef WebSocketConnector = Future<WebSocket> Function(String url);

/// Connection lifecycle states for [AssemblyAiStreamingAsrProvider].
enum AsrConnectionState {
  idle,
  connecting,
  streaming,
  paused,
  closing,
  disposed,
}

/// AssemblyAI Real-Time Streaming ASR Provider (v3 WebSocket).
///
/// Features:
/// - Connects to local FastAPI backend to obtain short-lived temporary tokens.
/// - Streams raw 16kHz mono PCM16 audio chunks directly to AssemblyAI v3 WebSocket.
/// - Single-Session Invariant: Strictly ensures at most ONE active WebSocket exists at any time.
/// - Awaited Serialized Termination: Fully closes previous sockets before connecting anew.
/// - Controlled Backoff: Automatically enforces cooldown on concurrency limit errors.
/// - Strict Cost Policy: Exclusively uses free account tier. Never triggers billing.
/// - Privacy: Never logs API keys, temporary tokens, or raw audio.
class AssemblyAiStreamingAsrProvider implements AsrProvider {
  /// Base URL of the SiriBot Online backend service.
  final List<String> backendBaseUrls;
  String _activeBaseUrl;
  String get backendBaseUrl => _activeBaseUrl;

  final HttpClient _httpClient;
  final WebSocketConnector _wsConnector;
  final Future<String?> Function()? authTokenProvider;

  AsrConnectionState _connectionState = AsrConnectionState.idle;
  int _sessionGeneration = 0;
  DateTime? _concurrencyBackoffUntil;
  Completer<void>? _terminationCompleter;
  Completer<void>? _serverTerminationCompleter;
  Future<void>? _activeConnectionFuture;

  StreamController<TranscriptionResult>? _transcriptionController;
  StreamSubscription<AudioChunk>? _audioSubscription;
  WebSocket? _webSocket;
  StreamSubscription<dynamic>? _wsSubscription;

  final List<Uint8List> _preConnectionQueue = <Uint8List>[];
  bool _pendingTerminate = false;
  bool _hasTerminated = false;
  bool _isPaused = false;

  AssemblyAiStreamingAsrProvider({
    String? backendBaseUrl,
    List<String>? backendBaseUrls,
    HttpClient? httpClient,
    WebSocketConnector? webSocketConnector,
    this.authTokenProvider,
  })  : backendBaseUrls = backendBaseUrls ??
            (backendBaseUrl != null
                ? <String>[backendBaseUrl]
                : <String>['http://127.0.0.1:8000', 'http://192.168.1.138:8000', 'http://10.26.145.59:8000']),
        _activeBaseUrl = backendBaseUrl ?? _defaultBackendUrl(),
        _httpClient = httpClient ?? (HttpClient()..connectionTimeout = const Duration(seconds: 5)),
        _wsConnector = webSocketConnector ?? _defaultWsConnector;

  static String _defaultBackendUrl() {
    // 127.0.0.1 works via ADB reverse tcp:8000 tcp:8000 on physical Android
    return 'http://127.0.0.1:8000';
  }

  static Future<WebSocket> _defaultWsConnector(String url) async {
    final WebSocket socket = await WebSocket.connect(url);
    socket.pingInterval = const Duration(seconds: 15);
    return socket;
  }

  @override
  SpeechProviderType get providerType => SpeechProviderType.assemblyAi;

  @override
  String get displayName => providerType.displayName;

  @override
  bool get isStreamingSupported => true;

  /// Current connection state of the provider.
  AsrConnectionState get connectionState => _connectionState;

  /// Whether a WebSocket streaming session is currently active.
  @override
  bool get isSessionActive =>
      (_connectionState == AsrConnectionState.streaming ||
          _connectionState == AsrConnectionState.paused) &&
      _webSocket != null &&
      !_hasTerminated;

  /// Whether the session is currently paused (audio frame transmission muted).
  @override
  bool get isPaused => _isPaused;

  /// Pauses audio transmission to the ASR engine (e.g. during TTS playback in multi-turn conversation).
  @override
  void pauseTranscription() {
    _isPaused = true;
    _preConnectionQueue.clear();
    if (_connectionState == AsrConnectionState.streaming) {
      _connectionState = AsrConnectionState.paused;
    }
    debugPrint('[AssemblyAI Provider] Transcription paused (audio frame transmission muted).');
  }

  /// Resumes audio transmission to the ASR engine on an existing active session.
  @override
  void resumeTranscription() {
    _isPaused = false;
    if (_connectionState == AsrConnectionState.paused) {
      _connectionState = AsrConnectionState.streaming;
    }
    debugPrint('[AssemblyAI Provider] Transcription resumed (audio frame transmission active).');
  }

  /// Whether a connection handshake is currently in progress.
  bool get isConnecting => _connectionState == AsrConnectionState.connecting;

  /// Whether session termination is currently in progress.
  bool get isClosing => _connectionState == AsrConnectionState.closing;

  /// Timestamp until which concurrency backoff is in effect, if any.
  DateTime? get concurrencyBackoffUntil => _concurrencyBackoffUntil;

  /// Whether concurrency backoff is currently active.
  bool get isConcurrencyBackoffActive =>
      _concurrencyBackoffUntil != null && DateTime.now().isBefore(_concurrencyBackoffUntil!);

  @override
  Future<void> initialize() async {
    // Zero network activity during standby initialization.
    // Backend token provisioning is invoked strictly on-demand after wake word.
  }

  @override
  Stream<TranscriptionResult> startTranscription(Stream<AudioChunk> audioStream) {
    if (_connectionState == AsrConnectionState.disposed) {
      throw const AsrConfigurationFailure('Provider is disposed', null, 'AssemblyAI');
    }

    if (isConcurrencyBackoffActive) {
      final int remainingSec = _concurrencyBackoffUntil!.difference(DateTime.now()).inSeconds + 1;
      throw AsrConcurrencyFailure(
        'AssemblyAI session concurrency limit in effect. Cooldown active for ${remainingSec}s.',
        null,
        _concurrencyBackoffUntil!.difference(DateTime.now()),
      );
    }

    // 1. Single-Session Invariant: If a session is already connected and active, reuse it!
    if (isSessionActive && _transcriptionController != null && !_transcriptionController!.isClosed) {
      debugPrint('[AssemblyAI Provider] Existing active WebSocket session reused for next turn.');
      _isPaused = false;
      _connectionState = AsrConnectionState.streaming;
      _audioSubscription?.cancel();
      _audioSubscription = audioStream.listen(
        _handleAudioChunk,
        onError: (dynamic error) {
          debugPrint('[AssemblyAI Provider] Audio stream error: $error');
          if (_transcriptionController != null && !_transcriptionController!.isClosed) {
            _transcriptionController!.addError(
              AsrStreamFailure('Audio capture error during transcription', error),
            );
          }
        },
        onDone: () async {
          debugPrint('[AssemblyAI Provider] Audio stream ended. Sending terminate...');
          await _sendTerminateMessage();
        },
        cancelOnError: false,
      );
      return _transcriptionController!.stream;
    }

    // 2. In-flight Connection Invariant: If a session is currently connecting, reuse its stream!
    if ((isConnecting || _activeConnectionFuture != null) &&
        _transcriptionController != null &&
        !_transcriptionController!.isClosed) {
      debugPrint('[AssemblyAI Provider] Session handshake currently in progress. Reusing in-flight session stream.');
      _audioSubscription?.cancel();
      _audioSubscription = audioStream.listen(
        _handleAudioChunk,
        onError: (dynamic error) {
          debugPrint('[AssemblyAI Provider] Audio stream error: $error');
          if (_transcriptionController != null && !_transcriptionController!.isClosed) {
            _transcriptionController!.addError(
              AsrStreamFailure('Audio capture error during transcription', error),
            );
          }
        },
        onDone: () async {
          debugPrint('[AssemblyAI Provider] Audio stream ended. Sending terminate...');
          await _sendTerminateMessage();
        },
        cancelOnError: false,
      );
      return _transcriptionController!.stream;
    }

    final int currentGen = ++_sessionGeneration;

    _transcriptionController?.close();
    final StreamController<TranscriptionResult> controller =
        StreamController<TranscriptionResult>.broadcast();
    _transcriptionController = controller;

    _activeConnectionFuture = _executeTranscriptionSession(currentGen, audioStream, controller);

    return controller.stream;
  }

  Future<void> _executeTranscriptionSession(
    int generation,
    Stream<AudioChunk> audioStream,
    StreamController<TranscriptionResult> controller,
  ) async {
    try {
      // 1. Ensure any previous session is fully terminated and socket closed before proceeding
      await _terminateAndCleanup(force: false);

      if (generation != _sessionGeneration || _connectionState == AsrConnectionState.disposed || _connectionState == AsrConnectionState.closing) {
        debugPrint('[AssemblyAI Provider] Session #$generation superseded during prior session cleanup.');
        return;
      }

      _connectionState = AsrConnectionState.connecting;
      _hasTerminated = false;
      _pendingTerminate = false;
      _isPaused = false;
      _preConnectionQueue.clear();

      // Immediately buffer post-boundary chunks from the audio stream
      _audioSubscription = audioStream.listen(
        _handleAudioChunk,
        onError: (dynamic error) {
          debugPrint('[AssemblyAI Provider] Audio stream error: $error');
          if (!controller.isClosed) {
            controller.addError(
              AsrStreamFailure('Audio capture error during transcription', error),
            );
          }
        },
        onDone: () async {
          debugPrint('[AssemblyAI Provider] Audio stream ended. Sending terminate...');
          await _sendTerminateMessage();
        },
        cancelOnError: false,
      );

      // 2. Fetch short-lived token from backend
      final Map<String, dynamic> tokenData = await _fetchTemporaryToken();
      if (generation != _sessionGeneration || _connectionState == AsrConnectionState.disposed || _connectionState == AsrConnectionState.closing) {
        debugPrint('[AssemblyAI Provider] Session #$generation superseded after token fetch.');
        return;
      }

      final String token = tokenData['token'] as String;
      final String wsUrlBase =
          tokenData['websocket_url'] as String? ?? 'wss://streaming.assemblyai.com/v3/ws';
      final int sampleRate = tokenData['sample_rate'] as int? ?? 16000;
      final String speechModel = tokenData['speech_model'] as String? ?? 'universal-3-6-pro';

      // 3. Connect to AssemblyAI v3 WebSocket with English language constraint & speech endpointing tuning
      final Uri uri = Uri.parse(wsUrlBase).replace(
        queryParameters: <String, String>{
          'token': token,
          'sample_rate': sampleRate.toString(),
          'speech_model': speechModel,
          'language_codes': jsonEncode(<String>['en']),
          'min_turn_silence': '400',
          'max_turn_silence': '2000',
        },
      );
      final String fullWsUrl = uri.toString();

      debugPrint(
        '[AssemblyAI Provider] Connecting to AssemblyAI v3 WebSocket '
        '(sample_rate: $sampleRate, model: $speechModel, language_codes: ["en"])...',
      );
      final WebSocket socket = await _wsConnector(fullWsUrl);

      // 4. Concurrency Guard: Check if this session was superseded during connection handshake
      if (generation != _sessionGeneration || _connectionState == AsrConnectionState.disposed || _connectionState == AsrConnectionState.closing) {
        debugPrint('[AssemblyAI Provider] WebSocket connected but session #$generation was superseded. Closing immediately.');
        try {
          await socket.close();
        } catch (_) {}
        return;
      }

      _webSocket = socket;
      _connectionState = AsrConnectionState.streaming;
      debugPrint('[AssemblyAI Provider] WebSocket connected successfully. Draining ${_preConnectionQueue.length} post-boundary buffered chunks...');

      // Drain all buffered post-boundary frames in chronological order
      for (final Uint8List frameBytes in _preConnectionQueue) {
        try {
          _webSocket!.add(frameBytes);
        } catch (e) {
          debugPrint('[AssemblyAI Provider] Error draining buffered frame: $e');
        }
      }
      _preConnectionQueue.clear();

      if (_pendingTerminate) {
        await _sendTerminateMessage();
      }

      // 5. Listen to incoming transcript events from AssemblyAI
      _wsSubscription = _webSocket!.listen(
        _handleServerMessage,
        onError: _handleServerError,
        onDone: _handleServerDone,
        cancelOnError: false,
      );
    } on AsrProviderFailure catch (e) {
      _connectionState = AsrConnectionState.idle;
      if (!controller.isClosed) {
        controller.addError(e);
      }
      await _terminateAndCleanup(force: true);
    } catch (e, st) {
      _connectionState = AsrConnectionState.idle;
      final String errStr = e.toString().toLowerCase();
      final bool isConcurrency = errStr.contains('concurrent') ||
          errStr.contains('concurrency') ||
          errStr.contains('1008') ||
          errStr.contains('too many');
      if (isConcurrency) {
        _concurrencyBackoffUntil = DateTime.now().add(const Duration(seconds: 60));
        debugPrint('[AssemblyAI Provider] Concurrency limit detected on connect. Cooldown active for 60s.');
        if (!controller.isClosed) {
          controller.addError(
            AsrConcurrencyFailure(
              'Unauthorized Connection: Too many concurrent sessions',
              e,
              const Duration(seconds: 60),
            ),
          );
        }
      } else {
        debugPrint('[AssemblyAI Provider] Session initialization failed: $e\n$st');
        if (!controller.isClosed) {
          controller.addError(
            AsrNetworkFailure('Failed to establish ASR session: $e', e),
          );
        }
      }
      await _terminateAndCleanup(force: true);
    } finally {
      if (generation == _sessionGeneration) {
        _activeConnectionFuture = null;
      }
    }
  }

  Future<Map<String, dynamic>> _fetchTemporaryToken() async {
    final List<String> candidates = <String>[
      _activeBaseUrl,
      ...backendBaseUrls.where((String u) => u != _activeBaseUrl),
    ];

    Object? lastError;

    for (final String candidate in candidates) {
      final Uri uri = Uri.parse('$candidate/api/v1/asr/token?expires_in_seconds=60');
      try {
        debugPrint('[AssemblyAI Provider] Requesting temporary token from $uri ...');
        final String? bearer = authTokenProvider != null ? await authTokenProvider!() : null;
        final HttpClientRequest request = await _httpClient.getUrl(uri).timeout(
              const Duration(seconds: 5),
            );
        if (bearer != null && bearer.trim().isNotEmpty) {
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${bearer.trim()}');
        }
        final HttpClientResponse response = await request.close().timeout(
              const Duration(seconds: 5),
            );

        final String responseBody = await response.transform(utf8.decoder).join();
        debugPrint('[AssemblyAI Provider] Token response (HTTP ${response.statusCode})');

        if (response.statusCode == 200 || response.statusCode == 201) {
          final dynamic decoded = jsonDecode(responseBody);
          if (decoded is Map<String, dynamic> && decoded.containsKey('token')) {
            if (_activeBaseUrl != candidate) {
              debugPrint('[AssemblyAI Provider] Switched active backend URL to: $candidate');
              _activeBaseUrl = candidate;
            }
            return decoded;
          }
          throw const AsrConfigurationFailure(
            'Backend returned invalid token response format',
            null,
            'AssemblyAI',
          );
        } else if (response.statusCode == 402 || response.statusCode == 429) {
          throw const AsrQuotaExhaustedFailure(
            'AssemblyAI quota or free credits exhausted. No paid fallback permitted under strict cost policy.',
            null,
            'AssemblyAI',
          );
        } else if (response.statusCode == 500) {
          throw AsrConfigurationFailure(
            'Backend ASR service error: $responseBody',
            null,
            'AssemblyAI',
          );
        } else {
          throw AsrNetworkFailure(
            'Failed to obtain temporary token (HTTP ${response.statusCode})',
            responseBody,
            'AssemblyAI',
          );
        }
      } on SocketException catch (e) {
        lastError = e;
        debugPrint('[AssemblyAI Provider ERROR] SocketException reaching backend at $uri: $e (OS Error: ${e.osError}). Attempting fallback...');
      } on TimeoutException catch (e) {
        lastError = e;
        debugPrint('[AssemblyAI Provider ERROR] Timeout reaching backend at $uri: $e. Attempting fallback...');
      } catch (e, st) {
        debugPrint('[AssemblyAI Provider ERROR] Unexpected exception during token request: $e\n$st');
        rethrow;
      }
    }

    if (lastError is SocketException) {
      throw AsrNetworkFailure(
        'Cannot reach SiriBot Online backend at $_activeBaseUrl (${lastError.message}, ${lastError.osError}). Ensure backend server is running and "adb reverse tcp:8000 tcp:8000" is active.',
        lastError,
        'AssemblyAI',
      );
    } else if (lastError is TimeoutException) {
      throw AsrNetworkFailure(
        'Connection to backend token service timed out at $_activeBaseUrl',
        lastError,
        'AssemblyAI',
      );
    }
    throw AsrNetworkFailure(
      'Failed to obtain temporary token from all backend candidates: $candidates',
      null,
      'AssemblyAI',
    );
  }

  void _handleAudioChunk(AudioChunk chunk) {
    if (_hasTerminated || _isPaused) return;

    if (chunk.isLast) {
      if (_webSocket != null) {
        _sendTerminateMessage();
      } else {
        _pendingTerminate = true;
      }
      return;
    }

    if (chunk.bytes.isNotEmpty) {
      if (_webSocket != null &&
          (_connectionState == AsrConnectionState.streaming ||
              _connectionState == AsrConnectionState.paused)) {
        try {
          // Send raw binary frame directly over WebSocket (NEVER base64 or JSON)
          _webSocket!.add(chunk.bytes);
        } catch (e) {
          debugPrint('[AssemblyAI Provider] Error sending audio frame: $e');
        }
      } else if (_connectionState == AsrConnectionState.connecting) {
        // Buffer post-boundary command frames captured while connecting (cap at 30 chunks = 3 seconds)
        if (_preConnectionQueue.length < 30) {
          _preConnectionQueue.add(chunk.bytes);
        }
      }
    }
  }

  void _handleServerMessage(dynamic message) {
    if (message is! String) return;

    try {
      final dynamic decoded = jsonDecode(message);
      if (decoded is! Map<String, dynamic>) return;

      final String messageType = decoded['type'] as String? ?? '';

      switch (messageType) {
        case 'Begin':
          debugPrint('[AssemblyAI Provider] Session confirmed by server (Begin)');
          break;

        case 'SpeechStarted':
          debugPrint('[AssemblyAI Provider] Speech detected by server VAD');
          break;

        case 'Turn':
          final String rawTranscript = decoded['transcript'] as String? ?? '';
          final String transcript = EnglishTextNormalizer.normalize(rawTranscript);
          final bool isFinal = decoded['end_of_turn'] == true;
          final List<WordTiming>? words = _parseWords(decoded['words']);

          if (transcript.isNotEmpty) {
            debugPrint('[AssemblyAI Provider] [TRANSCRIPT] isFinal=$isFinal (${transcript.length} chars)');
            final TranscriptionResult result = TranscriptionResult(
              text: transcript,
              isFinal: isFinal,
              provider: SpeechProviderType.assemblyAi,
              words: words,
            );
            _transcriptionController?.add(result);
          }
          break;

        case 'Error':
          final String errorText = decoded['error'] as String? ?? 'AssemblyAI streaming error';
          debugPrint('[AssemblyAI Provider] Server error: $errorText');
          final bool isConcurrency = errorText.toLowerCase().contains('concurrent') ||
              errorText.toLowerCase().contains('concurrency') ||
              errorText.toLowerCase().contains('too many');
          if (isConcurrency) {
            _concurrencyBackoffUntil = DateTime.now().add(const Duration(seconds: 60));
            debugPrint('[AssemblyAI Provider] Concurrency limit detected. Cooldown active for 60s.');
            _transcriptionController?.addError(
              AsrConcurrencyFailure(errorText, null, const Duration(seconds: 60)),
            );
          } else {
            _transcriptionController?.addError(
              AsrStreamFailure(errorText, null, 'AssemblyAI'),
            );
          }
          break;

        case 'Termination':
          debugPrint('[AssemblyAI Provider] Session terminated by server cleanly');
          _hasTerminated = true;
          if (_serverTerminationCompleter != null && !_serverTerminationCompleter!.isCompleted) {
            _serverTerminationCompleter!.complete();
          }
          _serverTerminationCompleter = null;
          break;

        default:
          debugPrint('[AssemblyAI Provider] Unknown message type: $messageType');
          break;
      }
    } catch (e) {
      debugPrint('[AssemblyAI Provider] Error parsing server message: $e');
    }
  }

  List<WordTiming>? _parseWords(dynamic rawWords) {
    if (rawWords is! List) return null;
    final List<WordTiming> words = <WordTiming>[];

    for (final dynamic item in rawWords) {
      if (item is Map<String, dynamic>) {
        final String rawWord = item['text'] as String? ?? '';
        final String text = EnglishTextNormalizer.normalize(rawWord);
        final int startMs = item['start'] as int? ?? 0;
        final int endMs = item['end'] as int? ?? 0;
        final double? conf = (item['confidence'] as num?)?.toDouble();

        if (text.isNotEmpty) {
          words.add(WordTiming(
            word: text,
            startOffset: Duration(milliseconds: startMs),
            endOffset: Duration(milliseconds: endMs),
            confidence: conf,
          ));
        }
      }
    }
    return words;
  }

  void _handleServerError(dynamic error) {
    debugPrint('[AssemblyAI Provider] WebSocket error: $error');
    final String errStr = error.toString().toLowerCase();
    final bool isConcurrency = errStr.contains('concurrent') ||
        errStr.contains('concurrency') ||
        errStr.contains('too many') ||
        errStr.contains('1008');
    if (isConcurrency) {
      _concurrencyBackoffUntil = DateTime.now().add(const Duration(seconds: 60));
      _transcriptionController?.addError(
        AsrConcurrencyFailure(
          'Unauthorized Connection: Too many concurrent sessions',
          error,
          const Duration(seconds: 60),
        ),
      );
    } else {
      _transcriptionController?.addError(
        AsrStreamFailure('AssemblyAI WebSocket error: $error', error),
      );
    }
    if (_serverTerminationCompleter != null && !_serverTerminationCompleter!.isCompleted) {
      _serverTerminationCompleter!.complete();
    }
    _serverTerminationCompleter = null;
  }

  void _handleServerDone() {
    final int? closeCode = _webSocket?.closeCode;
    final String? closeReason = _webSocket?.closeReason;
    debugPrint('[AssemblyAI Provider] WebSocket closed (code: $closeCode, reason: $closeReason)');

    if (closeCode == 1008) {
      final bool isConcurrency = closeReason != null &&
          (closeReason.toLowerCase().contains('concurrent') ||
              closeReason.toLowerCase().contains('concurrency') ||
              closeReason.toLowerCase().contains('too many'));
      if (isConcurrency) {
        _concurrencyBackoffUntil = DateTime.now().add(const Duration(seconds: 60));
        _transcriptionController?.addError(
          AsrConcurrencyFailure(
            'AssemblyAI streaming policy violation (close 1008): $closeReason',
            null,
            const Duration(seconds: 60),
          ),
        );
      } else {
        _transcriptionController?.addError(
          AsrQuotaExhaustedFailure(
            'AssemblyAI streaming policy violation (close 1008): $closeReason',
          ),
        );
      }
    } else if (closeCode == 3008) {
      _transcriptionController?.addError(
        AsrStreamFailure('AssemblyAI streaming session expired: $closeReason'),
      );
    }

    if (_serverTerminationCompleter != null && !_serverTerminationCompleter!.isCompleted) {
      _serverTerminationCompleter!.complete();
    }
    _serverTerminationCompleter = null;
    _terminateAndCleanup(force: true);
  }

  Future<void> _sendTerminateMessage() async {
    if (_hasTerminated || _webSocket == null) return;
    _hasTerminated = true;

    try {
      // Send text control frame to terminate stream cleanly
      _webSocket!.add(jsonEncode(<String, String>{'type': 'Terminate'}));
    } catch (e) {
      debugPrint('[AssemblyAI Provider] Error sending Terminate message: $e');
    }
  }

  @override
  Future<void> forceEndpoint() async {
    if (_webSocket != null && isSessionActive) {
      try {
        debugPrint('[AssemblyAI Provider] Sending ForceEndpoint control frame...');
        _webSocket!.add(jsonEncode(<String, String>{'type': 'ForceEndpoint'}));
      } catch (e) {
        debugPrint('[AssemblyAI Provider] Error sending ForceEndpoint: $e');
      }
    }
  }

  @override
  Future<void> stopTranscription() async {
    debugPrint('[AssemblyAI Provider] stopTranscription() requested');
    _sessionGeneration++;
    await _terminateAndCleanup(force: false);
  }

  Future<void> _terminateAndCleanup({bool force = false}) async {
    if (_connectionState == AsrConnectionState.closing) {
      await _terminationCompleter?.future;
      return;
    }

    if (_webSocket == null && _connectionState == AsrConnectionState.idle && _activeConnectionFuture == null) {
      return;
    }

    final bool wasDisposed = _connectionState == AsrConnectionState.disposed;
    if (!wasDisposed) {
      _connectionState = AsrConnectionState.closing;
    }
    final Completer<void> completer = Completer<void>();
    _terminationCompleter = completer;

    try {
      // 1. If an active connection handshake is in progress, wait for it to complete
      // so any socket opened by that in-flight handshake can be closed before we proceed.
      if (_activeConnectionFuture != null) {
        try {
          await _activeConnectionFuture!.timeout(const Duration(seconds: 3));
        } catch (_) {}
        _activeConnectionFuture = null;
      }

      _preConnectionQueue.clear();
      _pendingTerminate = false;
      _isPaused = false;

      await _audioSubscription?.cancel();
      _audioSubscription = null;

      final WebSocket? socketToClose = _webSocket;
      _webSocket = null;

      if (socketToClose != null) {
        if (!force && !_hasTerminated) {
          _hasTerminated = true;
          _serverTerminationCompleter ??= Completer<void>();
          try {
            socketToClose.add(jsonEncode(<String, String>{'type': 'Terminate'}));
            debugPrint('[AssemblyAI Provider] Sent Terminate control frame. Awaiting server Termination...');
            await _serverTerminationCompleter!.future.timeout(
              const Duration(milliseconds: 2000),
              onTimeout: () {
                debugPrint('[AssemblyAI Provider] Server termination await timed out; closing socket directly.');
              },
            );
          } catch (e) {
            debugPrint('[AssemblyAI Provider] Error during Terminate handshake: $e');
          } finally {
            _serverTerminationCompleter = null;
          }
        }

        await _wsSubscription?.cancel();
        _wsSubscription = null;

        try {
          await socketToClose.close().timeout(const Duration(milliseconds: 1000));
        } catch (_) {}
      } else {
        await _wsSubscription?.cancel();
        _wsSubscription = null;
      }
    } finally {
      if (_connectionState != AsrConnectionState.disposed) {
        _connectionState = AsrConnectionState.idle;
      }
      completer.complete();
      _terminationCompleter = null;
    }
  }

  @override
  Future<void> dispose() async {
    if (_connectionState == AsrConnectionState.disposed) return;
    _connectionState = AsrConnectionState.disposed;
    _sessionGeneration++;

    await _terminateAndCleanup(force: true);

    await _transcriptionController?.close();
    _transcriptionController = null;
    _httpClient.close(force: true);
  }
}
