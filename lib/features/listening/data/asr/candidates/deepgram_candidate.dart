import '../asr_provider.dart';
import '../../models/speech_provider_type.dart';

/// Candidate ASR specification for Deepgram Nova-2.
///
/// EVALUATION CRITERIA:
/// - Protocol: WebSocket Streaming
/// - Endpoint: wss://api.deepgram.com/v1/listen
/// - Audio Format: encoding=linear16&sample_rate=16000&channels=1
/// - Query Parameters: model=nova-2&interim_results=true&smart_format=true&endpointing=300
/// - Interim hypothesis event: is_final = false
/// - Final phrase event: is_final = true, speech_final = true
/// - Latency: ~150-250ms (Ultra-low latency)
/// - Status: Phase 1 Candidate (Unintegrated)
class DeepgramCandidate extends CandidateAsrProvider {
  final String model;
  final bool smartFormat;
  final int endpointingMs;

  const DeepgramCandidate({
    this.model = 'nova-2',
    this.smartFormat = true,
    this.endpointingMs = 300,
  }) : super(SpeechProviderType.deepgram);

  /// Target WebSocket streaming URI template with query parameters.
  Uri buildStreamingUri() {
    return Uri.parse(
      'wss://api.deepgram.com/v1/listen?'
      'encoding=linear16'
      '&sample_rate=16000'
      '&channels=1'
      '&model=$model'
      '&interim_results=true'
      '&smart_format=$smartFormat'
      '&endpointing=$endpointingMs',
    );
  }
}
