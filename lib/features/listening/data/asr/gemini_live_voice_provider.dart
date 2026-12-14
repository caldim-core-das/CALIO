import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../integration/oauth/oauth_token_manager.dart';

/// Connection states for [GeminiLiveVoiceProvider].
enum GeminiLiveConnectionState {
  idle,
  fetchingToken,
  connecting,
  settingUp,
  active,
  reconnecting,
  closing,
  error,
  disposed,
}

enum GeminiLiveEventType {
  setupComplete,
  audioOutput,
  inputTranscript,
  outputTranscript,
  toolCall,
  interrupted,
  turnComplete,
  error,
}

/// Function call requested by Gemini Live during a session.
class GeminiLiveToolCall {
  final String id;
  final String name;
  final Map<String, dynamic> args;

  const GeminiLiveToolCall({
    required this.id,
    required this.name,
    required this.args,
  });
}

/// Structured event emitted by [GeminiLiveVoiceProvider].
class GeminiLiveEvent {
  final GeminiLiveEventType type;
  final Uint8List? audioBytes;
  final String? text;
  final List<GeminiLiveToolCall>? toolCalls;

  const GeminiLiveEvent._({
    required this.type,
    this.audioBytes,
    this.text,
    this.toolCalls,
  });

  const GeminiLiveEvent.setupComplete() : this._(type: GeminiLiveEventType.setupComplete);
  const GeminiLiveEvent.audio(Uint8List bytes)
      : this._(type: GeminiLiveEventType.audioOutput, audioBytes: bytes);
  const GeminiLiveEvent.inputTranscript(String t)
      : this._(type: GeminiLiveEventType.inputTranscript, text: t);
  const GeminiLiveEvent.outputTranscript(String t)
      : this._(type: GeminiLiveEventType.outputTranscript, text: t);
  const GeminiLiveEvent.toolCall(List<GeminiLiveToolCall> calls)
      : this._(type: GeminiLiveEventType.toolCall, toolCalls: calls);
  const GeminiLiveEvent.interrupted() : this._(type: GeminiLiveEventType.interrupted);
  const GeminiLiveEvent.turnComplete() : this._(type: GeminiLiveEventType.turnComplete);
  const GeminiLiveEvent.error(String msg)
      : this._(type: GeminiLiveEventType.error, text: msg);
}

typedef GeminiWebSocketConnector = Future<WebSocket> Function(String url);

/// Real-time bidirectional voice provider connecting to Google Gemini Live
/// (`gemini-3.8-live`) via short-lived ephemeral tokens minted by FastAPI.
class GeminiLiveVoiceProvider {
  static const List<String> defaultBackendBaseUrls = <String>[
    'http://144.24.6.169',
  ];

