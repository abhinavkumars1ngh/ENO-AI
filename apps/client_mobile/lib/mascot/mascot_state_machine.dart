import '../bear.dart';
import 'mascot_types.dart';

/// Hierarchical character state machine for ENO.
///
/// Enforces priority levels, prevents contradictory states (e.g., sleeping while
/// listening), manages timed recovery transitions (stumbling -> recovering ->
/// idle), and maps states to canonical pixel-art poses.
class MascotStateMachine {
  MascotStateMachine({MascotState initialState = MascotState.idle})
    : _state = initialState;

  MascotState _state;
  int _enteredAtMs = 0;
  int? _expiresAtMs;
  MascotState _nextOnExpiry = MascotState.idle;
  int _lastActivityMs = 0;

  MascotState get state => _state;
  int get enteredAtMs => _enteredAtMs;
  int get lastActivityMs => _lastActivityMs;

  /// Explicit priority table so higher-priority assistant states safely
  /// interrupt lower-priority idle/motion states without contradictions.
  static int priorityOf(MascotState s) => switch (s) {
    MascotState.offline => 100,
    MascotState.listening => 90,
    MascotState.speaking => 85,
    MascotState.processing => 80,
    MascotState.falling => 72,
    MascotState.stumbling => 70,
    MascotState.surprised => 68,
    MascotState.recovering => 62,
    MascotState.celebrating => 60,
    MascotState.sliding => 52,
    MascotState.balancing => 50,
    MascotState.curious => 48,
    MascotState.waking => 35,
    MascotState.running => 25,
    MascotState.walking => 22,
    MascotState.sitting => 18,
    MascotState.resting => 15,
    MascotState.idle => 10,
    MascotState.sleeping => 5,
  };

  bool get isAssistantBusy =>
      _state == MascotState.listening ||
      _state == MascotState.processing ||
      _state == MascotState.speaking;

  /// Attempts to transition to [target].
  /// Returns true if the state actually changed.
  bool transitionTo(
    MascotState target, {
    required int nowMs,
    int? durationMs,
    MascotState nextOnExpiry = MascotState.idle,
    bool force = false,
  }) {
    if (target == _state && durationMs == null) return false;

    // Prevent contradictory states: cannot fall asleep or enter low-priority
    // idle/motion states while actively listening, processing, or speaking.
    if (!force && isAssistantBusy && priorityOf(target) < priorityOf(_state)) {
      return false;
    }

    // If waking from sleep due to user/assistant interaction, allow immediate
    // transition into higher-priority states.
    if (!force && priorityOf(target) < priorityOf(_state)) {
      // Only allow lower priority if current timed state has expired.
      if (_expiresAtMs == null || nowMs < _expiresAtMs!) {
        return false;
      }
    }

    _state = target;
    _enteredAtMs = nowMs;
    _expiresAtMs = durationMs != null ? nowMs + durationMs : null;
    _nextOnExpiry = nextOnExpiry;
    if (target != MascotState.idle &&
        target != MascotState.resting &&
        target != MascotState.sleeping) {
      _lastActivityMs = nowMs;
    }
    return true;
  }

  /// Explicitly ends an assistant state (listening/processing/speaking) and
  /// returns naturally to idle (or waking if previously asleep).
  bool releaseAssistantState({required int nowMs}) {
    if (!isAssistantBusy) return false;
    return transitionTo(MascotState.idle, nowMs: nowMs, force: true);
  }

  /// Advances timed transitions and natural idle -> resting -> sleeping progression.
  /// Returns the new state if a transition occurred, else null.
  MascotState? tick(int nowMs, {bool allowSleep = true}) {
    if (_expiresAtMs != null && nowMs >= _expiresAtMs!) {
      final target = _nextOnExpiry;
      _expiresAtMs = null;
      if (target == MascotState.recovering) {
        transitionTo(
          MascotState.recovering,
          nowMs: nowMs,
          durationMs: 1100,
          nextOnExpiry: MascotState.idle,
          force: true,
        );
      } else {
        transitionTo(target, nowMs: nowMs, force: true);
      }
      return _state;
    }

    if (!allowSleep || isAssistantBusy || _state == MascotState.offline) {
      return null;
    }

    final idleForMs = nowMs - _lastActivityMs;
    if (_state == MascotState.idle && idleForMs >= 45000) {
      transitionTo(MascotState.resting, nowMs: nowMs, force: true);
      return _state;
    }
    if (_state == MascotState.resting && idleForMs >= 120000) {
      transitionTo(MascotState.sleeping, nowMs: nowMs, force: true);
      return _state;
    }
    return null;
  }

  /// Maps the current character state to the canonical 12-expression ENO bear pose.
  BearPose toBearPose() => switch (_state) {
    MascotState.idle => BearPose.neutral,
    MascotState.walking => BearPose.exercising,
    MascotState.running => BearPose.exercising,
    MascotState.sitting => BearPose.sitting,
    MascotState.resting => BearPose.relaxing,
    MascotState.sleeping => BearPose.sleepy,
    MascotState.waking => BearPose.waving,
    MascotState.listening => BearPose.listening,
    MascotState.processing => BearPose.thinking,
    MascotState.speaking => BearPose.happy,
    MascotState.curious => BearPose.reading,
    MascotState.surprised => BearPose.waving,
    MascotState.balancing => BearPose.exercising,
    MascotState.sliding => BearPose.exercising,
    MascotState.stumbling => BearPose.thinking,
    MascotState.falling => BearPose.waving,
    MascotState.recovering => BearPose.encouraging,
    MascotState.celebrating => BearPose.celebrating,
    MascotState.offline => BearPose.sleepy,
  };
}
