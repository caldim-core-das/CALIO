import 'package:flutter/material.dart';

/// Interactive animated voice orb widget for active speech recognition states.
///
/// Features:
/// - Seamless looping animated orb asset derived directly from the reference media.
/// - Dynamic audio-energy reactive scale and ambient glow bloom.
/// - Tap to stop listening/finalize command.
/// - Smooth entrance and exit animations.
class VoiceOrbWidget extends StatelessWidget {
  final double audioEnergy;
  final VoidCallback onTap;
  final double size;
  final bool isAnimating;

  const VoiceOrbWidget({
    super.key,
    required this.audioEnergy,
    required this.onTap,
    this.size = 104.0,
    this.isAnimating = true,
  });

  @override
  Widget build(BuildContext context) {
    final double energyClamped = audioEnergy.clamp(0.0, 1.0);

    return Semantics(
      button: true,
      label: 'Stop listening',
      hint: 'Tap to finish speaking and send command',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: size + 16.0,
          height: size + 16.0,
          child: Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(
                begin: 1.0,
                end: 1.0 + (energyClamped * 0.10),
              ),
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOutQuad,
              builder: (context, scale, child) {
                return Transform.scale(
                  scale: scale,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      // Ambient reactive glow bloom behind the orb
                      Container(
                        width: size * 0.85,
                        height: size * 0.85,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF9C27B0).withValues(
                                alpha: (0.25 + (energyClamped * 0.35)).clamp(0.0, 0.8),
                              ),
                              blurRadius: 20.0 + (energyClamped * 12.0),
                              spreadRadius: 2.0 + (energyClamped * 6.0),
                            ),
                            BoxShadow(
                              color: const Color(0xFF00E5FF).withValues(
                                alpha: (0.15 + (energyClamped * 0.25)).clamp(0.0, 0.6),
                              ),
                              blurRadius: 14.0 + (energyClamped * 10.0),
                              spreadRadius: 1.0 + (energyClamped * 4.0),
                            ),
                          ],
                        ),
                      ),

                      // Animated Voice Orb asset
                      SizedBox(
                        width: size,
                        height: size,
                        child: Image.asset(
                          'assets/images/voice_orb.webp',
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                          errorBuilder: (context, error, stackTrace) {
                            // Fallback container for headless test environments
                            return Container(
                              width: size,
                              height: size,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: RadialGradient(
                                  colors: [
                                    Color(0xFFE040FB),
                                    Color(0xFF7C4DFF),
                                    Color(0xFF00E5FF),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
