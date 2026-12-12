import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'bear.dart';
import 'calendar_intent.dart';
import 'camera_sheet.dart';
import 'cloud.dart';
import 'eno_voice.dart';
import 'inference_provider.dart';
import 'interaction_state.dart';
import 'local_shortcut.dart';
import 'mascot/mascot_engine.dart';
import 'mascot/mascot_types.dart';

enum AssistVoicePreset {
  lewis('Lewis · British', 'Lewis', 'en-GB', 0.48, 0.94),
  lucy('Lucy · British', 'Lucy', 'en-GB', 0.50, 1.02);

  const AssistVoicePreset(
    this.label,
    this.persona,
    this.locale,
    this.rate,
    this.pitch,
  );

  final String label;
  final String persona;
  final String locale;
  final double rate;
  final double pitch;
}

/// Visual layout modes of ENO's Dynamic Island presentation layer.
/// The living mascot remains the exact same widget instance across all modes.
enum DynamicIslandMode {
  expandedListening,
  compactThinking,
  expandedSpeaking,
  collapsedSpeaking,
  compactDone,
  expandedIdle,
}

final _healthQuery = RegExp(
  r'\b(?:steps?|walk(?:ed|ing)?|distance|floors?|calories?|kcal|workout|workouts|exercise|fitness|health|active|sleep|slept|heart\s*rate|bpm|hrv|resting\s*hr|blood\s*pressure|bp|spo2|oxygen|glucose|blood\s*sugar|respiratory|temperature|weight|body\s*fat|bmi|height|water|hydration|nutrition|protein|carbs?|macros?|cycle|period|vitals?|wellness)\b',
  caseSensitive: false,
);

final _calendarReadQuery = RegExp(
  r'\b(?:calendar|schedule|agenda|meetings?|events?|appointments?|plans? (?:today|tomorrow|this week))\b',
  caseSensitive: false,
);

const _kIslandBlack = Color(0xFF0A0A0A);
const _kIslandBorder = Color(0x22FFFFFF);
const _kWaveGold = Color(0xFFE8D59E);
const _kDoneMint = Color(0xFFB8E4C1);
const _kTextMuted = Color(0xFFA0A5A3);

/// Dynamic Island presentation layer for ENO's living, interactive bear mascot.
///
/// Hugs the top camera cutout and morphs smoothly between:
/// - Activation (expanding from cutout with waking expression)
/// - Expanded Listening ("I'm listening" + live golden waveform + transcript + stop)
/// - Compact Thinking Pill (22 dp living bear + thought particles | cutout | "Thinking")
/// - Expanded Speaking ("eno." + golden waveform + live TTS lip-sync + reply)
/// - Collapsed Speaking Pill (22 dp speaking bear | cutout | mini waveform)
/// - Compact Done Pill (22 dp happy bear | cutout | "Done ✓")
///
/// The mascot's lifecycle is decoupled from layout changes via a single stable
/// [LivingEnoBear] instance backed by [MascotEngine.instance].
class AssistOverlay extends StatefulWidget {
  const AssistOverlay({
    super.key,
    this.autoListen = true,
    this.answerOverride,
    this.createPhotoSession = DevicePhotoSession.new,
    this.onDismiss,
  });

  final bool autoListen;
  final Future<String> Function(String question, {Uint8List? photo})?
  answerOverride;
  final PhotoSession Function() createPhotoSession;
  final VoidCallback? onDismiss;

  @override
  State<AssistOverlay> createState() => _AssistOverlayState();
}

