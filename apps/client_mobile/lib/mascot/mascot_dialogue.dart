import 'mascot_types.dart';

/// Output from the tiered reaction decision layer.
class ReactionDecision {
  const ReactionDecision({
    required this.tier,
    this.bubbleText,
    this.spokenText,
    this.shouldTriggerHaptic = false,
  });

  final ReactionTier tier;
  final String? bubbleText;
  final String? spokenText;
  final bool shouldTriggerHaptic;
}

/// Intelligent tiered reaction selector and curated local dialogue engine.
///
/// - Tier 1: Instant local reactions (no network/LLM needed).
/// - Tier 2: Context-sensitive local reasoning (suppresses spam on repeats).
/// - Tier 3: Structured semantic summary exposed to assistant turns ONLY when
///           a meaningful recent event occurred.
class MascotReactionEngine {
  MascotReactionEngine({this.speechCooldownMs = 8000});

  final int speechCooldownMs;

  int _lastSpokenMs = -100000;
  final Map<MascotEventType, int> _phraseCursor = {};
  final List<MascotEvent> _recentEvents = [];

  List<MascotEvent> get recentEvents => List.unmodifiable(_recentEvents);

  static const _shakeLines = [
    'Whoa! That was unexpected.',
    'Easy there—let me catch my balance.',
    'Steady now! That was a bit bumpy.',
  ];

  static const _dragLines = [
    "Oh, we're moving?",
    'Getting a quick lift.',
    'Up we go!',
  ];

  static const _recoverLines = [
    'Okay, back on my feet.',
    'All steady again.',
    'Right back up.',
  ];

  static const _wakeLines = [
    "Hey. What's on your mind?",
    'I am here whenever you are ready.',
    'Good to see you. Need a hand?',
  ];

  static const _tapLines = [
    'Hey there!',
    'Ready when you are.',
    'One thing at a time.',
    'Need anything?',
  ];

  static const _calendarSuccessLines = [
    "That's on your calendar now.",
    'All saved and checked.',
  ];

  static const _toolFailLines = [
    "I couldn't save that yet. Want to try again?",
    "That didn't go through—let's check it together.",
  ];

  void recordEvent(MascotEvent event) {
    _recentEvents.add(event);
    if (_recentEvents.length > 24) {
      _recentEvents.removeRange(0, _recentEvents.length - 24);
    }
  }

  void clearHistory() {
    _recentEvents.clear();
  }

