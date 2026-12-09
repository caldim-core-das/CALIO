import 'dart:async';
import '../../../email/domain/services/date_time_resolver.dart';
import '../../data/services/llm_reasoning_service.dart';
import 'conversation_context_tracker.dart';

/// Evaluation result from the [KnowledgeReasoningEngine].
class KnowledgeEvaluation {
  final bool isKnowledge;
  final bool isConversation;
  final bool isFollowUp;
  final bool isCapabilityQuery;
  final String? topic;
  final String answer;

  const KnowledgeEvaluation({
    required this.isKnowledge,
    this.isConversation = false,
    this.isFollowUp = false,
    this.isCapabilityQuery = false,
    this.topic,
    required this.answer,
  });

  const KnowledgeEvaluation.notHandled()
      : isKnowledge = false,
        isConversation = false,
        isFollowUp = false,
        isCapabilityQuery = false,
        topic = null,
        answer = '';
}

/// Conversational and technical knowledge reasoning engine with live Groq LLM integration.
class KnowledgeReasoningEngine {
  final LlmReasoningService? llmService;

  const KnowledgeReasoningEngine({this.llmService});

  /// Evaluates whether an utterance is a time inquiry.
  static bool isTimeQuery(String lower) {
    final String clean = lower.replaceAll(RegExp(r'[?!.,]'), '').trim();
    return clean == 'what time is it' ||
        clean == 'what time is it now' ||
        clean == 'what is the time' ||
        clean == 'tell me the time' ||
        clean == 'current time' ||
        clean == 'whats the time' ||
        clean == 'what is current time' ||
        clean == 'time please';
  }

  /// Evaluates whether an utterance is a general knowledge question or inquiry.
  static bool isKnowledgeQuery(String text) {
    final String lower = text.trim().toLowerCase().replaceAll(RegExp(r'[?!.,]'), '').trim();
    if (isTimeQuery(lower)) return true;
    final RegExp qPattern = RegExp(
      r'^(?:what|why|how|when|where|who|which|explain|define|tell\s+me\s+about|describe|calculate|can\s+you\s+explain|difference|differences|compare|contrast)\b',
      caseSensitive: false,
    );
    if (qPattern.hasMatch(lower) || text.contains('?')) return true;
    if (lower.contains('difference between') ||
        lower.contains('differences between') ||
        lower.contains(' versus ') ||
        lower.contains(' vs ') ||
        lower.contains('compare ') ||
        lower.contains('compared to')) {
      return true;
    }
    if (lower.contains('plus') || lower.contains('minus') || lower.contains('multiplied') || lower.contains('divided')) return true;
    if (lower.contains('rag') || lower.contains('jwt') || lower.contains('docker') || lower.contains('microservice') ||
        lower.contains('python') || lower.contains('javascript') || lower.contains('kotlin') || lower.contains('flutter')) {
      return true;
    }
    return false;
  }

  /// Formats the local device time cleanly for spoken output (e.g., "9:42 PM").
  static String formatDeviceTime([DateTime? time]) {
    return DateTimeResolver.formatTime12h(time);
  }

  /// Asynchronously evaluates an utterance using the online Groq LLM service.
  /// General knowledge questions, arithmetic, and contextual follow-ups route to the real LLM.
  Future<KnowledgeEvaluation> evaluateAsync(
    String text, {
    ConversationContextTracker? contextTracker,
    String? currentDeviceTime,
  }) async {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return const KnowledgeEvaluation.notHandled();
    final String lower = trimmed.toLowerCase().replaceAll(RegExp(r'[?!.,]'), '').trim();

    // 1. Local device time inquiry
    if (isTimeQuery(lower)) {
      return KnowledgeEvaluation(
        isKnowledge: true,
        topic: 'time',
        answer: 'The current time is ${formatDeviceTime()}.',
      );
    }

    // 2. Conversational greetings and banter
    final KnowledgeEvaluation? banter = _checkConversation(lower);
    if (banter != null) return banter;

    // 3. Truthful Capability & Live Online checks
    final KnowledgeEvaluation? cap = _checkTruthfulCapability(lower);
    if (cap != null) return cap;

    // 4. Follow-up query without prior topic asks for clarification
    if (_isFollowUpQuery(lower) &&
        (contextTracker?.lastKnowledgeTopic == null ||
            contextTracker!.lastKnowledgeTopic!.isEmpty)) {
      return const KnowledgeEvaluation(
        isKnowledge: true,
        isFollowUp: true,
        answer: 'Could you specify which technology or topic you would like me to explain further?',
      );
    }

    // 5. Genuine LLM reasoning via Groq
    final LlmReasoningService service = llmService ?? BackendLlmReasoningService();

    // Format multi-turn conversation history for context
    List<Map<String, String>>? history;
    if (contextTracker != null && contextTracker.history.isNotEmpty) {
      history = <Map<String, String>>[];
      for (final Map<String, String> turn in contextTracker.history) {
        final String? u = turn['user'];
        final String? a = turn['assistant'];
        if (u != null && u.isNotEmpty) {
          history.add(<String, String>{'role': 'user', 'content': u});
        }
        if (a != null && a.isNotEmpty) {
          history.add(<String, String>{'role': 'assistant', 'content': a});
        }
      }
    }

    final String deviceTime = currentDeviceTime ?? DateTimeResolver.formatCurrentDeviceContext();
    final LlmReasoningResult result = await service.query(
      prompt: trimmed,
      conversationHistory: history,
      currentDeviceTime: deviceTime,
    );

    if (result.isSuccess && result.answer.isNotEmpty) {
      final String? topic = _extractTopic(lower, trimmed) ?? contextTracker?.lastKnowledgeTopic;
      return KnowledgeEvaluation(
        isKnowledge: true,
        isFollowUp: _isFollowUpQuery(lower),
        topic: topic,
        answer: result.answer,
      );
    } else {
      // If service fails or is offline and this is a knowledge question, return truthful connectivity status
      if (isKnowledgeQuery(trimmed)) {
        return const KnowledgeEvaluation(
          isKnowledge: true,
          answer: 'I am currently unable to answer that question. Please ensure the backend reasoning service is connected.',
        );
      }
      // If not a knowledge question, do not hijack action commands
      return const KnowledgeEvaluation.notHandled();
    }
  }

