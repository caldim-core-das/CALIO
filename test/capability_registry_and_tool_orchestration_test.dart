import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/features/performance/data/services/llm_reasoning_service.dart';
import 'package:online_siribot/features/performance/data/services/platform_action_service.dart';
import 'package:online_siribot/features/performance/domain/models/tool_definition.dart';
import 'package:online_siribot/features/performance/domain/services/capability_registry.dart';
import 'package:online_siribot/features/performance/domain/services/tool_orchestrator.dart';
import 'package:online_siribot/features/productivity/data/services/persistent_productivity_storage.dart';
import 'package:online_siribot/features/productivity/domain/models/reminder_item.dart';
import 'package:online_siribot/features/productivity/domain/services/persistent_memory_service.dart';
import 'package:online_siribot/features/productivity/domain/services/productivity_service.dart';

/// Deterministic mock for [PlatformActionService] across all 4 domains.
class MockFullPlatformActionService implements PlatformActionService {
  final List<String> callLog = <String>[];
  bool isFlashlightOn = false;
  int volumePercent = 50;

  @override
  Future<Map<String, dynamic>> openApp({required String appName, String? packageName}) async {
    callLog.add('openApp:$appName');
    return <String, dynamic>{'success': true, 'message': 'Opened $appName', 'packageName': packageName ?? 'com.mock.$appName'};
  }

  @override
  Future<Map<String, dynamic>> callContact({required String targetName, String? phoneNumber}) async {
    callLog.add('callContact:$targetName');
    return <String, dynamic>{'success': true, 'target': targetName, 'message': 'Opened dialer for $targetName'};
  }

  @override
  Future<Map<String, dynamic>> sendMessage({required String targetName, required String message, String? app}) async {
    callLog.add('sendMessage:$targetName:$message:${app ?? 'sms'}');
    return <String, dynamic>{'success': true, 'message': 'Sent $message to $targetName via ${app ?? 'sms'}'};
  }

  @override
  Future<Map<String, dynamic>> composeEmail({required String recipient, required String subject, required String body, String? app}) async {
    callLog.add('composeEmail:$recipient:$subject');
    return <String, dynamic>{'success': true, 'recipient': recipient, 'subject': subject, 'message': 'Prepared email to $recipient'};
  }

  @override
  Future<Map<String, dynamic>> playMedia({required String mediaQuery, String? app}) async {
    callLog.add('playMedia:$mediaQuery');
    return <String, dynamic>{'success': true, 'query': mediaQuery, 'message': 'Playing "$mediaQuery"'};
  }

  @override
  Future<Map<String, dynamic>> controlDevice({required String settingName, Map<String, dynamic>? params}) async {
    callLog.add('controlDevice:$settingName');
    return <String, dynamic>{'success': true, 'feature': settingName, 'message': 'Opened $settingName settings'};
  }

  @override
  Future<Map<String, dynamic>> setAlarm({required int hour, required int minutes, String? label, bool skipUi = false}) async {
    callLog.add('setAlarm:$hour:$minutes');
    return <String, dynamic>{'success': true, 'hour': hour, 'minutes': minutes, 'message': 'Alarm set for $hour:$minutes'};
  }

  @override
  Future<Map<String, dynamic>> showAlarms() async {
    callLog.add('showAlarms');
    return <String, dynamic>{'success': true, 'message': 'Opened alarms'};
  }

  @override
  Future<Map<String, dynamic>> searchContacts({required String name}) async {
    callLog.add('searchContacts:$name');
    return <String, dynamic>{
      'success': true,
      'query': name,
      'contacts': <Map<String, dynamic>>[
        <String, dynamic>{'name': name, 'phoneNumber': '+1-555-0199'},
      ],
      'message': 'Found 1 contact for $name',
    };
  }

  @override
  Future<Map<String, dynamic>> toggleFlashlight({bool? state}) async {
    isFlashlightOn = state ?? !isFlashlightOn;
    callLog.add('toggleFlashlight:$isFlashlightOn');
    return <String, dynamic>{
      'success': true,
      'state': isFlashlightOn,
      'message': 'Flashlight turned ${isFlashlightOn ? 'on' : 'off'}',
    };
  }

