import 'dart:math' as math;
import 'mascot_types.dart';

/// Output of a single fused motion processing step.
class MotionUpdate {
  const MotionUpdate({
    required this.classification,
    required this.gravityX,
    required this.gravityY,
    required this.gravityZ,
    required this.linearMagnitude,
    required this.tiltX,
    required this.tiltY,
    required this.intensity,
    required this.direction,
    required this.orientationDegrees,
    this.shakeTriggered = false,
    this.joltTriggered = false,
    this.rotatedTriggered = false,
    this.tossUpTriggered = false,
    this.tossIntensity = 0.0,
    this.gyroPitchRate = 0.0,
  });

  final MotionClassification classification;
  final double gravityX;
  final double gravityY;
  final double gravityZ;
  final double linearMagnitude;
  final double tiltX;
  final double tiltY;
  final double intensity;
  final String direction;
  final int orientationDegrees;
  final bool shakeTriggered;
  final bool joltTriggered;
  final bool rotatedTriggered;
  final bool tossUpTriggered;
  final double tossIntensity;
  final double gyroPitchRate;
}

/// On-device sensor fusion and motion classifier.
///
/// Separates gravity from translational acceleration using a time-constant
/// low-pass filter, normalizes portrait/landscape coordinates, filters out
/// ordinary walking and sensor noise, and enforces shake cooldowns.
class MascotMotionClassifier {
  MascotMotionClassifier({
    this.shakeCooldownMs = 2200,
    this.joltCooldownMs = 1400,
    this.tossCooldownMs = 950,
  });

  final int shakeCooldownMs;
  final int joltCooldownMs;
  final int tossCooldownMs;

  double _gravX = 0.0;
  double _gravY = 9.81;
  double _gravZ = 0.0;
  bool _initialized = false;
  int _lastTimestampMs = 0;
  int _lastOrientation = 0;
  int _lastShakeMs = -100000;
  int _lastJoltMs = -100000;
  int _lastTossMs = -100000;

  // Rolling peak timestamps + signs for deliberate shake verification.
  final List<({int ts, int sign, double mag})> _shakePeaks = [];

  double get gravityX => _gravX;
  double get gravityY => _gravY;
  double get gravityZ => _gravZ;

  void reset() {
    _gravX = 0.0;
    _gravY = 9.81;
    _gravZ = 0.0;
    _initialized = false;
    _lastTimestampMs = 0;
    _shakePeaks.clear();
  }

