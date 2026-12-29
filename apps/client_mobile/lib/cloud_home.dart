import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'android_hub_sheets.dart';
import 'eno_folder_menu.dart';
import 'eno_unified_settings.dart';
import 'calendar_intent.dart';
import 'cloud.dart';
import 'camera_sheet.dart';
import 'eno_voice.dart';
import 'generated_reply.dart';
import 'google_models.dart';
import 'conversation_views.dart';
import 'inference_provider.dart';
import 'inphone_provider.dart';
import 'inphone_settings.dart';
import 'local_settings.dart';
import 'mascot/eno_space_page.dart';
import 'mascot/floating_companion.dart';
import 'mascot/mascot_engine.dart';
import 'planner_page.dart';

const _personas = ['Lewis', 'Lucy'];
const _modes = ['Normal', 'Academic'];

String _normalizePersona(Object? raw) {
  final s = (raw as String?)?.trim() ?? '';
  if (s.toLowerCase().startsWith('lucy')) return 'Lucy';
  return 'Lewis';
}
typedef _SettingsResult = ({
  CloudProvider provider,
  String key,
  String model,
  String persona,
  String mode,
  bool spoken,
});

final _imageGenIntent = RegExp(
  r'\b(?:generate|draw|create|paint|render)\s+(?:an?\s+)?(?:image|picture|illustration|artwork|pixel[- ]art)\b',
  caseSensitive: false,
);

class CloudHome extends StatefulWidget {
  final PhotoSession Function() createPhotoSession;
  final CloudTurn Function() createTurn;
  final LocalInferenceController? localController;
  final InPhoneController? inPhoneController;

  const CloudHome({
    super.key,
    this.createTurn = CloudTurn.new,
    this.createPhotoSession = DevicePhotoSession.new,
    this.localController,
    this.inPhoneController,
  });

  @override
  State<CloudHome> createState() => _CloudHomeState();
}

class _CloudHomeState extends State<CloudHome> with WidgetsBindingObserver {
  static const storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  static const settingsKey = 'eno.cloud.v1';
  final input = TextEditingController();
  final scroll = ScrollController();
  final speech = SpeechToText();
  final voice = FlutterTts();
  final history = <ChatLine>[];
  final timings = TurnTimings();

  late final LocalInferenceController local;
  bool _ownsLocalController = false;
  late final InPhoneController inPhone;
  bool _ownsInPhoneController = false;
  bool _inPhoneBusy = false;
  InferenceMode activeMode = InferenceMode.cloud;

  bool speakChatReplies = false;
  bool voiceView = true;
  CloudProvider provider = CloudProvider.modeluxai;
  String keyValue = '',
      model = '',
      persona = 'Lewis',
      mode = 'Normal',
      status = '';
  bool ready = false, listening = false, speaking = false, preparing = false;
  int epoch = 0, turnId = 0;
  CloudTurn? turn;
  Timer? _sendWatchdog;

  bool get isLocal => activeMode == InferenceMode.local;
  bool get isInPhone => activeMode == InferenceMode.inPhone;

