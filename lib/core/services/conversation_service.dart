import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../utils/english_text_normalizer.dart';

/// Represents a single completed voice conversation / message item.
class ConversationItem {
  final String id;
  final String text;
  final DateTime timestamp;
  final String? actionStatus;
  final String? actionSummary;

  const ConversationItem({
    required this.id,
    required this.text,
    required this.timestamp,
    this.actionStatus,
    this.actionSummary,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'text': text,
        'timestamp': timestamp.toIso8601String(),
        if (actionStatus != null) 'action_status': actionStatus,
        if (actionSummary != null) 'action_summary': actionSummary,
      };

  factory ConversationItem.fromJson(Map<String, dynamic> json) {
    final String rawText = json['text'] as String? ?? '';
    final String normalizedText = EnglishTextNormalizer.normalize(rawText);
    final String displayText = normalizedText.isNotEmpty
        ? normalizedText
        : EnglishTextNormalizer.stripForeignScript(rawText);

    final String? rawSummary = json['action_summary'] as String?;
    final String? normalizedSummary = rawSummary != null
        ? EnglishTextNormalizer.normalize(rawSummary)
        : null;
    final String? displaySummary = normalizedSummary != null && normalizedSummary.isNotEmpty
        ? normalizedSummary
        : (rawSummary != null ? EnglishTextNormalizer.stripForeignScript(rawSummary) : null);

    return ConversationItem(
      id: json['id'] as String? ?? '',
      text: displayText,
      timestamp: json['timestamp'] != null
          ? DateTime.tryParse(json['timestamp'] as String) ?? DateTime.now()
          : DateTime.now(),
      actionStatus: json['action_status'] as String?,
      actionSummary: displaySummary,
    );
  }
}

/// Represents a named multi-turn conversation thread.
class ConversationThread {
  final String id;
  final String title;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<ConversationItem> messages;

  const ConversationThread({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    required this.messages,
  });

  ConversationThread copyWith({
    String? title,
    DateTime? updatedAt,
    List<ConversationItem>? messages,
  }) {
    return ConversationThread(
      id: id,
      title: title ?? this.title,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      messages: messages ?? this.messages,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
        'messages': messages.map((ConversationItem m) => m.toJson()).toList(),
      };

  factory ConversationThread.fromJson(Map<String, dynamic> json) {
    final List<dynamic> rawMsgs = json['messages'] as List<dynamic>? ?? <dynamic>[];
    final List<ConversationItem> parsed = rawMsgs
        .whereType<Map<String, dynamic>>()
        .map((Map<String, dynamic> m) => ConversationItem.fromJson(m))
        .toList()
      ..sort((ConversationItem a, ConversationItem b) => b.timestamp.compareTo(a.timestamp));
    return ConversationThread(
      id: (json['id'] as String? ?? '').isNotEmpty
          ? json['id'] as String
          : DateTime.now().millisecondsSinceEpoch.toString(),
      title: (json['title'] as String? ?? 'Conversation').trim().isNotEmpty
          ? (json['title'] as String).trim()
          : 'Conversation',
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'] as String) ?? DateTime.now()
          : DateTime.now(),
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'] as String) ?? DateTime.now()
          : DateTime.now(),
      messages: parsed.length > ConversationService.maxConversations
          ? parsed.sublist(0, ConversationService.maxConversations)
          : parsed,
    );
  }
}

/// Service managing the local persistence and lifecycle of completed conversations.
///
/// Constraints:
/// - Preserves newest first.
/// - Keeps only the latest 50 conversations per thread. Automatically trims the oldest.
/// - Supports multiple conversation threads and persists locally across app restarts.
class ConversationService extends ChangeNotifier {
  static const String channelName =
      'com.siribot.online_siribot/background_service';
  static const String prefsKey = 'saved_conversations';
  static const String threadsPrefsKey = 'saved_conversation_threads';
  static const String activeThreadPrefsKey = 'active_conversation_thread_id';
  static const int maxConversations = 50;

  static final ConversationService instance = ConversationService();

  final MethodChannel _channel;
  List<ConversationItem> _conversations = <ConversationItem>[];
  List<ConversationThread> _threads = <ConversationThread>[];
  String _activeThreadId = 'default';
  bool _isLoaded = false;