class _AssistOverlayState extends State<AssistOverlay>
    with SingleTickerProviderStateMixin {
  static const _assistChannel = MethodChannel('local.eno/assist');
  static const _toolsChannel = MethodChannel('local.eno/android_tools');
  static const _storage = FlutterSecureStorage();
  static const _cloudKey = 'eno.cloud.v1';
  static const _localKey = 'eno.local.v1';
  static const _voiceKey = 'eno.assist.voice.v1';

  // Stable key preserves LivingEnoBear state & animation continuity across
  // every compact <-> expanded Dynamic Island morph!
  final GlobalKey _mascotKey = GlobalKey(debugLabel: 'eno_island_mascot');
  final GlobalKey _islandBoxKey = GlobalKey(debugLabel: 'eno_island_bounds');
  double _lastReportedW = 0;
  double _lastReportedH = 0;
  bool _lastReportedFocusable = false;
  bool _lastReportedCompact = false;

  final _input = TextEditingController();
  final _speech = SpeechToText();
  final _tts = FlutterTts();
  final _interaction = InteractionStateMachine();
  Timer? _submitTimer;
  Timer? _doneTimer;
  bool _retriedEmptyListen = false;
  bool _speechReady = false;
  int _activeSpeechToken = 0;
  String? _lastQuestion;
  String? _friendlyError;

  late final AnimationController _islandAppearCtrl;
  bool _dismissing = false;
  bool _userCollapsed = false;
  bool _showDonePill = false;

  bool _listening = false;
  bool _thinking = false;
  bool _speaking = false;
  bool _showTypeBar = false;
  bool _speakReplies = true;
  double _soundLevel = 0.0;

  AssistVoicePreset _voicePreset = AssistVoicePreset.lewis;
  String _transcript = '';
  String _reply = '';

  InferenceMode _activeMode = InferenceMode.cloud;
  LocalPairingConfig? _pairing;
  CloudProvider _provider = CloudProvider.modeluxai;
  String _apiKey = '';
  String _model = '';
  String _mode = 'Normal';

  MascotEngine get _mascot => MascotEngine.instance;

  DynamicIslandMode get _islandMode {
    if (_showDonePill && !_listening && !_thinking) {
      return DynamicIslandMode.compactDone;
    }
    if (_thinking) {
      return _userCollapsed
          ? DynamicIslandMode.compactThinking
          : DynamicIslandMode.compactThinking;
    }
    if (_listening) {
      return DynamicIslandMode.expandedListening;
    }
    if (_speaking && _userCollapsed) {
      return DynamicIslandMode.collapsedSpeaking;
    }
    if (_reply.isNotEmpty) {
      return _userCollapsed
          ? DynamicIslandMode.collapsedSpeaking
          : DynamicIslandMode.expandedSpeaking;
    }
    return DynamicIslandMode.expandedIdle;
  }

  bool get _isCompactPill =>
      _islandMode == DynamicIslandMode.compactThinking ||
      _islandMode == DynamicIslandMode.collapsedSpeaking ||
      _islandMode == DynamicIslandMode.compactDone;

  @override
  void initState() {
    super.initState();
    _islandAppearCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
    )..forward();
    unawaited(_init());
  }

  Future<void> _init() async {
    await _mascot.initialize();
    _mascot.setAppLifecycleActive(true);
    // Bear wakes up smoothly as the island emerges from the camera cutout.
    _mascot.stateMachine.transitionTo(
      MascotState.waking,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      durationMs: 1100,
      nextOnExpiry: MascotState.idle,
      force: true,
    );
    await _loadConfig();
    await _configureVoice(_voicePreset);
    String? launchAction;
    try {
      launchAction = await _assistChannel.invokeMethod<String>('initialAction');
    } catch (_) {}
    if (!mounted) return;
    if (launchAction == 'photo') {
      unawaited(_openCameraForQuestion('What do you see in this photo?'));
      return;
    }
    if (widget.autoListen) {
      // Allow Power-button haptic/audio focus to settle before opening the mic.
      await Future<void>.delayed(const Duration(milliseconds: 380));
      if (mounted) await _startListening();
    }
  }

  Future<void> _loadConfig() async {
    try {
      final savedVoice = await _storage.read(key: _voiceKey);
      if (savedVoice == AssistVoicePreset.lucy.name) {
        _voicePreset = AssistVoicePreset.lucy;
      } else if (savedVoice == AssistVoicePreset.lewis.name) {
        _voicePreset = AssistVoicePreset.lewis;
      }
      final localRaw = await _storage.read(key: _localKey);
      if (localRaw != null) {
        final decoded = jsonDecode(localRaw);
        if (decoded is Map<String, dynamic>) {
          if (decoded['active_mode'] == 'local') {
            _activeMode = InferenceMode.local;
          }
          if (decoded['pairing'] is Map<String, dynamic>) {
            _pairing = LocalPairingConfig.fromJson(
              decoded['pairing'] as Map<String, dynamic>,
            );
          }
        }
      }
      final cloudRaw = await _storage.read(key: _cloudKey);
      if (cloudRaw != null) {
        final data = jsonDecode(cloudRaw);
        if (data is Map<String, dynamic>) {
          _apiKey = (data['key'] as String?) ?? '';
          _model = (data['model'] as String?) ?? '';
          _mode = (data['mode'] as String?) ?? 'Normal';
          final savedPersona = (data['persona'] as String?) ?? '';
          if (savedVoice == null &&
              savedPersona.toLowerCase().startsWith('lucy')) {
            _voicePreset = AssistVoicePreset.lucy;
          }
          final prov = data['provider'] as String?;
          if (prov != null) {
            _provider = CloudProvider.values.firstWhere(
              (p) => p.name == prov,
              orElse: () => CloudProvider.modeluxai,
            );
          }
        }
      }
    } catch (_) {
      // Safe defaults in unit tests.
    }
    _mascot.setPersona(_voicePreset.persona);
    if (mounted) setState(() {});
  }

  Future<void> _configureVoice(AssistVoicePreset preset) async {
    await configureEnoVoice(
      _tts,
      persona: preset.persona,
      savedAssistVoice: preset.name,
    );
  }

  Future<void> _toggleVoicePreset() async {
    final next = _voicePreset == AssistVoicePreset.lewis
        ? AssistVoicePreset.lucy
        : AssistVoicePreset.lewis;
    setState(() => _voicePreset = next);
    _mascot.setPersona(next.persona);
    try {
      await _storage.write(key: _voiceKey, value: next.name);
    } catch (_) {}
    await _configureVoice(next);
  }

  void _scheduleAutoSubmit(String text) {
    _submitTimer?.cancel();
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    // Allow natural breathing pauses between sentences before auto-submitting.
    _submitTimer = Timer(const Duration(milliseconds: 1600), () {
      if (!mounted || _thinking) return;
      final full = _interaction.stitchedTranscript.isNotEmpty
          ? _interaction.stitchedTranscript
          : _transcript.trim();
      if (full.isNotEmpty) {
        unawaited(_stopAndAsk(full));
      }
    });
  }

  Future<void> _startListening({bool keepPreviousTranscript = false}) async {
    // Support barge-in: interrupt ongoing speech or processing cleanly.
    if (_speaking || _thinking) {
      _interaction.interrupt();
      unawaited(_stopTts());
      if (mounted) {
        setState(() {
          _thinking = false;
          _speaking = false;
        });
      }
    }
    if (_listening) return;
    _submitTimer?.cancel();
    _doneTimer?.cancel();
    final token = _interaction.beginListening(
      clearTranscript: !keepPreviousTranscript,
    );
    _activeSpeechToken = token;
    _retriedEmptyListen = false;
    setState(() {
      _showDonePill = false;
      _userCollapsed = false;
      _friendlyError = null;
    });
    try {
      // Cancel any stale Android SpeechRecognizer session to prevent ERROR_RECOGNIZER_BUSY.
      try {
        await _speech.cancel();
      } catch (_) {}
      final ok = _speechReady
          ? true
          : await _speech.initialize(
              onError: (err) {
                if (!mounted || _activeSpeechToken != token) return;
                final captured = _interaction.stitchedTranscript.isNotEmpty
                    ? _interaction.stitchedTranscript
                    : _transcript.trim();
                _mascot.notifyListening(false);
                setState(() {
                  _listening = false;
                  _soundLevel = 0.0;
                });
                if (captured.isNotEmpty) {
                  _scheduleAutoSubmit(captured);
                } else if (!_retriedEmptyListen) {
                  _retriedEmptyListen = true;
                  unawaited(
                    Future<void>.delayed(
                      const Duration(milliseconds: 420),
                      () {
                        if (mounted &&
                            !_thinking &&
                            _reply.isEmpty &&
                            _activeSpeechToken == token) {
                          return _startListening(keepPreviousTranscript: true);
                        }
                        return Future<void>.value();
                      },
                    ),
                  );
                } else {
                  _interaction.fail('Could not hear speech. Tap Ask again or Type.');
                  setState(
                    () => _friendlyError =
                        'I did not catch that. Tap Ask again or Type.',
                  );
                }
              },
              onStatus: (s) {
                if (!mounted || _activeSpeechToken != token) return;
                if ((s == 'done' || s == 'notListening') && _listening) {
                  _mascot.notifyListening(false);
                  final captured = _interaction.stitchedTranscript.isNotEmpty
                      ? _interaction.stitchedTranscript
                      : _transcript.trim();
                  setState(() {
                    _listening = false;
                    _soundLevel = 0.0;
                  });
                  if (captured.isNotEmpty && !_thinking) {
                    _scheduleAutoSubmit(captured);
                  }
                }
              },
            );
      if (!ok || !mounted || _activeSpeechToken != token) {
        _interaction.fail('Microphone access is needed for voice input.');
        if (mounted) {
          setState(
            () => _friendlyError =
                'Allow microphone permission or tap Type to message ENO.',
          );
        }
        return;
      }
      _speechReady = true;
      unawaited(_stopTts());
      _mascot.notifyListening(true);
      setState(() {
        _listening = true;
        if (!keepPreviousTranscript) _transcript = '';
        _soundLevel = 0.25;
      });
      await _speech.listen(
        localeId: _voicePreset.locale.replaceAll('-', '_'),
        listenOptions: SpeechListenOptions(
          listenMode: ListenMode.dictation,
          partialResults: true,
          cancelOnError: false,
        ),
        onSoundLevelChange: (level) {
          if (!mounted || !_listening || _activeSpeechToken != token) return;
          final norm = ((level + 2.0) / 12.0).clamp(0.12, 1.0);
          setState(() => _soundLevel = norm);
        },
        onResult: (res) {
          if (!mounted || _activeSpeechToken != token) return;
          _submitTimer?.cancel();
          final words = res.recognizedWords.trim();
          if (words.isNotEmpty) {
            _retriedEmptyListen = true;
            if (res.finalResult) {
              _interaction.commitSegment(token, words);
            } else {
              _interaction.updatePartialTranscript(token, words);
            }
            setState(() => _transcript = _interaction.stitchedTranscript);
          }
          if (res.finalResult && _interaction.stitchedTranscript.isNotEmpty) {
            _scheduleAutoSubmit(_interaction.stitchedTranscript);
          }
        },
        pauseFor: const Duration(seconds: 5),
        listenFor: const Duration(seconds: 60),
      );
    } catch (_) {
      _speechReady = false;
      _mascot.notifyListening(false);
      _interaction.fail('Voice input restarted. Ready when you are.');
      if (mounted) {
        setState(() {
          _listening = false;
          _soundLevel = 0.0;
          _friendlyError = 'Voice input had a hiccup. Tap Ask again or Type.';
        });
      }
    }
  }

  Future<void> _stopAndAsk(String text) async {
    _submitTimer?.cancel();
    if (_listening) {
      try {
        await _speech.stop();
      } catch (_) {}
      _mascot.notifyListening(false);
      if (mounted) {
        setState(() {
          _listening = false;
          _soundLevel = 0.0;
        });
      }
    }
    if (text.isNotEmpty) {
      await _ask(text);
    }
  }

  Future<void> _openCameraForQuestion(String question) async {
    unawaited(_stopAudio());
    _mascot.notifyToolRequested('camera');
    if (!mounted) return;
    final decision = await showModalBottomSheet<CameraDecision>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => CameraSheet(
        question: question,
        createSession: widget.createPhotoSession,
        provider: _provider,
        model: _model.isNotEmpty ? _model : visionModel,
        livePreview: true,
      ),
    );
    if (!mounted) return;
    if (decision?.photo case final Uint8List photo) {
      await _ask(question, photo: photo);
    } else {
      _mascot.notifyThinking(false);
    }
  }

  Future<String?> _gatherAndroidToolContext(String question) async {
    final notes = <String>[];
    try {
      if (_calendarReadQuery.hasMatch(question)) {
        final res = await _toolsChannel.invokeMethod<String>('readCalendar');
        if (res != null && res.isNotEmpty) notes.add(res);
      }
      if (_healthQuery.hasMatch(question)) {
        final res = await _toolsChannel.invokeMethod<String>('readHealth');
        if (res != null && res.isNotEmpty) notes.add(res);
      }
    } catch (_) {}
    return notes.isEmpty ? null : notes.join('\n');
  }

  Future<void> _ask(String question, {Uint8List? photo}) async {
    final trimmed = question.trim();
    if (trimmed.isEmpty) return;

    // Barge-in: if user submits a new message while speaking or thinking,
    // interrupt cleanly rather than ignoring input.
    if (_speaking || _thinking) {
      _interaction.interrupt();
      unawaited(_stopTts());
    }

    if (photo == null && needsCamera(trimmed)) {
      await _openCameraForQuestion(trimmed);
      return;
    }

    _input.clear();
    _doneTimer?.cancel();
    _lastQuestion = trimmed;
    final procToken = _interaction.beginProcessing(
      onTimeout: () {
        if (!mounted) return;
        _mascot.notifyThinking(false);
        setState(() {
          _thinking = false;
          _friendlyError = 'That took too long. Tap Retry to try again.';
        });
      },
    );
    _mascot.notifyListening(false);
    _mascot.notifyThinking(true, detail: photo != null ? 'vision' : 'chat');
    setState(() {
      _thinking = true;
      _showTypeBar = false;
      _showDonePill = false;
      _userCollapsed = false;
      _friendlyError = null;
      _transcript = trimmed;
    });

    if (photo == null && widget.answerOverride == null) {
      final calReply = await tryExecuteAndroidCalendarMutation(trimmed);
      if (calReply != null && mounted) {
        final failed = calReply.startsWith("I couldn't");
        _mascot.notifyThinking(false);
        if (failed) {
          _mascot.notifyToolFailed('calendar');
        } else {
          _mascot.notifyToolCompleted('calendar');
        }
        setState(() {
          _thinking = false;
          _reply = calReply;
          _showDonePill = !failed;
        });
        if (_speakReplies && calReply.isNotEmpty) {
          await _speak(calReply);
        }
        return;
      }
    }

    final toolContext = photo == null
        ? await _gatherAndroidToolContext(trimmed)
        : null;
    final mascotContext = _mascot.buildAssistantContext();
    final combinedContext = [
      if (toolContext != null) '[Live Android context]\n$toolContext',
      ?mascotContext,
    ].join('\n\n');
    final promptForModel = combinedContext.isEmpty
        ? trimmed
        : '$trimmed\n\n$combinedContext';

    String answer;
    var failed = false;
    try {
      if (widget.answerOverride != null) {
        answer = await widget.answerOverride!(trimmed, photo: photo);
      } else if (_activeMode == InferenceMode.local) {
        final cfg = _pairing;
        if (cfg == null) {
          failed = true;
          answer =
              'Local Mode is not paired yet. Open ENO AI settings to pair your Mac or switch to Cloud Mode.';
        } else {
          answer = await localShortcutAnswer(
            cfg,
            promptForModel,
            persona: _voicePreset.persona,
            mode: _mode,
            jpeg: photo,
          );
        }
      } else {
        if (_apiKey.trim().isEmpty || _model.trim().isEmpty) {
          failed = true;
          answer =
              'Add your API key in ENO AI → Settings → Cloud Mode first.';
        } else {
          final targetModel = photo == null
              ? _model
              : _provider.photoModel(_model);
          answer = await CloudTurn().send(
            _apiKey,
            targetModel,
            cloudMessages(
              _voicePreset.persona,
              _mode,
              const [],
              promptForModel,
              photo: photo,
              allowCameraRequest: photo == null,
            ),
            provider: _provider,
          );
        }
      }
    } catch (_) {
      failed = true;
      answer = 'ENO could not finish that request right now. Please try again.';
    }

    if (!mounted || _interaction.sessionToken != procToken) return;
    _mascot.notifyThinking(false);

    final parsed = parseCameraRequest(answer);
    final cleanAnswer = parsed.cleanText;

    if (parsed.requested && photo == null) {
      _interaction.finishToIdle(expectedToken: procToken);
      setState(() {
        _thinking = false;
        if (cleanAnswer.isNotEmpty) _reply = cleanAnswer;
      });
      if (cleanAnswer.isNotEmpty &&
          _speakReplies &&
          widget.answerOverride == null) {
        await _speak(cleanAnswer, waitForCompletion: true);
      }
      if (!mounted) return;
      await _openCameraForQuestion(trimmed);
      return;
    }

    _mascot.applyEmotionalContextFromText(cleanAnswer, isError: failed);
    if (failed) {
      _interaction.fail(cleanAnswer);
    } else {
      _interaction.beginResponding(procToken);
    }
    setState(() {
      _thinking = false;
      _reply = cleanAnswer;
      _friendlyError = failed ? cleanAnswer : null;
    });

    if (_speakReplies &&
        widget.answerOverride == null &&
        cleanAnswer.isNotEmpty) {
      await _speak(cleanAnswer);
    }
    _interaction.finishToIdle(expectedToken: procToken);
  }

  /// Hands off the live island to Android's non-blocking top Dynamic Island
  /// overlay (`TYPE_APPLICATION_OVERLAY`) so the user can browse Instagram,
  /// Chrome, WhatsApp, etc. normally while ENO remains accessible at the top.
  Future<void> _pinToFloatingOverlay() async {
    final hasPerm = await _mascot.hasAndroidOverlayPermission();
    if (!hasPerm) {
      await _mascot.requestAndroidOverlayPermission();
      return;
    }
    try {
      final handedOff =
          await _assistChannel.invokeMethod<bool>('handOffToOverlay', {
            'status': _thinking
                ? 'Thinking'
                : _listening
                ? 'Listening'
                : _showDonePill
                ? 'Done ✓'
                : 'eno.',
            'reply': _reply,
          }) ??
          false;
      if (handedOff) return;
    } catch (_) {}
    await _mascot.setAndroidFloatingOverlayEnabled(true);
    await _dismiss();
  }

  void _syncNativeWindowBounds({required bool compact}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box =
          _islandBoxKey.currentContext?.findRenderObject() as RenderBox?;
      final w = box != null ? (box.size.width + 24.0) : (compact ? 228.0 : 380.0);
      final h = box != null ? (box.size.height + 24.0) : (compact ? 54.0 : 240.0);
      final focusable = _showTypeBar;
      if ((w - _lastReportedW).abs() < 2 &&
          (h - _lastReportedH).abs() < 2 &&
          focusable == _lastReportedFocusable &&
          compact == _lastReportedCompact) {
        return;
      }
      _lastReportedW = w;
      _lastReportedH = h;
      _lastReportedFocusable = focusable;
      _lastReportedCompact = compact;
      unawaited(
        _assistChannel
            .invokeMethod<void>('setWindowBounds', {
              'widthDp': w,
              'heightDp': h,
              'focusable': focusable,
              'compact': compact,
            })
            .catchError((_) {}),
      );
      unawaited(
        _assistChannel
            .invokeMethod<void>('syncIslandContent', {
              'status': _thinking
                  ? 'Thinking'
                  : _listening
                  ? 'Listening'
                  : _showDonePill
                  ? 'Done ✓'
                  : 'eno.',
              'reply': _reply,
            })
            .catchError((_) {}),
      );
    });
  }

  Future<void> _speak(String text, {bool waitForCompletion = false}) async {
    if (text.trim().isEmpty) return;
    try {
      await _configureVoice(_voicePreset);
      _tts.setProgressHandler((_, _, _, word) {
        _mascot.notifySpeechWordProgress(word);
      });
      _tts.setCompletionHandler(() {
        _mascot.notifySpeechStopped();
        if (mounted) setState(() => _speaking = false);
      });
      _mascot.notifySpeechStarted();
      if (mounted) setState(() => _speaking = true);
      await _tts.awaitSpeakCompletion(waitForCompletion);
      await _tts.stop();
      await _tts.speak(text);
    } catch (_) {
      _mascot.notifySpeechStopped();
      if (mounted) setState(() => _speaking = false);
    }
  }

  Future<void> _stopTts() async {
    _mascot.notifySpeechStopped();
    if (mounted && _speaking) setState(() => _speaking = false);
    try {
      await _tts.stop();
    } catch (_) {}
  }

  Future<void> _stopAudio() async {
    _mascot.notifyListening(false);
    try {
      await _speech.stop();
    } catch (_) {}
    await _stopTts();
  }

  Future<void> _dismiss() async {
    if (_dismissing) return;
    _dismissing = true;
    unawaited(_stopAudio());
    if (widget.onDismiss != null) {
      widget.onDismiss!();
      return;
    }
    // Bear waves gently as the island retracts back into the camera cutout.
    _mascot.stateMachine.transitionTo(
      MascotState.waking,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      durationMs: 320,
      force: true,
    );
    try {
      await _islandAppearCtrl.reverse();
    } catch (_) {}
    try {
      await _assistChannel.invokeMethod<void>('dismiss');
    } catch (_) {}
  }

  @override
  void dispose() {
    _submitTimer?.cancel();
    _doneTimer?.cancel();
    _interaction.dispose();
    _islandAppearCtrl.dispose();
    _mascot.notifyListening(false);
    _mascot.notifyThinking(false);
    _mascot.notifySpeechStopped();
    _input.dispose();
    super.dispose();
  }

  /// Splits a reply into a bold lead sentence and softer follow-up body,
  /// matching Image 3 ("You have two classes today." / "Want me to read...").
  (String, String) _splitReplyLead(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return ('', '');
    final idx = trimmed.indexOf(RegExp(r'(?<=[.!?])\s+|\n'));
    if (idx <= 0 || idx >= trimmed.length - 1) return (trimmed, '');
    return (trimmed.substring(0, idx).trim(), trimmed.substring(idx).trim());
  }

  @override
  Widget build(BuildContext context) {
    final mode = _islandMode;
    final compact = _isCompactPill;
    final media = MediaQuery.of(context);
    final topInset = media.padding.top;
    final reduceAnim = media.disableAnimations;
    final bearSize = compact ? 22.0 : 58.0;

    // Single continuous LivingEnoBear instance preserved across all transitions.
    final livingBear = LivingEnoBear(
      key: _mascotKey,
      size: bearSize,
      engine: _mascot,
      allowGestures: true,
      onLongPress: () => _mascot.handleStroke(),
    );

    final (leadLine, bodyLine) = _splitReplyLead(_reply);
    _syncNativeWindowBounds(compact: compact);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.only(
            top: compact
                ? (topInset > 24 ? (topInset - 36) / 2 : 4.0).clamp(2.0, 10.0)
                : 4.0,
            left: 10,
            right: 10,
          ),
          child: ScaleTransition(
            scale: CurvedAnimation(
              parent: _islandAppearCtrl,
              curve: Curves.easeOutCubic,
            ),
            alignment: Alignment.topCenter,
            child: AnimatedContainer(
              key: _islandBoxKey,
              duration: reduceAnim
                  ? Duration.zero
                  : const Duration(milliseconds: 340),
              curve: Curves.easeOutCubic,
              constraints: BoxConstraints(
                maxWidth: compact ? 228 : 400,
                minWidth: compact ? 186 : 296,
              ),
              decoration: BoxDecoration(
                color: _kIslandBlack,
                borderRadius: BorderRadius.circular(compact ? 22 : 30),
                border: Border.all(color: _kIslandBorder, width: 1.0),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x55000000),
                    blurRadius: 20,
                    offset: Offset(0, 8),
                  ),
                ],
              ),
              padding: compact
                  ? const EdgeInsets.symmetric(horizontal: 12, vertical: 6)
                  : const EdgeInsets.fromLTRB(18, 14, 16, 14),
              child: AnimatedSize(
                duration: reduceAnim
                    ? Duration.zero
                    : const Duration(milliseconds: 300),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: ClipRect(
                  child: compact
                      ? _buildCompactPill(mode, livingBear)
                      : _buildExpandedIsland(
                          mode,
                          livingBear,
                          leadLine,
                          bodyLine,
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Compact Dynamic Island Pill (Thinking / Collapsed Speaking / Done ✓).
  /// Bear on the left (22 dp, interactive), camera cutout space in the middle,
  /// live status/waveform on the right. Tapping the status expands the island;
  /// tapping the bear pets it without interrupting anything.
  Widget _buildCompactPill(DynamicIslandMode mode, Widget livingBear) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        livingBear,
        const SizedBox(width: 26), // Breathing room for top punch-hole camera
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              setState(() {
                _userCollapsed = false;
                _showDonePill = false;
              });
            },
            child: Align(
              alignment: Alignment.centerRight,
              heightFactor: 1.0,
              child: switch (mode) {
                DynamicIslandMode.compactThinking => const Text(
                  'Thinking',
                  maxLines: 1,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.1,
                  ),
                ),
                DynamicIslandMode.compactDone => const Text(
                  'Done ✓',
                  maxLines: 1,
                  style: TextStyle(
                    color: _kDoneMint,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                _ => _GoldWaveformBars(
                  active: _speaking,
                  level: _mascot.mouthOpenness.clamp(0.25, 1.0),
                  barCount: 5,
                  maxHeight: 16,
                ),
              },
            ),
          ),
        ),
      ],
    );
  }

  /// Expanded Dynamic Island (Listening / Speaking / Idle).
  Widget _buildExpandedIsland(
    DynamicIslandMode mode,
    Widget livingBear,
    String leadLine,
    String bodyLine,
  ) {
    final isListening = mode == DynamicIslandMode.expandedListening;
    final hasReply = _reply.isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Top row: Living Bear (left) + Headline/Wordmark + Live Gold Waveform
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            livingBear,
            const SizedBox(width: 14),
            Expanded(
              child: isListening
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          "I'm listening",
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                          ),
                        ),
                        const SizedBox(height: 8),
                        _GoldWaveformBars(
                          active: true,
                          level: _soundLevel,
                          barCount: 11,
                          maxHeight: 28,
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        Flexible(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => setState(() => _userCollapsed = true),
                            child: const Text(
                              'eno.',
                              maxLines: 1,
                              overflow: TextOverflow.clip,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.3,
                              ),
                            ),
                          ),
                        ),
                        const Spacer(),
                        if (_speaking || hasReply)
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: _GoldWaveformBars(
                                active: _speaking,
                                level: _speaking
                                    ? _mascot.mouthOpenness.clamp(0.25, 1.0)
                                    : 0.25,
                                barCount: 7,
                                maxHeight: 22,
                              ),
                            ),
                          ),
                        const SizedBox(width: 4),
                        if (hasReply)
                          IconButton(
                            tooltip: 'Float while using phone',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 26,
                              minHeight: 26,
                            ),
                            icon: const Icon(
                              Icons.picture_in_picture_alt_rounded,
                              color: _kWaveGold,
                              size: 16,
                            ),
                            onPressed: _pinToFloatingOverlay,
                          ),
                        IconButton(
                          tooltip: 'Collapse to pill',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 26,
                            minHeight: 26,
                          ),
                          icon: const Icon(
                            Icons.keyboard_arrow_up_rounded,
                            color: _kTextMuted,
                            size: 20,
                          ),
                          onPressed: () =>
                              setState(() => _userCollapsed = true),
                        ),
                        IconButton(
                          tooltip: 'Dismiss',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 26,
                            minHeight: 26,
                          ),
                          icon: const Icon(
                            Icons.close_rounded,
                            color: _kTextMuted,
                            size: 17,
                          ),
                          onPressed: _dismiss,
                        ),
                      ],
                    ),
            ),
          ],
        ),

        // Listening footer row (Image 1: "Speak naturally..." + Stop square)
        if (isListening) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Text(
                  _transcript.isNotEmpty ? _transcript : 'Speak naturally...',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _kTextMuted,
                    fontSize: 14.5,
                    height: 1.3,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              GestureDetector(
                onTap: () => _stopAndAsk(_transcript.trim()),
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE2E2E2),
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ),
            ],
          ),
        ],

        // Speaking / Reply content (Image 3: bold white lead + soft follow-up)
        if (!isListening && hasReply) ...[
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 210),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    leadLine,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 17.5,
                      fontWeight: FontWeight.w600,
                      height: 1.32,
                    ),
                  ),
                  if (bodyLine.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    SelectableText(
                      bodyLine,
                      style: const TextStyle(
                        color: _kTextMuted,
                        fontSize: 15,
                        height: 1.38,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],

        // Friendly error recovery strip with one-tap Retry
        if (!isListening && _friendlyError != null) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  _friendlyError!,
                  style: const TextStyle(color: Color(0xFFF3B3A6), fontSize: 13),
                ),
              ),
              if (_lastQuestion != null)
                TextButton(
                  onPressed: () => _ask(_lastQuestion!),
                  child: const Text(
                    'Retry',
                    style: TextStyle(color: _kWaveGold, fontSize: 13),
                  ),
                ),
            ],
          ),
        ],

        // Inline Type bar when opened
        if (_showTypeBar) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  autofocus: true,
                  style: const TextStyle(color: Colors.white, fontSize: 14.5),
                  textInputAction: TextInputAction.send,
                  onSubmitted: _ask,
                  decoration: InputDecoration(
                    hintText: 'Ask ENO anything…',
                    hintStyle: const TextStyle(color: _kTextMuted),
                    isDense: true,
                    filled: true,
                    fillColor: const Color(0xFF1A1D1C),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                style: IconButton.styleFrom(
                  backgroundColor: _kWaveGold,
                  foregroundColor: _kIslandBlack,
                ),
                tooltip: 'Send',
                onPressed: () => _ask(_input.text),
                icon: const Icon(Icons.arrow_upward, size: 18),
              ),
            ],
          ),
        ],

        // Compact dark-island action bar (preserves Ask / Type / Photo / Voice)
        if (!isListening) ...[
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _IslandPillButton(
                icon: Icons.mic_none_rounded,
                label: 'Ask again',
                onTap: _startListening,
              ),
              _IslandPillButton(
                icon: Icons.keyboard_alt_outlined,
                label: 'Type',
                onTap: () => setState(() => _showTypeBar = !_showTypeBar),
              ),
              _IslandPillButton(
                icon: Icons.camera_alt_outlined,
                label: 'Photo',
                onTap: () => _openCameraForQuestion(
                  _transcript.trim().isNotEmpty
                      ? _transcript.trim()
                      : 'What do you see in this photo?',
                ),
              ),
              _IslandPillButton(
                icon: _speakReplies
                    ? Icons.volume_up_rounded
                    : Icons.volume_off_rounded,
                label: _speakReplies ? 'Voice on' : 'Muted',
                highlight: _speakReplies,
                onTap: () {
                  setState(() => _speakReplies = !_speakReplies);
                  if (_speakReplies && _reply.isNotEmpty) {
                    unawaited(_speak(_reply));
                  } else {
                    unawaited(_stopTts());
                  }
                },
              ),
              _IslandPillButton(
                icon: Icons.record_voice_over_outlined,
                label: _voicePreset.label,
                highlight: true,
                onTap: _toggleVoicePreset,
              ),
              const Text(
                'ENO AI',
                style: TextStyle(
                  color: Color(0xFF6E7572),
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _IslandPillButton extends StatelessWidget {
  const _IslandPillButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.highlight = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: highlight ? const Color(0x28E8D59E) : const Color(0xFF191C1B),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 15,
              color: highlight ? _kWaveGold : Colors.white70,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: highlight ? _kWaveGold : Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Animated warm-gold vertical audio waveform bars matching Images 1 & 3.
class _GoldWaveformBars extends StatelessWidget {
  const _GoldWaveformBars({
    required this.active,
    required this.level,
    this.barCount = 9,
    this.maxHeight = 26,
  });

  final bool active;
  final double level;
  final int barCount;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: MascotEngine.instance,
      builder: (context, _) {
        final phase = MascotEngine.instance.breathPhase * 2.8;
        return SizedBox(
          height: maxHeight,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: List.generate(barCount, (i) {
              final centerDist =
                  (i - (barCount - 1) / 2.0).abs() / ((barCount + 1) / 2.0);
              final envelope = (1.0 - centerDist * 0.65).clamp(0.25, 1.0);
              final wave = active
                  ? (0.35 +
                        0.65 *
                            ((math.sin(phase + i * 0.9) + 1.0) * 0.5) *
                            level.clamp(0.25, 1.0))
                  : (0.45 + 0.45 * ((math.sin(i * 1.15 + 0.6) + 1.0) * 0.5));
              final h = (maxHeight * envelope * wave).clamp(4.0, maxHeight);
              return Container(
                width: 3.4,
                height: h,
                margin: const EdgeInsets.symmetric(horizontal: 2.0),
                decoration: BoxDecoration(
                  color: _kWaveGold,
                  borderRadius: BorderRadius.circular(3),
                ),
              );
            }),
          ),
        );
      },
    );
  }
}
