import 'dart:math' as math;

/// Result of a single 2D physics simulation step.
class PhysicsStepResult {
  const PhysicsStepResult({
    required this.hitBoundary,
    required this.boundaryEdge,
    required this.landed,
    required this.speed,
  });

  final bool hitBoundary;
  final String boundaryEdge;
  final bool landed;
  final double speed;
}

/// Lightweight 2D physics body for ENO inside normalized [0..1] world bounds.
///
/// Supports tilt-driven gravity, friction, inertia, bounded impulses,
/// wall/floor collision with gentle restitution, stable landing, and drag/drop.
class MascotPhysicsBody {
  MascotPhysicsBody({
    this.x = 0.5,
    this.y = 0.84,
    this.minX = 0.12,
    this.maxX = 0.88,
    this.minY = 0.16,
    this.maxY = 0.86,
  });

  double x;
  double y;
  double vx = 0.0;
  double vy = 0.0;
  double ax = 0.0;
  double ay = 0.0;

  final double minX;
  final double maxX;
  final double minY;
  final double maxY;

  double leanRad = 0.0;
  double spinRad = 0.0;
  double angularVel = 0.0;
  double squashX = 1.0;
  double squashY = 1.0;
  bool facingRight = true;
  bool onGround = true;
  bool isDragging = false;
  String? bracingEdge;

  /// Resets position safely without carrying stale velocities.
  void resetPosition({double? toX, double? toY}) {
    x = (toX ?? 0.5).clamp(minX, maxX);
    y = (toY ?? maxY).clamp(minY, maxY);
    vx = 0.0;
    vy = 0.0;
    ax = 0.0;
    ay = 0.0;
    leanRad = 0.0;
    spinRad = 0.0;
    angularVel = 0.0;
    squashX = 1.0;
    squashY = 1.0;
    onGround = (maxY - y).abs() < 0.02;
    isDragging = false;
    bracingEdge = null;
  }

  /// Launches ENO upward with joyful stretch + optional playful flip spin!
  void launchToss({double strength = 0.85, double lateralBias = 0.0}) {
    if (isDragging) return;
    final clamped = strength.clamp(0.35, 1.0);
    vy = -(1.25 + clamped * 0.72);
    vx = (vx * 0.4 + lateralBias * 0.65).clamp(-1.4, 1.4);
    onGround = false;
    // Springy vertical launch stretch!
    squashX = 0.80;
    squashY = 1.24;
    if (clamped >= 0.72) {
      angularVel = (facingRight ? 1.0 : -1.0) * (5.2 + clamped * 3.0);
    }
  }

  /// Triggers a quick responsive squash-bounce (e.g., on pat, chew, or happy hop).
  void triggerSquashPulse({double sx = 1.18, double sy = 0.84}) {
    squashX = sx.clamp(0.72, 1.32);
    squashY = sy.clamp(0.72, 1.32);
  }

  /// Applies a bounded velocity impulse (e.g., shake, jolt, or jump).
  void applyImpulse(double ix, double iy) {
    if (isDragging) return;
    vx = (vx + ix).clamp(-1.8, 1.8);
    vy = (vy + iy).clamp(-1.9, 1.9);
    if (iy < -0.15) onGround = false;
  }

  void startDrag(double nx, double ny) {
    isDragging = true;
    onGround = false;
    bracingEdge = null;
    vx = 0.0;
    vy = 0.0;
    x = nx.clamp(minX, maxX);
    y = ny.clamp(minY, maxY);
  }

  void updateDrag(double nx, double ny) {
    if (!isDragging) return;
    final clampedX = nx.clamp(minX, maxX);
    final clampedY = ny.clamp(minY, maxY);
    final dx = clampedX - x;
    if (dx.abs() > 0.004) facingRight = dx > 0;
    leanRad = (dx * 6.0).clamp(-0.32, 0.32);
    x = clampedX;
    y = clampedY;
  }

  void endDrag({double releaseVx = 0.0, double releaseVy = 0.0}) {
    if (!isDragging) return;
    isDragging = false;
    vx = releaseVx.clamp(-1.1, 1.1);
    vy = releaseVy.clamp(-1.1, 1.1);
  }

