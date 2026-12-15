import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../../core/constants/audio_constants.dart';
import '../../../../core/errors/failures.dart';
import '../../../../core/services/floating_overlay_service.dart';
import '../../../../core/services/conversation_service.dart';
import '../../../../core/services/auth_service.dart';
import '../../../../core/services/live_audio_player_service.dart';
import '../../../../core/services/tts_service.dart';
import '../../../../core/utils/english_text_normalizer.dart';
import '../../../wake_word/data/services/wake_phrase_storage.dart';
import '../../../wake_word/domain/models/wake_phrase_config.dart';
import '../../data/asr/asr_provider.dart';
import '../../data/asr/assemblyai_streaming_provider.dart';
import '../../data/asr/gemini_live_voice_provider.dart';
import '../../data/models/audio_chunk.dart';
import '../../data/models/audio_config.dart';
import '../../data/models/speech_provider_type.dart';
import '../../data/models/transcription_result.dart';
import '../../data/services/audio_capture_service.dart';
import '../../data/services/audio_stream_processor.dart';
import '../../data/services/permission_service.dart';
import '../../data/services/wake_word_service.dart';
import '../services/sentence_completeness_evaluator.dart';
import '../../../email/domain/services/universal_email_manager.dart';
import '../../../integration/oauth/oauth_token_manager.dart';
import '../../../performance/domain/models/action_execution_result.dart';
import '../../../performance/domain/models/tool_definition.dart';
import '../../../performance/data/services/meaning_resolver.dart';
import '../../../performance/domain/services/capability_registry.dart';
import '../../../performance/domain/services/confirmation_gate.dart';
import '../../../performance/domain/services/conversation_context_tracker.dart';
import '../../../performance/domain/services/performance_coordinator.dart';
import '../../../performance/domain/services/search_intent_classifier.dart';
import '../../../productivity/domain/services/persistent_memory_service.dart';
import '../state/listening_state.dart';

/// State management controller for Jarvis continuous conversational intelligence.
/// Orchestrates hardware capture, Sherpa-ONNX wake-word detection, continuous
/// multi-turn conversational sessions, adaptive VAD, and AssemblyAI streaming transcription.
class ListeningController extends ChangeNotifier {
  static ListeningController? _instance;

  /// Global shared instance used by the visible UI and background engine.
  static ListeningController get instance {
    final PerformanceCoordinator coordinator = PerformanceCoordinator();
    return _instance ??= ListeningController(
      asrProvider: AssemblyAiStreamingAsrProvider(
        authTokenProvider: () => AuthService.instance.getValidAccessToken(),
      ),
      wakeWordService: SherpaOnnxWakeWordService(
        softwareGain: 1.15,
        wakePhraseStorage: WakePhraseStorage.instance,
      ),
      floatingOverlayService: FloatingOverlayService(),
      geminiLiveProvider: GeminiLiveVoiceProvider(
        tokenVault: SecureTokenVaultStorage(),
        authTokenProvider: () => AuthService.instance.getValidAccessToken(),
        onAuthRefresh: () =>
            AuthService.instance.getValidAccessToken(forceRefresh: true),
      ),
      liveAudioPlayer: MethodChannelLiveAudioPlayerService(),
      useGeminiLive: true,
      performanceCoordinator: coordinator,
      contextTracker: coordinator.contextTracker,
      isolateWakeWordOnly: false,
      enableContinuousSession: true,
      speakGreeting: true,
    );
  }

  /// Sets or overrides the shared instance (useful for test isolation).
  static set instance(ListeningController? c) => _instance = c;

  final AudioCaptureService _audioCaptureService;
  final AudioStreamProcessor _audioProcessor;
  final PermissionService _permissionService;
  final AsrProvider? _asrProvider;
  final Map<SpeechProviderType, AsrProvider>? _asrProviders;
  final WakeWordService? _wakeWordService;
  final FloatingOverlayService? _floatingOverlayService;
  final ConversationService? _conversationService;
  final WakePhraseStorage _wakePhraseStorage;
  final PerformanceCoordinator? _performanceCoordinator;
  final TtsService _ttsService;
  final ConversationContextTracker _contextTracker;
  final GeminiLiveVoiceProvider? _geminiLiveProvider;
  final LiveAudioPlayerService? _liveAudioPlayer;
  bool _useGeminiLive;
  StreamSubscription<GeminiLiveEvent>? _liveEventSub;
  StreamSubscription<String>? _liveAudioErrorSub;
  final Set<String> _inFlightGeminiToolCallIds = <String>{};
  final Set<String> _permanentlyDeniedPermissions = <String>{};
  final Map<String, ({DateTime at, Map<String, dynamic> result})>
      _recentGeminiToolExecutions =
      <String, ({DateTime at, Map<String, dynamic> result})>{};
  _PendingGeminiConfirmation? _pendingGeminiConfirmation;
  String _lastGeminiInputTranscript = '';
  String _pendingGeminiUserTurn = '';
  String _lastGeminiOutputTranscript = '';
  String _lastGeminiSourceSummary = '';
  bool _awaitingGeminiToolResponse = false;
  bool _geminiSearchCalledThisTurn = false;
  bool _autoSearchInFlightThisTurn = false;
  String? _lastGeminiSearchQuery;
  final List<({String user, String assistant})> _recentGeminiTurns =
      <({String user, String assistant})>[];
  static const int _maxRecentGeminiTurns = 6;
  int _geminiToolRoundsThisTurn = 0;
  static const int _maxGeminiToolRoundsPerTurn = 6;
  static const bool defaultEnableGeminiLive =
      bool.fromEnvironment('ENABLE_GEMINI_LIVE', defaultValue: false);

  static const String _useGeminiLivePrefKey = 'siribot_use_gemini_live';
  static const MethodChannel _storageChannel =
      MethodChannel('com.siribot.online_siribot/storage');

  /// Whether Gemini Live (`gemini-3.8-live`) mode is active instead of AssemblyAI+Groq.
  bool get useGeminiLive => _useGeminiLive;

  /// Restores the persisted voice engine preference from native key-value storage.
  Future<void> loadUseGeminiLivePreference() async {
    try {
      final String? saved = await _storageChannel.invokeMethod<String>(
        'readString',
        <String, dynamic>{'key': _useGeminiLivePrefKey},
      );
      if (saved == 'true' || saved == 'false') {
        final bool enabled = saved == 'true';
        if (enabled != _useGeminiLive) {
          setUseGeminiLive(enabled, persist: false);
        }
      }
    } catch (_) {
      // Ignore preference read errors in unit tests or headless environments.
    }
  }

  /// Toggles Gemini Live mode behind the feature flag and resets active session/UI state.
  void setUseGeminiLive(bool enabled, {bool persist = true}) {
    if (persist) {
      unawaited(
        _storageChannel
            .invokeMethod<bool>(
              'writeString',
              <String, dynamic>{
                'key': _useGeminiLivePrefKey,
                'value': enabled ? 'true' : 'false',
              },
            )
            .catchError((_) => false),
      );
    }
    if (_useGeminiLive == enabled) return;
    _useGeminiLive = enabled;
    _inFlightGeminiToolCallIds.clear();
    _geminiToolRoundsThisTurn = 0;
    unawaited(_liveEventSub?.cancel());
    _liveEventSub = null;
    unawaited(_liveAudioPlayer?.stopAndFlush());
    unawaited(_geminiLiveProvider?.disconnect());
    if (enabled) {
      unawaited(_activeAsrProvider?.stopTranscription());
    }
    _isSessionActive = false;
    _stopDurationTimer();
    _emit(_state.copyWith(
      status: _wakeWordService != null ? ListeningStatus.wakeWordMonitoring : ListeningStatus.idle,
      interimTranscript: '',
      finalTranscript: '',
      clearError: true,
      clearActionResult: true,
      isSessionActive: false,
      audioEnergy: 0.0,
    ));
  }
  final bool isolateWakeWordOnly;
  final bool enableContinuousSession;
  final bool speakGreeting;
  bool isAppInBackground = false;
  Timer? _cooldownTimer;

  /// Checks whether the app is running in the background or detached from the foreground window.
  bool get isEffectivelyInBackground {
    if (isAppInBackground) return true;
    try {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null && state != AppLifecycleState.resumed) {
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Service accessor for TTS output.
  TtsService get ttsService => _ttsService;

  /// Short-term conversational context tracker.
  ConversationContextTracker get contextTracker => _contextTracker;

  /// Long-term persistent user memory service.
  PersistentMemoryService? get persistentMemoryService =>
      _performanceCoordinator?.persistentMemoryService;

  /// Universal Email Manager accessor for email accounts & operations.
  UniversalEmailManager? get emailManager =>
      _performanceCoordinator?.toolOrchestrator?.capabilityRegistry.emailManager;

  /// The active wake word phrase (defaults to "Jarvis").
  String get wakeWordPhrase =>
      _wakePhraseStorage.activeConfig.phrase;

  /// Whether an active Jarvis conversational session is currently ongoing.
  bool get isSessionActive => _isSessionActive;

  /// Attached image base64 data for multimodal vision queries.
  String? _attachedImageBase64;
  String? get attachedImageBase64 => _attachedImageBase64;

  void attachImage(String? base64) {
    _attachedImageBase64 = base64;
    debugPrint('[ListeningController] Attached image for multimodal turn (len=${base64?.length ?? 0})');
  }

  void clearAttachedImage() {
    _attachedImageBase64 = null;
  }

  /// Programmatic input processing (e.g. text input or vision analysis with attached image).
  Future<ActionExecutionResult?> processInput(String text, {String? imageBase64}) async {
    if (_useGeminiLive && _geminiLiveProvider != null) {
      if (!_geminiLiveProvider.isActive) {
        await _startGeminiLiveSession();
      }
      _geminiLiveProvider.sendContextUpdate(text, turnComplete: true);
      return ActionExecutionResult(
        status: ActionExecutionStatus.success,
        message: 'Sent to CALIO.',
        speechResponse: '',
      );
    }
    if (_performanceCoordinator != null) {
      final String? img = imageBase64 ?? _attachedImageBase64;
      _attachedImageBase64 = null;
      return await _performanceCoordinator.processAndExecute(text, imageBase64: img);
    }
    return null;
  }

  /// Number of completed conversational turns in current active session.
  int get conversationTurnCount => _turnCount;

  ListeningState _state;
  StreamSubscription<Uint8List>? _rawAudioSubscription;
  StreamSubscription<AudioChunk>? _chunkSubscription;
  StreamSubscription<TranscriptionResult>? _transcriptionSubscription;
  StreamSubscription<String>? _wakeWordSubscription;
  StreamSubscription<bool>? _ttsSpeakingSubscription;
  Timer? _durationTimer;
  DateTime? _recordingStartTime;
  bool _controllerDisposed = false;
  bool _hasSavedSessionTranscript = false;
  bool _isNewSessionSpeech = false;
  bool _isOverlayShowingResponse = false;
  bool _speechCompletionPending = false;
  bool _isStartingAsrSession = false;
  bool _isStoppingInProgress = false;
  int _activeTurnId = 0;
  int _ttsTransitionGeneration = 0;
  Timer? _wakeWordCooldownTimer;
  Timer? _inactivitySleepTimer;
  int _geminiSpeechOnsetFrames = 0;

  // Bounded PCM onset ring buffer (~1s at 100ms/chunk) for speech-onset & barge-in prep
  static const int maxOnsetRingBufferChunks = 10;
  final List<Uint8List> _onsetRingBuffer = <Uint8List>[];
  int _bargeInSpeechFrames = 0;
  final bool enableBargeIn;

  /// Current monotonically increasing conversation turn ID.
  int get activeTurnId => _activeTurnId;

  /// Unmodifiable view of the bounded PCM onset ring buffer.
  List<Uint8List> get onsetRingBuffer => List<Uint8List>.unmodifiable(_onsetRingBuffer);

  // Jarvis Continuous Session State Flags
  bool _isSessionActive = false;
  bool _greetingPending = false;
  bool _isSleepingPending = false;
  int _turnCount = 0;

  // Continuous Silence & Adaptive VAD State
  double _estimatedNoiseFloor = -44.0;
  final List<double> _recentDbfs = <double>[];
  int _consecutiveSpeechFrames = 0;
  int _speechResumeFrames = 0;
  int _continuousSilenceMs = 0;
  int _sessionElapsedMs = 0;
  bool _hasSpeechOccurred = false;
  static const int defaultSilenceThresholdMs = 1800;
  static const int defaultNoSpeechTimeoutMs = 8000;
  static const int defaultMaxUtteranceTimeoutMs = 15000;
  static const int defaultContinuationTimeoutMs = 3500;

  // Near-field gate & barge-in protection for Gemini Live
  int _geminiGateHangoverFrames = 0;
  int _geminiBargeInFrames = 0;
  static const int _geminiGateHangoverMaxFrames = 5;
  static const int _geminiBargeInRequiredFrames = 3;
  Uint8List? _geminiSilenceFrame;
  DateTime? _geminiPostSpeakGuardUntil;
  Timer? _geminiToolWatchdogTimer;

  // Turn Debounce, Continuation & Utterance Deduplication State
  Timer? _turnDebounceTimer;
  Timer? _continuationTimer;
  String? _lastDispatchedTranscript;
  DateTime? _lastDispatchedTime;

  final int silenceThresholdMs;
  final int noSpeechTimeoutMs;
  final int maxUtteranceTimeoutMs;
  final int continuationTimeoutMs;
  int _rawFrameCount = 0;

  ListeningController({
    AudioCaptureService? audioCaptureService,
    AudioStreamProcessor? audioProcessor,
    PermissionService? permissionService,
    AsrProvider? asrProvider,
    Map<SpeechProviderType, AsrProvider>? asrProviders,
    WakeWordService? wakeWordService,
    FloatingOverlayService? floatingOverlayService,
    ConversationService? conversationService,
    WakePhraseStorage? wakePhraseStorage,
    PerformanceCoordinator? performanceCoordinator,
    ConversationContextTracker? contextTracker,
    TtsService? ttsService,
    GeminiLiveVoiceProvider? geminiLiveProvider,
    LiveAudioPlayerService? liveAudioPlayer,
    bool? useGeminiLive,
    ListeningState initialState = const ListeningState(),
    this.isolateWakeWordOnly = false,
    this.enableContinuousSession = true,
    this.speakGreeting = true,
    this.enableBargeIn = false,
    int? silenceThresholdMs,
    int? noSpeechTimeoutMs,
    int? maxUtteranceTimeoutMs,
    int? continuationTimeoutMs,
  })  : silenceThresholdMs = silenceThresholdMs ?? defaultSilenceThresholdMs,
        noSpeechTimeoutMs = noSpeechTimeoutMs ?? defaultNoSpeechTimeoutMs,
        maxUtteranceTimeoutMs = maxUtteranceTimeoutMs ?? defaultMaxUtteranceTimeoutMs,
        continuationTimeoutMs = continuationTimeoutMs ?? defaultContinuationTimeoutMs,
        _audioCaptureService = audioCaptureService ?? PlatformAudioCaptureService(),
        _audioProcessor = audioProcessor ?? AudioStreamProcessor(),
        _permissionService = permissionService ?? PlatformPermissionService(),
        _asrProvider = asrProvider,
        _asrProviders = asrProviders,
        _wakeWordService = wakeWordService,
        _floatingOverlayService = floatingOverlayService,
        _conversationService = conversationService ?? ConversationService.instance,
        _wakePhraseStorage = wakePhraseStorage ?? WakePhraseStorage.instance,
        _contextTracker = contextTracker ?? (performanceCoordinator?.contextTracker ?? ConversationContextTracker.instance),
        _ttsService = ttsService ?? MethodChannelTtsService(),
        _geminiLiveProvider = geminiLiveProvider,
        _liveAudioPlayer = liveAudioPlayer,
        _useGeminiLive = useGeminiLive ?? defaultEnableGeminiLive,
        _performanceCoordinator = performanceCoordinator,
        _state = initialState {
    _instance ??= this;

    _floatingOverlayService?.init(
      onOrbTap: () => stopListening(),
      onCancel: () => cancelListening(),
    );

    _ttsSpeakingSubscription = _ttsService.isSpeakingStream.listen((bool speaking) async {
      if (speaking) {
        _ttsTransitionGeneration++;
        _bargeInSpeechFrames = 0;
        notifyListeners();
        return;
      }

      if (!speaking) {
        final int transitionGen = ++_ttsTransitionGeneration;
        // Native Android TTS completion event: speech has finished
        if (_greetingPending) {
          // Greeting TTS finished -> Transition to connecting, ensure mic pipeline is subscribed, then start session
          _greetingPending = false;
          _speechCompletionPending = false;
          debugPrint('[ListeningController] Jarvis greeting finished. Ensuring audio pipeline & connecting...');
          _emit(_state.copyWith(
            status: ListeningStatus.connecting,
            isSessionActive: true,
            conversationTurnCount: 0,
          ));
          if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
            _floatingOverlayService?.updateOverlay(status: 'connecting', transcript: 'Connecting...');
          }
          // Acoustic echo protection: wait for speaker decay before capturing microphone
          await Future<void>.delayed(const Duration(milliseconds: 350));
          if (!_controllerDisposed &&
              _isSessionActive &&
              transitionGen == _ttsTransitionGeneration &&
              !_ttsService.isSpeaking) {
            final bool audioReady = await _ensureActiveAudioPipeline();
            if (audioReady && !_controllerDisposed && _isSessionActive) {
              await _startAsrSession();
            }
          }
        } else if (_isSleepingPending) {
          // Farewell TTS finished -> cleanly terminate session and return to wake-word standby
          _isSleepingPending = false;
          _speechCompletionPending = false;
          debugPrint('[ListeningController] Sleep farewell finished. Retiring to standby wake-word monitoring.');
          await _terminateSession(restoreStandby: true);
        } else if (_speechCompletionPending) {
          _speechCompletionPending = false;
          if (_isSessionActive && enableContinuousSession) {
            // Continuous Conversation: Session remains awake indefinitely!
            // Do NOT hide overlay. Do NOT return to wake-word monitoring.
            debugPrint('[ListeningController] Assistant finished speaking turn #$_turnCount. Auto-resuming listening...');
            _emit(_state.copyWith(
              status: ListeningStatus.awaitingInput,
              isSessionActive: true,
              conversationTurnCount: _turnCount,
            ));
            if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
              _floatingOverlayService?.updateOverlay(status: 'listening', transcript: 'Listening...');
            }
            // Acoustic echo protection: 350ms delay to eliminate residual speaker reflections
            await Future<void>.delayed(const Duration(milliseconds: 350));
            if (!_controllerDisposed &&
                _isSessionActive &&
                transitionGen == _ttsTransitionGeneration &&
                !_ttsService.isSpeaking) {
              _continuousSilenceMs = 0;
              _sessionElapsedMs = 0;
              _consecutiveSpeechFrames = 0;
              _speechResumeFrames = 0;
              _hasSpeechOccurred = false;
              _hasSavedSessionTranscript = false;
              _isNewSessionSpeech = true;

              final AsrProvider? asr = _activeAsrProvider;
              if (asr != null && asr.isSessionActive) {
                debugPrint('[ListeningController] Resuming existing warm WebSocket session for turn #$_turnCount.');
                asr.resumeTranscription();
                _recordingStartTime = DateTime.now();
                _startDurationTimer();
                _emit(_state.copyWith(
                  status: ListeningStatus.listening,
                  interimTranscript: '',
                  finalTranscript: '',
                  clearError: true,
                  canRetry: false,
                  recordingDuration: Duration.zero,
                  isSessionActive: true,
                ));
              } else {
                _audioProcessor.cancel();
                _audioProcessor.start(_audioCaptureService.audioStream);
                await _startAsrSession();
              }
            }
          } else {
            // Single-turn mode or ended session: return to standby
            _isOverlayShowingResponse = false;
            _isSessionActive = false;
            await _restoreWakeWordMonitoring();
          }
        }
      }
      if (!_controllerDisposed) {
        notifyListeners();
      }
    });
  }

