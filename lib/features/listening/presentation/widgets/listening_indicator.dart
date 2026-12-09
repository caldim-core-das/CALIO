import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Live audio waveform/equalizer visualizer reacting to microphone audio energy.
class ListeningIndicator extends StatefulWidget {
  final bool isListening;
  final double audioEnergy;
  final int barCount;

  const ListeningIndicator({
    super.key,
    required this.isListening,
    required this.audioEnergy,
    this.barCount = 7,
  });

  @override
  State<ListeningIndicator> createState() => _ListeningIndicatorState();
}

class _ListeningIndicatorState extends State<ListeningIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _idleAnimController;

  @override
  void initState() {
    super.initState();
    _idleAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat();
  }

  @override
  void dispose() {
    _idleAnimController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return AnimatedBuilder(
      animation: _idleAnimController,
      builder: (context, child) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(widget.barCount, (int index) {
            final double normalizedIndex =
                (index - (widget.barCount ~/ 2)).abs() / (widget.barCount / 2);

            double height;
            if (widget.isListening) {
              // Center bars are taller, modulated by live audio energy + subtle wave
              final double wave = math.sin(
                (_idleAnimController.value * 2 * math.pi) + (index * 0.8),
              );
              final double baseEnergy = widget.audioEnergy.clamp(0.05, 1.0);
              final double dynamicHeight =
                  (baseEnergy * 36.0 * (1.0 - (normalizedIndex * 0.4))) +
                  (wave * 4.0);
              height = dynamicHeight.clamp(6.0, 48.0);
            } else {
              // Gentle resting breathing line
              height = 4.0;
            }

            final Color barColor = widget.isListening
                ? colorScheme.primary
                : colorScheme.outlineVariant;

            return AnimatedContainer(
              duration: const Duration(milliseconds: 90),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: 5,
              height: height,
              decoration: BoxDecoration(
                color: barColor,
                borderRadius: BorderRadius.circular(4),
              ),
            );
          }),
        );
      },
    );
  }
}
