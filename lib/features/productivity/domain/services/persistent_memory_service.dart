import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../../data/services/persistent_productivity_storage.dart';

/// Service managing persistent user-approved memory (user preferences, facts, stored identity details).
/// This is strictly separated from short-term conversational turns.
class PersistentMemoryService {
  final PersistentProductivityStorage _storage;
  final String userId;

  /// In-memory cache of loaded memories to eliminate redundant storage I/O during multi-hop turns.
  List<String>? _cachedMemories;

  /// Pattern matching credentials, passwords, tokens, and private keys to prevent storage of sensitive secrets.
  static final RegExp _secretPattern = RegExp(
    r'(?:password|passwd|secret|api[_\s-]?key|auth[_\s-]?token|bearer\s+[a-zA-Z0-9_\-\.]+|private[_\s-]?key|ssh-rsa|sk-[a-zA-Z0-9]+)',
    caseSensitive: false,
  );

  PersistentMemoryService({
    PersistentProductivityStorage? storage,
    String? userId,
  })  : _storage = storage ?? PlatformPreferenceProductivityStorage(),
        userId = (userId != null && userId.trim().isNotEmpty) ? userId.trim() : 'default_user';

  /// Isolated storage key per user. Defaults to legacy key for 'default_user' to preserve existing data.
  String get _memoryKey => userId == 'default_user'
      ? 'siribot_persistent_user_memory'
      : 'siribot_persistent_user_memory_$userId';

  /// Evaluates whether a fact candidate contains sensitive credentials or secrets.
  static bool isSensitiveSecret(String fact) {
    return _secretPattern.hasMatch(fact);
  }

  /// Explicitly preloads memories from persistent storage into memory cache.
  Future<List<String>> loadMemories() async {
    return getMemories(forceRefresh: true);
  }

  /// Clears in-memory cache to ensure the next read loads directly from storage.
  void clearCache() {
    _cachedMemories = null;
  }

  /// Retrieves all saved memories for the active user.
  Future<List<String>> getMemories({bool forceRefresh = false}) async {
    if (_cachedMemories != null && !forceRefresh) {
      return List<String>.from(_cachedMemories!);
    }

    try {
      final String? rawJson = await _storage.readString(_memoryKey);
      if (rawJson == null || rawJson.trim().isEmpty) {
        _cachedMemories = <String>[];
        return <String>[];
      }
      final dynamic decoded = jsonDecode(rawJson);
      if (decoded is List) {
        _cachedMemories = decoded
            .map((dynamic e) => e.toString().trim())
            .where((String s) => s.isNotEmpty)
            .toList();
        return List<String>.from(_cachedMemories!);
      }
      _cachedMemories = <String>[];
      return <String>[];
    } catch (e) {
      debugPrint('[PersistentMemoryService] Error reading memories from storage: $e');
      _cachedMemories = <String>[];
      return <String>[];
    }
  }

  /// Known mutually-exclusive preference pairs to detect and prevent contradictory duplicates.
  static final List<List<String>> _contradictionPairs = <List<String>>[
    <String>['short answers', 'detailed explanations'],
    <String>['concise answers', 'long answers'],
    <String>['brief answers', 'in-depth explanations'],
    <String>['light mode', 'dark mode'],
    <String>['metric', 'imperial'],
    <String>['celsius', 'fahrenheit'],
    <String>['12-hour', '24-hour'],
  ];

