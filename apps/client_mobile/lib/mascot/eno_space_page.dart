import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../bear.dart';
import 'mascot_engine.dart';
import 'mascot_pet_life.dart';
import 'mascot_settings_page.dart';
import 'mascot_types.dart';

const _kIvory = Color(0xFFFAF6ED);
const _kForest = Color(0xFF24483C);
const _kCocoa = Color(0xFF805334);
const _kGold = Color(0xFFE5B84E);
const _kBlush = Color(0xFFE88CA5);

/// Dedicated interactive living companion home ("ENO's Space").
///
/// A warm, illustrated cozy bedroom/cabin where ENO lives with free will:
/// - Grab, lift, drag & fling ENO or any interactive object (food, ball,
///   cushion, plush star pillow) via tap-and-hold or drag.
/// - Flick the phone upward using the gyroscope to toss ENO sky-high.
/// - Feed snacks, pat for hearts, toggle the warm table lamp, tuck in for naps,
///   and listen to ENO's spontaneous heartfelt thoughts.
class EnoSpacePage extends StatefulWidget {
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
  State<EnoSpacePage> createState() => _EnoSpacePageState();
}

class _EnoSpacePageState extends State<EnoSpacePage> {
  bool _showSnackTray = false;
  final GlobalKey _roomKey = GlobalKey();

  MascotEngine get _eng => widget.engine ?? MascotEngine.instance;

  @override
  void initState() {
    super.initState();
    _eng.setSpaceActive(true);
  }

  @override
  void dispose() {
    _eng.setSpaceActive(false);
    super.dispose();
  }

  /// Converts a global pointer position into normalized [0..1] room coordinates.
  Offset _globalToRoomNormalized(Offset globalPos, double w, double h) {
    final box = _roomKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return const Offset(0.5, 0.5);
    final local = box.globalToLocal(globalPos);
    return Offset(
      (local.dx / w).clamp(0.0, 1.0),
      (local.dy / h).clamp(0.0, 1.0),
    );
  }

