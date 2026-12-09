import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'observation_result.dart';

/// Outcome classifications for the Jarvis Operation Ledger.
enum OperationState {
  initialized,
  dispatched,
  verifying,
  verified,
  unverified,
  partialSuccess,
  unknown,
  requiresUserAction,
  failed,
}

/// An immutable record of an executed operation in the Jarvis ledger.
class LedgerEntry {
  final String operationId;
  final String actionName;
  final Map<String, dynamic> arguments;
  final int timestampMs;
  OperationState state;
  Map<String, dynamic>? result;
  String? errorMessage;
  int retryCount;
  final String? sessionId;
  final int? turnIndex;
  final String? idempotencyKey;
  ObservationResult? observation;

  LedgerEntry({
    required this.operationId,
    required this.actionName,
    required this.arguments,
    required this.timestampMs,
    this.state = OperationState.initialized,
    this.result,
    this.errorMessage,
    this.retryCount = 0,
    this.sessionId,
    this.turnIndex,
    this.idempotencyKey,
    this.observation,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'operation_id': operationId,
        'action_name': actionName,
        'arguments': arguments,
        'timestamp_ms': timestampMs,
        'state': state.name,
        'result': result,
        'error_message': errorMessage,
        'retry_count': retryCount,
        if (sessionId != null) 'session_id': sessionId,
        if (turnIndex != null) 'turn_index': turnIndex,
        if (idempotencyKey != null) 'idempotency_key': idempotencyKey,
        if (observation != null) 'observation': observation!.toJson(),
      };
}

/// The Jarvis Operation Ledger: tracks execution state, guarantees turn-scoped idempotency,
/// deduplicates rapid requests, and supports truthful outcome reporting.
class OperationLedger {
  final Map<String, LedgerEntry> _entries = <String, LedgerEntry>{};
  final Duration deduplicationWindow;

  OperationLedger({
    this.deduplicationWindow = const Duration(seconds: 2),
  });

