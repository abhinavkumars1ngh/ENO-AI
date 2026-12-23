import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Foods ENO can eat inside ENO's Space.
enum BearFood {
  honey(
    label: 'Honey',
    emoji: '🍯',
    fullnessGain: 0.30,
    happinessGain: 0.22,
    energyGain: 0.08,
    accent: Color(0xFFE5B84E),
    reaction: 'Golden honey! My absolute favorite.',
  ),
  berries(
    label: 'Berries',
    emoji: '🫐',
    fullnessGain: 0.22,
    happinessGain: 0.16,
    energyGain: 0.10,
    accent: Color(0xFF6B85C9),
    reaction: 'Sweet and juicy! Thank you.',
  ),
  ramen(
    label: 'Ramen',
    emoji: '🍜',
    fullnessGain: 0.42,
    happinessGain: 0.24,
    energyGain: 0.18,
    accent: Color(0xFFE07A5F),
    reaction: 'Warm noodles... that hit the spot!',
  ),
  apple(
    label: 'Apple',
    emoji: '🍎',
    fullnessGain: 0.20,
    happinessGain: 0.12,
    energyGain: 0.12,
    accent: Color(0xFFD65A5A),
    reaction: 'Cronch! Nice and crisp.',
  ),
  tea(
    label: 'Warm Tea',
    emoji: '🍵',
    fullnessGain: 0.14,
    happinessGain: 0.20,
    energyGain: 0.22,
    accent: Color(0xFF5A9A78),
    reaction: 'Ahh, cozy warm tea. Just right.',
  );

  const BearFood({
    required this.label,
    required this.emoji,
    required this.fullnessGain,
    required this.happinessGain,
    required this.energyGain,
    required this.accent,
    required this.reaction,
  });

  final String label;
  final String emoji;
  final double fullnessGain;
  final double happinessGain;
  final double energyGain;
  final Color accent;
  final String reaction;
}

/// Particle visual styles rendered in ENO's Space.
enum SpaceParticleKind {
  heart,
  sparkle,
  star,
  crumb,
  zzz,
  dust,
  musicNote,
}

/// Lightweight 2D particle for responsive animations (hearts, stars, crumbs, dust).
class SpaceParticle {
  SpaceParticle({
    required this.kind,
    required this.x,
    required this.y,
    required this.vx,
    required this.vy,
    required this.color,
    required this.size,
    required this.maxLifeSec,
  }) : lifeSec = maxLifeSec;

  final SpaceParticleKind kind;
  double x; // normalized 0..1
  double y; // normalized 0..1
  double vx;
  double vy;
  final Color color;
  final double size;
  final double maxLifeSec;
  double lifeSec;

  double get opacity => (lifeSec / maxLifeSec).clamp(0.0, 1.0);
  bool get isDead => lifeSec <= 0;

  void step(double dt) {
    lifeSec -= dt;
    x += vx * dt;
    y += vy * dt;
    if (kind == SpaceParticleKind.crumb || kind == SpaceParticleKind.dust) {
      vy += 1.4 * dt; // falls gently
    } else {
      vy -= 0.12 * dt; // floats upward softly
    }
    vx *= math.pow(0.95, dt * 60.0).toDouble();
  }
}

/// A food snack dropped into ENO's Space for ENO to walk over and eat.
class SpaceFoodItem {
  SpaceFoodItem({
    required this.food,
    required this.x,
    required this.y,
    this.vx = 0.0,
    this.vy = 0.0,
  });

  final BearFood food;
  double x;
  double y;
  double vx;
  double vy;
  int bitesRemaining = 3;
  double eatCooldownSec = 0.0;
  bool isDragging = false;

  void startDrag(double nx, double ny) {
    isDragging = true;
    vx = 0.0;
    vy = 0.0;
    x = nx.clamp(0.08, 0.92);
    y = ny.clamp(0.10, 0.88);
  }

  void updateDrag(double nx, double ny) {
    if (!isDragging) return;
    x = nx.clamp(0.08, 0.92);
    y = ny.clamp(0.10, 0.88);
  }

  void endDrag({double releaseVx = 0.0, double releaseVy = 0.0}) {
    if (!isDragging) return;
    isDragging = false;
    vx = releaseVx.clamp(-1.5, 1.5);
    vy = releaseVy.clamp(-1.6, 1.5);
  }

