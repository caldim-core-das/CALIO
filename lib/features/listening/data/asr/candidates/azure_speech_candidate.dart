import '../asr_provider.dart';
import '../../models/speech_provider_type.dart';

/// Candidate ASR specification for Microsoft Azure AI Speech.
///
/// EVALUATION CRITERIA:
/// - Protocol: WebSocket Streaming / Speech SDK
/// - Endpoint: wss://{region}.stt.speech.microsoft.com/speech/recognition/conversation/cognitiveservices/v1
/// - Audio Format: audio/x-wav / raw PCM 16kHz 16-bit mono
/// - Interim hypothesis event: "speech.hypothesis"
/// - Final phrase event: "speech.phrase"
/// - Latency: ~250-350ms
/// - Status: Phase 1 Candidate (Unintegrated)
class AzureSpeechCandidate extends CandidateAsrProvider {
  final String? region;

  const AzureSpeechCandidate({this.region})
      : super(SpeechProviderType.azureSpeech);

  /// Target endpoint template for Phase 2 integration.
  String get endpointUrl =>
      'wss://${region ?? '{region}'}.stt.speech.microsoft.com/speech/recognition/conversation/cognitiveservices/v1';

  /// Required request headers schema for Azure Speech.
  Map<String, String> buildHeaders({required String subscriptionKey}) {
    return <String, String>{
      'Ocp-Apim-Subscription-Key': subscriptionKey,
      'X-ConnectionId': 'siribot-online',
    };
  }
}
