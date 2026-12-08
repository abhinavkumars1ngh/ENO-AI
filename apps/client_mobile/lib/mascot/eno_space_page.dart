import 'package:flutter/material.dart';
import '../bear.dart';
import 'mascot_engine.dart';
import 'mascot_settings_page.dart';

const _kIvory = Color(0xFFFAF6ED);
const _kSage = Color(0xFFDDE8D5);
const _kForest = Color(0xFF24483C);
const _kCocoa = Color(0xFF805334);
const _kGold = Color(0xFFE5B84E);

/// Dedicated optional interactive living space ("ENO's Space").
///
/// Warm cream/sage/cocoa/gold room where ENO inhabits a lightweight 2D physics
/// environment with a window, plant, lamp, desk, and cushion. Responds to real
/// device tilt, shake, tap, double-tap, stroke, and drag-and-drop.
class EnoSpacePage extends StatelessWidget {
  const EnoSpacePage({
    super.key,
    this.engine,
    this.onStartVoice,
    this.onOpenCamera,
    this.onOpenPlanner,
  });

  final MascotEngine? engine;
  final VoidCallback? onStartVoice;
  final VoidCallback? onOpenCamera;
  final VoidCallback? onOpenPlanner;

  @override
  Widget build(BuildContext context) {
    final eng = engine ?? MascotEngine.instance;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF141D1A) : _kIvory;
    final wall = isDark ? const Color(0xFF1D2B26) : const Color(0xFFF3ECE0);
    final floor = isDark ? const Color(0xFF253730) : _kSage;
    final ink = isDark ? _kIvory : _kForest;
    final hour = DateTime.now().hour;
    final skyColor = hour >= 6 && hour < 17
        ? const Color(0xFFC8E3F0)
        : hour >= 17 && hour < 20
        ? const Color(0xFFEFC79E)
        : const Color(0xFF22304A);

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        title: const Text("ENO's Space"),
        actions: [
          IconButton(
            tooltip: 'Reset bear position',
            icon: const Icon(Icons.my_location_outlined),
            onPressed: () => eng.resetPosition(),
          ),
          IconButton(
            tooltip: 'Living Companion settings',
            icon: const Icon(Icons.tune),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => MascotSettingsPage(engine: eng),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(28),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final w = constraints.maxWidth;
                      final h = constraints.maxHeight;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (d) {
                          eng.handleTap(
                            normalizedX: (d.localPosition.dx / w).clamp(0, 1),
                            normalizedY: (d.localPosition.dy / h).clamp(0, 1),
                          );
                        },
                        child: AnimatedBuilder(
                          animation: eng,
                          builder: (context, _) {
                            final bearSize = (w * 0.28).clamp(88.0, 128.0);
                            final left =
                                (eng.physics.x * w - bearSize / 2).clamp(
                                  8.0,
                                  w - bearSize - 8.0,
                                );
                            final top =
                                (eng.physics.y * h - bearSize / 2).clamp(
                                  16.0,
                                  h - bearSize - 8.0,
                                );

                            return Stack(
                              children: [
                                // Warm room wall + sage floor
                                Positioned.fill(
                                  child: Column(
                                    children: [
                                      Expanded(
                                        flex: 7,
                                        child: Container(color: wall),
                                      ),
                                      Expanded(
                                        flex: 3,
                                        child: Container(
                                          decoration: BoxDecoration(
                                            color: floor,
                                            border: Border(
                                              top: BorderSide(
                                                color: _kCocoa.withValues(
                                                  alpha: 0.22,
                                                ),
                                                width: 2,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),

                                // Window with time-of-day sky
                                Positioned(
                                  left: 24,
                                  top: 24,
                                  child: Container(
                                    width: 112,
                                    height: 86,
                                    decoration: BoxDecoration(
                                      color: skyColor,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: _kCocoa,
                                        width: 4,
                                      ),
                                    ),
                                    child: Stack(
                                      children: [
                                        Align(
                                          alignment: Alignment.center,
                                          child: Container(
                                            width: double.infinity,
                                            height: 3,
                                            color: _kCocoa,
                                          ),
                                        ),
                                        Align(
                                          alignment: Alignment.center,
                                          child: Container(
                                            width: 3,
                                            height: double.infinity,
                                            color: _kCocoa,
                                          ),
                                        ),
                                        Positioned(
                                          right: 12,
                                          top: 10,
                                          child: Container(
                                            width: 16,
                                            height: 16,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: hour >= 6 && hour < 20
                                                  ? _kGold
                                                  : const Color(0xFFF3E9C6),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),

                                // Warm lamp on the right
                                Positioned(
                                  right: 26,
                                  top: 28,
                                  child: Column(
                                    children: [
                                      Container(
                                        width: 44,
                                        height: 28,
                                        decoration: BoxDecoration(
                                          color: _kGold.withValues(alpha: 0.9),
                                          borderRadius:
                                              const BorderRadius.vertical(
                                                top: Radius.circular(18),
                                                bottom: Radius.circular(6),
                                              ),
                                        ),
                                      ),
                                      Container(
                                        width: 6,
                                        height: 44,
                                        color: _kCocoa,
                                      ),
                                      Container(
                                        width: 28,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          color: _kCocoa,
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),

                                // Cozy cushion (left floor)
                                Positioned(
                                  left: 22,
                                  bottom: 22,
                                  child: Container(
                                    width: 92,
                                    height: 28,
                                    decoration: BoxDecoration(
                                      color: _kGold.withValues(alpha: 0.48),
                                      borderRadius: BorderRadius.circular(18),
                                      border: Border.all(
                                        color: _kCocoa.withValues(alpha: 0.4),
                                      ),
                                    ),
                                  ),
                                ),

                                // Potted sage plant (right floor)
                                Positioned(
                                  right: 24,
                                  bottom: 20,
                                  child: Column(
                                    children: [
                                      Icon(
                                        Icons.spa_rounded,
                                        size: 32,
                                        color: _kForest.withValues(alpha: 0.85),
                                      ),
                                      Container(
                                        width: 34,
                                        height: 22,
                                        decoration: BoxDecoration(
                                          color: _kCocoa,
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),

                                // Speech bubble above bear
                                if (eng.bubbleText != null)
                                  Positioned(
                                    left: 20,
                                    right: 20,
                                    top: (top - 52).clamp(14.0, h - 90.0),
                                    child: Center(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 8,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isDark
                                              ? const Color(0xFF23352F)
                                              : Colors.white,
                                          borderRadius: BorderRadius.circular(
                                            16,
                                          ),
                                          border: Border.all(
                                            color: _kCocoa.withValues(
                                              alpha: 0.25,
                                            ),
                                          ),
                                        ),
                                        child: Text(
                                          eng.bubbleText!,
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            color: ink,
                                            fontWeight: FontWeight.w600,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),

                                // Draggable, sensor-reactive Living ENO Bear
                                Positioned(
                                  left: left,
                                  top: top,
                                  child: GestureDetector(
                                    onPanStart: (d) => eng.startDrag(
                                      (left + bearSize / 2) / w,
                                      (top + bearSize / 2) / h,
                                    ),
                                    onPanUpdate: (d) => eng.updateDrag(
                                      ((left + bearSize / 2 + d.delta.dx) / w)
                                          .clamp(0.0, 1.0),
                                      ((top + bearSize / 2 + d.delta.dy) / h)
                                          .clamp(0.0, 1.0),
                                    ),
                                    onPanEnd: (d) => eng.endDrag(
                                      releaseVx:
                                          (d.velocity.pixelsPerSecond.dx / w)
                                              .clamp(-1.0, 1.0),
                                      releaseVy:
                                          (d.velocity.pixelsPerSecond.dy / h)
                                              .clamp(-1.0, 1.0),
                                    ),
                                    child: LivingEnoBear(
                                      size: bearSize,
                                      engine: eng,
                                    ),
                                  ),
                                ),

                                // Subtle status pill (top-right)
                                Positioned(
                                  left: 16,
                                  bottom: 8,
                                  child: Text(
                                    'State: ${eng.state.name} · ${eng.settings.sensorsActive ? 'Motion on' : 'Motion off'}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: ink.withValues(alpha: 0.65),
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),

            // Calm action bar
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: _kForest,
                        foregroundColor: _kIvory,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      onPressed: () {
                        Navigator.of(context).pop();
                        onStartVoice?.call();
                      },
                      icon: const Icon(Icons.mic_none_rounded),
                      label: const Text('Talk to ENO'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  IconButton.filledTonal(
                    tooltip: 'Show camera',
                    onPressed: () {
                      Navigator.of(context).pop();
                      onOpenCamera?.call();
                    },
                    icon: const Icon(Icons.photo_camera_outlined),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Your Day · Planner',
                    onPressed: () {
                      Navigator.of(context).pop();
                      onOpenPlanner?.call();
                    },
                    icon: const Icon(Icons.event_outlined),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
