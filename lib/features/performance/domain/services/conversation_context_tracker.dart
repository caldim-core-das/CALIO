import 'dart:math' as math;
import '../../../verification/operation_ledger.dart';

/// Represents a pending consequential action requiring explicit user confirmation.
class PendingConfirmation {
  final String operationId;
  final String sessionId;
  final int turnIndex;
  final String actionName;
  final Map<String, dynamic> arguments;
  final String confirmationPrompt;
  final String? taskId;
  final DateTime createdAt;
  final Duration timeout;
  bool isCancelled;

  PendingConfirmation({
    String? operationId,
    String? sessionId,
    int? turnIndex,
    required this.actionName,
    required this.arguments,
    required this.confirmationPrompt,
    this.taskId,
    DateTime? createdAt,
    Duration? timeout,
    this.isCancelled = false,
  })  : operationId = operationId ?? OperationLedger.generateOperationId(),
        sessionId = sessionId ?? 'session_default',
        turnIndex = turnIndex ?? 0,
        timeout = timeout ?? const Duration(seconds: 60),
        createdAt = createdAt ?? DateTime.now();

  /// Confirms that pending confirmations expire after timeout (default 60s) or if explicitly cancelled.
  bool get isExpired => isCancelled || DateTime.now().difference(createdAt) > timeout;
}

/// Represents an ongoing multi-turn task (e.g. email composition, contact resolution, alarm setting).
class PendingTask {
  final String taskId;
  final String taskType;
  final String? goal;
  String status; // 'active', 'awaiting_confirmation', 'completed', 'cancelled'
  final Map<String, dynamic> collectedSlots;
  final List<String> missingSlots;
  final DateTime createdAt;
  DateTime updatedAt;
  PendingConfirmation? pendingConfirmation;
  Map<String, dynamic>? executionResult;
  String? verificationStatus;

  PendingTask({
    String? taskId,
    required this.taskType,
    this.goal,
    this.status = 'active',
    Map<String, dynamic>? collectedSlots,
    List<String>? missingSlots,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.pendingConfirmation,
    this.executionResult,
    this.verificationStatus,
  })  : taskId = taskId ?? 'task_${DateTime.now().millisecondsSinceEpoch}_${math.Random().nextInt(9999)}',
        collectedSlots = collectedSlots != null ? Map<String, dynamic>.from(collectedSlots) : <String, dynamic>{},
        missingSlots = missingSlots != null ? List<String>.from(missingSlots) : <String>[],
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  bool get isActive => status == 'active' || status == 'awaiting_confirmation';
  bool get isCompleted => status == 'completed';
  bool get isCancelled => status == 'cancelled';
  bool get isAwaitingConfirmation => status == 'awaiting_confirmation';

  void markCompleted({Map<String, dynamic>? result, String? verification}) {
    status = 'completed';
    executionResult = result;
    verificationStatus = verification ?? 'verified';
    updatedAt = DateTime.now();
  }

  void markCancelled([String? reason]) {
    status = 'cancelled';
    verificationStatus = reason ?? 'cancelled';
    updatedAt = DateTime.now();
  }

  void markAwaitingConfirmation(PendingConfirmation confirmation) {
    status = 'awaiting_confirmation';
    pendingConfirmation = confirmation;
    updatedAt = DateTime.now();
  }

  void updateSlot(String key, dynamic value) {
    collectedSlots[key] = value;
    missingSlots.remove(key);
    updatedAt = DateTime.now();
  }

  void addMissingSlot(String key) {
    if (!missingSlots.contains(key)) {
      missingSlots.add(key);
      updatedAt = DateTime.now();
    }
  }
}

/// Tracks conversational context, session boundaries, multi-turn task state,
/// and confirmation gating for Jarvis.
class ConversationContextTracker {
  static ConversationContextTracker? _sharedInstance;

  /// Global authoritative instance used by default across the entire application.
  static ConversationContextTracker get instance =>
      _sharedInstance ??= ConversationContextTracker();

  /// Setter for test isolation and mocking.
  static set instance(ConversationContextTracker? tracker) => _sharedInstance = tracker;

  /// Resets the shared instance (useful for unit test tearDown).
  static void resetSharedInstance() {
    _sharedInstance?.clear();
    _sharedInstance = null;
  }

  static const int maxHistoryTurns = 50;
  static const int maxTaskHistory = 30;

  String? _sessionId;
  bool _isSessionActive = false;
  int _currentTurnIndex = 0;
  String? _activeAppName;
  final List<String> _pendingCandidates = <String>[];
  String? _lastKnowledgeTopic;
  String? _lastUserQuery;
  String? _lastAssistantResponse;
  final List<Map<String, String>> _history = <Map<String, String>>[];