  @override
  Future<Map<String, dynamic>> setVolume({int? volumePercent, String? stream, int? delta}) async {
    if (volumePercent != null) this.volumePercent = volumePercent;
    callLog.add('setVolume:${this.volumePercent}');
    return <String, dynamic>{
      'success': true,
      'volumePercent': this.volumePercent,
      'message': 'Volume set to ${this.volumePercent}%',
    };
  }

  @override
  Future<Map<String, dynamic>> setTimer({required int seconds, String? message, bool skipUi = false}) async {
    callLog.add('setTimer:$seconds');
    return <String, dynamic>{'success': true, 'seconds': seconds, 'message': 'Timer set for $seconds seconds'};
  }

  @override
  Future<Map<String, dynamic>> manageCalendar({required String action, String? title, int? startTimeEpochMs, int? endTimeEpochMs}) async {
    callLog.add('manageCalendar:$action:$title');
    return <String, dynamic>{'success': true, 'action': action, 'message': 'Calendar operation completed for $title'};
  }

  @override
  Future<Map<String, dynamic>> getDeviceStatus() async {
    callLog.add('getDeviceStatus');
    return <String, dynamic>{
      'success': true,
      'batteryPercent': 88,
      'isCharging': true,
      'wifiEnabled': true,
      'musicVolumePercent': volumePercent,
      'flashlightOn': isFlashlightOn,
      'message': 'Battery is at 88% (charging), Wi-Fi is enabled, volume is $volumePercent%.',
    };
  }

  @override
  Future<Map<String, dynamic>> scheduleReminder({
    required String id,
    required String title,
    required int dueTimeEpochMs,
  }) async {
    callLog.add('scheduleReminder:$id:$title:$dueTimeEpochMs');
    return <String, dynamic>{
      'success': true,
      'id': id,
      'scheduledTime': dueTimeEpochMs,
      'message': 'Reminder scheduled successfully',
    };
  }

  @override
  Future<Map<String, dynamic>> cancelReminder({
    required String id,
  }) async {
    callLog.add('cancelReminder:$id');
    return <String, dynamic>{
      'success': true,
      'id': id,
      'message': 'Reminder alarm cancelled',
    };
  }

  @override
  Future<bool> isAppInstalled(String packageName) async => true;

  @override
  Future<Map<String, dynamic>> controlActiveMedia({required String action}) async =>
      <String, dynamic>{'success': true, 'action': action, 'message': 'Media controlled: $action'};

  @override
  Future<bool> isNotificationAccessGranted() async => true;

  @override
  Future<bool> openNotificationListenerSettings() async => true;

  @override
  Future<Map<String, dynamic>> replyToNotification({required String packageName, required String message}) async =>
      <String, dynamic>{'success': true, 'message': 'Replied to $packageName'};
}

/// Mock LLM Orchestration service returning deterministic tool calls or responses.
class MockOrchestratingLlmService implements LlmReasoningService {
  LlmOrchestrationResult? nextOrchestrationResult;
  LlmReasoningResult? nextQueryResult;

