import 'dart:convert';

/// Hierarchical character states for the ENO Living Mascot Engine.
enum MascotState {
  idle,
  walking,
  running,
  sitting,
  resting,
  sleeping,
  waking,
  listening,
  processing,
  speaking,
  curious,
  surprised,
  balancing,
  sliding,
  stumbling,
  falling,
  recovering,
  celebrating,
  offline,
}

/// Resource and battery performance profiles.
enum MascotPerformanceMode {
  fullInteractive,
  balanced,
  batterySaver,
  animationOnly,
  disabled,
}

/// Semantic physical, interactive, and assistant events understood by ENO.
enum MascotEventType {
  userTapped,
  userDoubleTapped,
  userDragged,
  userReleased,
  deviceTilted,
  deviceShaken,
  deviceRotated,
  characterStumbled,
  characterHitBoundary,
  characterRecovered,
  userStartedSpeaking,
  assistantStartedThinking,
  assistantStartedSpeaking,
  toolRequested,
  toolCompleted,
  toolFailed,
  idleTimeout,
}

/// Local motion classifier output (never transmitted as raw sensor logs).
enum MotionClassification {
  still,
  ordinaryMovement,
  tiltedLeft,
  tiltedRight,
  tiltedForward,
  tiltedBack,
  rotated,
  suddenJolt,
  deliberateShake,
}

/// Tiered reaction output selected by the decision layer.
enum ReactionTier {
  none,
  animationOnly,
  speechBubble,
  spokenLocal,
  aiContextual,
}

/// Normalized motion sensor sample with monotonic timestamp.
class SensorSample {
  const SensorSample({
    required this.timestampMs,
    required this.ax,
    required this.ay,
    required this.az,
    this.gx = 0.0,
    this.gy = 0.0,
    this.gz = 0.0,
    this.gravX,
    this.gravY,
    this.gravZ,
    this.orientationDegrees = 0,
    this.ambientLux,
    this.nearProximity,
    this.hasGyroscope = true,
    this.hasAccelerometer = true,
  });

  final int timestampMs;
  final double ax;
  final double ay;
  final double az;
  final double gx;
  final double gy;
  final double gz;
  final double? gravX;
  final double? gravY;
  final double? gravZ;
  final int orientationDegrees;
  final double? ambientLux;
  final bool? nearProximity;
  final bool hasGyroscope;
  final bool hasAccelerometer;