  PendingConfirmation? _pendingConfirmation;
  PendingTask? _activeTask;
  final List<PendingTask> _taskHistory = <PendingTask>[];

  String? get sessionId => _sessionId;
  bool get isSessionActive => _isSessionActive;
  int get currentTurnIndex => _currentTurnIndex;
  String? get activeAppName => _activeAppName;
  List<String> get pendingCandidates =>
      List<String>.unmodifiable(_pendingCandidates);
  String? get lastKnowledgeTopic => _lastKnowledgeTopic;
  String? get lastUserQuery => _lastUserQuery;
  String? get lastAssistantResponse => _lastAssistantResponse;
  List<Map<String, String>> get history =>
      List<Map<String, String>>.unmodifiable(_history);
  List<PendingTask> get taskHistory =>
      List<PendingTask>.unmodifiable(_taskHistory);

  void incrementTurnIndex() {
    _currentTurnIndex++;
  }

  void resetTurnIndex() {
    _currentTurnIndex = 0;
  }

  PendingConfirmation? get pendingConfirmation {
    if (_pendingConfirmation != null && _pendingConfirmation!.isExpired) {
      _pendingConfirmation = null;
    }
    return _pendingConfirmation;
  }

  bool get hasPendingConfirmation =>
      _pendingConfirmation != null && !_pendingConfirmation!.isExpired;

  PendingTask? get activeTask => _activeTask;
  bool get hasActiveTask => _activeTask != null && _activeTask!.isActive;

  /// Validates whether an asynchronous callback initiated under [originSessionId]
  /// is still valid within the active session lifecycle.
  bool isSessionValid(String? originSessionId) {
    if (originSessionId == null) return true;
    return _isSessionActive && _sessionId != null && _sessionId == originSessionId;
  }

  /// Starts a new active Jarvis session with an isolated session ID.
  void startNewSession([String? customId]) {
    final int rand = math.Random().nextInt(999999);
    _sessionId = customId ?? 'session_${DateTime.now().millisecondsSinceEpoch}_$rand';
    _isSessionActive = true;
    _currentTurnIndex = 0;
    _history.clear();
    if (_pendingConfirmation != null) {
      _pendingConfirmation!.isCancelled = true;
      _pendingConfirmation = null;
    }
    if (_activeTask != null) {
      _activeTask!.markCancelled('session_reset');
      _archiveTask(_activeTask!);
      _activeTask = null;
    }
    _pendingCandidates.clear();
    _activeAppName = null;
    _lastKnowledgeTopic = null;
    _lastUserQuery = null;
    _lastAssistantResponse = null;
  }

  /// Ends the active session and cleanly terminates/archives pending tasks/confirmations.
  void endSession() {
    _sessionId = null;
    _isSessionActive = false;
    _currentTurnIndex = 0;
    if (_pendingConfirmation != null) {
      _pendingConfirmation!.isCancelled = true;
      _pendingConfirmation = null;
    }
    if (_activeTask != null) {
      _activeTask!.markCancelled('session_ended');
      _archiveTask(_activeTask!);
      _activeTask = null;
    }
    _pendingCandidates.clear();
    _activeAppName = null;
    _lastKnowledgeTopic = null;
    _lastUserQuery = null;
    _lastAssistantResponse = null;
    _history.clear();
  }

  void recordActiveApp(String appName) {
    _activeAppName = appName.toLowerCase();
  }

  void recordPendingCandidates(List<String> candidates) {
    _pendingCandidates
      ..clear()
      ..addAll(candidates);
  }

  void clearPendingCandidates() {
    _pendingCandidates.clear();
  }

  void recordKnowledgeTopic(String topic) {
    _lastKnowledgeTopic = topic;
  }

  void _archiveTask(PendingTask task) {
    _taskHistory.add(task);
    if (_taskHistory.length > maxTaskHistory) {
      _taskHistory.removeRange(0, _taskHistory.length - maxTaskHistory);
    }
  }

  void recordTurn(String userQuery, String assistantResponse) {
    _lastUserQuery = userQuery;
    _lastAssistantResponse = assistantResponse;
    _history.add(<String, String>{
      'user': userQuery,
      'assistant': assistantResponse,
    });
    if (_history.length > maxHistoryTurns) {
      _history.removeRange(0, _history.length - maxHistoryTurns);
    }
  }

  /// Sets a pending confirmation for a consequential action.
  void setPendingConfirmation({
    required String actionName,
    required Map<String, dynamic> arguments,
    required String confirmationPrompt,
    String? operationId,
    String? sessionId,
    int? turnIndex,
    Duration? timeout,
    String? taskId,
  }) {
    _pendingConfirmation = PendingConfirmation(
      operationId: operationId,
      sessionId: sessionId ?? _sessionId ?? 'session_default',
      turnIndex: turnIndex ?? _currentTurnIndex,
      actionName: actionName,
      arguments: arguments,
      confirmationPrompt: confirmationPrompt,
      taskId: taskId ?? _activeTask?.taskId,
      timeout: timeout,
    );
  }

