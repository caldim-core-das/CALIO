import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/conversation_service.dart';
import 'package:online_siribot/core/services/floating_overlay_service.dart';
import 'package:online_siribot/core/services/live_audio_player_service.dart';
import 'package:online_siribot/features/integration/oauth/oauth_token_manager.dart';
import 'package:online_siribot/features/listening/data/asr/asr_provider.dart';
import 'package:online_siribot/features/listening/data/asr/gemini_live_voice_provider.dart';
import 'package:online_siribot/features/listening/data/models/audio_chunk.dart';
import 'package:online_siribot/features/listening/data/models/audio_config.dart';
import 'package:online_siribot/features/listening/data/models/speech_provider_type.dart';
import 'package:online_siribot/features/listening/data/models/transcription_result.dart';
import 'package:online_siribot/features/listening/data/services/audio_capture_service.dart';
import 'package:online_siribot/features/listening/data/services/audio_stream_processor.dart';
import 'package:online_siribot/features/listening/data/services/permission_service.dart';
import 'package:online_siribot/features/listening/data/services/wake_word_service.dart';
import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/listening/domain/state/listening_state.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/performance_coordinator.dart';
import 'package:online_siribot/features/performance/domain/services/search_intent_classifier.dart';
import 'package:online_siribot/features/productivity/data/services/persistent_productivity_storage.dart';
import 'package:online_siribot/features/productivity/domain/services/persistent_memory_service.dart';
import 'package:online_siribot/features/wake_word/domain/models/wake_phrase_config.dart';

class _FakeLiveAudioPlayer implements LiveAudioPlayerService {
  int startCalls = 0;
  int stopAndFlushCalls = 0;
  final List<Uint8List> writtenChunks = <Uint8List>[];
  bool disposed = false;

  @override
  Future<bool> start() async {
    startCalls++;
    return true;
  }

  @override
  Future<void> writePcm(Uint8List pcmBytes) async {
    writtenChunks.add(pcmBytes);
  }

