/// The candidate and active cloud ASR providers for SiriBot Online.
enum SpeechProviderType {
  /// AssemblyAI Real-Time Streaming (v3 WebSocket).
  assemblyAi,

  /// Microsoft Azure AI Speech (Cognitive Services Speech-to-Text).
  azureSpeech,

  /// Google Cloud Speech-to-Text (v2 streaming API).
  googleCloudStt,

  /// Deepgram Nova-2 (Live WebSocket streaming).
  deepgram;

  String get displayName {
    switch (this) {
      case SpeechProviderType.assemblyAi:
        return 'AssemblyAI Streaming (v3)';
      case SpeechProviderType.azureSpeech:
        return 'Azure AI Speech';
      case SpeechProviderType.googleCloudStt:
        return 'Google Cloud Speech-to-Text';
      case SpeechProviderType.deepgram:
        return 'Deepgram';
    }
  }

  String get shortName {
    switch (this) {
      case SpeechProviderType.assemblyAi:
        return 'AssemblyAI';
      case SpeechProviderType.azureSpeech:
        return 'Azure';
      case SpeechProviderType.googleCloudStt:
        return 'Google Cloud';
      case SpeechProviderType.deepgram:
        return 'Deepgram';
    }
  }

  /// Candidate evaluation notes.
  String get candidateDescription {
    switch (this) {
      case SpeechProviderType.assemblyAi:
        return 'Flagship Universal-3.6 Pro real-time streaming over WebSocket with short-lived session tokens.';
      case SpeechProviderType.azureSpeech:
        return 'Enterprise-grade real-time streaming with SDK & WebSocket, multi-language support, custom acoustic models.';
      case SpeechProviderType.googleCloudStt:
        return 'High accuracy, gRPC streaming recognize, robust punctuation and multi-channel recognition.';
      case SpeechProviderType.deepgram:
        return 'Ultra-low latency live WebSocket streaming (Nova-2), cost-effective, optimized for conversational voice bots.';
    }
  }
}
