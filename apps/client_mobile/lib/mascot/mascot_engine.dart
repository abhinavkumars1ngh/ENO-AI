import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_tts/flutter_tts.dart';
import '../bear.dart';
import '../eno_voice.dart';
import 'mascot_dialogue.dart';
import 'mascot_motion.dart';
import 'mascot_pet_life.dart';
import 'mascot_physics.dart';
import 'mascot_state_machine.dart';
import 'mascot_types.dart';

/// Central Living Mascot Engine serving as the single authority for ENO's
/// character state, sensor fusion, 2D physics, lip-sync, and platform sync.
class MascotEngine extends ChangeNotifier {
  MascotEngine._();

  static final MascotEngine instance = MascotEngine._();

  static const _sensorEventChannel = EventChannel('local.eno/mascot_sensors');
  static const _bridgeChannel = MethodChannel('local.eno/mascot_bridge');
  static const _settingsStorageKey = 'eno.mascot.settings.v1';
  static const _petLifeStorageKey = 'eno.mascot.petlife.v1';
  static const _storage = FlutterSecureStorage();

  final MascotMotionClassifier motion = MascotMotionClassifier();
  final MascotPhysicsBody physics = MascotPhysicsBody();
  final MascotStateMachine stateMachine = MascotStateMachine();
  final MascotReactionEngine reactions = MascotReactionEngine();
  final MascotPetLife petLife = MascotPetLife();
  final FlutterTts _localTts = FlutterTts();

  MascotSettings _settings = const MascotSettings();
  MotionUpdate _lastMotion = const MotionUpdate(
    classification: MotionClassification.still,
    gravityX: 0.0,
    gravityY: 9.81,
    gravityZ: 0.0,
    linearMagnitude: 0.0,
    tiltX: 0.0,
    tiltY: 0.0,
    intensity: 0.0,
    direction: 'none',
    orientationDegrees: 0,
  );

  StreamSubscription<dynamic>? _sensorSub;
  Timer? _tickTimer;
  Timer? _autonomousTimer;
  int _bubbleExpiresAtMs = 0;

  bool _initialized = false;
  bool _appActive = true;
  bool _spaceActive = false;
  bool _sensorStreamActive = false;
  bool _overlayActive = false;
  bool _userSpeaking = false;
  bool _assistantSpeaking = false;
  String _conversationState = 'idle';
  String _persona = 'Lewis';
  String? _bubbleText;
  double _mouthOpenness = 0.0; // 0.0 closed, 0.5 half, 1.0 open
  bool _isBlinking = false;
  int _nextBlinkAtMs = 0;
  int _blinkEndsAtMs = 0;
  int _pettedUntilMs = 0;
  double _gazeX = 0.0; // -1.0 left .. 1.0 right (touch/spontaneous look)
  double _gazeY = 0.0; // -1.0 up .. 1.0 down
  double _headTiltRad = 0.0;
  double _breathPhase = 0.0;
  double? _walkTargetX;
  int _eventCounter = 0;
  int _interactionCount = 0;
  int _lastTickMs = 0;
  int _sensorSamplesThisSec = 0;
  int _sensorHz = 0;
  int _lastHzCheckMs = 0;
  int _activeFps = 0;
  final math.Random _rng = math.Random();

  MascotSettings get settings => _settings;
  MascotState get state => stateMachine.state;
  BearPose get pose => stateMachine.toBearPose();
  MotionUpdate get lastMotion => _lastMotion;
  String? get bubbleText => _bubbleText;
  double get mouthOpenness => _assistantSpeaking ? _mouthOpenness : 0.0;
  bool get isBlinking => _isBlinking;
  bool get isBeingPetted => _nowMs < _pettedUntilMs;
  double get gazeX => _gazeX;
  double get gazeY => _gazeY;
  double get headTiltRad => _headTiltRad;
  double get breathPhase => _breathPhase;
  bool get sensorStreamActive => _sensorStreamActive;
  bool get overlayActive => _overlayActive;
  bool get assistantSpeaking => _assistantSpeaking;
  bool get userSpeaking => _userSpeaking;
  int get sensorHz => _sensorHz;
  int get activeFps => _activeFps;
  String get conversationState => _conversationState;