  /// Advances the 2D physics simulation by [dtSeconds] (clamped for stability).
  PhysicsStepResult step({
    required double dtSeconds,
    required double tiltX,
    required double tiltY,
    bool tiltPhysicsEnabled = true,
    double? walkTargetX,
  }) {
    final dt = dtSeconds.clamp(0.008, 0.05);
    if (isDragging) {
      return const PhysicsStepResult(
        hitBoundary: false,
        boundaryEdge: 'none',
        landed: false,
        speed: 0.0,
      );
    }

    final wasOnGround = onGround;
    bracingEdge = null;

    // 1. Virtual gravity (always pulls down gently; tilt adds lateral slide force).
    const baseGravity = 2.6;
    final effectiveTiltX = tiltPhysicsEnabled && tiltX.abs() >= 0.22
        ? tiltX
        : 0.0;
    ax = effectiveTiltX * 1.85;
    ay = baseGravity * (0.75 + 0.25 * tiltY.abs().clamp(0.0, 1.0));

    // Optional autonomous walking steering when on ground and not strongly tilted.
    if (walkTargetX != null && onGround && effectiveTiltX.abs() < 0.35) {
      final dx = walkTargetX.clamp(minX, maxX) - x;
      if (dx.abs() > 0.015) {
        final desiredVx = dx.sign * 0.22;
        ax += (desiredVx - vx) * 6.0;
        facingRight = dx > 0;
      }
    }

    // 2. Integrate velocity with damping/friction.
    vx = (vx + ax * dt).clamp(-1.9, 1.9);
    vy = (vy + ay * dt).clamp(-2.0, 2.2);

    if (onGround) {
      // Ground friction damps horizontal sliding smoothly.
      final friction = effectiveTiltX.abs() > 0.35 ? 0.92 : 0.82;
      vx *= math.pow(friction, dt * 60.0).toDouble();
      if (vx.abs() < 0.005 && effectiveTiltX.abs() < 0.22) vx = 0.0;
    } else {
      // Gentle air drag.
      vx *= math.pow(0.985, dt * 60.0).toDouble();
    }

    // 3. Integrate position.
    x += vx * dt;
    y += vy * dt;

    // 4. Boundary collisions & restitution.
    var hitBoundary = false;
    var boundaryEdge = 'none';
    const restitution = 0.28;

    if (x <= minX) {
      x = minX;
      if (vx < -0.18 || effectiveTiltX < -0.35) {
        hitBoundary = true;
        boundaryEdge = 'left';
        bracingEdge = 'left';
      }
      vx = vx.abs() > 0.22 ? -vx * restitution : 0.0;
    } else if (x >= maxX) {
      x = maxX;
      if (vx > 0.18 || effectiveTiltX > 0.35) {
        hitBoundary = true;
        boundaryEdge = 'right';
        bracingEdge = 'right';
      }
      vx = vx.abs() > 0.22 ? -vx * restitution : 0.0;
    }

    if (y <= minY) {
      y = minY;
      vy = vy.abs() > 0.2 ? -vy * restitution : 0.0;
      hitBoundary = true;
      boundaryEdge = 'top';
    }

    var landed = false;
    if (y >= maxY) {
      y = maxY;
      if (!wasOnGround && vy > 0.30) {
        landed = true;
        // Responsive landing squash proportional to impact speed!
        final impact = (vy / 1.8).clamp(0.15, 1.0);
        squashX = 1.0 + impact * 0.24;
        squashY = 1.0 - impact * 0.22;
      }
      if (vy > 0.65) {
        // Playful elastic bounce on drop/toss landing, then settle cleanly.
        vy = -vy * 0.28;
        onGround = false;
      } else {
        vy = 0.0;
        onGround = true;
      }
    } else {
      onGround = false;
    }

    // 5. Visual lean, airborne spin, squash-and-stretch spring recovery.
    if (vx.abs() > 0.04) facingRight = vx > 0;
    final targetLean = (effectiveTiltX * 0.26 + vx * 0.18).clamp(-0.34, 0.34);
    leanRad += (targetLean - leanRad) * (dt * 10.0).clamp(0.0, 1.0);

    if (!onGround) {
      spinRad += angularVel * dt;
      angularVel *= math.pow(0.96, dt * 60.0).toDouble();
    } else {
      // Smoothly unwind spin upright on landing.
      angularVel = 0.0;
      spinRad *= math.pow(0.75, dt * 60.0).toDouble();
      if (spinRad.abs() < 0.01) spinRad = 0.0;
    }

    // Spring squash/stretch back toward (1.0, 1.0).
    final springAlpha = (dt * 11.0).clamp(0.0, 1.0);
    squashX += (1.0 - squashX) * springAlpha;
    squashY += (1.0 - squashY) * springAlpha;

    final speed = math.sqrt(vx * vx + vy * vy);
    return PhysicsStepResult(
      hitBoundary: hitBoundary,
      boundaryEdge: boundaryEdge,
      landed: landed,
      speed: speed,
    );
  }
}