  /// Resolves the active [AsrProvider] based on the selected [SpeechProviderType].
  AsrProvider? get _activeAsrProvider {
    if (_asrProviders != null && _asrProviders.containsKey(_state.activeCandidate)) {
      return _asrProviders[_state.activeCandidate];
    }
    return _asrProvider;
  }

  /// Hides the floating overlay window if active.
  void hideOverlay() {
    _floatingOverlayService?.hideOverlay();
  }

  /// Current immutable state.
  ListeningState get state => _state;

  /// Whether this controller has been disposed.
  bool get isDisposed => _controllerDisposed;

  /// Performance Intelligence execution coordinator.
  PerformanceCoordinator? get performanceCoordinator => _performanceCoordinator;

  /// Current continuous silence duration in ms (for testing/diagnostics).
  int get continuousSilenceMs => _continuousSilenceMs;

  /// Current estimated ambient noise floor in dBFS.
  double get estimatedNoiseFloor => _estimatedNoiseFloor;

  /// Adaptive speech trigger threshold in dBFS.
  /// Dynamically tracks 6.0 dB above ambient noise floor, bounded between -32.0 and -20.0 dBFS.
  double get speechThresholdDbfs =>
      (_estimatedNoiseFloor + 6.0).clamp(-32.0, -20.0);

  /// Adaptive silence accumulation threshold in dBFS.
  /// Audio below this threshold is treated as silence / ambient room sound.
  /// Dynamically tracks 4.5 dB above ambient noise floor, bounded between -37.0 and -26.0 dBFS.
  double get silenceThresholdDbfs =>
      (_estimatedNoiseFloor + 4.5).clamp(-37.0, -26.0);

  /// Current session elapsed time in ms while actively listening.
  int get sessionElapsedMs => _sessionElapsedMs;

  /// Consecutive candidate speech frames detected.
  int get consecutiveSpeechFrames => _consecutiveSpeechFrames;

  /// Whether speech was detected in current active session.
  bool get hasSpeechOccurred => _hasSpeechOccurred;

  /// Updates state and notifies UI listeners if not disposed.
  void _emit(ListeningState newState) {
    if (_controllerDisposed) return;
    _state = newState;
    notifyListeners();
  }

  /// Starts automatic on-device wake-word monitoring:
  /// 1. Verifies/requests microphone permission.
  /// 2. Initializes local offline Sherpa-ONNX KeywordSpotter.
  /// 3. Starts hardware microphone capture.
  /// 4. Feeds raw PCM audio chunks to wake-word detector on-device.
  /// 5. Displays "Waiting to hear '<wakeWord>'..."
  Future<void> startWakeWordMonitoring({AudioConfig config = const AudioConfig()}) async {
    if (_controllerDisposed ||
        _state.isListening ||
        _state.isMonitoring ||
        _state.isSessionActive ||
        _state.isConnecting) {
      debugPrint('[ListeningController] startWakeWordMonitoring skipped (isDisposed=$_controllerDisposed, status=${_state.status})');
      return;
    }

    debugPrint('[ListeningController] startWakeWordMonitoring initiated. Checking microphone permission...');
    _emit(_state.copyWith(
      status: ListeningStatus.requestingPermission,
      clearError: true,
      canRetry: false,
    ));

    final AppPermissionStatus permStatus =
        await _permissionService.checkMicrophonePermission();

    if (!permStatus.isGranted) {
      debugPrint('[ListeningController] Microphone permission not yet granted; requesting...');
      final AppPermissionStatus requested =
          await _permissionService.requestMicrophonePermission();

      if (!requested.isGranted) {
        final bool isPermanent = requested == AppPermissionStatus.permanentlyDenied;
        debugPrint('[ListeningController] Microphone permission denied (isPermanent=$isPermanent)');
        _emit(_state.copyWith(
          status: ListeningStatus.permissionDenied,
          errorMessage: isPermanent
              ? 'Microphone permission is permanently denied. Please enable it in Settings.'
              : 'Microphone permission required.',
          canRetry: !isPermanent,
        ));
        return;
      }
    }

    try {
      debugPrint('[ListeningController] Microphone permission granted. Initializing WakeWordService...');
      if (_wakeWordService != null) {
        if (!_wakeWordService.isInitialized) {
          await _wakeWordService.initialize();
        } else {
          _wakeWordService.resume();
        }
      }

      debugPrint('[ListeningController] Starting hardware audio capture service...');
      await _audioCaptureService.start(config: config);

      _rawFrameCount = 0;
      await _rawAudioSubscription?.cancel();
      _rawAudioSubscription = _audioCaptureService.audioStream.listen(
        _onRawAudioReceived,
        onError: _onAudioError,
        cancelOnError: false,
      );

      if (_wakeWordService != null) {
        await _wakeWordSubscription?.cancel();
        _wakeWordSubscription = _wakeWordService.wakeWordStream.listen(
          _onWakeWordTriggered,
          onError: (dynamic err) => debugPrint('[ListeningController ERROR] KWS stream error: $err'),
          cancelOnError: false,
        );
      }

      final savedPhrase = _wakePhraseStorage.activeConfig;
      if (_wakeWordService != null && _wakeWordService.activeWakePhrase.id != savedPhrase.id) {
        await _wakeWordService.updateWakePhrase(savedPhrase);
      }

      _audioProcessor.start(_audioCaptureService.audioStream);
      await _chunkSubscription?.cancel();
      _chunkSubscription = _audioProcessor.chunkStream.listen(
        _onAudioChunkReceived,
        onError: _onAudioError,
        cancelOnError: false,
      );

      _emit(_state.copyWith(
        status: ListeningStatus.wakeWordMonitoring,
        clearError: true,
        canRetry: false,
        audioEnergy: 0.0,
        isSessionActive: false,
      ));
      debugPrint('[ListeningController] Status transitioned to wakeWordMonitoring ("Waiting to hear \'$wakeWordPhrase\'...")');
      if (_useGeminiLive) {
        unawaited(_geminiLiveProvider?.prefetchToken());
      }
    } on WakeWordFailure catch (e) {
      _handleFailure('Wake-word detection unavailable: ${e.message}');
    } on Failure catch (e) {
      _handleFailure(e.message);
    } catch (e) {
      _handleFailure('Wake-word detection unavailable: $e');
    }
  }

  void _pushOnsetBuffer(Uint8List pcmBytes) {
    _onsetRingBuffer.add(pcmBytes);
    if (_onsetRingBuffer.length > maxOnsetRingBufferChunks) {
      _onsetRingBuffer.removeRange(0, _onsetRingBuffer.length - maxOnsetRingBufferChunks);
    }
  }

  /// Interrupts active TTS playback and invalidates any in-flight LLM turn,
  /// then resumes or starts ASR listening promptly (barge-in preparation).
  Future<void> interruptSpeakingAndListen() async {
    if (_controllerDisposed) return;
    _activeTurnId++;
    _ttsTransitionGeneration++;
    _speechCompletionPending = false;
    _greetingPending = false;
    _isSleepingPending = false;
    _bargeInSpeechFrames = 0;

    await _ttsService.stop();
    if (_controllerDisposed) return;

    _continuousSilenceMs = 0;
    _sessionElapsedMs = 0;
    _consecutiveSpeechFrames = 0;
    _speechResumeFrames = 0;
    _hasSpeechOccurred = false;
    _hasSavedSessionTranscript = false;
    _isNewSessionSpeech = true;

    final AsrProvider? asr = _activeAsrProvider;
    if (_isSessionActive && asr != null && asr.isSessionActive) {
      asr.resumeTranscription();
      _recordingStartTime = DateTime.now();
      _startDurationTimer();
      _emit(_state.copyWith(
        status: ListeningStatus.listening,
        interimTranscript: '',
        finalTranscript: '',
        clearError: true,
        canRetry: false,
        recordingDuration: Duration.zero,
        isSessionActive: true,
      ));
    } else {
      await startListening();
    }
  }

  void _onRawAudioReceived(Uint8List pcmBytes) {
    if (_controllerDisposed) return;

    if (_state.status == ListeningStatus.wakeWordMonitoring || _ttsService.isSpeaking) {
      _pushOnsetBuffer(pcmBytes);
    }

    // Acoustic isolation: While Jarvis is speaking its response, do NOT feed speaker output to wake-word detector.
    // If enableBargeIn is true, require sustained high-energy speech above speaker bleed before interrupting.
    if (_ttsService.isSpeaking) {
      if (enableBargeIn && pcmBytes.length >= 2) {
        final double dbfs = AudioStreamProcessor.computeDbfs(
          AudioStreamProcessor.computeRms(pcmBytes),
        );
        if (dbfs >= -20.0) {
          _bargeInSpeechFrames++;
          if (_bargeInSpeechFrames >= 3) {
            _bargeInSpeechFrames = 0;
            unawaited(interruptSpeakingAndListen());
          }
        } else {
          _bargeInSpeechFrames = 0;
        }
      }
      return;
    }

    _rawFrameCount++;
    if (_rawFrameCount <= 5 || _rawFrameCount % 20 == 0) {
      debugPrint('[ListeningController] Raw PCM chunk #$_rawFrameCount: ${pcmBytes.length} bytes, status=${_state.status}');
    }
    if (_state.status == ListeningStatus.wakeWordMonitoring || _state.status == ListeningStatus.sleeping) {
      _wakeWordService?.processAudio(pcmBytes);
    }
  }

  void _onWakeWordTriggered(String keyword) {
    if (_controllerDisposed ||
        (_state.status != ListeningStatus.wakeWordMonitoring &&
            _state.status != ListeningStatus.sleeping)) {
      debugPrint('[ListeningController] Wake word trigger ignored (disposed=$_controllerDisposed, status=${_state.status})');
      return;
    }

    _proceedWithWakeUp(keyword);
  }