  /// Persists a new user memory fact.
  /// Rejects empty facts, duplicates, and sensitive secrets (passwords, API keys, tokens).
  /// If the new fact directly contradicts or supersedes an existing preference, updates it in-place.
  Future<bool> addMemory(String memoryFact) async {
    final String trimmed = memoryFact.trim();
    if (trimmed.isEmpty) return false;

    // Safety gate: never store credentials, passwords, or authentication secrets
    if (isSensitiveSecret(trimmed)) {
      debugPrint('[PersistentMemoryService] Refusing to persist sensitive secret/credential.');
      return false;
    }

    try {
      final List<String> existing = await getMemories(forceRefresh: true);
      if (existing.any((String m) => m.toLowerCase() == trimmed.toLowerCase())) {
        return true; // Already saved
      }

      // Contradiction prevention: if new fact supersedes an existing contradictory preference, replace it
      String? contradictoryOldFact;
      final String trimmedLower = trimmed.toLowerCase();
      for (final List<String> pair in _contradictionPairs) {
        final String? matchingNew = pair.cast<String?>().firstWhere((p) => trimmedLower.contains(p!), orElse: () => null);
        if (matchingNew != null) {
          for (final String existingFact in existing) {
            final String exLower = existingFact.toLowerCase();
            final bool hasContradiction = pair.any((p) => p != matchingNew && exLower.contains(p));
            if (hasContradiction) {
              contradictoryOldFact = existingFact;
              break;
            }
          }
        }
        if (contradictoryOldFact != null) break;
      }

      if (contradictoryOldFact != null) {
        final List<String> updated = List<String>.from(existing);
        final int idx = updated.indexOf(contradictoryOldFact);
        if (idx != -1) {
          updated[idx] = trimmed;
          await _storage.writeString(_memoryKey, jsonEncode(updated));
          _cachedMemories = updated;
          debugPrint('[PersistentMemoryService] Replaced contradictory preference "$contradictoryOldFact" with "$trimmed" for user ($userId)');
          return true;
        }
      }

      final List<String> updated = List<String>.from(existing)..add(trimmed);
      await _storage.writeString(_memoryKey, jsonEncode(updated));
      _cachedMemories = updated;
      debugPrint('[PersistentMemoryService] Persisted new memory for user ($userId): "$trimmed"');
      return true;
    } catch (e) {
      _cachedMemories = null;
      debugPrint('[PersistentMemoryService] Error writing memory to storage: $e');
      return false;
    }
  }

  /// Searches memories matching [query]. If query is null or empty, returns all memories.
  Future<List<String>> searchMemories([String? query]) async {
    final List<String> all = await getMemories();
    if (query == null || query.trim().isEmpty) {
      return all;
    }
    final String clean = query.trim().toLowerCase();
    return all.where((String m) => m.toLowerCase().contains(clean)).toList();
  }

  /// Updates an existing memory identified by [targetQuery] with [newFact].
  Future<({bool success, String? oldFact, String message, bool isAmbiguous, List<String> matches})> updateMemory({
    required String targetQuery,
    required String newFact,
  }) async {
    final String trimmedNew = newFact.trim();
    if (trimmedNew.isEmpty) {
      return (success: false, oldFact: null, message: 'New memory fact cannot be empty.', isAmbiguous: false, matches: <String>[]);
    }
    if (isSensitiveSecret(trimmedNew)) {
      return (success: false, oldFact: null, message: 'Refused to update memory: sensitive credentials or secrets cannot be stored.', isAmbiguous: false, matches: <String>[]);
    }

    final String cleanTarget = targetQuery.trim().toLowerCase();
    final List<String> existing = await getMemories(forceRefresh: true);
    final List<String> matches = existing.where((String m) => m.toLowerCase().contains(cleanTarget)).toList();

    if (matches.isEmpty) {
      return (success: false, oldFact: null, message: 'No existing memory found matching "$targetQuery".', isAmbiguous: false, matches: <String>[]);
    }

    if (matches.length > 1) {
      return (success: false, oldFact: null, message: 'Multiple memories match "$targetQuery". Please specify which one to update.', isAmbiguous: true, matches: matches);
    }

    final String oldFact = matches.first;
    final List<String> updated = List<String>.from(existing);
    final int idx = updated.indexOf(oldFact);
    if (idx != -1) {
      updated[idx] = trimmedNew;
      try {
        await _storage.writeString(_memoryKey, jsonEncode(updated));
        _cachedMemories = updated;
        return (success: true, oldFact: oldFact, message: 'Updated memory from "$oldFact" to "$trimmedNew".', isAmbiguous: false, matches: matches);
      } catch (e) {
        _cachedMemories = null;
        return (success: false, oldFact: null, message: 'Storage error updating memory: $e', isAmbiguous: false, matches: <String>[]);
      }
    }
    return (success: false, oldFact: null, message: 'Could not update memory.', isAmbiguous: false, matches: <String>[]);
  }

