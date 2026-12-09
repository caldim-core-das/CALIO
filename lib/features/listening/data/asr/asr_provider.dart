import 'dart:async';

import '../../../../core/errors/failures.dart';
import '../models/audio_chunk.dart';
import '../models/speech_provider_type.dart';
import '../models/transcription_result.dart';

/// Provider-independent contract for cloud Automatic Speech Recognition (ASR).
abstract class AsrProvider {
  /// The specific speech provider type.
  SpeechProviderType get providerType;

  /// User-facing display name.
  String get displayName;

  /// Whether the provider supports live interim hypothesis streaming.
  bool get isStreamingSupported;

  /// Pre-initialization hook (validates configuration, pre-warms socket).
  Future<void> initialize();

  /// Starts streaming transcription on an incoming [AudioChunk] stream.
  /// Emits [TranscriptionResult]s containing both interim and final results.
  Stream<TranscriptionResult> startTranscription(Stream<AudioChunk> audioStream);

  /// Requests the ASR engine to finalize transcription and close the session.
  Future<void> stopTranscription();

  /// Cleans up active network connections, sockets, and resources.
  Future<void> dispose();

  /// Whether an active streaming session is currently connected.
  bool get isSessionActive => false;

  /// Whether the session is currently paused (audio frame transmission muted).
  bool get isPaused => false;

  /// Pauses audio transmission to the ASR engine (e.g. during TTS playback in multi-turn conversation).
  void pauseTranscription() {}

  /// Resumes audio transmission to the ASR engine on an existing active session.
  void resumeTranscription() {}

  /// Requests the ASR engine to force an immediate endpoint on buffered speech without terminating the session.
  Future<void> forceEndpoint() async {}
}

/// Base class for Phase 1 candidate providers.
/// Preserves the architectural specification for each provider candidate
/// while preventing integration or fake transcriptions until Phase 2 approval.
abstract class CandidateAsrProvider implements AsrProvider {
  @override
  final SpeechProviderType providerType;

  const CandidateAsrProvider(this.providerType);

  @override
  String get displayName => providerType.displayName;

  @override
  bool get isStreamingSupported => true;

  @override
  Future<void> initialize() async {
    // Candidates are evaluated during Phase 1. Real network connections and
    // credential integration begin in Phase 2 upon provider selection.
  }

  @override
  Stream<TranscriptionResult> startTranscription(Stream<AudioChunk> audioStream) {
    throw UnintegratedProviderException(
      displayName,
      'Provider integration is scheduled for Phase 2. Candidates are currently being evaluated.',
    );
  }

  @override
  Future<void> stopTranscription() async {}

  @override
  Future<void> dispose() async {}

  @override
  bool get isPaused => false;

  @override
  bool get isSessionActive => false;

  @override
  void pauseTranscription() {}

  @override
  void resumeTranscription() {}

  @override
  Future<void> forceEndpoint() async {}
}