  /// Explicitly marks the pending confirmation as cancelled and clears it.
  void cancelPendingConfirmation([String? reason]) {
    if (_pendingConfirmation != null) {
      _pendingConfirmation!.isCancelled = true;
      _pendingConfirmation = null;
    }
  }

  /// Clears the pending confirmation.
  void clearPendingConfirmation() {
    _pendingConfirmation = null;
  }

  /// Starts a brand new isolated task and archives any previous active task.
  PendingTask startNewTask(String taskType, {String? goal, Map<String, dynamic>? initialSlots}) {
    if (_activeTask != null && _activeTask!.isActive) {
      _activeTask!.markCancelled('superceded_by_$taskType');
      _archiveTask(_activeTask!);
    }
    _pendingConfirmation = null;
    final int rand = math.Random().nextInt(9999);
    final String newId = 'task_${DateTime.now().millisecondsSinceEpoch}_$rand';
    final PendingTask task = PendingTask(
      taskId: newId,
      taskType: taskType,
      goal: goal,
      status: 'active',
      collectedSlots: initialSlots,
    );
    _activeTask = task;
    return task;
  }

  /// Marks the current active task as successfully completed and archives it.
  void completeActiveTask() {
    if (_activeTask != null) {
      _activeTask!.markCompleted();
      _archiveTask(_activeTask!);
      _activeTask = null;
    }
    _pendingConfirmation = null;
  }

  /// Cancels the current active task and archives it.
  void cancelActiveTask({String? reason}) {
    if (_activeTask != null) {
      _activeTask!.markCancelled(reason ?? 'user_cancelled');
      _archiveTask(_activeTask!);
      _activeTask = null;
    }
    _pendingConfirmation = null;
  }

  /// Sets or updates the active multi-turn task.
  void setActiveTask(PendingTask task) {
    if (_activeTask != null && _activeTask != task && _activeTask!.isActive) {
      _activeTask!.markCancelled('replaced');
      _archiveTask(_activeTask!);
    }
    _activeTask = task;
  }

  /// Records or switches the active multi-turn task with initial slots.
  void recordActiveTask(String taskType, {Map<String, dynamic>? slots}) {
    if (_activeTask == null || _activeTask!.taskType != taskType || !_activeTask!.isActive) {
      startNewTask(taskType, initialSlots: slots);
    } else if (slots != null) {
      slots.forEach((String key, dynamic val) => _activeTask!.updateSlot(key, val));
    }
  }

  /// Records or updates a task slot in the active task context across turns.
  void recordTaskSlot({
    required String taskType,
    required String key,
    required dynamic value,
  }) {
    if (_activeTask == null || _activeTask!.taskType != taskType || !_activeTask!.isActive) {
      startNewTask(taskType, initialSlots: <String, dynamic>{key: value});
    } else {
      _activeTask!.updateSlot(key, value);
    }
  }

  /// Gets a collected task slot from the active task.
  dynamic getTaskSlot(String taskType, String key) {
    if (_activeTask != null && _activeTask!.isActive && _activeTask!.taskType == taskType) {
      return _activeTask!.collectedSlots[key];
    }
    return null;
  }

  /// Gets all collected slots for the active task. Strictly returns null if task is completed or cancelled.
  Map<String, dynamic>? getActiveTaskSlots(String taskType) {
    if (_activeTask != null && _activeTask!.isActive && _activeTask!.taskType == taskType) {
      return Map<String, dynamic>.unmodifiable(_activeTask!.collectedSlots);
    }
    return null;
  }

  /// Formats the active task context as a system prompt injection string.
  String? formatActiveTaskContext() {
    if (_activeTask == null || !_activeTask!.isActive || _activeTask!.collectedSlots.isEmpty) return null;
    final StringBuffer sb = StringBuffer('[Active Task: ${_activeTask!.taskType}]\n');
    _activeTask!.collectedSlots.forEach((String k, dynamic v) {
      sb.writeln('- $k: $v');
    });
    return sb.toString().trim();
  }

  /// Clears the active task.
  void clearActiveTask() {
    cancelActiveTask(reason: 'cleared');
  }

  void clear() {
    _activeAppName = null;
    _pendingCandidates.clear();
    _lastKnowledgeTopic = null;
    _lastUserQuery = null;
    _lastAssistantResponse = null;
    _history.clear();
    _pendingConfirmation = null;
    _currentTurnIndex = 0;
    if (_activeTask != null) {
      _activeTask!.markCancelled('cleared');
      _archiveTask(_activeTask!);
      _activeTask = null;
    }
    _isSessionActive = false;
  }
}