  ConversationService({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  List<ConversationItem> get conversations =>
      List<ConversationItem>.unmodifiable(_conversations);

  List<ConversationThread> get threads =>
      List<ConversationThread>.unmodifiable(_threads);

  String get activeThreadId => _activeThreadId;

  ConversationThread? get activeThread {
    for (final ConversationThread t in _threads) {
      if (t.id == _activeThreadId) return t;
    }
    return _threads.isNotEmpty ? _threads.first : null;
  }

  bool get isLoaded => _isLoaded;

  /// Loads saved conversation threads (migrating legacy flat conversations if needed).
  Future<List<ConversationItem>> loadConversations() async {
    if (_isLoaded) return _conversations;

    try {
      final String? threadsJson = await _channel.invokeMethod<String>(
        'getSavedStringPreference',
        <String, dynamic>{'key': threadsPrefsKey},
      );
      final String? savedActiveId = await _channel.invokeMethod<String>(
        'getSavedStringPreference',
        <String, dynamic>{'key': activeThreadPrefsKey},
      );

      if (threadsJson != null && threadsJson.trim().isNotEmpty) {
        final dynamic decoded = jsonDecode(threadsJson);
        if (decoded is List) {
          _threads = decoded
              .whereType<Map<String, dynamic>>()
              .map((Map<String, dynamic> m) => ConversationThread.fromJson(m))
              .toList();
          if (savedActiveId != null &&
              _threads.any((ConversationThread t) => t.id == savedActiveId)) {
            _activeThreadId = savedActiveId;
          } else if (_threads.isNotEmpty) {
            _activeThreadId = _threads.first.id;
          }
          _conversations = List<ConversationItem>.from(
            activeThread?.messages ?? <ConversationItem>[],
          );
          _isLoaded = true;
          notifyListeners();
          return _conversations;
        }
      }

      final String? jsonStr = await _channel.invokeMethod<String>(
        'getSavedStringPreference',
        <String, dynamic>{'key': prefsKey},
      );

      if (jsonStr != null && jsonStr.trim().isNotEmpty) {
        final dynamic decoded = jsonDecode(jsonStr);
        if (decoded is List) {
          _conversations = decoded
              .whereType<Map<String, dynamic>>()
              .map((Map<String, dynamic> m) => ConversationItem.fromJson(m))
              .toList();

          // Ensure sorted newest first
          _conversations.sort(
            (ConversationItem a, ConversationItem b) =>
                b.timestamp.compareTo(a.timestamp),
          );

          if (_conversations.length > maxConversations) {
            _conversations = _conversations.sublist(0, maxConversations);
          }
        }
      }
    } on MissingPluginException {
      // In-memory fallback for test environments
    } catch (e) {
      debugPrint('[ConversationService] Error loading conversations: $e');
    }

    _ensureDefaultThread();
    _isLoaded = true;
    notifyListeners();
    return _conversations;
  }

  void _ensureDefaultThread() {
    if (_threads.isEmpty) {
      final DateTime now = DateTime.now();
      _activeThreadId = 'default';
      _threads = <ConversationThread>[
        ConversationThread(
          id: 'default',
          title: 'Main Conversation',
          createdAt: now,
          updatedAt: now,
          messages: List<ConversationItem>.from(_conversations),
        ),
      ];
    }
  }

  void _syncActiveThreadFromConversations({String? candidateTitle}) {
    _ensureDefaultThread();
    final int idx = _threads.indexWhere((ConversationThread t) => t.id == _activeThreadId);
    if (idx < 0) return;
    final ConversationThread cur = _threads[idx];
    String nextTitle = cur.title;
    if ((cur.title == 'Main Conversation' || cur.title == 'New Conversation') &&
        candidateTitle != null &&
        candidateTitle.trim().isNotEmpty) {
      final String t = candidateTitle.trim();
      nextTitle = t.length > 36 ? '${t.substring(0, 36)}...' : t;
    }
    _threads[idx] = cur.copyWith(
      title: nextTitle,
      updatedAt: DateTime.now(),
      messages: List<ConversationItem>.from(_conversations),
    );
  }

  /// Creates a new conversation thread and switches to it.
  Future<ConversationThread> createThread({String? title}) async {
    if (!_isLoaded) await loadConversations();
    final DateTime now = DateTime.now();
    final String id = 'thread_${now.microsecondsSinceEpoch}';
    final ConversationThread thread = ConversationThread(
      id: id,
      title: (title ?? '').trim().isNotEmpty ? title!.trim() : 'New Conversation',
      createdAt: now,
      updatedAt: now,
      messages: <ConversationItem>[],
    );
    _threads.insert(0, thread);
    _activeThreadId = id;
    _conversations = <ConversationItem>[];
    notifyListeners();
    await _persist();
    return thread;
  }

  /// Switches the active conversation thread.
  Future<bool> switchThread(String threadId) async {
    if (!_isLoaded) await loadConversations();
    final int idx = _threads.indexWhere((ConversationThread t) => t.id == threadId);
    if (idx < 0) return false;
    _activeThreadId = threadId;
    _conversations = List<ConversationItem>.from(_threads[idx].messages);
    notifyListeners();
    await _persist();
    return true;
  }

  /// Deletes a conversation thread and switches to another (or creates a fresh default).
  Future<bool> deleteThread(String threadId) async {
    if (!_isLoaded) await loadConversations();
    final int before = _threads.length;
    _threads.removeWhere((ConversationThread t) => t.id == threadId);
    if (_threads.length == before) return false;
    if (_threads.isEmpty) {
      _conversations = <ConversationItem>[];
      _ensureDefaultThread();
    } else if (_activeThreadId == threadId) {
      _activeThreadId = _threads.first.id;
      _conversations = List<ConversationItem>.from(_threads.first.messages);
    }
    notifyListeners();
    await _persist();
    return true;
  }

  /// Deletes a single message from the active conversation thread.
  Future<bool> deleteMessage(String itemId) async {
    if (!_isLoaded) await loadConversations();
    final int before = _conversations.length;
    _conversations.removeWhere((ConversationItem item) => item.id == itemId);
    if (_conversations.length == before) return false;
    _syncActiveThreadFromConversations();
    notifyListeners();
    await _persist();
    return true;
  }

  /// Clears all persisted conversation threads and messages.
  Future<void> clearAllConversations() async {
    if (!_isLoaded) await loadConversations();
    _conversations = <ConversationItem>[];
    _threads = <ConversationThread>[];
    _ensureDefaultThread();
    notifyListeners();
    await _persist();
  }

  /// Adds a completed conversation message, enforcing newest-first and 50-item limit.
  Future<void> addConversation(String text) async {
    final String normalized = EnglishTextNormalizer.normalize(text);
    final String cleanText = normalized.isNotEmpty
        ? normalized
        : EnglishTextNormalizer.stripForeignScript(text);
    final String trimmed = cleanText.trim();
    if (trimmed.isEmpty) return;

    if (!_isLoaded) {
      await loadConversations();
    }

    final ConversationItem item = ConversationItem(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      text: trimmed,
      timestamp: DateTime.now(),
    );

    // Newest first
    _conversations.insert(0, item);

    // Enforce 50-item cap by removing the oldest entries
    if (_conversations.length > maxConversations) {
      _conversations = _conversations.sublist(0, maxConversations);
    }
    _syncActiveThreadFromConversations(candidateTitle: trimmed);

    notifyListeners();
    await _persist();
  }

  /// Updates the latest conversation entry with execution status and summary.
  Future<void> updateLatestAction({
    required String actionStatus,
    required String actionSummary,
  }) async {
    if (_conversations.isNotEmpty) {
      final ConversationItem latest = _conversations.first;
      final String normalizedSummary = EnglishTextNormalizer.normalize(actionSummary);
      final String cleanSummary = normalizedSummary.isNotEmpty
          ? normalizedSummary
          : EnglishTextNormalizer.stripForeignScript(actionSummary);

      _conversations[0] = ConversationItem(
        id: latest.id,
        text: latest.text,
        timestamp: latest.timestamp,
        actionStatus: actionStatus,
        actionSummary: cleanSummary,
      );
      _syncActiveThreadFromConversations();
      notifyListeners();
      await _persist();
    }
  }

  /// Persists the conversation list and threads locally.
  Future<void> _persist() async {
    try {
      final String jsonStr = jsonEncode(
        _conversations
            .map((ConversationItem item) => item.toJson())
            .toList(),
      );
      await _channel.invokeMethod<bool>(
        'setSavedStringPreference',
        <String, dynamic>{
          'key': prefsKey,
          'value': jsonStr,
        },
      );
      final String threadsJson = jsonEncode(
        _threads.map((ConversationThread t) => t.toJson()).toList(),
      );
      await _channel.invokeMethod<bool>(
        'setSavedStringPreference',
        <String, dynamic>{
          'key': threadsPrefsKey,
          'value': threadsJson,
        },
      );
      await _channel.invokeMethod<bool>(
        'setSavedStringPreference',
        <String, dynamic>{
          'key': activeThreadPrefsKey,
          'value': _activeThreadId,
        },
      );
    } on MissingPluginException {
      // In-memory fallback for test environments
    } catch (e) {
      debugPrint('[ConversationService] Error persisting conversations: $e');
    }
  }

  /// Clears in-memory list (primarily for unit test isolation).
  @visibleForTesting
  void clearInMemory() {
    _conversations.clear();
    _threads.clear();
    _activeThreadId = 'default';
    _isLoaded = true;
    notifyListeners();
  }
}
