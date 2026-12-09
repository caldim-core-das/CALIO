import 'package:flutter/material.dart';

/// Error banner widget with explicit retry action.
class ErrorBanner extends StatelessWidget {
  final String errorMessage;
  final bool canRetry;
  final bool isPermissionDenied;
  final VoidCallback onRetry;
  final VoidCallback? onDismiss;

  const ErrorBanner({
    super.key,
    required this.errorMessage,
    required this.canRetry,
    this.isPermissionDenied = false,
    required this.onRetry,
    this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: colorScheme.error.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: colorScheme.error.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: colorScheme.error.withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
            child: Icon(
              isPermissionDenied
                  ? Icons.mic_off_rounded
                  : Icons.error_outline_rounded,
              color: colorScheme.error,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isPermissionDenied ? 'Permission Required' : 'Audio Error',
                  style: textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: colorScheme.error,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  errorMessage,
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurface.withValues(alpha: 0.85),
                  ),
                ),
              ],
            ),
          ),
          if (canRetry) ...[
            const SizedBox(width: 10),
            FilledButton(
              onPressed: onRetry,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                backgroundColor: colorScheme.error,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('Retry'),
            ),
          ],
        ],
      ),
    );
  }
}