  /// Synchronous evaluation for local device time, greetings, and truthful capabilities.
  KnowledgeEvaluation evaluate(
    String text, {
    ConversationContextTracker? contextTracker,
  }) {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return const KnowledgeEvaluation.notHandled();
    final String lower = trimmed.toLowerCase().replaceAll(RegExp(r'[?!.,]'), '').trim();

    // 1. Device time queries
    if (isTimeQuery(lower)) {
      return KnowledgeEvaluation(
        isKnowledge: true,
        topic: 'time',
        answer: 'The current time is ${formatDeviceTime()}.',
      );
    }

    // 2. Conversational greetings and banter
    final KnowledgeEvaluation? banter = _checkConversation(lower);
    if (banter != null) return banter;

    // 3. Truthful Capability & Live Online checks
    final KnowledgeEvaluation? cap = _checkTruthfulCapability(lower);
    if (cap != null) return cap;

    // 4. Contextual Follow-Up questions (requires online LLM or prior context)
    if (_isFollowUpQuery(lower)) {
      final String? activeTopic = contextTracker?.lastKnowledgeTopic;
      if (activeTopic != null && activeTopic.isNotEmpty) {
        final String followUpAnswer = _resolveFollowUp(activeTopic, lower);
        return KnowledgeEvaluation(
          isKnowledge: true,
          isFollowUp: true,
          topic: activeTopic,
          answer: followUpAnswer,
        );
      }
      return const KnowledgeEvaluation(
        isKnowledge: true,
        isFollowUp: true,
        answer: 'Could you specify which technology or topic you would like me to explain further?',
      );
    }

    // 5. Genuinely phrased knowledge questions without backend connection
    if (isKnowledgeQuery(trimmed)) {
      return const KnowledgeEvaluation(
        isKnowledge: true,
        answer: 'I am currently unable to answer that question. Please ensure the backend reasoning service is connected.',
      );
    }

    return const KnowledgeEvaluation.notHandled();
  }

  String? _extractTopic(String lower, String raw) {
    if (lower.contains('rag')) return 'RAG';
    if (lower.contains('jwt')) return 'JWT';
    if (lower.contains('docker')) return 'Docker';
    if (lower.contains('rest api') || lower == 'what is an api') return 'REST API';
    if (lower.contains('machine learning')) return 'Machine Learning';
    if (lower.contains('llm') || lower.contains('large language model')) return 'LLM';
    if (lower.contains('vector database')) return 'Vector Database';
    if (lower.contains('microservice')) return 'Microservices';
    final RegExp qMatch = RegExp(
      r'^(?:what\s+is\s+(?:a\s+|an\s+|the\s+)?|explain\s+(?:how\s+)?|tell\s+me\s+about\s+)(.*)$',
      caseSensitive: false,
    );
    final Match? m = qMatch.firstMatch(raw.replaceAll(RegExp(r'[?!.,]'), '').trim());
    if (m != null) {
      return m.group(1)!.trim();
    }
    return null;
  }

  bool _isFollowUpQuery(String lower) {
    return lower.contains('its advantages') ||
        lower.contains('the advantages') ||
        lower.contains('its benefits') ||
        lower.contains('the benefits') ||
        lower.contains('its pros and cons') ||
        lower.contains('the pros and cons') ||
        lower.contains('how does it work') ||
        lower.contains('tell me more about it') ||
        lower.contains('its disadvantages') ||
        lower.contains('why should i use it');
  }