  int get _nowMs => DateTime.now().millisecondsSinceEpoch;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final raw = await _storage.read(key: _settingsStorageKey);
      _settings = MascotSettings.decode(raw);
      physics.resetPosition(toX: _settings.homeX, toY: _settings.homeY);
      final petRaw = await _storage.read(key: _petLifeStorageKey);
      petLife.loadFromEncoded(petRaw);
    } catch (_) {}

    // Respect system Reduce Motion on iOS if enabled.
    try {
      final sysReduced = await _bridgeChannel.invokeMethod<bool>(
        'isReduceMotionEnabled',
      );
      if (sysReduced == true && !_settings.reducedMotion) {
        _settings = _settings.copyWith(reducedMotion: true);
      }
    } catch (_) {}

    _startSimulationLoop();
    _syncSensorSubscription();
    unawaited(_syncPlatformSnapshot());
    notifyListeners();
  }

  void setAppLifecycleActive(bool active) {
    if (_appActive == active) return;
    _appActive = active;
    if (!active) {
      // Pause sensors and clear transient velocities on background.
      _stopSensorSubscription();
      _tickTimer?.cancel();
      _tickTimer = null;
      _autonomousTimer?.cancel();
      _autonomousTimer = null;
      _bubbleExpiresAtMs = 0;
      _mouthOpenness = 0.0;
      unawaited(_syncPlatformSnapshot());
    } else {
      _lastTickMs = _nowMs;
      _startSimulationLoop();
      _syncSensorSubscription();
    }
    notifyListeners();
  }

  /// Marks whether ENO's Space interactive room is currently on screen.
  /// When active, ENO's free-will thoughts, ball/food physics, and gyro toss
  /// run at full responsiveness.
  void setSpaceActive(bool active) {
    if (_spaceActive == active) return;
    _spaceActive = active;
    if (active) {
      petLife.applyElapsedTime(_nowMs, isSleeping: state == MascotState.sleeping);
      _startSimulationLoop();
      _syncSensorSubscription();
    } else {
      unawaited(_persistPetLife());
    }
    notifyListeners();
  }

  Future<void> _persistPetLife() async {
    try {
      await _storage.write(key: _petLifeStorageKey, value: petLife.encode());
    } catch (_) {}
  }

  /// Drops food into ENO's Space; ENO spots it, walks over, and eats it!
  void feedBear(BearFood food, {double? dropX}) {
    if (!_settings.enabled) return;
    petLife.dropFood(food, x: dropX);
    if (state == MascotState.sleeping) {
      stateMachine.transitionTo(
        MascotState.waking,
        nowMs: _nowMs,
        durationMs: 700,
        nextOnExpiry: MascotState.walking,
        force: true,
      );
    }
    _walkTargetX = petLife.activeFood?.x;
    if (!stateMachine.isAssistantBusy) {
      stateMachine.transitionTo(
        MascotState.walking,
        nowMs: _nowMs,
        durationMs: 4000,
        nextOnExpiry: MascotState.idle,
        force: true,
      );
    }
    _showBubble('Ooh, ${food.label.toLowerCase()}! Coming right over!');
    if (_settings.hapticsEnabled) unawaited(HapticFeedback.selectionClick());
    unawaited(_persistPetLife());
    notifyListeners();
  }

  /// Gives ENO a warm pat/pet with hearts, squash bounce, and affectionate line.
  void patBear({double? normalizedX, double? normalizedY}) {
    if (!_settings.enabled) return;
    _interactionCount++;
    _pettedUntilMs = _nowMs + 1900;
    if (normalizedX != null) {
      physics.facingRight = normalizedX >= physics.x;
      _gazeX = ((normalizedX - 0.5) * 2.0).clamp(-1.0, 1.0);
    }
    if (normalizedY != null) {
      _gazeY = ((normalizedY - 0.5) * 2.0).clamp(-1.0, 1.0);
    }
    physics.triggerSquashPulse(sx: 1.18, sy: 0.84);
    final line = petLife.recordPat(physics.x, physics.y);
    if (!stateMachine.isAssistantBusy) {
      stateMachine.transitionTo(
        MascotState.celebrating,
        nowMs: _nowMs,
        durationMs: 1300,
        nextOnExpiry: MascotState.idle,
      );
    }
    _showBubble(line);
    if (_settings.hapticsEnabled) unawaited(HapticFeedback.lightImpact());
    unawaited(_persistPetLife());
    notifyListeners();
  }

  /// Launches ENO sky-high with stretch, spin, star particles, and joyful voice!
  void tossBear({double strength = 0.85, double lateralBias = 0.0, bool speak = true}) {
    if (!_settings.enabled) return;
    _walkTargetX = null;
    physics.launchToss(strength: strength, lateralBias: lateralBias);
    final line = petLife.recordToss(physics.x, physics.y, intensity: strength);
    if (!stateMachine.isAssistantBusy) {
      stateMachine.transitionTo(
        MascotState.celebrating,
        nowMs: _nowMs,
        durationMs: 1350,
        nextOnExpiry: MascotState.recovering,
        force: true,
      );
    }
    _showBubble(line);
    if (_settings.hapticsEnabled) unawaited(HapticFeedback.mediumImpact());
    if (speak &&
        _spaceActive &&
        petLife.spaceVoiceEnabled &&
        !_settings.isQuietAt(DateTime.now())) {
      unawaited(_speakShortLocalReaction(line));
    }
    unawaited(_persistPetLife());
    notifyListeners();
  }

  /// Spawns or bounces the interactive play ball in ENO's Space.
  void playWithBall({double? fromX, double? fromY}) {
    if (!_settings.enabled) return;
    petLife.spawnOrKickBall(fromX: fromX, fromY: fromY);
    _walkTargetX = petLife.activeBall?.x;
    if (!stateMachine.isAssistantBusy) {
      stateMachine.transitionTo(
        MascotState.running,
        nowMs: _nowMs,
        durationMs: 2600,
        nextOnExpiry: MascotState.idle,
        force: true,
      );
    }
    _showBubble('Got my eye on the ball!');
    if (_settings.hapticsEnabled) unawaited(HapticFeedback.lightImpact());
    unawaited(_persistPetLife());
    notifyListeners();
  }

  /// Tucks ENO onto the cozy cushion for a nap or gently wakes it up.
  void toggleNap() {
    if (!_settings.enabled || stateMachine.isAssistantBusy) return;
    if (state == MascotState.sleeping) {
      stateMachine.transitionTo(
        MascotState.waking,
        nowMs: _nowMs,
        durationMs: 1200,
        nextOnExpiry: MascotState.idle,
        force: true,
      );
      physics.triggerSquashPulse(sx: 0.90, sy: 1.12);
      _showBubble('Mmm... good nap! What’s up?');
    } else {
      _walkTargetX = 0.22;
      stateMachine.transitionTo(
        MascotState.sleeping,
        nowMs: _nowMs,
        force: true,
      );
      petLife.emitBurst(
        kind: SpaceParticleKind.zzz,
        x: physics.x,
        y: physics.y - 0.1,
        count: 3,
        color: const Color(0xFFE5B84E),
      );
      _showBubble('Curling up for a little snooze...');
    }
    if (_settings.hapticsEnabled) unawaited(HapticFeedback.selectionClick());
    notifyListeners();
  }

  /// Toggles whether ENO speaks its spontaneous free-will thoughts aloud in Space.
  void toggleSpaceVoice() {
    petLife.setSpaceVoiceEnabled(!petLife.spaceVoiceEnabled);
    unawaited(_persistPetLife());
    notifyListeners();
  }

  /// Prompts ENO to share a spontaneous heartfelt thought right now.
  void speakHeartNow() {
    if (!_settings.enabled || stateMachine.isAssistantBusy) return;
    final thought = petLife.nextSpontaneousThought(DateTime.now());
    _showBubble(thought, durationMs: 5600);
    petLife.emitBurst(
      kind: SpaceParticleKind.sparkle,
      x: physics.x,
      y: physics.y - 0.08,
      count: 4,
      color: const Color(0xFFE5B84E),
    );
    if (petLife.spaceVoiceEnabled && !_settings.isQuietAt(DateTime.now())) {
      unawaited(_speakShortLocalReaction(thought));
    }
    notifyListeners();
  }

  void toggleLamp() {
    petLife.lampOn = !petLife.lampOn;
    if (_settings.hapticsEnabled) unawaited(HapticFeedback.selectionClick());
    _showBubble(
      petLife.lampOn ? 'Cozy warm light is back on!' : 'Nice and dim... super relaxing.',
      durationMs: 3200,
    );
    notifyListeners();
  }

  /// Starts grabbing & lifting an interactive room object ('food', 'ball', 'cushion', 'star_pillow').
  void startGrabObject(String id, double nx, double ny) {
    if (_settings.hapticsEnabled) unawaited(HapticFeedback.mediumImpact());
    switch (id) {
      case 'food':
        petLife.activeFood?.startDrag(nx, ny);
      case 'ball':
        petLife.activeBall?.startDrag(nx, ny);
      case 'cushion':
        petLife.cushion.startDrag(nx, ny);
      case 'star_pillow':
        petLife.starPillow.startDrag(nx, ny);
    }
    notifyListeners();
  }

  void updateGrabObject(String id, double nx, double ny) {
    switch (id) {
      case 'food':
        petLife.activeFood?.updateDrag(nx, ny);
        // ENO gazes excitedly at food you dangle in the air!
        _gazeX = ((nx - physics.x) * 2.5).clamp(-1.0, 1.0);
        _gazeY = ((ny - physics.y) * 2.5).clamp(-1.0, 1.0);
        physics.facingRight = nx >= physics.x;
      case 'ball':
        petLife.activeBall?.updateDrag(nx, ny);
        _gazeX = ((nx - physics.x) * 2.5).clamp(-1.0, 1.0);
        _gazeY = ((ny - physics.y) * 2.5).clamp(-1.0, 1.0);
        physics.facingRight = nx >= physics.x;
      case 'cushion':
        petLife.cushion.updateDrag(nx, ny);
      case 'star_pillow':
        petLife.starPillow.updateDrag(nx, ny);
    }
    notifyListeners();
  }

  void endGrabObject(
    String id, {
    double releaseVx = 0.0,
    double releaseVy = 0.0,
  }) {
    switch (id) {
      case 'food':
        petLife.activeFood?.endDrag(releaseVx: releaseVx, releaseVy: releaseVy);
      case 'ball':
        petLife.activeBall?.endDrag(releaseVx: releaseVx, releaseVy: releaseVy);
      case 'cushion':
        petLife.cushion.endDrag(releaseVx: releaseVx, releaseVy: releaseVy);
      case 'star_pillow':
        petLife.starPillow.endDrag(releaseVx: releaseVx, releaseVy: releaseVy);
    }
    if (_settings.hapticsEnabled) unawaited(HapticFeedback.lightImpact());
    notifyListeners();
  }

  void setPersona(String persona) {
    _persona = persona;
  }

  Future<void> updateSettings(MascotSettings next) async {
    final prevSensors = _settings.sensorsActive;
    final prevInterval = _settings.sensorIntervalMs;
    _settings = next;
    try {
      await _storage.write(key: _settingsStorageKey, value: next.encode());
    } catch (_) {}

    if (prevSensors != next.sensorsActive ||
        prevInterval != next.sensorIntervalMs) {
      _syncSensorSubscription();
    }
    _startSimulationLoop();
    unawaited(_syncPlatformSnapshot());
    notifyListeners();
  }

  Future<void> resetPosition() async {
    physics.resetPosition(toX: 0.5, toY: 0.84);
    await updateSettings(_settings.copyWith(homeX: 0.5, homeY: 0.84));
  }

  // ---------------------------------------------------------------- Sensors

  void _syncSensorSubscription() {
    if (!_appActive || !_settings.sensorsActive) {
      _stopSensorSubscription();
      return;
    }
    _stopSensorSubscription();
    final intervalMs = _settings.sensorIntervalMs;
    if (intervalMs <= 0) return;

    try {
      _sensorSub = _sensorEventChannel
          .receiveBroadcastStream({'intervalMs': intervalMs})
          .listen(
            (dynamic event) {
              if (event is Map) {
                ingestSensorSample(SensorSample.fromMap(event));
              }
            },
            onError: (_) {
              _sensorStreamActive = false;
              notifyListeners();
            },
          );
      _sensorStreamActive = true;
    } catch (_) {
      _sensorStreamActive = false;
    }
  }

  void _stopSensorSubscription() {
    _sensorSub?.cancel();
    _sensorSub = null;
    _sensorStreamActive = false;
    _sensorHz = 0;
  }

  /// Processes a real or simulated [SensorSample] through fusion, physics,
  /// state machine, and reaction engine.
  void ingestSensorSample(SensorSample sample) {
    if (!_settings.enabled || !_settings.motionReactionsEnabled) return;

    _sensorSamplesThisSec++;
    if (sample.timestampMs - _lastHzCheckMs >= 1000) {
      _sensorHz = _sensorSamplesThisSec;
      _sensorSamplesThisSec = 0;
      _lastHzCheckMs = sample.timestampMs;
    }

    final update = motion.process(
      sample,
      sensitivity: _settings.motionSensitivity,
    );
    _lastMotion = update;

    if (_settings.reducedMotion) {
      notifyListeners();
      return;
    }

    if (update.tossUpTriggered && _settings.shakeReactionsEnabled) {
      tossBear(
        strength: update.tossIntensity,
        lateralBias: update.tiltX * 0.65,
        speak: _spaceActive,
      );
      // Also bounce the play ball if it's in the room!
      petLife.activeBall?.kick(update.tiltX * 0.7, -1.2 * update.tossIntensity);
      return;
    }

    if (update.shakeTriggered && _settings.shakeReactionsEnabled) {
      final dirSign = update.direction == 'left' ? -1.0 : 1.0;
      physics.applyImpulse(dirSign * (0.85 * update.intensity + 0.3), -0.65);
      _handleTransitionAndEvent(
        targetState: MascotState.stumbling,
        durationMs: 1350,
        nextOnExpiry: MascotState.recovering,
        eventType: MascotEventType.deviceShaken,
        source: 'motion_classifier',
        intensity: update.intensity,
        direction: update.direction,
        speechAllowed: true,
      );
      return;
    }

    if (update.rotatedTriggered) {
      _emitEvent(
        eventType: MascotEventType.deviceRotated,
        source: 'motion_classifier',
        intensity: update.intensity,
        direction: update.direction,
        previousState: state,
        speechAllowed: false,
      );
    }

    if (update.joltTriggered && _settings.shakeReactionsEnabled) {
      final dirSign = update.direction == 'left' ? -1.0 : 1.0;
      physics.applyImpulse(dirSign * 0.45 * update.intensity, -0.28);
      _handleTransitionAndEvent(
        targetState: MascotState.surprised,
        durationMs: 900,
        nextOnExpiry: MascotState.recovering,
        eventType: MascotEventType.characterStumbled,
        source: 'motion_classifier',
        intensity: update.intensity,
        direction: update.direction,
        speechAllowed: false,
      );
      return;
    }

    if (_settings.tiltPhysicsEnabled &&
        (update.classification == MotionClassification.tiltedLeft ||
            update.classification == MotionClassification.tiltedRight)) {
      final strongTilt = update.tiltX.abs() >= 0.48;
      final desired = strongTilt ? MascotState.sliding : MascotState.balancing;
      if (!stateMachine.isAssistantBusy && state != desired) {
        final prev = state;
        if (stateMachine.transitionTo(
          desired,
          nowMs: sample.timestampMs,
          durationMs: 650,
          nextOnExpiry: MascotState.idle,
        )) {
          _emitEvent(
            eventType: MascotEventType.deviceTilted,
            source: 'motion_classifier',
            intensity: update.intensity,
            direction: update.direction,
            previousState: prev,
            speechAllowed: false,
          );
        }
      }
    }
  }

  // ---------------------------------------------------------------- Gestures

  void handleTap({double? normalizedX, double? normalizedY}) {
    if (!_settings.enabled) return;
    _interactionCount++;
    if (normalizedX != null) {
      physics.facingRight = normalizedX >= physics.x;
      _gazeX = ((normalizedX - 0.5) * 2.0).clamp(-1.0, 1.0);
    }
    if (normalizedY != null) {
      _gazeY = ((normalizedY - 0.5) * 2.0).clamp(-1.0, 1.0);
    }
    _pettedUntilMs = _nowMs + 1600;
    final waking = state == MascotState.sleeping;
    // Never interrupt active listening/processing/speaking on a gentle bear tap.
    if (stateMachine.isAssistantBusy) {
      _emitEvent(
        eventType: MascotEventType.userTapped,
        source: 'touch',
        intensity: 0.4,
        direction: _gazeX >= 0 ? 'right' : 'left',
        previousState: state,
        speechAllowed: false,
      );
      notifyListeners();
      return;
    }
    _handleTransitionAndEvent(
      targetState: waking ? MascotState.waking : MascotState.curious,
      durationMs: waking ? 1500 : 1200,
      nextOnExpiry: MascotState.idle,
      eventType: MascotEventType.userTapped,
      source: 'touch',
      intensity: 0.4,
      direction: physics.facingRight ? 'right' : 'left',
      speechAllowed: waking,
    );
  }

  /// Gently tracks the user's touch position via subtle eye/head movement.
  void trackTouch(double localNormalizedX, double localNormalizedY) {
    if (!_settings.enabled || _settings.reducedMotion) return;
    _gazeX = ((localNormalizedX - 0.5) * 2.0).clamp(-1.0, 1.0);
    _gazeY = ((localNormalizedY - 0.5) * 2.0).clamp(-1.0, 1.0);
    _headTiltRad = (_gazeX * 0.14).clamp(-0.16, 0.16);
    notifyListeners();
  }

  /// Gently reflects conversational emotional tone without over-triggering.
  void applyEmotionalContextFromText(String text, {bool isError = false}) {
    if (!_settings.enabled) return;
    final now = _nowMs;
    if (isError) {
      stateMachine.transitionTo(
        MascotState.recovering,
        nowMs: now,
        durationMs: 1800,
        nextOnExpiry: MascotState.idle,
        force: !stateMachine.isAssistantBusy,
      );
      notifyListeners();
      return;
    }
    final lower = text.toLowerCase();
    if (RegExp(r'\b(congrats|awesome|great job|done|saved|added|celebrat|happy)\b')
        .hasMatch(lower)) {
      if (!stateMachine.isAssistantBusy) {
        stateMachine.transitionTo(
          MascotState.celebrating,
          nowMs: now,
          durationMs: 1700,
          nextOnExpiry: MascotState.idle,
        );
      }
    } else if (RegExp(r'\b(not sure|could you clarify|which one|did you mean|\?)\b')
        .hasMatch(lower)) {
      _headTiltRad = 0.12;
      if (!stateMachine.isAssistantBusy) {
        stateMachine.transitionTo(
          MascotState.curious,
          nowMs: now,
          durationMs: 1500,
          nextOnExpiry: MascotState.idle,
        );
      }
    }
    notifyListeners();
  }

  void handleDoubleTap() {
    if (!_settings.enabled) return;
    _interactionCount++;
    _pettedUntilMs = _nowMs + 1800;
    if (stateMachine.isAssistantBusy) {
      notifyListeners();
      return;
    }
    physics.applyImpulse(0.0, -0.55);
    _handleTransitionAndEvent(
      targetState: MascotState.celebrating,
      durationMs: 1400,
      nextOnExpiry: MascotState.idle,
      eventType: MascotEventType.userDoubleTapped,
      source: 'touch',
      intensity: 0.7,
      direction: 'up',
      speechAllowed: false,
    );
  }

  void handleStroke() {
    if (!_settings.enabled) return;
    _interactionCount++;
    _pettedUntilMs = _nowMs + 2000;
    if (stateMachine.isAssistantBusy) {
      notifyListeners();
      return;
    }
    _handleTransitionAndEvent(
      targetState: MascotState.celebrating,
      durationMs: 1200,
      nextOnExpiry: MascotState.idle,
      eventType: MascotEventType.userTapped,
      source: 'swipe',
      intensity: 0.5,
      direction: 'gentle',
      speechAllowed: false,
    );
  }

  void startDrag(double nx, double ny) {
    if (!_settings.enabled) return;
    _walkTargetX = null;
    physics.startDrag(nx, ny);
    physics.triggerSquashPulse(sx: 0.90, sy: 1.14);
    if (_settings.hapticsEnabled) unawaited(HapticFeedback.mediumImpact());
    _handleTransitionAndEvent(
      targetState: MascotState.surprised,
      durationMs: null,
      eventType: MascotEventType.userDragged,
      source: 'touch_drag',
      intensity: 0.55,
      direction: 'lifted',
      speechAllowed: true,
    );
  }

  void updateDrag(double nx, double ny) {
    if (!_settings.enabled) return;
    physics.updateDrag(nx, ny);
    notifyListeners();
  }

  void endDrag({double releaseVx = 0.0, double releaseVy = 0.0}) {
    if (!_settings.enabled) return;
    physics.endDrag(releaseVx: releaseVx, releaseVy: releaseVy);
    if (releaseVy < -0.55) {
      petLife.emitBurst(
        kind: SpaceParticleKind.star,
        x: physics.x,
        y: physics.y,
        count: 6,
        color: const Color(0xFFE5B84E),
      );
    }
    _handleTransitionAndEvent(
      targetState: MascotState.falling,
      durationMs: 900,
      nextOnExpiry: MascotState.recovering,
      eventType: MascotEventType.userReleased,
      source: 'touch_drag',
      intensity: 0.45,
      direction: 'down',
      speechAllowed: false,
    );
  }

  // -------------------------------------------------------- Assistant & TTS

  void notifyListening(bool active) {
    _userSpeaking = active;
    _conversationState = active ? 'listening' : 'idle';
    final now = _nowMs;
    if (active) {
      _walkTargetX = null;
      _mouthOpenness = 0.0;
      _assistantSpeaking = false;
      final prev = state;
      stateMachine.transitionTo(MascotState.listening, nowMs: now, force: true);
      _emitEvent(
        eventType: MascotEventType.userStartedSpeaking,
        source: 'voice_pipeline',
        intensity: 0.8,
        direction: 'center',
        previousState: prev,
        speechAllowed: false,
      );
    } else if (state == MascotState.listening) {
      stateMachine.releaseAssistantState(nowMs: now);
    }
    unawaited(_syncPlatformSnapshot());
    notifyListeners();
  }

  void notifyThinking(bool active, {String? detail}) {
    _conversationState = active ? 'thinking' : 'idle';
    final now = _nowMs;
    if (active) {
      _mouthOpenness = 0.0;
      final prev = state;
      stateMachine.transitionTo(MascotState.processing, nowMs: now, force: true);
      _emitEvent(
        eventType: MascotEventType.assistantStartedThinking,
        source: 'assistant',
        intensity: 0.7,
        direction: 'center',
        previousState: prev,
        speechAllowed: false,
        detail: detail,
      );
    } else if (state == MascotState.processing) {
      stateMachine.releaseAssistantState(nowMs: now);
    }
    unawaited(_syncPlatformSnapshot());
    notifyListeners();
  }

  void notifySpeechStarted() {
    _assistantSpeaking = true;
    _conversationState = 'speaking';
    _mouthOpenness = 0.65;
    final now = _nowMs;
    final prev = state;
    stateMachine.transitionTo(MascotState.speaking, nowMs: now, force: true);
    _emitEvent(
      eventType: MascotEventType.assistantStartedSpeaking,
      source: 'tts_pipeline',
      intensity: 0.8,
      direction: 'center',
      previousState: prev,
      speechAllowed: false,
    );
    unawaited(_syncPlatformSnapshot());
    notifyListeners();
  }

  /// Drives real mouth movement from TTS word-boundary callbacks or PCM amplitude.
  void notifySpeechAmplitude(double amplitude) {
    if (!_assistantSpeaking) {
      _mouthOpenness = 0.0;
      return;
    }
    final target = amplitude.clamp(0.0, 1.0);
    // Smooth envelope for natural mouth movement.
    _mouthOpenness = _mouthOpenness * 0.45 + target * 0.55;
    notifyListeners();
  }

  /// Word-boundary lip-sync pulse from FlutterTts `setProgressHandler`.
  void notifySpeechWordProgress(String word) {
    if (!_assistantSpeaking) return;
    final trimmed = word.trim();
    if (trimmed.isEmpty) {
      notifySpeechAmplitude(0.1);
      return;
    }
    // Open wider on open vowels (a/o/e), medium on others.
    final hasOpenVowel = RegExp(r'[aoe]', caseSensitive: false).hasMatch(trimmed);
    notifySpeechAmplitude(hasOpenVowel ? 0.92 : 0.55);
  }

  void notifySpeechStopped() {
    _assistantSpeaking = false;
    _mouthOpenness = 0.0;
    _conversationState = 'idle';
    if (state == MascotState.speaking) {
      stateMachine.releaseAssistantState(nowMs: _nowMs);
    }
    unawaited(_syncPlatformSnapshot());
    notifyListeners();
  }

  void notifyToolRequested(String toolName) {
    final now = _nowMs;
    final prev = state;
    final target = toolName == 'camera'
        ? MascotState.curious
        : MascotState.processing;
    stateMachine.transitionTo(target, nowMs: now, force: true);
    _emitEvent(
      eventType: MascotEventType.toolRequested,
      source: 'tool_router',
      intensity: 0.6,
      direction: 'center',
      previousState: prev,
      speechAllowed: false,
      detail: toolName,
    );
    notifyListeners();
  }

  void notifyToolCompleted(String toolName) {
    _handleTransitionAndEvent(
      targetState: MascotState.celebrating,
      durationMs: 1600,
      nextOnExpiry: MascotState.idle,
      eventType: MascotEventType.toolCompleted,
      source: 'tool_router',
      intensity: 0.7,
      direction: 'center',
      speechAllowed: false,
      detail: toolName,
    );
  }

  void notifyToolFailed(String toolName) {
    _handleTransitionAndEvent(
      targetState: MascotState.recovering,
      durationMs: 1600,
      nextOnExpiry: MascotState.idle,
      eventType: MascotEventType.toolFailed,
      source: 'tool_router',
      intensity: 0.5,
      direction: 'center',
      speechAllowed: false,
      detail: toolName,
    );
  }

  void notifyOffline(bool offline) {
    final now = _nowMs;
    if (offline) {
      stateMachine.transitionTo(MascotState.offline, nowMs: now, force: true);
    } else if (state == MascotState.offline) {
      stateMachine.transitionTo(MascotState.idle, nowMs: now, force: true);
    }
    unawaited(_syncPlatformSnapshot());
    notifyListeners();
  }

  /// Returns concise semantic context for the assistant LLM ONLY when a
  /// meaningful physical/character event happened recently.
  String? buildAssistantContext() =>
      reactions.buildAssistantContextSummary(nowMs: _nowMs);

  // ------------------------------------------------ Native Overlay Control

  Future<bool> hasAndroidOverlayPermission() async {
    try {
      return await _bridgeChannel.invokeMethod<bool>('hasOverlayPermission') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> requestAndroidOverlayPermission() async {
    try {
      await _bridgeChannel.invokeMethod<void>('requestOverlayPermission');
    } catch (_) {}
  }

  Future<bool> setAndroidFloatingOverlayEnabled(bool enabled) async {
    try {
      final ok =
          await _bridgeChannel.invokeMethod<bool>(
            enabled ? 'startFloatingOverlay' : 'stopFloatingOverlay',
          ) ??
          false;
      _overlayActive = enabled && ok;
      notifyListeners();
      return ok;
    } catch (_) {
      _overlayActive = false;
      notifyListeners();
      return false;
    }
  }

  // ------------------------------------------------------- Simulation Loop

  void _startSimulationLoop() {
    _tickTimer?.cancel();
    _autonomousTimer?.cancel();
    if (!_appActive ||
        !_settings.enabled ||
        _settings.performanceMode == MascotPerformanceMode.disabled) {
      _activeFps = 0;
      return;
    }

    final frameMs = switch (_settings.performanceMode) {
      MascotPerformanceMode.fullInteractive => 33, // ~30 fps
      MascotPerformanceMode.balanced => 50, // ~20 fps
      MascotPerformanceMode.batterySaver => 100, // ~10 fps
      MascotPerformanceMode.animationOnly => 66, // ~15 fps
      MascotPerformanceMode.disabled => 0,
    };
    if (frameMs <= 0) return;
    _activeFps = (1000 / frameMs).round();
    _lastTickMs = _nowMs;

    _tickTimer = Timer.periodic(Duration(milliseconds: frameMs), (_) {
      _stepFrame();
    });

    // Free-will autonomous brain inside ENO's Space (and gentle idle wandering elsewhere).
    _autonomousTimer = Timer.periodic(
      Duration(seconds: _spaceActive ? 5 : 7),
      (_) {
        if (!_settings.enabled ||
            _settings.reducedMotion ||
            stateMachine.isAssistantBusy ||
            physics.isDragging ||
            petLife.activeFood != null) {
          return;
        }
        if (_spaceActive) {
          final decision = petLife.decideNextFreeWill(
            nowMs: _nowMs,
            clock: DateTime.now(),
            isSleeping: state == MascotState.sleeping,
          );
          switch (decision.action) {
            case FreeWillAction.wander:
              if (state == MascotState.idle || state == MascotState.sitting) {
                _walkTargetX = decision.targetX;
                stateMachine.transitionTo(
                  MascotState.walking,
                  nowMs: _nowMs,
                  durationMs: 2600,
                  nextOnExpiry: MascotState.sitting,
                );
              }
            case FreeWillAction.chaseBall:
              _walkTargetX = decision.targetX;
              stateMachine.transitionTo(
                MascotState.running,
                nowMs: _nowMs,
                durationMs: 2200,
                nextOnExpiry: MascotState.idle,
              );
            case FreeWillAction.nap:
              _walkTargetX = decision.targetX;
              stateMachine.transitionTo(
                MascotState.sleeping,
                nowMs: _nowMs,
                force: true,
              );
              if (decision.thought != null) {
                _showBubble(decision.thought!, durationMs: 5200);
              }
            case FreeWillAction.speakHeart:
              if (decision.thought != null) {
                _showBubble(decision.thought!, durationMs: 5800);
                petLife.emitBurst(
                  kind: SpaceParticleKind.sparkle,
                  x: physics.x,
                  y: physics.y - 0.08,
                  count: 4,
                  color: const Color(0xFFE5B84E),
                );
                if (decision.shouldSpeak &&
                    !_settings.isQuietAt(DateTime.now())) {
                  unawaited(_speakShortLocalReaction(decision.thought!));
                }
              }
            case FreeWillAction.stretch:
            case FreeWillAction.none:
              break;
          }
          if (state == MascotState.sleeping) {
            petLife.emitBurst(
              kind: SpaceParticleKind.zzz,
              x: physics.x + 0.04,
              y: physics.y - 0.10,
              count: 1,
              color: const Color(0xFFE5B84E),
            );
          }
          notifyListeners();
          return;
        }
        if (state != MascotState.idle) return;
        final points = [0.22, 0.42, 0.58, 0.78];
        _walkTargetX = points[math.Random().nextInt(points.length)];
        stateMachine.transitionTo(
          MascotState.walking,
          nowMs: _nowMs,
          durationMs: 2600,
          nextOnExpiry: MascotState.sitting,
        );
      },
    );
  }

  void _stepFrame() {
    final now = _nowMs;
    final dt = ((now - _lastTickMs).clamp(10, 120)) / 1000.0;
    _lastTickMs = now;

    // 1. Subtle breathing, organic irregular blink cycle, gentle gaze decay, and bubble expiry.
    _breathPhase = (_breathPhase + dt * 2.1) % (math.pi * 2);
    if (state == MascotState.sleeping) {
      _isBlinking = false;
    } else if (_nextBlinkAtMs == 0) {
      _nextBlinkAtMs = now + 2200 + _rng.nextInt(3200);
    } else if (now >= _nextBlinkAtMs && !_isBlinking) {
      _isBlinking = true;
      _blinkEndsAtMs = now + 135;
    } else if (_isBlinking && now >= _blinkEndsAtMs) {
      _isBlinking = false;
      _nextBlinkAtMs = now + 2400 + _rng.nextInt(3600);
    }

    // Gentle organic head tilt & gaze return toward neutral.
    final targetTilt = state == MascotState.curious
        ? 0.12
        : state == MascotState.processing
        ? -0.05
        : 0.0;
    _headTiltRad += (targetTilt - _headTiltRad) * (dt * 3.5).clamp(0.0, 1.0);
    _gazeX *= math.pow(0.94, dt * 30.0).toDouble();
    _gazeY *= math.pow(0.94, dt * 30.0).toDouble();

    if (_bubbleText != null && now >= _bubbleExpiresAtMs) {
      _bubbleText = null;
    }

    // 2. Step 2D physics + pet life items/particles.
    if (petLife.activeFood != null) {
      _walkTargetX = petLife.activeFood!.x;
    } else if (_spaceActive &&
        petLife.activeBall != null &&
        state == MascotState.running) {
      _walkTargetX = petLife.activeBall!.x;
    }

    final stepRes = physics.step(
      dtSeconds: dt,
      tiltX: _settings.sensorsActive ? _lastMotion.tiltX : 0.0,
      tiltY: _settings.sensorsActive ? _lastMotion.tiltY : 1.0,
      tiltPhysicsEnabled: _settings.tiltPhysicsEnabled && !_settings.reducedMotion,
      walkTargetX: (state == MascotState.walking ||
              state == MascotState.running ||
              petLife.activeFood != null)
          ? _walkTargetX
          : null,
    );

    petLife.step(
      dt,
      tiltX: _settings.sensorsActive ? _lastMotion.tiltX : 0.0,
      isSleeping: state == MascotState.sleeping,
    );

    // Check if ENO reached dropped food to munch it (only when not held in hand)!
    final food = petLife.activeFood;
    if (food != null &&
        !food.isDragging &&
        (physics.x - food.x).abs() < 0.11 &&
        (physics.y - food.y).abs() < 0.14) {
      final finished = petLife.takeBite(physics.x, physics.y);
      if (petLife.isChewing) {
        physics.triggerSquashPulse(sx: 1.12, sy: 0.90);
      }
      if (finished != null) {
        _walkTargetX = null;
        physics.applyImpulse(0.0, -0.45);
        _showBubble(finished.reaction, durationMs: 4800);
        if (!stateMachine.isAssistantBusy) {
          stateMachine.transitionTo(
            MascotState.celebrating,
            nowMs: now,
            durationMs: 1600,
            nextOnExpiry: MascotState.idle,
            force: true,
          );
        }
        if (_settings.hapticsEnabled) unawaited(HapticFeedback.lightImpact());
        if (_spaceActive &&
            petLife.spaceVoiceEnabled &&
            !_settings.isQuietAt(DateTime.now())) {
          unawaited(_speakShortLocalReaction(finished.reaction));
        }
        unawaited(_persistPetLife());
      }
    }

    // Check if ENO reaches the bouncy play ball and bats it into the air!
    final ball = petLife.activeBall;
    if (ball != null &&
        (physics.x - ball.x).abs() < 0.11 &&
        (physics.y - ball.y).abs() < 0.13 &&
        ball.vy >= -0.15) {
      ball.kick((physics.facingRight ? 1.0 : -1.0) * 0.55, -1.05);
      physics.triggerSquashPulse(sx: 0.90, sy: 1.14);
      petLife.emitBurst(
        kind: SpaceParticleKind.star,
        x: ball.x,
        y: ball.y,
        count: 5,
        color: const Color(0xFFE5B84E),
      );
      if (_settings.hapticsEnabled) unawaited(HapticFeedback.selectionClick());
    }

    if (stepRes.landed) {
      petLife.emitBurst(
        kind: SpaceParticleKind.dust,
        x: physics.x,
        y: physics.maxY,
        count: 4,
        color: const Color(0xFFD9C7B0),
      );
    }

    if (stepRes.hitBoundary && !stateMachine.isAssistantBusy) {
      _emitEvent(
        eventType: MascotEventType.characterHitBoundary,
        source: 'physics',
        intensity: (stepRes.speed / 1.5).clamp(0.2, 1.0),
        direction: stepRes.boundaryEdge,
        previousState: state,
        speechAllowed: false,
      );
    }

    if (stepRes.landed && state == MascotState.falling) {
      _handleTransitionAndEvent(
        targetState: MascotState.recovering,
        durationMs: 900,
        nextOnExpiry: MascotState.idle,
        eventType: MascotEventType.characterRecovered,
        source: 'physics',
        intensity: 0.4,
        direction: 'floor',
        speechAllowed: false,
      );
    }

    // 3. Advance state machine timeouts and idle->rest->sleep.
    final prev = state;
    final next = stateMachine.tick(now);
    if (next != null) {
      if (prev == MascotState.stumbling && next == MascotState.recovering) {
        _emitEvent(
          eventType: MascotEventType.characterRecovered,
          source: 'state_machine',
          intensity: 0.35,
          direction: 'center',
          previousState: prev,
          speechAllowed: true,
        );
      } else if (next == MascotState.sleeping) {
        _emitEvent(
          eventType: MascotEventType.idleTimeout,
          source: 'state_machine',
          intensity: 0.1,
          direction: 'none',
          previousState: prev,
          speechAllowed: false,
        );
      }
      unawaited(_syncPlatformSnapshot());
    }

    // Gentle mouth decay between TTS word progress callbacks.
    if (_assistantSpeaking && _mouthOpenness > 0.18) {
      _mouthOpenness = (_mouthOpenness - dt * 1.4).clamp(0.18, 1.0);
    }

    notifyListeners();
  }

  void _handleTransitionAndEvent({
    required MascotState targetState,
    required int? durationMs,
    MascotState nextOnExpiry = MascotState.idle,
    required MascotEventType eventType,
    required String source,
    required double intensity,
    required String direction,
    required bool speechAllowed,
    String? detail,
  }) {
    final prev = state;
    stateMachine.transitionTo(
      targetState,
      nowMs: _nowMs,
      durationMs: durationMs,
      nextOnExpiry: nextOnExpiry,
    );
    _emitEvent(
      eventType: eventType,
      source: source,
      intensity: intensity,
      direction: direction,
      previousState: prev,
      speechAllowed: speechAllowed,
      detail: detail,
    );
    notifyListeners();
  }

  void _emitEvent({
    required MascotEventType eventType,
    required String source,
    required double intensity,
    required String direction,
    required MascotState previousState,
    required bool speechAllowed,
    String? detail,
  }) {
    final event = MascotEvent(
      eventId: 'me-${++_eventCounter}',
      eventType: eventType,
      timestampMs: _nowMs,
      source: source,
      intensity: intensity,
      direction: direction,
      durationMs: 0,
      previousCharacterState: previousState,
      currentCharacterState: state,
      animationState: pose.name,
      interactionCount: _interactionCount,
      conversationState: _conversationState,
      speechAllowed: speechAllowed,
      detail: detail,
    );

    final decision = reactions.decide(
      event: event,
      settings: _settings,
      userIsSpeaking: _userSpeaking,
      assistantIsSpeaking: _assistantSpeaking,
      now: DateTime.now(),
    );

    if (decision.shouldTriggerHaptic) {
      unawaited(HapticFeedback.lightImpact());
    }

    if (decision.bubbleText != null && decision.bubbleText!.isNotEmpty) {
      _showBubble(decision.bubbleText!);
    }

    if (decision.tier == ReactionTier.spokenLocal &&
        decision.spokenText != null &&
        decision.spokenText!.isNotEmpty) {
      unawaited(_speakShortLocalReaction(decision.spokenText!));
    }
  }

  void _showBubble(String text, {int durationMs = 4200}) {
    _bubbleText = text;
    _bubbleExpiresAtMs = _nowMs + durationMs;
  }

  Future<void> _speakShortLocalReaction(String text) async {
    if (_userSpeaking || _assistantSpeaking) return;
    try {
      await configureEnoVoice(_localTts, persona: _persona);
      await _localTts.setVolume(_settings.voiceVolume);
      notifySpeechStarted();
      _localTts.setProgressHandler((_, _, _, word) {
        notifySpeechWordProgress(word);
      });
      await _localTts.awaitSpeakCompletion(true);
      await _localTts.speak(text);
    } catch (_) {
      // Safe no-op in tests or when TTS is unavailable.
    } finally {
      notifySpeechStopped();
    }
  }

  /// Pushes the canonical mascot state snapshot to native Android widgets /
  /// floating overlay and iOS App Group / WidgetKit storage.
  Future<void> _syncPlatformSnapshot() async {
    try {
      await _bridgeChannel.invokeMethod<void>('syncMascotState', {
        'state': state.name,
        'pose': pose.name,
        'bubble': _bubbleText ?? '',
        'updatedAtMs': _nowMs,
        'enabled': _settings.enabled,
      });
    } catch (_) {
      // Safe no-op on platforms/tests without native bridge.
    }
  }

  // ------------------------------------------------ Developer Debug Helpers

  void simulateShake() {
    final t = _nowMs;
    ingestSensorSample(
      SensorSample(timestampMs: t, ax: 18.0, ay: 9.81, az: 0.0),
    );
    ingestSensorSample(
      SensorSample(timestampMs: t + 140, ax: -18.5, ay: 9.81, az: 0.0),
    );
  }

  void simulateTilt(double tiltX) {
    final gx = (-tiltX * 9.81).clamp(-9.81, 9.81);
    final gy = math.sqrt((9.81 * 9.81 - gx * gx).clamp(0.0, 96.3));
    ingestSensorSample(
      SensorSample(
        timestampMs: _nowMs,
        ax: gx,
        ay: gy,
        az: 0.0,
        gravX: gx,
        gravY: gy,
        gravZ: 0.0,
      ),
    );
  }

  void simulateSleep() {
    stateMachine.transitionTo(MascotState.sleeping, nowMs: _nowMs, force: true);
    notifyListeners();
  }

  void simulateWake() {
    handleTap();
  }
}