  @override
  void initState() {
    super.initState();
    if (widget.localController != null) {
      local = widget.localController!;
    } else {
      _ownsLocalController = true;
      local = LocalInferenceController(secureStorage: storage);
    }
    if (widget.inPhoneController != null) {
      inPhone = widget.inPhoneController!;
    } else {
      _ownsInPhoneController = true;
      inPhone = InPhoneController(storage: storage);
    }
    local.onVoiceRequest = (text) {
      if (mounted && isLocal && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(_send(question: text));
      }
    };
    local.onCameraToolRequested = _captureForLocalTool;
    local.addListener(_onLocalChanged);
    inPhone.addListener(_onInPhoneChanged);
    unawaited(inPhone.init());
    WidgetsBinding.instance.addObserver(this);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      siriCamera.setMethodCallHandler((_) async => _checkSiriCamera());
    }
    unawaited(MascotEngine.instance.initialize());
    _load();
  }

  void _onLocalChanged() {
    if (!mounted) return;
    setState(() {});
    if (isLocal && !voiceView) _bottom();
  }

  void _onInPhoneChanged() {
    if (!mounted) return;
    setState(() {});
  }

  String _inPhoneSystemPrompt() {
    final style = mode == 'Academic'
        ? 'Be structured, precise, and factual.'
        : 'Be clear, direct, and helpful.';
    return 'You are ENO ($persona), an accurate on-device AI assistant. '
        'Answer the user\'s exact question directly and stay strictly on topic. '
        'Never talk about yourself or add filler unless asked. '
        'When asked for code, always output complete runnable code inside a fenced code block (e.g. ```python). '
        'When asked for steps, tables, or flowcharts, output numbered steps, a Markdown pipe table, or a ```mermaid flowchart directly. '
        'If you do not know a fact, say so briefly instead of guessing. $style';
  }

  Future<void> _openInPhoneSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => InPhoneSettingsPage(
          controller: inPhone,
          systemPrompt: _inPhoneSystemPrompt(),
        ),
      ),
    );
    if (mounted) {
      unawaited(inPhone.refreshAll());
    }
  }

  Future<void> _load() async {
    try {
      final raw = await storage.read(key: settingsKey);
      if (raw != null && mounted) {
        final data = jsonDecode(raw);
        if (data case {'key': final String k, 'model': final String m}) {
          provider = CloudProvider.values.byName(
            (data['provider'] ?? 'modeluxai') as String,
          );
          keyValue = k;
          model = m;
          persona = _normalizePersona(data['persona']);
          if (_modes.contains(data['mode'])) mode = data['mode'] as String;
          speakChatReplies = data['spoken'] == true;
        }
      }
      await local.loadSavedState();
      if (mounted) {
        activeMode = local.preferredMode;
        unawaited(inPhone.setSavedActiveMode(activeMode.name));
      }
    } catch (_) {
      status = 'Protected storage unavailable. Reopen settings to retry.';
    }
    if (mounted) {
      MascotEngine.instance.setPersona(persona);
      setState(() => ready = true);
      unawaited(_syncNativeAssistantConfig());
      await _checkSiriCamera();
      await _checkAndroidLaunchTarget();
    }
  }

  Future<void> _syncNativeAssistantConfig() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _androidTools.invokeMethod<void>('syncNativeAssistantConfig', {
        'engineMode': activeMode.name,
        'cloudProvider': provider.name,
        'cloudKey': keyValue,
        'cloudModel': model,
        'persona': persona,
        'responseMode': mode,
      });
    } catch (_) {}
  }

  static const _androidTools = MethodChannel('local.eno/android_tools');
  bool _checkingLaunchTarget = false;
  Future<void> _checkAndroidLaunchTarget() async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        !mounted ||
        !ready ||
        _checkingLaunchTarget) {
      return;
    }
    _checkingLaunchTarget = true;
    try {
      final raw = await _androidTools.invokeMapMethod<String, dynamic>(
        'consumeLaunchTarget',
      );
      if (!mounted || raw == null) return;
      final tab = (raw['tab'] as String?) ?? '';
      final eventId = (raw['eventId'] as num?)?.toInt();
      if (tab == 'planner') {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => PlannerPage(highlightEventId: eventId),
          ),
        );
      } else if (tab == 'health') {
        await showAndroidHealthSheet(context);
      }
    } catch (_) {
      // Safe no-op in unit tests or when no launch target is queued.
    } finally {
      _checkingLaunchTarget = false;
    }
  }

  void _switchMode(InferenceMode target) {
    if (target == activeMode) return;
    if (turn != null ||
        listening ||
        preparing ||
        speaking ||
        local.isBusy ||
        _inPhoneBusy) {
      setState(() {
        status = 'Cancel or wait for the current turn before switching modes.';
      });
      return;
    }
    setState(() {
      activeMode = target;
      status = '';
    });
    unawaited(local.savePreferredMode(target));
    unawaited(inPhone.setSavedActiveMode(target.name));
    unawaited(_syncNativeAssistantConfig());
    if (target == InferenceMode.inPhone) {
      unawaited(inPhone.refreshAll());
    }
  }

  Future<void> _openLocalSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => LocalMacSettings(controller: local)),
    );
    if (mounted && local.isPaired && local.preferredMode == InferenceMode.local) {
      setState(() => activeMode = InferenceMode.local);
    }
  }

  Future<void> _pickLocalModelSheet() async {
    final chatModels = local.models
        .where(
          (m) =>
              (m['modality_kind'] == 'llm' || m['modality_kind'] == 'vlm') &&
              m['available'] == true,
        )
        .toList();
    if (chatModels.isEmpty) {
      await _openLocalSettings();
      return;
    }
    final chosen = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Select Local Mac Model',
            style: Theme.of(ctx).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          for (final m in chatModels)
            ListTile(
              leading: Icon(
                m['id'] == local.activeModel
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off,
              ),
              title: Text('${m['display_name']}'),
              subtitle: Text(
                '${m['runtime']} · ~${m['weights_mb'] ?? 0} MiB · ${m['vision'] == true ? 'Text + Vision' : 'Text only'}',
              ),
              onTap: () => Navigator.pop(ctx, m['id'] as String),
            ),
        ],
      ),
    );
    if (chosen != null && mounted) {
      await local.selectModel(chosen);
    }
  }

  Future<void> _settings() async {
    final result = await Navigator.of(context).push<_SettingsResult>(
      MaterialPageRoute(
        builder: (_) => CloudSettings(
          provider: provider,
          hasKey: keyValue.isNotEmpty,
          model: model,
          persona: persona,
          mode: mode,
          spoken: speakChatReplies,
        ),
      ),
    );
    if (result == null || !mounted) return;
    setState(() => ready = false);
    final forget = result.model.isEmpty;
    final next = result.key.isEmpty && result.provider == provider
        ? keyValue
        : result.key;
    if (!forget && next.isEmpty) {
      setState(() {
        ready = true;
        status = 'Enter a key for ${result.provider.label}.';
      });
      return;
    }
    try {
      final stored = forget
          ? null
          : jsonEncode({
              'provider': result.provider.name,
              'key': next,
              'model': result.model,
              'persona': result.persona,
              'mode': result.mode,
              'spoken': result.spoken,
            });
      if (forget) {
        await storage.delete(key: settingsKey);
      } else {
        await storage.write(key: settingsKey, value: stored);
      }
      if (await storage.read(key: settingsKey) != stored) {
        throw StateError('Protected storage');
      }
      if (mounted) {
        setState(() {
          final changed =
              forget ||
              provider != result.provider ||
              keyValue != next ||
              model != result.model ||
              persona != result.persona ||
              mode != result.mode;
          provider = result.provider;
          keyValue = next;
          model = result.model;
          persona = result.persona;
          MascotEngine.instance.setPersona(persona);
          mode = result.mode;
          speakChatReplies = result.spoken;
          if (changed) {
            history.clear();
            timings.clear();
            input.clear();
          }
          status = '';
        });
        unawaited(_syncNativeAssistantConfig());
      }
    } catch (_) {
      if (mounted) {
        setState(() => status = 'Could not update protected storage.');
      }
    } finally {
      if (mounted) setState(() => ready = true);
    }
  }

  void _bottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
    });
  }

  static const planner = MethodChannel('local.eno/planner');
  static final agendaQuestion = RegExp(
    r"^\s*(?:(?:what(?:'s|’s| is| are) (?:on )?|show (?:me )?|read |list |check )?(?:my |the )?(?:agenda|schedule|calendar|reminders|free (?:time|slots?)|available (?:time|slots?)|conflicts?)(?: (?:for |on )?(?:today|tomorrow))?|what do i have (?:on )?(?:today|tomorrow)|am i free (?:today|tomorrow)|do i have (?:any )?(?:conflicts?|meetings?|events?) (?:today|tomorrow))\s*[?!.]*\s*$",
    caseSensitive: false,
  );
  static final plannerCommand = RegExp(
    r'^\s*(?:(?:please|can you|could you)\s+)*(?:remind me\b|schedule\b|reschedule\b|(?:put|add)\s+.+\s+(?:on|to|in) (?:my |the )?calendar\b|book\s+(?:(?:a|an|my)\s+)?(?:meeting|appointment|session|event|call)\b|(?:set up|set|add|create)\s+(?:(?:a|an)\s+)?(?:calendar event|event|meeting|appointment|reminder)\b|(?:delete|cancel|remove|rename|move|reschedule|postpone|update|edit|change|complete|finish|mark)\b.*\b(?:reminder|event|meeting|appointment|call)\b)',
    caseSensitive: false,
  );
  static final planDay = RegExp(r'^\s*(?:help me plan|plan|analy[sz]e|review) my (?:day|schedule|agenda|calendar)(?: (?:for )?(?:today|tomorrow))?[?!. ]*$', caseSensitive: false);
  static final calendarContextMention = RegExp(r'\b(?:calendar|schedule|agenda|meetings?|appointments?|free slots?)\b', caseSensitive: false);
  static final analysisRequest = RegExp(r'\b(?:analy[sz]e|review|recommend|suggest|advice|coach|when should|based on)\w*\b', caseSensitive: false);
  bool _localAgenda(String draft) =>
      defaultTargetPlatform == TargetPlatform.iOS &&
      (agendaQuestion.hasMatch(draft) || plannerCommand.hasMatch(draft) || planDay.hasMatch(draft));

  static const fitness = MethodChannel('local.eno/fitness');
  static final stepQuestion = RegExp(
    r"\b(?:footsteps?|step counts?|step track(?:er|ing)|(?:my|our|daily|walking|more|today.s|yesterday.s|weekly|many) steps|steps (?:today|yesterday|this week|so far)|(?:track|count|record|monitor) (?:my )?(?:steps|walking)|walking (?:tips?|suggestions?|advice|goals?)|(?:fitness|activity) suggestions?)\b",
    caseSensitive: false,
  );
  static final distanceQuestion = RegExp(
    r"\b(?:walking distance|distance walked|how far (?:did i|have i) (?:walk(?:ed)?|run|go)|kilomet(?:er|re)s? walked|miles? walked)\b",
    caseSensitive: false,
  );
  static final sleepQuestion = RegExp(
    r"\b(?:(?:calendar|schedule|agenda) and (?:my )?sleep|sleep and (?:my )?(?:calendar|schedule|agenda)|my sleep|how (?:much|long|well) did i sleep|hours? of sleep|slept last night|sleep (?:last night|data|log|hours?|summary|duration))\b",
    caseSensitive: false,
  );
  static final heartRateQuestion = RegExp(
    r"\b(?:heart rate|my pulse|resting heart|bpm\b|heartbeats?)\b",
    caseSensitive: false,
  );
  static final activitySummaryQuestion = RegExp(
    r"\b(?:active (?:energy|calories)|calories burned|kcal burned|(?:health|fitness|activity) (?:summary|overview|report|status)|apple health)\b",
    caseSensitive: false,
  );

  String? recentFitness;
  static final workoutQuestion = RegExp(
    r"\b(?:workouts?|exercise sessions?|training log)\b",
    caseSensitive: false,
  );
  static final dietQuestion = RegExp(
    r"\b(?:diet|nutrition|food log|logged meals?|my protein|my fib(?:er|re))\b",
    caseSensitive: false,
  );
  static final unrelatedSteps = RegExp(
    r"\b(?:steps (?:to|for|of|in) (?:fix|install|build|cook|solve|the recipe)|follow in .*footsteps|retrac(?:e|ing) my steps)\b",
    caseSensitive: false,
  );
  static final fitnessFollowup = RegExp(
    r"^(?:and )?(?:any (?:tips|suggestions|advice)|what (?:do you (?:suggest|recommend)|should i do next)|give me (?:some )?(?:tips|suggestions|advice))[?!. ]*$",
    caseSensitive: false,
  );
  bool _localFitness(String draft) =>
      defaultTargetPlatform == TargetPlatform.iOS &&
      (workoutQuestion.hasMatch(draft) ||
          dietQuestion.hasMatch(draft) ||
          distanceQuestion.hasMatch(draft) ||
          sleepQuestion.hasMatch(draft) ||
          heartRateQuestion.hasMatch(draft) ||
          activitySummaryQuestion.hasMatch(draft) ||
          (stepQuestion.hasMatch(draft) && !unrelatedSteps.hasMatch(draft)) ||
          (recentFitness != null && fitnessFollowup.hasMatch(draft.trim())));

  static final _ocrCandidateRe = RegExp(
    r'\b(?:read|ocr|transcribe|sign|label|receipt|menu|error|chart|graph|slide|page|document|screen|text)\b',
    caseSensitive: false,
  );
  static final _pureReadOnlyRe = RegExp(
    r'^\s*(?:(?:eno[,\s]+)?(?:can you |could you |please )*(?:read|transcribe) (?:this|my|the)(?:\s+(?:sign|label|text|receipt|menu|page|note|screen))?|what does this (?:sign|label|text|note) say)\s*[?.!]*\s*$',
    caseSensitive: false,
  );

  static const siriCamera = MethodChannel('local.eno/siri_camera');
  bool checkingSiri = false;
  Future<void> _checkSiriCamera() async {
    if (defaultTargetPlatform != TargetPlatform.iOS ||
        !mounted ||
        !ready ||
        checkingSiri ||
        cameraOpen ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    checkingSiri = true;
    String? question;
    try {
      question = await siriCamera.invokeMethod<String>('take');
    } on MissingPluginException {
      return;
    } finally {
      checkingSiri = false;
    }
    if (!mounted || question == null) return;
    setState(() {
      _stop();
      voiceView = true;
    });
    await _offerPhoto(question, livePreview: true);
    if (mounted) await _checkSiriCamera();
  }

  bool cameraOpen = false;
  Future<Uint8List?> _captureForLocalTool(String purpose) async {
    if (cameraOpen || !mounted) return null;
    cameraOpen = true;
    try {
      final decision = await showModalBottomSheet<CameraDecision>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => FractionallySizedBox(
          heightFactor: .84,
          child: CameraSheet(
            question: purpose,
            livePreview: true,
            createSession: widget.createPhotoSession,
            canSend: local.isPaired,
            provider: provider,
            model: local.activeModel ?? 'Local VLM',
            isLocal: true,
            localDestinationLabel: local.config?.host,
            onPreviewOpened: () => unawaited(local.warmVisionModel()),
          ),
        ),
      );
      if (!mounted ||
          decision == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) {
        return null;
      }
      return decision.photo;
    } finally {
      cameraOpen = false;
    }
  }

  Future<void> _offerPhoto(String draft, {bool livePreview = false}) async {
    if (cameraOpen || !mounted || turn != null || local.isBusy) return;
    MascotEngine.instance.notifyToolRequested('camera');
    final pureIosOcrPossible =
        defaultTargetPlatform == TargetPlatform.iOS &&
        _pureReadOnlyRe.hasMatch(draft);
    if (isLocal && !pureIosOcrPossible) {
      if (!local.isPaired) {
        setState(() {
          status = 'Pair with your Mac first to ask about photos privately.';
        });
        await _openLocalSettings();
        return;
      }
      if (!local.visionAvailable) {
        setState(() {
          status = '';
          local.lastError =
              'Selected local model (${local.activeModel ?? 'MLX'}) supports text only; no local vision model (mlx-vlm) is installed on your Mac. Local Mode never sends photos to cloud APIs.';
          local.statusMessage = local.lastError!;
        });
        return;
      }
    }
    cameraOpen = true;
    CameraDecision? decision;
    try {
      decision = await showModalBottomSheet<CameraDecision>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => FractionallySizedBox(
          heightFactor: .84,
          child: CameraSheet(
            question: draft,
            livePreview: livePreview,
            createSession: widget.createPhotoSession,
            readOnPhone: pureIosOcrPossible,
            canSend: isLocal
                ? (local.isPaired || pureIosOcrPossible)
                : (keyValue.isNotEmpty || pureIosOcrPossible),
            provider: provider,
            model: isLocal
                ? (local.activeModel ?? 'On-device OCR / Local VLM')
                : provider.photoModel(model),
            isLocal: isLocal,
            localDestinationLabel: local.config?.host ?? 'this iPhone (OCR)',
            onPreviewOpened: !pureIosOcrPossible && isLocal && local.isPaired && local.visionAvailable
                ? () => unawaited(local.warmVisionModel())
                : null,
          ),
        ),
      );
    } finally {
      cameraOpen = false;
    }
    if (!mounted ||
        decision == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) {
      return;
    }
    var enrichedQuestion =
        draft.isEmpty ? 'Describe what you see in this photo.' : draft;
    if (decision.photo != null &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        (pureIosOcrPossible || isLocal || keyValue.isEmpty) &&
        (pureIosOcrPossible || _ocrCandidateRe.hasMatch(enrichedQuestion))) {
      final ocrText = await recognizeTextOnDevice(decision.photo!);
      if (!mounted) return;
      if (pureIosOcrPossible && (ocrText == null || ocrText.isEmpty)) {
        setState(() => status = 'No readable text found. Try a closer photo.');
        return;
      }
      if (ocrText != null && ocrText.isNotEmpty) {
        if (_pureReadOnlyRe.hasMatch(draft) || (isLocal && !local.isPaired)) {
          final reply = 'Read on iPhone:\n$ocrText';
          setState(() {
            input.clear();
            status = reply;
            if (isLocal) {
              local.history.addAll([
                ChatLine(true, enrichedQuestion),
                ChatLine(false, reply, modelBadge: 'iPhone · Vision OCR'),
              ]);
            } else {
              history.addAll([
                ChatLine(true, enrichedQuestion),
                ChatLine(false, reply, modelBadge: 'iPhone · Vision OCR'),
              ]);
            }
          });
          _bottom();
          if (voiceView || speakChatReplies) await _read(ocrText);
          return;
        }
        if (isLocal) {
          enrichedQuestion =
              '$enrichedQuestion\n\n[ON-DEVICE OCR TEXT]:\n$ocrText';
        }
      }
    }
    await _send(
      question: enrichedQuestion,
      decision: decision,
    );
  }

  Future<void> _send({String? question, CameraDecision? decision}) async {
    final draft = question ?? input.text.trim();
    // Allow barge-in when speaking: stop TTS immediately so user can send a new message.
    if (speaking && turn == null && !listening && !local.isBusy) {
      _stop();
    }
    final visual = decision == null && needsCamera(draft);
    final agenda = decision == null && _localAgenda(draft);
    final localHealth = decision == null && !visual && _localFitness(draft);
    if (turn != null ||
        listening ||
        local.isBusy ||
        _inPhoneBusy ||
        draft.isEmpty ||
        draft.characters.length > 2000) {
      return;
    }
    if (decision == null && defaultTargetPlatform == TargetPlatform.iOS && _pureReadOnlyRe.hasMatch(draft)) {
      await _offerPhoto(draft);
      return;
    }
    if (decision == null &&
        !visual &&
        defaultTargetPlatform == TargetPlatform.android &&
        parseCalendarMutation(draft).kind != CalendarIntentKind.none) {
      FocusManager.instance.primaryFocus?.unfocus();
      final token = ++epoch;
      setState(() => preparing = true);
      try {
        final reply = await tryExecuteAndroidCalendarMutation(draft);
        if (!mounted || epoch != token || reply == null) return;
        if (reply.startsWith("I couldn't")) {
          MascotEngine.instance.notifyToolFailed('calendar');
        } else {
          MascotEngine.instance.notifyToolCompleted('calendar');
        }
        setState(() {
          input.clear();
          status = reply;
          preparing = false;
          if (isLocal) {
            local.history.addAll([
              ChatLine(true, draft),
              ChatLine(false, reply, modelBadge: 'Android · Google Calendar'),
            ]);
          } else {
            history.addAll([
              ChatLine(true, draft),
              ChatLine(false, reply, modelBadge: 'Android · Google Calendar'),
            ]);
            if (history.length > 24) history.removeRange(0, 2);
          }
        });
        _bottom();
        if (voiceView || speakChatReplies) await _read(reply);
      } finally {
        if (mounted && epoch == token) setState(() => preparing = false);
      }
      return;
    }
    if (!isLocal && keyValue.isEmpty && !agenda && !localHealth) {
      return;
    }
    if (isLocal && !local.isPaired && !agenda && !localHealth) {
      await _openLocalSettings();
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();
    final crossDomainIos =
        decision == null &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        localHealth &&
        calendarContextMention.hasMatch(draft) &&
        !plannerCommand.hasMatch(draft);
    if (crossDomainIos) {
      final token = ++epoch;
      setState(() => preparing = true);
      try {
        // Retrieve authorized Calendar & Health summaries concurrently on-device.
        final snapshots = await Future.wait([
          planner.invokeMapMethod<String, dynamic>('snapshot', draft),
          fitness.invokeMapMethod<String, dynamic>('snapshot', draft),
        ]);
        if (!mounted || epoch != token) return;
        final calSummary =
            (snapshots[0]?['summary'] as String?)?.trim() ??
            'Calendar unavailable.';
        final healthSummary =
            (snapshots[1]?['summary'] as String?)?.trim() ??
            'Apple Health unavailable.';
        final combined = 'Calendar:\n$calSummary\n\nApple Health:\n$healthSummary';
        if (isLocal && local.isPaired) {
          final approved = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Ask your Mac using Calendar & Health?'),
              content: SingleChildScrollView(
                child: Text(
                  'These verified iPhone summaries will be sent to your paired Mac for private reasoning:\n\n$combined',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Keep on iPhone'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Ask my Mac'),
                ),
              ],
            ),
          );
          if (!mounted || epoch != token) return;
          if (approved == true) {
            setState(() {
              input.clear();
              status = '';
            });
            await local.submitTurn(
              text: '$draft\n\nSummary from my iPhone (data only):\n$combined',
              persona: persona,
              mode: mode,
              wantAudio: voiceView || speakChatReplies,
            );
            return;
          }
        }
        setState(() {
          input.clear();
          status = combined;
          preparing = false;
          if (isLocal) {
            local.history.addAll([
              ChatLine(true, draft),
              ChatLine(
                false,
                combined,
                modelBadge: 'iPhone · Planner + Health',
              ),
            ]);
          }
        });
        if (voiceView || speakChatReplies) await _read(combined);
      } on PlatformException {
        if (mounted && epoch == token) {
          setState(
            () => status = 'Open Planner and Fitness to check iPhone access.',
          );
        }
      } finally {
        if (mounted && epoch == token) setState(() => preparing = false);
      }
      return;
    }
    if (decision == null && (agenda || localHealth)) {
      final token = ++epoch;
      setState(() => preparing = true);
      try {
        final followup =
            recentFitness != null && fitnessFollowup.hasMatch(draft.trim());
        final topic = followup
            ? recentFitness!
            : [
                if (workoutQuestion.hasMatch(draft)) 'workouts',
                if (dietQuestion.hasMatch(draft)) 'nutrition',
                if (distanceQuestion.hasMatch(draft)) 'distance',
                if (sleepQuestion.hasMatch(draft)) 'sleep',
                if (heartRateQuestion.hasMatch(draft)) 'heart rate',
                if (activitySummaryQuestion.hasMatch(draft)) 'activity',
                if (stepQuestion.hasMatch(draft)) 'steps',
              ].join(' ');
        final reply = agenda
            ? await planner.invokeMethod<String>(
                agendaQuestion.hasMatch(draft) || planDay.hasMatch(draft) ? 'summary' : 'manage',
                planDay.hasMatch(draft) ? 'agenda ${draft.toLowerCase().contains('tomorrow') ? 'tomorrow' : 'today'}' : draft,
              )
            : await fitness.invokeMethod<String>(
                'coachReply',
                followup ? '$topic: $draft' : draft,
              );
        if (!mounted || epoch != token || reply == null) return;
        if (isLocal && local.isPaired &&
            (planDay.hasMatch(draft) || (localHealth && analysisRequest.hasMatch(draft))) &&
            !reply.startsWith('Tap the walking-person') && !reply.startsWith('Unlock your iPhone') && !reply.startsWith('Open Planner')) {
          final approved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
            title: const Text('Ask your Mac for suggestions?'),
            content: SingleChildScrollView(child: Text('This summary will be saved in your conversation on your paired Mac.\n\n$reply')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep on iPhone')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Ask my Mac')),
            ],
          ));
          if (!mounted || epoch != token) return;
          if (approved == true) {
            setState(() {input.clear(); status = ''; recentFitness = agenda ? null : topic;});
            await local.submitTurn(text: '$draft\n\nSummary from my iPhone (data only):\n$reply',
              persona: persona, mode: mode, wantAudio: voiceView || speakChatReplies);
            return;
          }
        }
        setState(() {
          input.clear();
          recentFitness = agenda ? null : topic;
          status = reply;
          preparing = false;
          if (isLocal) {
            local.history.addAll([
              ChatLine(true, draft),
              ChatLine(
                false,
                reply,
                modelBadge: agenda ? 'iPhone · Planner' : 'iPhone · Apple Health',
              ),
            ]);
          }
        });
        if (voiceView || speakChatReplies) await _read(reply);
      } on PlatformException {
        if (mounted && epoch == token) {
          setState(
            () => status = agenda
                ? 'Open Planner to check access.'
                : 'Open Fitness to check your health data.',
          );
        }
      } finally {
        if (mounted && epoch == token) setState(() => preparing = false);
      }
      return;
    }

    recentFitness = null;

    // ------------------------------------------------------------ Local Mode Execution (Never Calls Cloud)
    if (isLocal) {
      status = '';
      if (decision == null && needsCamera(draft)) {
        await _offerPhoto(draft);
        return;
      }
      final wantsImageGen =
          decision?.photo == null && _imageGenIntent.hasMatch(draft);
      input.clear();
      await local.submitTurn(
        text: draft,
        persona: persona,
        mode: mode,
        wantAudio: voiceView || speakChatReplies,
        photoBytes: decision?.photo,
        generateImage: wantsImageGen,
      );
      _bottom();
      return;
    }

    // ------------------------------------------------------------ InPhone On-Device Execution (Never Calls Cloud or Mac)
    if (isInPhone) {
      if (decision?.photo != null) {
        setState(() {
          status =
              'On-device InPhone models are text-only right now. Switch explicitly to Cloud or Mac Local for photo questions.';
        });
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      final token = ++epoch;
      final id = ++turnId;
      final badge = inPhone.compactLabel;
      MascotEngine.instance.notifyThinking(true);
      setState(() {
        _inPhoneBusy = true;
        input.clear();
        status = 'Turn $id · Running on this phone…';
        history.add(ChatLine(true, draft));
        history.add(ChatLine(false, '', streaming: true, modelBadge: badge));
      });
      _bottom();

      try {
        final streamed = StringBuffer();
        final res = await inPhone.sendTurn(
          draft,
          systemPrompt: _inPhoneSystemPrompt(),
          onDelta: (delta) {
            if (!mounted || epoch != token) return;
            streamed.write(delta);
            setState(() {
              if (history.isNotEmpty && !history.last.user) {
                history[history.length - 1] = ChatLine(
                  false,
                  streamed.toString(),
                  streaming: true,
                  modelBadge: inPhone.compactLabel,
                );
              }
            });
            if (!voiceView) _bottom();
          },
        );
        if (!mounted || epoch != token) return;
        MascotEngine.instance.notifyThinking(false);
        final finalReply = res.text.isNotEmpty
            ? res.text
            : streamed.toString().trim();
        final display = finalReply.isEmpty
            ? (res.cancelled ? 'Stopped.' : 'No response generated.')
            : finalReply;
        setState(() {
          _inPhoneBusy = false;
          if (history.isNotEmpty && !history.last.user) {
            history[history.length - 1] = ChatLine(
              false,
              display,
              streaming: false,
              cancelled: res.cancelled,
              modelBadge: inPhone.compactLabel,
            );
          }
          status = res.cancelled
              ? 'Stopped'
              : (res.tokensPerSec > 0
                    ? '${inPhone.compactLabel} · ${res.tokensPerSec.toStringAsFixed(1)} tok/s'
                    : inPhone.compactLabel);
        });
        _bottom();
        if (!res.cancelled && finalReply.isNotEmpty && (voiceView || speakChatReplies)) {
          await _read(finalReply);
        }
      } catch (e) {
        if (!mounted || epoch != token) return;
        MascotEngine.instance.notifyThinking(false);
        setState(() {
          _inPhoneBusy = false;
          if (history.isNotEmpty && !history.last.user && history.last.text.isEmpty) {
            history.removeLast();
          }
          status = '$e'.replaceFirst('Bad state: ', '');
        });
      }
      return;
    }

    // ------------------------------------------------------------ Cloud Mode Execution (Preserved 100%)
    if (decision == null && needsCamera(draft)) {
      await _offerPhoto(draft);
      return;
    }
    final work = widget.createTurn();
    final watch = Stopwatch()..start();
    final id = ++turnId;
    MascotEngine.instance.notifyThinking(true);
    setState(() {
      turn = work;
      status = 'Turn $id · Thinking';
    });
    _bottom();
    _sendWatchdog?.cancel();
    _sendWatchdog = Timer(const Duration(seconds: 45), () {
      if (!mounted || turn != work) return;
      work.cancel();
      MascotEngine.instance.notifyThinking(false);
      setState(() {
        turn = null;
        status = 'Reply timed out. Your draft is ready to retry.';
      });
    });
    try {
      final personaId = persona.toLowerCase().replaceAll(' ', '_');
      final prompts = await Future.wait([
        rootBundle.loadString('assets/prompts/personas/$personaId.txt'),
        rootBundle.loadString('assets/prompts/modes/${mode.toLowerCase()}.txt'),
      ]);
      if (!mounted || turn != work) return;
      String? androidLiveContext;
      if (defaultTargetPlatform == TargetPlatform.android && decision == null) {
        final notes = <String>[];
        try {
          const ch = MethodChannel('local.eno/android_tools');
          if (RegExp(
            r'\b(?:steps?|walk(?:ed|ing)?|distance|floors?|calories?|kcal|workout|workouts|exercise|fitness|health|active|sleep|slept|heart\s*rate|bpm|hrv|resting\s*hr|blood\s*pressure|bp|spo2|oxygen|glucose|blood\s*sugar|respiratory|temperature|weight|body\s*fat|bmi|height|water|hydration|nutrition|protein|carbs?|macros?|cycle|period|vitals?|wellness)\b',
            caseSensitive: false,
          ).hasMatch(draft)) {
            final h = await ch.invokeMethod<String>('readHealth');
            if (h != null && h.isNotEmpty) notes.add(h);
          }
          if (RegExp(
            r'\b(?:calendar|schedule|agenda|meetings?|events?|appointments?)\b',
            caseSensitive: false,
          ).hasMatch(draft)) {
            final c = await ch.invokeMethod<String>('readCalendar');
            if (c != null && c.isNotEmpty) notes.add(c);
          }
        } catch (_) {}
        if (notes.isNotEmpty) androidLiveContext = notes.join('\n');
      }
      if (!mounted || turn != work) return;
      final mascotCtx = MascotEngine.instance.buildAssistantContext();
      final combinedContext = [
        if (androidLiveContext != null) '[Live Android context]\n$androidLiveContext',
        ?mascotCtx,
      ].join('\n\n');
      final answer = await work.send(
        keyValue,
        decision?.photo == null ? model : provider.photoModel(model),
        cloudMessages(
          persona,
          mode,
          history,
          combinedContext.isEmpty ? draft : '$draft\n\n$combinedContext',
          instructions: [
            ...prompts,
            if (defaultTargetPlatform == TargetPlatform.iOS)
              'Eno on iPhone can analyse locally logged steps, workouts and nutrition and offer suggestions through the local Apple Health Fitness tracker. For personal step readings direct the user to Fitness. Never invent readings.',
            if (defaultTargetPlatform == TargetPlatform.android)
              'When live Google Health Connect or Google Calendar context is provided, answer using those real numbers directly and never invent readings. Never claim to have added, edited, or deleted a calendar event unless a verified calendar tool result confirms it.',
          ].join('\n'),
          photo: decision?.photo,
          allowCameraRequest: decision == null,
        ),
        provider: provider,
      );
      if (!mounted || turn != work) return;
      final parsed = parseCameraRequest(answer);
      final cleanAnswer = parsed.cleanText;
      if (parsed.requested && decision == null) {
        setState(() {
          turn = null;
          status = cleanAnswer.isNotEmpty
              ? cleanAnswer
              : 'A photo would help with this question.';
        });
        if (cleanAnswer.isNotEmpty && (voiceView || speakChatReplies)) {
          await _read(cleanAnswer);
        }
        if (!mounted) return;
        await _offerPhoto(draft);
        return;
      }
      setState(() {
        history.addAll([ChatLine(true, draft), ChatLine(false, cleanAnswer)]);
        if (history.length > 24) history.removeRange(0, 2);
        input.clear();
        final elapsed = watch.elapsedMilliseconds;
        status = 'Turn $id · Reply in ${elapsed}ms\n${timings.add(elapsed)}';
      });
      _bottom();
      if (voiceView || speakChatReplies) await _read(cleanAnswer);
    } catch (e) {
      if (mounted && turn == work) {
        setState(
          () => status = e is CloudFailure
              ? e.message
              : 'Reply unavailable. Your draft is ready to retry.',
        );
      }
    } finally {
      _sendWatchdog?.cancel();
      _sendWatchdog = null;
      MascotEngine.instance.notifyThinking(false);
      if (mounted && turn == work) setState(() => turn = null);
    }
  }

  static const androidSpeech = MethodChannel('local.eno/dictation');

  Future<void> _cancelMic() async {
    try {
      if ((defaultTargetPlatform == TargetPlatform.android)) {
        await androidSpeech.invokeMethod<void>('cancel');
      } else {
        await speech.cancel();
      }
    } catch (_) {
      /* The platform session may already have ended. */
    }
  }

  void _finishSpeech(String message, {bool review = false}) {
    if (!mounted || !listening) return;
    MascotEngine.instance.notifyListening(false);
    setState(() {
      epoch++;
      listening = false;
      preparing = false;
      status = message;
    });
    if (review && voiceView && !_localAgenda(input.text) && needsCamera(input.text)) {
      unawaited(_offerPhoto(input.text.trim()));
    }
  }

  Future<void> _dictate() async {
    if (listening) {
      try {
        if ((defaultTargetPlatform == TargetPlatform.android)) {
          await androidSpeech.invokeMethod<void>('finish');
        } else {
          await speech.stop();
        }
      } catch (_) {
        await _cancelMic();
        _finishSpeech('Speech input unavailable.');
      }
      return;
    }
    final token = ++epoch;
    final prefix = input.text.trim();
    void applyWords(String words) {
      if (!mounted || token != epoch || !listening) return;
      input.text = [
        if (prefix.isNotEmpty) prefix,
        words,
      ].join(' ').characters.take(2000).toString();
    }

    setState(() => preparing = true);
    try {
      if ((defaultTargetPlatform == TargetPlatform.android)) {
        setState(() {
          listening = true;
          preparing = false;
          status = 'Listening';
        });
        final words = await androidSpeech
            .invokeMethod<String>('dictate')
            .timeout(const Duration(seconds: 60));
        if (!mounted || token != epoch) return;
        if (words != null) applyWords(words);
        _finishSpeech(
          words == null
              ? 'On-device dictation unavailable. Type your message or check permissions.'
              : 'Review your words, then send.',
          review: words != null,
        );
        return;
      }
      final ok = await speech.initialize(
        onError: (_) => _finishSpeech(
          'Dictation unavailable. Type your message or check permissions.',
        ),
        onStatus: (s) {
          if (s == 'done') {
            _finishSpeech('Review your words, then send.', review: true);
          }
        },
      );
      if (!mounted || token != epoch) return;
      if (!ok) {
        setState(
          () => status =
              'Allow microphone and speech access, or type your message.',
        );
        return;
      }
      setState(() {
        listening = true;
        status = 'Listening';
      });
      await speech.listen(
        listenOptions: SpeechListenOptions(onDevice: true),
        onResult: (r) {
          if (!mounted || token != epoch) return;
          applyWords(r.recognizedWords);
          if (r.finalResult) {
            _finishSpeech('Review your words, then send.', review: true);
          }
        },
      );
    } catch (_) {
      if (mounted && token == epoch) {
        await _cancelMic();
        if (mounted && token == epoch) {
          _finishSpeech('Speech input unavailable.');
        }
      }
    } finally {
      if (mounted && token == epoch) setState(() => preparing = false);
    }
  }

  Future<void> _read(String text) async {
    final token = ++epoch;
    MascotEngine.instance.notifySpeechStarted();
    try {
      setState(() => speaking = true);
      voice.setProgressHandler((_, _, _, word) {
        MascotEngine.instance.notifySpeechWordProgress(word);
      });
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        await voice.setIosAudioCategory(
          IosTextToSpeechAudioCategory.playback,
          const [],
        );
        if (!mounted || epoch != token) return;
      }
      String? savedVoice;
      try {
        savedVoice = await storage.read(key: 'eno.assist.voice.v1');
      } catch (_) {}
      await configureEnoVoice(
        voice,
        persona: persona,
        savedAssistVoice: savedVoice,
      );
      if (!mounted || epoch != token) return;
      await voice.awaitSpeakCompletion(true);
      if (!mounted || epoch != token) return;
      final limit = (defaultTargetPlatform == TargetPlatform.android)
          ? (await voice.getMaxSpeechInputLength ?? 1000)
          : 1000;
      for (final chunk in speechChunks(text, limit)) {
        if (!mounted || epoch != token) return;
        final result = await voice
            .speak(chunk, focus: true)
            .timeout(const Duration(minutes: 3));
        if (result != 1) throw StateError('Speech playback');
      }
    } catch (_) {
      if (mounted && epoch == token) {
        await voice.stop().catchError((_) => 0);
        if (mounted && epoch == token) {
          setState(() => status = 'Speech playback unavailable.');
        }
      }
    } finally {
      MascotEngine.instance.notifySpeechStopped();
      if (mounted && epoch == token) setState(() => speaking = false);
    }
  }

  void _stopTurn() {
    if (isLocal && local.isBusy) {
      unawaited(local.cancelActiveTurn(bargeIn: true));
      return;
    }
    setState(() {
      _stop();
      status = 'Stopped';
    });
  }

  void _stop() {
    epoch++;
    _sendWatchdog?.cancel();
    _sendWatchdog = null;
    turn?.cancel();
    turn = null;
    if (listening || preparing) unawaited(_cancelMic());
    if (speaking) unawaited(voice.stop().catchError((_) => 0));
    listening = false;
    speaking = false;
    preparing = false;
    if (local.isBusy) {
      unawaited(local.cancelActiveTurn(bargeIn: false));
    }
    if (_inPhoneBusy || inPhone.isGenerating) {
      _inPhoneBusy = false;
      unawaited(inPhone.cancelGeneration());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      MascotEngine.instance.setAppLifecycleActive(true);
      unawaited(_checkSiriCamera());
      unawaited(_checkAndroidLaunchTarget());
      if (isLocal && local.isPaired && !local.isConnected) {
        unawaited(local.connect());
      }
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      MascotEngine.instance.setAppLifecycleActive(false);
      if (turn != null || listening || speaking || preparing || local.isBusy) {
        setState(() {
          _stop();
          status = 'Paused';
        });
      }
    }
  }

  @override
  void dispose() {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      siriCamera.setMethodCallHandler(null);
    }
    local.onVoiceRequest = null;
    local.onCameraToolRequested = null;
    local.removeListener(_onLocalChanged);
    inPhone.removeListener(_onInPhoneChanged);
    WidgetsBinding.instance.removeObserver(this);
    MascotEngine.instance.setAppLifecycleActive(false);
    _stop();
    if (_ownsLocalController) {
      local.dispose();
    }
    if (_ownsInPhoneController) {
      inPhone.dispose();
    }
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final busy =
        !ready ||
        turn != null ||
        listening ||
        preparing ||
        speaking ||
        local.isBusy ||
        _inPhoneBusy;
    final activeHistory = isLocal ? local.history : history;
    final latestReply = activeHistory.isNotEmpty && !activeHistory.last.user
        ? activeHistory.last : null;
    final preferChart = latestReply != null && activeHistory.length >= 2 &&
        activeHistory[activeHistory.length - 2].user &&
        GeneratedReply.chartRequested(activeHistory[activeHistory.length - 2].text);
    final effectiveStatus = isLocal
        ? (status.isNotEmpty ? status : local.statusMessage)
        : status;

    Future<void> openPlanner() async {
      if (defaultTargetPlatform == TargetPlatform.android) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(builder: (_) => const PlannerPage()),
        );
        return;
      }
      try {
        await const MethodChannel('local.eno/planner').invokeMethod<void>('open');
      } on PlatformException {
        if (mounted) {
          setState(() => status = 'Reopen Eno to use Planner.');
        }
      }
    }

    Future<void> openWellbeing() async {
      if (defaultTargetPlatform == TargetPlatform.android) {
        await showAndroidHealthSheet(context);
        return;
      }
      try {
        await const MethodChannel('local.eno/fitness').invokeMethod<void>('open');
      } on PlatformException {
        if (mounted) {
          setState(() => status = 'Reopen Eno to view Fitness.');
        }
      }
    }

    void clearConversation() {
      if (isLocal) {
        unawaited(local.deleteCurrentConversation());
        setState(() {
          input.clear();
          status = '';
        });
        unawaited(_syncNativeAssistantConfig());
      } else {
        if (isInPhone) {
          unawaited(
            inPhone.resetConversation(
              systemPrompt: _inPhoneSystemPrompt(),
            ),
          );
        }
        setState(() {
          recentFitness = null;
          history.clear();
          timings.clear();
          input.clear();
          status = '';
        });
        unawaited(_syncNativeAssistantConfig());
      }
    }

    void openUnifiedSettings({
      EnoSettingsSection initialSection = EnoSettingsSection.general,
    }) {
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => EnoUnifiedSettingsPage(
            activeMode: activeMode,
            persona: persona,
            mode: mode,
            speakChatReplies: speakChatReplies,
            initialSection: initialSection,
            onSelectEngine: _switchMode,
            onOpenCloudSettings: _settings,
            onOpenLocalSettings: _openLocalSettings,
            onOpenInPhoneSettings: _openInPhoneSettings,
            onUpdateVoicePrefs: ({
              String? persona,
              String? mode,
              bool? speakChatReplies,
            }) async {
              setState(() {
                if (persona != null) this.persona = persona;
                if (mode != null) this.mode = mode;
                if (speakChatReplies != null) {
                  this.speakChatReplies = speakChatReplies;
                }
              });
              MascotEngine.instance.setPersona(this.persona);
              try {
                await storage.write(
                  key: settingsKey,
                  value: jsonEncode({
                    'provider': provider.name,
                    'key': keyValue,
                    'model': model,
                    'persona': this.persona,
                    'mode': this.mode,
                    'spoken': this.speakChatReplies,
                  }),
                );
              } catch (_) {}
              unawaited(_syncNativeAssistantConfig());
            },
            onOpenWellbeing: () => unawaited(openWellbeing()),
            onOpenPlanner: () => unawaited(openPlanner()),
            onOpenBearHome: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => EnoSpacePage(
                  onStartVoice: () => _dictate(),
                  onOpenCamera: () => _offerPhoto(input.text.trim()),
                  onOpenPlanner: defaultTargetPlatform == TargetPlatform.android
                      ? () => unawaited(openPlanner())
                      : null,
                ),
              ),
            ),
          ),
        ),
      );
    }

    void openFolderMenu() {
      unawaited(
        showEnoFolderPopup(
          context,
          title: 'ENO Space',
          items: [
            EnoFolderItem(
              label: 'Wellbeing',
              icon: Icons.spa_rounded,
              tint: const Color(0xFF4F9D7A),
              enabled: !busy,
              onTap: () => unawaited(openWellbeing()),
            ),
            EnoFolderItem(
              label: 'Planner',
              icon: Icons.event_rounded,
              tint: const Color(0xFF4A8FE7),
              enabled: !busy,
              onTap: () => unawaited(openPlanner()),
            ),
            EnoFolderItem(
              label: 'Camera',
              icon: Icons.photo_camera_rounded,
              tint: const Color(0xFFE5984E),
              enabled: !busy,
              onTap: () => _offerPhoto(input.text.trim()),
            ),
            EnoFolderItem(
              label: 'Bear Home',
              icon: Icons.pets_rounded,
              tint: const Color(0xFFA6744F),
              enabled: !busy,
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => EnoSpacePage(
                    onStartVoice: () => _dictate(),
                    onOpenCamera: () => _offerPhoto(input.text.trim()),
                    onOpenPlanner: defaultTargetPlatform == TargetPlatform.android
                        ? () => unawaited(openPlanner())
                        : null,
                  ),
                ),
              ),
            ),
            EnoFolderItem(
              label: 'Settings',
              icon: Icons.tune_rounded,
              tint: const Color(0xFF3E7A65),
              enabled: ready && !busy,
              onTap: () => openUnifiedSettings(),
            ),
            EnoFolderItem(
              label: 'Clear Chat',
              icon: Icons.delete_sweep_rounded,
              tint: const Color(0xFFD96B52),
              enabled: !busy,
              onTap: clearConversation,
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'eno.',
          style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.5),
        ),
        actions: [
          if (defaultTargetPlatform == TargetPlatform.iOS ||
              defaultTargetPlatform == TargetPlatform.android)
            IconButton(
              tooltip: 'Wellbeing Space',
              icon: const Icon(Icons.spa_outlined),
              onPressed: busy ? null : () => unawaited(openWellbeing()),
            ),
          IconButton(
            tooltip: 'Cloud settings',
            icon: const Icon(Icons.tune_rounded),
            onPressed: ready && !busy ? _settings : null,
          ),
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: IconButton.filledTonal(
              tooltip: 'ENO Space folder',
              icon: const Icon(Icons.grid_view_rounded, size: 20),
              onPressed: openFolderMenu,
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
            children: [
              // ------------------------------------------------------------ Cloud / Mac Local / InPhone Selector Bar
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    ChoiceChip(
                      label: const Text('Cloud Mode'),
                      selected: activeMode == InferenceMode.cloud,
                      onSelected: (_) => _switchMode(InferenceMode.cloud),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('Local Mode'),
                      selected: isLocal,
                      onSelected: (_) => _switchMode(InferenceMode.local),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      avatar: const Icon(Icons.memory_rounded, size: 16),
                      label: const Text('InPhone'),
                      selected: isInPhone,
                      onSelected: (_) => _switchMode(InferenceMode.inPhone),
                    ),
                    if (isLocal && local.isPaired) ...[
                      const SizedBox(width: 8),
                      ActionChip(
                        avatar: const Icon(Icons.memory, size: 16),
                        label: Text(local.activeModel ?? 'Select Mac model'),
                        onPressed: busy ? null : _pickLocalModelSheet,
                      ),
                    ],
                    if (isInPhone) ...[
                      const SizedBox(width: 8),
                      ActionChip(
                        avatar: Icon(
                          inPhone.isReady
                              ? Icons.offline_bolt_rounded
                              : Icons.download_for_offline_outlined,
                          size: 16,
                        ),
                        label: Text(inPhone.compactLabel),
                        onPressed: busy ? null : _openInPhoneSettings,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 6),
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: true,
                    label: Text('Voice'),
                    icon: Icon(Icons.graphic_eq),
                  ),
                  ButtonSegment(
                    value: false,
                    label: Text('Chat'),
                    icon: Icon(Icons.chat_bubble_outline),
                  ),
                ],
                selected: {voiceView},
                onSelectionChanged: (values) {
                  setState(() => voiceView = values.single);
                  if (!voiceView) _bottom();
                },
              ),
              Expanded(
                child: isLocal
                    ? (voiceView || !local.isPaired
                          ? VoiceSurface(
                              heading: !local.isPaired
                                  ? 'Connect to your Mac'
                                  : local.isSpeaking
                                  ? 'Speaking'
                                  : local.activeTurnId != null &&
                                        !local.isRecording
                                  ? 'Thinking on Mac'
                                  : local.isRecording
                                  ? 'Listening'
                                  : 'Talk to $persona',
                              subtitleBadge: local.connectionBadge,
                              preferChart: preferChart,
                              replyKey: activeHistory.length,
                              showReply: !local.isRecording && activeHistory.isNotEmpty && !activeHistory.last.user && activeHistory.last.text.isNotEmpty,
                              completedReply: activeHistory.isNotEmpty && !activeHistory.last.user && !activeHistory.last.streaming && !activeHistory.last.cancelled,
                              detail: activeHistory.isEmpty
                                  ? ''
                                  : activeHistory.last.text,
                              active: local.isBusy,
                              icon: !local.isPaired
                                  ? Icons.desktop_mac_outlined
                                  : local.isRecording
                                  ? Icons.check_rounded
                                  : (local.activeTurnId != null ||
                                        local.isSpeaking)
                                  ? Icons.stop_rounded
                                  : Icons.mic,
                              action: !local.isPaired
                                  ? 'Pair with your Mac'
                                  : local.isRecording
                                  ? 'Send voice to Mac'
                                  : (local.activeTurnId != null ||
                                        local.isSpeaking)
                                  ? 'Stop'
                                  : 'Tap to talk',
                              actionLabel: !local.isPaired
                                  ? 'Pair with your Mac'
                                  : local.isRecording
                                  ? 'Finish local voice recording'
                                  : (local.activeTurnId != null ||
                                        local.isSpeaking)
                                  ? 'Stop current turn'
                                  : 'Stream voice privately to Mac',
                              onAction: !ready || preparing
                                  ? null
                                  : speaking
                                  ? _stopTurn
                                  : !local.isPaired
                                  ? _openLocalSettings
                                  : local.isRecording
                                  ? local.finishVoiceRecording
                                  : (local.activeTurnId != null ||
                                        local.isSpeaking)
                                  ? _stopTurn
                                  : local.toggleVoiceRecording,
                            )
                          : ConversationThread(
                              history: activeHistory,
                              persona: persona,
                              controller: scroll,
                              pending: null,
                              onRead: busy ? null : _read,
                              onRegenerate: busy
                                  ? null
                                  : () => local.regenerateLastTurn(
                                      persona: persona,
                                      mode: mode,
                                      wantAudio: speakChatReplies,
                                    ),
                            ))
                    : (voiceView || (!isInPhone && keyValue.isEmpty)
                          ? VoiceSurface(
                              heading: isInPhone
                                  ? (!inPhone.isReady &&
                                            !inPhone.catalogue.any((m) => m.installed)
                                        ? 'Set up InPhone model'
                                        : speaking
                                        ? 'Speaking'
                                        : _inPhoneBusy
                                        ? 'Thinking on phone'
                                        : listening
                                        ? 'Listening'
                                        : 'Talk to $persona')
                                  : keyValue.isEmpty
                                  ? 'Connect to ${provider.label}'
                                  : speaking
                                  ? 'Speaking'
                                  : turn != null
                                  ? 'Thinking'
                                  : listening
                                  ? 'Listening'
                                  : 'Talk to $persona',
                              subtitleBadge: isInPhone ? inPhone.statusBanner : null,
                              preferChart: preferChart,
                              replyKey: history.length,
                              showReply: !listening && (turn == null || speaking) && history.isNotEmpty && !history.last.user,
                              completedReply: (turn == null && !_inPhoneBusy || speaking) && history.isNotEmpty && !history.last.user && !history.last.streaming && !history.last.cancelled,
                              detail: (turn != null || _inPhoneBusy) && !speaking
                                  ? (history.isNotEmpty && !history.last.user && history.last.text.isNotEmpty
                                        ? history.last.text
                                        : input.text)
                                  : (history.isEmpty ? '' : history.last.text),
                              active:
                                  listening ||
                                  preparing ||
                                  turn != null ||
                                  _inPhoneBusy ||
                                  speaking,
                              icon: isInPhone
                                  ? (!inPhone.isReady &&
                                            !inPhone.catalogue.any((m) => m.installed)
                                        ? Icons.memory_rounded
                                        : (listening || speaking || _inPhoneBusy)
                                        ? Icons.stop_rounded
                                        : Icons.mic)
                                  : keyValue.isEmpty
                                  ? Icons.tune
                                  : listening || speaking || turn != null
                                  ? Icons.stop_rounded
                                  : Icons.mic,
                              action: isInPhone
                                  ? (!inPhone.isReady &&
                                            !inPhone.catalogue.any((m) => m.installed)
                                        ? 'Download InPhone model'
                                        : (speaking || _inPhoneBusy)
                                        ? 'Stop'
                                        : listening
                                        ? 'Finish dictation'
                                        : 'Tap to talk')
                                  : keyValue.isEmpty
                                  ? 'Set up cloud chat'
                                  : speaking || turn != null
                                  ? 'Stop'
                                  : listening
                                  ? 'Finish dictation'
                                  : 'Tap to talk',
                              actionLabel: isInPhone
                                  ? (!inPhone.isReady &&
                                            !inPhone.catalogue.any((m) => m.installed)
                                        ? 'Open InPhone model manager'
                                        : (_inPhoneBusy || speaking)
                                        ? 'Stop current turn'
                                        : listening
                                        ? 'Finish dictation'
                                        : 'Dictate to InPhone')
                                  : keyValue.isEmpty
                                  ? 'Cloud setup'
                                  : turn != null || speaking
                                  ? 'Stop current turn'
                                  : listening
                                  ? 'Finish dictation'
                                  : 'Dictate draft',
                              onAction: !ready || preparing
                                  ? null
                                  : isInPhone
                                  ? (!inPhone.isReady &&
                                            !inPhone.catalogue.any((m) => m.installed)
                                        ? _openInPhoneSettings
                                        : (_inPhoneBusy || speaking)
                                        ? _stopTurn
                                        : _dictate)
                                  : keyValue.isEmpty
                                  ? _settings
                                  : (turn != null || speaking)
                                  ? _stopTurn
                                  : _dictate,
                            )
                          : ConversationThread(
                              history: history,
                              persona: persona,
                              controller: scroll,
                              pending: turn != null && !speaking
                                  ? input.text
                                  : null,
                              onRead: busy ? null : _read,
                            )),
              ),
              if (effectiveStatus.isNotEmpty && effectiveStatus != latestReply?.text)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      effectiveStatus,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
              if (isLocal && local.lastError != null && !local.isBusy)
                TextButton(
                  onPressed: () => _switchMode(InferenceMode.cloud),
                  child: const Text('Switch explicitly to Cloud Mode'),
                ),
              if (!voiceView &&
                  (turn != null ||
                      speaking ||
                      _inPhoneBusy ||
                      (isLocal && local.isBusy)))
                TextButton(onPressed: _stopTurn, child: const Text('Stop')),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(26),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Row(
                    children: [
                      if (!voiceView)
                        IconButton(
                          tooltip: isLocal
                              ? (local.isRecording
                                    ? 'Finish local voice recording'
                                    : 'Stream voice privately to Mac')
                              : (listening
                                    ? 'Finish dictation'
                                    : 'Dictate draft'),
                          onPressed: isLocal
                              ? (!ready ||
                                        !local.isPaired ||
                                        (local.isBusy && !local.isRecording)
                                    ? null
                                    : local.toggleVoiceRecording)
                              : (!ready ||
                                        (!isInPhone && keyValue.isEmpty) ||
                                        preparing ||
                                        speaking ||
                                        turn != null ||
                                        _inPhoneBusy
                                    ? null
                                    : _dictate),
                          icon: Icon(
                            (isLocal ? local.isRecording : listening)
                                ? Icons.stop
                                : Icons.mic_none,
                          ),
                        ),
                      Expanded(
                        child: TextField(
                          controller: input,
                          enabled:
                              ready &&
                              !listening &&
                              !preparing &&
                              turn == null &&
                              !local.isBusy &&
                              !_inPhoneBusy &&
                              (isLocal
                                  ? (local.isPaired ||
                                        defaultTargetPlatform ==
                                            TargetPlatform.iOS ||
                                        defaultTargetPlatform ==
                                            TargetPlatform.android)
                                  : (isInPhone ||
                                        keyValue.isNotEmpty ||
                                        defaultTargetPlatform ==
                                            TargetPlatform.iOS ||
                                        defaultTargetPlatform ==
                                            TargetPlatform.android)),
                          maxLength: 2000,
                          minLines: 1,
                          maxLines: 3,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: InputDecoration(
                            hintText: isLocal
                                ? 'Message your Mac privately'
                                : isInPhone
                                ? 'Message Eno on this phone (offline)'
                                : (voiceView
                                      ? 'Review or type a message'
                                      : 'Message Eno'),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            border: InputBorder.none,
                            counterText: '',
                          ),
                        ),
                      ),
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: input,
                        builder: (context, value, _) {
                          final agenda = _localAgenda(value.text);
                          final ocr = defaultTargetPlatform == TargetPlatform.iOS && _pureReadOnlyRe.hasMatch(value.text);
                          final localIntent = ocr || agenda || _localFitness(value.text);
                          return IconButton.filled(
                            tooltip: ocr ? 'Read on iPhone' : agenda
                                ? 'Check Planner'
                                : localIntent
                                ? 'Check Apple Health'
                                : isLocal
                                ? 'Send privately to Mac'
                                : isInPhone
                                ? 'Send on this phone (offline)'
                                : 'Send to ${provider.label}',
                            onPressed:
                                (!ready ||
                                        listening ||
                                        preparing ||
                                        turn != null ||
                                        local.isBusy ||
                                        _inPhoneBusy) ||
                                    (!localIntent &&
                                        !isInPhone &&
                                        defaultTargetPlatform !=
                                            TargetPlatform.android &&
                                        (isLocal
                                            ? !local.isPaired
                                            : keyValue.isEmpty))
                                ? null
                                : _send,
                            icon: const Icon(Icons.arrow_upward_rounded),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  isLocal
                      ? local.connectionBadge
                      : 'Cloud · ${Uri.parse(provider.endpoint).host}',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
            InAppFloatingCompanion(
              onTalk: () {
                if (!busy) _dictate();
              },
              onPhoto: () {
                if (!busy) _offerPhoto(input.text.trim());
              },
              onSpace: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => EnoSpacePage(
                    onStartVoice: () => _dictate(),
                    onOpenCamera: () => _offerPhoto(input.text.trim()),
                  ),
                ),
              ),
              onPlanner: defaultTargetPlatform == TargetPlatform.android
                  ? () => Navigator.of(context).push<void>(
                      MaterialPageRoute(builder: (_) => const PlannerPage()),
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

class CloudSettings extends StatefulWidget {
  const CloudSettings({
    super.key,
    this.provider = CloudProvider.modeluxai,
    required this.hasKey,
    required this.model,
    this.persona = "Lewis",
    this.mode = "Normal",
    this.spoken = false,
  });
  final CloudProvider provider;
  final bool hasKey;
  final String model, persona, mode;
  final bool spoken;
  @override
  State<CloudSettings> createState() => _CloudSettingsState();
}

class _CloudSettingsState extends State<CloudSettings> {
  late CloudProvider provider = widget.provider;
  bool get reuseKey => widget.hasKey && provider == widget.provider;
  late String persona = widget.persona, mode = widget.mode;
  late bool spoken = widget.spoken;
  final secret = TextEditingController();
  late final model = TextEditingController(text: widget.model);
  final form = GlobalKey<FormState>();
  @override
  void dispose() {
    secret.dispose();
    model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Settings')),
    body: Form(
      key: form,
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          DropdownButtonFormField<CloudProvider>(
            initialValue: provider,
            decoration: const InputDecoration(labelText: 'Cloud provider'),
            items: [
              for (final p in CloudProvider.values)
                DropdownMenuItem(value: p, child: Text(p.label)),
            ],
            onChanged: (p) {
              if (p == null || p == provider) return;
              setState(() {
                provider = p;
                secret.clear();
                model.text = p == widget.provider ? widget.model : '';
              });
            },
          ),
          Text(
            '${provider.label} receives your sent text, recent turns, persona and mode. Your account may be charged. Use a key and model ID from this provider. For photos, choose an image-capable model.',
          ),
          if (provider == CloudProvider.claude)
            const Text('Use a workspace-scoped Claude API key.'),
          const SizedBox(height: 20),
          TextFormField(
            controller: secret,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            maxLength: 512,
            decoration: InputDecoration(
              labelText: reuseKey
                  ? 'Replacement key (optional)'
                  : 'Personal API key',
            ),
            validator: (s) =>
                ((s ?? '').trim().isEmpty && !reuseKey) ||
                    RegExp(r'\s').hasMatch((s ?? '').trim())
                ? 'Enter a valid personal key'
                : null,
          ),
          if (provider == CloudProvider.gemini)
            Wrap(spacing: 8, children: [
              for (final choice in googleModelChoices.entries)
                ActionChip(label: Text(choice.key), onPressed: () => model.text = choice.value),
            ]),
          TextFormField(
            controller: model,
            autocorrect: false,
            maxLength: 128,
            decoration: const InputDecoration(labelText: 'Model ID'),
            validator: (s) =>
                (s ?? '').trim().isEmpty ? 'Enter your model ID' : null,
          ),
          DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: _normalizePersona(persona),
            decoration: const InputDecoration(labelText: 'Persona'),
            items: [
              for (final p in _personas)
                DropdownMenuItem(
                  value: p,
                  child: Text(
                    p == 'Lewis'
                        ? 'Lewis · British (Male)'
                        : 'Lucy · British (Female)',
                  ),
                ),
            ],
            onChanged: (p) {
              if (p != null) setState(() => persona = p);
            },
          ),
          DropdownButtonFormField<String>(
            initialValue: mode,
            decoration: const InputDecoration(labelText: 'Mode'),
            items: [
              for (final m in _modes)
                DropdownMenuItem(value: m, child: Text(m)),
            ],
            onChanged: (m) {
              if (m != null) setState(() => mode = m);
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Read Chat replies aloud'),
            value: spoken,
            onChanged: (value) => setState(() => spoken = value),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(context, (
                  provider: provider,
                  key: secret.text.trim(),
                  model: model.text.trim(),
                  persona: persona,
                  mode: mode,
                  spoken: spoken,
                ));
              }
            },
            child: const Text('Save on this phone'),
          ),
          if (defaultTargetPlatform == TargetPlatform.iOS)
            ListTile(
              leading: const Icon(Icons.mic_none),
              title: const Text('Save Ask ENO AI shortcut'),
              subtitle: const Text(
                'Optional Home Screen icon. Save to Files, open it and tap Add Shortcut, then Add to Home Screen. “Siri, Ask ENO AI” works without it: say it, then speak your request.',
              ),
              onTap: () async {
                try {
                  await const MethodChannel(
                    'local.eno/siri_camera',
                  ).invokeMethod<void>('exportAskShortcut');
                } on PlatformException {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Could not open Files. Try again.'),
                      ),
                    );
                  }
                }
              },
            ),
          if (widget.hasKey)
            TextButton(
              onPressed: () => Navigator.pop(context, (
                provider: CloudProvider.modeluxai,
                key: '',
                model: '',
                persona: 'Lewis',
                mode: 'Normal',
                spoken: false,
              )),
              child: const Text('Forget cloud key and clear chat'),
            ),
        ],
      ),
    ),
  );
}
