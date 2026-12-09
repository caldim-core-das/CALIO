import 'package:flutter/material.dart';

import '../../data/models/speech_provider_type.dart';

/// Interactive candidate provider chip row showing evaluated speech engines.
class CandidateSelector extends StatelessWidget {
  final SpeechProviderType selected;
  final ValueChanged<SpeechProviderType> onSelected;

  const CandidateSelector({
    super.key,
    required this.selected,
    required this.onSelected,
  });

  void _showCandidateDetails(BuildContext context, SpeechProviderType provider) {
    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (BuildContext ctx) {
        final theme = Theme.of(ctx);
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.settings_voice_outlined,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 12),
                  Text(
                    provider.displayName,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: provider == SpeechProviderType.assemblyAi
                          ? theme.colorScheme.primaryContainer
                          : theme.colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      provider == SpeechProviderType.assemblyAi
                          ? 'Active Provider'
                          : 'Phase 1 Candidate',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: provider == SpeechProviderType.assemblyAi
                            ? theme.colorScheme.onPrimaryContainer
                            : theme.colorScheme.onSecondaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                'Evaluation Notes:',
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                provider.candidateDescription,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      provider == SpeechProviderType.assemblyAi
                          ? Icons.check_circle_outline
                          : Icons.info_outline,
                      size: 20,
                      color: provider == SpeechProviderType.assemblyAi
                          ? theme.colorScheme.primary
                          : theme.colorScheme.outline,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        provider == SpeechProviderType.assemblyAi
                            ? 'Connected to local backend for secure temporary tokens and real-time streaming.'
                            : 'Integration and API credentials are kept for Phase 2 upon architecture approval.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: provider == SpeechProviderType.assemblyAi
                              ? theme.colorScheme.primary
                              : theme.colorScheme.outline,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: SpeechProviderType.values.map((SpeechProviderType provider) {
          final bool isSelected = provider == selected;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ActionChip(
              avatar: isSelected
                  ? Icon(Icons.check_circle, size: 16, color: colorScheme.primary)
                  : const Icon(Icons.cloud_outlined, size: 16),
              label: Text(
                provider.shortName,
                style: TextStyle(
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                  color: isSelected ? colorScheme.primary : colorScheme.onSurface,
                ),
              ),
              backgroundColor: isSelected
                  ? colorScheme.primaryContainer.withValues(alpha: 0.5)
                  : colorScheme.surface,
              side: BorderSide(
                color: isSelected
                    ? colorScheme.primary
                    : colorScheme.outlineVariant,
              ),
              onPressed: () {
                onSelected(provider);
                _showCandidateDetails(context, provider);
              },
            ),
          );
        }).toList(),
      ),
    );
  }
}
