import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'mascot/mascot_engine.dart';
import 'mascot/mascot_types.dart';

/// The 12 expressive pixel-art ENO bear poses (warm brown bear + yellow scarf).
enum BearPose {
  neutral('assets/bear/neutral.png'),
  happy('assets/bear/happy.png'),
  waving('assets/bear/waving.png'),
  listening('assets/bear/listening.png'),
  thinking('assets/bear/thinking.png'),
  relaxing('assets/bear/relaxing.png'),
  sleepy('assets/bear/sleepy.png'),
  reading('assets/bear/reading.png'),
  exercising('assets/bear/exercising.png'),
  encouraging('assets/bear/encouraging.png'),
  celebrating('assets/bear/celebrating.png'),
  sitting('assets/bear/sitting.png');

  const BearPose(this.asset);
  final String asset;
}

/// Canonical pixel-art ENO bear widget (backwards-compatible with existing tests).
class EnoBear extends StatefulWidget {
  const EnoBear({
    super.key,
    this.size = 160,
    this.interactive = false,
    this.pose,
    this.onPat,
  });

  final double size;
  final bool interactive;
  final BearPose? pose;
  final VoidCallback? onPat;

  @override
  State<EnoBear> createState() => _EnoBearState();
}

class _EnoBearState extends State<EnoBear> {
  static const frames = [
    'assets/bear/idle.png',
    'assets/bear/happy.png',
    'assets/bear/hearts.png',
  ];
  static const labels = ['ENO', 'ENO smiles', 'ENO sends hearts'];
  int frame = 0;
  Timer? reset;

  void _pat() {
    reset?.cancel();
    setState(() => frame = frame == 1 ? 2 : 1);
    widget.onPat?.call();
    reset = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => frame = 0);
    });
  }

  @override
  void dispose() {
    reset?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final assetPath = (widget.pose != null && frame == 0)
        ? widget.pose!.asset
        : frames[frame];
    final sprite = Image.asset(
      assetPath,
      width: widget.size,
      height: widget.size,
      filterQuality: FilterQuality.none,
      fit: BoxFit.contain,
      gaplessPlayback: true,
    );
    if (!widget.interactive) return sprite;
    return Semantics(
      button: true,
      value: labels[frame],
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _pat,
        child: sprite,
      ),
    );
  }
}

/// Expressive Living Mascot renderer backed by [MascotEngine].
///
/// Renders crisp nearest-neighbor pixel art with subtle breathing, natural
/// blinking, real TTS amplitude lip-sync mouth movement, device-tilt lean,
/// horizontal facing, and state badges (dizzy on stumble, Zzz on sleep).
class LivingEnoBear extends StatelessWidget {
  const LivingEnoBear({
    super.key,
    this.size = 96,
    this.engine,
    this.allowGestures = true,
    this.onLongPress,
  });

  final double size;
  final MascotEngine? engine;
  final bool allowGestures;
  final VoidCallback? onLongPress;

  static int _lastTapMs = 0;

