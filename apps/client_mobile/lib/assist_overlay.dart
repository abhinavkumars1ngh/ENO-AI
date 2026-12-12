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
import 'inphone_provider.dart';
import 'interaction_state.dart';
import 'local_shortcut.dart';
import 'mascot/mascot_engine.dart';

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

/// Strictly separated surface presentation state (user-controlled only).
enum SurfacePresentation { compact, expanded }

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

/// Stable, single-surface Dynamic Island assistant overlay.
///
/// Architectural stability guarantees:
/// 1. Three strictly independent state axes:
///    - Assistant activity (`_interaction`: idle/listening/processing/responding/error)
///    - Surface presentation (`_presentation`: compact/expanded — user-controlled ONLY)
///    - Audio waveform (`_soundLevel` ValueNotifier — never triggers setState or window resize)
/// 2. Zero RenderBox measurement loops: native window bounds are updated ONLY
///    when `_presentation` or `_showTypeBar` explicitly changes, using fixed
///    deterministic dimensions.
/// 3. Single continuous [LivingEnoBear] instance (`_mascotKey`) preserved across
///    all compact <-> expanded transitions without recreation or frame reset.
/// 4. No auto-retry listening loops and no automatic expansion on speech/waveform.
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

class _AssistOverlayState extends State<AssistOverlay> {
  static const _assistChannel = MethodChannel('local.eno/assist');
  static const _toolsChannel = MethodChannel('local.eno/android_tools');
  static const _storage = FlutterSecureStorage();
  static const _cloudKey = 'eno.cloud.v1';
  static const _localKey = 'eno.local.v1';
  static const _voiceKey = 'eno.assist.voice.v1';

  // Stable key preserves LivingEnoBear state & animation continuity across
  // every compact <-> expanded Dynamic Island transition.
  final GlobalKey _mascotKey = GlobalKey(debugLabel: 'eno_island_mascot');

  final _input = TextEditingController();
  final _speech = SpeechToText();
  final _tts = FlutterTts();
  final _interaction = InteractionStateMachine();

  // Isolated waveform notifier so 30 Hz mic callbacks NEVER call setState()
  // or resize the parent Dynamic Island window.
  final ValueNotifier<double> _soundLevel = ValueNotifier<double>(0.22);

  Timer? _submitTimer;
  bool _speechReady = false;
  bool _forceOfflineSpeech = false;
  bool _retriedOfflineThisTurn = false;
  int _activeSpeechToken = 0;
  bool _dismissing = false;

  // User-controlled presentation state: starts compact during voice activation
  // so the phone remains unobstructed; never auto-expands on waveform/speech.
  late SurfacePresentation _presentation;
  bool _showDoneBadge = false;
  bool _showTypeBar = false;
  bool _showFitness = false;
  bool _loadingFitness = false;
  Map<String, dynamic>? _healthSummary;
  bool _speakReplies = true;

  AssistVoicePreset _voicePreset = AssistVoicePreset.lewis;
  String _transcript = '';
  String _reply = '';
  String? _lastQuestion;
  String? _friendlyError;

  late final InPhoneController _inPhone = InPhoneController(storage: _storage);
  InferenceMode _activeMode = InferenceMode.cloud;
  LocalPairingConfig? _pairing;
  CloudProvider _provider = CloudProvider.modeluxai;
  String _apiKey = '';
  String _model = '';
  String _mode = 'Normal';

  MascotEngine get _mascot => MascotEngine.instance;
  bool get _isCompact => _presentation == SurfacePresentation.compact;
  bool get _listening => _interaction.isListening;
  bool get _thinking => _interaction.isProcessing;
  bool get _speaking => _interaction.isResponding;

  @override
  void initState() {
    super.initState();
    // Voice activation starts directly in the stable compact pill (no flashes).
    // Manual non-autoListen launch (e.g. tests or explicit open) starts expanded.
    _presentation = widget.autoListen
        ? SurfacePresentation.compact
        : SurfacePresentation.expanded;
    _interaction.addListener(_onInteractionChanged);
    unawaited(_init());
  }

  void _onInteractionChanged() {
    if (!mounted) return;
    setState(() {});
    _syncOverlayTextOnly();
  }