  /// Decides whether [event] warrants animation-only, a speech bubble,
  /// a short local spoken line, or no extra reaction.
  ReactionDecision decide({
    required MascotEvent event,
    required MascotSettings settings,
    required bool userIsSpeaking,
    required bool assistantIsSpeaking,
    required DateTime now,
  }) {
    recordEvent(event);

    if (!settings.enabled ||
        settings.performanceMode == MascotPerformanceMode.disabled) {
      return const ReactionDecision(tier: ReactionTier.none);
    }

    final nowMs = event.timestampMs;
    final quiet = settings.isQuietAt(now);
    final canSpeak =
        settings.spokenReactionsEnabled &&
        event.speechAllowed &&
        !quiet &&
        !userIsSpeaking &&
        !assistantIsSpeaking &&
        (nowMs - _lastSpokenMs >= speechCooldownMs);

    // Tier 2: Suppress chatty responses on repeated rapid interactions.
    final recentSameCount = _recentEvents
        .where(
          (e) =>
              e.eventType == event.eventType &&
              (nowMs - e.timestampMs) <= 15000,
        )
        .length;

    switch (event.eventType) {
      case MascotEventType.deviceShaken:
        final line = _nextPhrase(MascotEventType.deviceShaken, _shakeLines);
        if (canSpeak && recentSameCount <= 2) {
          _lastSpokenMs = nowMs;
          return ReactionDecision(
            tier: ReactionTier.spokenLocal,
            bubbleText: line,
            spokenText: line,
            shouldTriggerHaptic: settings.hapticsEnabled,
          );
        }
        return ReactionDecision(
          tier: ReactionTier.speechBubble,
          bubbleText: line,
          shouldTriggerHaptic: settings.hapticsEnabled,
        );

      case MascotEventType.characterRecovered:
        if (recentSameCount <= 1 && canSpeak) {
          final line = _nextPhrase(
            MascotEventType.characterRecovered,
            _recoverLines,
          );
          _lastSpokenMs = nowMs;
          return ReactionDecision(
            tier: ReactionTier.spokenLocal,
            bubbleText: line,
            spokenText: line,
          );
        }
        return const ReactionDecision(tier: ReactionTier.animationOnly);

      case MascotEventType.userDragged:
        final line = _nextPhrase(MascotEventType.userDragged, _dragLines);
        if (canSpeak && recentSameCount <= 1) {
          _lastSpokenMs = nowMs;
          return ReactionDecision(
            tier: ReactionTier.spokenLocal,
            bubbleText: line,
            spokenText: line,
            shouldTriggerHaptic: settings.hapticsEnabled,
          );
        }
        return ReactionDecision(
          tier: ReactionTier.speechBubble,
          bubbleText: line,
          shouldTriggerHaptic: settings.hapticsEnabled,
        );

      case MascotEventType.userTapped:
        final waking = event.previousCharacterState == MascotState.sleeping;
        final line = waking
            ? _nextPhrase(MascotEventType.idleTimeout, _wakeLines)
            : _nextPhrase(MascotEventType.userTapped, _tapLines);
        if (waking && canSpeak) {
          _lastSpokenMs = nowMs;
          return ReactionDecision(
            tier: ReactionTier.spokenLocal,
            bubbleText: line,
            spokenText: line,
            shouldTriggerHaptic: settings.hapticsEnabled,
          );
        }
        if (recentSameCount <= 3) {
          return ReactionDecision(
            tier: ReactionTier.speechBubble,
            bubbleText: line,
            shouldTriggerHaptic: settings.hapticsEnabled,
          );
        }
        return const ReactionDecision(tier: ReactionTier.animationOnly);

      case MascotEventType.userDoubleTapped:
        final line = _nextPhrase(MascotEventType.userTapped, _tapLines);
        return ReactionDecision(
          tier: ReactionTier.speechBubble,
          bubbleText: line,
          shouldTriggerHaptic: settings.hapticsEnabled,
        );

      case MascotEventType.toolCompleted:
        final line = event.detail?.toLowerCase().contains('calendar') == true
            ? _nextPhrase(MascotEventType.toolCompleted, _calendarSuccessLines)
            : 'All set.';
        return ReactionDecision(
          tier: ReactionTier.speechBubble,
          bubbleText: line,
          shouldTriggerHaptic: settings.hapticsEnabled,
        );

      case MascotEventType.toolFailed:
        final line = _nextPhrase(MascotEventType.toolFailed, _toolFailLines);
        return ReactionDecision(
          tier: ReactionTier.speechBubble,
          bubbleText: line,
        );

      // Default to animation-only for ordinary tilt, rotation, boundary hits,
      // and ambient motion — never spam speech for everyday phone movement.
      case MascotEventType.deviceTilted:
      case MascotEventType.deviceRotated:
      case MascotEventType.characterStumbled:
      case MascotEventType.characterHitBoundary:
      case MascotEventType.userReleased:
      case MascotEventType.userStartedSpeaking:
      case MascotEventType.assistantStartedThinking:
      case MascotEventType.assistantStartedSpeaking:
      case MascotEventType.toolRequested:
      case MascotEventType.idleTimeout:
        return const ReactionDecision(tier: ReactionTier.animationOnly);
    }
  }

  /// Tier 3: Returns a concise structured summary of recent meaningful
  /// physical/interactive mascot events for the assistant LLM ONLY when
  /// relevant (within [windowMs], default 45 seconds). Returns null otherwise
  /// so ordinary turns are never cluttered with irrelevant sensor noise.
  String? buildAssistantContextSummary({
    required int nowMs,
    int windowMs = 45000,
  }) {
    const meaningful = {
      MascotEventType.deviceShaken,
      MascotEventType.characterStumbled,
      MascotEventType.characterRecovered,
      MascotEventType.userDragged,
      MascotEventType.userTapped,
      MascotEventType.userDoubleTapped,
      MascotEventType.characterHitBoundary,
    };
    final relevant = _recentEvents
        .where(
          (e) =>
              meaningful.contains(e.eventType) &&
              (nowMs - e.timestampMs) <= windowMs,
        )
        .toList();
    if (relevant.isEmpty) return null;
    final latest = relevant.length > 3
        ? relevant.sublist(relevant.length - 3)
        : relevant;
    final lines = latest.map((e) => '- ${e.toSemanticSummary()}').join('\n');
    return '[Recent ENO character events (simulated character state, not real physical sensation)]\n$lines';
  }

  String _nextPhrase(MascotEventType key, List<String> pool) {
    final idx = _phraseCursor[key] ?? 0;
    _phraseCursor[key] = (idx + 1) % pool.length;
    return pool[idx];
  }
}