  /// Processes a single [SensorSample] using [sensitivity] in [0.1, 1.0].
  MotionUpdate process(SensorSample sample, {double sensitivity = 0.6}) {
    if (!sample.hasAccelerometer) {
      return MotionUpdate(
        classification: MotionClassification.still,
        gravityX: 0.0,
        gravityY: 9.81,
        gravityZ: 0.0,
        linearMagnitude: 0.0,
        tiltX: 0.0,
        tiltY: 0.0,
        intensity: 0.0,
        direction: 'none',
        orientationDegrees: sample.orientationDegrees,
      );
    }

    final dtMs = _initialized
        ? (sample.timestampMs - _lastTimestampMs).clamp(5, 250)
        : 40;
    _lastTimestampMs = sample.timestampMs;

    // 1. Update gravity estimate (prefer OS fused gravity vector if provided).
    if (sample.gravX != null && sample.gravY != null && sample.gravZ != null) {
      _gravX = sample.gravX!;
      _gravY = sample.gravY!;
      _gravZ = sample.gravZ!;
      _initialized = true;
    } else if (!_initialized) {
      _gravX = sample.ax;
      _gravY = sample.ay;
      _gravZ = sample.az;
      _initialized = true;
    } else {
      // Time-constant low-pass filter (~0.22s tau) separates gravity smoothly.
      const tau = 0.22;
      final dt = dtMs / 1000.0;
      final alpha = tau / (tau + dt);
      _gravX = alpha * _gravX + (1.0 - alpha) * sample.ax;
      _gravY = alpha * _gravY + (1.0 - alpha) * sample.ay;
      _gravZ = alpha * _gravZ + (1.0 - alpha) * sample.az;
    }

    // 2. Linear acceleration (gravity removed).
    final linX = sample.ax - _gravX;
    final linY = sample.ay - _gravY;
    final linZ = sample.az - _gravZ;
    final linMag = math.sqrt(linX * linX + linY * linY + linZ * linZ);

    // 3. Normalize gravity into screen-aligned X (right+) and Y (down+).
    final (screenGx, screenGy) = _normalizeToScreen(
      _gravX,
      _gravY,
      sample.orientationDegrees,
    );
    final tiltX = (screenGx / 9.81).clamp(-1.0, 1.0);
    final tiltY = (screenGy / 9.81).clamp(-1.0, 1.0);

    // 4. Orientation rotation detection.
    final rotated =
        _lastOrientation != sample.orientationDegrees &&
        (sample.orientationDegrees - _lastOrientation).abs() >= 90;
    _lastOrientation = sample.orientationDegrees;

    // 5. Deliberate shake detection (requires reversals, ignores walking/noise).
    // Sensitivity 0.6 -> ~11.8 m/s^2 peak threshold; 1.0 -> ~8.5; 0.1 -> ~16.5.
    final clampedSens = sensitivity.clamp(0.1, 1.0);
    final shakeThreshold = 17.4 - (clampedSens * 8.9);
    final joltThreshold = shakeThreshold * 0.72;
    final gyroMag = sample.hasGyroscope
        ? math.sqrt(
            sample.gx * sample.gx +
                sample.gy * sample.gy +
                sample.gz * sample.gz,
          )
        : 0.0;

    // Prune stale peaks older than 650 ms.
    _shakePeaks.removeWhere((p) => sample.timestampMs - p.ts > 650);

    final dominantAxis = linX.abs() >= linY.abs() ? linX : linY;
    final sign = dominantAxis >= 0 ? 1 : -1;
    if (linMag >= shakeThreshold) {
      if (_shakePeaks.isEmpty ||
          _shakePeaks.last.sign != sign ||
          sample.timestampMs - _shakePeaks.last.ts >= 110) {
        _shakePeaks.add((ts: sample.timestampMs, sign: sign, mag: linMag));
      }
    }

    var shakeTriggered = false;
    var joltTriggered = false;

    // Require at least 2 alternating peaks (reversal) for a deliberate shake.
    if (_shakePeaks.length >= 2) {
      var reversals = 0;
      for (var i = 1; i < _shakePeaks.length; i++) {
        if (_shakePeaks[i].sign != _shakePeaks[i - 1].sign) {
          reversals++;
        }
      }
      if (reversals >= 1 &&
          sample.timestampMs - _lastShakeMs >= shakeCooldownMs) {
        shakeTriggered = true;
        _lastShakeMs = sample.timestampMs;
        _shakePeaks.clear();
      }
    }

    // 5b. Upward toss detection using vertical linear acceleration + gyroscope pitch.
    // Flicking the phone upward or pitching it briskly launches ENO into the air!
    final (screenLinX, screenLinY) = _normalizeToScreen(
      linX,
      linY,
      sample.orientationDegrees,
    );
    final gyroPitch = sample.hasGyroscope ? sample.gx : 0.0;
    final verticalFlick = screenLinY.abs() >= (7.4 - clampedSens * 2.8) &&
        screenLinY.abs() > screenLinX.abs() * 1.15;
    final gyroUpFlick = sample.hasGyroscope &&
        gyroPitch.abs() >= (4.6 - clampedSens * 1.6) &&
        linMag >= 2.2;
    var tossUpTriggered = false;
    var tossIntensity = 0.0;
    if (!shakeTriggered &&
        (verticalFlick || gyroUpFlick) &&
        sample.timestampMs - _lastTossMs >= tossCooldownMs) {
      tossUpTriggered = true;
      _lastTossMs = sample.timestampMs;
      final accelPart = (screenLinY.abs() / 13.0).clamp(0.0, 1.0);
      final gyroPart = (gyroPitch.abs() / 7.5).clamp(0.0, 1.0);
      tossIntensity = math.max(accelPart, gyroPart).clamp(0.45, 1.0);
    }

    // Sudden single jolt (strong acceleration or fast gyro snap without full shake).
    if (!shakeTriggered &&
        !tossUpTriggered &&
        (linMag >= joltThreshold && linMag < shakeThreshold ||
            gyroMag >= (6.5 - clampedSens * 2.2)) &&
        sample.timestampMs - _lastJoltMs >= joltCooldownMs &&
        sample.timestampMs - _lastShakeMs >= 900) {
      // Ignore rhythmic low-amplitude walking (< 5.5 m/s^2).
      if (linMag >= 6.0 || gyroMag >= 4.5) {
        joltTriggered = true;
        _lastJoltMs = sample.timestampMs;
      }
    }

    // 6. Classify motion state.
    MotionClassification classification;
    String direction = 'center';
    double intensity = 0.0;

    if (shakeTriggered) {
      classification = MotionClassification.deliberateShake;
      intensity = ((linMag - shakeThreshold * 0.5) / 14.0).clamp(0.35, 1.0);
      direction = sign >= 0 ? 'right' : 'left';
    } else if (rotated) {
      classification = MotionClassification.rotated;
      intensity = 0.5;
      direction = '${sample.orientationDegrees}deg';
    } else if (joltTriggered) {
      classification = MotionClassification.suddenJolt;
      intensity = (linMag / 16.0).clamp(0.25, 0.85);
      direction = dominantAxis >= 0 ? 'right' : 'left';
    } else if (tiltX.abs() >= 0.24) {
      classification = tiltX < 0
          ? MotionClassification.tiltedLeft
          : MotionClassification.tiltedRight;
      intensity = ((tiltX.abs() - 0.20) / 0.70).clamp(0.1, 1.0);
      direction = tiltX < 0 ? 'left' : 'right';
    } else if (tiltY.abs() < 0.55 && _gravZ.abs() > 6.5) {
      classification = _gravZ > 0
          ? MotionClassification.tiltedBack
          : MotionClassification.tiltedForward;
      intensity = (_gravZ.abs() / 9.81).clamp(0.1, 0.8);
      direction = _gravZ > 0 ? 'back' : 'forward';
    } else if (linMag >= 1.4) {
      classification = MotionClassification.ordinaryMovement;
      intensity = (linMag / 10.0).clamp(0.05, 0.45);
      direction = 'ambient';
    } else {
      classification = MotionClassification.still;
      intensity = 0.0;
      direction = 'none';
    }

    return MotionUpdate(
      classification: classification,
      gravityX: screenGx,
      gravityY: screenGy,
      gravityZ: _gravZ,
      linearMagnitude: linMag,
      tiltX: tiltX,
      tiltY: tiltY,
      intensity: intensity,
      direction: direction,
      orientationDegrees: sample.orientationDegrees,
      shakeTriggered: shakeTriggered,
      joltTriggered: joltTriggered,
      rotatedTriggered: rotated,
      tossUpTriggered: tossUpTriggered,
      tossIntensity: tossIntensity,
      gyroPitchRate: gyroPitch,
    );
  }

  /// Maps device gravity vector into screen coordinates:
  /// +X points right on screen, +Y points down on screen.
  (double, double) _normalizeToScreen(double gx, double gy, int orientation) {
    // On Android/iOS portrait upright: gx ~ 0, gy ~ +9.81 (down).
    // Tilting phone right makes screen-right gravity positive.
    return switch (orientation % 360) {
      90 => (gy, -gx),
      180 => (-gx, -gy),
      270 => (-gy, gx),
      _ => (-gx, gy),
    };
  }
}