  /// Initiates Jarvis waking sequence: speaks audible greeting, keeps floating overlay open,
  /// and starts continuous listening.
  void _proceedWithWakeUp(String keyword) async {
    final AsrProvider? asr = _activeAsrProvider;
    if (!_useGeminiLive && asr is AssemblyAiStreamingAsrProvider && asr.isConcurrencyBackoffActive) {
      final int remaining = asr.concurrencyBackoffUntil!.difference(DateTime.now()).inSeconds + 1;
      debugPrint('[ListeningController] Wake word trigger rejected: AssemblyAI concurrency cooldown active (${remaining}s remaining).');
      _emit(_state.copyWith(
        status: ListeningStatus.error,
        errorMessage: 'Too many concurrent sessions. Cooldown active (${remaining}s remaining).',
        canRetry: false,
      ));
      return;
    }

    debugPrint('[ListeningController] *** KEYWORD DETECTED: $keyword *** (Wake word "$keyword" detected)');

    // Pause wake-word detector synchronously before async TTS/session transitions to prevent duplicate wakes
    _wakeWordService?.pause();
    _wakeWordService?.reset();

    _emit(_state.copyWith(
      status: ListeningStatus.wakeWordDetected,
      audioEnergy: 0.0,
      interimTranscript: '',
      isSessionActive: true,
    ));

    if (isolateWakeWordOnly) {
      _emit(_state.copyWith(
        status: ListeningStatus.wakeWordDetected,
        interimTranscript: 'Wake word detected: "$keyword"',
        audioEnergy: 0.0,
        isSessionActive: false,
      ));
      _wakeWordCooldownTimer?.cancel();
      _wakeWordCooldownTimer = Timer(const Duration(seconds: 2), () {
        if (!_controllerDisposed && _state.status == ListeningStatus.wakeWordDetected) {
          debugPrint('[ListeningController] Returning to standby monitoring ("Waiting to hear \'$wakeWordPhrase\'...").');
          _emit(_state.copyWith(
            status: ListeningStatus.wakeWordMonitoring,
            audioEnergy: 0.0,
            isSessionActive: false,
          ));
        }
      });
      return;
    }

    final bool shouldGreet = speakGreeting && enableContinuousSession && _performanceCoordinator != null;

    if (shouldGreet) {
      _isSessionActive = true;
      _turnCount = 0;
      _contextTracker.startNewSession();
      _isOverlayShowingResponse = false;
      _speechCompletionPending = false;
      _isSleepingPending = false;
      await _ttsService.stop();

      _emit(_state.copyWith(
        status: ListeningStatus.waking,
        isSessionActive: true,
        conversationTurnCount: 0,
        audioEnergy: 0.0,
        interimTranscript: '',
      ));

      if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
        _floatingOverlayService?.showOverlay();
        _floatingOverlayService?.updateOverlay(status: 'waking', transcript: 'Hello! How can I help you?');
      }

      _wakeWordService?.pause();
      _wakeWordService?.reset();

      // Spoken Greeting
      const String greetingText = 'Hello! How can I help you?';
      _greetingPending = true;
      _speechCompletionPending = true;
      await _ttsService.speak(greetingText);
    } else {
      _isSessionActive = enableContinuousSession && _performanceCoordinator != null;
      _turnCount = 0;
      if (_isSessionActive) {
        _contextTracker.startNewSession();
      }
      _isOverlayShowingResponse = false;
      _speechCompletionPending = false;
      _isSleepingPending = false;
      await _ttsService.stop();

      _wakeWordService?.pause();
      _wakeWordService?.reset();

      if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
        _floatingOverlayService?.showOverlay();
        _floatingOverlayService?.updateOverlay(status: 'connecting', transcript: 'Connecting...');
      }