  @override
  Future<LlmReasoningResult> query({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    String? currentDeviceTime,
    String? model,
  }) async {
    return nextQueryResult ??
        LlmReasoningResult.success(
          answer: 'LLM reasoning answer for: $prompt',
          model: 'openai/gpt-oss-20b',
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
    if (nextOrchestrationResult != null) {
      return nextOrchestrationResult!;
    }
    return LlmOrchestrationResult.success(
      content: 'I have processed your request for: $prompt',
      model: 'openai/gpt-oss-20b',
    );
  }

  @override
  Future<Map<String, dynamic>> searchWeb({
    required String query,
    String? searchType,
  }) async {
    return <String, dynamic>{
      'status': 'success',
      'query': query,
      'results': <Map<String, dynamic>>[
        <String, dynamic>{'title': 'Result for $query', 'snippet': 'Live internet snippet for $query'},
      ],
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SiriBot Capability Registry & 4-Domain Tool Orchestration Tests', () {
    late MockFullPlatformActionService mockPlatform;
    late InMemoryProductivityStorage mockStorage;
    late ProductivityService productivityService;
    late PersistentMemoryService memoryService;
    late CapabilityRegistry registry;
    late MockOrchestratingLlmService mockLlm;
    late ToolOrchestrator orchestrator;

    setUp(() {
      mockPlatform = MockFullPlatformActionService();
      mockStorage = InMemoryProductivityStorage();
      productivityService = ProductivityService(
        storage: mockStorage,
        platformService: mockPlatform,
      );
      memoryService = PersistentMemoryService(storage: mockStorage);
      mockLlm = MockOrchestratingLlmService();

      registry = CapabilityRegistry(
        platformService: mockPlatform,
        productivityService: productivityService,
        webSearchHandler: (String query, String? type) async {
          return <String, dynamic>{
            'success': true,
            'query': query,
            'message': 'Weather in Bengaluru is 26°C and partly cloudy.',
          };
        },
      );

      orchestrator = ToolOrchestrator(
        capabilityRegistry: registry,
        llmService: mockLlm,
        persistentMemoryService: memoryService,
      );
    });

    test('1. Registry registers all 12 capabilities across the 4 core domains', () {
      final List<String> toolNames = registry.registeredToolNames;
      expect(toolNames, contains('web_search'));
      expect(toolNames, contains('open_app'));
      expect(toolNames, contains('control_device_setting'));
      expect(toolNames, contains('get_device_status'));
      expect(toolNames, contains('search_contacts'));
      expect(toolNames, contains('place_phone_call'));
      expect(toolNames, contains('send_message'));
      expect(toolNames, contains('manage_alarm'));
      expect(toolNames, contains('manage_timer'));
      expect(toolNames, contains('manage_calendar'));
      expect(toolNames, contains('manage_tasks_notes'));
      expect(toolNames, contains('play_media'));
      expect(toolNames, contains('control_active_media'));
      expect(toolNames, contains('manage_email'));
      expect(toolNames, contains('search_travel_options'));
      expect(toolNames, contains('read_screen'));
      expect(toolNames, contains('tap_screen_item'));
      expect(toolNames, contains('scroll_screen'));
      expect(toolNames, contains('open_accessibility_settings'));
      expect(toolNames.length, equals(26));

      final List<Map<String, dynamic>> specs = registry.getOpenAiToolSpecs();
      expect(specs.length, equals(26));
      for (final Map<String, dynamic> spec in specs) {
        expect(spec['type'], equals('function'));
        expect(spec['function'], isNotNull);
        expect(spec['function']['name'], isNotEmpty);
        expect(spec['function']['description'], isNotEmpty);
        expect(spec['function']['parameters'], isNotNull);
      }
    });

    test('2. Domain 1 (Intelligent Conversation): Direct conversational reasoning without tools', () async {
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        content: '2 plus 2 equals 4.',
        toolCalls: <LlmToolCall>[],
        model: 'openai/gpt-oss-20b',
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'What is 2 plus 2?',
      );

      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, equals('2 plus 2 equals 4.'));
      expect(outcome.executedTools, isEmpty);
      expect(mockPlatform.callLog, isEmpty);
    });

    test('3. Domain 2 (Phone & Device Control): Flashlight, Volume, Timer, Battery Status', () async {
      // 3a. Flashlight
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_1',
            name: 'control_device_setting',
            arguments: <String, dynamic>{'setting_name': 'flashlight', 'state': true},
          ),
        ],
      );

