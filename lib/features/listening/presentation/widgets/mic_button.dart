import 'package:flutter/material.dart';

/// Professional animated microphone button with dynamic audio-energy pulse.
class MicButton extends StatefulWidget {
  final bool isListening;
  final double audioEnergy;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const MicButton({
    super.key,
    required this.isListening,
    required this.audioEnergy,
    required this.onTap,
    this.onLongPress,
  });

  @override
  State<MicButton> createState() => _MicButtonState();
}

class _MicButtonState extends State<MicButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    // Active color when recording vs idle primary color
    final Color buttonColor = widget.isListening
        ? colorScheme.error
        : colorScheme.primary;

    return Semantics(
      button: true,
      label: widget.isListening ? 'Stop listening' : 'Start listening',
      child: AnimatedBuilder(
        animation: _pulseController,
        builder: (context, child) {
          // Dynamic scale based on energy level + pulse cycle
          final double pulseValue = _pulseController.value;
          final double energyBoost = widget.isListening
              ? (widget.audioEnergy.clamp(0.0, 1.0) * 0.35)
              : 0.0;
          final double outerRingScale = widget.isListening
              ? 1.0 + (pulseValue * 0.4) + energyBoost
              : 1.0;
          final double outerRingOpacity = widget.isListening
              ? ((1.0 - pulseValue) * 0.45).clamp(0.0, 1.0)
              : 0.0;

          return SizedBox(
            width: 120,
            height: 120,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Outer pulsing glow ring
                if (widget.isListening)
                  Transform.scale(
                    scale: outerRingScale,
                    child: Container(
                      width: 90,
                      height: 90,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: buttonColor.withValues(alpha: outerRingOpacity),
                      ),
                    ),
                  ),

                // Secondary soft pulse
                if (widget.isListening)
                  Transform.scale(
                    scale: 1.0 + (energyBoost * 0.8),
                    child: Container(
                      width: 80,
                      height: 80,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: buttonColor.withValues(alpha: 0.3),
                            blurRadius: 20,
                            spreadRadius: 4,
                          ),
                        ],
                      ),
                    ),
                  ),

                // Standby subtle aura ring
                if (!widget.isListening)
                  Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: buttonColor.withValues(alpha: 0.25),
                        width: 1.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: buttonColor.withValues(alpha: 0.18),
                          blurRadius: 24,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                  ),

                // Primary central button
                Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: widget.isListening
                          ? <Color>[colorScheme.error, colorScheme.error.withValues(alpha: 0.8)]
                          : <Color>[colorScheme.primary, colorScheme.secondary],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: buttonColor.withValues(alpha: 0.38),
                        blurRadius: 20,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Material(
                    color: Colors.transparent,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: widget.onTap,
                      onLongPress: widget.onLongPress,
                      splashColor: Colors.white24,
                      child: SizedBox(
                        width: 78,
                        height: 78,
                        child: Icon(
                          widget.isListening ? Icons.stop_rounded : Icons.mic_rounded,
                          size: 36,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