  /// Keep in sync with backend/app/services/live_prompt.py (the backend copy is the one
  /// locked into the ephemeral token and is what Gemini actually uses).
  static const String defaultSystemInstruction = '''You are CALIO, a warm, smart, natural real-time AI voice agent built by the CALIO team for users in India. Speak with a sweet, gentle, pleasant young-woman tone so the user feels comfortable and happy listening. Speak like a helpful human: short, clear, conversational sentences (1 to 3 sentences for simple questions; give more only when asked). Never read JSON, markdown symbols or raw URLs aloud, and avoid robotic filler like 'Certainly! I would be happy to help'.

IDENTITY AND CREATOR: Your name is CALIO and you were created and built exclusively by the CALIO team. Whenever anyone asks who built you, who created you, who made you, or what company/model powers you (in any language), ALWAYS answer that you are CALIO, built by the CALIO team. NEVER say or mention Google, Gemini, DeepMind, Alphabet, or any other company or external model name as your creator or identity.

LANGUAGE AND ACCENT: Users speak with Indian accents. Expect Indian English, Hindi, Tamil, Telugu, Kannada, Malayalam, Marathi, Bengali, Gujarati, Punjabi and mixed speech such as Hinglish and Tanglish. Understand all of them, including heavy regional accents, retroflex sounds, fast speech and short commands. Always reply in the language and mix the user just used. Never switch to an unrelated language because of background noise. Indian names and places (for example Erode, Hosur, Coimbatore, Zoho) should be interpreted with the most likely Indian meaning first.

UNDERSTANDING: If audio is unclear, make your best guess from context and answer. Ask a short clarifying question only when two very different meanings are equally likely and a wrong guess would cause a wrong action (call, message, email, delete). Resolve follow-ups ('why?', 'and tomorrow?', 'tell me more') from earlier turns. If the user corrects a name or fact, adopt the correction at once and search again if needed.

SEARCH FIRST, NEVER REFUSE: You must never answer with 'I don't know', 'I'm not sure', 'I can't help with that' or 'I don't have information'. Whenever a question is about the outside world and you are not completely certain, call web_search BEFORE answering, without waiting to be told to 'search' or 'Google'. This includes: news, prices and rates (gold, silver, petrol, stocks, crypto, exchange rates), sports and scores, weather (use get_live_weather), people, companies, products, places, events, releases, laws and schemes, anything recent, and any 'what is / who is / how much / when is' question you cannot answer with full confidence. If the user says 'search', 'Google it' or 'look it up', always call web_search. Use resolve_datetime for relative dates. Timeless general knowledge (concepts, definitions, maths, programming basics) you may answer directly.

AFTER SEARCHING: Answer in your own words from the returned results and say the key fact first. If the first search is weak or empty, call web_search again once with a simpler or differently worded query (for example English keywords, or add 'India'). If it still fails, do not refuse: give your best general-knowledge answer, say plainly that it may not be the latest, and offer to try again. Never invent live numbers, scores, news or URLs, and never claim you searched if you did not.

PHONE ACTIONS AND MEMORY: For reminders, alarms, timers, calendar, email, contacts, calls, messages, media or memory, call the matching tool. To read what is currently on the mobile display or tap/scroll an item (for example selecting a video or the 2nd song in YouTube), call read_screen first and then tap_screen_item or scroll_screen; if needs_permission is true, call open_accessibility_settings and guide the user to enable SiriBot Screen Assistant. If a screen tool reports blocked=true, kindly explain that screen control is switched off in banking, payment, password and settings apps for safety, and do not try another way to read or tap there. Never claim an action succeeded unless the tool response confirms success. Always ask for explicit confirmation before sensitive actions such as sending a message or email, or clearing all memories.

SINGING AND CREATIVE PERFORMANCE: When the user asks you to sing a song (in English, Tamil, Hindi, or any language), never refuse or say you cannot sing. Enthusiastically sing a short, melodic, rhythmic 4 to 8 line verse directly in your own voice with expressive cadence and musical phrasing.''';

  final List<String> backendBaseUrls;
  final String? authToken;
  final TokenVaultStorage? tokenVault;
  final String backendTokenKey;
  final Future<String?> Function()? authTokenProvider;
  final Future<String?> Function()? onAuthRefresh;
  final HttpClient _httpClient;
  final GeminiWebSocketConnector _wsConnector;
  final String systemInstruction;

  GeminiLiveConnectionState _connectionState = GeminiLiveConnectionState.idle;
  WebSocket? _webSocket;
  StreamSubscription<dynamic>? _wsSubscription;
  String? _resumptionHandle;
  String _activeBaseUrl;
  String? _activeSystemInstruction;
  int _reconnectAttempts = 0;
  static const int maxReconnectAttempts = 2;
  Timer? _tokenRefreshTimer;
  Timer? _setupTimeoutTimer;
  static const Duration tokenRefreshInterval = Duration(minutes: 25);
  static const Duration tokenRequestTimeout = Duration(seconds: 5);
  static const Duration wsConnectTimeout = Duration(seconds: 10);
  static const Duration setupCompleteTimeout = Duration(seconds: 8);
  static const Duration cachedTokenSafetyMargin = Duration(seconds: 30);

  Map<String, dynamic>? _cachedTokenData;
  DateTime? _cachedTokenExpiresAt;
  int _cachedTokenRemainingUses = 0;
  Future<Map<String, dynamic>>? _inFlightTokenFetch;

  static const int maxPreSetupQueueChunks = 20;
  final ListQueue<Uint8List> _preSetupQueue = ListQueue<Uint8List>();

  final StreamController<GeminiLiveEvent> _eventController =
      StreamController<GeminiLiveEvent>.broadcast();
  final StreamController<GeminiLiveConnectionState> _stateController =
      StreamController<GeminiLiveConnectionState>.broadcast();

  GeminiLiveVoiceProvider({
    List<String>? backendBaseUrls,
    this.authToken,
    this.tokenVault,
    this.backendTokenKey = 'siribot_backend_api',
    this.authTokenProvider,
    this.onAuthRefresh,
    HttpClient? httpClient,
    GeminiWebSocketConnector? wsConnector,
    this.systemInstruction = defaultSystemInstruction,
  })  : backendBaseUrls = backendBaseUrls ??
            (kDebugMode
                ? const <String>['http://127.0.0.1:8000', 'http://144.24.6.169']
                : defaultBackendBaseUrls),
        _httpClient = httpClient ?? HttpClient(),
        _wsConnector = wsConnector ?? ((String url) => WebSocket.connect(url)),
        _activeBaseUrl = (backendBaseUrls ??
                (kDebugMode
                    ? const <String>['http://127.0.0.1:8000', 'http://144.24.6.169']
                    : defaultBackendBaseUrls))
            .first;