  void step(double dt) {
    if (eatCooldownSec > 0) eatCooldownSec = math.max(0.0, eatCooldownSec - dt);
    if (isDragging) return;
    vy += 2.2 * dt;
    x += vx * dt;
    y += vy * dt;
    if (x < 0.14) {
      x = 0.14;
      vx = vx.abs() * 0.4;
    } else if (x > 0.86) {
      x = 0.86;
      vx = -vx.abs() * 0.4;
    }
    if (y >= 0.86) {
      y = 0.86;
      vy = vy.abs() > 0.35 ? -vy * 0.32 : 0.0;
      vx *= 0.82;
    }
  }
}

/// Interactive 2D bouncy toy ball in ENO's Space.
class SpaceBall {
  SpaceBall({
    this.x = 0.72,
    this.y = 0.35,
    this.vx = -0.25,
    this.vy = -0.35,
  });

  double x;
  double y;
  double vx;
  double vy;
  double spinRad = 0.0;
  int bounces = 0;
  bool isDragging = false;

  void startDrag(double nx, double ny) {
    isDragging = true;
    vx = 0.0;
    vy = 0.0;
    x = nx.clamp(0.08, 0.92);
    y = ny.clamp(0.10, 0.88);
  }

  void updateDrag(double nx, double ny) {
    if (!isDragging) return;
    final dx = nx.clamp(0.08, 0.92) - x;
    spinRad += dx * 8.0;
    x = nx.clamp(0.08, 0.92);
    y = ny.clamp(0.10, 0.88);
  }

  void endDrag({double releaseVx = 0.0, double releaseVy = 0.0}) {
    if (!isDragging) return;
    isDragging = false;
    vx = releaseVx.clamp(-1.8, 1.8);
    vy = releaseVy.clamp(-1.9, 1.8);
  }

  void kick(double ix, double iy) {
    if (isDragging) return;
    vx = (vx + ix).clamp(-1.6, 1.6);
    vy = (vy + iy).clamp(-1.8, 1.8);
  }

  bool step(double dt, {double tiltX = 0.0}) {
    if (isDragging) return false;
    var bounced = false;
    vx += tiltX * 1.15 * dt;
    vy += 2.35 * dt;
    vx *= math.pow(0.992, dt * 60.0).toDouble();
    x += vx * dt;
    y += vy * dt;
    spinRad += vx * dt * 8.0;

    if (x < 0.08) {
      x = 0.08;
      vx = vx.abs() * 0.78;
      bounced = true;
    } else if (x > 0.92) {
      x = 0.92;
      vx = -vx.abs() * 0.78;
      bounced = true;
    }
    if (y < 0.10) {
      y = 0.10;
      vy = vy.abs() * 0.72;
      bounced = true;
    } else if (y > 0.88) {
      y = 0.88;
      if (vy > 0.28) {
        vy = -vy * 0.68;
        bounced = true;
        bounces++;
      } else {
        vy = 0.0;
        vx *= 0.92;
      }
    }
    return bounced;
  }
}

/// A grabbable, liftable, tossable cozy room prop (e.g., Cushion, Star Pillow).
class SpaceProp {
  SpaceProp({
    required this.id,
    required this.x,
    required this.y,
    this.restitution = 0.42,
    this.floorY = 0.88,
  });

  final String id;
  double x;
  double y;
  double vx = 0.0;
  double vy = 0.0;
  double tiltRad = 0.0;
  final double restitution;
  final double floorY;
  bool isDragging = false;

  void startDrag(double nx, double ny) {
    isDragging = true;
    vx = 0.0;
    vy = 0.0;
    x = nx.clamp(0.10, 0.90);
    y = ny.clamp(0.12, floorY);
  }

  void updateDrag(double nx, double ny) {
    if (!isDragging) return;
    final nextX = nx.clamp(0.10, 0.90);
    final dx = nextX - x;
    tiltRad = (dx * 6.5).clamp(-0.35, 0.35);
    x = nextX;
    y = ny.clamp(0.12, floorY);
  }