  @override
  Widget build(BuildContext context) {
    final eng = _eng;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF141D1A) : _kIvory;
    final ink = isDark ? _kIvory : _kForest;
    final cardSurface = isDark ? const Color(0xFF1E2D28) : Colors.white;
    final hour = DateTime.now().hour;

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        title: AnimatedBuilder(
          animation: eng,
          builder: (_, _) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text("ENO's Home"),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: _kGold.withValues(alpha: isDark ? 0.22 : 0.25),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  eng.petLife.moodLabel,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: isDark ? _kGold : _kCocoa,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          AnimatedBuilder(
            animation: eng,
            builder: (_, _) => IconButton(
              tooltip: eng.petLife.spaceVoiceEnabled
                  ? 'Mute ENO spontaneous voice'
                  : 'Enable ENO spontaneous voice',
              icon: Icon(
                eng.petLife.spaceVoiceEnabled
                    ? Icons.volume_up_rounded
                    : Icons.volume_off_rounded,
                size: 21,
              ),
              onPressed: () => eng.toggleSpaceVoice(),
            ),
          ),
          IconButton(
            tooltip: 'Reset bear position',
            icon: const Icon(Icons.my_location_outlined, size: 21),
            onPressed: () => eng.resetPosition(),
          ),
          IconButton(
            tooltip: 'Living Companion settings',
            icon: const Icon(Icons.tune, size: 21),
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
            // Compact Living Vitals Strip (Fullness · Mood · Energy)
            AnimatedBuilder(
              animation: eng,
              builder: (_, _) {
                final life = eng.petLife;
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: cardSurface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: _kCocoa.withValues(alpha: isDark ? 0.28 : 0.14),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: _vitalMeter(
                            label: 'Fullness',
                            value: life.fullness,
                            icon: Icons.bakery_dining_rounded,
                            color: life.isHungry
                                ? const Color(0xFFE07A5F)
                                : _kGold,
                            ink: ink,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _vitalMeter(
                            label: 'Mood',
                            value: life.happiness,
                            icon: Icons.favorite_rounded,
                            color: _kBlush,
                            ink: ink,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _vitalMeter(
                            label: 'Energy',
                            value: life.energy,
                            icon: Icons.bolt_rounded,
                            color: const Color(0xFF5FA582),
                            ink: ink,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),

            // Rich Illustrated Cozy Home Canvas
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(28),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final w = constraints.maxWidth;
                      final h = constraints.maxHeight;
                      return GestureDetector(
                        key: _roomKey,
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
                            final bearSize = (w * 0.29).clamp(88.0, 128.0);
                            final bearLifted = eng.physics.isDragging;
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

                            // Altitude-reactive floor shadow under ENO
                            final altitude =
                                (eng.physics.maxY - eng.physics.y).clamp(
                                  0.0,
                                  0.8,
                                );
                            final shadowScale = (1.0 - altitude * 0.85).clamp(
                              0.25,
                              1.0,
                            );
                            final shadowOpacity = (0.28 - altitude * 0.22)
                                .clamp(0.06, 0.28);
                            final floorY =
                                (eng.physics.maxY * h + bearSize * 0.36).clamp(
                                  0.0,
                                  h - 12.0,
                                );

                            final food = eng.petLife.activeFood;
                            final ball = eng.petLife.activeBall;
                            final cushion = eng.petLife.cushion;
                            final pillow = eng.petLife.starPillow;
                            final lampOn = eng.petLife.lampOn;

                            return Stack(
                              children: [
                                // Illustrated Cozy Cabin / Bedroom Background
                                Positioned.fill(
                                  child: CustomPaint(
                                    painter: _CozyHomeBackgroundPainter(
                                      isDark: isDark,
                                      hour: hour,
                                      lampOn: lampOn,
                                      breathPhase: eng.breathPhase,
                                    ),
                                  ),
                                ),

                                // Interactive Table Lamp Switch (top-right nightstand)
                                Positioned(
                                  right: w * 0.05,
                                  top: h * 0.44,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => eng.toggleLamp(),
                                    child: SizedBox(
                                      width: 62,
                                      height: 82,
                                      child: Tooltip(
                                        message: lampOn
                                            ? 'Turn off cozy lamp'
                                            : 'Turn on cozy lamp',
                                        child: const SizedBox.expand(),
                                      ),
                                    ),
                                  ),
                                ),

                                // Grabbable & Liftable Cozy Cushion (tap to nap, hold/drag to move!)
                                Positioned(
                                  left: (cushion.x * w - 46).clamp(6.0, w - 98),
                                  top: (cushion.y * h - 18).clamp(16.0, h - 42),
                                  child: _grabbableProp(
                                    id: 'cushion',
                                    w: w,
                                    h: h,
                                    isDragging: cushion.isDragging,
                                    onTap: () => eng.toggleNap(),
                                    child: Transform.rotate(
                                      angle: cushion.tiltRad,
                                      child: Transform.scale(
                                        scale: cushion.isDragging ? 1.12 : 1.0,
                                        child: Container(
                                          width: 92,
                                          height: 32,
                                          decoration: BoxDecoration(
                                            gradient: const LinearGradient(
                                              begin: Alignment.topCenter,
                                              end: Alignment.bottomCenter,
                                              colors: [
                                                Color(0xFFF3CF7A),
                                                Color(0xFFDAA449),
                                              ],
                                            ),
                                            borderRadius: BorderRadius.circular(20),
                                            border: Border.all(
                                              color: _kCocoa.withValues(alpha: 0.55),
                                              width: 1.5,
                                            ),
                                            boxShadow: [
                                              BoxShadow(
                                                color: Colors.black.withValues(
                                                  alpha: cushion.isDragging ? 0.28 : 0.14,
                                                ),
                                                blurRadius: cushion.isDragging ? 14 : 6,
                                                offset: Offset(0, cushion.isDragging ? 8 : 3),
                                              ),
                                            ],
                                          ),
                                          child: Center(
                                            child: Container(
                                              width: 56,
                                              height: 4,
                                              decoration: BoxDecoration(
                                                color: _kCocoa.withValues(alpha: 0.22),
                                                borderRadius: BorderRadius.circular(4),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),

                                // Grabbable & Liftable Plush Star Pillow Toy
                                Positioned(
                                  left: (pillow.x * w - 24).clamp(6.0, w - 54),
                                  top: (pillow.y * h - 24).clamp(16.0, h - 54),
                                  child: _grabbableProp(
                                    id: 'star_pillow',
                                    w: w,
                                    h: h,
                                    isDragging: pillow.isDragging,
                                    onTap: () {
                                      eng.petLife.starPillow.vy = -0.85;
                                      eng.petLife.emitBurst(
                                        kind: SpaceParticleKind.sparkle,
                                        x: pillow.x,
                                        y: pillow.y,
                                        count: 4,
                                        color: _kGold,
                                      );
                                    },
                                    child: Transform.rotate(
                                      angle: pillow.tiltRad,
                                      child: Transform.scale(
                                        scale: pillow.isDragging ? 1.18 : 1.0,
                                        child: Container(
                                          width: 46,
                                          height: 46,
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: const Color(0xFFFFE59D),
                                            border: Border.all(
                                              color: _kCocoa.withValues(alpha: 0.45),
                                              width: 1.5,
                                            ),
                                            boxShadow: [
                                              BoxShadow(
                                                color: Colors.black.withValues(
                                                  alpha: pillow.isDragging ? 0.28 : 0.14,
                                                ),
                                                blurRadius: pillow.isDragging ? 12 : 5,
                                                offset: Offset(0, pillow.isDragging ? 7 : 2),
                                              ),
                                            ],
                                          ),
                                          child: const Icon(
                                            Icons.auto_awesome_rounded,
                                            size: 22,
                                            color: _kCocoa,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),

                                // Dynamic shadow beneath ENO (shrinks on toss/lift!)
                                Positioned(
                                  left: left + bearSize * (1 - shadowScale) / 2,
                                  top: floorY,
                                  child: Container(
                                    width: bearSize * shadowScale * 0.78,
                                    height: 11 * shadowScale,
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(
                                        alpha: shadowOpacity,
                                      ),
                                      borderRadius: BorderRadius.circular(99),
                                    ),
                                  ),
                                ),

                                // Grabbable & Liftable Food Snack (dangle it above ENO!)
                                if (food != null)
                                  Positioned(
                                    left: (food.x * w - 24).clamp(6.0, w - 54),
                                    top: (food.y * h - 24).clamp(16.0, h - 54),
                                    child: _grabbableProp(
                                      id: 'food',
                                      w: w,
                                      h: h,
                                      isDragging: food.isDragging,
                                      child: Transform.scale(
                                        scale: (0.65 + (food.bitesRemaining / 3.0) * 0.35) *
                                            (food.isDragging ? 1.18 : 1.0),
                                        child: Container(
                                          width: 46,
                                          height: 46,
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            color: food.food.accent.withValues(
                                              alpha: food.isDragging ? 0.38 : 0.24,
                                            ),
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color: food.food.accent.withValues(
                                                alpha: 0.75,
                                              ),
                                              width: 1.5,
                                            ),
                                            boxShadow: [
                                              BoxShadow(
                                                color: Colors.black.withValues(
                                                  alpha: food.isDragging ? 0.28 : 0.12,
                                                ),
                                                blurRadius: food.isDragging ? 12 : 4,
                                                offset: Offset(0, food.isDragging ? 7 : 2),
                                              ),
                                            ],
                                          ),
                                          child: Text(
                                            food.food.emoji,
                                            style: const TextStyle(fontSize: 23),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),

                                // Grabbable & Flingable Bouncy Play Ball
                                if (ball != null)
                                  Positioned(
                                    left: (ball.x * w - 20).clamp(6.0, w - 46),
                                    top: (ball.y * h - 20).clamp(16.0, h - 46),
                                    child: _grabbableProp(
                                      id: 'ball',
                                      w: w,
                                      h: h,
                                      isDragging: ball.isDragging,
                                      onTap: () => eng.playWithBall(
                                        fromX: ball.x,
                                        fromY: ball.y,
                                      ),
                                      child: Transform.rotate(
                                        angle: ball.spinRad,
                                        child: Transform.scale(
                                          scale: ball.isDragging ? 1.18 : 1.0,
                                          child: Container(
                                            width: 40,
                                            height: 40,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              gradient: const RadialGradient(
                                                center: Alignment(-0.35, -0.35),
                                                colors: [
                                                  Color(0xFFFFE08A),
                                                  _kGold,
                                                  Color(0xFFD17A47),
                                                ],
                                              ),
                                              border: Border.all(
                                                color: _kCocoa.withValues(
                                                  alpha: 0.55,
                                                ),
                                                width: 1.5,
                                              ),
                                              boxShadow: [
                                                BoxShadow(
                                                  color: Colors.black.withValues(
                                                    alpha: ball.isDragging ? 0.30 : 0.18,
                                                  ),
                                                  blurRadius: ball.isDragging ? 12 : 6,
                                                  offset: Offset(0, ball.isDragging ? 7 : 3),
                                                ),
                                              ],
                                            ),
                                            child: const Center(
                                              child: Icon(
                                                Icons.star_rounded,
                                                size: 17,
                                                color: Colors.white70,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),

                                // Grabbable, Liftable, Pattable, Flingable Living ENO Bear!
                                // allowGestures: false prevents inner GestureDetector from
                                // stealing pan/long-press-drag gestures.
                                Positioned(
                                  left: left,
                                  top: top,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => eng.patBear(
                                      normalizedX: eng.physics.x,
                                      normalizedY: eng.physics.y,
                                    ),
                                    onLongPressStart: (d) {
                                      final n = _globalToRoomNormalized(
                                        d.globalPosition,
                                        w,
                                        h,
                                      );
                                      eng.startDrag(n.dx, n.dy);
                                    },
                                    onLongPressMoveUpdate: (d) {
                                      final n = _globalToRoomNormalized(
                                        d.globalPosition,
                                        w,
                                        h,
                                      );
                                      eng.updateDrag(n.dx, n.dy);
                                    },
                                    onLongPressEnd: (d) {
                                      eng.endDrag(
                                        releaseVx: (d.velocity.pixelsPerSecond.dx / w)
                                            .clamp(-1.5, 1.5),
                                        releaseVy: (d.velocity.pixelsPerSecond.dy / h)
                                            .clamp(-1.7, 1.5),
                                      );
                                    },
                                    onPanStart: (d) {
                                      final n = _globalToRoomNormalized(
                                        d.globalPosition,
                                        w,
                                        h,
                                      );
                                      eng.startDrag(n.dx, n.dy);
                                    },
                                    onPanUpdate: (d) {
                                      final n = _globalToRoomNormalized(
                                        d.globalPosition,
                                        w,
                                        h,
                                      );
                                      eng.updateDrag(n.dx, n.dy);
                                    },
                                    onPanEnd: (d) {
                                      eng.endDrag(
                                        releaseVx: (d.velocity.pixelsPerSecond.dx / w)
                                            .clamp(-1.5, 1.5),
                                        releaseVy: (d.velocity.pixelsPerSecond.dy / h)
                                            .clamp(-1.7, 1.5),
                                      );
                                    },
                                    child: AnimatedScale(
                                      scale: bearLifted ? 1.12 : 1.0,
                                      duration: const Duration(milliseconds: 140),
                                      curve: Curves.easeOutBack,
                                      child: LivingEnoBear(
                                        size: bearSize,
                                        engine: eng,
                                        allowGestures: false,
                                      ),
                                    ),
                                  ),
                                ),

                                // Responsive Particle Layer (hearts, stars, crumbs, dust, Zzz)
                                Positioned.fill(
                                  child: IgnorePointer(
                                    child: CustomPaint(
                                      painter: _SpaceParticlePainter(
                                        particles: eng.petLife.particles,
                                      ),
                                    ),
                                  ),
                                ),

                                // Speech bubble above bear
                                if (eng.bubbleText != null)
                                  Positioned(
                                    left: 18,
                                    right: 18,
                                    top: (top - 58).clamp(12.0, h - 96.0),
                                    child: Center(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 9,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isDark
                                              ? const Color(0xFF23352F)
                                              : Colors.white,
                                          borderRadius: BorderRadius.circular(18),
                                          border: Border.all(
                                            color: _kCocoa.withValues(
                                              alpha: 0.25,
                                            ),
                                          ),
                                          boxShadow: [
                                            BoxShadow(
                                              color: Colors.black.withValues(
                                                alpha: 0.08,
                                              ),
                                              blurRadius: 10,
                                              offset: const Offset(0, 3),
                                            ),
                                          ],
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (eng.assistantSpeaking) ...[
                                              const Icon(
                                                Icons.graphic_eq_rounded,
                                                size: 15,
                                                color: _kGold,
                                              ),
                                              const SizedBox(width: 6),
                                            ],
                                            Flexible(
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
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),

                                // Subtle bottom-left status & grab/gyro hint
                                Positioned(
                                  left: 14,
                                  bottom: 6,
                                  child: Text(
                                    '${eng.state.name} · Hold & lift ENO or items · Flick phone to toss',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: (isDark ? _kIvory : const Color(0xFF3A2618))
                                          .withValues(alpha: 0.72),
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

            // Expandable Snack Tray when Feed is toggled
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              child: _showSnackTray
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Material(
                        color: cardSurface,
                        borderRadius: BorderRadius.circular(18),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: _kGold.withValues(alpha: 0.45),
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              for (final food in BearFood.values)
                                InkWell(
                                  borderRadius: BorderRadius.circular(12),
                                  onTap: () {
                                    eng.feedBear(food);
                                    setState(() => _showSnackTray = false);
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          food.emoji,
                                          style: const TextStyle(fontSize: 22),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          food.label,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                            color: ink,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),

            // Companion Care & Play Dock (Feed · Pat · Ball · Toss · Nap · Heart)
            AnimatedBuilder(
              animation: eng,
              builder: (_, _) {
                final isSleeping = eng.state == MascotState.sleeping;
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _spaceChip(
                          icon: Icons.bakery_dining_rounded,
                          label: 'Feed',
                          color: _kGold,
                          active: _showSnackTray,
                          isDark: isDark,
                          onTap: () =>
                              setState(() => _showSnackTray = !_showSnackTray),
                        ),
                        const SizedBox(width: 8),
                        _spaceChip(
                          icon: Icons.favorite_rounded,
                          label: 'Pat',
                          color: _kBlush,
                          isDark: isDark,
                          onTap: () => eng.patBear(),
                        ),
                        const SizedBox(width: 8),
                        _spaceChip(
                          icon: Icons.sports_baseball_rounded,
                          label: eng.petLife.activeBall == null ? 'Ball' : 'Bounce',
                          color: const Color(0xFFE07A5F),
                          isDark: isDark,
                          onTap: () => eng.playWithBall(),
                        ),
                        const SizedBox(width: 8),
                        _spaceChip(
                          icon: Icons.north_rounded,
                          label: 'Toss!',
                          color: const Color(0xFF5FA582),
                          isDark: isDark,
                          onTap: () => eng.tossBear(strength: 0.92),
                        ),
                        const SizedBox(width: 8),
                        _spaceChip(
                          icon: isSleeping
                              ? Icons.wb_sunny_rounded
                              : Icons.bedtime_rounded,
                          label: isSleeping ? 'Wake' : 'Nap',
                          color: const Color(0xFF7B8FD1),
                          isDark: isDark,
                          onTap: () => eng.toggleNap(),
                        ),
                        const SizedBox(width: 8),
                        _spaceChip(
                          icon: Icons.chat_bubble_outline_rounded,
                          label: 'Heart',
                          color: _kCocoa,
                          isDark: isDark,
                          onTap: () => eng.speakHeartNow(),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),

            // Calm assistant action bar
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: _kForest,
                        foregroundColor: _kIvory,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      onPressed: () {
                        Navigator.of(context).pop();
                        widget.onStartVoice?.call();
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
                      widget.onOpenCamera?.call();
                    },
                    icon: const Icon(Icons.photo_camera_outlined),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Your Day · Planner',
                    onPressed: () {
                      Navigator.of(context).pop();
                      widget.onOpenPlanner?.call();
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

  /// Wraps any room object so BOTH tap-and-hold drag AND immediate pan drag
  /// cleanly lift, move, and fling the object around ENO's home.
  Widget _grabbableProp({
    required String id,
    required double w,
    required double h,
    required bool isDragging,
    required Widget child,
    VoidCallback? onTap,
  }) {
    final eng = _eng;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onLongPressStart: (d) {
        final n = _globalToRoomNormalized(d.globalPosition, w, h);
        eng.startGrabObject(id, n.dx, n.dy);
      },
      onLongPressMoveUpdate: (d) {
        final n = _globalToRoomNormalized(d.globalPosition, w, h);
        eng.updateGrabObject(id, n.dx, n.dy);
      },
      onLongPressEnd: (d) {
        eng.endGrabObject(
          id,
          releaseVx: (d.velocity.pixelsPerSecond.dx / w).clamp(-1.6, 1.6),
          releaseVy: (d.velocity.pixelsPerSecond.dy / h).clamp(-1.8, 1.6),
        );
      },
      onPanStart: (d) {
        final n = _globalToRoomNormalized(d.globalPosition, w, h);
        eng.startGrabObject(id, n.dx, n.dy);
      },
      onPanUpdate: (d) {
        final n = _globalToRoomNormalized(d.globalPosition, w, h);
        eng.updateGrabObject(id, n.dx, n.dy);
      },
      onPanEnd: (d) {
        eng.endGrabObject(
          id,
          releaseVx: (d.velocity.pixelsPerSecond.dx / w).clamp(-1.6, 1.6),
          releaseVy: (d.velocity.pixelsPerSecond.dy / h).clamp(-1.8, 1.6),
        );
      },
      child: child,
    );
  }

  Widget _vitalMeter({
    required String label,
    required double value,
    required IconData icon,
    required Color color,
    required Color ink,
  }) {
    final pct = (value.clamp(0.0, 1.0) * 100).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: ink.withValues(alpha: 0.8),
                ),
              ),
            ),
            Text(
              '$pct%',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: ink.withValues(alpha: 0.7),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: LinearProgressIndicator(
            value: value.clamp(0.0, 1.0),
            minHeight: 5,
            backgroundColor: color.withValues(alpha: 0.18),
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
      ],
    );
  }

  Widget _spaceChip({
    required IconData icon,
    required String label,
    required Color color,
    required bool isDark,
    required VoidCallback onTap,
    bool active = false,
  }) {
    final bg = active
        ? color.withValues(alpha: isDark ? 0.34 : 0.28)
        : (isDark ? const Color(0xFF1F302A) : Colors.white);
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: active
                  ? color
                  : color.withValues(alpha: isDark ? 0.35 : 0.28),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: isDark ? _kIvory : _kForest,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Paints ENO's warm illustrated cabin/bedroom home:
/// - Soft gradient wallpaper + wooden beadboard wainscoting + baseboard
/// - Arched mullioned window with curtains, drifting clouds/moon/stars & light rays
/// - Floating wooden bookshelf with colorful miniature books & trailing plant
/// - Framed wall landscape art
/// - Warm nightstand + table lamp with ambient radial glow
/// - Hardwood plank floor + cozy braided center rug
class _CozyHomeBackgroundPainter extends CustomPainter {
  const _CozyHomeBackgroundPainter({
    required this.isDark,
    required this.hour,
    required this.lampOn,
    required this.breathPhase,
  });

  final bool isDark;
  final int hour;
  final bool lampOn;
  final double breathPhase;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final floorY = h * 0.72;
    final wainscotY = h * 0.54;
    final isNight = hour < 6 || hour >= 20;
    final isSunset = hour >= 17 && hour < 20;

    // 1. Upper Wall Gradient
    final wallRect = Rect.fromLTWH(0, 0, w, floorY);
    canvas.drawRect(
      wallRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isDark
              ? const [Color(0xFF1A2823), Color(0xFF22332C)]
              : const [Color(0xFFF9F1E2), Color(0xFFF0E3CC)],
        ).createShader(wallRect),
    );

    // 2. Wooden Beadboard Wainscoting (lower wall)
    final wainscotRect = Rect.fromLTWH(0, wainscotY, w, floorY - wainscotY);
    canvas.drawRect(
      wainscotRect,
      Paint()
        ..color = isDark ? const Color(0xFF1F2D27) : const Color(0xFFE7D7BF),
    );
    final plankLine = Paint()
      ..color = (isDark ? Colors.black : _kCocoa).withValues(alpha: 0.10)
      ..strokeWidth = 1.0;
    for (double x = 18; x < w; x += 22) {
      canvas.drawLine(Offset(x, wainscotY), Offset(x, floorY), plankLine);
    }
    // Chair rail molding & baseboard
    canvas.drawRect(
      Rect.fromLTWH(0, wainscotY - 4, w, 6),
      Paint()
        ..color = isDark ? const Color(0xFF2D3F37) : const Color(0xFFD2B794),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, floorY - 7, w, 8),
      Paint()
        ..color = isDark ? const Color(0xFF293831) : const Color(0xFFC5A37B),
    );

    // 3. Hardwood Plank Floor
    final floorRect = Rect.fromLTWH(0, floorY, w, h - floorY);
    canvas.drawRect(
      floorRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isDark
              ? const [Color(0xFF2D231B), Color(0xFF201812)]
              : const [Color(0xFFD8B58C), Color(0xFFC39B6F)],
        ).createShader(floorRect),
    );
    final floorLine = Paint()
      ..color = _kCocoa.withValues(alpha: isDark ? 0.30 : 0.22)
      ..strokeWidth = 1.1;
    for (int i = 1; i <= 4; i++) {
      final y = floorY + (h - floorY) * (i / 4.5);
      canvas.drawLine(Offset(0, y), Offset(w, y), floorLine);
    }

    // 4. Cozy Braided Oval Rug in Center of Floor
    final rugRect = Rect.fromCenter(
      center: Offset(w * 0.50, floorY + (h - floorY) * 0.56),
      width: w * 0.66,
      height: (h - floorY) * 0.54,
    );
    canvas.drawOval(
      rugRect,
      Paint()
        ..color = isDark
            ? const Color(0xFF354A41)
            : const Color(0xFFCADBC2),
    );
    canvas.drawOval(
      rugRect.deflate(6),
      Paint()
        ..color = isDark
            ? const Color(0xFF42594F)
            : const Color(0xFFEAE3CE)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0,
    );
    canvas.drawOval(
      rugRect.deflate(13),
      Paint()
        ..color = _kGold.withValues(alpha: isDark ? 0.28 : 0.40)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8,
    );

    // 5. Cozy Arched Window (left wall) with Sky, Sun/Moon, Clouds & Curtains
    final winRect = Rect.fromLTWH(w * 0.07, h * 0.07, w * 0.34, h * 0.31);
    final winRRect = RRect.fromRectAndCorners(
      winRect,
      topLeft: const Radius.circular(48),
      topRight: const Radius.circular(48),
      bottomLeft: const Radius.circular(8),
      bottomRight: const Radius.circular(8),
    );
    canvas.save();
    canvas.clipRRect(winRRect);
    canvas.drawRect(
      winRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isNight
              ? const [Color(0xFF16203B), Color(0xFF2A3E63)]
              : isSunset
              ? const [Color(0xFFE79E7C), Color(0xFFF7D59C)]
              : const [Color(0xFF9CD0EA), Color(0xFFDDF1FA)],
        ).createShader(winRect),
    );
    if (isNight) {
      // Twinkling stars + glowing crescent moon
      final starP = Paint()..color = const Color(0xFFFFF4CC);
      final twinkle = 0.65 + 0.35 * math.sin(breathPhase * 2);
      canvas.drawCircle(
        Offset(winRect.left + winRect.width * 0.25, winRect.top + winRect.height * 0.28),
        1.8 * twinkle,
        starP,
      );
      canvas.drawCircle(
        Offset(winRect.left + winRect.width * 0.45, winRect.top + winRect.height * 0.18),
        1.4,
        starP,
      );
      canvas.drawCircle(
        Offset(winRect.left + winRect.width * 0.32, winRect.top + winRect.height * 0.52),
        1.5,
        starP,
      );
      final moonCenter = Offset(winRect.right - 26, winRect.top + 28);
      canvas.drawCircle(moonCenter, 11, Paint()..color = const Color(0xFFFFF1C1));
      canvas.drawCircle(
        moonCenter.translate(5, -3),
        9.5,
        Paint()..color = const Color(0xFF1D2C4D),
      );
    } else {
      // Soft sun + gentle drifting cloud
      final sunCenter = Offset(winRect.right - 26, winRect.top + 28);
      canvas.drawCircle(
        sunCenter,
        14,
        Paint()..color = _kGold.withValues(alpha: 0.35),
      );
      canvas.drawCircle(sunCenter, 9, Paint()..color = const Color(0xFFFFE082));
      final drift = math.sin(breathPhase * 0.5) * 6.0;
      final cloudP = Paint()..color = Colors.white.withValues(alpha: 0.78);
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(winRect.left + 32 + drift, winRect.top + winRect.height * 0.46),
          width: 34,
          height: 14,
        ),
        cloudP,
      );
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(winRect.left + 44 + drift, winRect.top + winRect.height * 0.40),
          width: 24,
          height: 14,
        ),
        cloudP,
      );
    }
    // Window mullions
    final frameP = Paint()
      ..color = isDark ? const Color(0xFF533A28) : _kCocoa
      ..strokeWidth = 3.2;
    canvas.drawLine(
      Offset(winRect.center.dx, winRect.top),
      Offset(winRect.center.dx, winRect.bottom),
      frameP,
    );
    canvas.drawLine(
      Offset(winRect.left, winRect.center.dy),
      Offset(winRect.right, winRect.center.dy),
      frameP,
    );
    canvas.restore();

    // Window outer frame + sill
    canvas.drawRRect(
      winRRect,
      Paint()
        ..color = isDark ? const Color(0xFF533A28) : _kCocoa
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.5,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(winRect.left - 8, winRect.bottom - 2, winRect.width + 16, 8),
        const Radius.circular(4),
      ),
      Paint()..color = isDark ? const Color(0xFF5C402C) : _kCocoa,
    );

    // Soft linen curtains framing the window
    final curtainPaint = Paint()
      ..color = isDark
          ? const Color(0xFF3E564C).withValues(alpha: 0.85)
          : const Color(0xFFDDE8D5).withValues(alpha: 0.92);
    final leftCurtain = Path()
      ..moveTo(winRect.left - 6, winRect.top + 8)
      ..lineTo(winRect.left + 16, winRect.top + 8)
      ..quadraticBezierTo(winRect.left + 6, winRect.center.dy, winRect.left - 4, winRect.bottom + 6)
      ..lineTo(winRect.left - 12, winRect.bottom + 6)
      ..close();
    final rightCurtain = Path()
      ..moveTo(winRect.right + 6, winRect.top + 8)
      ..lineTo(winRect.right - 16, winRect.top + 8)
      ..quadraticBezierTo(winRect.right - 6, winRect.center.dy, winRect.right + 4, winRect.bottom + 6)
      ..lineTo(winRect.right + 12, winRect.bottom + 6)
      ..close();
    canvas.drawPath(leftCurtain, curtainPaint);
    canvas.drawPath(rightCurtain, curtainPaint);

    // Soft diagonal sunbeam / moonlight ray falling onto the floor
    final rayPath = Path()
      ..moveTo(winRect.left + 8, winRect.bottom)
      ..lineTo(winRect.right - 6, winRect.bottom)
      ..lineTo(w * 0.64, floorY + (h - floorY) * 0.45)
      ..lineTo(w * 0.20, floorY + (h - floorY) * 0.45)
      ..close();
    canvas.drawPath(
      rayPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            (isNight ? const Color(0xFFAEC8F5) : const Color(0xFFFFE59E))
                .withValues(alpha: isDark ? 0.10 : 0.18),
            Colors.transparent,
          ],
        ).createShader(Rect.fromLTWH(0, winRect.bottom, w, h - winRect.bottom)),
    );

    // 6. Framed Botanical Wall Art (center-right upper wall)
    final artRect = Rect.fromLTWH(w * 0.50, h * 0.11, 56, 46);
    canvas.drawRRect(
      RRect.fromRectAndRadius(artRect, const Radius.circular(6)),
      Paint()..color = isDark ? const Color(0xFF263831) : const Color(0xFFFAF6ED),
    );
    // Tiny hills + sun inside frame
    final hillPath = Path()
      ..moveTo(artRect.left + 4, artRect.bottom - 4)
      ..quadraticBezierTo(artRect.center.dx - 6, artRect.center.dy - 2, artRect.right - 4, artRect.bottom - 4)
      ..close();
    canvas.drawPath(hillPath, Paint()..color = const Color(0xFF6FA584));
    canvas.drawCircle(
      Offset(artRect.right - 14, artRect.top + 14),
      5,
      Paint()..color = _kGold,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(artRect, const Radius.circular(6)),
      Paint()
        ..color = _kCocoa
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.8,
    );

    // 7. Floating Wooden Bookshelf (top-right wall) with miniature books
    final shelfY = h * 0.28;
    final shelfRect = Rect.fromLTWH(w * 0.68, shelfY, w * 0.25, 7);
    canvas.drawRRect(
      RRect.fromRectAndRadius(shelfRect, const Radius.circular(3)),
      Paint()..color = isDark ? const Color(0xFF5D412E) : _kCocoa,
    );
    final bookColors = [
      const Color(0xFFE07A5F),
      const Color(0xFF5FA582),
      const Color(0xFF7B8FD1),
      _kGold,
    ];
    for (int i = 0; i < bookColors.length; i++) {
      final bh = 18.0 + (i % 2) * 5.0;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(shelfRect.left + 8 + i * 11, shelfY - bh, 9, bh),
          const Radius.circular(2),
        ),
        Paint()..color = bookColors[i],
      );
    }

    // 8. Nightstand + Cozy Table Lamp (right floor edge)
    final standRect = Rect.fromLTWH(w * 0.78, floorY - 48, 56, 48);
    canvas.drawRRect(
      RRect.fromRectAndRadius(standRect, const Radius.circular(8)),
      Paint()..color = isDark ? const Color(0xFF473223) : const Color(0xFF9C6D49),
    );
    canvas.drawLine(
      Offset(standRect.left + 8, standRect.center.dy),
      Offset(standRect.right - 8, standRect.center.dy),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.16)
        ..strokeWidth = 1.4,
    );
    canvas.drawCircle(
      Offset(standRect.center.dx, standRect.top + 13),
      2.6,
      Paint()..color = _kGold,
    );
    // Lamp base & shade
    final lampX = standRect.center.dx;
    final lampBaseY = standRect.top;
    canvas.drawRect(
      Rect.fromLTWH(lampX - 3, lampBaseY - 22, 6, 22),
      Paint()..color = _kCocoa,
    );
    final shadeRect = Rect.fromLTWH(lampX - 20, lampBaseY - 46, 40, 26);
    if (lampOn) {
      // Warm ambient radial light pool!
      final glowCenter = Offset(lampX, lampBaseY - 30);
      canvas.drawCircle(
        glowCenter,
        110,
        Paint()
          ..shader = RadialGradient(
            colors: [
              _kGold.withValues(alpha: isDark ? 0.30 : 0.24),
              Colors.transparent,
            ],
          ).createShader(Rect.fromCircle(center: glowCenter, radius: 110)),
      );
    }
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        shadeRect,
        topLeft: const Radius.circular(14),
        topRight: const Radius.circular(14),
        bottomLeft: const Radius.circular(5),
        bottomRight: const Radius.circular(5),
      ),
      Paint()
        ..color = lampOn
            ? const Color(0xFFF5CA63)
            : (isDark ? const Color(0xFF444A47) : const Color(0xFFC9BEA8)),
    );

    // 9. Potted Lush Plant (left corner near floor)
    final potRect = Rect.fromLTWH(w * 0.05, floorY - 24, 30, 24);
    final leafPaint = Paint()..color = const Color(0xFF4D8A68);
    canvas.drawOval(
      Rect.fromCenter(center: Offset(potRect.center.dx - 10, potRect.top - 10), width: 16, height: 24),
      leafPaint,
    );
    canvas.drawOval(
      Rect.fromCenter(center: Offset(potRect.center.dx + 10, potRect.top - 12), width: 16, height: 26),
      leafPaint,
    );
    canvas.drawOval(
      Rect.fromCenter(center: Offset(potRect.center.dx, potRect.top - 18), width: 14, height: 28),
      Paint()..color = const Color(0xFF5FA582),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(potRect, const Radius.circular(6)),
      Paint()..color = const Color(0xFFB56E4B),
    );
  }

  @override
  bool shouldRepaint(covariant _CozyHomeBackgroundPainter old) =>
      old.isDark != isDark ||
      old.hour != hour ||
      old.lampOn != lampOn ||
      (old.breathPhase - breathPhase).abs() > 0.08;
}

class _SpaceParticlePainter extends CustomPainter {
  const _SpaceParticlePainter({required this.particles});
  final List<SpaceParticle> particles;

  @override
  void paint(Canvas canvas, Size size) {
    for (final p in particles) {
      final cx = p.x * size.width;
      final cy = p.y * size.height;
      final paint = Paint()
        ..color = p.color.withValues(alpha: p.opacity)
        ..style = PaintingStyle.fill;

      switch (p.kind) {
        case SpaceParticleKind.heart:
          _drawHeart(canvas, Offset(cx, cy), p.size * 0.55, paint);
        case SpaceParticleKind.star:
          _drawStar(canvas, Offset(cx, cy), p.size * 0.55, paint);
        case SpaceParticleKind.sparkle:
          _drawSparkle(canvas, Offset(cx, cy), p.size * 0.5, paint);
        case SpaceParticleKind.crumb:
        case SpaceParticleKind.dust:
          canvas.drawCircle(Offset(cx, cy), p.size * 0.28, paint);
        case SpaceParticleKind.zzz:
        case SpaceParticleKind.musicNote:
          final tp = TextPainter(
            text: TextSpan(
              text: p.kind == SpaceParticleKind.zzz ? 'z' : '♪',
              style: TextStyle(
                color: p.color.withValues(alpha: p.opacity),
                fontSize: p.size + 2,
                fontWeight: FontWeight.w800,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          tp.paint(canvas, Offset(cx - tp.width / 2, cy - tp.height / 2));
      }
    }
  }

  void _drawHeart(Canvas canvas, Offset c, double r, Paint paint) {
    final path = Path()
      ..moveTo(c.dx, c.dy + r * 0.65)
      ..cubicTo(
        c.dx - r * 1.1,
        c.dy - r * 0.1,
        c.dx - r * 0.6,
        c.dy - r,
        c.dx,
        c.dy - r * 0.3,
      )
      ..cubicTo(
        c.dx + r * 0.6,
        c.dy - r,
        c.dx + r * 1.1,
        c.dy - r * 0.1,
        c.dx,
        c.dy + r * 0.65,
      );
    canvas.drawPath(path, paint);
  }

  void _drawStar(Canvas canvas, Offset c, double r, Paint paint) {
    final path = Path();
    for (int i = 0; i < 10; i++) {
      final radius = i.isEven ? r : r * 0.45;
      final angle = -math.pi / 2 + i * math.pi / 5;
      final pt = Offset(
        c.dx + math.cos(angle) * radius,
        c.dy + math.sin(angle) * radius,
      );
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    path.close();
    canvas.drawPath(path, paint);
  }

  void _drawSparkle(Canvas canvas, Offset c, double r, Paint paint) {
    final path = Path()
      ..moveTo(c.dx, c.dy - r)
      ..quadraticBezierTo(c.dx, c.dy, c.dx + r, c.dy)
      ..quadraticBezierTo(c.dx, c.dy, c.dx, c.dy + r)
      ..quadraticBezierTo(c.dx, c.dy, c.dx - r, c.dy)
      ..quadraticBezierTo(c.dx, c.dy, c.dx, c.dy - r)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _SpaceParticlePainter old) => true;
}