  factory SensorSample.fromMap(Map<Object?, Object?> raw) {
    double d(String k, [double fallback = 0.0]) =>
        (raw[k] as num?)?.toDouble() ?? fallback;
    double? dNull(String k) => (raw[k] as num?)?.toDouble();
    return SensorSample(
      timestampMs:
          (raw['timestampMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
      ax: d('ax'),
      ay: d('ay'),
      az: d('az', 9.81),
      gx: d('gx'),
      gy: d('gy'),
      gz: d('gz'),
      gravX: dNull('gravX'),
      gravY: dNull('gravY'),
      gravZ: dNull('gravZ'),
      orientationDegrees: (raw['orientationDegrees'] as num?)?.toInt() ?? 0,
      ambientLux: dNull('ambientLux'),
      nearProximity: raw['nearProximity'] as bool?,
      hasGyroscope: raw['hasGyroscope'] != false,
      hasAccelerometer: raw['hasAccelerometer'] != false,
    );
  }
}

/// Typed semantic event connecting physical/UI happenings to assistant reasoning.
class MascotEvent {
  const MascotEvent({
    required this.eventId,
    required this.eventType,
    required this.timestampMs,
    required this.source,
    required this.intensity,
    required this.direction,
    required this.durationMs,
    required this.previousCharacterState,
    required this.currentCharacterState,
    required this.animationState,
    required this.interactionCount,
    required this.conversationState,
    required this.speechAllowed,
    this.detail,
  });

  final String eventId;
  final MascotEventType eventType;
  final int timestampMs;
  final String source;
  final double intensity;
  final String direction;
  final int durationMs;
  final MascotState previousCharacterState;
  final MascotState currentCharacterState;
  final String animationState;
  final int interactionCount;
  final String conversationState;
  final bool speechAllowed;
  final String? detail;

  /// Concise, non-raw semantic summary safe to attach to assistant context
  /// only when conversationally relevant.
  String toSemanticSummary() {
    final level = intensity >= 0.75
        ? 'strongly'
        : intensity >= 0.4
        ? 'moderately'
        : 'gently';
    return switch (eventType) {
      MascotEventType.deviceShaken =>
        'The phone was shaken $level. The bear briefly stumbled and is now ${currentCharacterState.name}. Conversation state: $conversationState.',
      MascotEventType.deviceTilted =>
        'The phone was tilted $direction ($level). The bear adjusted its balance (${currentCharacterState.name}).',
      MascotEventType.deviceRotated =>
        'The phone was rotated ($direction). The bear reoriented safely.',
      MascotEventType.characterStumbled =>
        'The bear briefly lost balance ($direction) and stumbled.',
      MascotEventType.characterHitBoundary =>
        'The bear slid to the $direction edge and braced itself.',
      MascotEventType.characterRecovered =>
        'The bear recovered its footing and returned to ${currentCharacterState.name}.',
      MascotEventType.userTapped =>
        'The user tapped the bear (recent taps: $interactionCount).',
      MascotEventType.userDoubleTapped =>
        'The user double-tapped the bear.',
      MascotEventType.userDragged =>
        'The user picked up and moved the bear.',
      MascotEventType.userReleased =>
        'The user set the bear down and it landed safely.',
      MascotEventType.toolCompleted =>
        'A requested tool finished${detail != null ? ': $detail' : '.'}',
      MascotEventType.toolFailed =>
        'A requested tool could not complete${detail != null ? ': $detail' : '.'}',
      _ =>
        'Mascot event ${eventType.name} (${previousCharacterState.name} -> ${currentCharacterState.name}).',
    };
  }

  Map<String, dynamic> toJson() => {
    'eventId': eventId,
    'eventType': eventType.name,
    'timestampMs': timestampMs,
    'source': source,
    'intensity': intensity,
    'direction': direction,
    'durationMs': durationMs,
    'previousCharacterState': previousCharacterState.name,
    'currentCharacterState': currentCharacterState.name,
    'animationState': animationState,
    'interactionCount': interactionCount,
    'conversationState': conversationState,
    'speechAllowed': speechAllowed,
    if (detail != null) 'detail': detail,
  };
}

/// Persistent, non-sensitive user preferences for the Living Companion.
class MascotSettings {
  const MascotSettings({
    this.enabled = true,
    this.floatingCompanionEnabled = false,
    this.motionReactionsEnabled = true,
    this.motionSensitivity = 0.6,
    this.tiltPhysicsEnabled = true,
    this.shakeReactionsEnabled = true,
    this.spokenReactionsEnabled = false,
    this.hapticsEnabled = true,
    this.idleAnimationIntensity = 0.75,
    this.voiceVolume = 0.85,
    this.quietHoursEnabled = false,
    this.quietStartHour = 22,
    this.quietEndHour = 7,
    this.reducedMotion = false,
    this.performanceMode = MascotPerformanceMode.balanced,
    this.homeX = 0.5,
    this.homeY = 0.82,
    this.lastEnvironment = 'living_room',
  });

  final bool enabled;
  final bool floatingCompanionEnabled;
  final bool motionReactionsEnabled;
  final double motionSensitivity;
  final bool tiltPhysicsEnabled;
  final bool shakeReactionsEnabled;
  final bool spokenReactionsEnabled;
  final bool hapticsEnabled;
  final double idleAnimationIntensity;
  final double voiceVolume;
  final bool quietHoursEnabled;
  final int quietStartHour;
  final int quietEndHour;
  final bool reducedMotion;
  final MascotPerformanceMode performanceMode;
  final double homeX;
  final double homeY;
  final String lastEnvironment;

  bool isQuietAt(DateTime now) {
    if (!quietHoursEnabled) return false;
    final h = now.hour;
    if (quietStartHour <= quietEndHour) {
      return h >= quietStartHour && h < quietEndHour;
    }
    return h >= quietStartHour || h < quietEndHour;
  }

  /// Target sensor sampling interval in milliseconds based on performance mode.
  int get sensorIntervalMs => switch (performanceMode) {
    MascotPerformanceMode.fullInteractive => 25, // ~40 Hz
    MascotPerformanceMode.balanced => 40, // ~25 Hz
    MascotPerformanceMode.batterySaver => 80, // ~12.5 Hz
    MascotPerformanceMode.animationOnly => 0,
    MascotPerformanceMode.disabled => 0,
  };

  bool get sensorsActive =>
      enabled &&
      motionReactionsEnabled &&
      !reducedMotion &&
      performanceMode != MascotPerformanceMode.animationOnly &&
      performanceMode != MascotPerformanceMode.disabled;

  MascotSettings copyWith({
    bool? enabled,
    bool? floatingCompanionEnabled,
    bool? motionReactionsEnabled,
    double? motionSensitivity,
    bool? tiltPhysicsEnabled,
    bool? shakeReactionsEnabled,
    bool? spokenReactionsEnabled,
    bool? hapticsEnabled,
    double? idleAnimationIntensity,
    double? voiceVolume,
    bool? quietHoursEnabled,
    int? quietStartHour,
    int? quietEndHour,
    bool? reducedMotion,
    MascotPerformanceMode? performanceMode,
    double? homeX,
    double? homeY,
    String? lastEnvironment,
  }) {
    return MascotSettings(
      enabled: enabled ?? this.enabled,
      floatingCompanionEnabled:
          floatingCompanionEnabled ?? this.floatingCompanionEnabled,
      motionReactionsEnabled:
          motionReactionsEnabled ?? this.motionReactionsEnabled,
      motionSensitivity: motionSensitivity ?? this.motionSensitivity,
      tiltPhysicsEnabled: tiltPhysicsEnabled ?? this.tiltPhysicsEnabled,
      shakeReactionsEnabled:
          shakeReactionsEnabled ?? this.shakeReactionsEnabled,
      spokenReactionsEnabled:
          spokenReactionsEnabled ?? this.spokenReactionsEnabled,
      hapticsEnabled: hapticsEnabled ?? this.hapticsEnabled,
      idleAnimationIntensity:
          idleAnimationIntensity ?? this.idleAnimationIntensity,
      voiceVolume: voiceVolume ?? this.voiceVolume,
      quietHoursEnabled: quietHoursEnabled ?? this.quietHoursEnabled,
      quietStartHour: quietStartHour ?? this.quietStartHour,
      quietEndHour: quietEndHour ?? this.quietEndHour,
      reducedMotion: reducedMotion ?? this.reducedMotion,
      performanceMode: performanceMode ?? this.performanceMode,
      homeX: homeX ?? this.homeX,
      homeY: homeY ?? this.homeY,
      lastEnvironment: lastEnvironment ?? this.lastEnvironment,
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'floatingCompanionEnabled': floatingCompanionEnabled,
    'motionReactionsEnabled': motionReactionsEnabled,
    'motionSensitivity': motionSensitivity,
    'tiltPhysicsEnabled': tiltPhysicsEnabled,
    'shakeReactionsEnabled': shakeReactionsEnabled,
    'spokenReactionsEnabled': spokenReactionsEnabled,
    'hapticsEnabled': hapticsEnabled,
    'idleAnimationIntensity': idleAnimationIntensity,
    'voiceVolume': voiceVolume,
    'quietHoursEnabled': quietHoursEnabled,
    'quietStartHour': quietStartHour,
    'quietEndHour': quietEndHour,
    'reducedMotion': reducedMotion,
    'performanceMode': performanceMode.name,
    'homeX': homeX,
    'homeY': homeY,
    'lastEnvironment': lastEnvironment,
  };

  String encode() => jsonEncode(toJson());

  static MascotSettings decode(String? raw) {
    if (raw == null || raw.isEmpty) return const MascotSettings();
    try {
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return const MascotSettings();
      final perfName = (map['performanceMode'] as String?) ?? 'balanced';
      final perf = MascotPerformanceMode.values.firstWhere(
        (m) => m.name == perfName,
        orElse: () => MascotPerformanceMode.balanced,
      );
      return MascotSettings(
        enabled: map['enabled'] != false,
        floatingCompanionEnabled: map['floatingCompanionEnabled'] == true,
        motionReactionsEnabled: map['motionReactionsEnabled'] != false,
        motionSensitivity:
            ((map['motionSensitivity'] as num?)?.toDouble() ?? 0.6).clamp(
              0.1,
              1.0,
            ),
        tiltPhysicsEnabled: map['tiltPhysicsEnabled'] != false,
        shakeReactionsEnabled: map['shakeReactionsEnabled'] != false,
        spokenReactionsEnabled: map['spokenReactionsEnabled'] == true,
        hapticsEnabled: map['hapticsEnabled'] != false,
        idleAnimationIntensity:
            ((map['idleAnimationIntensity'] as num?)?.toDouble() ?? 0.75).clamp(
              0.0,
              1.0,
            ),
        voiceVolume: ((map['voiceVolume'] as num?)?.toDouble() ?? 0.85).clamp(
          0.0,
          1.0,
        ),
        quietHoursEnabled: map['quietHoursEnabled'] == true,
        quietStartHour: (map['quietStartHour'] as num?)?.toInt() ?? 22,
        quietEndHour: (map['quietEndHour'] as num?)?.toInt() ?? 7,
        reducedMotion: map['reducedMotion'] == true,
        performanceMode: perf,
        homeX: ((map['homeX'] as num?)?.toDouble() ?? 0.5).clamp(0.1, 0.9),
        homeY: ((map['homeY'] as num?)?.toDouble() ?? 0.82).clamp(0.15, 0.92),
        lastEnvironment: (map['lastEnvironment'] as String?) ?? 'living_room',
      );
    } catch (_) {
      return const MascotSettings();
    }
  }
}