      ToolOrchestrationOutcome outcome = await orchestrator.process(prompt: 'Turn on the flashlight');
      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('Flashlight turned on'));
      expect(mockPlatform.callLog, contains('toggleFlashlight:true'));

      // 3b. Volume
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_2',
            name: 'control_device_setting',
            arguments: <String, dynamic>{'setting_name': 'volume', 'value': 75},
          ),
        ],
      );
      outcome = await orchestrator.process(prompt: 'Set volume to 75%');
      expect(outcome.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('setVolume:75'));

      // 3c. Timer
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_3',
            name: 'manage_timer',
            arguments: <String, dynamic>{'action': 'set', 'seconds': 300},
          ),
        ],
      );
      outcome = await orchestrator.process(prompt: 'Set a 5 minute timer');
      expect(outcome.isSuccess, isTrue);
      expect(mockPlatform.callLog, contains('setTimer:300'));

      // 3d. Device Status
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_4',
            name: 'get_device_status',
            arguments: <String, dynamic>{},
          ),
        ],
      );
      outcome = await orchestrator.process(prompt: 'What is my battery level?');
      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('Battery is at 88%'));
    });

    test('4. Domain 3 (Internet Intelligence): Live Web Search and factual query routing', () async {
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_search',
            name: 'web_search',
            arguments: <String, dynamic>{'query': 'weather Bengaluru', 'search_type': 'weather'},
          ),
        ],
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'What is the weather in Bengaluru?',
      );

      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('26°C and partly cloudy'));
      expect(outcome.executedTools.first['tool'], equals('web_search'));
    });

    test('5. Domain 4 (Personal Productivity): Persistent tasks, reminders, notes, and briefings', () async {
      // 5a. Create task
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_task',
            name: 'manage_tasks_notes',
            arguments: <String, dynamic>{
              'entity': 'task',
              'action': 'create',
              'title': 'Buy groceries',
              'priority': 'high',
            },
          ),
        ],
      );

      ToolOrchestrationOutcome outcome = await orchestrator.process(prompt: 'Add a high priority task to buy groceries');
      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('Task added: "Buy groceries"'));

      // Verify task persisted in storage
      final list = await productivityService.listTasks();
      expect(list.length, equals(1));
      expect(list.first.title, equals('Buy groceries'));

      // 5b. Get daily briefing
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_summary',
            name: 'manage_tasks_notes',
            arguments: <String, dynamic>{'entity': 'summary', 'action': 'get'},
          ),
        ],
      );

      outcome = await orchestrator.process(prompt: 'What is my schedule for today?');
      expect(outcome.isSuccess, isTrue);
      expect(outcome.speechResponse, contains('1 active tasks'));
    });

    test('6. Multi-Step Request: Web Search + Reminder creation in one unified flow', () async {
      // User says: "Find the weather in Bengaluru and remind me to carry an umbrella tomorrow"
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_multi_1',
            name: 'web_search',
            arguments: <String, dynamic>{'query': 'Bengaluru weather', 'search_type': 'weather'},
          ),
          LlmToolCall(
            id: 'call_multi_2',
            name: 'manage_tasks_notes',
            arguments: <String, dynamic>{
              'entity': 'reminder',
              'action': 'create',
              'title': 'Carry an umbrella tomorrow',
            },
          ),
        ],
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'Find the weather in Bengaluru and remind me to carry an umbrella tomorrow',
      );

      expect(outcome.isSuccess, isTrue);
      expect(outcome.executedTools.length, equals(2));
      expect(outcome.executedTools[0]['tool'], equals('web_search'));
      expect(outcome.executedTools[1]['tool'], equals('manage_tasks_notes'));
      expect(outcome.speechResponse, contains('26°C and partly cloudy'));
      expect(outcome.speechResponse, contains('Reminder created: "Carry an umbrella tomorrow"'));

      final reminders = await productivityService.listReminders();
      expect(reminders.length, equals(1));
      expect(reminders.first.title, equals('Carry an umbrella tomorrow'));
    });

    test('7. Confirmation Gates: Communication actions marked as requiring confirmation', () {
      final ToolDefinition? callTool = registry.getTool('place_phone_call');
      expect(callTool, isNotNull);
      expect(callTool!.isConfirmationRequired, isTrue);

      final ToolDefinition? msgTool = registry.getTool('send_message');
      expect(msgTool, isNotNull);
      expect(msgTool!.isConfirmationRequired, isTrue);

      final ToolDefinition? searchTool = registry.getTool('web_search');
      expect(searchTool, isNotNull);
      expect(searchTool!.isConfirmationRequired, isFalse);
    });

    test('8. Offline Fallback: Gracefully handles network loss without synthetic hallucination', () async {
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.failure(
        errorMessage: 'Connection refused: 127.0.0.1:8000',
      );
      mockLlm.nextQueryResult = const LlmReasoningResult.failure(
        errorMessage: 'I am having trouble connecting to my reasoning service right now.',
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'What is the stock price of Apple?',
      );

      expect(outcome.isSuccess, isFalse);
      expect(outcome.speechResponse, contains('having trouble connecting'));
    });

    test('9. Regression: Tool name parsing handles backend top-level and OpenAI nested function without empty string', () {
      // Top-level name/arguments (backend format)
      final LlmToolCall callTopLevel = LlmToolCall.fromJson(<String, dynamic>{
        'id': 'call_1',
        'name': 'play_media',
        'arguments': <String, dynamic>{'query': 'React tutorials', 'app': 'YouTube'},
      });
      expect(callTopLevel.name, equals('play_media'));
      expect(callTopLevel.arguments['query'], equals('React tutorials'));

      // Nested function name/arguments (OpenAI standard)
      final LlmToolCall callNested = LlmToolCall.fromJson(<String, dynamic>{
        'id': 'call_2',
        'function': <String, dynamic>{
          'name': 'play_media',
          'arguments': '{"query":"React tutorials","app":"YouTube"}',
        },
      });
      expect(callNested.name, equals('play_media'));
      expect(callNested.arguments['query'], equals('React tutorials'));

      // Empty/missing tool name returns error rather than executing empty tool
      final LlmToolCall callMissing = LlmToolCall.fromJson(<String, dynamic>{
        'id': 'call_3',
        'function': <String, dynamic>{'arguments': '{}'},
      });
      expect(callMissing.name, isEmpty);
    });

    test('10. Regression: "Remind me to drink water in 2 minutes." creates, persists, and schedules native alarm with verified message', () async {
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_rem_1',
            name: 'manage_tasks_notes',
            arguments: <String, dynamic>{
              'entity': 'reminder',
              'action': 'create',
              'title': 'Drink water',
              'scheduled_time': 'in 2 minutes',
            },
          ),
        ],
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'Remind me to drink water in 2 minutes.',
      );

      expect(outcome.isSuccess, isTrue);
      // Confirmed speech response, NOT generic "I have processed your request."
      expect(outcome.speechResponse, contains('Reminder created: "Drink water"'));
      expect(outcome.speechResponse, contains('Scheduled notification'));
      expect(outcome.speechResponse, isNot(contains('I have processed your request.')));

      // Confirmed persistence
      final List<ReminderItem> reminders = await productivityService.listReminders();
      expect(reminders.length, equals(1));
      expect(reminders.first.title, equals('Drink water'));
      expect(reminders.first.dueTimeEpochMs, isNotNull);
      expect(reminders.first.dueTimeEpochMs!, greaterThan(DateTime.now().millisecondsSinceEpoch));

      // Confirmed native Android AlarmManager schedule call
      expect(mockPlatform.callLog, anyElement(contains('scheduleReminder')));
    });

    test('11. Regression: Tool execution failure reports truthful diagnostic error, not masked by filler', () async {
      mockLlm.nextOrchestrationResult = const LlmOrchestrationResult.success(
        content: 'I have processed your request.',
        toolCalls: <LlmToolCall>[
          LlmToolCall(
            id: 'call_invalid',
            name: '',
            arguments: <String, dynamic>{},
          ),
        ],
      );

      final ToolOrchestrationOutcome outcome = await orchestrator.process(
        prompt: 'Do something broken',
      );

      expect(outcome.isSuccess, isFalse);
      expect(outcome.speechResponse, contains('missing or empty'));
      expect(outcome.speechResponse, isNot(contains('I have processed your request.')));
    });
  });
}