  void endDrag({double releaseVx = 0.0, double releaseVy = 0.0}) {
    if (!isDragging) return;
    isDragging = false;
    vx = releaseVx.clamp(-1.6, 1.6);
    vy = releaseVy.clamp(-1.7, 1.6);
  }

  bool step(double dt, {double tiltX = 0.0}) {
    if (isDragging) return false;
    var bounced = false;
    vx += tiltX * 0.45 * dt;
    vy += 2.35 * dt;
    vx *= math.pow(0.96, dt * 60.0).toDouble();
    x += vx * dt;
    y += vy * dt;
    tiltRad *= math.pow(0.88, dt * 60.0).toDouble();

    if (x < 0.10) {
      x = 0.10;
      vx = vx.abs() * restitution;
      bounced = true;
    } else if (x > 0.90) {
      x = 0.90;
      vx = -vx.abs() * restitution;
      bounced = true;
    }
    if (y < 0.10) {
      y = 0.10;
      vy = vy.abs() * restitution;
      bounced = true;
    } else if (y > floorY) {
      y = floorY;
      if (vy > 0.32) {
        vy = -vy * restitution;
        bounced = true;
      } else {
        vy = 0.0;
        vx *= 0.80;
      }
    }
    return bounced;
  }
}

/// Autonomous action chosen by ENO's free-will brain inside ENO's Space.
enum FreeWillAction {
  none,
  wander,
  speakHeart,
  nap,
  chaseBall,
  stretch,
}

class FreeWillDecision {
  const FreeWillDecision({
    required this.action,
    this.targetX,
    this.thought,
    this.shouldSpeak = false,
  });

  final FreeWillAction action;
  final double? targetX;
  final String? thought;
  final bool shouldSpeak;
}

/// Persistent living vitals, room toys/food, particles, and free-will brain
/// for ENO's Space.
///
/// Designed to feel warm, genuine, and alive — never guilt-tripping or
/// manipulative.
class MascotPetLife {
  MascotPetLife({
    double fullness = 0.78,
    double happiness = 0.82,
    double energy = 0.85,
    int? lastUpdatedMs,
    bool spaceVoiceEnabled = true,
  }) : _fullness = fullness.clamp(0.0, 1.0),
       _happiness = happiness.clamp(0.0, 1.0),
       _energy = energy.clamp(0.0, 1.0),
       _lastUpdatedMs = lastUpdatedMs ?? DateTime.now().millisecondsSinceEpoch,
       _spaceVoiceEnabled = spaceVoiceEnabled;

  double _fullness;
  double _happiness;
  double _energy;
  int _lastUpdatedMs;
  bool _spaceVoiceEnabled;

  int _totalMeals = 0;
  int _totalPats = 0;
  int _totalTosses = 0;
  int _thoughtCursor = 0;
  int _nextThoughtAtMs = 0;
  double _chewTimerSec = 0.0;

  final List<SpaceParticle> particles = [];
  SpaceFoodItem? activeFood;
  SpaceBall? activeBall;
  final SpaceProp cushion = SpaceProp(
    id: 'cushion',
    x: 0.22,
    y: 0.89,
    restitution: 0.25,
    floorY: 0.89,
  );
  final SpaceProp starPillow = SpaceProp(
    id: 'star_pillow',
    x: 0.78,
    y: 0.88,
    restitution: 0.50,
    floorY: 0.88,
  );
  bool lampOn = true;
  final math.Random _rng = math.Random();

  double get fullness => _fullness;
  double get happiness => _happiness;
  double get energy => _energy;
  bool get spaceVoiceEnabled => _spaceVoiceEnabled;
  bool get isHungry => _fullness < 0.35;
  bool get isSleepy => _energy < 0.25;
  bool get isChewing => _chewTimerSec > 0.0;
  int get totalMeals => _totalMeals;
  int get totalPats => _totalPats;
  int get totalTosses => _totalTosses;

  String get moodLabel {
    if (isHungry) return 'Hungry';
    if (isSleepy) return 'Sleepy';
    if (_happiness >= 0.82) return 'Joyful';
    if (_happiness >= 0.55) return 'Cozy';
    return 'Calm';
  }

  void setSpaceVoiceEnabled(bool enabled) {
    _spaceVoiceEnabled = enabled;
  }

