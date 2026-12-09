import '../../../performance/domain/models/action_execution_result.dart';
import '../../data/models/speech_provider_type.dart';

/// Represents the high-level status of the voice listening pipeline.
/// Incorporates full Jarvis conversational lifecycle states:
/// SLEEPING, WAKING, LISTENING, THINKING, EXECUTING, AWAITING_INPUT,
/// AWAITING_CONFIRMATION, SPEAKING, RETURNING_TO_SLEEP, ERROR.
enum ListeningStatus {
  /// Waiting for user interaction.
  idle,

  /// Actively monitoring microphone on-device for wake word (SLEEPING).
  wakeWordMonitoring,
  sleeping,

  /// Wake word detected, waking up / preparing greeting (WAKING).
  wakeWordDetected,
  waking,

  /// Connecting to AssemblyAI WebSocket session.
  connecting,

  /// Actively recording microphone audio and streaming chunks to cloud ASR (LISTENING).
  listening,

  /// Recording has stopped, awaiting final recognition results.
  stopping,

  /// Processing final transcription from ASR engine.
  transcribing,

  /// Analyzing context, calling LLM / Groq reasoning (THINKING).
  thinking,

  /// Executing registered tool or device capability (EXECUTING).
  executing,

  /// Active session waiting for user follow-up turn (AWAITING_INPUT).
  awaitingInput,

  /// Waiting for user confirmation on consequential action (AWAITING_CONFIRMATION).
  awaitingConfirmation,

  /// Spoken TTS output is active (SPEAKING).
  speaking,

  /// Gracefully ending active session and returning to standby (RETURNING_TO_SLEEP).
  returningToSleep,

  /// Microphone permission request dialog in flight.
  requestingPermission,

  /// Microphone permission was denied by user.
  permissionDenied,

  /// Error occurred (permission, hardware, wake-word, or network).
  error;

  bool get isListening => this == ListeningStatus.listening;
  bool get isConnecting => this == ListeningStatus.connecting;
  bool get isMonitoring =>
      this == ListeningStatus.wakeWordMonitoring || this == ListeningStatus.sleeping;
  bool get isIdle => this == ListeningStatus.idle;
  bool get isSleeping =>
      this == ListeningStatus.sleeping || this == ListeningStatus.wakeWordMonitoring;
  bool get isWaking =>
      this == ListeningStatus.waking || this == ListeningStatus.wakeWordDetected;
  bool get isThinking => this == ListeningStatus.thinking;
  bool get isExecuting => this == ListeningStatus.executing;
  bool get isAwaitingInput => this == ListeningStatus.awaitingInput;
  bool get isAwaitingConfirmation => this == ListeningStatus.awaitingConfirmation;
  bool get isSpeaking => this == ListeningStatus.speaking;
  bool get isReturningToSleep => this == ListeningStatus.returningToSleep;
  bool get isProcessing =>
      this == ListeningStatus.stopping ||
      this == ListeningStatus.transcribing ||
      this == ListeningStatus.thinking ||
      this == ListeningStatus.executing;
  bool get hasError =>
      this == ListeningStatus.error || this == ListeningStatus.permissionDenied;
}

/// Immutable state snapshot of the listening intelligence feature.
class ListeningState {
  final ListeningStatus status;
  final double audioEnergy;
  final String interimTranscript;
  final String finalTranscript;
  final String? errorMessage;
  final bool canRetry;
  final SpeechProviderType activeCandidate;
  final Duration recordingDuration;
  final ActionExecutionResult? latestActionResult;
  final bool isSessionActive;
  final int conversationTurnCount;
  final String? pendingConfirmationAction;

  const ListeningState({
    this.status = ListeningStatus.idle,
    this.audioEnergy = 0.0,
    this.interimTranscript = '',
    this.finalTranscript = '',
    this.errorMessage,
    this.canRetry = false,
    this.activeCandidate = SpeechProviderType.assemblyAi,
    this.recordingDuration = Duration.zero,
    this.latestActionResult,
    this.isSessionActive = false,
    this.conversationTurnCount = 0,
    this.pendingConfirmationAction,
  });

