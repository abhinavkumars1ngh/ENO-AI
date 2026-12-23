import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../bear.dart';
import 'mascot_engine.dart';
import 'mascot_pet_life.dart';
import 'mascot_settings_page.dart';
import 'mascot_types.dart';

const _kIvory = Color(0xFFFAF6ED);
const _kSage = Color(0xFFDDE8D5);
const _kForest = Color(0xFF24483C);
const _kCocoa = Color(0xFF805334);
const _kGold = Color(0xFFE5B84E);
const _kBlush = Color(0xFFE88CA5);

/// Dedicated interactive living companion space ("ENO's Space").
///
/// Warm cream/sage/cocoa/gold room where ENO lives with free will: wanders,
/// naps, eats snacks you drop, chases & bats a bouncy ball, reacts to pats,
/// launches into the air when you flick the phone up with the gyroscope, and
/// shares spontaneous heartfelt thoughts.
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

  @override
  Widget build(BuildContext context) {
    final eng = _eng;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF141D1A) : _kIvory;
    final wall = isDark ? const Color(0xFF1D2B26) : const Color(0xFFF3ECE0);
    final floor = isDark ? const Color(0xFF253730) : _kSage;
    final ink = isDark ? _kIvory : _kForest;
    final cardSurface = isDark ? const Color(0xFF1E2D28) : Colors.white;
    final hour = DateTime.now().hour;
    final isNight = hour < 6 || hour >= 20;
    final skyColor = hour >= 6 && hour < 17
        ? const Color(0xFFC8E3F0)
        : hour >= 17 && hour < 20
        ? const Color(0xFFEFC79E)
        : const Color(0xFF22304A);

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        title: AnimatedBuilder(
          animation: eng,
          builder: (_, _) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text("ENO's Space"),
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

            // Interactive Room Canvas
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
                            final shadowOpacity = (0.24 - altitude * 0.22)
                                .clamp(0.05, 0.24);
                            final floorY = (eng.physics.maxY * h + bearSize * 0.36)
                                .clamp(0.0, h - 12.0);

                            final food = eng.petLife.activeFood;
                            final ball = eng.petLife.activeBall;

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

                                // Window with time-of-day sky & stars
                                Positioned(
                                  left: 22,
                                  top: 22,
                                  child: Container(
                                    width: 110,
                                    height: 82,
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
                                        if (isNight) ...[
                                          Positioned(
                                            left: 16,
                                            top: 14,
                                            child: _tinyStar(),
                                          ),
                                          Positioned(
                                            left: 34,
                                            top: 24,
                                            child: _tinyStar(),
                                          ),
                                          Positioned(
                                            left: 22,
                                            bottom: 16,
                                            child: _tinyStar(),
                                          ),
                                        ],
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
                                              color: !isNight
                                                  ? _kGold
                                                  : const Color(0xFFF3E9C6),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),

                                // Warm lamp with soft ambient glow
                                Positioned(
                                  right: 24,
                                  top: 24,
                                  child: Column(
                                    children: [
                                      Container(
                                        width: 44,
                                        height: 28,
                                        decoration: BoxDecoration(
                                          color: _kGold.withValues(alpha: 0.92),
                                          borderRadius:
                                              const BorderRadius.vertical(
                                                top: Radius.circular(18),
                                                bottom: Radius.circular(6),
                                              ),
                                          boxShadow: [
                                            BoxShadow(
                                              color: _kGold.withValues(
                                                alpha: isDark ? 0.35 : 0.25,
                                              ),
                                              blurRadius: 18,
                                              spreadRadius: 4,
                                            ),
                                          ],
                                        ),
                                      ),
                                      Container(
                                        width: 6,
                                        height: 42,
                                        color: _kCocoa,
                                      ),
                                      Container(
                                        width: 28,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          color: _kCocoa,
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),

                                // Cozy cushion (tap to nap/wake)
                                Positioned(
                                  left: 20,
                                  bottom: 22,
                                  child: GestureDetector(
                                    onTap: () => eng.toggleNap(),
                                    child: Container(
                                      width: 92,
                                      height: 28,
                                      decoration: BoxDecoration(
                                        color: _kGold.withValues(alpha: 0.50),
                                        borderRadius: BorderRadius.circular(18),
                                        border: Border.all(
                                          color: _kCocoa.withValues(alpha: 0.4),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),

                                // Potted sage plant (right floor)
                                Positioned(
                                  right: 22,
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
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),

                                // Dynamic shadow beneath ENO (shrinks on toss!)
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

                                // Dropped interactive Food snack
                                if (food != null)
                                  Positioned(
                                    left: (food.x * w - 22).clamp(8.0, w - 52),
                                    top: (food.y * h - 22).clamp(16.0, h - 52),
                                    child: Transform.scale(
                                      scale: 0.65 + (food.bitesRemaining / 3.0) * 0.35,
                                      child: Container(
                                        width: 44,
                                        height: 44,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: food.food.accent.withValues(
                                            alpha: 0.22,
                                          ),
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: food.food.accent.withValues(
                                              alpha: 0.65,
                                            ),
                                            width: 1.5,
                                          ),
                                        ),
                                        child: Text(
                                          food.food.emoji,
                                          style: const TextStyle(fontSize: 22),
                                        ),
                                      ),
                                    ),
                                  ),

                                // Interactive bouncy play ball
                                if (ball != null)
                                  Positioned(
                                    left: (ball.x * w - 18).clamp(6.0, w - 42),
                                    top: (ball.y * h - 18).clamp(6.0, h - 42),
                                    child: GestureDetector(
                                      onTap: () => eng.playWithBall(
                                        fromX: ball.x,
                                        fromY: ball.y,
                                      ),
                                      child: Transform.rotate(
                                        angle: ball.spinRad,
                                        child: Container(
                                          width: 36,
                                          height: 36,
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
                                                  alpha: 0.18,
                                                ),
                                                blurRadius: 6,
                                                offset: const Offset(0, 3),
                                              ),
                                            ],
                                          ),
                                          child: const Center(
                                            child: Icon(
                                              Icons.star_rounded,
                                              size: 16,
                                              color: Colors.white70,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),

                                // Draggable, pattable, tossable Living ENO Bear
                                Positioned(
                                  left: left,
                                  top: top,
                                  child: GestureDetector(
                                    onTap: () => eng.patBear(
                                      normalizedX: eng.physics.x,
                                      normalizedY: eng.physics.y,
                                    ),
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
                                              .clamp(-1.4, 1.4),
                                      releaseVy:
                                          (d.velocity.pixelsPerSecond.dy / h)
                                              .clamp(-1.6, 1.4),
                                    ),
                                    child: LivingEnoBear(
                                      size: bearSize,
                                      engine: eng,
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
                                              Icon(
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

                                // Subtle bottom-left status & gyro hint
                                Positioned(
                                  left: 14,
                                  bottom: 6,
                                  child: Text(
                                    '${eng.state.name} · ${eng.settings.sensorsActive ? 'Flick phone up to toss!' : 'Motion off'}',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w500,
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

            // Expandable Snack Tray when Feed is toggled
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              child: _showSnackTray
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: cardSurface,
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
                    )
                  : const SizedBox.shrink(),
            ),

            // Companion Care & Play Dock (Feed · Pat · Ball · Toss · Nap · Thought)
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

  Widget _tinyStar() {
    return Container(
      width: 3,
      height: 3,
      decoration: const BoxDecoration(
        color: Color(0xFFF3E9C6),
        shape: BoxShape.circle,
      ),
    );
  }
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
      ..cubicTo(c.dx - r * 1.1, c.dy - r * 0.1, c.dx - r * 0.6, c.dy - r, c.dx, c.dy - r * 0.3)
      ..cubicTo(c.dx + r * 0.6, c.dy - r, c.dx + r * 1.1, c.dy - r * 0.1, c.dx, c.dy + r * 0.65);
    canvas.drawPath(path, paint);
  }

  void _drawStar(Canvas canvas, Offset c, double r, Paint paint) {
    final path = Path();
    for (int i = 0; i < 10; i++) {
      final radius = i.isEven ? r : r * 0.45;
      final angle = -math.pi / 2 + i * math.pi / 5;
      final pt = Offset(c.dx + math.cos(angle) * radius, c.dy + math.sin(angle) * radius);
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