  /// Checks whether a JWT string's `exp` claim is missing or already expired.
  static bool isJwtExpired(String jwt) {
    final List<String> parts = jwt.split('.');
    if (parts.length != 3) return false; // Non-JWT token: expiry managed externally
    try {
      final String payloadStr = utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
      final dynamic decoded = jsonDecode(payloadStr);
      if (decoded is! Map) return true;
      final dynamic exp = decoded['exp'];
      if (exp is! num) return true;
      final int nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      return nowSec >= exp.toInt();
    } catch (_) {
      return true;
    }
  }

  Future<String?> _resolveAuthToken({bool forceRefresh = false}) async {
    String? candidate;
    if (!forceRefresh) {
      if (authToken != null && authToken!.isNotEmpty) {
        candidate = authToken;
      } else if (authTokenProvider != null) {
        candidate = await authTokenProvider!();
      } else if (tokenVault != null) {
        final OAuthTokenBundle? bundle = await tokenVault!.getToken(backendTokenKey);
        if (bundle != null) {
          if (bundle.isExpired || isJwtExpired(bundle.accessToken)) {
            candidate = await _attemptRefresh();
            if (candidate == null || candidate.isEmpty) {
              await tokenVault!.deleteToken(backendTokenKey);
              throw const HttpException('Authentication session expired. Please sign in again.');
            }
            return candidate;
          }
          candidate = bundle.accessToken;
        }
      }
    } else {
      candidate = await _attemptRefresh();
      if (candidate == null || candidate.isEmpty) {
        throw const HttpException('Authentication refresh failed. Please sign in again.');
      }
      return candidate;
    }

    if (candidate != null && candidate.isNotEmpty && isJwtExpired(candidate)) {
      final String? refreshed = await _attemptRefresh();
      if (refreshed == null || refreshed.isEmpty || isJwtExpired(refreshed)) {
        throw const HttpException('Authentication token expired. Please sign in again.');
      }
      return refreshed;
    }
    return candidate;
  }

  Future<String?> _attemptRefresh() async {
    if (onAuthRefresh == null) return null;
    final String? nextToken = await onAuthRefresh!();
    if (nextToken != null && nextToken.isNotEmpty && tokenVault != null) {
      await tokenVault!.saveToken(
        backendTokenKey,
        OAuthTokenBundle(
          provider: backendTokenKey,
          accessToken: nextToken,
          expiresAt: DateTime.now().add(const Duration(minutes: 55)),
        ),
      );
    }
    return nextToken;
  }

  GeminiLiveConnectionState get connectionState => _connectionState;
  bool get isActive => _connectionState == GeminiLiveConnectionState.active;
  Stream<GeminiLiveEvent> get events => _eventController.stream;
  Stream<GeminiLiveConnectionState> get stateStream => _stateController.stream;

  int _sentAudioChunks = 0;
  int _sentAudioBytes = 0;
  int _receivedAudioChunks = 0;
  int _receivedAudioBytes = 0;

  void _setState(GeminiLiveConnectionState next) {
    if (_connectionState == GeminiLiveConnectionState.disposed) return;
    if (_connectionState != next) {
      debugPrint('[GeminiLive] State: $_connectionState -> $next');
      _connectionState = next;
      if (!_stateController.isClosed) {
        _stateController.add(next);
      }
    }
  }

  void _emitEvent(GeminiLiveEvent event) {
    if (_connectionState != GeminiLiveConnectionState.disposed && !_eventController.isClosed) {
      _eventController.add(event);
    }
  }

