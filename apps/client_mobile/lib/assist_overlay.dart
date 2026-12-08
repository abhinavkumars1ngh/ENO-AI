import 'dart:async';
import 'dart:convert';
import 'dart:ui';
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

final _healthQuery = RegExp(
  r'\b(?:steps?|walk(?:ed|ing)?|distance|floors?|calories?|kcal|workout|workouts|exercise|fitness|health|active|sleep|slept|heart\s*rate|bpm|hrv|resting\s*hr|blood\s*pressure|bp|spo2|oxygen|glucose|blood\s*sugar|respiratory|temperature|weight|body\s*fat|bmi|height|water|hydration|nutrition|protein|carbs?|macros?|cycle|period|vitals?|wellness)\b',
  caseSensitive: false,
);

final _calendarReadQuery = RegExp(
  r'\b(?:calendar|schedule|agenda|meetings?|events?|appointments?|plans? (?:today|tomorrow|this week))\b',
  caseSensitive: false,
);

/// Top-anchored frosted-glass assistant card (iOS Siri-card aesthetic) for Android.
/// Supports voice auto-listen, spoken replies (British / Hinglish male voices),
/// in-card CameraSheet photo analysis, Android Calendar, and Google Health Connect.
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

  final _input = TextEditingController();
  final _speech = SpeechToText();
  final _tts = FlutterTts();
  Timer? _submitTimer;
  bool _retriedEmptyListen = false;

  bool _listening = false;
  bool _thinking = false;
  bool _showTypeBar = false;
  bool _speakReplies = true;

  AssistVoicePreset _voicePreset = AssistVoicePreset.lewis;
  String _headline = 'ENO is ready';
  String _transcript = '';
  String _reply = '';

  InferenceMode _activeMode = InferenceMode.cloud;
  LocalPairingConfig? _pairing;
  CloudProvider _provider = CloudProvider.modeluxai;
  String _apiKey = '';
  String _model = '';
  String _mode = 'Normal';

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  Future<void> _init() async {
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
      await Future<void>.delayed(const Duration(milliseconds: 400));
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
      // Safe defaults when secure storage is unavailable (e.g. unit tests).
    }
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
    try {
      await _storage.write(key: _voiceKey, value: next.name);
    } catch (_) {}
    await _configureVoice(next);
  }

  void _scheduleAutoSubmit(String text) {
    _submitTimer?.cancel();
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _submitTimer = Timer(const Duration(milliseconds: 1200), () {
      if (!mounted || _thinking) return;
      unawaited(_stopAndAsk(_transcript.trim()));
    });
  }

  Future<void> _startListening() async {
    if (_thinking || _listening) return;
    _submitTimer?.cancel();
    try {
      final ok = await _speech.initialize(
        onError: (_) {
          if (!mounted) return;
          final captured = _transcript.trim();
          setState(() {
            _listening = false;
            _headline = 'ENO is ready';
          });
          if (captured.isNotEmpty) {
            _scheduleAutoSubmit(captured);
          } else if (!_retriedEmptyListen) {
            _retriedEmptyListen = true;
            unawaited(
              Future<void>.delayed(
                const Duration(milliseconds: 350),
                () {
                  if (mounted && !_thinking && _reply.isEmpty) {
                    return _startListening();
                  }
                  return Future<void>.value();
                },
              ),
            );
          }
        },
        onStatus: (s) {
          if ((s == 'done' || s == 'notListening') && mounted && _listening) {
            setState(() => _listening = false);
            if (_transcript.trim().isNotEmpty && !_thinking) {
              _scheduleAutoSubmit(_transcript.trim());
            }
          }
        },
      );
      if (!ok || !mounted) return;
      unawaited(_stopTts());
      setState(() {
        _listening = true;
        _transcript = '';
        _headline = 'ENO is listening';
      });
      await _speech.listen(
        localeId: _voicePreset.locale.replaceAll('-', '_'),
        listenOptions: SpeechListenOptions(
          listenMode: ListenMode.dictation,
          partialResults: true,
          cancelOnError: false,
        ),
        onResult: (res) {
          if (!mounted) return;
          _submitTimer?.cancel();
          final words = res.recognizedWords;
          if (words.trim().isNotEmpty) {
            _retriedEmptyListen = true;
            setState(() => _transcript = words);
          }
          if (res.finalResult && words.trim().isNotEmpty) {
            _scheduleAutoSubmit(words);
          }
        },
        pauseFor: const Duration(seconds: 5),
        listenFor: const Duration(seconds: 60),
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          _listening = false;
          _headline = 'ENO is ready';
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
      if (mounted) setState(() => _listening = false);
    }
    if (text.isNotEmpty) {
      await _ask(text);
    }
  }

  Future<void> _openCameraForQuestion(String question) async {
    unawaited(_stopAudio());
    if (!mounted) return;
    setState(() => _headline = 'Take a photo');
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
      setState(() => _headline = 'ENO is ready');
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
    } catch (_) {
      // Ignore on non-Android platforms or unit tests without method channel.
    }
    return notes.isEmpty ? null : notes.join('\n');
  }

  Future<void> _ask(String question, {Uint8List? photo}) async {
    final trimmed = question.trim();
    if (trimmed.isEmpty || _thinking) return;

    // Auto-open camera when the user clearly asks ENO to look at something.
    if (photo == null && needsCamera(trimmed)) {
      await _openCameraForQuestion(trimmed);
      return;
    }

    _input.clear();
    setState(() {
      _thinking = true;
      _showTypeBar = false;
      _transcript = trimmed;
      _headline = photo != null ? 'ENO is looking…' : 'ENO is thinking…';
    });

    if (photo == null && widget.answerOverride == null) {
      final calReply = await tryExecuteAndroidCalendarMutation(trimmed);
      if (calReply != null && mounted) {
        setState(() {
          _thinking = false;
          _reply = calReply;
          _headline = 'ENO Planner';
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
    final mascotContext = MascotEngine.instance.buildAssistantContext();
    final combinedContext = [
      if (toolContext != null) '[Live Android context]\n$toolContext',
      ?mascotContext,
    ].join('\n\n');
    final promptForModel = combinedContext.isEmpty
        ? trimmed
        : '$trimmed\n\n$combinedContext';

    String answer;
    try {
      if (widget.answerOverride != null) {
        answer = await widget.answerOverride!(trimmed, photo: photo);
      } else if (_activeMode == InferenceMode.local) {
        final cfg = _pairing;
        if (cfg == null) {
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
      answer = 'ENO could not finish that request right now. Please try again.';
    }

    if (!mounted) return;

    final parsed = parseCameraRequest(answer);
    final cleanAnswer = parsed.cleanText;

    // If the model requests a photo (with or without a spoken lead-in),
    // never show the raw tag: speak the clean lead-in first, then open the camera popup.
    if (parsed.requested && photo == null) {
      setState(() {
        _thinking = false;
        if (cleanAnswer.isNotEmpty) _reply = cleanAnswer;
        _headline = 'Take a photo';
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

    setState(() {
      _thinking = false;
      _reply = cleanAnswer;
      _headline = 'ENO sends hearts';
    });

    if (_speakReplies && widget.answerOverride == null && cleanAnswer.isNotEmpty) {
      await _speak(cleanAnswer);
    }
  }

  Future<void> _speak(String text, {bool waitForCompletion = false}) async {
    if (text.trim().isEmpty) return;
    try {
      await _configureVoice(_voicePreset);
      await _tts.awaitSpeakCompletion(waitForCompletion);
      await _tts.stop();
      await _tts.speak(text);
    } catch (_) {}
  }

  Future<void> _stopTts() async {
    try {
      await _tts.stop();
    } catch (_) {}
  }

  Future<void> _stopAudio() async {
    try {
      await _speech.stop();
    } catch (_) {}
    await _stopTts();
  }

  Future<void> _dismiss() async {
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
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = isDark ? const Color(0xFFF4F6F5) : const Color(0xFF141C1A);
    final muted = isDark ? const Color(0xFFB5C4C0) : const Color(0xFF566663);
    final cardTop = isDark
        ? const Color(0xD81B2523)
        : const Color(0xE8F6FBFA);
    final cardBottom = isDark
        ? const Color(0xE0141B1A)
        : const Color(0xEBF0F4F8);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _dismiss,
              child: const SizedBox.expand(),
            ),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(30),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [cardTop, cardBottom],
                          ),
                          borderRadius: BorderRadius.circular(30),
                          border: Border.all(
                            color: isDark
                                ? const Color(0x4583C1B5)
                                : const Color(0xB3FFFFFF),
                            width: 1.2,
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x33000000),
                              blurRadius: 28,
                              offset: Offset(0, 10),
                            ),
                          ],
                        ),
                        padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Top row: Big ENO Bear + Headline (iOS Siri-card layout)
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                EnoBear(
                                  size: 84,
                                  interactive: true,
                                  pose: _listening
                                      ? BearPose.listening
                                      : _thinking
                                      ? BearPose.thinking
                                      : _reply.isNotEmpty
                                      ? BearPose.happy
                                      : BearPose.waving,
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: Text(
                                    _headline,
                                    style: TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w700,
                                      height: 1.2,
                                      color: fg,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            // Ask again + Type + Photo + Speaker pill (matches iOS card)
                            GestureDetector(
                              onTap: _listening
                                  ? () => _stopAndAsk(_transcript.trim())
                                  : _startListening,
                              child: Text(
                                _listening ? 'Listening… tap to send' : 'Ask again',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                  color: muted,
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                _ActionChip(
                                  icon: Icons.keyboard_alt_outlined,
                                  label: 'Type',
                                  color: fg,
                                  onTap: () => setState(
                                    () => _showTypeBar = !_showTypeBar,
                                  ),
                                ),
                                const SizedBox(width: 14),
                                _ActionChip(
                                  icon: Icons.camera_alt_outlined,
                                  label: 'Photo',
                                  color: fg,
                                  onTap: () => _openCameraForQuestion(
                                    _transcript.trim().isNotEmpty
                                        ? _transcript.trim()
                                        : 'What do you see in this photo?',
                                  ),
                                ),
                                const SizedBox(width: 14),
                                InkWell(
                                  borderRadius: BorderRadius.circular(18),
                                  onTap: () {
                                    setState(
                                      () => _speakReplies = !_speakReplies,
                                    );
                                    if (_speakReplies && _reply.isNotEmpty) {
                                      unawaited(_speak(_reply));
                                    } else {
                                      unawaited(_stopTts());
                                    }
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: _speakReplies
                                          ? const Color(0x33007AFF)
                                          : const Color(0x1F808080),
                                      borderRadius: BorderRadius.circular(18),
                                    ),
                                    child: Icon(
                                      _speakReplies
                                          ? Icons.volume_up_rounded
                                          : Icons.volume_off_rounded,
                                      size: 20,
                                      color: _speakReplies
                                          ? const Color(0xFF007AFF)
                                          : muted,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (_transcript.isNotEmpty && _reply.isEmpty) ...[
                              const SizedBox(height: 12),
                              Text(
                                _transcript,
                                style: TextStyle(fontSize: 15, color: muted),
                              ),
                            ],
                            if (_thinking) ...[
                              const SizedBox(height: 12),
                              const LinearProgressIndicator(),
                            ],
                            if (_reply.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxHeight: 220,
                                ),
                                child: SingleChildScrollView(
                                  child: SelectableText(
                                    _reply,
                                    style: TextStyle(
                                      fontSize: 17,
                                      height: 1.38,
                                      color: fg,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            if (_showTypeBar) ...[
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _input,
                                      autofocus: true,
                                      textInputAction: TextInputAction.send,
                                      onSubmitted: _ask,
                                      decoration: InputDecoration(
                                        hintText: 'Ask ENO anything…',
                                        isDense: true,
                                        filled: true,
                                        fillColor: isDark
                                            ? const Color(0x33FFFFFF)
                                            : const Color(0xAAFFFFFF),
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            22,
                                          ),
                                          borderSide: BorderSide.none,
                                        ),
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: 14,
                                              vertical: 10,
                                            ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  IconButton.filled(
                                    tooltip: 'Send',
                                    onPressed: () => _ask(_input.text),
                                    icon: const Icon(Icons.arrow_upward),
                                  ),
                                ],
                              ),
                            ],
                            const SizedBox(height: 14),
                            // Footer: ENO AI pill + Voice Model switcher (British / Hinglish)
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? const Color(0x22FFFFFF)
                                        : const Color(0x88FFFFFF),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const EnoBear(size: 16),
                                      const SizedBox(width: 6),
                                      Text(
                                        'ENO AI',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: fg,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                InkWell(
                                  borderRadius: BorderRadius.circular(14),
                                  onTap: _toggleVoicePreset,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0x22315F57),
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: Text(
                                      _voicePreset.label,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: isDark
                                            ? const Color(0xFF9ED5CA)
                                            : const Color(0xFF1F4E46),
                                      ),
                                    ),
                                  ),
                                ),
                                Text(
                                  _activeMode == InferenceMode.local
                                      ? 'Local'
                                      : _provider.label,
                                  style: TextStyle(fontSize: 12, color: muted),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionChip extends StatelessWidget {
  const _ActionChip({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 19, color: color),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
