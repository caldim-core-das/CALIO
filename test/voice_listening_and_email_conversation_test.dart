import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/tts_service.dart';
import 'package:online_siribot/features/listening/data/asr/asr_provider.dart';
import 'package:online_siribot/features/listening/data/models/audio_chunk.dart';
import 'package:online_siribot/features/listening/data/models/audio_config.dart';
import 'package:online_siribot/features/listening/data/models/speech_provider_type.dart';
import 'package:online_siribot/features/listening/data/models/transcription_result.dart';
import 'package:online_siribot/features/listening/data/services/audio_capture_service.dart';
import 'package:online_siribot/features/listening/data/services/audio_stream_processor.dart';
import 'package:online_siribot/features/listening/data/services/permission_service.dart';
import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/listening/domain/services/sentence_completeness_evaluator.dart';
import 'package:online_siribot/features/listening/domain/state/listening_state.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/conversation_context_tracker.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';

// =============================================================================
// Mock Implementations
// =============================================================================

class MockTtsService implements TtsService {
  final List<String> spokenTexts = <String>[];
  bool _speaking = false;

  @override
  bool get isSpeaking => _speaking;

  @override
  Stream<bool> get isSpeakingStream => Stream<bool>.value(_speaking);

  Stream<bool> get speakingStream => Stream<bool>.value(_speaking);

  @override
  Future<void> speak(String text) async {
    _speaking = true;
    spokenTexts.add(text);
    _speaking = false;
  }