  @override
  Future<void> stopAndFlush() async {
    stopAndFlushCalls++;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _FakeAudioCapture implements AudioCaptureService {
  final StreamController<AudioCaptureStatus> _status =
      StreamController<AudioCaptureStatus>.broadcast();
  final StreamController<Uint8List> _audio =
      StreamController<Uint8List>.broadcast();
  AudioCaptureStatus _current = AudioCaptureStatus.idle;

  @override
  AudioCaptureStatus get status => _current;

  @override
  Stream<AudioCaptureStatus> get statusStream => _status.stream;

  @override
  Stream<Uint8List> get audioStream => _audio.stream;

  void emitPcm(Uint8List bytes) {
    if (!_audio.isClosed) _audio.add(bytes);
  }

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> start({AudioConfig config = const AudioConfig()}) async {
    _current = AudioCaptureStatus.recording;
    _status.add(_current);
  }

  @override
  Future<void> stop({bool force = false}) async {
    _current = AudioCaptureStatus.idle;
    _status.add(_current);
  }

  @override
  Future<void> cancel({bool force = false}) async {
    _current = AudioCaptureStatus.idle;
    _status.add(_current);
  }

  @override
  Future<void> dispose() async {
    _current = AudioCaptureStatus.disposed;
    await _status.close();
    await _audio.close();
  }
}

class _DeniedPermissions implements PermissionService {
  @override
  Future<AppPermissionStatus> checkMicrophonePermission() async =>
      AppPermissionStatus.denied;

  @override
  Future<AppPermissionStatus> requestMicrophonePermission() async =>
      AppPermissionStatus.denied;
}

class _ConfigurableToolPermissions implements AndroidToolPermissionService {
  final Map<String, AppPermissionStatus> statuses;
  final Map<String, AppPermissionStatus> requestOutcomes;
  final List<String> requestedPermissions = <String>[];

  _ConfigurableToolPermissions({
    required this.statuses,
    Map<String, AppPermissionStatus>? requestOutcomes,
  }) : requestOutcomes = requestOutcomes ?? <String, AppPermissionStatus>{};

  @override
  Future<AppPermissionStatus> checkMicrophonePermission() async =>
      statuses['RECORD_AUDIO'] ?? AppPermissionStatus.granted;

  @override
  Future<AppPermissionStatus> requestMicrophonePermission() async {
    requestedPermissions.add('RECORD_AUDIO');
    return requestOutcomes['RECORD_AUDIO'] ?? statuses['RECORD_AUDIO'] ?? AppPermissionStatus.granted;
  }

  @override
  Future<AppPermissionStatus> checkAndroidPermission(String permission) async =>
      statuses[permission] ?? AppPermissionStatus.denied;

  @override
  Future<AppPermissionStatus> requestAndroidPermission(String permission) async {
    requestedPermissions.add(permission);
    final AppPermissionStatus next =
        requestOutcomes[permission] ?? statuses[permission] ?? AppPermissionStatus.denied;
    statuses[permission] = next;
    return next;
  }
}

class _RecordingPlatformActions extends MethodChannelPlatformActionService {
  final List<String> calls = <String>[];
  Map<String, dynamic>? lastArgs;

  @override
  Future<Map<String, dynamic>> searchContacts({required String name}) async {
    calls.add('searchContacts:$name');
    return <String, dynamic>{
      'success': true,
      'contacts': <Map<String, String>>[
        <String, String>{'name': name, 'phoneNumber': '9999999999'},
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> sendMessage({
    required String targetName,
    required String message,
    String? app,
  }) async {
    calls.add('sendMessage:$targetName:$app');
    lastArgs = <String, dynamic>{'targetName': targetName, 'message': message, 'app': app};
    return <String, dynamic>{'success': true, 'requiresUserAction': true, 'message': 'Prepared message to $targetName'};
  }

  @override
  Future<Map<String, dynamic>> sendMessageWithRecipient({
    required String targetName,
    required String message,
    String? app,
    String? phoneNumber,
  }) async {
    calls.add('sendMessage:$targetName:$app');
    lastArgs = <String, dynamic>{
      'targetName': targetName,
      'phoneNumber': phoneNumber,
      'message': message,
      'app': app,
    };
    return <String, dynamic>{
      'success': true,
      'requiresUserAction': true,
      'message': 'Prepared message to $targetName',
    };
  }

  @override
  Future<Map<String, dynamic>> setAlarm({
    required int hour,
    required int minutes,
    String? label,
    bool skipUi = false,
  }) async {
    calls.add('setAlarm:$hour:$minutes:$label');
    return <String, dynamic>{'success': true, 'hour': hour, 'minutes': minutes, 'label': label};
  }

  @override
  Future<Map<String, dynamic>> cancelAlarm({
    int? hour,
    int? minutes,
    String? label,
  }) async {
    calls.add('cancelAlarm:$hour:$minutes:$label');
    return <String, dynamic>{'success': true, 'message': 'Opened alarm dismissal'};
  }

  @override
  Future<Map<String, dynamic>> openApp({
    required String appName,
    String? packageName,
  }) async {
    calls.add('openApp:$appName');
    return <String, dynamic>{'success': true, 'message': 'Opened $appName'};
  }

  @override
  Future<Map<String, dynamic>> setTimer({required int seconds, String? message, bool skipUi = true}) async {
    calls.add('setTimer:$seconds');
    return <String, dynamic>{'success': true, 'seconds': seconds};
  }

  @override
  Future<Map<String, dynamic>> manageCalendar({
    required String action,
    String? title,
    int? startTimeEpochMs,
    int? endTimeEpochMs,
  }) async {
    calls.add('manageCalendar:$action:$startTimeEpochMs');
    return <String, dynamic>{'success': true, 'action': action};
  }

  @override
  Future<Map<String, dynamic>> toggleFlashlight({bool? state}) async {
    calls.add('toggleFlashlight:$state');
    return <String, dynamic>{'success': true, 'state': state};
  }
}
class _GrantedPermissions implements PermissionService {
  @override
  Future<AppPermissionStatus> checkMicrophonePermission() async =>
      AppPermissionStatus.granted;

  @override
  Future<AppPermissionStatus> requestMicrophonePermission() async =>
      AppPermissionStatus.granted;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Stage 1 Gemini Live Voice PoC', () {
    late HttpServer mockBackend;
    late HttpServer mockGeminiWsServer;
    final List<String> wsReceivedMessages = <String>[];
    final List<WebSocket> serverSockets = <WebSocket>[];

    setUp(() async {
      HttpOverrides.global = null;
      wsReceivedMessages.clear();
      serverSockets.clear();

      mockGeminiWsServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      mockGeminiWsServer.listen((HttpRequest req) async {
        if (WebSocketTransformer.isUpgradeRequest(req)) {
          final WebSocket ws = await WebSocketTransformer.upgrade(req);
          serverSockets.add(ws);
          ws.listen((dynamic data) {
            wsReceivedMessages.add(data as String);
            final Map<String, dynamic> decoded =
                jsonDecode(data) as Map<String, dynamic>;
            if (decoded.containsKey('setup')) {
              ws.add(jsonEncode(<String, dynamic>{'setupComplete': <String, dynamic>{}}));
            }
          });
        }
      });

      mockBackend = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      mockBackend.listen((HttpRequest req) async {
        if (req.uri.path == '/api/v1/live/token') {
          req.response.statusCode = 201;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'token': 'auth_tokens/test_ephemeral_xyz',
            'expires_at': '2026-12-03T17:00:00Z',
            'websocket_url': 'ws://127.0.0.1:${mockGeminiWsServer.port}/ws',
            'model': 'models/gemini-3.8-live',
            'input_sample_rate': 16000,
            'output_sample_rate': 24000,
          }));
          await req.response.close();
        } else {
          req.response.statusCode = 404;
          await req.response.close();
        }
      });
    });

    tearDown(() async {
      for (final WebSocket ws in serverSockets) {
        await ws.close();
      }
      await mockGeminiWsServer.close(force: true);
      await mockBackend.close(force: true);
    });

    test('connects using ephemeral token, sends gemini-3.8-live setup, and streams 16kHz PCM', () async {
      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );

      final List<GeminiLiveEvent> events = <GeminiLiveEvent>[];
      final StreamSubscription<GeminiLiveEvent> sub = provider.events.listen(events.add);

      await provider.connect();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(provider.isActive, isTrue);
      expect(events.any((e) => e.type == GeminiLiveEventType.setupComplete), isTrue);

      final Map<String, dynamic> setupMsg =
          jsonDecode(wsReceivedMessages.first) as Map<String, dynamic>;
      expect(setupMsg['setup']['model'], 'models/gemini-3.8-live');
      expect(setupMsg['setup']['generationConfig']['responseModalities'], <String>['AUDIO']);

      // Stream 16kHz PCM chunk
      provider.sendAudioChunk(Uint8List.fromList(List<int>.filled(3200, 1)));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final Map<String, dynamic> audioMsg =
          jsonDecode(wsReceivedMessages.last) as Map<String, dynamic>;
      expect(
        audioMsg['realtimeInput']['audio']['mimeType'],
        'audio/pcm;rate=16000',
      );

      // Simulate 24kHz audio output + interruption
      final Uint8List outPcm = Uint8List.fromList(<int>[1, 2, 3, 4]);
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'modelTurn': <String, dynamic>{
            'parts': <Map<String, dynamic>>[
              <String, dynamic>{
                'inlineData': <String, dynamic>{
                  'mimeType': 'audio/pcm;rate=24000',
                  'data': base64Encode(outPcm),
                },
              },
            ],
          },
        },
      }));
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{'interrupted': true},
      }));
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(events.any((e) => e.type == GeminiLiveEventType.audioOutput), isTrue);
      expect(events.any((e) => e.type == GeminiLiveEventType.interrupted), isTrue);

      await sub.cancel();
      await provider.dispose();
    });

    test('handles GoAway reconnection with sessionResumption handle', () async {
      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );

      await provider.connect();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(serverSockets.length, 1);

      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'sessionResumptionUpdate': <String, dynamic>{'newHandle': 'resume_abc_999'},
      }));
      serverSockets.first.add(jsonEncode(<String, dynamic>{'goAway': <String, dynamic>{}}));
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(serverSockets.length, 2);
      final Map<String, dynamic> secondSetup =
          jsonDecode(wsReceivedMessages.last) as Map<String, dynamic>;
      expect(secondSetup['setup']['sessionResumption']['handle'], 'resume_abc_999');

      await provider.dispose();
    });

    test('ListeningController routes audio to Gemini Live and flushes AudioTrack on interruption', () async {
      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );
      final _FakeLiveAudioPlayer player = _FakeLiveAudioPlayer();
      final _FakeAudioCapture capture = _FakeAudioCapture();

      final ListeningController controller = ListeningController(
        audioCaptureService: capture,
        audioProcessor: AudioStreamProcessor(),
        permissionService: _GrantedPermissions(),
        geminiLiveProvider: provider,
        liveAudioPlayer: player,
        useGeminiLive: true,
      );

      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(controller.state.status, ListeningStatus.listening);
      expect(player.startCalls, 1);

      // Emit 16kHz mic PCM -> forwarded to Gemini Live
      capture.emitPcm(Uint8List.fromList(List<int>.filled(3200, 7)));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(wsReceivedMessages.length, greaterThanOrEqualTo(2));

      // Gemini emits 24kHz audio -> played via AudioTrack
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'modelTurn': <String, dynamic>{
            'parts': <Map<String, dynamic>>[
              <String, dynamic>{
                'inlineData': <String, dynamic>{
                  'mimeType': 'audio/pcm;rate=24000',
                  'data': base64Encode(<int>[10, 20, 30, 40]),
                },
              },
            ],
          },
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(player.writtenChunks.length, 1);
      expect(controller.state.status, ListeningStatus.speaking);

      // Gemini signals user interruption -> AudioTrack flushed immediately
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{'interrupted': true},
      }));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(player.stopAndFlushCalls, greaterThanOrEqualTo(1));
      expect(controller.state.status, ListeningStatus.listening);

      await controller.stopListening();
      controller.dispose();
    });

    test('executes toolCall with confirmation gate, preserves Search sources, and injects memory', () async {
      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );
      final _FakeLiveAudioPlayer player = _FakeLiveAudioPlayer();
      final _FakeAudioCapture capture = _FakeAudioCapture();
      final InMemoryProductivityStorage memStorage = InMemoryProductivityStorage();
      final PersistentMemoryService memoryService = PersistentMemoryService(storage: memStorage, userId: 'u_test');
      await memoryService.addMemory('Prefers short Tamil replies');

      final CapabilityRegistry registry = CapabilityRegistry(
        persistentMemoryService: memoryService,
        webSearchHandler: (String q, String? t) async => <String, dynamic>{
          'status': 'success',
          'answer': 'Sundar Pichai is CEO of Google.',
          'sources': <Map<String, String>>[
            <String, String>{'title': 'Google', 'url': 'https://about.google'},
          ],
        },
      );
      final PerformanceCoordinator coordinator = PerformanceCoordinator(
        capabilityRegistry: registry,
        persistentMemoryService: memoryService,
      );

      final ListeningController controller = ListeningController(
        audioCaptureService: capture,
        audioProcessor: AudioStreamProcessor(),
        permissionService: _GrantedPermissions(),
        geminiLiveProvider: provider,
        liveAudioPlayer: player,
        performanceCoordinator: coordinator,
        useGeminiLive: true,
      );

      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 60));

      final Map<String, dynamic> setupMsg =
          jsonDecode(wsReceivedMessages.first) as Map<String, dynamic>;
      final String sysText = setupMsg['setup']['systemInstruction']['parts'][0]['text'] as String;
      expect(sysText, contains('Prefers short Tamil replies'));

      // 1. Confirmation-gated tool without confirmation=true
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'call_1', 'name': 'clear_user_memories', 'args': <String, dynamic>{}},
          ],
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final Map<String, dynamic> resp1 = jsonDecode(wsReceivedMessages.last) as Map<String, dynamic>;
      expect(resp1['toolResponse']['functionResponses'][0]['response']['status'], 'confirmation_required');

      // 2. Web search tool preserving verified sources
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'call_2', 'name': 'web_search', 'args': <String, dynamic>{'query': 'Google CEO'}},
          ],
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final Map<String, dynamic> resp2 = jsonDecode(wsReceivedMessages.last) as Map<String, dynamic>;
      expect(resp2['toolResponse']['functionResponses'][0]['response']['result']['status'], 'success');
      expect(controller.state.latestActionResult?.message, contains('https://about.google'));

      await controller.stopListening();
      controller.dispose();
    });

    test('validates tool schemas (send_message, manage_timer, manage_calendar, resolve_datetime, control_device_setting) and manage_user_memory confirmation', () async {
      final _RecordingPlatformActions platform = _RecordingPlatformActions();
      final PersistentMemoryService mem = PersistentMemoryService(
        storage: InMemoryProductivityStorage(),
        userId: 'u_schema',
      );
      await mem.addMemory('Likes filter coffee');
      final CapabilityRegistry registry = CapabilityRegistry(
        platformService: platform,
        persistentMemoryService: mem,
      );

      // send_message with Gemini schema (recipient, message, platform)
      final Map<String, dynamic> msgRes = await registry.executeTool('send_message', <String, dynamic>{
        'recipient': 'Mom',
        'message': 'On my way',
        'platform': 'whatsapp',
      });
      expect(msgRes['success'], isTrue);
      expect(platform.lastArgs?['targetName'], 'Mom');
      expect(platform.lastArgs?['app'], 'whatsapp');

      // manage_timer invalid duration returns error instead of silent 60s
      final Map<String, dynamic> badTimer = await registry.executeTool('manage_timer', <String, dynamic>{
        'action': 'start',
        'duration_seconds': 0,
      });
      expect(badTimer['success'], isFalse);

      // manage_timer with duration_seconds
      final Map<String, dynamic> okTimer = await registry.executeTool('manage_timer', <String, dynamic>{
        'action': 'start',
        'duration_seconds': 180,
      });
      expect(okTimer['success'], isTrue);
      expect(platform.calls, contains('setTimer:180'));

      // manage_calendar with list + start_iso
      final Map<String, dynamic> calRes = await registry.executeTool('manage_calendar', <String, dynamic>{
        'action': 'list',
        'start_iso': '2026-12-04T10:00:00',
      });
      expect(calRes['success'], isTrue);
      expect(calRes['action'], 'query');

      // resolve_datetime days_between & convert_timezone
      final Map<String, dynamic> dtDays = await registry.executeTool('resolve_datetime', <String, dynamic>{
        'expression': '2026-12-25',
        'operation': 'days_between',
      });
      expect(dtDays['success'], isTrue);
      expect(dtDays['days_difference'], isA<int>());

      final Map<String, dynamic> dtTz = await registry.executeTool('resolve_datetime', <String, dynamic>{
        'expression': '2026-12-04T10:00:00',
        'operation': 'convert_timezone',
        'target_timezone': 'UTC',
      });
      expect(dtTz['success'], isTrue);
      expect(dtTz['converted_iso'], isNotNull);

      // control_device_setting toggle
      final Map<String, dynamic> flashRes = await registry.executeTool('control_device_setting', <String, dynamic>{
        'setting': 'flashlight',
        'state': 'toggle',
      });
      expect(flashRes['success'], isTrue);
      expect(platform.calls, contains('toggleFlashlight:null'));

      // manage_user_memory(action='clear') gated by ListeningController
      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );
      final ListeningController controller = ListeningController(
        audioCaptureService: _FakeAudioCapture(),
        audioProcessor: AudioStreamProcessor(),
        permissionService: _GrantedPermissions(),
        geminiLiveProvider: provider,
        liveAudioPlayer: _FakeLiveAudioPlayer(),
        performanceCoordinator: PerformanceCoordinator(capabilityRegistry: registry, persistentMemoryService: mem),
        useGeminiLive: true,
      );
      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 60));

      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'c_clear', 'name': 'manage_user_memory', 'args': <String, dynamic>{'action': 'clear'}},
          ],
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final Map<String, dynamic> clearResp = jsonDecode(wsReceivedMessages.last) as Map<String, dynamic>;
      expect(clearResp['toolResponse']['functionResponses'][0]['response']['status'], 'confirmation_required');
      expect(controller.state.status, ListeningStatus.awaitingConfirmation);
      expect(await mem.getMemories(), isNotEmpty);

      // Cancel while awaitingConfirmation must work and reset state
      await controller.stopListening();
      expect(controller.state.status, ListeningStatus.idle);
      controller.dispose();

      // Permission denied handling
      final ListeningController deniedCtrl = ListeningController(
        audioCaptureService: _FakeAudioCapture(),
        audioProcessor: AudioStreamProcessor(),
        permissionService: _DeniedPermissions(),
        geminiLiveProvider: GeminiLiveVoiceProvider(
          backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
        ),
        liveAudioPlayer: _FakeLiveAudioPlayer(),
        useGeminiLive: true,
      );
      await deniedCtrl.startListening();
      expect(deniedCtrl.state.status, ListeningStatus.permissionDenied);
      deniedCtrl.dispose();
    });

    test('handles secure token vault auth: missing 401, expired token, refresh success/failure, and valid JWT', () async {
      String _makeJwt(int expEpochSec) {
        final String h = base64Url.encode(utf8.encode(jsonEncode(<String, String>{'alg': 'HS256', 'typ': 'JWT'}))).replaceAll('=', '');
        final String p = base64Url.encode(utf8.encode(jsonEncode(<String, dynamic>{'sub': 'u1', 'exp': expEpochSec}))).replaceAll('=', '');
        return '$h.$p.sig';
      }

      // Dedicated auth-enforcing mock server
      String? lastAuthHeader;
      final HttpServer authBackend = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      authBackend.listen((HttpRequest req) async {
        lastAuthHeader = req.headers.value(HttpHeaders.authorizationHeader);
        if (lastAuthHeader == null || !lastAuthHeader!.startsWith('Bearer ')) {
          req.response.statusCode = 401;
          req.response.write('{"detail":"Authorization header required"}');
          await req.response.close();
          return;
        }
        req.response.statusCode = 201;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'token': 'auth_tokens/authed_xyz',
          'expires_at': '2026-12-03T18:00:00Z',
          'websocket_url': 'ws://127.0.0.1:${mockGeminiWsServer.port}/ws',
          'model': 'models/gemini-3.8-live',
        }));
        await req.response.close();
      });

      try {
        final InMemoryTokenVaultStorage vault = InMemoryTokenVaultStorage();

        // 1. Missing token -> 401 rejected cleanly
        final GeminiLiveVoiceProvider pMissing = GeminiLiveVoiceProvider(
          backendBaseUrls: <String>['http://127.0.0.1:${authBackend.port}'],
          tokenVault: vault,
        );
        await expectLater(pMissing.connect(), throwsA(isA<HttpException>()));
        await pMissing.dispose();

        // 2. Expired token without refresh handler -> rejected locally & deleted from vault
        final String expiredJwt = _makeJwt(1000);
        await vault.saveToken(
          'siribot_backend_api',
          OAuthTokenBundle(
            provider: 'siribot_backend_api',
            accessToken: expiredJwt,
            expiresAt: DateTime.now().subtract(const Duration(minutes: 5)),
          ),
        );
        final GeminiLiveVoiceProvider pExpired = GeminiLiveVoiceProvider(
          backendBaseUrls: <String>['http://127.0.0.1:${authBackend.port}'],
          tokenVault: vault,
        );
        await expectLater(pExpired.connect(), throwsA(isA<HttpException>()));
        expect(await vault.getToken('siribot_backend_api'), isNull);
        await pExpired.dispose();

        // 3. Expired token with refresh handler returning null -> refresh failure rejected
        await vault.saveToken(
          'siribot_backend_api',
          OAuthTokenBundle(
            provider: 'siribot_backend_api',
            accessToken: expiredJwt,
            expiresAt: DateTime.now().subtract(const Duration(minutes: 5)),
          ),
        );
        final GeminiLiveVoiceProvider pRefreshFail = GeminiLiveVoiceProvider(
          backendBaseUrls: <String>['http://127.0.0.1:${authBackend.port}'],
          tokenVault: vault,
          onAuthRefresh: () async => null,
        );
        await expectLater(pRefreshFail.connect(), throwsA(isA<HttpException>()));
        await pRefreshFail.dispose();

        // 4. Expired token with refresh handler returning valid JWT -> succeeds
        final int futureExp = (DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000) + 3600;
        final String validJwt = _makeJwt(futureExp);
        await vault.saveToken(
          'siribot_backend_api',
          OAuthTokenBundle(
            provider: 'siribot_backend_api',
            accessToken: expiredJwt,
            expiresAt: DateTime.now().subtract(const Duration(minutes: 5)),
          ),
        );
        final GeminiLiveVoiceProvider pRefreshOk = GeminiLiveVoiceProvider(
          backendBaseUrls: <String>['http://127.0.0.1:${authBackend.port}'],
          tokenVault: vault,
          onAuthRefresh: () async => validJwt,
        );
        await pRefreshOk.connect();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(pRefreshOk.isActive, isTrue);
        expect(lastAuthHeader, 'Bearer $validJwt');
        await pRefreshOk.dispose();
      } finally {
        await authBackend.close(force: true);
      }
    });

    test('enforces Android tool permissions (granted, denied, permanentlyDenied) without executing denied tools', () async {
      final _RecordingPlatformActions platform = _RecordingPlatformActions();
      final CapabilityRegistry registry = CapabilityRegistry(platformService: platform);
      final _ConfigurableToolPermissions perms = _ConfigurableToolPermissions(
        statuses: <String, AppPermissionStatus>{
          'RECORD_AUDIO': AppPermissionStatus.granted,
          'READ_CONTACTS': AppPermissionStatus.denied,
          'READ_CALENDAR': AppPermissionStatus.permanentlyDenied,
        },
        requestOutcomes: <String, AppPermissionStatus>{
          'READ_CONTACTS': AppPermissionStatus.denied,
        },
      );

      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );
      final ListeningController controller = ListeningController(
        audioCaptureService: _FakeAudioCapture(),
        audioProcessor: AudioStreamProcessor(),
        permissionService: perms,
        geminiLiveProvider: provider,
        liveAudioPlayer: _FakeLiveAudioPlayer(),
        performanceCoordinator: PerformanceCoordinator(capabilityRegistry: registry),
        useGeminiLive: true,
      );

      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 1. READ_CONTACTS denied -> requests once, rejects execution
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'p1', 'name': 'search_contacts', 'args': <String, dynamic>{'name_query': 'Mom'}},
          ],
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final Map<String, dynamic> r1 = jsonDecode(wsReceivedMessages.last) as Map<String, dynamic>;
      expect(r1['toolResponse']['functionResponses'][0]['response']['status'], 'permission_denied');
      expect(perms.requestedPermissions, contains('READ_CONTACTS'));

      // 2. READ_CALENDAR permanentlyDenied -> requests once, caches permanent denial, never re-prompts
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'p2', 'name': 'manage_calendar', 'args': <String, dynamic>{'action': 'list'}},
          ],
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final Map<String, dynamic> r2 = jsonDecode(wsReceivedMessages.last) as Map<String, dynamic>;
      expect(r2['toolResponse']['functionResponses'][0]['response']['status'], 'permission_permanently_denied');
      final int calPromptCount = perms.requestedPermissions.where((p) => p == 'READ_CALENDAR').length;
      expect(calPromptCount, 1);

      // Repeat call -> must NOT re-prompt
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'p3', 'name': 'manage_calendar', 'args': <String, dynamic>{'action': 'list'}},
          ],
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(perms.requestedPermissions.where((p) => p == 'READ_CALENDAR').length, 1);

      // 3. Grant READ_CONTACTS -> now succeeds
      perms.statuses['READ_CONTACTS'] = AppPermissionStatus.granted;
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'p4', 'name': 'search_contacts', 'args': <String, dynamic>{'name_query': 'Mom'}},
          ],
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final Map<String, dynamic> r4 = jsonDecode(wsReceivedMessages.last) as Map<String, dynamic>;
      expect(r4['toolResponse']['functionResponses'][0]['response']['result']['success'], isTrue);

      await controller.stopListening();
      controller.dispose();
    });

    test('P0 regressions: alarm confirmation with Yes/Aama, cancelAlarm, duplicate openApp suppression, and no fake travel', () async {
      final _RecordingPlatformActions platform = _RecordingPlatformActions();
      final CapabilityRegistry registry = CapabilityRegistry(
        platformService: platform,
        webSearchHandler: (String query, String? searchType) async => <String, dynamic>{
          'status': 'success',
          'answer': 'Buses from Chennai to Madurai start from Rs 550.',
          'sources': <Map<String, String>>[
            <String, String>{'title': 'RedBus', 'url': 'https://www.redbus.in/'},
          ],
        },
      );

      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );
      final ListeningController controller = ListeningController(
        audioCaptureService: _FakeAudioCapture(),
        audioProcessor: AudioStreamProcessor(),
        permissionService: _GrantedPermissions(),
        geminiLiveProvider: provider,
        liveAudioPlayer: _FakeLiveAudioPlayer(),
        performanceCoordinator: PerformanceCoordinator(capabilityRegistry: registry),
        useGeminiLive: true,
      );

      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 1. manage_alarm without confirmation -> prompts once and sets awaitingConfirmation
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'a1', 'name': 'manage_alarm', 'args': <String, dynamic>{'action': 'set', 'hour': 19, 'minutes': 0, 'label': 'Medicine'}},
          ],
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.state.status, ListeningStatus.awaitingConfirmation);
      expect(platform.calls.where((c) => c.startsWith('setAlarm')), isEmpty);

      // Even after turnComplete, status preserves awaitingConfirmation
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{'turnComplete': true},
      }));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(controller.state.status, ListeningStatus.awaitingConfirmation);

      // User says "Aama" (Tanglish yes), Gemini re-invokes manage_alarm even without confirmation=true -> executes once!
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'inputTranscription': <String, dynamic>{'text': 'Aama'},
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'a2', 'name': 'manage_alarm', 'args': <String, dynamic>{'action': 'set', 'hour': 19, 'minutes': 0, 'label': 'Medicine'}},
          ],
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(platform.calls, contains('setAlarm:19:0:Medicine'));

      // 2. manage_alarm(action=cancel) calls cancelAlarm, never setAlarm
      final Map<String, dynamic> cancelRes = await registry.executeTool('manage_alarm', <String, dynamic>{
        'action': 'cancel',
        'hour': 19,
        'minutes': 0,
      });
      expect(cancelRes['success'], isTrue);
      expect(platform.calls, contains('cancelAlarm:19:0:null'));

      // 3. Duplicate open_app(youtube) within 3s is suppressed
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'yt1', 'name': 'open_app', 'args': <String, dynamic>{'app_name': 'youtube'}},
          ],
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      serverSockets.first.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'yt2', 'name': 'open_app', 'args': <String, dynamic>{'app_name': 'youtube'}},
          ],
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(platform.calls.where((c) => c == 'openApp:youtube').length, 1);

      // 4. search_travel_options uses real SearchResponse answer, never fabricated KPN/SRS/SETC
      final Map<String, dynamic> travelRes = await registry.executeTool('search_travel_options', <String, dynamic>{
        'source': 'Chennai',
        'destination': 'Madurai',
        'mode': 'bus',
      });
      expect(travelRes['fareInfo'], contains('Rs 550'));
      expect(travelRes['fareInfo'], isNot(contains('KPN')));

      await controller.stopListening();
      controller.dispose();
    });

    test('background wake-word after previous session re-attaches chunkStream, streams PCM, and transitions overlay connecting -> listening', () async {
      final _FakeAudioCapture audioCapture = _FakeAudioCapture();
      final AudioStreamProcessor processor = AudioStreamProcessor();
      final _FakeWakeWordService wakeWord = _FakeWakeWordService();
      final _FakeFloatingOverlayService overlay = _FakeFloatingOverlayService();
      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );
      final ListeningController controller = ListeningController(
        audioCaptureService: audioCapture,
        audioProcessor: processor,
        permissionService: _GrantedPermissions(),
        wakeWordService: wakeWord,
        floatingOverlayService: overlay,
        geminiLiveProvider: provider,
        liveAudioPlayer: _FakeLiveAudioPlayer(),
        useGeminiLive: true,
      );

      // 1. Run a foreground session and end it (cancels _chunkSubscription = null).
      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(provider.isActive, isTrue);
      await controller.cancelListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(provider.isActive, isFalse);

      // 2. Move to background and start wake-word monitoring.
      controller.isAppInBackground = true;
      await controller.startWakeWordMonitoring();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      overlay.updates.clear();
      wsReceivedMessages.clear();

      // 3. Trigger wake phrase in background without opening the app.
      wakeWord.trigger('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 100));

      // Verify wake word was paused, overlay showed connecting before listening, and provider is active.
      expect(wakeWord.paused, isTrue);
      expect(audioCapture.status, AudioCaptureStatus.recording);
      expect(provider.isActive, isTrue);
      final List<String> statuses = overlay.updates
          .map((Map<String, dynamic> u) => u['status'] as String?)
          .whereType<String>()
          .toList();
      expect(statuses, containsAllInOrder(<String>['connecting', 'listening']));

      // 4. Emit PCM frames after background wake -> must reach Gemini Live WebSocket!
      final Uint8List pcmFrame = Uint8List(3200);
      for (int i = 0; i < pcmFrame.length; i += 2) {
        pcmFrame[i] = 0x20;
        pcmFrame[i + 1] = 0x01;
      }
      audioCapture.emitPcm(pcmFrame);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final bool sentPcmToGemini = wsReceivedMessages.any((String msg) {
        final dynamic decoded = jsonDecode(msg);
        return decoded is Map<String, dynamic> &&
            decoded.containsKey('realtimeInput');
      });
      expect(sentPcmToGemini, isTrue);

      await controller.cancelListening();
      controller.dispose();
      await wakeWord.dispose();
    });

    test('background wake-word with denied mic permission surfaces error and never shows Listening', () async {
      final _FakeAudioCapture audioCapture = _FakeAudioCapture();
      final _FakeWakeWordService wakeWord = _FakeWakeWordService();
      final _FakeFloatingOverlayService overlay = _FakeFloatingOverlayService();
      final _ConfigurableToolPermissions perms = _ConfigurableToolPermissions(
        statuses: <String, AppPermissionStatus>{
          'RECORD_AUDIO': AppPermissionStatus.granted,
        },
        requestOutcomes: <String, AppPermissionStatus>{
          'RECORD_AUDIO': AppPermissionStatus.denied,
        },
      );
      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );
      final ListeningController controller = ListeningController(
        audioCaptureService: audioCapture,
        audioProcessor: AudioStreamProcessor(),
        permissionService: perms,
        wakeWordService: wakeWord,
        floatingOverlayService: overlay,
        geminiLiveProvider: provider,
        liveAudioPlayer: _FakeLiveAudioPlayer(),
        useGeminiLive: true,
      );

      controller.isAppInBackground = true;
      await controller.startWakeWordMonitoring();
      // Simulate mic permission being revoked before background wake triggers.
      perms.statuses['RECORD_AUDIO'] = AppPermissionStatus.denied;
      wakeWord.trigger('THREE');
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(controller.state.status, ListeningStatus.permissionDenied);
      final List<String> statuses = overlay.updates
          .map((Map<String, dynamic> u) => u['status'] as String?)
          .whereType<String>()
          .toList();
      expect(statuses, isNot(contains('listening')));
      expect(statuses, contains('error'));

      controller.dispose();
      await wakeWord.dispose();
    });

    test('ISS-03: preserves conversation history across intermediate tool turnComplete, multi-tool turns, and duplicate turnComplete', () async {
      final _RecordingPlatformActions platform = _RecordingPlatformActions();
      final CapabilityRegistry registry = CapabilityRegistry(
        platformService: platform,
        webSearchHandler: (String query, String? searchType) async => <String, dynamic>{
          'status': 'success',
          'success': true,
          'answer': 'Gold in Chennai is 12990 INR per gram.',
          'sources': <Map<String, String>>[
            <String, String>{'title': 'GoodReturns', 'url': 'https://www.goodreturns.in/gold-rates/chennai.html'},
          ],
        },
      );
      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );
      final ListeningController controller = ListeningController(
        audioCaptureService: _FakeAudioCapture(),
        audioProcessor: AudioStreamProcessor(),
        permissionService: _GrantedPermissions(),
        geminiLiveProvider: provider,
        liveAudioPlayer: _FakeLiveAudioPlayer(),
        performanceCoordinator: PerformanceCoordinator(capabilityRegistry: registry),
        useGeminiLive: true,
      );

      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final WebSocket ws1 = serverSockets.last;

      // 1. Normal conversation without tools + duplicate turnComplete
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'inputTranscription': <String, dynamic>{'text': 'What is JWT?'},
        },
      }));
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'outputTranscription': <String, dynamic>{'text': 'JWT is JSON Web Token.'},
          'turnComplete': true,
        },
      }));
      // Duplicate turnComplete immediately after
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{'turnComplete': true},
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 2. Tool call followed by intermediate turnComplete, then final assistant response
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'inputTranscription': <String, dynamic>{'text': 'Today gold rate in Chennai?'},
        },
      }));
      ws1.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'tc_gold_1',
              'name': 'web_search',
              'args': <String, dynamic>{'query': 'today gold rate in Chennai'},
            },
          ],
        },
      }));
      // Intermediate turnComplete (assistant text is still empty!)
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{'turnComplete': true},
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'outputTranscription': <String, dynamic>{'text': '24K gold in Chennai is 12,990 rupees per gram.'},
          'turnComplete': true,
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 3. Multiple tool calls in one turn + intermediate turnComplete + final response
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'inputTranscription': <String, dynamic>{'text': 'Open YouTube and search AI news'},
        },
      }));
      ws1.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'tc_multi_1',
              'name': 'open_app',
              'args': <String, dynamic>{'app_name': 'youtube'},
            },
            <String, dynamic>{
              'id': 'tc_multi_2',
              'name': 'web_search',
              'args': <String, dynamic>{'query': 'latest AI news'},
            },
          ],
        },
      }));
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{'turnComplete': true},
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'outputTranscription': <String, dynamic>{'text': 'Opened YouTube and found AI news.'},
          'turnComplete': true,
        },
      }));
      // Extra duplicate turnComplete
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{'turnComplete': true},
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 4. End session & start a follow-up session: setup systemInstruction must contain
      // all 3 turns in exact order with no duplicates!
      await controller.cancelListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      wsReceivedMessages.clear();

      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 60));

      final Map<String, dynamic> setupFrame = jsonDecode(wsReceivedMessages.first) as Map<String, dynamic>;
      final String injectedPrompt =
          (setupFrame['setup']['systemInstruction']['parts'][0]['text'] as String);

      expect(injectedPrompt, contains('[RECENT CONVERSATION CONTEXT]'));
      expect(injectedPrompt, contains('User: What is JWT?\nAssistant: JWT is JSON Web Token.'));
      expect(injectedPrompt, contains('User: Today gold rate in Chennai?\nAssistant: 24K gold in Chennai is 12,990 rupees per gram.'));
      expect(injectedPrompt, contains('User: Open YouTube and search AI news\nAssistant: Opened YouTube and found AI news.'));
      // Verify ordering and zero duplicates
      final int idx1 = injectedPrompt.indexOf('User: What is JWT?');
      final int idx2 = injectedPrompt.indexOf('User: Today gold rate in Chennai?');
      final int idx3 = injectedPrompt.indexOf('User: Open YouTube and search AI news');
      expect(idx1, lessThan(idx2));
      expect(idx2, lessThan(idx3));
      expect('User: What is JWT?'.allMatches(injectedPrompt).length, 1);
      expect('User: Today gold rate in Chennai?'.allMatches(injectedPrompt).length, 1);

      await controller.cancelListening();
      controller.dispose();
    });

    test('cancelListening mid-turn clears pending Gemini user turn and tool state without leaking to next session', () async {
      final CapabilityRegistry registry = CapabilityRegistry(
        platformService: _RecordingPlatformActions(),
        webSearchHandler: (String query, String? searchType) async => <String, dynamic>{
          'status': 'success',
          'success': true,
          'answer': 'Partial result',
        },
      );
      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );
      final ListeningController controller = ListeningController(
        audioCaptureService: _FakeAudioCapture(),
        audioProcessor: AudioStreamProcessor(),
        permissionService: _GrantedPermissions(),
        geminiLiveProvider: provider,
        liveAudioPlayer: _FakeLiveAudioPlayer(),
        performanceCoordinator: PerformanceCoordinator(capabilityRegistry: registry),
        conversationService: ConversationService()..clearInMemory(),
        useGeminiLive: true,
      );

      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final WebSocket ws1 = serverSockets.last;

      // Start a tool-calling turn, receive intermediate turnComplete, then cancel before final response.
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'inputTranscription': <String, dynamic>{'text': 'Cancelled question'},
        },
      }));
      ws1.add(jsonEncode(<String, dynamic>{
        'toolCall': <String, dynamic>{
          'functionCalls': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'tc_cancel_1',
              'name': 'web_search',
              'args': <String, dynamic>{'query': 'cancelled query'},
            },
          ],
        },
      }));
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{'turnComplete': true},
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      await controller.cancelListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Start a fresh session and emit an orphan outputTranscript + turnComplete.
      wsReceivedMessages.clear();
      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final WebSocket ws2 = serverSockets.last;

      ws2.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'outputTranscription': <String, dynamic>{'text': 'Orphan reply'},
          'turnComplete': true,
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      await controller.cancelListening();
      wsReceivedMessages.clear();
      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final Map<String, dynamic> setupFrame = jsonDecode(wsReceivedMessages.first) as Map<String, dynamic>;
      final String injectedPrompt =
          (setupFrame['setup']['systemInstruction']['parts'][0]['text'] as String);

      expect(injectedPrompt, isNot(contains('Cancelled question')));
      expect(injectedPrompt, isNot(contains('[RECENT CONVERSATION CONTEXT]')));

      await controller.cancelListening();
      controller.dispose();
    });

    test('falls back to Classic ASR when Gemini Live connect fails', () async {
      final _FakeAsrProvider fakeAsr = _FakeAsrProvider();
      final GeminiLiveVoiceProvider failingProvider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:1'],
      );
      final ListeningController controller = ListeningController(
        audioCaptureService: _FakeAudioCapture(),
        audioProcessor: AudioStreamProcessor(),
        permissionService: _GrantedPermissions(),
        geminiLiveProvider: failingProvider,
        liveAudioPlayer: _FakeLiveAudioPlayer(),
        asrProvider: fakeAsr,
        performanceCoordinator: PerformanceCoordinator(),
        conversationService: ConversationService()..clearInMemory(),
        useGeminiLive: true,
      );

      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(fakeAsr.startCalls, equals(1));
      expect(controller.state.isListening, isTrue);

      await controller.cancelListening();
      controller.dispose();
    });

    test('SearchIntentClassifier detects live English/Tamil/Tanglish & skips timeless educational queries', () {
      expect(SearchIntentClassifier.classify("Today's gold rate in Chennai").requiresSearch, isTrue);
      final SearchIntentDecision news = SearchIntentClassifier.classify('Latest AI news');
      expect(news.requiresSearch, isTrue);
      expect(news.searchType, equals('news'));
      expect(SearchIntentClassifier.classify('Caldim company information').requiresSearch, isTrue);
      expect(SearchIntentClassifier.classify('Latest cricket score').requiresSearch, isTrue);

      // Tamil & Tanglish
      expect(SearchIntentClassifier.classify('இன்றைய தங்க விலை என்ன').requiresSearch, isTrue);
      expect(SearchIntentClassifier.classify('Today gold rate enna Chennai la').requiresSearch, isTrue);

      // Timeless educational queries
      expect(SearchIntentClassifier.classify('Explain JWT').requiresSearch, isFalse);
      expect(SearchIntentClassifier.classify('What is React?').requiresSearch, isFalse);
      expect(SearchIntentClassifier.classify('Explain Node.js event loop').requiresSearch, isFalse);
      expect(SearchIntentClassifier.classify('What is a hash map?').requiresSearch, isFalse);

      // Follow-up retains original entity
      final SearchIntentDecision followUp = SearchIntentClassifier.classify(
        'What does that company do?',
        previousSearchQuery: 'Caldim Engineering',
      );
      expect(followUp.requiresSearch, isTrue);
      expect(followUp.resolvedQuery.toLowerCase(), contains('caldim'));
    });

    test('Gemini Live deterministically triggers web_search and injects grounded evidence if model skips toolCall', () async {
      final List<String> searchedQueries = <String>[];
      final CapabilityRegistry registry = CapabilityRegistry(
        platformService: _RecordingPlatformActions(),
        webSearchHandler: (String query, String? searchType) async {
          searchedQueries.add(query);
          return <String, dynamic>{
            'status': 'success',
            'success': true,
            'source': 'Bing Web Search',
            'grounding_provider': 'bing_rss',
            'answer': '24K gold in Chennai today is Rs 12,990 per gram.',
            'results': <Map<String, dynamic>>[
              <String, dynamic>{
                'title': 'Gold Rate Chennai',
                'snippet': '24K gold in Chennai today is Rs 12,990 per gram.',
                'url': 'https://example.com/gold-chennai',
              },
            ],
            'timestamp': '2026-12-04T06:00:00Z',
          };
        },
      );
      final GeminiLiveVoiceProvider provider = GeminiLiveVoiceProvider(
        backendBaseUrls: <String>['http://127.0.0.1:${mockBackend.port}'],
      );
      final ListeningController controller = ListeningController(
        audioCaptureService: _FakeAudioCapture(),
        audioProcessor: AudioStreamProcessor(),
        permissionService: _GrantedPermissions(),
        geminiLiveProvider: provider,
        liveAudioPlayer: _FakeLiveAudioPlayer(),
        performanceCoordinator: PerformanceCoordinator(capabilityRegistry: registry),
        conversationService: ConversationService()..clearInMemory(),
        useGeminiLive: true,
      );

      await controller.startListening();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final WebSocket ws1 = serverSockets.last;

      // Static question must NOT trigger deterministic search
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'inputTranscription': <String, dynamic>{'text': 'Explain JWT'},
          'outputTranscription': <String, dynamic>{'text': 'JWT stands for JSON Web Token.'},
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(searchedQueries, isEmpty);

      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{'turnComplete': true},
      }));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      wsReceivedMessages.clear();

      // Live question where Gemini starts speaking without calling web_search
      ws1.add(jsonEncode(<String, dynamic>{
        'serverContent': <String, dynamic>{
          'inputTranscription': <String, dynamic>{'text': "What is today's gold rate in Chennai?"},
          'outputTranscription': <String, dynamic>{'text': 'Gold rate is around...'},
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(searchedQueries.length, equals(1));
      expect(searchedQueries.first.toLowerCase(), contains('gold rate'));
      expect(
        wsReceivedMessages.any((String m) => m.contains('[VERIFIED LIVE SEARCH EVIDENCE]')),
        isTrue,
      );

      await controller.cancelListening();
      controller.dispose();
    });
  });
}