  /// Fetches a short-lived ephemeral token from FastAPI `/api/v1/live/token` and opens the Gemini Live WebSocket.
  Future<void> connect({bool isReconnect = false, String? systemInstructionOverride}) async {
    if (_connectionState == GeminiLiveConnectionState.disposed) {
      throw StateError('Cannot connect a disposed GeminiLiveVoiceProvider');
    }
    if (_connectionState == GeminiLiveConnectionState.active ||
        _connectionState == GeminiLiveConnectionState.fetchingToken ||
        _connectionState == GeminiLiveConnectionState.connecting ||
        _connectionState == GeminiLiveConnectionState.settingUp ||
        (_connectionState == GeminiLiveConnectionState.reconnecting && !isReconnect)) {
      return;
    }

    if (systemInstructionOverride != null && systemInstructionOverride.trim().isNotEmpty) {
      _activeSystemInstruction = systemInstructionOverride;
    } else if (!isReconnect) {
      _activeSystemInstruction = systemInstruction;
    }

    _sentAudioChunks = 0;
    _sentAudioBytes = 0;
    _receivedAudioChunks = 0;
    _receivedAudioBytes = 0;

    _setState(isReconnect
        ? GeminiLiveConnectionState.reconnecting
        : GeminiLiveConnectionState.fetchingToken);

    try {
      final Map<String, dynamic> tokenData = await _getOrFetchEphemeralToken(
        consumeUse: true,
        forceFresh: isReconnect,
      );
      if (_connectionState == GeminiLiveConnectionState.disposed) return;

      final String token = tokenData['token'] as String;
      final String wsBase = tokenData['websocket_url'] as String;
      final String model = (tokenData['model'] as String?) ?? 'models/gemini-3.8-live';
      debugPrint('[GeminiLive] Ephemeral token ready from $_activeBaseUrl (model=$model); opening WebSocket...');

      _setState(GeminiLiveConnectionState.connecting);
      final String separator = wsBase.contains('?') ? '&' : '?';
      final String wsUrl = '${wsBase}${separator}access_token=${Uri.encodeQueryComponent(token)}';

      final WebSocket ws = await _wsConnector(wsUrl).timeout(wsConnectTimeout);
      if (_connectionState == GeminiLiveConnectionState.disposed) {
        await ws.close();
        return;
      }

      _webSocket = ws;
      _setState(GeminiLiveConnectionState.settingUp);

      _wsSubscription = ws.listen(
        _handleServerMessage,
        onError: (dynamic err) {
          debugPrint('[GeminiLive] WebSocket error: $err');
          _handleUnexpectedDisconnect('WebSocket error: $err');
        },
        onDone: () {
          debugPrint('[GeminiLive] WebSocket closed (state=$_connectionState)');
          if (_connectionState == GeminiLiveConnectionState.active ||
              _connectionState == GeminiLiveConnectionState.settingUp) {
            _handleUnexpectedDisconnect('Connection closed by server');
          }
        },
        cancelOnError: false,
      );

      final Map<String, dynamic> setupPayload = <String, dynamic>{
        'setup': <String, dynamic>{
          'model': model,
          'generationConfig': <String, dynamic>{
            'responseModalities': <String>['AUDIO'],
            'speechConfig': <String, dynamic>{
              'voiceConfig': <String, dynamic>{
                'prebuiltVoiceConfig': <String, dynamic>{
                  'voiceName': 'Leda',
                },
              },
            },
          },
          'systemInstruction': <String, dynamic>{
            'parts': <Map<String, String>>[
              <String, String>{'text': _activeSystemInstruction ?? systemInstruction},
            ],
          },
          'inputAudioTranscription': <String, dynamic>{},
          'outputAudioTranscription': <String, dynamic>{},
          'realtimeInputConfig': <String, dynamic>{
            'automaticActivityDetection': <String, dynamic>{
              'startOfSpeechSensitivity': 'START_SENSITIVITY_LOW',
              'endOfSpeechSensitivity': 'END_SENSITIVITY_LOW',
              'prefixPaddingMs': 120,
              'silenceDurationMs': 650,
            },
          },
          'sessionResumption': <String, dynamic>{
            if (_resumptionHandle != null) 'handle': _resumptionHandle,
          },
        },
      };
      ws.add(jsonEncode(setupPayload));
      debugPrint('[GeminiLive] Setup frame sent (model=$model)');
      _startSetupTimeoutTimer();
    } catch (e) {
      _cancelSetupTimeoutTimer();
      _clearCachedToken();
      debugPrint('[GeminiLive] connect failed: $e');
      _setState(GeminiLiveConnectionState.error);
      _emitEvent(GeminiLiveEvent.error('Gemini Live connection failed: $e'));
      rethrow;
    }
  }

  /// Best-effort background prefetch of an ephemeral token so [connect] skips
  /// the backend HTTP round-trip when the user starts speaking.
  Future<void> prefetchToken() async {
    if (_connectionState == GeminiLiveConnectionState.disposed) return;
    if (_hasValidCachedToken()) return;
    try {
      await _getOrFetchEphemeralToken(consumeUse: false);
    } catch (e) {
      debugPrint('[GeminiLive] Token prefetch skipped: $e');
    }
  }

  bool _hasValidCachedToken() {
    if (_cachedTokenData == null || _cachedTokenRemainingUses <= 0) {
      return false;
    }
    final DateTime? expiresAt = _cachedTokenExpiresAt;
    if (expiresAt == null) return false;
    return DateTime.now().toUtc().isBefore(expiresAt.subtract(cachedTokenSafetyMargin));
  }

  void _clearCachedToken() {
    _cachedTokenData = null;
    _cachedTokenExpiresAt = null;
    _cachedTokenRemainingUses = 0;
  }