  @override
  Future<void> stop() async {
    _speaking = false;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MockPermissionService implements PermissionService {
  @override
  Future<AppPermissionStatus> checkMicrophonePermission() async => AppPermissionStatus.granted;

  @override
  Future<AppPermissionStatus> requestMicrophonePermission() async => AppPermissionStatus.granted;
}

class MockAudioCaptureService implements AudioCaptureService {
  final StreamController<AudioCaptureStatus> _statusCtrl =
      StreamController<AudioCaptureStatus>.broadcast();
  final StreamController<Uint8List> _audioCtrl = StreamController<Uint8List>.broadcast();

  @override
  AudioCaptureStatus get status => AudioCaptureStatus.recording;

  @override
  Stream<AudioCaptureStatus> get statusStream => _statusCtrl.stream;

  @override
  Stream<Uint8List> get audioStream => _audioCtrl.stream;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> start({AudioConfig config = const AudioConfig()}) async {}

  @override
  Future<void> stop({bool force = false}) async {}

  @override
  Future<void> cancel({bool force = false}) async {}

  @override
  Future<void> dispose() async {
    await _statusCtrl.close();
    await _audioCtrl.close();
  }
}

class MockStreamingAsrProvider implements AsrProvider {
  final StreamController<TranscriptionResult> controller =
      StreamController<TranscriptionResult>.broadcast();
  int forceEndpointCalls = 0;
  int stopCalls = 0;
  bool _active = false;

  @override
  SpeechProviderType get providerType => SpeechProviderType.assemblyAi;

  @override
  String get displayName => 'Mock AssemblyAI Streaming';

  @override
  bool get isStreamingSupported => true;

  @override
  bool get isSessionActive => _active;

  @override
  bool isPaused = false;

  @override
  Future<void> initialize() async {}

  @override
  Stream<TranscriptionResult> startTranscription(Stream<AudioChunk> audioStream) {
    _active = true;
    return controller.stream;
  }

  @override
  Future<void> stopTranscription() async {
    stopCalls++;
    _active = false;
  }

  @override
  Future<void> dispose() async {
    _active = false;
    await controller.close();
  }

  @override
  void pauseTranscription() {
    isPaused = true;
  }

  @override
  void resumeTranscription() {
    isPaused = false;
  }

  @override
  Future<void> forceEndpoint() async {
    forceEndpointCalls++;
  }
}

class MockPlatformActionService implements PlatformActionService {
  final List<Map<String, dynamic>> composedEmails = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> setAlarms = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> composeEmail({
    required String recipient,
    required String subject,
    required String body,
    String? app,
  }) async {
    final Map<String, dynamic> payload = <String, dynamic>{
      'recipient': recipient,
      'subject': subject,
      'body': body,
      'app': app,
    };
    composedEmails.add(payload);
    return <String, dynamic>{
      'success': true,
      'recipient': recipient,
      'subject': subject,
      'body': body,
      'app': app,
      'message': 'Prepared email to $recipient in your email app. Please review and tap send.',
    };
  }

  @override
  Future<Map<String, dynamic>> setAlarm({
    required int hour,
    required int minutes,
    String? label,
    bool skipUi = false,
  }) async {
    final Map<String, dynamic> payload = <String, dynamic>{
      'hour': hour,
      'minutes': minutes,
      'label': label,
      'skipUi': skipUi,
    };
    setAlarms.add(payload);
    final String period = hour >= 12 ? 'PM' : 'AM';
    final int displayHour = (hour == 0 || hour == 12) ? 12 : (hour % 12);
    final String displayMinutes = minutes.toString().padLeft(2, '0');
    return <String, dynamic>{
      'success': true,
      'hour': hour,
      'minute': minutes,
      'message': 'Your alarm has been set for $displayHour:$displayMinutes $period.',
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class ScriptedLlmService implements LlmReasoningService {
  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    final String pLower = prompt.toLowerCase();
    if (pLower.contains('servers will be updated on friday night')) {
      return const LlmReasoningResult.success(
        answer: 'I am writing to inform you that our servers will be updated on Friday night. Please let me know if you have any questions.',
      );
    }
    if (pLower.contains('progressing well and implementation')) {
      return const LlmReasoningResult.success(
        answer: 'Hi, I am writing to update you that the project is progressing smoothly and implementation will begin next week. Best regards.',
      );
    }
    if (pLower.contains('delegated the subject') || (pLower.contains('subject') && pLower.contains('generate concise subject'))) {
      return const LlmReasoningResult.success(
        answer: 'Project Progress and Implementation Update',
      );
    }
    if (pLower.contains('user utterance: "for email of the body') ||
        pLower.contains('factual basis: no factual details') ||
        pLower.contains('write something professional')) {
      return const LlmReasoningResult.success(
        answer: 'I hope this email finds you well. I am reaching out to provide a brief update. Please let me know if you have any questions or require any further information.',
      );
    }
    if (pLower.contains('delegated the body') || pLower.contains('write the body yourself')) {
      return const LlmReasoningResult.success(
        answer: 'Hi, I am writing to update you that the project is progressing smoothly and implementation will begin next week. Best regards.',
      );
    }
    if (pLower.contains('subject') || pLower.contains('generate concise subject')) {
      return const LlmReasoningResult.success(
        answer: 'Project Progress and Implementation Update',
      );
    }
    return const LlmReasoningResult.success(
      answer: 'General dynamic answer from scripted LLM.',
    );
  }

  @override
  Future<LlmOrchestrationResult> orchestrate({
    required String prompt,
    List<Map<String, dynamic>>? tools,
    List<Map<String, dynamic>>? toolResults,
    List<Map<String, String>>? conversationHistory,
    String? persistentMemory,
    String? currentDeviceTime,
    String? model,
  }) async {
    final String pLower = prompt.toLowerCase();

    // Send email intent
    if (pLower.contains('send a mail') || pLower.contains('send an email')) {
      return const LlmOrchestrationResult.success(
        content: "Whom would you like to send this email to? Please tell me the recipient's email address.",
      );
    }

    // Set alarm intent
    if (pLower.contains('set an alarm') || pLower.contains('set alarm')) {
      return const LlmOrchestrationResult.success(
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_alarm_1',
            name: 'manage_alarm',
            arguments: <String, dynamic>{
              'action': 'set',
              'time': '6:00 AM',
              'hour': 6,
              'minutes': 0,
            },
          ),
        ],
      );
    }

    return const LlmOrchestrationResult.success(
      content: 'I have processed your request.',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FailingLlmService implements LlmReasoningService {
  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    return const LlmReasoningResult.failure(errorMessage: 'Network connection refused');
  }

  @override
  Future<LlmOrchestrationResult> orchestrate({
    required String prompt,
    List<Map<String, dynamic>>? tools,
    List<Map<String, dynamic>>? toolResults,
    List<Map<String, String>>? conversationHistory,
    String? persistentMemory,
    String? currentDeviceTime,
    String? model,
  }) async {
    return const LlmOrchestrationResult.failure(errorMessage: 'Network connection refused');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// =============================================================================
// Test Suites
// =============================================================================

void main() {
  group('SiriBot → Jarvis Voice Listening & Turn Debounce Tests', () {
    late MockStreamingAsrProvider mockAsr;
    late ListeningController controller;

    setUp(() {
      mockAsr = MockStreamingAsrProvider();
      controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: MockAudioCaptureService(),
        audioProcessor: AudioStreamProcessor(),
        asrProvider: mockAsr,
        ttsService: MockTtsService(),
        silenceThresholdMs: 1800,
        enableContinuousSession: false,
      );
    });

    tearDown(() {
      controller.dispose();
    });

    test('Accumulates multi-sentence turns without cutting off during pause', () async {
      await controller.startListening();

      // Turn 1 arrives: "I want to send an email to my manager"
      mockAsr.controller.add(TranscriptionResult(
        text: 'I want to send an email to my manager',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.finalTranscript, 'I want to send an email to my manager');
      // Should STILL be listening because turn debounce timer (1100ms) has not expired!
      expect(controller.state.status, ListeningStatus.listening);

      // User pauses for 300ms, then speaks turn 2
      await Future<void>.delayed(const Duration(milliseconds: 300));
      mockAsr.controller.add(TranscriptionResult(
        text: 'regarding the project progress',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Both segments accumulated!
      expect(controller.state.finalTranscript,
          'I want to send an email to my manager regarding the project progress');
      expect(controller.state.status, ListeningStatus.listening);
    });

    test('Interim hypothesis cancels turn debounce to allow continued speech', () async {
      await controller.startListening();

      // Segment 1 arrives final
      mockAsr.controller.add(TranscriptionResult(
        text: 'Please set an alarm',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.state.status, ListeningStatus.listening);

      // User starts speaking again after 400ms: interim arrives
      await Future<void>.delayed(const Duration(milliseconds: 400));
      mockAsr.controller.add(TranscriptionResult(
        text: 'for tomorrow',
        isFinal: false,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.interimTranscript, 'for tomorrow');
      // Listening is preserved
      expect(controller.state.status, ListeningStatus.listening);
    });

    test('Partial interim transcript triggers forceEndpoint safeguard', () async {
      await controller.startListening();

      // Only interim arrives (unfinalized speech)
      mockAsr.controller.add(TranscriptionResult(
        text: 'partial fragment',
        isFinal: false,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Invoke stopListening directly
      await controller.stopListening();

      // Verified: forceEndpoint was invoked to give ASR a chance to finalize
      expect(mockAsr.forceEndpointCalls, greaterThanOrEqualTo(1));
    });
  });

  group('SiriBot → Jarvis Speech Completeness & Incomplete Utterance Continuation Tests', () {
    late MockStreamingAsrProvider mockAsr;
    late MockTtsService mockTts;
    late ListeningController controller;

    setUp(() {
      mockAsr = MockStreamingAsrProvider();
      mockTts = MockTtsService();
      controller = ListeningController(
        permissionService: MockPermissionService(),
        audioCaptureService: MockAudioCaptureService(),
        audioProcessor: AudioStreamProcessor(),
        asrProvider: mockAsr,
        ttsService: mockTts,
        silenceThresholdMs: 1800,
        continuationTimeoutMs: 500, // Reduced continuation timeout for fast unit testing
        enableContinuousSession: false,
      );
    });

    tearDown(() {
      controller.dispose();
    });

    test('TEST A: "I want to send an email to..." does not trigger email slot questioning yet', () async {
      await controller.startListening();

      // User speaks incomplete fragment: "I want to send an email to..."
      mockAsr.controller.add(TranscriptionResult(
        text: 'I want to send an email to...',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 1. Controller recognized incomplete transcript
      expect(controller.state.finalTranscript, contains('I want to send an email to'));
      // 2. Controller must remain in listening state - NOT stopping or dispatching!
      expect(controller.state.status, ListeningStatus.listening);
      // 3. No TTS clarification or slot question dispatched yet!
      expect(mockTts.spokenTexts, isEmpty);
    });

    test('TEST B: Continuing with "Pathik at kartik@gmail.com" combines correctly with the previous fragment', () async {
      await controller.startListening();

      // Segment 1: Incomplete fragment
      mockAsr.controller.add(TranscriptionResult(
        text: 'I want to send an email to',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(controller.state.status, ListeningStatus.listening);
      expect(mockTts.spokenTexts, isEmpty);

      // User continues speaking: Segment 2 arrives
      mockAsr.controller.add(TranscriptionResult(
        text: 'Pathik at kartik@gmail.com',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Combined transcript preserves initial words without duplication
      expect(controller.state.finalTranscript,
          'I want to send an email to Pathik at kartik@gmail.com');
      // Now that it is complete, sentence completeness evaluates to true
      expect(SentenceCompletenessEvaluator.isComplete(controller.state.finalTranscript), isTrue);
    });

    test('TEST C: A completed command such as "Open YouTube" executes normally', () async {
      expect(SentenceCompletenessEvaluator.isComplete('Open YouTube'), isTrue);
      expect(SentenceCompletenessEvaluator.isIncomplete('Open YouTube'), isFalse);

      await controller.startListening();

      mockAsr.controller.add(TranscriptionResult(
        text: 'Open YouTube',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.finalTranscript, 'Open YouTube');
      expect(SentenceCompletenessEvaluator.isComplete(controller.state.finalTranscript), isTrue);
    });

    test('TEST D: A short natural pause does not prematurely end an incomplete sentence', () async {
      await controller.startListening();

      // User says: "Please open..." and pauses for 300ms
      mockAsr.controller.add(TranscriptionResult(
        text: 'Please open...',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 300));

      // Still listening during pause!
      expect(controller.state.status, ListeningStatus.listening);
      expect(mockTts.spokenTexts, isEmpty);

      // User finishes with "Settings"
      mockAsr.controller.add(TranscriptionResult(
        text: 'Settings',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.finalTranscript, contains('Please open Settings'));
      expect(SentenceCompletenessEvaluator.isComplete(controller.state.finalTranscript), isTrue);
    });

    test('TEST E: A genuinely abandoned incomplete sentence eventually receives a recovery prompt', () async {
      await controller.startListening();

      // User says: "I want to send an email to" and stays completely silent past continuationTimeoutMs (500ms in test)
      mockAsr.controller.add(TranscriptionResult(
        text: 'I want to send an email to',
        isFinal: true,
        provider: SpeechProviderType.assemblyAi,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(mockTts.spokenTexts, isEmpty);

      // Wait for continuation timeout to elapse (500ms + buffer)
      await Future<void>.delayed(const Duration(milliseconds: 600));

      // Recovery prompt spoken without forcing user to restart session with wake-word
      expect(mockTts.spokenTexts, isNotEmpty);
      expect(mockTts.spokenTexts.first.toLowerCase(), contains("i'm listening"));
      expect(mockTts.spokenTexts.first.toLowerCase(), contains('whom would you like to send'));
      // State returns to listening after prompt
      expect(controller.state.status, ListeningStatus.listening);
    });

    test('TEST F: TranscriptSegmentMerger merges successive segments without duplication or word loss', () {
      // 1. Appending distinct segments
      final String res1 = TranscriptSegmentMerger.merge(
        'I want to send an email to',
        'Pathik at kartik@gmail.com',
      );
      expect(res1, 'I want to send an email to Pathik at kartik@gmail.com');

      // 2. Expanding transcript where incoming contains previous
      final String res2 = TranscriptSegmentMerger.merge(
        'I want to send an email',
        'I want to send an email to my manager',
      );
      expect(res2, 'I want to send an email to my manager');

      // 3. Suffix/prefix overlapping words merged cleanly
      final String res3 = TranscriptSegmentMerger.merge(
        'I want to send an email',
        'an email to my manager',
      );
      expect(res3, 'I want to send an email to my manager');

      // 4. Identical duplicate segments
      final String res4 = TranscriptSegmentMerger.merge(
        'Open YouTube',
        'Open YouTube',
      );
      expect(res4, 'Open YouTube');
    });

    test('SentenceCompletenessEvaluator accurately detects diverse incomplete linguistic structures', () {
      // Trailing prepositions
      expect(SentenceCompletenessEvaluator.isIncomplete('I want to send an email to'), isTrue);
      expect(SentenceCompletenessEvaluator.isIncomplete('Can you help me with'), isTrue);
      expect(SentenceCompletenessEvaluator.isIncomplete('Tell me about'), isTrue);
      expect(SentenceCompletenessEvaluator.isIncomplete('Set an alarm for'), isTrue);

      // Trailing conjunctions
      expect(SentenceCompletenessEvaluator.isIncomplete('Open YouTube and'), isTrue);
      expect(SentenceCompletenessEvaluator.isIncomplete('Call mom or'), isTrue);

      // Trailing determiners & possessives
      expect(SentenceCompletenessEvaluator.isIncomplete('Send this to my'), isTrue);
      expect(SentenceCompletenessEvaluator.isIncomplete('Please open the'), isTrue);

      // Transitive verbs without objects
      expect(SentenceCompletenessEvaluator.isIncomplete('Please open'), isTrue);
      expect(SentenceCompletenessEvaluator.isIncomplete('Can you play'), isTrue);

      // Modals & infinitive markers
      expect(SentenceCompletenessEvaluator.isIncomplete('I need you to'), isTrue);
      expect(SentenceCompletenessEvaluator.isIncomplete('I would like to'), isTrue);

      // Complete counterparts
      expect(SentenceCompletenessEvaluator.isIncomplete('Open YouTube'), isFalse);
      expect(SentenceCompletenessEvaluator.isIncomplete('Set an alarm for 6 AM'), isFalse);
      expect(SentenceCompletenessEvaluator.isIncomplete('Difference between Python and JavaScript'), isFalse);
      expect(SentenceCompletenessEvaluator.isIncomplete('I want to send an email to kartik@gmail.com'), isFalse);
    });
  });

  group('SiriBot → Jarvis Natural Multi-Turn Email Workflow & Slot Corrections', () {
    late ConversationContextTracker contextTracker;
    late CapabilityRegistry capabilityRegistry;
    late MockPlatformActionService platformService;
    late ToolOrchestrator orchestrator;

    setUp(() {
      contextTracker = ConversationContextTracker();
      platformService = MockPlatformActionService();
      capabilityRegistry = CapabilityRegistry(
        platformService: platformService,
      );

      orchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        contextTracker: contextTracker,
        llmService: ScriptedLlmService(),
        ledger: OperationLedger(),
      );
    });

    test('Complete email composition with body delegation and in-flight subject correction', () async {
      // Step 1: User indicates intent to send email
      final ToolOrchestrationOutcome step1 = await orchestrator.process(
        prompt: 'I want to send a mail to my manager',
      );
      expect(step1.isSuccess, isTrue);
      expect(step1.speechResponse.toLowerCase(), contains('recipient'));
      expect(contextTracker.hasActiveTask, isTrue);

      // Step 2: User provides recipient
      final ToolOrchestrationOutcome step2 = await orchestrator.process(
        prompt: 'manager@example.com',
      );
      expect(step2.isSuccess, isTrue);
      expect(contextTracker.getTaskSlot('email_composition', 'recipient'), 'manager@example.com');

      // Step 3: User delegates body with specific instruction
      final ToolOrchestrationOutcome step3 = await orchestrator.process(
        prompt: 'You can write the body yourself. Tell him that the project is progressing well and implementation will begin next week.',
      );
      expect(step3.isSuccess, isTrue);
      // Both subject and body were dynamically resolved!
      expect(contextTracker.getTaskSlot('email_composition', 'body'), contains('progressing smoothly'));
      expect(contextTracker.getTaskSlot('email_composition', 'subject'), isNotNull);
      // Gated draft presented for confirmation
      expect(step3.requiresConfirmation, isTrue);
      expect(contextTracker.hasPendingConfirmation, isTrue);

      // Step 4: User issues in-flight slot correction: "Actually, change the subject to Urgent Project Status"
      final ToolOrchestrationOutcome step4 = await orchestrator.process(
        prompt: 'Actually, change the subject to Urgent Project Status',
      );
      expect(step4.isSuccess, isTrue);
      expect(step4.requiresConfirmation, isTrue);
      expect(contextTracker.getTaskSlot('email_composition', 'subject'), 'Urgent Project Status');
      expect(step4.speechResponse, contains('Urgent Project Status'));
      expect(contextTracker.hasPendingConfirmation, isTrue);

      // Step 5: User confirms: "yes"
      final ToolOrchestrationOutcome step5 = await orchestrator.process(
        prompt: 'yes',
      );
      expect(step5.isSuccess, isTrue);
      expect(platformService.composedEmails.length, 1);
      final Map<String, dynamic> email = platformService.composedEmails.first;
      expect(email['recipient'], 'manager@example.com');
      expect(email['subject'], 'Urgent Project Status');
      expect(email['body'], contains('progressing smoothly'));
      // Task and pending confirmation are cleared cleanly upon execution
      expect(contextTracker.hasPendingConfirmation, isFalse);
      expect(contextTracker.hasActiveTask, isFalse);
    });

    test('Alarm in-flight slot correction updates pending time and re-prompts', () async {
      // Step 1: User asks to set an alarm
      final ToolOrchestrationOutcome step1 = await orchestrator.process(
        prompt: 'Set an alarm for 6 AM',
      );
      expect(step1.isSuccess, isTrue);
      expect(step1.requiresConfirmation, isTrue);
      expect(contextTracker.hasPendingConfirmation, isTrue);
      expect(contextTracker.pendingConfirmation?.arguments['time'], '6:00 AM');

      // Step 2: User issues natural in-flight correction: "Actually, change it to 7 PM"
      final ToolOrchestrationOutcome step2 = await orchestrator.process(
        prompt: 'Actually, change it to 7 PM',
      );
      expect(step2.isSuccess, isTrue);
      expect(step2.requiresConfirmation, isTrue);
      expect(contextTracker.hasPendingConfirmation, isTrue);
      expect(contextTracker.pendingConfirmation?.arguments['time'], '7 PM');
      expect(step2.speechResponse, contains('7 PM'));

      // Step 3: User confirms: "proceed"
      final ToolOrchestrationOutcome step3 = await orchestrator.process(
        prompt: 'proceed',
      );
      expect(step3.isSuccess, isTrue);
      expect(platformService.setAlarms.length, 1);
      expect(contextTracker.hasPendingConfirmation, isFalse);
    });

    test('REGRESSION: Physical device test - "For email of the body, fill the body yourself. Don\'t assume any project details."', () async {
      // Setup active email task with recipient kartik@gmail.com and subject General Update
      contextTracker.startNewTask('email_composition');
      contextTracker.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: 'kartik@gmail.com');
      contextTracker.recordTaskSlot(taskType: 'email_composition', key: 'subject', value: 'General Update');

      // User gives the exact physical device instruction
      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: "For email of the body, fill the body yourself. Don't assume any project details.",
      );

      expect(outcome.isSuccess, isTrue);
      expect(outcome.requiresConfirmation, isTrue);

      final String? body = contextTracker.getTaskSlot('email_composition', 'body') as String?;
      expect(body, isNotNull);
      expect(body!.isNotEmpty, isTrue);

      // CRITICAL ASSERTIONS: Delegated-body instructions must NEVER appear verbatim in body
      expect(body.toLowerCase(), isNot(contains('fill the body')));
      expect(body.toLowerCase(), isNot(contains('yourself')));
      expect(body.toLowerCase(), isNot(contains("don't assume")));
      expect(body.toLowerCase(), isNot(contains('project details')));
      expect(body.toLowerCase(), isNot(contains('[your name]')));
      expect(body.toLowerCase(), isNot(contains('[project name]')));

      // Assert recipient and subject are preserved exactly
      expect(contextTracker.getTaskSlot('email_composition', 'recipient'), 'kartik@gmail.com');
      expect(contextTracker.getTaskSlot('email_composition', 'subject'), 'General Update');

      // User confirms
      final ToolOrchestrationOutcome confirmOutcome = await orchestrator.process(prompt: 'yes');
      expect(confirmOutcome.isSuccess, isTrue);
      expect(platformService.composedEmails.length, 1);
      final Map<String, dynamic> sentEmail = platformService.composedEmails.first;
      expect(sentEmail['recipient'], 'kartik@gmail.com');
      expect(sentEmail['subject'], 'General Update');
      expect(sentEmail['body'], isNot(contains('fill the body')));
      expect(sentEmail['body'], isNot(contains("don't assume")));
    });

    test('REGRESSION: Offline fallback safety - LLM failure must NEVER leak meta-instructions into email body', () async {
      final ToolOrchestrator offlineOrchestrator = ToolOrchestrator(
        capabilityRegistry: capabilityRegistry,
        contextTracker: contextTracker,
        llmService: FailingLlmService(),
        ledger: OperationLedger(),
      );

      contextTracker.startNewTask('email_composition');
      contextTracker.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: 'kartik@gmail.com');
      contextTracker.recordTaskSlot(taskType: 'email_composition', key: 'subject', value: 'General Update');

      final ToolOrchestrationOutcome outcome = await offlineOrchestrator.process(
        prompt: "For email of the body, fill the body yourself. Don't assume any project details.",
      );

      expect(outcome.isSuccess, isTrue);
      expect(outcome.requiresConfirmation, isTrue);

      final String? body = contextTracker.getTaskSlot('email_composition', 'body') as String?;
      expect(body, isNotNull);
      expect(body!.isNotEmpty, isTrue);

      // Verify that offline fallback generates a neutral professional message matching General Update
      expect(body.toLowerCase(), isNot(contains('fill the body')));
      expect(body.toLowerCase(), isNot(contains('yourself')));
      expect(body.toLowerCase(), isNot(contains("don't assume")));
      expect(body.toLowerCase(), isNot(contains('project details')));
      expect(body, contains('brief update'));
      expect(body, contains('reach'));
    });

    test('REGRESSION: Style constraints & negative constraints - "In body, write something professional. Do not add deadlines."', () async {
      contextTracker.startNewTask('email_composition');
      contextTracker.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: 'alex@example.com');
      contextTracker.recordTaskSlot(taskType: 'email_composition', key: 'subject', value: 'Weekly Sync');

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'In body, write something professional. Do not add deadlines.',
      );

      expect(outcome.isSuccess, isTrue);
      final String? body = contextTracker.getTaskSlot('email_composition', 'body') as String?;
      expect(body, isNotNull);
      // Literal "something professional" must not be the body
      expect(body, isNot(equals('something professional')));
      expect(body!.toLowerCase(), isNot(contains('write something professional')));
      expect(body.toLowerCase(), isNot(contains('do not add deadlines')));
    });

    test('REGRESSION: Delegation with factual statements - "You can write the body yourself. Tell him that the servers will be updated on Friday night. Don\'t assume other details."', () async {
      contextTracker.startNewTask('email_composition');
      contextTracker.recordTaskSlot(taskType: 'email_composition', key: 'recipient', value: 'devops@example.com');
      contextTracker.recordTaskSlot(taskType: 'email_composition', key: 'subject', value: 'Maintenance Notice');

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: "You can write the body yourself. Tell him that the servers will be updated on Friday night. Don't assume other details.",
      );

      expect(outcome.isSuccess, isTrue);
      final String? body = contextTracker.getTaskSlot('email_composition', 'body') as String?;
      expect(body, isNotNull);

      // Factual content is preserved
      expect(body, contains('servers will be updated on Friday night'));

      // Meta-instructions and negative constraints are NOT leaked into body
      expect(body!.toLowerCase(), isNot(contains('you can write the body yourself')));
      expect(body.toLowerCase(), isNot(contains("don't assume other details")));
    });
  });
}