class _FakeAsrProvider extends AsrProvider {
  int startCalls = 0;
  final StreamController<TranscriptionResult> _stream =
      StreamController<TranscriptionResult>.broadcast();

  @override
  SpeechProviderType get providerType => SpeechProviderType.assemblyAi;

  @override
  String get displayName => 'FakeClassicASR';

  @override
  bool get isStreamingSupported => true;

  @override
  Future<void> initialize() async {}

  @override
  Stream<TranscriptionResult> startTranscription(Stream<AudioChunk> audioStream) {
    startCalls++;
    return _stream.stream;
  }

  @override
  Future<void> stopTranscription() async {}

  @override
  Future<void> dispose() async {
    await _stream.close();
  }
}

class _FakeWakeWordService implements WakeWordService {
  final StreamController<String> _wakeStream = StreamController<String>.broadcast();
  bool paused = false;
  bool resetCalled = false;

  void trigger(String keyword) {
    if (!_wakeStream.isClosed) _wakeStream.add(keyword);
  }

  @override
  bool get isInitialized => true;

  @override
  WakePhraseConfig get activeWakePhrase => WakePhraseConfig.three;

  @override
  Stream<String> get wakeWordStream => _wakeStream.stream;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> updateWakePhrase(WakePhraseConfig newPhrase) async {}

  @override
  void processAudio(Uint8List pcmBytes) {}

  @override
  void pause() {
    paused = true;
  }

  @override
  void resume() {
    paused = false;
  }

  @override
  void reset() {
    resetCalled = true;
  }

  @override
  Future<void> dispose() async {
    await _wakeStream.close();
  }
}

class _FakeFloatingOverlayService extends FloatingOverlayService {
  bool _showing = false;
  final List<Map<String, dynamic>> updates = <Map<String, dynamic>>[];

  @override
  bool get isOverlayShowing => _showing;

  @override
  void init({VoidCallback? onOrbTap, VoidCallback? onCancel}) {}

  @override
  Future<bool> showOverlay() async {
    _showing = true;
    return true;
  }

  @override
  Future<void> updateOverlay({
    String? transcript,
    bool isFinal = false,
    double energy = 0.0,
    String? status,
  }) async {
    if (!_showing) return;
    updates.add(<String, dynamic>{
      'transcript': transcript,
      'isFinal': isFinal,
      'energy': energy,
      'status': status,
    });
  }

  @override
  Future<void> hideOverlay() async {
    _showing = false;
  }
}