  @override
  Widget build(BuildContext context) {
    final eng = engine ?? MascotEngine.instance;
    final reduceSystem = MediaQuery.disableAnimationsOf(context);

    return AnimatedBuilder(
      animation: eng,
      builder: (context, _) {
        final reduced = reduceSystem || eng.settings.reducedMotion;
        final intensity = reduced ? 0.0 : eng.settings.idleAnimationIntensity;
        final breathScaleY =
            1.0 + math.sin(eng.breathPhase) * 0.028 * intensity;
        final breathOffsetY = -math.sin(eng.breathPhase) * 1.4 * intensity;
        final lean = reduced
            ? 0.0
            : (eng.physics.leanRad + eng.headTiltRad).clamp(-0.36, 0.36);
        final spin = reduced ? 0.0 : eng.physics.spinRad;
        final squashX = reduced ? 1.0 : eng.physics.squashX;
        final squashY = reduced ? 1.0 : eng.physics.squashY;
        final flipX = (eng.physics.facingRight ? 1.0 : -1.0) * squashX;
        final mouth = eng.mouthOpenness;
        final isSleeping = eng.state == MascotState.sleeping;
        final isWaking = eng.state == MascotState.waking;
        final isCurious = eng.state == MascotState.curious;
        final isThinking = eng.state == MascotState.processing;
        final isHappy =
            eng.state == MascotState.celebrating ||
            eng.state == MascotState.stumbling ||
            eng.state == MascotState.surprised;
        final isPetted = eng.isBeingPetted;
        final badgeSize = (size * 0.22).clamp(9.0, 18.0);

        Widget visual = AnimatedContainer(
          duration: reduced ? Duration.zero : const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          width: size,
          height: size,
          child: Transform(
            alignment: Alignment.bottomCenter,
            transform: Matrix4.identity()
              ..translateByDouble(
                eng.gazeX * (size * 0.03),
                breathOffsetY + eng.gazeY * (size * 0.02),
                0.0,
                1.0,
              )
              ..rotateZ(lean + spin)
              ..scaleByDouble(flipX, breathScaleY * squashY, 1.0, 1.0),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                EnoBear(
                  size: size,
                  pose: isPetted ? BearPose.happy : eng.pose,
                  interactive: allowGestures,
                  onPat: allowGestures
                      ? () {
                          final now = DateTime.now().millisecondsSinceEpoch;
                          if (now - _lastTapMs <= 320) {
                            _lastTapMs = 0;
                            eng.handleDoubleTap();
                          } else {
                            _lastTapMs = now;
                            eng.handleTap();
                          }
                        }
                      : null,
                ),
                // Natural irregular pixel blink overlay
                if (eng.isBlinking && !isSleeping && !isPetted)
                  Positioned.fill(
                    child: CustomPaint(painter: _PixelBlinkPainter()),
                  ),
                // Synchronized pixel mouth overlay during active TTS playback
                if (mouth > 0.12)
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _PixelMouthPainter(openness: mouth),
                    ),
                  ),
                // Personality accents (matching ENO character guide)
                if (isPetted)
                  Positioned(
                    right: -2,
                    top: -4,
                    child: Text(
                      '♥',
                      style: TextStyle(
                        fontSize: badgeSize,
                        fontWeight: FontWeight.w800,
                        color: const Color(0xFFE88CA5),
                        height: 1.0,
                      ),
                    ),
                  )
                else if (isWaking)
                  Positioned(
                    right: -2,
                    top: -4,
                    child: Text(
                      '!',
                      style: TextStyle(
                        fontSize: badgeSize,
                        fontWeight: FontWeight.w900,
                        color: const Color(0xFFE5B84E),
                        height: 1.0,
                      ),
                    ),
                  )
                else if (isCurious)
                  Positioned(
                    right: -2,
                    top: -4,
                    child: Text(
                      '?',
                      style: TextStyle(
                        fontSize: badgeSize,
                        fontWeight: FontWeight.w900,
                        color: const Color(0xFFE5B84E),
                        height: 1.0,
                      ),
                    ),
                  )
                else if (isThinking)
                  Positioned(
                    right: -4,
                    top: -4,
                    child: Text(
                      '••',
                      style: TextStyle(
                        fontSize: (badgeSize * 0.85).clamp(8.0, 15.0),
                        fontWeight: FontWeight.w900,
                        color: const Color(0xFFE5B84E),
                        height: 1.0,
                      ),
                    ),
                  )
                else if (isSleeping)
                  Positioned(
                    right: -2,
                    top: -3,
                    child: Text(
                      'z',
                      style: TextStyle(
                        fontSize: badgeSize,
                        fontWeight: FontWeight.w800,
                        color: const Color(0xFFE5B84E),
                        height: 1.0,
                      ),
                    ),
                  )
                else if (isHappy)
                  Positioned(
                    right: -2,
                    top: -4,
                    child: Text(
                      '✦',
                      style: TextStyle(
                        fontSize: badgeSize,
                        fontWeight: FontWeight.w800,
                        color: const Color(0xFFE5B84E),
                        height: 1.0,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );

        if (!allowGestures) return visual;

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onLongPress: onLongPress,
          onPanUpdate: (details) {
            final nx = (details.localPosition.dx / size).clamp(0.0, 1.0);
            final ny = (details.localPosition.dy / size).clamp(0.0, 1.0);
            eng.trackTouch(nx, ny);
          },
          onHorizontalDragEnd: (details) {
            if ((details.primaryVelocity ?? 0).abs() > 80) {
              eng.handleStroke();
            }
          },
          child: visual,
        );
      },
    );
  }
}

class _PixelBlinkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final px = size.width / 32.0;
    final paint = Paint()..color = const Color(0xFF805334);
    // Covers the canonical 32x32 bear eye positions briefly for a natural blink.
    canvas.drawRect(Rect.fromLTWH(10 * px, 12 * px, 3 * px, 2 * px), paint);
    canvas.drawRect(Rect.fromLTWH(19 * px, 12 * px, 3 * px, 2 * px), paint);
  }

  @override
  bool shouldRepaint(covariant _PixelBlinkPainter oldDelegate) => false;
}

class _PixelMouthPainter extends CustomPainter {
  const _PixelMouthPainter({required this.openness});
  final double openness;

  @override
  void paint(Canvas canvas, Size size) {
    final px = size.width / 32.0;
    final dark = Paint()..color = const Color(0xFF2B1B12);
    final inner = Paint()..color = const Color(0xFFD46A6A);
    final h = openness > 0.7 ? 2.4 : 1.3;
    final w = openness > 0.7 ? 4.0 : 3.0;
    final left = (16.0 - w / 2.0) * px;
    final top = 17.5 * px;
    canvas.drawRect(Rect.fromLTWH(left, top, w * px, h * px), dark);
    if (openness > 0.65) {
      canvas.drawRect(
        Rect.fromLTWH((left + 0.7 * px), (top + 0.8 * px), (w - 1.4) * px, (h - 1.1) * px),
        inner,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PixelMouthPainter oldDelegate) =>
      (oldDelegate.openness - openness).abs() > 0.08;
}