  /// Applies gentle, realistic vitals decay for elapsed time (never harsh).
  void applyElapsedTime(int nowMs, {bool isSleeping = false}) {
    final dtHours = ((nowMs - _lastUpdatedMs) / 3600000.0).clamp(0.0, 18.0);
    if (dtHours <= 0.0001) return;
    _lastUpdatedMs = nowMs;

    // Hunger gently drops ~5.5% per hour (bottoms out at 12% so ENO stays cozy).
    _fullness = (_fullness - dtHours * 0.055).clamp(0.12, 1.0);
    if (isSleeping) {
      _energy = (_energy + dtHours * 0.35).clamp(0.0, 1.0);
    } else {
      _energy = (_energy - dtHours * 0.035).clamp(0.15, 1.0);
    }
    _happiness = (_happiness - dtHours * 0.02).clamp(0.35, 1.0);
  }

  /// Drops a snack into the room for ENO to walk over and eat.
  void dropFood(BearFood food, {double? x}) {
    final targetX = (x ?? (0.24 + _rng.nextDouble() * 0.52)).clamp(0.16, 0.84);
    activeFood = SpaceFoodItem(
      food: food,
      x: targetX,
      y: 0.22,
      vx: (_rng.nextDouble() - 0.5) * 0.25,
      vy: 0.1,
    );
    emitBurst(
      kind: SpaceParticleKind.sparkle,
      x: targetX,
      y: 0.24,
      count: 6,
      color: food.accent,
    );
  }

  /// Called when ENO takes a bite of [activeFood]. Returns the finished food
  /// when the last bite is eaten.
  BearFood? takeBite(double bearX, double bearY) {
    final item = activeFood;
    if (item == null || item.eatCooldownSec > 0) return null;
    item.bitesRemaining--;
    item.eatCooldownSec = 0.55;
    _chewTimerSec = 0.50;
    emitBurst(
      kind: SpaceParticleKind.crumb,
      x: bearX,
      y: bearY - 0.02,
      count: 6,
      color: item.food.accent,
    );
    if (item.bitesRemaining <= 0) {
      final eaten = item.food;
      activeFood = null;
      _fullness = (_fullness + eaten.fullnessGain).clamp(0.0, 1.0);
      _happiness = (_happiness + eaten.happinessGain).clamp(0.0, 1.0);
      _energy = (_energy + eaten.energyGain).clamp(0.0, 1.0);
      _totalMeals++;
      emitBurst(
        kind: SpaceParticleKind.heart,
        x: bearX,
        y: bearY - 0.08,
        count: 7,
        color: const Color(0xFFE88CA5),
      );
      return eaten;
    }
    return null;
  }

  /// Records a gentle pat/petting stroke and spawns floating hearts.
  String recordPat(double bearX, double bearY) {
    _totalPats++;
    _happiness = (_happiness + 0.09).clamp(0.0, 1.0);
    emitBurst(
      kind: SpaceParticleKind.heart,
      x: bearX,
      y: bearY - 0.08,
      count: 5,
      color: const Color(0xFFE88CA5),
    );
    const lines = [
      'Hehe, that feels super nice!',
      'Right behind the ears... thank you!',
      'Purring bear mode activated.',
      'You always know how to cheer me up.',
      'Soft pats are the best part of my day.',
    ];
    return lines[_totalPats % lines.length];
  }

  /// Records an energetic upward toss (gyroscope flick or button).
  String recordToss(double bearX, double bearY, {double intensity = 0.8}) {
    _totalTosses++;
    _happiness = (_happiness + 0.11 * intensity).clamp(0.0, 1.0);
    _energy = (_energy - 0.04).clamp(0.10, 1.0);
    emitBurst(
      kind: SpaceParticleKind.star,
      x: bearX,
      y: bearY,
      count: 8,
      color: const Color(0xFFE5B84E),
    );
    const lines = [
      'Wheee!! Up in the air!',
      'Whoa—I can see the ceiling from here!',
      'Higher! Catch me!',
      'Flying bear reporting for duty!',
      'Haha, do that again!',
    ];
    return lines[_totalTosses % lines.length];
  }