  /// Generates a standard RFC 4122 v4 UUID.
  static String generateOperationId() {
    final Random random = Random.secure();
    final List<int> values = List<int>.generate(16, (_) => random.nextInt(256));
    values[6] = (values[6] & 0x0f) | 0x40; // Version 4
    values[8] = (values[8] & 0x3f) | 0x80; // Variant 1

    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < values.length; i++) {
      if (i == 4 || i == 6 || i == 8 || i == 10) buffer.write('-');
      buffer.write(values[i].toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// Produces deterministic, sorted canonical JSON for arguments.
  static String canonicalJson(Map<String, dynamic> args) {
    final List<String> sortedKeys = args.keys.toList()..sort();
    final Map<String, dynamic> sortedMap = <String, dynamic>{};
    for (final String k in sortedKeys) {
      final dynamic val = args[k];
      if (val is Map<String, dynamic>) {
        sortedMap[k] = jsonDecode(canonicalJson(val));
      } else if (val is List) {
        sortedMap[k] = val;
      } else {
        sortedMap[k] = val;
      }
    }
    return jsonEncode(sortedMap);
  }

  /// Computes a turn-scoped SHA-256 idempotency key:
  /// SHA-256(sessionId:turnIndex:actionName:canonicalJson(arguments)).
  static String computeIdempotencyKey({
    required String actionName,
    required Map<String, dynamic> arguments,
    String? sessionId,
    int? turnIndex,
  }) {
    final String sess = sessionId ?? 'default_session';
    final int turn = turnIndex ?? 0;
    final String canon = canonicalJson(arguments);
    final String raw = '$sess:$turn:$actionName:$canon';
    return sha256.convert(utf8.encode(raw)).toString();
  }

  /// Checks if an identical operation has already been dispatched/verified in this turn or sliding window.
  bool isDuplicate(
    String actionName,
    Map<String, dynamic> arguments, {
    String? sessionId,
    int? turnIndex,
  }) {
    if (sessionId != null && turnIndex != null) {
      final String targetKey = computeIdempotencyKey(
        actionName: actionName,
        arguments: arguments,
        sessionId: sessionId,
        turnIndex: turnIndex,
      );
      for (final LedgerEntry entry in _entries.values) {
        if (entry.idempotencyKey == targetKey) {
          if (entry.state == OperationState.dispatched ||
              entry.state == OperationState.verifying ||
              entry.state == OperationState.verified ||
              entry.state == OperationState.unverified ||
              entry.state == OperationState.partialSuccess ||
              entry.state == OperationState.unknown ||
              entry.state == OperationState.requiresUserAction) {
            debugPrint('[OperationLedger] Detected turn-scoped duplicate: $actionName (key: $targetKey)');
            return true;
          }
        }
      }
      return false;
    }

    final int now = DateTime.now().millisecondsSinceEpoch;
    final String sig = _computeSignature(actionName, arguments);

    for (final LedgerEntry entry in _entries.values) {
      if (now - entry.timestampMs <= deduplicationWindow.inMilliseconds) {
        if (_computeSignature(entry.actionName, entry.arguments) == sig) {
          if (entry.state == OperationState.dispatched ||
              entry.state == OperationState.verifying ||
              entry.state == OperationState.verified ||
              entry.state == OperationState.unverified ||
              entry.state == OperationState.partialSuccess ||
              entry.state == OperationState.unknown ||
              entry.state == OperationState.requiresUserAction) {
            debugPrint('[OperationLedger] Detected duplicate operation: $actionName within ${deduplicationWindow.inSeconds}s window.');
            return true;
          }
        }
      }
    }
    return false;
  }

  /// Initializes a new operation in the ledger and returns its unique operation ID.
  /// If an operation with the same turn-scoped idempotency key already exists, returns its existing operation ID.
  String registerOperation(
    String actionName,
    Map<String, dynamic> arguments, {
    String? sessionId,
    int? turnIndex,
    String? idempotencyKey,
    String? operationId,
  }) {
    final String key = idempotencyKey ??
        computeIdempotencyKey(
          actionName: actionName,
          arguments: arguments,
          sessionId: sessionId,
          turnIndex: turnIndex,
        );

    for (final LedgerEntry existing in _entries.values) {
      if (existing.idempotencyKey == key) {
        return existing.operationId;
      }
    }

    final String opId = operationId ?? generateOperationId();
    final LedgerEntry entry = LedgerEntry(
      operationId: opId,
      actionName: actionName,
      arguments: arguments,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      state: OperationState.initialized,
      sessionId: sessionId,
      turnIndex: turnIndex,
      idempotencyKey: key,
    );
    _entries[opId] = entry;
    return opId;
  }

  /// Transitions the operation state.
  void updateState(
    String operationId,
    OperationState state, {
    Map<String, dynamic>? result,
    String? errorMessage,
    ObservationResult? observation,
  }) {
    final LedgerEntry? entry = _entries[operationId];
    if (entry == null) return;

    entry.state = state;
    if (result != null) entry.result = result;
    if (errorMessage != null) entry.errorMessage = errorMessage;
    if (observation != null) entry.observation = observation;
    debugPrint('[OperationLedger] Operation $operationId ($entry.actionName) -> ${state.name}');
  }

  /// Records an empirical ObservationResult directly, syncing state and result data.
  void recordObservation(String operationId, ObservationResult observation) {
    final LedgerEntry? entry = _entries[operationId];
    if (entry == null) return;

    entry.observation = observation;
    entry.state = observation.toOperationState();
    if (observation.data.isNotEmpty) {
      entry.result = observation.data;
    }
    if (observation.status == VerificationStatus.failure) {
      entry.errorMessage = observation.message;
    }
    debugPrint('[OperationLedger] Recorded observation for $operationId (${entry.actionName}): ${observation.status.name} (evidence: ${observation.evidenceSource})');
  }

  /// Increments retry count for an operation.
  void recordRetry(String operationId) {
    final LedgerEntry? entry = _entries[operationId];
    if (entry != null) entry.retryCount++;
  }

  /// Retrieves a ledger entry by ID.
  LedgerEntry? getEntry(String operationId) => _entries[operationId];

  /// Retrieves a ledger entry by turn-scoped idempotency key.
  LedgerEntry? getEntryByIdempotencyKey(String key) {
    for (final LedgerEntry entry in _entries.values) {
      if (entry.idempotencyKey == key) return entry;
    }
    return null;
  }

  /// Lists all recorded ledger entries.
  List<LedgerEntry> get allEntries => _entries.values.toList();

  /// Clears historical ledger entries older than the retention window.
  void pruneHistory({Duration retention = const Duration(hours: 1)}) {
    final int cutoff = DateTime.now().subtract(retention).millisecondsSinceEpoch;
    _entries.removeWhere((id, entry) => entry.timestampMs < cutoff);
  }

  /// Clears all entries from the operation ledger (invoked on session reset/sleep).
  void clear() {
    _entries.clear();
  }

  String _computeSignature(String action, Map<String, dynamic> args) {
    final List<String> keys = args.keys.toList()..sort();
    final StringBuffer sb = StringBuffer(action);
    for (final String k in keys) {
      sb.write('|$k:${args[k]}');
    }
    return sb.toString();
  }
}
