import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/services/conversation_service.dart';
import 'package:online_siribot/features/listening/domain/controller/listening_controller.dart';
import 'package:online_siribot/features/listening/domain/state/listening_state.dart';
import 'package:online_siribot/features/listening/presentation/screens/conversation_history_screen.dart';
import 'package:online_siribot/features/listening/presentation/screens/listening_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, dynamic> mockStorage;

  setUp(() {
    mockStorage = <String, dynamic>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel(ConversationService.channelName),
      (MethodCall call) async {
        if (call.method == 'getSavedStringPreference') {
          final String key = call.arguments['key'] as String;
          return mockStorage[key] as String?;
        } else if (call.method == 'setSavedStringPreference') {
          final String key = call.arguments['key'] as String;
          final String? value = call.arguments['value'] as String?;
          mockStorage[key] = value;
          return true;
        }
        return null;
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel(ConversationService.channelName),
      null,
    );
  });

  group('ConversationItem Unit Tests', () {
    test('toJson and fromJson serialize and deserialize correctly', () {
      final DateTime dt = DateTime(2026, 11, 17, 10, 30);
      final ConversationItem item = ConversationItem(
        id: '12345',
        text: 'Open Blinkit and search for milk',
        timestamp: dt,
      );

      final Map<String, dynamic> json = item.toJson();
      expect(json['id'], '12345');
      expect(json['text'], 'Open Blinkit and search for milk');
      expect(json['timestamp'], dt.toIso8601String());

      final ConversationItem deserialized = ConversationItem.fromJson(json);
      expect(deserialized.id, '12345');
      expect(deserialized.text, 'Open Blinkit and search for milk');
      expect(deserialized.timestamp, dt);
    });
  });

  group('ConversationService Unit Tests', () {
    late ConversationService service;

    setUp(() {
      service = ConversationService();
      service.clearInMemory();
    });

    test('addConversation inserts newest first', () async {
      await service.addConversation('First message');
      await service.addConversation('Second message');
      await service.addConversation('Third message');

      expect(service.conversations.length, 3);
      expect(service.conversations[0].text, 'Third message');
      expect(service.conversations[1].text, 'Second message');
      expect(service.conversations[2].text, 'First message');
    });

    test('addConversation keeps only latest 50 conversations and removes oldest', () async {
      for (int i = 1; i <= 55; i++) {
        await service.addConversation('Command #$i');
      }

      expect(service.conversations.length, 50);
      // Newest should be #55
      expect(service.conversations.first.text, 'Command #55');
      // 50th item should be #6 (#1 to #5 were trimmed as oldest)
      expect(service.conversations.last.text, 'Command #6');
    });

    test('conversations persist across service reloads', () async {
      await service.addConversation('Persisted message 1');
      await service.addConversation('Persisted message 2');

      // Verify stored in mock storage
      expect(mockStorage.containsKey(ConversationService.prefsKey), isTrue);

      // Create new service instance and load
      final ConversationService reloadedService = ConversationService();
      await reloadedService.loadConversations();

      expect(reloadedService.conversations.length, 2);
      expect(reloadedService.conversations[0].text, 'Persisted message 2');
      expect(reloadedService.conversations[1].text, 'Persisted message 1');
    });

    test('empty or whitespace strings are ignored', () async {
      await service.addConversation('');
      await service.addConversation('   ');
      expect(service.conversations.isEmpty, isTrue);
    });

    test('identical messages spoken in separate sessions are both preserved without suppression', () async {
      await service.addConversation('Next track');
      await service.addConversation('Next track');

      expect(service.conversations.length, 2);
      expect(service.conversations[0].text, 'Next track');
      expect(service.conversations[1].text, 'Next track');
    });
  });

  group('ConversationHistoryScreen Widget Tests', () {
    late ConversationService service;

    setUp(() {
      service = ConversationService();
      service.clearInMemory();
    });

    testWidgets('renders empty state when no conversations exist',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
          home: ConversationHistoryScreen(service: service),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Conversation'), findsOneWidget);
      expect(find.text('No conversations yet'), findsOneWidget);
      expect(
        find.text('Completed voice commands will appear here.'),
        findsOneWidget,
      );
    });

    testWidgets('renders conversation list with newest first and subtle timestamps',
        (WidgetTester tester) async {
      await service.addConversation('Open Blinkit');
      await service.addConversation('Check WhatsApp messages');

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFFD0BCFF),
              brightness: Brightness.dark,
            ),
          ),
          home: ConversationHistoryScreen(service: service),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Check WhatsApp messages'), findsOneWidget);
      expect(find.text('Open Blinkit'), findsOneWidget);

      // Verify order: Check WhatsApp messages is first
      final Finder firstItem = find.text('Check WhatsApp messages');
      final Finder secondItem = find.text('Open Blinkit');
      expect(
        tester.getTopLeft(firstItem).dy < tester.getTopLeft(secondItem).dy,
        isTrue,
      );
    });
  });

  group('ListeningScreen Hamburger Menu Widget Tests', () {
    testWidgets('shows hamburger menu icon on right side and opens Conversation option',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFFD0BCFF),
              brightness: Brightness.dark,
            ),
          ),
          home: const ListeningScreen(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Verify hamburger menu icon is displayed
      final Finder menuButton = find.byIcon(Icons.menu);
      expect(menuButton, findsOneWidget);

      // Tap hamburger menu
      await tester.tap(menuButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Verify 'Conversation' option is shown
      expect(find.text('Conversation'), findsOneWidget);

      // Tap 'Conversation'
      await tester.tap(find.text('Conversation'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Verify navigated to Conversation screen
      expect(find.byType(ConversationHistoryScreen), findsOneWidget);
    });
  });

  group('ListeningController Conversation Integration', () {
    test('completed final transcript is saved to conversation service on session completion', () async {
      final ConversationService testService = ConversationService();
      testService.clearInMemory();

      final ListeningController controller = ListeningController(
        conversationService: testService,
        initialState: const ListeningState(
          status: ListeningStatus.listening,
          finalTranscript: 'Open Instagram and check messages',
        ),
      );

      // When stopListening() is called, the completed final transcript is saved
      await controller.stopListening();

      expect(testService.conversations.length, 1);
      expect(testService.conversations.first.text,
          'Open Instagram and check messages');
    });

    test('same session does not save duplicate entries if stopListening is re-invoked', () async {
      final ConversationService testService = ConversationService();
      testService.clearInMemory();

      final ListeningController controller = ListeningController(
        conversationService: testService,
        initialState: const ListeningState(
          status: ListeningStatus.listening,
          finalTranscript: 'Check WhatsApp messages',
        ),
      );

      await controller.stopListening();
      // Re-invoking stopListening on the same finished session
      await controller.stopListening();

      expect(testService.conversations.length, 1);
      expect(testService.conversations.first.text, 'Check WhatsApp messages');
    });

    test('multi-thread CRUD creates, switches, deletes messages/threads, and clears all', () async {
      final ConversationService threadService = ConversationService();
      threadService.clearInMemory();

      final ConversationThread t1 = await threadService.createThread(title: 'Work');
      await threadService.addConversation('Check work email');
      final String msgId = threadService.conversations.first.id;

      final ConversationThread t2 = await threadService.createThread(title: 'Personal');
      await threadService.addConversation('Set alarm for 7 AM');
      expect(threadService.activeThread?.id, t2.id);
      expect(threadService.conversations.length, 1);

      await threadService.switchThread(t1.id);
      expect(threadService.activeThread?.id, t1.id);
      expect(threadService.conversations.first.text, 'Check work email');

      await threadService.deleteMessage(msgId);
      expect(threadService.conversations, isEmpty);

      await threadService.deleteThread(t1.id);
      expect(threadService.threads.length, 1);
      expect(threadService.activeThread?.id, t2.id);

      await threadService.clearAllConversations();
      expect(threadService.threads.length, 1);
      expect(threadService.conversations, isEmpty);
    });
  });
}
