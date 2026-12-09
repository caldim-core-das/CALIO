import '../asr_provider.dart';
import '../../models/speech_provider_type.dart';

/// Candidate ASR specification for Google Cloud Speech-to-Text.
///
/// EVALUATION CRITERIA:
/// - Protocol: gRPC StreamingRecognize / HTTP/2 bidirectional stream
/// - Endpoint: speech.googleapis.com:443
/// - Audio Format: LINEAR16, 16000 Hz, 1 channel
/// - Interim results supported: streaming_config.interim_results = true
/// - Model choices: "latest_short", "chirp_2", "telephony"
/// - Latency: ~200-300ms
/// - Status: Phase 1 Candidate (Unintegrated)
class GoogleSttCandidate extends CandidateAsrProvider {
  final String? projectId;
  final String? model;

  const GoogleSttCandidate({
    this.projectId,
    this.model = 'latest_short',
  }) : super(SpeechProviderType.googleCloudStt);

  /// Target gRPC endpoint template for Phase 2 integration.
  String get grpcEndpoint => 'speech.googleapis.com:443';

  /// Standard configuration payload schema for StreamingRecognizeRequest.
  Map<String, dynamic> buildStreamingConfig() {
    return <String, dynamic>{
      'config': <String, dynamic>{
        'encoding': 'LINEAR16',
        'sampleRateHertz': 16000,
        'languageCode': 'en-US',
        'model': model,
      },
      'interimResults': true,
      'singleUtterance': false,
    };
  }
}