  /// Spawns or kicks the bouncy play ball.
  void spawnOrKickBall({double? fromX, double? fromY}) {
    if (activeBall == null) {
      activeBall = SpaceBall(
        x: (fromX ?? 0.70).clamp(0.15, 0.85),
        y: (fromY ?? 0.28).clamp(0.15, 0.70),
        vx: (_rng.nextBool() ? 1 : -1) * (0.35 + _rng.nextDouble() * 0.3),
        vy: -0.45,
      );
    } else {
      activeBall!.kick(
        (_rng.nextDouble() - 0.5) * 1.1,
        -0.95 - _rng.nextDouble() * 0.45,
      );
    }
    _happiness = (_happiness + 0.05).clamp(0.0, 1.0);
    emitBurst(
      kind: SpaceParticleKind.sparkle,
      x: activeBall!.x,
      y: activeBall!.y,
      count: 5,
      color: const Color(0xFFE5B84E),
    );
  }

  void dismissBall() {
    activeBall = null;
  }

  /// Steps particles, active food, active ball, and chewing timer.
  void step(double dt, {double tiltX = 0.0, bool isSleeping = false}) {
    if (_chewTimerSec > 0) {
      _chewTimerSec = math.max(0.0, _chewTimerSec - dt);
    }
    if (isSleeping) {
      _energy = (_energy + dt * 0.012).clamp(0.0, 1.0);
    }
    activeFood?.step(dt);
    if (activeBall != null) {
      final bounced = activeBall!.step(dt, tiltX: tiltX);
      if (bounced) {
        emitBurst(
          kind: SpaceParticleKind.dust,
          x: activeBall!.x,
          y: activeBall!.y,
          count: 3,
          color: const Color(0xFFD9C7B0),
        );
      }
    }
    if (cushion.step(dt, tiltX: tiltX)) {
      emitBurst(
        kind: SpaceParticleKind.dust,
        x: cushion.x,
        y: cushion.y,
        count: 3,
        color: const Color(0xFFD9C7B0),
      );
    }
    if (starPillow.step(dt, tiltX: tiltX)) {
      emitBurst(
        kind: SpaceParticleKind.sparkle,
        x: starPillow.x,
        y: starPillow.y,
        count: 3,
        color: const Color(0xFFE5B84E),
      );
    }
    for (final p in particles) {
      p.step(dt);
    }
    particles.removeWhere((p) => p.isDead);
  }

  void emitBurst({
    required SpaceParticleKind kind,
    required double x,
    required double y,
    required int count,
    required Color color,
  }) {
    for (int i = 0; i < count; i++) {
      if (particles.length >= 48) particles.removeAt(0);
      final angle = _rng.nextDouble() * math.pi * 2;
      final speed = 0.08 + _rng.nextDouble() * 0.24;
      particles.add(
        SpaceParticle(
          kind: kind,
          x: (x + (_rng.nextDouble() - 0.5) * 0.06).clamp(0.04, 0.96),
          y: (y + (_rng.nextDouble() - 0.5) * 0.06).clamp(0.04, 0.96),
          vx: math.cos(angle) * speed,
          vy: math.sin(angle) * speed - 0.14,
          color: color,
          size: 8.0 + _rng.nextDouble() * 7.0,
          maxLifeSec: 0.75 + _rng.nextDouble() * 0.65,
        ),
      );
    }
  }

  /// Free-will brain: chooses what ENO feels like doing next in its Space.
  FreeWillDecision decideNextFreeWill({
    required int nowMs,
    required DateTime clock,
    required bool isSleeping,
  }) {
    applyElapsedTime(nowMs, isSleeping: isSleeping);

    // If sleepy and awake, curl up on the cushion (x = 0.22).
    if (!isSleeping && isSleepy && _rng.nextDouble() < 0.45) {
      return const FreeWillDecision(
        action: FreeWillAction.nap,
        targetX: 0.22,
        thought: 'Yawn... gonna curl up on my cushion for a tiny nap.',
        shouldSpeak: true,
      );
    }

    // If a ball is in the room, playfully chase it!
    if (!isSleeping && activeBall != null && _rng.nextDouble() < 0.60) {
      return FreeWillDecision(
        action: FreeWillAction.chaseBall,
        targetX: activeBall!.x,
      );
    }

    // Spontaneous heartfelt thought on a calm organic rhythm (14–24s).
    if (!isSleeping && nowMs >= _nextThoughtAtMs) {
      _nextThoughtAtMs = nowMs + 14000 + _rng.nextInt(10000);
      return FreeWillDecision(
        action: FreeWillAction.speakHeart,
        thought: nextSpontaneousThought(clock),
        shouldSpeak: _spaceVoiceEnabled,
      );
    }

    // Otherwise wander around the room organically.
    if (!isSleeping) {
      final spots = [0.20, 0.36, 0.52, 0.68, 0.80];
      return FreeWillDecision(
        action: FreeWillAction.wander,
        targetX: spots[_rng.nextInt(spots.length)],
      );
    }

    return const FreeWillDecision(action: FreeWillAction.none);
  }