      final bool audioReady = await _ensureActiveAudioPipeline();
      if (audioReady && !_controllerDisposed) {
        await _startAsrSession();
      }
    }
  }

  /// Updates the active wake phrase in storage and reconfigures the offline detector.
  Future<void> updateWakePhrase(WakePhraseConfig newPhrase) async {
    await _wakePhraseStorage.saveConfig(newPhrase);
    if (_wakeWordService != null) {
      await _wakeWordService.updateWakePhrase(newPhrase);
    }
    notifyListeners();
  }

  /// Pauses wake-word monitoring while wake word screen is open.
  void pauseWakeWordMonitoring() {
    debugPrint('[ListeningController] pauseWakeWordMonitoring() called.');
    _wakeWordService?.pause();
    _wakeWordService?.reset();
  }

  /// Resumes wake-word monitoring after wake word screen closes.
  Future<void> resumeWakeWordMonitoring() async {
    debugPrint('[ListeningController] resumeWakeWordMonitoring() called.');
    final savedPhrase = await _wakePhraseStorage.loadConfig(reload: true);
    if (_wakeWordService != null && _wakeWordService.activeWakePhrase.id != savedPhrase.id) {
      await _wakeWordService.updateWakePhrase(savedPhrase);
    }
    _wakeWordService?.resume();
    notifyListeners();
  }

  void _cancelInactivitySleepTimer() {
    _inactivitySleepTimer?.cancel();
    _inactivitySleepTimer = null;
  }

  void _startOrResetInactivitySleepTimer() {
    _cancelInactivitySleepTimer();
    if (_controllerDisposed ||
        !_useGeminiLive ||
        !_isSessionActive ||
        _isSleepingPending ||
        _awaitingGeminiToolResponse) {
      return;
    }
    _inactivitySleepTimer = Timer(
      Duration(milliseconds: noSpeechTimeoutMs),
      () => _onGeminiInactivityTimeout(allowDefer: true),
    );
  }

  void _onGeminiInactivityTimeout({required bool allowDefer}) {
    if (_controllerDisposed ||
        !_isSessionActive ||
        _isSleepingPending ||
        _awaitingGeminiToolResponse) {
      return;
    }
    if (_state.status != ListeningStatus.listening &&
        _state.status != ListeningStatus.awaitingConfirmation) {
      return;
    }
    // The user already spoke this turn and Gemini has not finished answering yet.
    // Give a slow reply one extra grace period instead of sleeping mid-answer.
    if (allowDefer &&
        (_lastGeminiInputTranscript.trim().isNotEmpty ||
            _pendingGeminiUserTurn.trim().isNotEmpty)) {
      _inactivitySleepTimer = Timer(
        const Duration(seconds: 20),
        () => _onGeminiInactivityTimeout(allowDefer: false),
      );
      return;
    }
    debugPrint(
      '[ListeningController] No speech detected for ${noSpeechTimeoutMs}ms in Gemini Live. Going to sleep.',
    );
    unawaited(goToSleep(farewell: 'Going to sleep'));
  }

  /// Explicitly terminates the active conversational session and puts Jarvis to sleep.
  Future<void> goToSleep({String farewell = 'Going to sleep'}) async {
    debugPrint('[ListeningController] goToSleep() invoked with farewell: "$farewell"');
    _cancelInactivitySleepTimer();
    _isSessionActive = false;
    _isSleepingPending = true;
    _speechCompletionPending = true;
    _contextTracker.endSession();
    _performanceCoordinator?.toolOrchestrator?.ledger.clear();

    _stopDurationTimer();
    _turnDebounceTimer?.cancel();
    _turnDebounceTimer = null;
    _continuationTimer?.cancel();
    _continuationTimer = null;

    // Immediately stop active listening and audio processing (Req 4)
    try {
      if (_useGeminiLive) {
        await _liveEventSub?.cancel();
        _liveEventSub = null;
        await _liveAudioErrorSub?.cancel();
        _liveAudioErrorSub = null;
        await _liveAudioPlayer?.stopAndFlush();
        await _geminiLiveProvider?.disconnect();
      }
      final AsrProvider? asr = _activeAsrProvider;
      if (asr != null) {
        await asr.stopTranscription();
      }
      _audioProcessor.cancel();
    } catch (_) {}

    _emit(_state.copyWith(
      status: ListeningStatus.returningToSleep,
      isSessionActive: false,
      finalTranscript: farewell,
      interimTranscript: '',
    ));

    // Keep floating overlay active with farewell text while TTS speaks (Req 2)
    if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
      _floatingOverlayService?.updateOverlay(status: 'returningToSleep', transcript: farewell, isFinal: true);
    }

    // Play TTS acknowledgment (Req 1 & 2)
    await _ttsService.speak(farewell);

    // If TTS completed synchronously or is not actively speaking (e.g. test environment or silent TTS),
    // terminate session immediately so we do not hang.
    if (!_ttsService.isSpeaking && _isSleepingPending) {
      _isSleepingPending = false;
      _speechCompletionPending = false;
      await _terminateSession(restoreStandby: true);
    }
  }

  /// Manually starts cloud ASR listening (via microphone button tap).
  Future<void> startManualListening({AudioConfig config = const AudioConfig()}) async {
    if (_controllerDisposed || _state.isListening || _state.isConnecting || _isStartingAsrSession) return;

    final AsrProvider? asr = _activeAsrProvider;
    if (!_useGeminiLive && asr is AssemblyAiStreamingAsrProvider && asr.isConcurrencyBackoffActive) {
      final int remaining = asr.concurrencyBackoffUntil!.difference(DateTime.now()).inSeconds + 1;
      debugPrint('[ListeningController] startManualListening rejected: AssemblyAI concurrency cooldown active (${remaining}s remaining).');
      _emit(_state.copyWith(
        status: ListeningStatus.error,
        errorMessage: 'Too many concurrent sessions. Cooldown active (${remaining}s remaining).',
        canRetry: false,
      ));
      return;
    }

    debugPrint('[ListeningController] startManualListening() invoked via manual mic button tap.');
    await _ttsService.stop();
    _isSessionActive = enableContinuousSession && _performanceCoordinator != null;
    if (_isSessionActive) {
      _contextTracker.startNewSession();
    }
    if (isEffectivelyInBackground) {
      _floatingOverlayService?.showOverlay();
      _floatingOverlayService?.updateOverlay(status: 'listening', transcript: 'Listening...');
    }
    _emit(_state.copyWith(
      interimTranscript: '',
      finalTranscript: '',
      clearActionResult: true,
      isSessionActive: _isSessionActive,
    ));
    if (!_audioCaptureService.status.isRecording) {
      await startListening(config: config);
    } else {
      _wakeWordService?.pause();
      _wakeWordService?.reset();
      final bool audioReady = await _ensureActiveAudioPipeline(config: config);
      if (audioReady && !_controllerDisposed) {
        await _startAsrSession();
      }
    }
  }

  /// Ensures microphone permission, single AudioCaptureService stream, AudioStreamProcessor,
  /// and `_chunkSubscription` are all active before starting Gemini Live / Cloud ASR.
  Future<bool> _ensureActiveAudioPipeline({AudioConfig config = const AudioConfig()}) async {
    if (_controllerDisposed) return false;

    final AppPermissionStatus permStatus =
        await _permissionService.checkMicrophonePermission();
    if (!permStatus.isGranted) {
      final String msg = permStatus == AppPermissionStatus.permanentlyDenied
          ? 'Microphone permission is permanently denied. Please enable it in Settings.'
          : 'Microphone permission required.';
      debugPrint('[ListeningController ERROR] Audio pipeline blocked: $msg');
      _isSessionActive = false;
      _emit(_state.copyWith(
        status: ListeningStatus.permissionDenied,
        errorMessage: msg,
        canRetry: permStatus != AppPermissionStatus.permanentlyDenied,
        isSessionActive: false,
      ));
      if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
        _floatingOverlayService?.updateOverlay(status: 'error', transcript: msg);
      }
      return false;
    }

    try {
      if (!_audioCaptureService.status.isRecording) {
        debugPrint('[ListeningController] Starting AudioCaptureService for active conversation...');
        await _audioCaptureService.start(config: config);
      }
      if (!_audioCaptureService.status.isRecording) {
        throw const AudioCaptureFailure('Microphone capture did not enter recording state.');
      }

      if (_rawAudioSubscription == null) {
        _rawAudioSubscription = _audioCaptureService.audioStream.listen(
          _onRawAudioReceived,
          onError: _onAudioError,
          cancelOnError: false,
        );
      }

      _audioProcessor.cancel();
      _audioProcessor.start(_audioCaptureService.audioStream);

      await _chunkSubscription?.cancel();
      _chunkSubscription = _audioProcessor.chunkStream.listen(
        _onAudioChunkReceived,
        onError: _onAudioError,
        cancelOnError: false,
      );
      debugPrint('[ListeningController] Full microphone capture & chunk subscription active.');
      return true;
    } catch (e) {
      debugPrint('[ListeningController ERROR] _ensureActiveAudioPipeline failed: $e');
      _handleFailure('Failed to start microphone capture: $e');
      return false;
    }
  }

  /// Starts direct listening session (used by manual trigger and Phase 1 tests).
  Future<void> startListening({AudioConfig config = const AudioConfig()}) async {
    if (_controllerDisposed || _state.isListening || _state.isConnecting || _isStartingAsrSession) return;

    _activeTurnId++;
    _ttsTransitionGeneration++;
    _wakeWordService?.pause();
    _wakeWordService?.reset();
    await _ttsService.stop();
    if (_controllerDisposed) return;
    _emit(_state.copyWith(
      status: ListeningStatus.requestingPermission,
      clearError: true,
      canRetry: false,
    ));

    final AppPermissionStatus permStatus =
        await _permissionService.checkMicrophonePermission();

    if (!permStatus.isGranted) {
      final AppPermissionStatus requested =
          await _permissionService.requestMicrophonePermission();

      if (!requested.isGranted) {
        final bool isPermanent = requested == AppPermissionStatus.permanentlyDenied;
        _emit(_state.copyWith(
          status: ListeningStatus.permissionDenied,
          errorMessage: isPermanent
              ? 'Microphone permission is permanently denied. Please enable it in Settings.'
              : 'Microphone permission required.',
          canRetry: !isPermanent,
        ));
        return;
      }
    }

    try {
      if (_wakeWordService != null && !_wakeWordService.isInitialized) {
        await _wakeWordService.initialize();
      }

      _audioProcessor.start(_audioCaptureService.audioStream);

      await _chunkSubscription?.cancel();
      _chunkSubscription = _audioProcessor.chunkStream.listen(
        _onAudioChunkReceived,
        onError: _onAudioError,
        cancelOnError: false,
      );

      await _audioCaptureService.start(config: config);

      await _rawAudioSubscription?.cancel();
      _rawAudioSubscription = _audioCaptureService.audioStream.listen(
        _onRawAudioReceived,
        onError: _onAudioError,
        cancelOnError: false,
      );

      if (_wakeWordService != null) {
        await _wakeWordSubscription?.cancel();
        _wakeWordSubscription = _wakeWordService.wakeWordStream.listen(
          _onWakeWordTriggered,
          onError: (dynamic err) => debugPrint('[ListeningController ERROR] KWS stream error: $err'),
          cancelOnError: false,
        );
      }

      await _startAsrSession();
    } on Failure catch (e) {
      _handleFailure(e.message);
    } catch (e) {
      _handleFailure('Failed to start audio recording: $e');
    }
  }

  Future<void> _startAsrSession({bool skipGeminiLiveOnce = false}) async {
    if (_controllerDisposed) return;
    if (_isStartingAsrSession) {
      debugPrint('[ListeningController] _startAsrSession() already in progress; skipping duplicate call.');
      return;
    }
    _isStartingAsrSession = true;

    try {
      if (_chunkSubscription == null || !_audioCaptureService.status.isRecording) {
        final bool pipelineReady = await _ensureActiveAudioPipeline();
        if (!pipelineReady || _controllerDisposed) {
          return;
        }
      }
      if (!skipGeminiLiveOnce && _useGeminiLive && _geminiLiveProvider != null) {
        await _startGeminiLiveSession();
        return;
      }

      final AsrProvider? asr = _activeAsrProvider;

      // If an existing session is warm and active, reuse it immediately without reconnecting
      if (asr != null && asr.isSessionActive) {
        debugPrint('[ListeningController] _startAsrSession: Active session already present. Resuming streaming...');
        asr.resumeTranscription();
        _continuousSilenceMs = 0;
        _sessionElapsedMs = 0;
        _consecutiveSpeechFrames = 0;
        _speechResumeFrames = 0;
        _hasSpeechOccurred = false;
        _recentDbfs.clear();
        _hasSavedSessionTranscript = false;
        _isNewSessionSpeech = true;
        _recordingStartTime = DateTime.now();
        _startDurationTimer();
        _emit(_state.copyWith(
          status: ListeningStatus.listening,
          interimTranscript: '',
          clearError: true,
          canRetry: false,
          recordingDuration: Duration.zero,
          isSessionActive: _isSessionActive,
        ));
        return;
      }

      // Ensure any active ASR session is properly terminated before starting a new one
      if (asr != null) {
        if (_transcriptionSubscription != null || _state.isListening || _state.isConnecting) {
          debugPrint('[ListeningController] Ensuring prior ASR session is closed before starting new turn...');
          await _transcriptionSubscription?.cancel();
          _transcriptionSubscription = null;
          try {
            await asr.stopTranscription();
          } catch (e) {
            debugPrint('[ListeningController] Warning during prior ASR stop: $e');
          }
        }
      }

      _continuousSilenceMs = 0;
      _sessionElapsedMs = 0;
      _consecutiveSpeechFrames = 0;
      _speechResumeFrames = 0;
      _hasSpeechOccurred = false;
      _recentDbfs.clear();
      _hasSavedSessionTranscript = false;
      _isNewSessionSpeech = true;

      _audioProcessor.cancel();
      _audioProcessor.start(_audioCaptureService.audioStream);

      _emit(_state.copyWith(
        status: ListeningStatus.connecting,
        interimTranscript: '',
        clearError: true,
        canRetry: false,
        isSessionActive: _isSessionActive,
      ));

      debugPrint('[ListeningController] _startAsrSession() starting Cloud ASR streaming (${_state.activeCandidate.displayName})...');
      if (asr != null) {
        await _transcriptionSubscription?.cancel();
        try {
          _transcriptionSubscription = asr
              .startTranscription(_audioProcessor.chunkStream)
              .listen(
                _onTranscriptionReceived,
                onError: _onTranscriptionError,
                cancelOnError: false,
              );
          debugPrint('[ListeningController] Cloud ASR transcription stream connected.');
        } on AsrConcurrencyFailure catch (e) {
          debugPrint('[ListeningController] Concurrency limit on start: ${e.message}');
          _handleConcurrencyFailure(e);
          return;
        } on UnintegratedProviderException catch (e) {
          debugPrint('Notice: ${e.message} (Evaluation mode)');
        } catch (e) {
          final String str = e.toString();
          if (str.toLowerCase().contains('concurrent') ||
              str.toLowerCase().contains('concurrency') ||
              str.toLowerCase().contains('too many') ||
              str.toLowerCase().contains('1008')) {
            _handleConcurrencyFailure(AsrConcurrencyFailure(str));
            return;
          }
          _handleFailure('ASR connection error: $e');
          return;
        }
      }

      _recordingStartTime = DateTime.now();
      _startDurationTimer();

      _emit(_state.copyWith(
        status: ListeningStatus.listening,
        interimTranscript: '',
        clearError: true,
        canRetry: false,
        recordingDuration: Duration.zero,
        isSessionActive: _isSessionActive,
      ));
      if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
        _floatingOverlayService?.updateOverlay(status: 'listening', transcript: 'Listening...');
      }
      debugPrint(
        '[ListeningController] State transitioned to listening. '
        '(Initial NF: ${_estimatedNoiseFloor.toStringAsFixed(1)} dB, '
        'ThSpeech: ${speechThresholdDbfs.toStringAsFixed(1)} dB, '
        'ThSilence: ${silenceThresholdDbfs.toStringAsFixed(1)} dB, '
        'sessionActive: $_isSessionActive)',
      );
    } finally {
      _isStartingAsrSession = false;
    }
  }

  Future<void> _startGeminiLiveSession() async {
    final GeminiLiveVoiceProvider? live = _geminiLiveProvider;
    if (live == null) return;

    _isSessionActive = true;
    _geminiGateHangoverFrames = 0;
    _geminiBargeInFrames = 0;
    _inFlightGeminiToolCallIds.clear();
    _geminiToolRoundsThisTurn = 0;
    _emit(_state.copyWith(
      status: ListeningStatus.connecting,
      interimTranscript: 'Connecting to CALIO...',
      finalTranscript: '',
      clearError: true,
      clearActionResult: true,
      canRetry: false,
      isSessionActive: true,
    ));
    if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
      _floatingOverlayService?.updateOverlay(status: 'connecting', transcript: 'Connecting...');
    }

    // Build personalized system instruction with persistent user memory & local device time
    String systemPrompt = live.systemInstruction;
    try {
      final PersistentMemoryService? memService =
          _performanceCoordinator?.persistentMemoryService;
      if (memService != null) {
        final List<String> memories = await memService.getMemories(forceRefresh: false);
        unawaited(memService.getMemories(forceRefresh: true).catchError((_) => <String>[]));
        if (memories.isNotEmpty) {
          systemPrompt =
              '$systemPrompt\n\n[USER PERSISTENT MEMORY]\n${memories.map((m) => '- $m').join('\n')}';
        }
      }
      final DateTime nowLocal = DateTime.now();
      const List<String> weekdays = <String>[
        'Monday',
        'Tuesday',
        'Wednesday',
        'Thursday',
        'Friday',
        'Saturday',
        'Sunday',
      ];
      final String dayName = weekdays[(nowLocal.weekday - 1).clamp(0, 6)];
      final String dateStr =
          '${nowLocal.year.toString().padLeft(4, '0')}-${nowLocal.month.toString().padLeft(2, '0')}-${nowLocal.day.toString().padLeft(2, '0')}';
      final String timeStr =
          '${nowLocal.hour.toString().padLeft(2, '0')}:${nowLocal.minute.toString().padLeft(2, '0')}';
      systemPrompt =
          '$systemPrompt\n\n[CURRENT DEVICE TIME]\n$dateStr ($dayName) $timeStr (${nowLocal.timeZoneName}, ${nowLocal.toIso8601String()})';
      if (_recentGeminiTurns.isEmpty && _conversationService != null) {
        final List<ConversationItem> saved = await _conversationService.loadConversations();
        final Iterable<ConversationItem> completed = saved
            .where((ConversationItem c) =>
                c.text.trim().isNotEmpty && (c.actionSummary ?? '').trim().isNotEmpty)
            .take(_maxRecentGeminiTurns)
            .toList()
            .reversed;
        for (final ConversationItem c in completed) {
          _recentGeminiTurns.add((user: c.text.trim(), assistant: c.actionSummary!.trim()));
        }
      }
      if (_recentGeminiTurns.isNotEmpty) {
        final String historyBlock = _recentGeminiTurns
            .map((({String user, String assistant}) t) => 'User: ${t.user}\nAssistant: ${t.assistant}')
            .join('\n');
        systemPrompt = '$systemPrompt\n\n[RECENT CONVERSATION CONTEXT]\n$historyBlock';
      }
    } catch (e) {
      debugPrint('[ListeningController] Failed to load memory context for Gemini Live: $e');
    }

    // The backend locks the static system prompt into the ephemeral token, so a client-sent
    // system instruction may be ignored. Memory, device time and recent turns are therefore
    // also delivered as a non-generating context message once the session is ready.
    final String dynamicLiveContext = systemPrompt.startsWith(live.systemInstruction)
        ? systemPrompt.substring(live.systemInstruction.length).trim()
        : '';
    bool dynamicLiveContextSent = false;

    await _liveAudioPlayer?.start();
    await _liveAudioErrorSub?.cancel();
    if (_liveAudioPlayer is MethodChannelLiveAudioPlayerService) {
      _liveAudioErrorSub = _liveAudioPlayer.errors.listen((String errMsg) {
        debugPrint('[ListeningController] LiveAudioPlayer error: $errMsg');
      });
    }
    await _liveEventSub?.cancel();
    _liveEventSub = live.events.listen((GeminiLiveEvent event) {
      if (_controllerDisposed) return;
      switch (event.type) {
        case GeminiLiveEventType.setupComplete:
          if (dynamicLiveContext.isNotEmpty && !dynamicLiveContextSent) {
            dynamicLiveContextSent = true;
            live.sendContextUpdate(
              '[SESSION CONTEXT - background information only, do not reply to this message]\n$dynamicLiveContext',
              turnComplete: false,
            );
          }
          _recordingStartTime = DateTime.now();
          _startDurationTimer();
          _lastGeminiInputTranscript = '';
          _pendingGeminiUserTurn = '';
          _lastGeminiOutputTranscript = '';
          _lastGeminiSourceSummary = '';
          _awaitingGeminiToolResponse = false;
          _geminiPostSpeakGuardUntil = null;
          _geminiToolWatchdogTimer?.cancel();
          _geminiToolWatchdogTimer = null;
          final bool keepConfirm = _pendingGeminiConfirmation != null &&
              !_pendingGeminiConfirmation!.isExpired;
          _emit(_state.copyWith(
            status: keepConfirm
                ? ListeningStatus.awaitingConfirmation
                : ListeningStatus.listening,
            interimTranscript: '',
            clearError: true,
            isSessionActive: true,
          ));
          _geminiSpeechOnsetFrames = 0;
          _startOrResetInactivitySleepTimer();
          if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
            _floatingOverlayService?.updateOverlay(
              status: 'listening',
              transcript: keepConfirm ? _pendingGeminiConfirmation!.prompt : 'Listening...',
            );
          }
          break;
        case GeminiLiveEventType.audioOutput:
          _cancelInactivitySleepTimer();
          _geminiToolWatchdogTimer?.cancel();
          _geminiToolWatchdogTimer = null;
          _geminiPostSpeakGuardUntil = null;
          final Uint8List? pcm = event.audioBytes;
          if (pcm != null && pcm.isNotEmpty) {
            unawaited(_liveAudioPlayer?.writePcm(pcm));
            if (_state.status != ListeningStatus.speaking) {
              _emit(_state.copyWith(
                status: ListeningStatus.speaking,
                isSessionActive: true,
              ));
              if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
                _floatingOverlayService?.updateOverlay(
                  status: 'speaking',
                  transcript: 'Speaking response...',
                );
              }
            }
          }
          break;
        case GeminiLiveEventType.inputTranscript:
          final String text = event.text ?? '';
          if (text.isNotEmpty) {
            _startOrResetInactivitySleepTimer();
            final bool newUserTurn = _lastGeminiInputTranscript.isEmpty;
            if (newUserTurn) {
              _lastGeminiOutputTranscript = '';
              _lastGeminiSourceSummary = '';
              _awaitingGeminiToolResponse = false;
              _geminiSearchCalledThisTurn = false;
              _autoSearchInFlightThisTurn = false;
            }
            _lastGeminiInputTranscript = '$_lastGeminiInputTranscript$text';
            _pendingGeminiUserTurn = _lastGeminiInputTranscript;
            final String updatedInterim = '${_state.interimTranscript}$text';
            _emit(_state.copyWith(
              interimTranscript: updatedInterim,
              finalTranscript: _lastGeminiInputTranscript,
              clearActionResult: newUserTurn,
            ));
            if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
              _floatingOverlayService?.updateOverlay(
                transcript: updatedInterim,
                isFinal: false,
                energy: _state.audioEnergy,
              );
            }
          }
          break;
        case GeminiLiveEventType.outputTranscript:
          final String text = event.text ?? '';
          if (text.isNotEmpty) {
            if (!_geminiSearchCalledThisTurn &&
                !_autoSearchInFlightThisTurn &&
                !_awaitingGeminiToolResponse &&
                _pendingGeminiUserTurn.trim().isNotEmpty) {
              unawaited(evaluateAndRunDeterministicSearchIfNeeded(live));
            }
            _lastGeminiOutputTranscript = '$_lastGeminiOutputTranscript$text';
            _emit(_state.copyWith(
              latestActionResult: ActionExecutionResult(
                status: ActionExecutionStatus.success,
                message: _lastGeminiSourceSummary.isNotEmpty
                    ? 'Sources:\n$_lastGeminiSourceSummary'
                    : _lastGeminiOutputTranscript,
                speechResponse: _lastGeminiOutputTranscript,
              ),
            ));
            if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
              _floatingOverlayService?.updateOverlay(
                transcript: _lastGeminiOutputTranscript,
                isFinal: true,
                status: 'speaking',
              );
            }
          }
          break;
        case GeminiLiveEventType.toolCall:
          final List<GeminiLiveToolCall>? calls = event.toolCalls;
          if (calls != null && calls.isNotEmpty) {
            _cancelInactivitySleepTimer();
            _awaitingGeminiToolResponse = true;
            if (_pendingGeminiUserTurn.trim().isEmpty &&
                _lastGeminiInputTranscript.trim().isNotEmpty) {
              _pendingGeminiUserTurn = _lastGeminiInputTranscript;
            }
            unawaited(_handleGeminiLiveToolCalls(live, calls));
          }
          break;
        case GeminiLiveEventType.interrupted:
          _geminiToolRoundsThisTurn = 0;
          _lastGeminiInputTranscript = '';
          _pendingGeminiUserTurn = '';
          _lastGeminiOutputTranscript = '';
          _awaitingGeminiToolResponse = false;
          _geminiSearchCalledThisTurn = false;
          _autoSearchInFlightThisTurn = false;
          _geminiPostSpeakGuardUntil = null;
          _geminiToolWatchdogTimer?.cancel();
          _geminiToolWatchdogTimer = null;
          unawaited(_liveAudioPlayer?.stopAndFlush());
          final bool keepAwaitingConfirm =
              _pendingGeminiConfirmation != null &&
              !_pendingGeminiConfirmation!.isExpired;
          _emit(_state.copyWith(
            status: keepAwaitingConfirm
                ? ListeningStatus.awaitingConfirmation
                : ListeningStatus.listening,
            interimTranscript: '',
            isSessionActive: true,
          ));
          _geminiSpeechOnsetFrames = 0;
          _startOrResetInactivitySleepTimer();
          if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
            _floatingOverlayService?.updateOverlay(
              status: 'listening',
              transcript: 'Listening...',
            );
          }
          break;
        case GeminiLiveEventType.turnComplete:
          final String completedUser = (_pendingGeminiUserTurn.trim().isNotEmpty
                  ? _pendingGeminiUserTurn
                  : _lastGeminiInputTranscript)
              .trim();
          final String completedAssistant = _lastGeminiOutputTranscript.trim();
          final bool isIntermediateToolTurn =
              _awaitingGeminiToolResponse && completedAssistant.isEmpty;

          if (isIntermediateToolTurn) {
            debugPrint(
              '[ListeningController][DIAG] Intermediate tool turnComplete | preserving user="$completedUser"',
            );
            _lastGeminiInputTranscript = '';
            break;
          }

          final bool wasSpeaking = _state.status == ListeningStatus.speaking;
          _geminiToolRoundsThisTurn = 0;
          _awaitingGeminiToolResponse = false;
          _geminiSearchCalledThisTurn = false;
          _autoSearchInFlightThisTurn = false;
          _geminiToolWatchdogTimer?.cancel();
          _geminiToolWatchdogTimer = null;
          if (wasSpeaking) {
            _geminiPostSpeakGuardUntil =
                DateTime.now().add(const Duration(milliseconds: 550));
          }
          if (completedUser.isNotEmpty || completedAssistant.isNotEmpty) {
            debugPrint(
              '[ListeningController][DIAG] Turn complete | user="$completedUser" | assistant="$completedAssistant"',
            );
            if (completedUser.isNotEmpty && completedAssistant.isNotEmpty) {
              final bool isDuplicate = _recentGeminiTurns.isNotEmpty &&
                  _recentGeminiTurns.last.user == completedUser &&
                  _recentGeminiTurns.last.assistant == completedAssistant;
              if (!isDuplicate) {
                _recentGeminiTurns.add((user: completedUser, assistant: completedAssistant));
                while (_recentGeminiTurns.length > _maxRecentGeminiTurns) {
                  _recentGeminiTurns.removeAt(0);
                }
                unawaited(_persistGeminiTurnToConversationService(
                  completedUser,
                  completedAssistant,
                ));
              }
            }
          }
          _lastGeminiInputTranscript = '';
          _pendingGeminiUserTurn = '';
          _lastGeminiOutputTranscript = '';
          final bool pendingActive =
              _pendingGeminiConfirmation != null &&
              !_pendingGeminiConfirmation!.isExpired;
          _emit(_state.copyWith(
            status: pendingActive
                ? ListeningStatus.awaitingConfirmation
                : ListeningStatus.listening,
            interimTranscript: '',
            finalTranscript: completedUser.isNotEmpty ? completedUser : _state.finalTranscript,
            isSessionActive: true,
          ));
          _geminiSpeechOnsetFrames = 0;
          _startOrResetInactivitySleepTimer();
          if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
            _floatingOverlayService?.updateOverlay(
              status: 'listening',
              transcript: pendingActive
                  ? _pendingGeminiConfirmation!.prompt
                  : (completedAssistant.isNotEmpty ? completedAssistant : 'Listening...'),
              isFinal: completedAssistant.isNotEmpty,
            );
          }
          break;
        case GeminiLiveEventType.error:
          _cancelInactivitySleepTimer();
          _geminiToolWatchdogTimer?.cancel();
          _geminiToolWatchdogTimer = null;
          _geminiPostSpeakGuardUntil = null;
          unawaited(_liveAudioPlayer?.stopAndFlush());
          _handleFailure(event.text ?? 'CALIO error');
          break;
      }
    });

    try {
      await live.connect(systemInstructionOverride: systemPrompt);
    } catch (e) {
      if (_asrProvider != null && _performanceCoordinator != null && !_controllerDisposed) {
        debugPrint('[ListeningController] Gemini Live connect failed ($e); falling back to Classic ASR + Groq for this turn.');
        unawaited(_liveAudioPlayer?.stopAndFlush());
        await _liveEventSub?.cancel();
        _liveEventSub = null;
        _isStartingAsrSession = false;
        await _startAsrSession(skipGeminiLiveOnce: true);
        return;
      }
      _handleFailure('CALIO connection failed: $e');
    }
  }

  Future<void> _persistGeminiTurnToConversationService(
    String userText,
    String assistantText,
  ) async {
    final ConversationService? conv = _conversationService;
    if (conv == null || _controllerDisposed) return;
    try {
      await conv.addConversation(userText);
      await conv.updateLatestAction(
        actionStatus: 'success',
        actionSummary: assistantText,
      );
    } catch (e) {
      debugPrint('[ListeningController] Failed to persist Gemini Live turn: $e');
    }
  }

  Future<void> _handleGeminiLiveToolCalls(
    GeminiLiveVoiceProvider live,
    List<GeminiLiveToolCall> calls,
  ) async {
    if (_controllerDisposed || !live.isActive) return;

    _geminiToolRoundsThisTurn++;
    if (_geminiToolRoundsThisTurn > _maxGeminiToolRoundsPerTurn) {
      final List<Map<String, dynamic>> capped = calls
          .map((GeminiLiveToolCall c) => <String, dynamic>{
                'id': c.id,
                'name': c.name,
                'response': <String, dynamic>{
                  'error': 'Maximum tool-calling rounds reached for this turn. Summarize what you have so far.',
                },
              })
          .toList();
      live.sendToolResponses(capped);
      return;
    }

    _emit(_state.copyWith(status: ListeningStatus.executing, isSessionActive: true));

    final CapabilityRegistry? registry =
        _performanceCoordinator?.toolOrchestrator?.capabilityRegistry;
    final List<Map<String, dynamic>> responses = <Map<String, dynamic>>[];
    bool placedPhoneCall = false;

    for (final GeminiLiveToolCall call in calls) {
      if (call.id.isNotEmpty && _inFlightGeminiToolCallIds.contains(call.id)) {
        responses.add(<String, dynamic>{
          'id': call.id,
          'name': call.name,
          'response': <String, dynamic>{'status': 'duplicate_ignored'},
        });
        continue;
      }
      if (call.id.isNotEmpty) {
        _inFlightGeminiToolCallIds.add(call.id);
      }

      try {
        if (registry == null) {
          responses.add(<String, dynamic>{
            'id': call.id,
            'name': call.name,
            'response': <String, dynamic>{
              'success': false,
              'error': 'Capability registry unavailable.',
            },
          });
          continue;
        }

        final ToolDefinition? toolDef = registry.getTool(call.name);
        if (toolDef == null) {
          responses.add(<String, dynamic>{
            'id': call.id,
            'name': call.name,
            'response': <String, dynamic>{
              'success': false,
              'error': 'Unknown tool: ${call.name}',
            },
          });
          continue;
        }

        // Centralized Android runtime permission enforcement for EVERY permission-gated tool
        final Map<String, dynamic>? permFailure = await _ensureToolPermissions(toolDef, call.args);
        if (permFailure != null) {
          responses.add(<String, dynamic>{
            'id': call.id,
            'name': call.name,
            'response': permFailure,
          });
          continue;
        }

        // Confirmation gate for sensitive/destructive tools (aliases resolved via toolDef.name)
        bool confirmed = call.args['confirmation'] == true;
        final String actionArg = (call.args['action'] ?? '').toString().toLowerCase().trim();
        final bool needsConfirmation = ConfirmationGate.isConfirmationRequired(
          toolName: toolDef.name,
          arguments: call.args,
        );

        final _PendingGeminiConfirmation? pending = _pendingGeminiConfirmation;
        if (needsConfirmation && !confirmed && pending != null && !pending.isExpired) {
          final String latestTranscript = _lastGeminiInputTranscript.trim();
          if (latestTranscript.isNotEmpty && ConfirmationGate.isNegative(latestTranscript)) {
            _pendingGeminiConfirmation = null;
            _lastGeminiInputTranscript = '';
            responses.add(<String, dynamic>{
              'id': call.id,
              'name': call.name,
              'response': <String, dynamic>{
                'success': false,
                'cancelled': true,
                'message': 'Action cancelled as requested.',
              },
            });
            continue;
          }
          final bool matchesPendingTool = pending.toolName == toolDef.name;
          final bool isExplicitYes = (toolDef.name == 'manage_email' && actionArg == 'send')
              ? ConfirmationGate.isAffirmativeForEmailSend(latestTranscript)
              : ConfirmationGate.isAffirmative(latestTranscript);
          if (matchesPendingTool && latestTranscript.isNotEmpty && isExplicitYes) {
            confirmed = true;
            _pendingGeminiConfirmation = null;
            _lastGeminiInputTranscript = '';
          }
        }

        if (needsConfirmation && !confirmed) {
          final String prompt = toolDef.generateConfirmationPrompt(call.args);
          _pendingGeminiConfirmation = _PendingGeminiConfirmation(
            toolName: toolDef.name,
            args: Map<String, dynamic>.from(call.args),
            prompt: prompt,
            createdAt: DateTime.now(),
          );
          _emit(_state.copyWith(
            status: ListeningStatus.awaitingConfirmation,
            isSessionActive: true,
          ));
          responses.add(<String, dynamic>{
            'id': call.id,
            'name': call.name,
            'response': <String, dynamic>{
              'success': false,
              'status': 'confirmation_required',
              'confirmation_prompt': prompt,
              'instruction':
                  'Ask the user explicitly for confirmation before calling ${call.name} again with confirmation=true.',
            },
          });
          continue;
        }

        if (needsConfirmation && confirmed) {
          _pendingGeminiConfirmation = null;
        }

        // Turn-scoped / short-window deduplication (prevents duplicate open_app, manage_alarm, etc.)
        final String dedupKey = _buildGeminiToolDedupKey(toolDef.name, call.args);
        final ({DateTime at, Map<String, dynamic> result})? recentExec =
            _recentGeminiToolExecutions[dedupKey];
        if (recentExec != null &&
            DateTime.now().difference(recentExec.at) < const Duration(seconds: 3)) {
          debugPrint('[ListeningController] Suppressing duplicate Gemini tool call: ${toolDef.name}');
          responses.add(<String, dynamic>{
            'id': call.id,
            'name': call.name,
            'response': <String, dynamic>{
              'result': recentExec.result,
              'duplicate_suppressed': true,
            },
          });
          continue;
        }

        if (_controllerDisposed || !live.isActive) break;
        debugPrint(
          '[ListeningController][DIAG] Executing tool=${call.name} id=${call.id} args=${call.args}',
        );
        final Map<String, dynamic> result = await registry
            .executeTool(call.name, call.args)
            .timeout(
              const Duration(seconds: 12),
              onTimeout: () => <String, dynamic>{
                'success': false,
                'status': 'timeout',
                'message': 'Tool ${call.name} timed out after 12 seconds.',
              },
            );
        debugPrint(
          '[ListeningController][DIAG] Tool result tool=${call.name} success=${result['success']} status=${result['status']} provider=${result['grounding_provider'] ?? result['source']}',
        );
        if (result['success'] == true) {
          _recentGeminiToolExecutions[dedupKey] = (at: DateTime.now(), result: result);
          if (toolDef.name == 'place_phone_call') {
            placedPhoneCall = true;
          }
        }

        // Sync memory changes with backend & active Gemini Live session context
        const Set<String> memoryTools = <String>{
          'save_user_memory',
          'update_user_memory',
          'delete_user_memory',
          'clear_user_memories',
          'manage_user_memory',
        };
        if (memoryTools.contains(call.name) && result['success'] == true) {
          final PersistentMemoryService? memService =
              _performanceCoordinator?.persistentMemoryService;
          if (memService != null) {
            final List<String> updated = await memService.getMemories(forceRefresh: true);
            unawaited(live.syncMemoriesWithBackend(updated));
            live.sendContextUpdate(
              '[MEMORY UPDATE] Current saved user memories: ${updated.isEmpty ? "none" : updated.join("; ")}',
              turnComplete: false,
            );
          }
        }

        // Preserve verified Search sources (from groundingMetadata OR RSS/Wikipedia result URLs) in state
        if (call.name == 'web_search' ||
            call.name == 'get_live_weather' ||
            call.name == 'search_travel_options') {
          final List<Map<String, String>> extractedSources = <Map<String, String>>[];
          if (result['sources'] is List) {
            for (final dynamic s in (result['sources'] as List<dynamic>)) {
              if (s is Map) {
                final String url = (s['url'] ?? '').toString().trim();
                final String title = (s['title'] ?? 'Source').toString().trim();
                if (url.isNotEmpty) {
                  extractedSources.add(<String, String>{'title': title, 'url': url});
                }
              }
            }
          }
          if (extractedSources.isEmpty && result['results'] is List) {
            for (final dynamic r in (result['results'] as List<dynamic>)) {
              if (r is Map) {
                final String url = (r['url'] ?? '').toString().trim();
                final String title = (r['title'] ?? r['source'] ?? 'Source').toString().trim();
                if (url.isNotEmpty) {
                  extractedSources.add(<String, String>{'title': title, 'url': url});
                }
              }
            }
          }
          final String sourceSummary = extractedSources
              .take(3)
              .map((Map<String, String> s) => '${s['title']}: ${s['url']}')
              .join('\n');
          if (sourceSummary.isNotEmpty) {
            _lastGeminiSourceSummary = sourceSummary;
            _emit(_state.copyWith(
              latestActionResult: ActionExecutionResult(
                status: ActionExecutionStatus.success,
                message: 'Sources:\n$sourceSummary',
                speechResponse:
                    (result['answer'] as String?) ??
                    (result['message'] as String?) ??
                    '',
              ),
            ));
          }
        }

        final Map<String, dynamic> enrichedResult = Map<String, dynamic>.from(result);
        if (call.name == 'web_search' || call.name == 'get_live_weather') {
          _geminiSearchCalledThisTurn = true;
          final String q = (call.args['query'] ?? call.args['location'] ?? '').toString().trim();
          if (q.isNotEmpty) {
            _lastGeminiSearchQuery = q;
          }
          final bool hasResults = (result['results'] is List && (result['results'] as List).isNotEmpty) ||
              result['success'] == true;
          enrichedResult.putIfAbsent('query', () => q);
          enrichedResult.putIfAbsent(
            'provider',
            () => result['source'] ?? result['grounding_provider'] ?? 'Web Search Gateway',
          );
          enrichedResult.putIfAbsent('success', () => hasResults);
          enrichedResult.putIfAbsent(
            'retrieved_at',
            () => result['timestamp'] ?? DateTime.now().toUtc().toIso8601String(),
          );
          enrichedResult['instruction'] = hasResults
              ? 'Answer naturally and concisely using ONLY these retrieved results. Do not read raw URLs or JSON aloud.'
              : 'Live retrieval returned nothing usable. Do NOT say you do not know. Call web_search once more with a simpler or differently worded query (for example English keywords or add India). If that also fails, give your best general-knowledge answer, say briefly that it may not be the latest, and offer to try again. Never invent live numbers, scores, news or URLs.';
        }

        responses.add(<String, dynamic>{
          'id': call.id,
          'name': call.name,
          'response': <String, dynamic>{'result': enrichedResult},
        });
      } catch (e) {
        responses.add(<String, dynamic>{
          'id': call.id,
          'name': call.name,
          'response': <String, dynamic>{
            'success': false,
            'error': 'Tool execution failed: $e',
          },
        });
      } finally {
        if (call.id.isNotEmpty) {
          _inFlightGeminiToolCallIds.remove(call.id);
        }
      }
    }

    if (!_controllerDisposed && live.isActive) {
      live.sendToolResponses(responses);
      _geminiToolWatchdogTimer?.cancel();
      _geminiToolWatchdogTimer = Timer(const Duration(seconds: 6), () {
        if (_controllerDisposed || !_awaitingGeminiToolResponse) return;
        debugPrint(
          '[ListeningController] Gemini tool response watchdog cleared stuck awaiting state.',
        );
        _awaitingGeminiToolResponse = false;
        _startOrResetInactivitySleepTimer();
      });
    } else {
      _awaitingGeminiToolResponse = false;
    }

    if (placedPhoneCall && !_controllerDisposed) {
      debugPrint(
        '[ListeningController] Phone call placed; immediately deactivating session and returning to wake-word standby.',
      );
      _isSessionActive = false;
      await _terminateSession(restoreStandby: true);
    }
  }

  /// Deterministically executes live web search if Gemini Live begins answering
  /// a current-information query without having invoked `web_search`.
  @visibleForTesting
  Future<bool> evaluateAndRunDeterministicSearchIfNeeded(
    GeminiLiveVoiceProvider live,
  ) async {
    if (_controllerDisposed || !live.isActive) return false;
    if (_geminiSearchCalledThisTurn || _autoSearchInFlightThisTurn || _awaitingGeminiToolResponse) {
      return false;
    }

    final String userTurn = (_pendingGeminiUserTurn.trim().isNotEmpty
            ? _pendingGeminiUserTurn
            : _lastGeminiInputTranscript)
        .trim();
    if (userTurn.isEmpty) return false;

    final String? previousUserTurn =
        _recentGeminiTurns.isNotEmpty ? _recentGeminiTurns.last.user : null;
    final SearchIntentDecision decision = SearchIntentClassifier.classify(
      userTurn,
      previousUserTurn: previousUserTurn,
      previousSearchQuery: _lastGeminiSearchQuery,
    );
    if (!decision.requiresSearch) return false;

    final CapabilityRegistry? registry =
        _performanceCoordinator?.toolOrchestrator?.capabilityRegistry;
    if (registry == null) return false;

    _autoSearchInFlightThisTurn = true;
    _geminiSearchCalledThisTurn = true;
    _lastGeminiSearchQuery = decision.resolvedQuery;

    try {
      final Map<String, dynamic> args = <String, dynamic>{
        'query': decision.resolvedQuery,
        'search_type': decision.searchType,
      };
      final String dedupKey = _buildGeminiToolDedupKey('web_search', args);
      final ({DateTime at, Map<String, dynamic> result})? recentExec =
          _recentGeminiToolExecutions[dedupKey];
      final Map<String, dynamic> result;
      if (recentExec != null &&
          DateTime.now().difference(recentExec.at) < const Duration(seconds: 3)) {
        result = recentExec.result;
      } else {
        result = await registry
            .executeTool('web_search', args)
            .timeout(
              const Duration(seconds: 12),
              onTimeout: () => <String, dynamic>{
                'success': false,
                'status': 'timeout',
                'query': decision.resolvedQuery,
                'message': 'Live search timed out after 12 seconds.',
              },
            );
        if (result['success'] == true) {
          _recentGeminiToolExecutions[dedupKey] = (at: DateTime.now(), result: result);
        }
      }

      if (_controllerDisposed || !live.isActive) return false;

      unawaited(_liveAudioPlayer?.stopAndFlush());
      _lastGeminiOutputTranscript = '';

      final bool ok = result['success'] == true &&
          (result['results'] is List && (result['results'] as List).isNotEmpty);
      final String provider =
          (result['source'] ?? result['grounding_provider'] ?? 'Web Search Gateway').toString();
      final String retrievedAt =
          (result['timestamp'] ?? DateTime.now().toUtc().toIso8601String()).toString();
      final String evidence = ok
          ? '[VERIFIED LIVE SEARCH EVIDENCE]\n'
              'Query: ${decision.resolvedQuery}\n'
              'Provider: $provider\n'
              'Retrieved At: $retrievedAt\n'
              'Answer: ${result['answer'] ?? ''}\n'
              'Respond concisely using ONLY these verified facts.'
          : '[LIVE SEARCH FAILED]\n'
              'Query: ${decision.resolvedQuery}\n'
              'Provider: $provider\n'
              'Retrieved At: $retrievedAt\n'
              'Reason: ${result['message'] ?? 'No verified results found.'}\n'
              'Do NOT say you do not know. Answer with your best general-knowledge answer, say briefly that it may not be the latest, and offer to try again. Do NOT invent live prices, scores, news, or URLs.';

      live.sendContextUpdate(evidence, turnComplete: true);
      return true;
    } finally {
      _autoSearchInFlightThisTurn = false;
    }
  }

  /// Enforces required Android runtime permissions before executing any tool.
  Future<Map<String, dynamic>?> _ensureToolPermissions(
    ToolDefinition toolDef,
    Map<String, dynamic> args,
  ) async {
    final Set<String> required = Set<String>.from(toolDef.requiredPermissions);
    final String actionArg = (args['action'] ?? '').toString().toLowerCase().trim();
    if (toolDef.name == 'manage_calendar' && (actionArg == 'list' || actionArg == 'query')) {
      required.add('READ_CALENDAR');
    }
    if (required.isEmpty) return null;

    // Best-effort request for CALL_PHONE so place_phone_call can dial directly
    // (falls back gracefully to ACTION_DIAL if denied).
    if (toolDef.name == 'place_phone_call' &&
        _permissionService is AndroidToolPermissionService &&
        !_permanentlyDeniedPermissions.contains('CALL_PHONE')) {
      final AppPermissionStatus callStatus =
          await _permissionService.checkAndroidPermission('CALL_PHONE');
      if (callStatus != AppPermissionStatus.granted &&
          callStatus != AppPermissionStatus.undetermined) {
        await _permissionService.requestAndroidPermission('CALL_PHONE');
      }
    }

    for (final String perm in required) {
      if (_permanentlyDeniedPermissions.contains(perm)) {
        return <String, dynamic>{
          'success': false,
          'status': 'permission_permanently_denied',
          'permission': perm,
          'error': '$perm permission is permanently denied. Enable it in Android Settings to use ${toolDef.name}.',
        };
      }

      final PermissionService permSvc = _permissionService;
      AppPermissionStatus current;
      if (perm == 'RECORD_AUDIO') {
        current = await permSvc.checkMicrophonePermission();
      } else if (permSvc is AndroidToolPermissionService) {
        current = await permSvc.checkAndroidPermission(perm);
      } else {
        // Non-extended permission mock only knows mic; defer other permissions to platform check.
        continue;
      }

      if (current == AppPermissionStatus.undetermined || current.isGranted) {
        if (current.isGranted) continue;
        // Undetermined (e.g., host unit test environment without Android plugin)
        continue;
      }

      AppPermissionStatus requested;
      if (perm == 'RECORD_AUDIO') {
        requested = await permSvc.requestMicrophonePermission();
      } else if (permSvc is AndroidToolPermissionService) {
        requested = await permSvc.requestAndroidPermission(perm);
      } else {
        continue;
      }

      if (requested == AppPermissionStatus.permanentlyDenied) {
        _permanentlyDeniedPermissions.add(perm);
        return <String, dynamic>{
          'success': false,
          'status': 'permission_permanently_denied',
          'permission': perm,
          'error': '$perm permission is permanently denied. Enable it in Android Settings to use ${toolDef.name}.',
        };
      }
      if (!requested.isGranted) {
        return <String, dynamic>{
          'success': false,
          'status': 'permission_denied',
          'permission': perm,
          'error': '$perm permission was denied. Cannot execute ${toolDef.name}.',
        };
      }
    }
    return null;
  }

  void _onAudioChunkReceived(AudioChunk chunk) {
    if (_controllerDisposed) return;

    final double smoothedEnergy = (_state.audioEnergy * 0.4) + (chunk.normalizedEnergy * 0.6);
    _emit(_state.copyWith(audioEnergy: smoothedEnergy));

    if (_state.status == ListeningStatus.listening && isAppInBackground) {
      _floatingOverlayService?.updateOverlay(energy: smoothedEnergy);
    }

    // Update ambient noise-floor baseline continuously for near-field gating
    _updateNoiseFloor(chunk.dbfs);

    if (_useGeminiLive && _geminiLiveProvider != null && _state.isSessionActive) {
      _geminiLiveProvider.sendAudioChunk(_filterGeminiLiveAudioChunk(chunk));
      return;
    }

    if (_state.status == ListeningStatus.listening) {
      _checkSilenceVad(chunk);
    }
  }

  /// Filters out far-field room voices using adaptive noise-floor dBFS gating
  /// and stricter barge-in requirements while Jarvis is speaking.
  Uint8List _filterGeminiLiveAudioChunk(AudioChunk chunk) {
    final bool isSpeaking = _state.status == ListeningStatus.speaking;
    final bool inPostSpeakGuard = _geminiPostSpeakGuardUntil != null &&
        DateTime.now().isBefore(_geminiPostSpeakGuardUntil!);
    if (isSpeaking || inPostSpeakGuard) {
      final double bargeInThreshold =
          (_estimatedNoiseFloor + 13.0).clamp(-32.0, -18.0);
      if (chunk.dbfs >= bargeInThreshold) {
        _geminiBargeInFrames++;
        if (_geminiBargeInFrames >= _geminiBargeInRequiredFrames) {
          _geminiGateHangoverFrames = _geminiGateHangoverMaxFrames;
          return chunk.bytes;
        }
      } else {
        _geminiBargeInFrames = 0;
      }
      return _getSilentPcmFrame(chunk.bytes.length);
    }

    _geminiBargeInFrames = 0;
    final double nearFieldThreshold =
        (_estimatedNoiseFloor + 9.0).clamp(-40.0, -22.0);
    if (chunk.dbfs >= nearFieldThreshold) {
      _geminiGateHangoverFrames = _geminiGateHangoverMaxFrames;
      if (!_awaitingGeminiToolResponse &&
          (_state.status == ListeningStatus.listening ||
              _state.status == ListeningStatus.awaitingConfirmation)) {
        _geminiSpeechOnsetFrames++;
        if (_geminiSpeechOnsetFrames >= 2) {
          _startOrResetInactivitySleepTimer();
        }
      }
      return chunk.bytes;
    }
    _geminiSpeechOnsetFrames = 0;
    if (_geminiGateHangoverFrames > 0) {
      _geminiGateHangoverFrames--;
      return chunk.bytes;
    }
    return _getSilentPcmFrame(chunk.bytes.length);
  }

  Uint8List _getSilentPcmFrame(int length) {
    final Uint8List? existing = _geminiSilenceFrame;
    if (existing != null && existing.length == length) {
      return existing;
    }
    final Uint8List zeros = Uint8List(length);
    _geminiSilenceFrame = zeros;
    return zeros;
  }

  /// Adaptively tracks ambient background noise floor using asymmetric EMA and stationarity detection.
  void _updateNoiseFloor(double dbfs) {
    _recentDbfs.add(dbfs);
    if (_recentDbfs.length > 15) {
      _recentDbfs.removeAt(0);
    }

    double minD = dbfs;
    double maxD = dbfs;
    for (final double v in _recentDbfs) {
      if (v < minD) minD = v;
      if (v > maxD) maxD = v;
    }
    final double spread = maxD - minD;
    final bool isStationary = _recentDbfs.length >= 4 && spread < 3.0;

    if (dbfs < _estimatedNoiseFloor) {
      _estimatedNoiseFloor = (0.75 * _estimatedNoiseFloor) + (0.25 * dbfs);
    } else {
      if (isStationary) {
        _estimatedNoiseFloor = (0.80 * _estimatedNoiseFloor) + (0.20 * dbfs);
      } else if (!_hasSpeechOccurred) {
        _estimatedNoiseFloor = (0.95 * _estimatedNoiseFloor) + (0.05 * dbfs);
      }
    }
    _estimatedNoiseFloor = _estimatedNoiseFloor.clamp(-55.0, -25.0);
  }

  void _checkSilenceVad(AudioChunk chunk) {
    if (_controllerDisposed || !_state.isListening) return;

    // Acoustic Echo Isolation: NEVER process VAD while TTS speech is active or greeting is pending
    if (_ttsService.isSpeaking || _greetingPending || _isSleepingPending) {
      _continuousSilenceMs = 0;
      _consecutiveSpeechFrames = 0;
      _speechResumeFrames = 0;
      return;
    }

    _sessionElapsedMs += AudioConstants.defaultChunkDurationMs;

    final double thSpeech = speechThresholdDbfs;
    final double thSilence = silenceThresholdDbfs;

    if (!_hasSpeechOccurred) {
      // 1. Independent no-speech timeout (5 seconds -> speak "Going to sleep" and return to wake-word standby)
      if (_sessionElapsedMs >= noSpeechTimeoutMs) {
        debugPrint(
          '[ListeningController VAD] No speech detected for ${noSpeechTimeoutMs}ms. Going to sleep.',
        );
        unawaited(goToSleep(farewell: 'Going to sleep'));
        return;
      }

      // Check for candidate speech onset (requires 2 consecutive frames = 200ms)
      if (chunk.dbfs >= thSpeech) {
        _consecutiveSpeechFrames++;
        if (_consecutiveSpeechFrames >= 2) {
          _hasSpeechOccurred = true;
          _continuousSilenceMs = 0;
          _speechResumeFrames = 0;
          debugPrint(
            '[ListeningController VAD] Speech confirmed (RMS=${chunk.peak}, dBFS=${chunk.dbfs.toStringAsFixed(1)} dB >= ${thSpeech.toStringAsFixed(1)} dB). Speech tracking active.',
          );
        }
      } else {
        _consecutiveSpeechFrames = 0;
      }
    } else {
      // 2. Maximum utterance duration safety guard (15.0s)
      if (_sessionElapsedMs >= maxUtteranceTimeoutMs) {
        debugPrint(
          '[ListeningController VAD] Maximum utterance duration (${maxUtteranceTimeoutMs}ms) reached. Auto-finalizing active recording.',
        );
        stopListening();
        return;
      }

      // 3. Post-speech onset: evaluate silence accumulation vs speech resumption
      if (chunk.dbfs < thSilence) {
        _continuousSilenceMs += AudioConstants.defaultChunkDurationMs;
        _speechResumeFrames = 0;

        if (_continuousSilenceMs % 500 == 0 || _continuousSilenceMs >= silenceThresholdMs) {
          debugPrint(
            '[ListeningController VAD] Silence accumulating: ${_continuousSilenceMs}ms / ${silenceThresholdMs}ms '
            '(NF: ${_estimatedNoiseFloor.toStringAsFixed(1)} dB, Frame: ${chunk.dbfs.toStringAsFixed(1)} dB, ThSilence: ${thSilence.toStringAsFixed(1)} dB)',
          );
        }

        if (_continuousSilenceMs >= silenceThresholdMs) {
          // Incomplete sentence guard: do not finalize at standard silence threshold if utterance is incomplete
          final String currentTranscript = _state.finalTranscript.trim();
          if (currentTranscript.isNotEmpty && SentenceCompletenessEvaluator.isIncomplete(currentTranscript)) {
            if (_continuousSilenceMs % 1000 == 0) {
              debugPrint('[ListeningController VAD] Speech silence during incomplete utterance ("$currentTranscript"). Awaiting continuation...');
            }
            return;
          }

          debugPrint(
            '[ListeningController VAD] Confirmed speech silence detected (${_continuousSilenceMs}ms >= ${silenceThresholdMs}ms). Finalizing ASR turn.',
          );
          _turnDebounceTimer?.cancel();
          _turnDebounceTimer = null;
          _continuationTimer?.cancel();
          _continuationTimer = null;
          stopListening();
        }
      } else if (chunk.dbfs >= thSpeech) {
        if (_turnDebounceTimer != null) {
          debugPrint('[ListeningController VAD] Speech resumption detected during turn debounce; cancelling debounce timer to keep listening.');
          _turnDebounceTimer?.cancel();
          _turnDebounceTimer = null;
        }
        if (_continuationTimer != null) {
          debugPrint('[ListeningController VAD] Speech resumption detected during continuation window; cancelling continuation timer.');
          _continuationTimer?.cancel();
          _continuationTimer = null;
        }
        _speechResumeFrames++;
        if (_speechResumeFrames >= 2) {
          if (_continuousSilenceMs > 0) {
            debugPrint(
              '[ListeningController VAD] Confirmed speech resumption (2 frames >= ${thSpeech.toStringAsFixed(1)} dB). Silence timer reset.',
            );
          }
          _continuousSilenceMs = 0;
          _speechResumeFrames = 0;
        }
      } else {
        _speechResumeFrames = 0;
      }
    }
  }

  void _onTranscriptionReceived(TranscriptionResult result) {
    if (_controllerDisposed || (!_state.isListening && !_state.isConnecting)) return;

    final String normalizedText = EnglishTextNormalizer.normalize(result.text);
    if (normalizedText.isEmpty) return;

    // ASR confirmed non-empty speech text from user
    _hasSpeechOccurred = true;

    if (_isNewSessionSpeech) {
      _isNewSessionSpeech = false;
      _emit(_state.copyWith(finalTranscript: '', interimTranscript: ''));
    }

    if (result.isFinal) {
      final String trimmed = normalizedText.trim();
      if (trimmed.isEmpty) return;

      final String updatedFinal = TranscriptSegmentMerger.merge(_state.finalTranscript, trimmed);

      debugPrint('[ListeningController] [ASR_TURN] Final segment received: "$trimmed" -> Accumulated: "$updatedFinal".');
      _emit(_state.copyWith(
        finalTranscript: updatedFinal,
        interimTranscript: '',
      ));

      if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
        _floatingOverlayService?.updateOverlay(
          transcript: updatedFinal,
          isFinal: true,
          energy: _state.audioEnergy,
        );
      }

      // Linguistic and semantic completeness check:
      final bool incomplete = SentenceCompletenessEvaluator.isIncomplete(updatedFinal);

      if (incomplete) {
        debugPrint('[ListeningController] [INCOMPLETE_TRANSCRIPT] Utterance is incomplete: "$updatedFinal". Keeping ASR active in continuation window (${continuationTimeoutMs}ms)...');
        _turnDebounceTimer?.cancel();
        _turnDebounceTimer = null;

        _continuationTimer?.cancel();
        _continuationTimer = Timer(Duration(milliseconds: continuationTimeoutMs), () {
          _handleContinuationTimeout(updatedFinal);
        });
      } else {
        // Complete sentence: cancel continuation timer and start standard debounce
        _continuationTimer?.cancel();
        _continuationTimer = null;

        // Turn Debounce: Wait 1100ms before finalizing to allow natural multi-clause/multi-sentence utterances.
        _turnDebounceTimer?.cancel();
        _turnDebounceTimer = Timer(const Duration(milliseconds: 1100), () {
          if (_controllerDisposed || (!_state.isListening && !_state.isConnecting)) return;
          debugPrint('[ListeningController] [DEBOUNCE_EXPIRED] Turn debounce elapsed. Finalizing command: "$updatedFinal"');
          if (_performanceCoordinator != null || _isSessionActive) {
            stopListening();
          }
        });
      }
    } else {
      // User is actively speaking an interim clause: cancel turn debounce and continuation timer
      _turnDebounceTimer?.cancel();
      _turnDebounceTimer = null;
      _continuationTimer?.cancel();
      _continuationTimer = null;
      _emit(_state.copyWith(
        interimTranscript: normalizedText,
      ));
      if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
        _floatingOverlayService?.updateOverlay(
          transcript: normalizedText,
          isFinal: false,
          energy: _state.audioEnergy,
        );
      }
    }
  }

  void _onAudioError(dynamic error) {
    _handleFailure('Audio stream error: $error');
  }

  void _onTranscriptionError(dynamic error) {
    if (error is AsrConcurrencyFailure) {
      debugPrint('[ListeningController] AsrConcurrencyFailure received: ${error.message}');
      _handleConcurrencyFailure(error);
    } else if (error is Failure) {
      final String msg = error.message.toLowerCase();
      if (msg.contains('concurrent') || msg.contains('concurrency') || msg.contains('too many') || msg.contains('1008')) {
        _handleConcurrencyFailure(AsrConcurrencyFailure(error.message));
      } else {
        _handleFailure(error.message);
      }
    } else {
      final String str = error.toString().toLowerCase();
      if (str.contains('concurrent') || str.contains('concurrency') || str.contains('too many') || str.contains('1008')) {
        _handleConcurrencyFailure(AsrConcurrencyFailure(error.toString()));
      } else {
        _handleFailure('ASR connection error: $error');
      }
    }
  }

  void _handleConcurrencyFailure(AsrConcurrencyFailure failure) {
    debugPrint('[ListeningController] _handleConcurrencyFailure: ${failure.message}');
    _isOverlayShowingResponse = false;
    _stopDurationTimer();
    _cleanupSubscriptions();
    _wakeWordService?.pause();

    _cooldownTimer?.cancel();
    int remainingSeconds = failure.backoffDuration.inSeconds;
    if (remainingSeconds <= 0) remainingSeconds = 60;

    void updateCooldownState() {
      if (_controllerDisposed) {
        _cooldownTimer?.cancel();
        return;
      }
      if (remainingSeconds <= 0) {
        _cooldownTimer?.cancel();
        _cooldownTimer = null;
        _wakeWordService?.resume();
        _emit(_state.copyWith(
          status: ListeningStatus.error,
          errorMessage: 'AssemblyAI concurrency cooldown completed. Ready to retry.',
          canRetry: true,
          audioEnergy: 0.0,
          isSessionActive: false,
        ));
        if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
          _floatingOverlayService?.updateOverlay(
            transcript: 'Ready to retry.',
            status: 'error',
            isFinal: true,
          );
        }
      } else {
        _emit(_state.copyWith(
          status: ListeningStatus.error,
          errorMessage: 'Too many concurrent sessions. Cooldown active (${remainingSeconds}s remaining).',
          canRetry: false,
          audioEnergy: 0.0,
          isSessionActive: false,
        ));
        if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
          _floatingOverlayService?.updateOverlay(
            transcript: 'Too many concurrent sessions (${remainingSeconds}s cooldown)',
            status: 'error',
            isFinal: true,
          );
        }
        remainingSeconds--;
      }
    }

    updateCooldownState();
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (_) => updateCooldownState());
  }

  void _handleFailure(String message) {
    final String lower = message.toLowerCase();
    if (!_useGeminiLive &&
        (lower.contains('concurrent') ||
            lower.contains('concurrency') ||
            lower.contains('too many') ||
            lower.contains('1008'))) {
      _handleConcurrencyFailure(AsrConcurrencyFailure(message));
      return;
    }

    if (_useGeminiLive) {
      unawaited(_liveAudioPlayer?.stopAndFlush());
      unawaited(_geminiLiveProvider?.disconnect());
    }

    debugPrint('[ListeningController ERROR] _handleFailure: $message');
    _isOverlayShowingResponse = false;
    _stopDurationTimer();
    _cleanupSubscriptions();

    _wakeWordService?.resume();

    _emit(_state.copyWith(
      status: ListeningStatus.error,
      errorMessage: message,
      canRetry: true,
      audioEnergy: 0.0,
      isSessionActive: false,
    ));

    if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
      _floatingOverlayService?.updateOverlay(
        transcript: message,
        status: 'error',
        isFinal: true,
      );
    }
  }

  void _startDurationTimer() {
    _durationTimer?.cancel();
    _durationTimer = Timer.periodic(const Duration(seconds: 1), (Timer timer) {
      if (_controllerDisposed || !_state.isListening || _recordingStartTime == null) {
        timer.cancel();
        return;
      }
      final Duration elapsed = DateTime.now().difference(_recordingStartTime!);
      _emit(_state.copyWith(recordingDuration: elapsed));
    });
  }

  void _stopDurationTimer() {
    _durationTimer?.cancel();
    _durationTimer = null;
    _recordingStartTime = null;
  }

  void _cleanupAsrSubscriptions() {
    _chunkSubscription?.cancel();
    _chunkSubscription = null;
    _transcriptionSubscription?.cancel();
    _transcriptionSubscription = null;
  }

  void _cleanupSubscriptions() {
    _cleanupAsrSubscriptions();
    _rawAudioSubscription?.cancel();
    _rawAudioSubscription = null;
    _wakeWordSubscription?.cancel();
    _wakeWordSubscription = null;
  }

  /// Invoked when an incomplete utterance trails into silence past the continuation window.
  /// Emits a polite recovery prompt and remains listening without tearing down session or forcing re-wake.
  Future<void> _handleContinuationTimeout(String incompleteFragment) async {
    if (_controllerDisposed || (!_state.isListening && !_state.isConnecting)) return;
    debugPrint('[ListeningController] [CONTINUATION_TIMEOUT] Incomplete utterance "$incompleteFragment" timed out after ${continuationTimeoutMs}ms silence.');
    _continuationTimer?.cancel();
    _continuationTimer = null;
    _turnDebounceTimer?.cancel();
    _turnDebounceTimer = null;

    final String recoveryPrompt = SentenceCompletenessEvaluator.generateRecoveryPrompt(incompleteFragment);
    final String spokenRecovery = recoveryPrompt.toLowerCase().startsWith("i'm listening")
        ? recoveryPrompt
        : "I'm listening. $recoveryPrompt";
    debugPrint('[ListeningController] Prompting recovery for incomplete utterance: "$spokenRecovery"');

    final AsrProvider? asr = _activeAsrProvider;
    asr?.pauseTranscription();

    _emit(_state.copyWith(
      status: ListeningStatus.speaking,
      interimTranscript: '',
      isSessionActive: true,
    ));

    if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
      _floatingOverlayService?.updateOverlay(
        transcript: spokenRecovery,
        status: 'speaking',
        isFinal: true,
      );
    }

    await _ttsService.speak(spokenRecovery);

    if (!_controllerDisposed) {
      _continuousSilenceMs = 0;
      _consecutiveSpeechFrames = 0;
      _speechResumeFrames = 0;
      _emit(_state.copyWith(
        status: ListeningStatus.listening,
        interimTranscript: '',
        isSessionActive: true,
      ));
      if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
        _floatingOverlayService?.updateOverlay(status: 'listening', transcript: 'Listening...');
      }
      asr?.resumeTranscription();
    }
  }

  /// Stops ASR session gracefully, releases ASR resources, and processes command.
  Future<void> stopListening() async {
    if (_controllerDisposed || _isStoppingInProgress) return;
    if (_useGeminiLive &&
        (_state.isListening ||
            _state.isConnecting ||
            _state.isSessionActive ||
            _state.status == ListeningStatus.speaking ||
            _state.status == ListeningStatus.executing ||
            _state.status == ListeningStatus.awaitingConfirmation)) {
      _inFlightGeminiToolCallIds.clear();
      _geminiToolRoundsThisTurn = 0;
      await _terminateSession(restoreStandby: true);
      return;
    }
    if (!_state.isListening && !_state.isConnecting) return;
    _isStoppingInProgress = true;

    try {
      debugPrint('[ListeningController] stopListening() initiated. Releasing ASR session resources...');
    _stopDurationTimer();
    _turnDebounceTimer?.cancel();
    _turnDebounceTimer = null;
    _continuationTimer?.cancel();
    _continuationTimer = null;

    // Strictly enforce that partial/interim transcripts are NEVER submitted as final commands.
    String rawCompleted = _state.finalTranscript.trim();
    if (rawCompleted.isEmpty && _state.interimTranscript.trim().isNotEmpty) {
      debugPrint('[ListeningController] [ENDPOINTING] finalTranscript is empty but interim hypothesis exists. Awaiting final endpoint from ASR...');
      final AsrProvider? asr = _activeAsrProvider;
      await asr?.forceEndpoint();
      for (int i = 0; i < 4; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (_state.finalTranscript.trim().isNotEmpty) {
          rawCompleted = _state.finalTranscript.trim();
          break;
        }
      }
    }
    final String completedTranscript = EnglishTextNormalizer.normalize(rawCompleted);

    // Incomplete Transcript Guard: If the final transcript is clearly incomplete,
    // do NOT execute it as an action! Provide recovery prompt instead.
    if (completedTranscript.isNotEmpty && SentenceCompletenessEvaluator.isIncomplete(completedTranscript)) {
      debugPrint('[ListeningController] [INCOMPLETE_HALT] stopListening called on incomplete transcript "$completedTranscript". Diverting to recovery prompt instead of action execution.');
      await _handleContinuationTimeout(completedTranscript);
      return;
    }

    // Utterance deduplication: prevent double execution of identical commands within 2500ms
    final DateTime now = DateTime.now();
    if (completedTranscript.isNotEmpty &&
        completedTranscript == _lastDispatchedTranscript &&
        _lastDispatchedTime != null &&
        now.difference(_lastDispatchedTime!).inMilliseconds < 2500) {
      debugPrint('[ListeningController] [DEDUPLICATION] Ignoring duplicate utterance "$completedTranscript" (elapsed ${now.difference(_lastDispatchedTime!).inMilliseconds}ms < 2500ms).');
      return;
    }

    _emit(_state.copyWith(
      status: ListeningStatus.stopping,
      audioEnergy: 0.0,
      finalTranscript: completedTranscript.isNotEmpty ? completedTranscript : _state.finalTranscript,
      interimTranscript: '',
      isSessionActive: _isSessionActive,
    ));

    if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
      _floatingOverlayService?.updateOverlay(
        transcript: completedTranscript.isNotEmpty ? completedTranscript : null,
        status: 'stopping',
      );
    }

    // 1. Release active command's ASR session & flush processor before action handover
    final AsrProvider? asr = _activeAsrProvider;
    if (_isSessionActive && enableContinuousSession) {
      debugPrint('[ListeningController] Continuous session active: pausing ASR stream instead of closing WebSocket.');
      asr?.pauseTranscription();
    } else {
      try {
        if (asr != null) {
          await asr.stopTranscription();
        }
        _audioProcessor.cancel();
      } catch (e) {
        debugPrint('[ListeningController ERROR] Error releasing ASR session: $e');
      } finally {
        await _transcriptionSubscription?.cancel();
        _transcriptionSubscription = null;
      }
    }

    // 2. Action execution via Performance Intelligence
    bool turnStillCurrent = true;
    if (completedTranscript.isNotEmpty && !_hasSavedSessionTranscript) {
      _hasSavedSessionTranscript = true;
      _lastDispatchedTranscript = completedTranscript;
      _lastDispatchedTime = now;
      debugPrint('[ListeningController] [PERF_TRACE] correlationId=${now.millisecondsSinceEpoch} dispatching verified final transcript: "$completedTranscript"');
      turnStillCurrent = await _dispatchPerformanceAction(completedTranscript);
    } else if (completedTranscript.isEmpty && _isSessionActive) {
      debugPrint('[ListeningController] Turn finalized with empty transcript in active continuous session. Auto-resuming listening...');
      _emit(_state.copyWith(
        status: ListeningStatus.listening,
        interimTranscript: '',
        finalTranscript: '',
        isSessionActive: true,
      ));
      if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
        _floatingOverlayService?.updateOverlay(status: 'listening', transcript: 'Listening...');
      }
      if (asr != null && asr.isSessionActive) {
        asr.resumeTranscription();
      } else {
        await _startAsrSession();
      }
      return;
    }

    if (!turnStillCurrent) {
      return;
    }

    try {
      if (_wakeWordService == null) {
        await _audioCaptureService.stop();
        _audioProcessor.stop();
      }
    } catch (e) {
      debugPrint('[ListeningController ERROR] Error stopping capture: $e');
    } finally {
      // 3. Audio & detector handover:
      if (_ttsService.isSpeaking || _isOverlayShowingResponse) {
        debugPrint('[ListeningController] TTS response active; keeping floating overlay visible until speech completes.');
        _speechCompletionPending = true;
      } else if (_isSessionActive) {
        // Continuous session: do NOT restore wake-word monitoring or hide overlay
        _speechCompletionPending = false;
      } else {
        _speechCompletionPending = false;
        if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
          _floatingOverlayService?.hideOverlay();
        }
        await _restoreWakeWordMonitoring();
      }
    }
    } finally {
      _isStoppingInProgress = false;
    }
  }

  /// Restores wake-word monitoring after command finalization or TTS completion.
  Future<void> _restoreWakeWordMonitoring() async {
    if (_controllerDisposed) return;
    _isSessionActive = false;
    _greetingPending = false;
    _isSleepingPending = false;
    _turnCount = 0;

    if (_wakeWordService == null) {
      debugPrint('[ListeningController] Transitioning to idle state.');
      _emit(_state.copyWith(
        status: ListeningStatus.idle,
        audioEnergy: 0.0,
        isSessionActive: false,
      ));
      return;
    }

    try {
      final WakePhraseConfig savedPhrase = await _wakePhraseStorage.loadConfig();
      if (_wakeWordService.activeWakePhrase.id != savedPhrase.id) {
        await _wakeWordService.updateWakePhrase(savedPhrase);
      }
    } catch (e) {
      debugPrint('[ListeningController] Wake phrase reload warning: $e');
    }

    _wakeWordService.reset();
    _wakeWordService.resume();
    _continuousSilenceMs = 0;
    _sessionElapsedMs = 0;
    _consecutiveSpeechFrames = 0;
    _speechResumeFrames = 0;
    _hasSpeechOccurred = false;
    _recentDbfs.clear();

    // Verify hardware audio capture is active and healthy
    bool isCaptureActive = _audioCaptureService.status.isRecording;
    if (!isCaptureActive) {
      debugPrint('[ListeningController] Audio capture was stopped; attempting to restart for wakeWordMonitoring...');
      try {
        await startWakeWordMonitoring();
        isCaptureActive = _audioCaptureService.status.isRecording;
      } catch (e) {
        debugPrint('[ListeningController ERROR] Failed to restart audio capture for wake-word: $e');
        isCaptureActive = false;
      }
    } else {
      // Hardware capture is running: guarantee raw PCM and wake word streams are subscribed!
      if (_rawAudioSubscription == null) {
        debugPrint('[ListeningController] [WAKE_RECOVERY] Re-attaching raw PCM audio capture subscription for wake-word detector...');
        _rawAudioSubscription = _audioCaptureService.audioStream.listen(
          _onRawAudioReceived,
          onError: _onAudioError,
          cancelOnError: false,
        );
      }
      if (_wakeWordSubscription == null) {
        debugPrint('[ListeningController] [WAKE_RECOVERY] Re-attaching KWS wake word event subscription...');
        _wakeWordSubscription = _wakeWordService.wakeWordStream.listen(
          _onWakeWordTriggered,
          onError: (dynamic err) => debugPrint('[ListeningController ERROR] KWS stream error: $err'),
          cancelOnError: false,
        );
      }
    }

    if (isCaptureActive) {
      debugPrint('[ListeningController] Audio stream healthy. Resuming wake-word detector ("Waiting to hear \'$wakeWordPhrase\'...").');
      _emit(_state.copyWith(
        status: ListeningStatus.wakeWordMonitoring,
        audioEnergy: 0.0,
        interimTranscript: '',
        clearError: true,
        canRetry: false,
        isSessionActive: false,
      ));
      debugPrint('[ListeningController] Retiring to wake-word standby: removing floating orb overlay.');
      _floatingOverlayService?.hideOverlay();
    } else {
      debugPrint('[ListeningController ERROR] Wake-word monitoring could not resume: Audio capture inactive');
      _emit(_state.copyWith(
        status: ListeningStatus.error,
        errorMessage: 'Wake-word detection unavailable: Microphone capture stopped',
        canRetry: true,
        audioEnergy: 0.0,
        isSessionActive: false,
      ));

      if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
        _floatingOverlayService?.updateOverlay(
          transcript: 'Wake-word detection unavailable',
          status: 'error',
          energy: 0.0,
          isFinal: true,
        );
      }
    }
  }

  /// Dispatches the understood final transcript to Performance Intelligence for device execution.
  /// Returns `false` if the turn was invalidated (e.g. by barge-in/cancel) before completion.
  Future<bool> _dispatchPerformanceAction(String transcript) async {
    debugPrint('[ListeningController] [ACTION_DISPATCH] Dispatching command to PerformanceCoordinator: "$transcript"');
    // 1. Initial persistence of conversation transcript
    await _conversationService?.addConversation(transcript);

    // 2. Performance action execution
    if (_performanceCoordinator != null) {
      final int turnId = ++_activeTurnId;
      try {
        final String textToProcess = transcript.trim();
        // Spoken Sleep Command fast-path
        if (MeaningResolver.isExplicitSleepCommand(textToProcess)) {
          debugPrint('[ListeningController] Spoken sleep command detected: "$textToProcess"');
          const String farewell = "I'm going to sleep now. Say Jarvis whenever you need me.";
          await _conversationService?.updateLatestAction(
            actionStatus: 'success',
            actionSummary: farewell,
          );
          await goToSleep(farewell: farewell);
          return true;
        }

        _emit(_state.copyWith(
          status: ListeningStatus.thinking,
          isSessionActive: _isSessionActive,
        ));
        if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
          _floatingOverlayService?.updateOverlay(
            transcript: transcript,
            status: 'thinking',
          );
        }

        final String? imageToSend = _attachedImageBase64;
        _attachedImageBase64 = null; // Consume attachment for this turn

        final ActionExecutionResult result =
            await _performanceCoordinator.processAndExecute(transcript, imageBase64: imageToSend);
        if (_controllerDisposed || turnId != _activeTurnId) {
          debugPrint('[ListeningController] Discarding stale LLM response for turn #$turnId (active=#$_activeTurnId).');
          return false;
        }
        debugPrint(
          '[ListeningController] [ACTION_RESULT] status=${result.status.name}, msg="${result.message}", speech="${result.speechResponse}"',
        );

        // Check if sleep command was executed via reasoning or plan
        final bool isSleep = result.platformResult?['isSleep'] == true ||
            (result.speechResponse != null && result.speechResponse!.contains('[SLEEP]'));

        if (isSleep) {
          final String cleanResponse = (result.speechResponse ?? result.message)
              .replaceAll('[SLEEP]', '')
              .trim();
          final String farewell = cleanResponse.isNotEmpty
              ? cleanResponse
              : "I'm going to sleep now. Say Jarvis whenever you need me.";
          await _conversationService?.updateLatestAction(
            actionStatus: result.status.name,
            actionSummary: farewell,
          );
          await goToSleep(farewell: farewell);
          return true;
        }

        final bool isPhoneCallPlaced = result.isSuccess &&
            (result.platformResult?['phoneNumber'] != null ||
                result.platformResult?['phone_number'] != null ||
                result.message.toLowerCase().startsWith('calling '));
        if (isPhoneCallPlaced) {
          final String callSummary = (result.speechResponse ?? result.message).trim();
          await _conversationService?.updateLatestAction(
            actionStatus: result.status.name,
            actionSummary: callSummary,
          );
          debugPrint(
            '[ListeningController] Phone call placed in Classic mode; immediately deactivating session to wake-word standby.',
          );
          _isSessionActive = false;
          await _terminateSession(restoreStandby: true);
          return true;
        }

        _turnCount++;

        final String cleanResponse = (result.speechResponse ?? result.message)
            .replaceAll('[SLEEP]', '')
            .trim();

        if (!_controllerDisposed) {
          _emit(_state.copyWith(
            status: result.status == ActionExecutionStatus.clarificationRequired
                ? ListeningStatus.awaitingConfirmation
                : ListeningStatus.speaking,
            latestActionResult: result,
            isSessionActive: _isSessionActive,
            conversationTurnCount: _turnCount,
          ));
        }

        // 3. Update conversation entry with execution status and summary
        await _conversationService?.updateLatestAction(
          actionStatus: result.status.name,
          actionSummary: cleanResponse,
        );

        // 4. Keep floating overlay active with exact complete assistant response text
        if (isEffectivelyInBackground || (_floatingOverlayService?.isOverlayShowing ?? false)) {
          _isOverlayShowingResponse = true;
          _floatingOverlayService?.updateOverlay(
            transcript: cleanResponse,
            status: isSleep ? 'returningToSleep' : 'speaking',
            isFinal: true,
          );
        }
      } catch (e) {
        debugPrint('[ListeningController ERROR] Performance action dispatch failed: $e');
        await _conversationService?.updateLatestAction(
          actionStatus: 'failure',
          actionSummary: 'Action execution failed: $e',
        );
      }
    }
    return true;
  }

  /// Cancels recording immediately, discards buffered audio, and resets state.
  Future<void> cancelListening() async {
    if (_controllerDisposed) return;
    debugPrint('[ListeningController] [SESSION_SHUTDOWN] cancelListening() invoked. Releasing active ASR session and restoring standby.');
    await _terminateSession(restoreStandby: true);
  }

  /// Canonical teardown method executing identical session termination logic
  /// whether invoked by manual overlay dismissal ('X') or spoken "Go to sleep".
  Future<void> _terminateSession({bool restoreStandby = true}) async {
    _isOverlayShowingResponse = false;
    _speechCompletionPending = false;
    _isSessionActive = false;
    _greetingPending = false;
    _isSleepingPending = false;
    _isStartingAsrSession = false;
    _hasSavedSessionTranscript = false;
    _lastDispatchedTranscript = null;
    _lastDispatchedTime = null;
    _turnCount = 0;

    _contextTracker.endSession();
    _performanceCoordinator?.toolOrchestrator?.ledger.clear();

    _turnDebounceTimer?.cancel();
    _turnDebounceTimer = null;
    _continuationTimer?.cancel();
    _continuationTimer = null;
    _cancelInactivitySleepTimer();
    _floatingOverlayService?.hideOverlay();
    _stopDurationTimer();
    _cleanupAsrSubscriptions();
    await _ttsService.stop();

    if (_useGeminiLive) {
      _pendingGeminiConfirmation = null;
      _lastGeminiInputTranscript = '';
      _pendingGeminiUserTurn = '';
      _lastGeminiOutputTranscript = '';
      _lastGeminiSourceSummary = '';
      _awaitingGeminiToolResponse = false;
      _geminiToolRoundsThisTurn = 0;
      _geminiPostSpeakGuardUntil = null;
      _geminiToolWatchdogTimer?.cancel();
      _geminiToolWatchdogTimer = null;
      _recentGeminiToolExecutions.clear();
      await _liveEventSub?.cancel();
      _liveEventSub = null;
      await _liveAudioErrorSub?.cancel();
      _liveAudioErrorSub = null;
      await _liveAudioPlayer?.stopAndFlush();
      await _geminiLiveProvider?.disconnect();
    }

    try {
      final AsrProvider? asr = _activeAsrProvider;
      if (asr != null) {
        await asr.stopTranscription();
      }
      _audioProcessor.cancel();
      if (_wakeWordService == null) {
        await _audioCaptureService.cancel();
      }
    } catch (e) {
      debugPrint('[ListeningController] Error terminating session: $e');
    } finally {
      _continuousSilenceMs = 0;
      _sessionElapsedMs = 0;
      _consecutiveSpeechFrames = 0;
      _speechResumeFrames = 0;
      _hasSpeechOccurred = false;

      if (restoreStandby && !_controllerDisposed) {
        _emit(_state.copyWith(
          status: ListeningStatus.idle,
          audioEnergy: 0.0,
          interimTranscript: '',
          recordingDuration: Duration.zero,
          clearError: true,
          canRetry: false,
          isSessionActive: false,
        ));
        if (_wakeWordService != null) {
          debugPrint('[ListeningController] Resuming wakeWordMonitoring after session termination.');
          await _restoreWakeWordMonitoring();
        }
      }
    }
  }

  /// Clears recognized transcript history.
  void clearTranscript() {
    if (_controllerDisposed) return;
    _emit(_state.copyWith(
      interimTranscript: '',
      finalTranscript: '',
      clearActionResult: true,
    ));
  }

  /// Changes the candidate speech provider currently under evaluation.
  void selectCandidate(SpeechProviderType candidate) {
    if (_controllerDisposed || _state.activeCandidate == candidate) return;
    if (_state.isListening || _state.isConnecting) {
      debugPrint('[ListeningController] Cannot switch provider during active listening session.');
      return;
    }
    debugPrint('[ListeningController] Switching active ASR candidate to: ${candidate.displayName}');
    _emit(_state.copyWith(
      activeCandidate: candidate,
      clearError: true,
    ));
  }

  /// Retries after an error or permission denial.
  Future<void> retry() async {
    if (_controllerDisposed || _isStartingAsrSession) return;
    debugPrint('[ListeningController] retry() requested.');

    final AsrProvider? asr = _activeAsrProvider;
    if (!_useGeminiLive && asr is AssemblyAiStreamingAsrProvider && asr.isConcurrencyBackoffActive) {
      final int remaining = asr.concurrencyBackoffUntil!.difference(DateTime.now()).inSeconds + 1;
      if (remaining > 0) {
        debugPrint('[ListeningController] AssemblyAI concurrency cooldown active (${remaining}s remaining). Rejecting immediate retry.');
        _emit(_state.copyWith(
          errorMessage: 'Too many concurrent sessions. Cooldown active (${remaining}s remaining).',
          canRetry: false,
        ));
        return;
      }
    }

    _cooldownTimer?.cancel();
    _cooldownTimer = null;

    await cancelListening();
    if (_wakeWordService != null) {
      await startWakeWordMonitoring();
    } else {
      await startListening();
    }
  }

  /// Synchronizes the latest completed conversation and assistant action result
  /// from persistent storage to active state (used when returning to or reopening the app).
  Future<void> syncLatestConversation() async {
    if (_conversationService == null) return;
    try {
      final List<ConversationItem> items =
          await _conversationService.loadConversations();
      if (items.isNotEmpty) {
        final ConversationItem latest = items.first;
        if (_state.finalTranscript.isEmpty || _state.latestActionResult == null) {
          ActionExecutionStatus actionStatus = ActionExecutionStatus.success;
          if (latest.actionStatus != null) {
            actionStatus = ActionExecutionStatus.values.firstWhere(
              (e) => e.name == latest.actionStatus,
              orElse: () => ActionExecutionStatus.success,
            );
          }
          final ActionExecutionResult restoredResult = ActionExecutionResult(
            status: actionStatus,
            message: latest.actionSummary ?? '',
            speechResponse: latest.actionSummary,
          );
          _emit(_state.copyWith(
            finalTranscript: _state.finalTranscript.isNotEmpty
                ? _state.finalTranscript
                : latest.text,
            latestActionResult: _state.latestActionResult ?? restoredResult,
          ));
        }
      }
    } catch (e) {
      debugPrint('[ListeningController] syncLatestConversation error: $e');
    }
  }

  String _buildGeminiToolDedupKey(String toolName, Map<String, dynamic> args) {
    final List<String> keys = args.keys
        .where((String k) => k != 'confirmation')
        .toList()
      ..sort();
    final String serialized = keys.map((String k) => '$k=${args[k]}').join('&');
    return '$toolName|$serialized';
  }

  @override
  void dispose() {
    if (_controllerDisposed) return;
    _controllerDisposed = true;

    if (_instance == this) {
      _instance = null;
    }

    _ttsSpeakingSubscription?.cancel();
    _ttsSpeakingSubscription = null;
    _activeTurnId++;
    _ttsTransitionGeneration++;
    _turnDebounceTimer?.cancel();
    _turnDebounceTimer = null;
    _continuationTimer?.cancel();
    _continuationTimer = null;
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _wakeWordCooldownTimer?.cancel();
    _wakeWordCooldownTimer = null;
    _cancelInactivitySleepTimer();
    _geminiToolWatchdogTimer?.cancel();
    _geminiToolWatchdogTimer = null;
    _onsetRingBuffer.clear();

    _floatingOverlayService?.hideOverlay();
    _stopDurationTimer();
    _cleanupSubscriptions();

    _audioProcessor.dispose();
    _audioCaptureService.dispose();
    _wakeWordService?.dispose();
    _liveEventSub?.cancel();
    _liveEventSub = null;
    _liveAudioErrorSub?.cancel();
    _liveAudioErrorSub = null;
    _liveAudioPlayer?.dispose();
    _geminiLiveProvider?.dispose();
    _asrProvider?.dispose();
    if (_asrProviders != null) {
      for (final AsrProvider provider in _asrProviders.values) {
        if (provider != _asrProvider) {
          provider.dispose();
        }
      }
    }

    super.dispose();
  }
}

class _PendingGeminiConfirmation {
  final String toolName;
  final Map<String, dynamic> args;
  final String prompt;
  final DateTime createdAt;

  const _PendingGeminiConfirmation({
    required this.toolName,
    required this.args,
    required this.prompt,
    required this.createdAt,
  });

  bool get isExpired => DateTime.now().difference(createdAt).inMinutes >= 2;
}