  /// Deletes a specific memory matching [targetQuery].
  /// If multiple memories match, reports ambiguity without deleting.
  Future<({bool success, String? deletedFact, String message, bool isAmbiguous, List<String> matches})> deleteMemory(String targetQuery) async {
    final String cleanTarget = targetQuery.trim().toLowerCase();
    if (cleanTarget.isEmpty) {
      return (success: false, deletedFact: null, message: 'Target query cannot be empty.', isAmbiguous: false, matches: <String>[]);
    }

    final List<String> existing = await getMemories(forceRefresh: true);
    final List<String> matches = existing.where((String m) => m.toLowerCase().contains(cleanTarget)).toList();

    if (matches.isEmpty) {
      return (success: false, deletedFact: null, message: 'No memory found matching "$targetQuery".', isAmbiguous: false, matches: <String>[]);
    }

    if (matches.length > 1) {
      return (success: false, deletedFact: null, message: 'Multiple memories match "$targetQuery": ${matches.join(", ")}. Please specify which memory you would like to forget.', isAmbiguous: true, matches: matches);
    }

    final String toDelete = matches.first;
    final bool removed = await removeMemory(toDelete, exactMatch: true);
    if (removed) {
      return (success: true, deletedFact: toDelete, message: 'Deleted memory: "$toDelete"', isAmbiguous: false, matches: matches);
    } else {
      return (success: false, deletedFact: null, message: 'Could not delete memory "$toDelete".', isAmbiguous: false, matches: <String>[]);
    }
  }

  /// Removes memories matching the given query string.
  /// When [exactMatch] is true, only removes entries whose trimmed lowercase text equals [memoryFact].
  Future<bool> removeMemory(String memoryFact, {bool exactMatch = false}) async {
    final String query = memoryFact.trim().toLowerCase();
    if (query.isEmpty) return false;

    try {
      final List<String> existing = await getMemories(forceRefresh: true);
      final int initialLen = existing.length;
      final List<String> updated = List<String>.from(existing);
      updated.removeWhere((String m) {
        final String candidate = m.trim().toLowerCase();
        return exactMatch ? candidate == query : candidate.contains(query);
      });
      if (updated.length < initialLen) {
        await _storage.writeString(_memoryKey, jsonEncode(updated));
        _cachedMemories = updated;
        return true;
      }
      return false;
    } catch (e) {
      _cachedMemories = null;
      debugPrint('[PersistentMemoryService] Error removing memory from storage: $e');
      return false;
    }
  }

  /// Completely clears all memories for the active user.
  Future<bool> clearAllMemories() async {
    try {
      await _storage.writeString(_memoryKey, null);
      _cachedMemories = <String>[];
      return true;
    } catch (e) {
      _cachedMemories = null;
      debugPrint('[PersistentMemoryService] Error clearing memories: $e');
      return false;
    }
  }

  /// Formats relevant stored memories into a system prompt block.
  /// If [query] is provided and memory pool is large (>5 items), filters/prioritizes memories
  /// sharing semantic keywords with the current query.
  Future<String> formatForSystemPrompt({String? query}) async {
    try {
      final List<String> allMemories = await getMemories();
      if (allMemories.isEmpty) {
        return '';
      }

      List<String> selectedMemories = allMemories;

      // Avoid unnecessarily bloating prompt if there are many memories (>5 items)
      if (query != null && query.trim().isNotEmpty && allMemories.length > 5) {
        final List<String> queryWords = query
            .toLowerCase()
            .split(RegExp(r'\s+'))
            .where((String w) => w.length > 3)
            .toList();

        final List<String> relevant = allMemories.where((String m) {
          final String mLower = m.toLowerCase();
          return queryWords.any((String w) => mLower.contains(w));
        }).toList();

        if (relevant.isNotEmpty) {
          selectedMemories = relevant;
        } else {
          // If no specific keyword match, use the most recent 5 memories
          selectedMemories = allMemories.sublist(allMemories.length - 5);
        }
      }

      final StringBuffer sb = StringBuffer();
      sb.writeln('\n[Persistent User Memory]:');
      for (final String mem in selectedMemories) {
        sb.writeln('- $mem');
      }
      return sb.toString();
    } catch (e) {
      debugPrint('[PersistentMemoryService] Error formatting system prompt: $e');
      return '';
    }
  }
}
