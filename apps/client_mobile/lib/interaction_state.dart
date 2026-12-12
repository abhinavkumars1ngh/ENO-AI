import 'dart:async';
import 'package:flutter/foundation.dart';

/// Explicit interaction lifecycle states for ENO's voice & text input pipeline.
enum InteractionPhase {
  idle,
  listening,
  processing,
  responding,
  interrupted,
  reconnecting,
  error,
}

/// Resilient interaction state machine with guaranteed recovery paths,
/// monotonic session tokens (preventing stale callbacks), barge-in support,
/// and watchdog timers so ENO can never become permanently stuck in Listening
/// or Processing.
class InteractionStateMachine extends ChangeNotifier {
  InteractionStateMachine({
    this.processingTimeout = const Duration(seconds: 45),
    this.errorRecoveryDelay = const Duration(seconds: 4),
  });

  final Duration processingTimeout;
  final Duration errorRecoveryDelay;

  InteractionPhase _phase = InteractionPhase.idle;
  int _sessionToken = 0;
  String? _lastError;
  Timer? _watchdog;
  Timer? _errorTimer;

  // Multi-segment utterance stitching across finite Android STT sessions.
  final List<String> _committedSegments = [];
  String _activePartial = '';

  InteractionPhase get phase => _phase;
  int get sessionToken => _sessionToken;
  String? get lastError => _lastError;

  bool get isListening => _phase == InteractionPhase.listening;
  bool get isProcessing => _phase == InteractionPhase.processing;
  bool get isResponding => _phase == InteractionPhase.responding;
  bool get isIdle => _phase == InteractionPhase.idle;

  /// Full stitched transcript across pauses/restarts in the current listening session.
  String get stitchedTranscript {
    final parts = [
      ..._committedSegments,
      if (_activePartial.trim().isNotEmpty) _activePartial.trim(),
    ];
    return parts.join(' ').trim();
  }

  /// Starts a fresh listening session. Returns the new monotonic session token.
  /// Any previous in-flight session token is immediately invalidated.
  int beginListening({bool clearTranscript = true}) {
    _cancelTimers();
    _sessionToken++;
    _lastError = null;
    if (clearTranscript) {
      _committedSegments.clear();
      _activePartial = '';
    }
    _phase = InteractionPhase.listening;
    notifyListeners();
    return _sessionToken;
  }

  /// Updates the live partial transcript for [token]. Ignores stale tokens.
  /// Preserves earlier words if Android's SpeechRecognizer resets its partial buffer mid-utterance.
  void updatePartialTranscript(int token, String partial) {
    if (token != _sessionToken || _phase != InteractionPhase.listening) return;
    final clean = partial.trim();
    if (clean.isEmpty) return;
    if (_activePartial.isNotEmpty) {
      final prevLower = _activePartial.toLowerCase();
      final nextLower = clean.toLowerCase();
      final prevWords = prevLower.split(RegExp(r'\s+'));
      final nextWords = nextLower.split(RegExp(r'\s+'));
      // If Android restarted recognition mid-sentence with a brand-new shorter
      // phrase that does not overlap the start of the previous partial, commit
      // the previous partial so those earlier words are never eaten.
      if (prevWords.length >= 3 &&
          nextWords.length < prevWords.length &&
          !prevLower.startsWith(nextLower) &&
          !nextLower.startsWith(prevWords.first)) {
        if (_committedSegments.isEmpty ||
            _committedSegments.last != _activePartial) {
          _committedSegments.add(_activePartial);
        }
      }
    }
    _activePartial = clean;
    notifyListeners();
  }

  /// Commits a finalized segment when Android's finite SpeechRecognizer pauses
  /// or restarts mid-utterance, preserving all earlier words.
  void commitSegment(int token, String segment) {
    if (token != _sessionToken || _phase != InteractionPhase.listening) return;
    final clean = segment.trim();
    if (clean.isNotEmpty) {
      if (_committedSegments.isEmpty || _committedSegments.last != clean) {
        _committedSegments.add(clean);
      }
    }
    _activePartial = '';
    notifyListeners();
  }

  /// Transitions cleanly into Processing with a watchdog so a hung network
  /// or gateway call can never freeze input permanently.
  int beginProcessing({VoidCallback? onTimeout}) {
    _cancelTimers();
    _sessionToken++;
    _lastError = null;
    _phase = InteractionPhase.processing;
    _watchdog = Timer(processingTimeout, () {
      if (_phase == InteractionPhase.processing) {
        fail('That took too long. Ready when you are.');
        onTimeout?.call();
      }
    });
    notifyListeners();
    return _sessionToken;
  }

  /// Transitions into Responding (streaming text / TTS playback).
  void beginResponding(int token) {
    if (token != _sessionToken) return;
    _cancelTimers();
    _phase = InteractionPhase.responding;
    notifyListeners();
  }

  /// Barge-in / user interruption (e.g., typing a new message or tapping mic
  /// while ENO is speaking or processing). Invalidates the previous token and
  /// immediately prepares for the next interaction.
  int interrupt() {
    _cancelTimers();
    _sessionToken++;
    _phase = InteractionPhase.interrupted;
    notifyListeners();
    _phase = InteractionPhase.idle;
    notifyListeners();
    return _sessionToken;
  }

  void markReconnecting() {
    _cancelTimers();
    _phase = InteractionPhase.reconnecting;
    notifyListeners();
  }

  /// Transitions to Error with a friendly message and automatically recovers
  /// to Idle after [errorRecoveryDelay] so input is never permanently locked.
  void fail(String userMessage, {bool autoRecover = true}) {
    _cancelTimers();
    _sessionToken++;
    _lastError = userMessage;
    _phase = InteractionPhase.error;
    notifyListeners();
    if (autoRecover) {
      _errorTimer = Timer(errorRecoveryDelay, () {
        if (_phase == InteractionPhase.error) {
          _phase = InteractionPhase.idle;
          notifyListeners();
        }
      });
    }
  }

  /// Finishes the current interaction and returns cleanly to Idle.
  void finishToIdle({int? expectedToken}) {
    if (expectedToken != null && expectedToken != _sessionToken) return;
    _cancelTimers();
    _phase = InteractionPhase.idle;
    notifyListeners();
  }

  void _cancelTimers() {
    _watchdog?.cancel();
    _watchdog = null;
    _errorTimer?.cancel();
    _errorTimer = null;
  }

  @override
  void dispose() {
    _cancelTimers();
    super.dispose();
  }
}