  /// True if microphone is actively capturing audio for ASR.
  bool get isListening => status.isListening;

  /// True if establishing connection to AssemblyAI WebSocket.
  bool get isConnecting => status.isConnecting;

  /// True if monitoring on-device for wake word.
  bool get isMonitoring => status.isMonitoring;

  /// True if idle and ready to start listening.
  bool get isIdle => status.isIdle;

  /// True if permission was denied.
  bool get isPermissionDenied => status == ListeningStatus.permissionDenied;

  /// True if an error occurred.
  bool get hasError => status.hasError;

  /// True if there is any transcript text available (interim or final).
  bool get hasTranscript =>
      interimTranscript.isNotEmpty || finalTranscript.isNotEmpty;

  /// Formatted duration string (mm:ss).
  String get formattedDuration {
    final int minutes = recordingDuration.inMinutes;
    final int seconds = recordingDuration.inSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  ListeningState copyWith({
    ListeningStatus? status,
    double? audioEnergy,
    String? interimTranscript,
    String? finalTranscript,
    String? errorMessage,
    bool? canRetry,
    SpeechProviderType? activeCandidate,
    Duration? recordingDuration,
    ActionExecutionResult? latestActionResult,
    bool? isSessionActive,
    int? conversationTurnCount,
    String? pendingConfirmationAction,
    bool clearError = false,
    bool clearActionResult = false,
    bool clearPendingConfirmation = false,
  }) {
    return ListeningState(
      status: status ?? this.status,
      audioEnergy: audioEnergy ?? this.audioEnergy,
      interimTranscript: interimTranscript ?? this.interimTranscript,
      finalTranscript: finalTranscript ?? this.finalTranscript,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      canRetry: canRetry ?? this.canRetry,
      activeCandidate: activeCandidate ?? this.activeCandidate,
      recordingDuration: recordingDuration ?? this.recordingDuration,
      latestActionResult:
          clearActionResult ? null : (latestActionResult ?? this.latestActionResult),
      isSessionActive: isSessionActive ?? this.isSessionActive,
      conversationTurnCount: conversationTurnCount ?? this.conversationTurnCount,
      pendingConfirmationAction: clearPendingConfirmation
          ? null
          : (pendingConfirmationAction ?? this.pendingConfirmationAction),
    );
  }

  @override
  String toString() =>
      'ListeningState(status: $status, energy: ${audioEnergy.toStringAsFixed(2)}, '
      'duration: $formattedDuration, final: "$finalTranscript", interim: "$interimTranscript", '
      'error: $errorMessage, action: ${latestActionResult?.status}, sessionActive: $isSessionActive, '
      'turns: $conversationTurnCount, pendingConfirmation: $pendingConfirmationAction)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ListeningState &&
          runtimeType == other.runtimeType &&
          status == other.status &&
          audioEnergy == other.audioEnergy &&
          interimTranscript == other.interimTranscript &&
          finalTranscript == other.finalTranscript &&
          errorMessage == other.errorMessage &&
          canRetry == other.canRetry &&
          activeCandidate == other.activeCandidate &&
          recordingDuration == other.recordingDuration &&
          latestActionResult == other.latestActionResult &&
          isSessionActive == other.isSessionActive &&
          conversationTurnCount == other.conversationTurnCount &&
          pendingConfirmationAction == other.pendingConfirmationAction;

  @override
  int get hashCode =>
      status.hashCode ^
      audioEnergy.hashCode ^
      interimTranscript.hashCode ^
      finalTranscript.hashCode ^
      errorMessage.hashCode ^
      canRetry.hashCode ^
      activeCandidate.hashCode ^
      recordingDuration.hashCode ^
      latestActionResult.hashCode ^
      isSessionActive.hashCode ^
      conversationTurnCount.hashCode ^
      pendingConfirmationAction.hashCode;
}