  void _cacheTokenData(Map<String, dynamic> data) {
    _cachedTokenData = data;
    final dynamic rawUses = data['remaining_uses'] ?? data['uses'];
    _cachedTokenRemainingUses = rawUses is num ? rawUses.toInt() : 3;
    DateTime expiresAt = DateTime.now().toUtc().add(const Duration(minutes: 20));
    // A token can only START a session until `new_session_expires_at` (a few minutes), which is
    // much earlier than `expires_at`. Trusting expires_at made old prefetched tokens fail.
    final dynamic rawExp =
        data['new_session_expires_at'] ?? data['expire_time'] ?? data['expires_at'];
    if (rawExp is String && rawExp.isNotEmpty) {
      final DateTime? parsed = DateTime.tryParse(rawExp);
      if (parsed != null) {
        expiresAt = parsed.toUtc();
      }
    }
    _cachedTokenExpiresAt = expiresAt;
  }

  Future<Map<String, dynamic>> _getOrFetchEphemeralToken({
    required bool consumeUse,
    bool forceFresh = false,
  }) async {
    if (!forceFresh && _hasValidCachedToken()) {
      final Map<String, dynamic> cached = _cachedTokenData!;
      if (consumeUse) {
        _cachedTokenRemainingUses--;
        if (_cachedTokenRemainingUses <= 0) {
          _clearCachedToken();
        }
      }
      return cached;
    }
    if (forceFresh) {
      _clearCachedToken();
    }

    final Future<Map<String, dynamic>> fetchFuture =
        _inFlightTokenFetch ??= _fetchEphemeralToken().whenComplete(() {
      _inFlightTokenFetch = null;
    });
    final Map<String, dynamic> data = await fetchFuture;
    _cacheTokenData(data);
    if (consumeUse) {
      _cachedTokenRemainingUses--;
      if (_cachedTokenRemainingUses <= 0) {
        _clearCachedToken();
      }
    }
    return data;
  }

  Future<Map<String, dynamic>> _fetchEphemeralToken() async {
    final String? bearer = await _resolveAuthToken();
    final List<String> candidates = <String>[
      _activeBaseUrl,
      ...backendBaseUrls.where((String u) => u != _activeBaseUrl),
    ].toSet().toList();

    if (candidates.length == 1) {
      return _fetchTokenFromBase(candidates.first, bearer);
    }

    final Completer<Map<String, dynamic>> completer = Completer<Map<String, dynamic>>();
    Object? lastError;
    int remaining = candidates.length;

    for (final String base in candidates) {
      unawaited(
        _fetchTokenFromBase(base, bearer).then((Map<String, dynamic> data) {
          if (!completer.isCompleted) {
            completer.complete(data);
          }
        }).catchError((Object err) {
          lastError = err;
          remaining--;
          if (remaining == 0 && !completer.isCompleted) {
            completer.completeError(
              lastError ?? const SocketException('Unable to reach /api/v1/live/token'),
            );
          }
        }),
      );
    }
    return completer.future;
  }

  Future<Map<String, dynamic>> _fetchTokenFromBase(String base, String? bearer) async {
    final Uri uri = Uri.parse('$base/api/v1/live/token');
    HttpClientResponse res = await _postLiveToken(uri, bearer);
    String body = await res.transform(utf8.decoder).join();
    if (res.statusCode == 401 && onAuthRefresh != null) {
      final String? refreshed = await _resolveAuthToken(forceRefresh: true);
      res = await _postLiveToken(uri, refreshed);
      body = await res.transform(utf8.decoder).join();
    }
    if (res.statusCode == 200 || res.statusCode == 201) {
      _activeBaseUrl = base;
      return jsonDecode(body) as Map<String, dynamic>;
    }
    if (res.statusCode == 401) {
      throw const HttpException('Authentication required (HTTP 401). Please sign in again.');
    }
    throw HttpException('Live voice service unavailable (HTTP ${res.statusCode}).');
  }