  Future<void> _init() async {
    _pushDeterministicWindowBounds();
    await _mascot.initialize();
    _mascot.setAppLifecycleActive(true);
    await _loadConfig();
    await _configureVoice(_voicePreset);

    String? launchAction;
    try {
      launchAction = await _assistChannel.invokeMethod<String>('initialAction');
    } catch (_) {}
    if (!mounted) return;

    if (launchAction == 'photo') {
      _setPresentation(SurfacePresentation.expanded);
      unawaited(_openCameraForQuestion('What do you see in this photo?'));
      return;
    }
    if (widget.autoListen) {
      // Single clean start into compact listening — no intermediate idle flash.
      await _startListening();
    }
  }

  /// Updates native WindowManager bounds ONLY on explicit presentation/keyboard
  /// changes, with fixed deterministic dimensions (never from build() or audio).
  void _pushDeterministicWindowBounds() {
    final compact = _isCompact;
    final focusable = !compact && _showTypeBar;
    final widthDp = compact ? 232.0 : 376.0;
    final extraH = (_showTypeBar ? 58.0 : 0.0) + (_showFitness ? 86.0 : 0.0);
    final heightDp = compact ? 48.0 : (352.0 + extraH);
    unawaited(
      _assistChannel
          .invokeMethod<void>('setWindowBounds', {
            'widthDp': widthDp,
            'heightDp': heightDp,
            'focusable': focusable,
            'compact': compact,
          })
          .catchError((_) {}),
    );
  }

  void _syncOverlayTextOnly() {
    final status = _thinking
        ? 'Thinking'
        : _listening
        ? 'Listening'
        : _showDoneBadge
        ? 'Done ✓'
        : 'eno.';
    unawaited(
      _assistChannel
          .invokeMethod<void>('syncIslandContent', {
            'status': status,
            'reply': _reply,
          })
          .catchError((_) {}),
    );
  }

  void _setPresentation(SurfacePresentation next) {
    if (_presentation == next) return;
    setState(() {
      _presentation = next;
      if (next == SurfacePresentation.compact) {
        _showTypeBar = false;
        _showFitness = false;
      } else {
        _showDoneBadge = false;
      }
    });
    _pushDeterministicWindowBounds();
  }

  Future<void> _refreshFitness({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loadingFitness = true);
    try {
      final raw = await _toolsChannel.invokeMethod<Object?>('getHealthSummary');
      if (!mounted) return;
      if (raw is Map) {
        setState(() {
          _healthSummary = Map<String, dynamic>.from(
            raw.map((k, v) => MapEntry('$k', v)),
          );
          _loadingFitness = false;
        });
        return;
      }
    } catch (_) {}
    if (!silent && mounted) setState(() => _loadingFitness = false);
  }

  Future<void> _cycleEngineMode() async {
    final next = switch (_activeMode) {
      InferenceMode.cloud => InferenceMode.inPhone,
      InferenceMode.inPhone =>
        _pairing != null ? InferenceMode.local : InferenceMode.cloud,
      InferenceMode.local => InferenceMode.cloud,
    };
    setState(() {
      _activeMode = next;
      _friendlyError = null;
    });
    unawaited(_inPhone.setSavedActiveMode(next.name));
    if (next == InferenceMode.inPhone) {
      unawaited(_inPhone.refreshAll());
    }
  }

  String get _engineChipLabel => switch (_activeMode) {
    InferenceMode.inPhone =>
      _inPhone.isReady ? 'InPhone · Offline' : 'InPhone',
    InferenceMode.local => 'Mac Local',
    InferenceMode.cloud => 'Cloud',
  };

  Future<void> _loadConfig() async {
    await _inPhone.init();
    unawaited(_refreshFitness(silent: true));
    try {
      final savedNativeMode = await _inPhone.getSavedActiveMode();
      if (savedNativeMode == 'inPhone') {
        _activeMode = InferenceMode.inPhone;
      } else if (savedNativeMode == 'local') {
        _activeMode = InferenceMode.local;
      }
    } catch (_) {}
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
          } else if (decoded['active_mode'] == 'inPhone') {
            _activeMode = InferenceMode.inPhone;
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
    } catch (_) {}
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

