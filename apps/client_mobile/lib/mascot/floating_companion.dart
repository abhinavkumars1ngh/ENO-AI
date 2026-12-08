import 'package:flutter/material.dart';
import '../bear.dart';
import 'mascot_engine.dart';

const _kIvory = Color(0xFFFAF6ED);
const _kForest = Color(0xFF24483C);
const _kCocoa = Color(0xFF805334);

/// In-app floating companion for iOS and Android.
///
/// Docks cleanly to screen edges, expands into a compact action strip without
/// blocking underlying controls, and can be hidden or disabled anytime.
class InAppFloatingCompanion extends StatefulWidget {
  const InAppFloatingCompanion({
    super.key,
    required this.onTalk,
    required this.onPhoto,
    required this.onSpace,
    this.onPlanner,
    this.engine,
  });

  final VoidCallback onTalk;
  final VoidCallback onPhoto;
  final VoidCallback onSpace;
  final VoidCallback? onPlanner;
  final MascotEngine? engine;

  @override
  State<InAppFloatingCompanion> createState() => _InAppFloatingCompanionState();
}

class _InAppFloatingCompanionState extends State<InAppFloatingCompanion> {
  bool _expanded = false;
  double _xNorm = 0.88;
  double _yNorm = 0.72;

  @override
  Widget build(BuildContext context) {
    final eng = widget.engine ?? MascotEngine.instance;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xF01C2A25) : const Color(0xF5FAF6ED);
    final ink = isDark ? _kIvory : _kForest;

    return AnimatedBuilder(
      animation: eng,
      builder: (context, _) {
        if (!eng.settings.enabled || !eng.settings.floatingCompanionEnabled) {
          return const SizedBox.shrink();
        }
        return LayoutBuilder(
          builder: (context, constraints) {
            final w = constraints.maxWidth;
            final h = constraints.maxHeight;
            final left = (_xNorm * w - 34).clamp(12.0, (w - 80.0).clamp(12.0, w));
            final top = (_yNorm * h - 34).clamp(64.0, (h - 110.0).clamp(64.0, h));

            return Stack(
              children: [
                Positioned(
                  left: _expanded ? 16 : left,
                  right: _expanded ? 16 : null,
                  top: top,
                  child: GestureDetector(
                    onPanUpdate: (d) {
                      setState(() {
                        _xNorm = ((left + 34 + d.delta.dx) / w).clamp(0.08, 0.92);
                        _yNorm = ((top + 34 + d.delta.dy) / h).clamp(0.12, 0.86);
                      });
                    },
                    onPanEnd: (_) {
                      // Snap/dock gently to the nearest side edge.
                      setState(() {
                        _xNorm = _xNorm < 0.5 ? 0.10 : 0.90;
                      });
                    },
                    child: Material(
                      color: bg,
                      elevation: 6,
                      borderRadius: BorderRadius.circular(28),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(28),
                          border: Border.all(
                            color: _kCocoa.withValues(alpha: 0.3),
                          ),
                        ),
                        child: _expanded
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  GestureDetector(
                                    onTap: () =>
                                        setState(() => _expanded = false),
                                    child: LivingEnoBear(
                                      size: 46,
                                      engine: eng,
                                      allowGestures: false,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        ActionChip(
                                          avatar: Icon(
                                            Icons.mic_none_rounded,
                                            size: 16,
                                            color: ink,
                                          ),
                                          label: const Text('Talk'),
                                          onPressed: () {
                                            setState(() => _expanded = false);
                                            widget.onTalk();
                                          },
                                        ),
                                        ActionChip(
                                          avatar: Icon(
                                            Icons.photo_camera_outlined,
                                            size: 16,
                                            color: ink,
                                          ),
                                          label: const Text('Photo'),
                                          onPressed: () {
                                            setState(() => _expanded = false);
                                            widget.onPhoto();
                                          },
                                        ),
                                        ActionChip(
                                          avatar: Icon(
                                            Icons.home_outlined,
                                            size: 16,
                                            color: ink,
                                          ),
                                          label: const Text('Space'),
                                          onPressed: () {
                                            setState(() => _expanded = false);
                                            widget.onSpace();
                                          },
                                        ),
                                        if (widget.onPlanner != null)
                                          ActionChip(
                                            avatar: Icon(
                                              Icons.event_outlined,
                                              size: 16,
                                              color: ink,
                                            ),
                                            label: const Text('Planner'),
                                            onPressed: () {
                                              setState(() => _expanded = false);
                                              widget.onPlanner!();
                                            },
                                          ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Collapse companion',
                                    icon: const Icon(Icons.close, size: 18),
                                    onPressed: () =>
                                        setState(() => _expanded = false),
                                  ),
                                ],
                              )
                            : GestureDetector(
                                onTap: () => setState(() => _expanded = true),
                                child: LivingEnoBear(
                                  size: 50,
                                  engine: eng,
                                  allowGestures: false,
                                ),
                              ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}