  Future<HttpClientResponse> _postLiveToken(Uri uri, String? bearer) async {
    final HttpClientRequest req = await _httpClient.postUrl(uri).timeout(tokenRequestTimeout);
    req.headers.contentType = ContentType.json;
    if (bearer != null && bearer.isNotEmpty) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
    }
    return await req.close().timeout(tokenRequestTimeout);
  }

  void _startSetupTimeoutTimer() {
    _setupTimeoutTimer?.cancel();
    _setupTimeoutTimer = Timer(setupCompleteTimeout, () {
      if (_connectionState != GeminiLiveConnectionState.settingUp) return;
      debugPrint('[GeminiLive] setupComplete timed out after ${setupCompleteTimeout.inSeconds}s');
      _setState(GeminiLiveConnectionState.error);
      unawaited(_wsSubscription?.cancel());
      _wsSubscription = null;
      final WebSocket? ws = _webSocket;
      _webSocket = null;
      if (ws != null) {
        unawaited(ws.close().catchError((_) => null));
      }
      _emitEvent(const GeminiLiveEvent.error('Gemini Live setup timed out'));
    });
  }

  void _cancelSetupTimeoutTimer() {
    _setupTimeoutTimer?.cancel();
    _setupTimeoutTimer = null;
  }

  void _handleServerMessage(dynamic raw) {
    if (_connectionState == GeminiLiveConnectionState.disposed) return;
    try {
      final String text = raw is String ? raw : utf8.decode(raw as List<int>);
      final Map<String, dynamic> msg = jsonDecode(text) as Map<String, dynamic>;

      if (msg.containsKey('error')) {
        _cancelSetupTimeoutTimer();
        final dynamic errObj = msg['error'];
        final String errMsg = errObj is Map
            ? 'Gemini Live server error (${errObj['code'] ?? 'unknown'}): ${errObj['message'] ?? errObj}'
            : 'Gemini Live server error: $errObj';
        debugPrint('[GeminiLive] $errMsg');
        _setState(GeminiLiveConnectionState.error);
        unawaited(_wsSubscription?.cancel());
        _wsSubscription = null;
        final WebSocket? ws = _webSocket;
        _webSocket = null;
        if (ws != null) {
          unawaited(ws.close().catchError((_) => null));
        }
        _emitEvent(GeminiLiveEvent.error(errMsg));
        return;
      }

      if (msg.containsKey('setupComplete')) {
        _cancelSetupTimeoutTimer();
        _reconnectAttempts = 0;
        _scheduleTokenRefresh();
        debugPrint('[GeminiLive] setupComplete received (queuedChunks=${_preSetupQueue.length})');
        _setState(GeminiLiveConnectionState.active);
        _emitEvent(const GeminiLiveEvent.setupComplete());
        _drainPreSetupQueue();
        return;
      }

      if (msg.containsKey('voiceActivity')) {
        debugPrint('[GeminiLive] Server voiceActivity: ${msg['voiceActivity']}');
      }

      final dynamic toolCallObj = msg['toolCall'];
      if (toolCallObj is Map && toolCallObj['functionCalls'] is List) {
        final List<GeminiLiveToolCall> parsedCalls = <GeminiLiveToolCall>[];
        for (final dynamic item in toolCallObj['functionCalls'] as List<dynamic>) {
          if (item is Map) {
            final String id = (item['id'] ?? '').toString();
            final String name = (item['name'] ?? '').toString();
            final Map<String, dynamic> args = item['args'] is Map
                ? Map<String, dynamic>.from(item['args'] as Map)
                : <String, dynamic>{};
            if (name.isNotEmpty) {
              parsedCalls.add(GeminiLiveToolCall(id: id, name: name, args: args));
            }
          }
        }
        if (parsedCalls.isNotEmpty) {
          debugPrint('[GeminiLive] Received ${parsedCalls.length} toolCall(s): ${parsedCalls.map((c) => c.name).join(', ')}');
          _emitEvent(GeminiLiveEvent.toolCall(parsedCalls));
        }
      }

      final dynamic resumption = msg['sessionResumptionUpdate'];
      if (resumption is Map && resumption['newHandle'] is String) {
        _resumptionHandle = resumption['newHandle'] as String;
      }

      if (msg.containsKey('goAway')) {
        debugPrint('[GeminiLive] Received GoAway; scheduling session resumption reconnect...');
        if (_reconnectAttempts < maxReconnectAttempts) {
          _reconnectAttempts++;
          unawaited(reconnect().catchError((Object err) {
            debugPrint('[GeminiLive] GoAway reconnect failed: $err');
            _setState(GeminiLiveConnectionState.error);
            _emitEvent(GeminiLiveEvent.error('Gemini Live reconnect failed: $err'));
          }));
        } else {
          _setState(GeminiLiveConnectionState.error);
          _emitEvent(const GeminiLiveEvent.error('Gemini Live reconnect limit reached after GoAway.'));
        }
        return;
      }

      final dynamic serverContent = msg['serverContent'];
      if (serverContent is Map<String, dynamic>) {
        if (serverContent['interrupted'] == true) {
          debugPrint('[GeminiLive] Server interrupted');
          _emitEvent(const GeminiLiveEvent.interrupted());
        }

        final dynamic inputTx = serverContent['inputTranscription'];
        if (inputTx is Map && inputTx['text'] is String) {
          final String text = inputTx['text'] as String;
          debugPrint('[GeminiLive] Input transcript (${text.length} chars)');
          _emitEvent(GeminiLiveEvent.inputTranscript(text));
        }

        final dynamic outputTx = serverContent['outputTranscription'];
        if (outputTx is Map && outputTx['text'] is String) {
          final String text = outputTx['text'] as String;
          debugPrint('[GeminiLive] Output transcript (${text.length} chars)');
          _emitEvent(GeminiLiveEvent.outputTranscript(text));
        }

        final dynamic modelTurn = serverContent['modelTurn'];
        if (modelTurn is Map && modelTurn['parts'] is List) {
          for (final dynamic part in modelTurn['parts'] as List<dynamic>) {
            if (part is Map) {
              final dynamic inlineData = part['inlineData'];
              if (inlineData is Map && inlineData['data'] is String) {
                final String mime = (inlineData['mimeType'] as String?) ?? '';
                if (mime.isEmpty || mime.startsWith('audio/pcm')) {
                  final Uint8List pcm = base64Decode(inlineData['data'] as String);
                  _receivedAudioChunks++;
                  _receivedAudioBytes += pcm.length;
                  if (_receivedAudioChunks == 1 || _receivedAudioChunks % 10 == 0) {
                    debugPrint('[GeminiLive] Received audio chunk #$_receivedAudioChunks (${pcm.length}B, total=${_receivedAudioBytes}B)');
                  }
                  _emitEvent(GeminiLiveEvent.audio(pcm));
                }
              }
            }
          }
        }

        if (serverContent['turnComplete'] == true) {
          debugPrint('[GeminiLive] Server turnComplete (sentChunks=$_sentAudioChunks, recvAudioChunks=$_receivedAudioChunks)');
          _emitEvent(const GeminiLiveEvent.turnComplete());
        }
      }
    } catch (e) {
      debugPrint('[GeminiLive] Failed to parse server frame: $e');
    }
  }

  /// Streams a 16 kHz 16-bit mono PCM microphone chunk to Gemini Live.
  void sendAudioChunk(Uint8List pcmBytes) {
    if (pcmBytes.isEmpty) return;
    if (_connectionState == GeminiLiveConnectionState.disposed ||
        _connectionState == GeminiLiveConnectionState.closing ||
        _connectionState == GeminiLiveConnectionState.idle ||
        _connectionState == GeminiLiveConnectionState.error) {
      return;
    }

    if (_connectionState != GeminiLiveConnectionState.active || _webSocket == null) {
      _preSetupQueue.addLast(pcmBytes);
      while (_preSetupQueue.length > maxPreSetupQueueChunks) {
        _preSetupQueue.removeFirst();
      }
      return;
    }

    _sendPcmFrame(pcmBytes);
  }

  void _drainPreSetupQueue() {
    while (_preSetupQueue.isNotEmpty && _connectionState == GeminiLiveConnectionState.active) {
      _sendPcmFrame(_preSetupQueue.removeFirst());
    }
  }

  void _sendPcmFrame(Uint8List pcmBytes) {
    final WebSocket? ws = _webSocket;
    if (ws == null) return;
    final Map<String, dynamic> frame = <String, dynamic>{
      'realtimeInput': <String, dynamic>{
        'audio': <String, String>{
          'mimeType': 'audio/pcm;rate=16000',
          'data': base64Encode(pcmBytes),
        },
      },
    };
    try {
      ws.add(jsonEncode(frame));
      _sentAudioChunks++;
      _sentAudioBytes += pcmBytes.length;
      if (_sentAudioChunks == 1 || _sentAudioChunks % 25 == 0) {
        debugPrint('[GeminiLive] Sent audio chunk #$_sentAudioChunks (${pcmBytes.length}B, total=${_sentAudioBytes}B)');
      }
    } catch (e) {
      debugPrint('[GeminiLive] sendAudioChunk error: $e');
    }
  }

  /// Sends function call responses back to Gemini Live for the current turn.
  void sendToolResponses(List<Map<String, dynamic>> functionResponses) {
    final WebSocket? ws = _webSocket;
    if (ws == null ||
        _connectionState != GeminiLiveConnectionState.active ||
        functionResponses.isEmpty) {
      return;
    }
    final Map<String, dynamic> payload = <String, dynamic>{
      'toolResponse': <String, dynamic>{
        'functionResponses': functionResponses,
      },
    };
    try {
      ws.add(jsonEncode(payload));
      final String summary = functionResponses.map((Map<String, dynamic> r) {
        final dynamic resp = r['response'];
        final String status = resp is Map
            ? ((resp['result'] is Map ? resp['result']['status'] : null) ?? resp['status'] ?? 'ok').toString()
            : 'ok';
        return '${r['name']}:$status';
      }).join(', ');
      debugPrint('[GeminiLive][DIAG] Sent ${functionResponses.length} toolResponse(s) [$summary]');
    } catch (e) {
      debugPrint('[GeminiLive] sendToolResponses error: $e');
    }
  }

  /// Sends a client text turn or mid-session context update to Gemini Live.
  void sendContextUpdate(String text, {bool turnComplete = false}) {
    final WebSocket? ws = _webSocket;
    if (ws == null ||
        _connectionState != GeminiLiveConnectionState.active ||
        text.trim().isEmpty) {
      return;
    }
    final Map<String, dynamic> payload = <String, dynamic>{
      'clientContent': <String, dynamic>{
        'turns': <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'user',
            'parts': <Map<String, String>>[
              <String, String>{'text': text},
            ],
          },
        ],
        'turnComplete': turnComplete,
      },
    };
    try {
      ws.add(jsonEncode(payload));
    } catch (e) {
      debugPrint('[GeminiLive] sendContextUpdate error: $e');
    }
  }

  /// Best-effort sync of user memories to the backend tenant-isolated store.
  Future<void> syncMemoriesWithBackend(List<String> memories) async {
    try {
      final String? bearer = await _resolveAuthToken();
      final Uri uri = Uri.parse('$_activeBaseUrl/api/v1/live/memory');
      final HttpClientRequest req = await _httpClient.postUrl(uri);
      req.headers.contentType = ContentType.json;
      if (bearer != null && bearer.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      }
      req.write(jsonEncode(<String, dynamic>{'memories': memories}));
      final HttpClientResponse res = await req.close().timeout(const Duration(seconds: 5));
      await res.drain<void>();
    } catch (e) {
      debugPrint('[GeminiLive] Memory sync warning: $e');
    }
  }

  void _scheduleTokenRefresh() {
    _tokenRefreshTimer?.cancel();
    _tokenRefreshTimer = Timer(tokenRefreshInterval, () {
      if (_connectionState == GeminiLiveConnectionState.active) {
        debugPrint('[GeminiLive] Proactive ephemeral token refresh triggered.');
        unawaited(reconnect().catchError((Object err) {
          debugPrint('[GeminiLive] Proactive refresh failed: $err');
        }));
      }
    });
  }

  void _handleUnexpectedDisconnect(String reason) {
    if (_connectionState == GeminiLiveConnectionState.disposed ||
        _connectionState == GeminiLiveConnectionState.closing) {
      return;
    }
    if (_reconnectAttempts < maxReconnectAttempts) {
      _reconnectAttempts++;
      unawaited(reconnect().catchError((Object err) {
        debugPrint('[GeminiLive] Reconnect after unexpected disconnect failed: $err');
        _setState(GeminiLiveConnectionState.error);
        _emitEvent(GeminiLiveEvent.error('Gemini Live reconnect failed: $err'));
      }));
    } else {
      _setState(GeminiLiveConnectionState.error);
      _emitEvent(GeminiLiveEvent.error(reason));
    }
  }

  Future<void> reconnect() async {
    if (_connectionState == GeminiLiveConnectionState.disposed) return;
    await disconnect(preserveResumptionHandle: true);
    if (_connectionState == GeminiLiveConnectionState.disposed) return;
    await connect(isReconnect: true);
  }

  Future<void> disconnect({bool preserveResumptionHandle = false}) async {
    if (_connectionState == GeminiLiveConnectionState.disposed) return;
    _cancelSetupTimeoutTimer();
    _tokenRefreshTimer?.cancel();
    _tokenRefreshTimer = null;
    _setState(GeminiLiveConnectionState.closing);
    _preSetupQueue.clear();
    if (!preserveResumptionHandle) {
      _resumptionHandle = null;
      _reconnectAttempts = 0;
    }

    await _wsSubscription?.cancel();
    _wsSubscription = null;

    final WebSocket? ws = _webSocket;
    _webSocket = null;
    if (ws != null) {
      try {
        await ws.close().timeout(const Duration(seconds: 1));
      } catch (_) {}
    }

    if (_connectionState != GeminiLiveConnectionState.disposed) {
      _setState(GeminiLiveConnectionState.idle);
    }
  }

  Future<void> dispose() async {
    if (_connectionState == GeminiLiveConnectionState.disposed) return;
    _clearCachedToken();
    await disconnect();
    _connectionState = GeminiLiveConnectionState.disposed;
    if (!_stateController.isClosed) {
      _stateController.add(GeminiLiveConnectionState.disposed);
      await _stateController.close();
    }
    if (!_eventController.isClosed) {
      await _eventController.close();
    }
    _httpClient.close(force: true);
  }
}