  void _scheduleAutoSubmit(
    int token, {
    Duration delay = const Duration(milliseconds: 2200),
  }) {
    _submitTimer?.cancel();
    final full = _interaction.stitchedTranscript.trim();
    if (full.isEmpty) return;
    _submitTimer = Timer(delay, () {
      if (!mounted || _activeSpeechToken != token || _thinking) return;
      final latest = _interaction.stitchedTranscript.trim();
      if (latest.isNotEmpty) {
        unawaited(_stopAndAsk(latest));
      }
    });
  }

  Future<void> _startListening({bool forceOnDevice = false}) async {
    // Idempotent guard: Listening -> Listening is a no-op.
    if (_listening) return;

    // Barge-in if currently speaking or processing.
    if (_speaking || _thinking) {
      _interaction.interrupt();
      unawaited(_stopTts());
    }

    _submitTimer?.cancel();
    if (!forceOnDevice) {
      _retriedOfflineThisTurn = false;
    }
    final useOnDevice =
        forceOnDevice ||
        _forceOfflineSpeech ||
        _activeMode == InferenceMode.inPhone;
    final token = _interaction.beginListening(clearTranscript: true);
    _activeSpeechToken = token;
    _soundLevel.value = 0.25;
    setState(() {
      _showDoneBadge = false;
      _friendlyError = null;
      _transcript = '';
    });

    try {
      try {
        await _speech.cancel();
      } catch (_) {}

      final ok = _speechReady
          ? true
          : await _speech.initialize(
              onError: (err) {
                final curToken = _activeSpeechToken;
                if (!mounted || !_listening) return;
                _mascot.notifyListening(false);
                _soundLevel.value = 0.15;
                final captured = _interaction.stitchedTranscript.trim();
                if (captured.isNotEmpty) {
                  _interaction.finishToIdle(expectedToken: curToken);
                  unawaited(_ask(captured));
                  return;
                }
                final msg = err.errorMsg.toLowerCase();
                final isNetErr = msg.contains('network');
                if (isNetErr && !_retriedOfflineThisTurn) {
                  _retriedOfflineThisTurn = true;
                  _forceOfflineSpeech = true;
                  _interaction.finishToIdle(expectedToken: curToken);
                  unawaited(_startListening(forceOnDevice: true));
                  return;
                }
                _interaction.finishToIdle(expectedToken: curToken);
                if (isNetErr || _activeMode == InferenceMode.inPhone) {
                  setState(() {
                    _presentation = SurfacePresentation.expanded;
                    _showTypeBar = true;
                    _friendlyError =
                        'Offline voice unavailable — type below (InPhone works offline).';
                  });
                  _pushDeterministicWindowBounds();
                }
              },
              onStatus: (s) {
                final curToken = _activeSpeechToken;
                if (!mounted) return;
                if ((s == 'done' || s == 'notListening') && _listening) {
                  _mascot.notifyListening(false);
                  _soundLevel.value = 0.15;
                  final captured = _interaction.stitchedTranscript.trim();
                  if (captured.isNotEmpty) {
                    // Brief grace period so any trailing finalResult words arrive first.
                    _scheduleAutoSubmit(
                      curToken,
                      delay: const Duration(milliseconds: 700),
                    );
                  } else {
                    _interaction.finishToIdle(expectedToken: curToken);
                  }
                }
              },
            );

      if (!ok || !mounted || _activeSpeechToken != token) {
        _interaction.fail('Allow microphone access or tap Type.');
        if (mounted) {
          setState(
            () => _friendlyError = 'Allow microphone access or tap Type.',
          );
        }
        return;
      }

      _speechReady = true;
      unawaited(_stopTts());
      _mascot.notifyListening(true);

      await _speech.listen(
        localeId: useOnDevice ? null : _voicePreset.locale.replaceAll('-', '_'),
        listenOptions: SpeechListenOptions(
          listenMode: ListenMode.dictation,
          partialResults: true,
          cancelOnError: false,
          onDevice: useOnDevice,
        ),
        onSoundLevelChange: (level) {
          if (_activeSpeechToken != token || !_listening) return;
          // ValueNotifier update ONLY — zero setState, zero layout/window resize.
          _soundLevel.value = ((level + 2.0) / 12.0).clamp(0.15, 1.0);
        },
        onResult: (res) {
          if (!mounted || _activeSpeechToken != token) return;
          _submitTimer?.cancel();
          final words = res.recognizedWords.trim();
          if (words.isNotEmpty) {
            if (res.finalResult) {
              _interaction.commitSegment(token, words);
            } else {
              _interaction.updatePartialTranscript(token, words);
            }
            _transcript = _interaction.stitchedTranscript;
            if (!_isCompact) setState(() {});
          }
          if (res.finalResult && _interaction.stitchedTranscript.isNotEmpty) {
            _scheduleAutoSubmit(token);
          }
        },
        pauseFor: const Duration(seconds: 6),
        listenFor: const Duration(seconds: 60),
      );
    } catch (_) {
      _speechReady = false;
      _mascot.notifyListening(false);
      _soundLevel.value = 0.15;
      _interaction.fail('Voice input unavailable right now.');
      if (mounted) {
        setState(() => _friendlyError = 'Voice input had a hiccup. Tap Retry.');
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
      _soundLevel.value = 0.15;
    }
    if (text.trim().isNotEmpty) {
      await _ask(text.trim());
    } else {
      _interaction.finishToIdle();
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

    if (_speaking || _thinking) {
      _interaction.interrupt();
      unawaited(_stopTts());
    }

    if (photo == null && needsCamera(trimmed)) {
      await _openCameraForQuestion(trimmed);
      return;
    }

    _input.clear();
    _lastQuestion = trimmed;
    final wasTyping = _showTypeBar;
    _showTypeBar = false;
    if (wasTyping) _pushDeterministicWindowBounds();

    final procToken = _interaction.beginProcessing(
      onTimeout: () {
        if (!mounted) return;
        _mascot.notifyThinking(false);
        setState(() {
          _friendlyError = 'That took too long. Tap Retry to try again.';
        });
      },
    );
    _mascot.notifyListening(false);
    _mascot.notifyThinking(true, detail: photo != null ? 'vision' : 'chat');
    setState(() {
      _showDoneBadge = false;
      _friendlyError = null;
      _transcript = trimmed;
    });

    if (photo == null && widget.answerOverride == null) {
      final calReply = await tryExecuteAndroidCalendarMutation(trimmed);
      if (calReply != null && mounted && _interaction.sessionToken == procToken) {
        final failed = calReply.startsWith("I couldn't");
        _mascot.notifyThinking(false);
        if (failed) {
          _mascot.notifyToolFailed('calendar');
          _interaction.fail(calReply);
        } else {
          _mascot.notifyToolCompleted('calendar');
          _interaction.beginResponding(procToken);
        }
        setState(() {
          _reply = calReply;
          _showDoneBadge = !failed;
          _friendlyError = failed ? calReply : null;
        });
        if (_speakReplies && calReply.isNotEmpty) {
          await _speak(calReply);
        }
        _interaction.finishToIdle(expectedToken: procToken);
        return;
      }
    }

    final toolContext = photo == null
        ? await _gatherAndroidToolContext(trimmed)
        : null;
    final mascotContext = _activeMode == InferenceMode.inPhone
        ? null
        : _mascot.buildAssistantContext();
    final combinedContext = [
      if (toolContext != null) '[Live Android context]\n$toolContext',
      ?mascotContext,
    ].join('\n\n');
    final promptForModel = combinedContext.isEmpty
        ? trimmed
        : (_activeMode == InferenceMode.inPhone
              ? 'Use this live data from the phone to answer the user directly:\n$toolContext\n\nUser: $trimmed'
              : '$trimmed\n\n$combinedContext');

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
      } else if (_activeMode == InferenceMode.inPhone) {
        if (photo != null) {
          failed = true;
          answer =
              'On-device InPhone models are text-only right now. Switch to Cloud or Mac Local for photo questions.';
        } else {
          if (mounted) setState(() => _reply = '');
          final streamed = StringBuffer();
          try {
            final res = await _inPhone.sendTurn(
              promptForModel,
              systemPrompt:
                  'You are ENO (${_voicePreset.persona}), an accurate on-device assistant. Answer the user\'s exact question directly and concisely. Stay strictly on topic. Never talk about yourself unless asked. When asked for code, write complete runnable code in a fenced code block.',
              onDelta: (delta) {
                if (!mounted || _interaction.sessionToken != procToken) return;
                streamed.write(delta);
                if (!_isCompact) {
                  setState(() => _reply = streamed.toString());
                }
              },
            );
            answer = res.text.isNotEmpty
                ? res.text
                : streamed.toString().trim();
            if (answer.isEmpty) {
              failed = true;
              answer = 'InPhone returned an empty reply. Please try again.';
            }
          } catch (e) {
            failed = true;
            answer = '$e'.replaceFirst('Bad state: ', '');
          }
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
                : _showDoneBadge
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

  Future<void> _speak(String text, {bool waitForCompletion = false}) async {
    if (text.trim().isEmpty) return;
    try {
      await _configureVoice(_voicePreset);
      _tts.setProgressHandler((_, _, _, word) {
        _mascot.notifySpeechWordProgress(word);
      });
      _tts.setCompletionHandler(() {
        _mascot.notifySpeechStopped();
      });
      _mascot.notifySpeechStarted();
      await _tts.awaitSpeakCompletion(waitForCompletion);
      await _tts.stop();
      await _tts.speak(text);
    } catch (_) {
      _mascot.notifySpeechStopped();
    }
  }

  Future<void> _stopTts() async {
    _mascot.notifySpeechStopped();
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
    try {
      await _assistChannel.invokeMethod<void>('dismiss');
    } catch (_) {}
  }

  @override
  void dispose() {
    _submitTimer?.cancel();
    _interaction.removeListener(_onInteractionChanged);
    _interaction.dispose();
    _inPhone.dispose();
    _soundLevel.dispose();
    _mascot.notifyListening(false);
    _mascot.notifyThinking(false);
    _mascot.notifySpeechStopped();
    _input.dispose();
    super.dispose();
  }

  (String, String) _splitReplyLead(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return ('', '');
    final idx = trimmed.indexOf(RegExp(r'(?<=[.!?])\s+|\n'));
    if (idx <= 0 || idx >= trimmed.length - 1) return (trimmed, '');
    return (trimmed.substring(0, idx).trim(), trimmed.substring(idx).trim());
  }

  @override
  Widget build(BuildContext context) {
    final compact = _isCompact;
    final bearSize = compact ? 22.0 : 54.0;

    // Single continuous LivingEnoBear instance preserved across all transitions.
    final livingBear = LivingEnoBear(
      key: _mascotKey,
      size: bearSize,
      engine: _mascot,
      allowGestures: true,
      onLongPress: () => _mascot.handleStroke(),
    );

    final (leadLine, bodyLine) = _splitReplyLead(_reply);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.only(top: 2, left: 8, right: 8),
          child: Container(
            constraints: BoxConstraints(
              maxWidth: compact ? 226 : 368,
              minWidth: compact ? 190 : 296,
            ),
            decoration: BoxDecoration(
              color: _kIslandBlack,
              borderRadius: BorderRadius.circular(compact ? 22 : 28),
              border: Border.all(color: _kIslandBorder, width: 1.0),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x50000000),
                  blurRadius: 18,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            padding: compact
                ? const EdgeInsets.symmetric(horizontal: 12, vertical: 6)
                : const EdgeInsets.fromLTRB(16, 14, 14, 14),
            child: compact
                ? _buildCompactPill(livingBear)
                : _buildExpandedIsland(livingBear, leadLine, bodyLine),
          ),
        ),
      ),
    );
  }

  /// Stable Compact Pill: never resizes on audio callbacks; tapping right side
  /// expands cleanly on user demand while tapping bear pets it independently.
  Widget _buildCompactPill(Widget livingBear) {
    return SizedBox(
      height: 28,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          livingBear,
          const SizedBox(width: 24), // Cutout clearance
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _setPresentation(SurfacePresentation.expanded),
              child: Align(
                alignment: Alignment.centerRight,
                heightFactor: 1.0,
                child: _thinking
                    ? const Text(
                        'Thinking',
                        maxLines: 1,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      )
                    : _listening
                    ? _GoldWaveformBars(
                        active: true,
                        levelListenable: _soundLevel,
                        barCount: 5,
                        maxHeight: 16,
                      )
                    : _showDoneBadge
                    ? const Text(
                        'Done ✓',
                        maxLines: 1,
                        style: TextStyle(
                          color: _kDoneMint,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      )
                    : _speaking
                    ? _GoldWaveformBars(
                        active: true,
                        levelListenable: _soundLevel,
                        barCount: 5,
                        maxHeight: 16,
                      )
                    : const Text(
                        'eno.',
                        maxLines: 1,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Expanded Island: opened strictly on explicit user action.
  TextSpan _richInline(String text, TextStyle base) {
    final spans = <TextSpan>[];
    final re = RegExp(r'\*\*(.+?)\*\*');
    var cursor = 0;
    for (final m in re.allMatches(text)) {
      if (m.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, m.start)));
      }
      spans.add(
        TextSpan(
          text: m[1],
          style: base.copyWith(fontWeight: FontWeight.w800),
        ),
      );
      cursor = m.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return TextSpan(style: base, children: spans);
  }

  Widget _buildExpandedIsland(
    Widget livingBear,
    String leadLine,
    String bodyLine,
  ) {
    final hasReply = _reply.isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            livingBear,
            const SizedBox(width: 12),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _setPresentation(SurfacePresentation.compact),
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        _listening
                            ? "I'm listening"
                            : _thinking
                            ? 'Thinking'
                            : 'eno.',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                    const Spacer(),
                    if (_listening || _speaking || hasReply)
                      _GoldWaveformBars(
                        active: _listening || _speaking,
                        levelListenable: _soundLevel,
                        barCount: 6,
                        maxHeight: 20,
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Float while using phone',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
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
              constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
              icon: const Icon(
                Icons.keyboard_arrow_up_rounded,
                color: _kTextMuted,
                size: 20,
              ),
              onPressed: () => _setPresentation(SurfacePresentation.compact),
            ),
            IconButton(
              tooltip: 'Dismiss',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
              icon: const Icon(
                Icons.close_rounded,
                color: _kTextMuted,
                size: 17,
              ),
              onPressed: _dismiss,
            ),
          ],
        ),

        if (_listening) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  _transcript.isNotEmpty ? _transcript : 'Speak naturally...',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _kTextMuted, fontSize: 14),
                ),
              ),
              const SizedBox(width: 10),
              GestureDetector(
                onTap: () => _stopAndAsk(_transcript.trim()),
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE2E2E2),
                    borderRadius: BorderRadius.circular(5),
                  ),
                ),
              ),
            ],
          ),
        ],

        if (!_listening && hasReply) ...[
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 150),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText.rich(
                    _richInline(
                      leadLine,
                      const TextStyle(
                        color: Colors.white,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                  ),
                  if (bodyLine.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    SelectableText.rich(
                      _richInline(
                        bodyLine,
                        const TextStyle(
                          color: _kTextMuted,
                          fontSize: 13.5,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],

        if (!_listening && _friendlyError != null) ...[
          const SizedBox(height: 8),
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

        if (_showTypeBar) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  autofocus: true,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                  textInputAction: TextInputAction.send,
                  onSubmitted: _ask,
                  decoration: InputDecoration(
                    hintText: 'Ask ENO anything…',
                    hintStyle: const TextStyle(color: _kTextMuted),
                    isDense: true,
                    filled: true,
                    fillColor: const Color(0xFF1A1D1C),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(18),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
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

        if (_showFitness) ...[
          const SizedBox(height: 10),
          _buildFitnessStrip(),
        ],

        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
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
              onTap: () {
                setState(() => _showTypeBar = !_showTypeBar);
                _pushDeterministicWindowBounds();
              },
            ),
            _IslandPillButton(
              icon: Icons.directions_walk_rounded,
              label: _fitnessPillLabel,
              highlight: _showFitness,
              onTap: () {
                setState(() => _showFitness = !_showFitness);
                _pushDeterministicWindowBounds();
                if (_showFitness) unawaited(_refreshFitness());
              },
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
              icon: Icons.memory_rounded,
              label: _engineChipLabel,
              highlight: _activeMode == InferenceMode.inPhone,
              onTap: _cycleEngineMode,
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
    );
  }

  String get _fitnessPillLabel {
    final steps = (_healthSummary?['steps'] as num?)?.toInt() ?? 0;
    if (steps >= 1000) {
      return '${(steps / 1000.0).toStringAsFixed(1)}k steps';
    }
    if (steps > 0) return '$steps steps';
    return 'Fitness';
  }

  Widget _buildFitnessStrip() {
    final h = _healthSummary;
    final granted = h?['granted'] == true;
    final steps = (h?['steps'] as num?)?.toInt() ?? 0;
    final cal = (h?['calories'] as num?)?.toInt() ?? 0;
    final sleepMin = (h?['sleepMinutes'] as num?)?.toInt() ?? 0;
    final hr = (h?['heartRateBpm'] as num?)?.toInt();
    final sleepText = sleepMin > 0
        ? '${sleepMin ~/ 60}h ${sleepMin % 60}m'
        : '--';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF151918),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _kIslandBorder),
      ),
      child: _loadingFitness
          ? const Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: _kWaveGold,
                  ),
                ),
                SizedBox(width: 8),
                Text(
                  'Syncing Health Connect…',
                  style: TextStyle(color: _kTextMuted, fontSize: 12),
                ),
              ],
            )
          : !granted
          ? Row(
              children: [
                const Expanded(
                  child: Text(
                    'Connect Google Health in ENO to see live steps, sleep & HR.',
                    style: TextStyle(color: _kTextMuted, fontSize: 11.5),
                  ),
                ),
                TextButton(
                  onPressed: () async {
                    try {
                      await _toolsChannel.invokeMethod<void>(
                        'requestHealthPermissions',
                      );
                    } catch (_) {}
                    unawaited(_refreshFitness());
                  },
                  child: const Text(
                    'Connect',
                    style: TextStyle(color: _kWaveGold, fontSize: 12),
                  ),
                ),
              ],
            )
          : Row(
              children: [
                _fitnessStat('Steps', '$steps'),
                _fitnessStat('Sleep', sleepText),
                _fitnessStat('HR', hr != null ? '$hr bpm' : '--'),
                _fitnessStat('Kcal', '$cal'),
                const Spacer(),
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => _ask('Give me a quick summary of my fitness today.'),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x28E8D59E),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      'Ask',
                      style: TextStyle(
                        color: _kWaveGold,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _fitnessStat(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: _kTextMuted,
              fontSize: 9.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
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
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: highlight ? const Color(0x28E8D59E) : const Color(0xFF191C1B),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: highlight ? _kWaveGold : Colors.white70,
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: highlight ? _kWaveGold : Colors.white,
                  fontSize: 11.5,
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

/// Self-contained waveform visualizer driven by [levelListenable].
/// Never triggers layout changes or parent rebuilds.
class _GoldWaveformBars extends StatelessWidget {
  const _GoldWaveformBars({
    required this.active,
    required this.levelListenable,
    this.barCount = 6,
    this.maxHeight = 20,
  });

  final bool active;
  final ValueNotifier<double> levelListenable;
  final int barCount;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([levelListenable, MascotEngine.instance]),
      builder: (context, _) {
        final phase = MascotEngine.instance.breathPhase * 2.8;
        final lvl = levelListenable.value;
        return SizedBox(
          height: maxHeight,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: List.generate(barCount, (i) {
              final centerDist =
                  (i - (barCount - 1) / 2.0).abs() / ((barCount + 1) / 2.0);
              final envelope = (1.0 - centerDist * 0.6).clamp(0.25, 1.0);
              final wave = active
                  ? (0.35 +
                        0.65 *
                            ((math.sin(phase + i * 0.9) + 1.0) * 0.5) *
                            lvl.clamp(0.25, 1.0))
                  : (0.45 + 0.45 * ((math.sin(i * 1.15 + 0.6) + 1.0) * 0.5));
              final h = (maxHeight * envelope * wave).clamp(4.0, maxHeight);
              return Container(
                width: 3.0,
                height: h,
                margin: const EdgeInsets.symmetric(horizontal: 1.8),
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
