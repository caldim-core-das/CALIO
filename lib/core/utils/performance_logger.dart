import 'package:flutter/foundation.dart';

/// Metrics breakdown for a single Voice-to-Action pipeline execution turn.
class PipelineMetrics {
  final String rawUtterance;
  final int startTimeMs;
  int? vadSilenceConfirmedMs;
  int? asrFinalizedMs;
  int? fastPathEvaluatedMs;
  bool isFastPathHit = false;
  int? reasoningDispatchedMs;
  int? reasoningCompletedMs;
  int? planGeneratedMs;
  int? toolDispatchedMs;
  int? androidExecutionCompletedMs;
  int? ledgerVerifiedMs;
  int? ttsStartedMs;
  int? totalCompletedMs;

  PipelineMetrics({
    required this.rawUtterance,
    int? startTimeMs,
  }) : startTimeMs = startTimeMs ?? DateTime.now().millisecondsSinceEpoch;

  int get totalDurationMs =>
      (totalCompletedMs ?? DateTime.now().millisecondsSinceEpoch) - startTimeMs;

  int get asrDurationMs =>
      (asrFinalizedMs != null && vadSilenceConfirmedMs != null)
          ? (asrFinalizedMs! - vadSilenceConfirmedMs!)
          : 0;

  int get reasoningDurationMs =>
      (reasoningCompletedMs != null && reasoningDispatchedMs != null)
          ? (reasoningCompletedMs! - reasoningDispatchedMs!)
          : 0;

  int get androidExecutionDurationMs =>
      (androidExecutionCompletedMs != null && toolDispatchedMs != null)
          ? (androidExecutionCompletedMs! - toolDispatchedMs!)
          : 0;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'utterance': rawUtterance,
        'total_duration_ms': totalDurationMs,
        'is_fast_path': isFastPathHit,
        'asr_duration_ms': asrDurationMs,
        'reasoning_duration_ms': reasoningDurationMs,
        'android_execution_duration_ms': androidExecutionDurationMs,
      };

  String formatSummary() {
    final StringBuffer sb = StringBuffer();
    sb.writeln('================ [PERF_LATENCY REPORT] ================');
    sb.writeln('Utterance: "$rawUtterance"');
    sb.writeln('Fast-Path Hit: $isFastPathHit');
    if (asrFinalizedMs != null && startTimeMs > 0) {
      sb.writeln('1. Transcription Ready: ${asrFinalizedMs! - startTimeMs}ms');
    }
    if (fastPathEvaluatedMs != null && asrFinalizedMs != null) {
      sb.writeln('2. Fast-Path Evaluation: ${fastPathEvaluatedMs! - asrFinalizedMs!}ms');
    }
    if (!isFastPathHit && reasoningCompletedMs != null && reasoningDispatchedMs != null) {
      sb.writeln('3. Cloud LLM Reasoning: ${reasoningCompletedMs! - reasoningDispatchedMs!}ms');
    }
    if (planGeneratedMs != null && (reasoningCompletedMs != null || fastPathEvaluatedMs != null)) {
      final int base = reasoningCompletedMs ?? fastPathEvaluatedMs!;
      sb.writeln('4. Task Planning (PlanGraph): ${planGeneratedMs! - base}ms');
    }
    if (androidExecutionCompletedMs != null && toolDispatchedMs != null) {
      sb.writeln('5. Android Platform Execution: ${androidExecutionCompletedMs! - toolDispatchedMs!}ms');
    }
    if (ledgerVerifiedMs != null && androidExecutionCompletedMs != null) {
      sb.writeln('6. Ledger Verification: ${ledgerVerifiedMs! - androidExecutionCompletedMs!}ms');
    }
    if (ttsStartedMs != null && ledgerVerifiedMs != null) {
      sb.writeln('7. TTS Audio Dispatch: ${ttsStartedMs! - ledgerVerifiedMs!}ms');
    }
    sb.writeln('>>> TOTAL VOICE-TO-ACTION LATENCY: ${totalDurationMs}ms <<<');
    sb.writeln('======================================================');
    return sb.toString();
  }
}

/// Central latency logger tracking real-time responsiveness of Jarvis.
class PerformanceLogger {
  static const int maxHistoryEntries = 100;
  static final List<PipelineMetrics> _history = <PipelineMetrics>[];

  /// Creates and starts tracking a new pipeline turn.
  static PipelineMetrics startTurn(String utterance) {
    final PipelineMetrics metrics = PipelineMetrics(rawUtterance: utterance);
    _history.add(metrics);
    if (_history.length > maxHistoryEntries) {
      _history.removeRange(0, _history.length - maxHistoryEntries);
    }
    return metrics;
  }

  /// Logs the completed breakdown to debugPrint and console.
  static void logCompletion(PipelineMetrics metrics) {
    metrics.totalCompletedMs = DateTime.now().millisecondsSinceEpoch;
    debugPrint(metrics.formatSummary());
  }

  static List<PipelineMetrics> get history => List<PipelineMetrics>.unmodifiable(_history);

  static void clear() => _history.clear();
}