  /// Picks a warm, genuine, in-character thought based on needs & time of day.
  String nextSpontaneousThought(DateTime now) {
    if (isHungry) {
      const hungryThoughts = [
        'My tummy just did a tiny rumble... got any honey?',
        'Thinking about warm ramen right now, not gonna lie.',
        'A crunchy apple or some berries would be awesome.',
      ];
      return hungryThoughts[_thoughtCursor++ % hungryThoughts.length];
    }
    if (isSleepy) {
      const sleepyThoughts = [
        'My eyelids feel cozy and heavy... might nap soon.',
        'That cushion is calling my name.',
      ];
      return sleepyThoughts[_thoughtCursor++ % sleepyThoughts.length];
    }

    final hour = now.hour;
    final pool = <String>[
      if (hour >= 5 && hour < 12) ...[
        'Morning light through this window feels really peaceful.',
        'New day, fresh start! What are we getting into today?',
        'Just stretched my paws—ready for whatever comes up.',
      ] else if (hour >= 12 && hour < 18) ...[
        'Hope your afternoon is going kindly. Remember to sip some water!',
        'I like hanging out here while you go about your day.',
        'Flick the phone up if you wanna toss me—I promise I can stick the landing!',
      ] else if (hour >= 18 && hour < 22) ...[
        'Evening sky looks warm outside. How did today feel?',
        'Winding down is important too. Proud of you for making it through today.',
        'Sometimes the nicest thing is just sitting quietly together.',
      ] else ...[
        'Late-night quiet hours are kind of magical, aren’t they?',
        'Don’t forget to get some good sleep tonight—I’ll watch over the room.',
      ],
      'Hey... just wanted to say I’m really glad we hang out.',
      'Wonder what clouds taste like. Probably marshmallows.',
      'My yellow scarf is extra cozy today.',
      'Wanna play catch with the ball for a minute?',
      'If something is on your mind, you can always tell me.',
      'I was just admiring the little plant in the corner. It’s thriving!',
    ];

    return pool[_thoughtCursor++ % pool.length];
  }

  Map<String, dynamic> toJson() => {
    'fullness': _fullness,
    'happiness': _happiness,
    'energy': _energy,
    'lastUpdatedMs': _lastUpdatedMs,
    'spaceVoiceEnabled': _spaceVoiceEnabled,
    'totalMeals': _totalMeals,
    'totalPats': _totalPats,
    'totalTosses': _totalTosses,
  };

  String encode() => jsonEncode(toJson());

  void loadFromEncoded(String? raw) {
    if (raw == null || raw.isEmpty) return;
    try {
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return;
      _fullness = ((map['fullness'] as num?)?.toDouble() ?? 0.78).clamp(0.0, 1.0);
      _happiness = ((map['happiness'] as num?)?.toDouble() ?? 0.82).clamp(0.0, 1.0);
      _energy = ((map['energy'] as num?)?.toDouble() ?? 0.85).clamp(0.0, 1.0);
      _lastUpdatedMs =
          (map['lastUpdatedMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch;
      _spaceVoiceEnabled = map['spaceVoiceEnabled'] != false;
      _totalMeals = (map['totalMeals'] as num?)?.toInt() ?? 0;
      _totalPats = (map['totalPats'] as num?)?.toInt() ?? 0;
      _totalTosses = (map['totalTosses'] as num?)?.toInt() ?? 0;
      applyElapsedTime(DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
  }
}
