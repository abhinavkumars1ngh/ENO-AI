import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'bear.dart';
import 'cloud.dart';
import 'inference_provider.dart';
import 'local_shortcut.dart';

/// Translucent Gemini/Siri-style floating assistant card for Android's
/// Default Digital Assistant trigger and Home Screen quick-launch widget.
class AssistOverlay extends StatefulWidget {
  const AssistOverlay({
    super.key,
    this.autoListen = true,
    this.answerOverride,
    this.onDismiss,
    this.onOpenFullApp,
  });

  final bool autoListen;
  final Future<String> Function(String question)? answerOverride;
  final VoidCallback? onDismiss;
  final VoidCallback? onOpenFullApp;

  @override
  State<AssistOverlay> createState() => _AssistOverlayState();
}

class _AssistOverlayState extends State<AssistOverlay> {
  static const _assistChannel = MethodChannel('local.eno/assist');
  static const _storage = FlutterSecureStorage();
  static const _cloudKey = 'eno.cloud.v1';
  static const _localKey = 'eno.local.v1';

  final _input = TextEditingController();
  final _speech = SpeechToText();
  final _tts = FlutterTts();

  bool _listening = false;
  bool _thinking = false;
  String _modeLabel = 'Cloud';
  String _status = 'Tap mic or type to ask ENO';
  String _transcript = '';
  String _reply = '';

  InferenceMode _activeMode = InferenceMode.cloud;
  LocalPairingConfig? _pairing;
  CloudProvider _provider = CloudProvider.modeluxai;
  String _apiKey = '';
  String _model = '';
  String _persona = 'Eno';
  String _mode = 'Normal';

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  Future<void> _init() async {
    await _loadConfig();
    if (widget.autoListen && mounted) {
      await _startListening();
    }
  }

  Future<void> _loadConfig() async {
    try {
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
          _persona = (data['persona'] as String?) ?? 'Eno';
          _mode = (data['mode'] as String?) ?? 'Normal';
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
      // Keep safe defaults if secure storage is unavailable (e.g. unit tests).
    }
    if (!mounted) return;
    setState(() {
      _modeLabel = _activeMode == InferenceMode.local
          ? 'Local'
          : _provider.label;
    });
  }

  Future<void> _startListening() async {
    if (_thinking || _listening) return;
    try {
      final ok = await _speech.initialize(
        onError: (_) {
          if (mounted) {
            setState(() {
              _listening = false;
              _status = 'Tap mic or type to ask ENO';
            });
          }
        },
        onStatus: (s) {
          if ((s == 'done' || s == 'notListening') && mounted && _listening) {
            setState(() => _listening = false);
            if (_transcript.trim().isNotEmpty && !_thinking) {
              unawaited(_ask(_transcript.trim()));
            }
          }
        },
      );
      if (!ok || !mounted) return;
      await _tts.stop();
      setState(() {
        _listening = true;
        _transcript = '';
        _status = 'Listening…';
      });
      await _speech.listen(
        onResult: (res) {
          if (!mounted) return;
          setState(() => _transcript = res.recognizedWords);
          if (res.finalResult && res.recognizedWords.trim().isNotEmpty) {
            unawaited(_stopAndAsk(res.recognizedWords.trim()));
          }
        },
        pauseFor: const Duration(seconds: 2),
        listenFor: const Duration(seconds: 30),
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          _listening = false;
          _status = 'Tap mic or type to ask ENO';
        });
      }
    }
  }

  Future<void> _stopAndAsk(String text) async {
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

  Future<void> _ask(String question) async {
    final trimmed = question.trim();
    if (trimmed.isEmpty || _thinking) return;
    _input.clear();
    setState(() {
      _thinking = true;
      _transcript = trimmed;
      _status = 'Thinking…';
    });

    String answer;
    try {
      if (widget.answerOverride != null) {
        answer = await widget.answerOverride!(trimmed);
      } else if (_activeMode == InferenceMode.local) {
        final cfg = _pairing;
        if (cfg == null) {
          answer =
              'Local Mode is not paired yet. Tap Open app → Settings → Local Mode to pair your Mac.';
        } else {
          answer = await localShortcutAnswer(
            cfg,
            trimmed,
            persona: _persona,
            mode: _mode,
          );
        }
      } else {
        if (_apiKey.trim().isEmpty || _model.trim().isEmpty) {
          answer =
              'Add an API key in ENO first. Tap Open app → Settings → Cloud Mode.';
        } else {
          answer = await CloudTurn().send(
            _apiKey,
            _model,
            cloudMessages(_persona, _mode, const [], trimmed),
            provider: _provider,
          );
        }
      }
    } catch (_) {
      answer = 'ENO could not finish that request right now. Please try again.';
    }

    if (!mounted) return;
    setState(() {
      _thinking = false;
      _reply = answer;
      _status = 'Ready';
    });

    if (widget.answerOverride == null) {
      try {
        await _tts.speak(answer);
      } catch (_) {}
    }
  }

  Future<void> _stopAudio() async {
    try {
      await _speech.stop();
    } catch (_) {}
    try {
      await _tts.stop();
    } catch (_) {}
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

  Future<void> _openFullApp() async {
    unawaited(_stopAudio());
    if (widget.onOpenFullApp != null) {
      widget.onOpenFullApp!();
      return;
    }
    try {
      await _assistChannel.invokeMethod<void>('openFullApp');
    } catch (_) {}
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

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
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(12, 12, 12, 16 + bottomInset),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Material(
                  color: cs.surface,
                  elevation: 16,
                  borderRadius: BorderRadius.circular(28),
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const EnoBear(size: 48, interactive: true),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        'ENO AI',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: cs.primaryContainer,
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                        ),
                                        child: Text(
                                          _modeLabel,
                                          style: Theme.of(context)
                                              .textTheme
                                              .labelSmall
                                              ?.copyWith(
                                                color: cs.onPrimaryContainer,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _status,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall
                                        ?.copyWith(
                                          color: cs.onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                            TextButton(
                              onPressed: _openFullApp,
                              child: const Text('Open app'),
                            ),
                            IconButton(
                              tooltip: 'Close',
                              onPressed: _dismiss,
                              icon: const Icon(Icons.close),
                            ),
                          ],
                        ),
                        if (_transcript.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Text(
                            _transcript,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        ],
                        if (_thinking) ...[
                          const SizedBox(height: 12),
                          const LinearProgressIndicator(),
                        ],
                        if (_reply.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 220),
                            child: SingleChildScrollView(
                              child: SelectableText(
                                _reply,
                                style: Theme.of(context).textTheme.bodyLarge,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _input,
                                textInputAction: TextInputAction.send,
                                onSubmitted: _ask,
                                decoration: InputDecoration(
                                  hintText: 'Ask ENO anything…',
                                  isDense: true,
                                  filled: true,
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(24),
                                    borderSide: BorderSide.none,
                                  ),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 12,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton.filled(
                              tooltip: _listening
                                  ? 'Stop listening'
                                  : 'Talk to ENO',
                              onPressed: _listening
                                  ? () => _stopAndAsk(_transcript.trim())
                                  : _startListening,
                              icon: Icon(
                                _listening ? Icons.stop : Icons.mic,
                              ),
                            ),
                            const SizedBox(width: 4),
                            IconButton.filledTonal(
                              tooltip: 'Send',
                              onPressed: () => _ask(_input.text),
                              icon: const Icon(Icons.arrow_upward),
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
        ],
      ),
    );
  }
}