  String _resolveFollowUp(String topic, String query) {
    final String lowerTopic = topic.toLowerCase();
    final bool isPros = query.contains('advantage') ||
        query.contains('benefit') ||
        query.contains('pro') ||
        query.contains('why should i use');
    final bool isCons = query.contains('disadvantage') ||
        query.contains('con') ||
        query.contains('drawback');

    if (lowerTopic.contains('rag')) {
      if (isPros) {
        return 'The main advantages of RAG include providing real-time, domain-specific knowledge without costly model retraining, significantly reducing factual hallucinations by grounding responses in verified documents, and offering clear citations for trust.';
      }
      if (isCons) {
        return 'The trade-offs of RAG include increased retrieval latency, dependency on high-quality embeddings and indexing, and potential context window saturation with irrelevant chunks.';
      }
      return 'RAG works by converting user queries into vector embeddings, retrieving the top relevant document chunks from a vector database, and passing both the user prompt and retrieved context into the LLM to generate a grounded response.';
    }

    if (lowerTopic.contains('jwt')) {
      if (isPros) {
        return 'The primary advantages of JWT are that it is completely stateless, meaning servers do not need to query a session database, it is compact and easy to transmit in HTTP headers, and it allows decentralized cryptographic verification across microservices.';
      }
      if (isCons) {
        return 'The downsides of JWT are that tokens cannot be easily revoked before expiration without a blacklist, payload data is base64 encoded and visible unless encrypted, and token size can grow large with excessive claims.';
      }
      return 'A JWT works by encoding three parts separated by dots: a Header specifying the algorithm, a Payload containing user claims, and a Signature verified with a secret or public key to ensure tamper-proof authentication.';
    }

    if (lowerTopic.contains('docker')) {
      if (isPros) {
        return 'The key advantages of Docker are consistent development and production environments, lightweight resource utilization compared to full virtual machines, fast startup times, and seamless container orchestration.';
      }
      return 'Docker works by packaging an application and all its dependencies into standard lightweight containers running on the shared host OS kernel using Linux namespaces and cgroups.';
    }

    if (lowerTopic.contains('rest')) {
      if (isPros) {
        return 'REST API advantages include simplicity, universal HTTP verb standards (GET, POST, PUT, DELETE), stateless client-server separation, and robust caching mechanisms.';
      }
      return 'REST works over standard HTTP methods, allowing clients and servers to exchange data representations, usually in JSON format, statelessly.';
    }

    return 'Regarding $topic, its core benefits include modularity, standard architectural patterns, and reliable execution when applied appropriately in software engineering.';
  }

  KnowledgeEvaluation? _checkConversation(String lower) {
    if (lower.contains('how are you')) {
      return const KnowledgeEvaluation(
        isKnowledge: false,
        isConversation: true,
        answer: 'Hello! I am doing great and ready to assist you. What can I do for you today?',
      );
    }
    if (lower == 'hello' ||
        lower == 'hi' ||
        lower == 'hey' ||
        lower == 'hey siri' ||
        lower == 'hello siribot' ||
        lower.startsWith('hello ') ||
        lower.startsWith('hi ')) {
      return const KnowledgeEvaluation(
        isKnowledge: false,
        isConversation: true,
        answer: 'Hello! How can I help you today?',
      );
    }
    if (lower == 'good morning' || lower == 'good afternoon' || lower == 'good evening') {
      return KnowledgeEvaluation(
        isKnowledge: false,
        isConversation: true,
        answer: 'Good ${_extractGreetingTime(lower)}! How can I assist you?',
      );
    }
    if (lower == 'how are you' || lower == 'how are you doing') {
      return const KnowledgeEvaluation(
        isKnowledge: false,
        isConversation: true,
        answer: 'I am doing great and ready to assist you. What can I do for you?',
      );
    }
    if (lower == 'who are you' || lower == 'what is your name') {
      return const KnowledgeEvaluation(
        isKnowledge: false,
        isConversation: true,
        answer: 'I am SiriBot, your intelligent voice assistant running on your device.',
      );
    }
    if (lower == 'thank you' || lower == 'thanks' || lower == 'thank you very much') {
      return const KnowledgeEvaluation(
        isKnowledge: false,
        isConversation: true,
        answer: "You're welcome! Let me know if you need anything else.",
      );
    }
    return null;
  }

  String _extractGreetingTime(String lower) {
    if (lower.contains('morning')) return 'morning';
    if (lower.contains('afternoon')) return 'afternoon';
    return 'evening';
  }

  KnowledgeEvaluation? _checkTruthfulCapability(String lower) {
    if (lower == 'what can you do' || lower == 'what are your capabilities' || lower == 'help') {
      return const KnowledgeEvaluation(
        isKnowledge: true,
        isCapabilityQuery: true,
        answer:
            'I can launch apps, make phone calls, send messages, set alarms, manage settings, retrieve live weather and current news, and answer questions across broad domains.',
      );
    }
    return null;
  }
}
