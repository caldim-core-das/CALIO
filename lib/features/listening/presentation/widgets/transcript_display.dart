import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/app_theme.dart';

/// Presentation card displaying live interim transcripts and confirmed final transcripts.
class TranscriptDisplay extends StatelessWidget {
  final String interimTranscript;
  final String finalTranscript;
  final bool isListening;
  final VoidCallback? onClear;

  const TranscriptDisplay({
    super.key,
    required this.interimTranscript,
    required this.finalTranscript,
    required this.isListening,
    this.onClear,
  });

  bool get _hasContent =>
      interimTranscript.isNotEmpty || finalTranscript.isNotEmpty;

  void _copyToClipboard(BuildContext context) {
    final String fullText = [
      if (finalTranscript.isNotEmpty) finalTranscript,
      if (interimTranscript.isNotEmpty) interimTranscript,
    ].join(' ').trim();

    if (fullText.isNotEmpty) {
      Clipboard.setData(ClipboardData(text: fullText));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Transcript copied to clipboard'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;

    return GlassSurfaceCard(
      padding: const EdgeInsets.all(20),
      borderRadius: BorderRadius.circular(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Card header with labels and quick actions
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: colorScheme.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  Icons.graphic_eq_rounded,
                  size: 16,
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                'TRANSCRIPTION',
                style: textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.3,
                  color: colorScheme.primary,
                ),
              ),
              const Spacer(),
              if (_hasContent) ...[
                IconButton(
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  tooltip: 'Copy transcript',
                  onPressed: () => _copyToClipboard(context),
                  visualDensity: VisualDensity.compact,
                ),
                if (onClear != null && !isListening)
                  IconButton(
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    tooltip: 'Clear transcript',
                    onPressed: onClear,
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ],
          ),
          const Divider(height: 24),

          // Transcript text area
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 112),
            child: _hasContent
                ? SelectableText.rich(
                    TextSpan(
                      children: [
                        if (finalTranscript.isNotEmpty)
                          TextSpan(
                            text: finalTranscript,
                            style: textTheme.bodyLarge?.copyWith(
                              color: colorScheme.onSurface,
                              height: 1.55,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                        if (finalTranscript.isNotEmpty &&
                            interimTranscript.isNotEmpty)
                          const TextSpan(text: ' '),
                        if (interimTranscript.isNotEmpty)
                          TextSpan(
                            text: interimTranscript,
                            style: textTheme.bodyLarge?.copyWith(
                              color: colorScheme.primary,
                              fontStyle: FontStyle.italic,
                              height: 1.55,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                      ],
                    ),
                  )
                : Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: colorScheme.primary.withValues(alpha: 0.08),
                          ),
                          child: Icon(
                            isListening
                                ? Icons.hearing_rounded
                                : Icons.mic_none_rounded,
                            size: 28,
                            color: colorScheme.primary.withValues(alpha: 0.7),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          isListening
                              ? 'Listening for speech...'
                              : 'Tap microphone and speak',
                          style: textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurface.withValues(alpha: 0.55),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),

          // Live interim indicator pill
          if (isListening && interimTranscript.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colorScheme.secondary,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  'Live interim recognition',
                  style: textTheme.labelSmall?.copyWith(
                    color: colorScheme.secondary,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
