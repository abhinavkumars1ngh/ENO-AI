import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'eno_theme.dart';
import 'inference_provider.dart';
import 'mascot/mascot_engine.dart';
import 'mascot/mascot_types.dart';

enum EnoSettingsSection {
  general('General', Icons.tune_rounded),
  island('Dynamic Island', Icons.panorama_horizontal_rounded),
  appearance('Appearance', Icons.palette_outlined),
  mascot('Living Bear', Icons.pets_rounded),
  connected('Connected', Icons.hub_outlined);

  const EnoSettingsSection(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Clean, unified Antigravity-style Settings Hub combining all ENO preferences
/// into one calm, categorized workspace:
/// - General (AI Engine, Cloud/Mac/InPhone setup, Persona, Mode, Voice replies)
/// - Dynamic Island (Custom X/Y position with live phone preview, presets, overlay)
/// - Appearance (5 persisted themes)
/// - Living Bear (Motion sensors, tilt/toss physics, sensitivity, haptics, performance)
/// - Connected (Wellbeing / BLE Band, Calendar / Planner, Bear Home)
class EnoUnifiedSettingsPage extends StatefulWidget {
  const EnoUnifiedSettingsPage({
    super.key,
    required this.activeMode,
    required this.persona,
    required this.mode,
    required this.speakChatReplies,
    required this.onSelectEngine,
    required this.onOpenCloudSettings,
    required this.onOpenLocalSettings,
    required this.onOpenInPhoneSettings,
    required this.onUpdateVoicePrefs,
    this.onOpenWellbeing,
    this.onOpenPlanner,
    this.onOpenBearHome,
    this.initialSection = EnoSettingsSection.general,
  });

  final InferenceMode activeMode;
  final String persona;
  final String mode;
  final bool speakChatReplies;
  final void Function(InferenceMode mode) onSelectEngine;
  final VoidCallback onOpenCloudSettings;
  final VoidCallback onOpenLocalSettings;
  final VoidCallback onOpenInPhoneSettings;
  final Future<void> Function({
    String? persona,
    String? mode,
    bool? speakChatReplies,
  }) onUpdateVoicePrefs;
  final VoidCallback? onOpenWellbeing;
  final VoidCallback? onOpenPlanner;
  final VoidCallback? onOpenBearHome;
  final EnoSettingsSection initialSection;

  @override
  State<EnoUnifiedSettingsPage> createState() => _EnoUnifiedSettingsPageState();
}

class _EnoUnifiedSettingsPageState extends State<EnoUnifiedSettingsPage> {
  static const _toolsChannel = MethodChannel('local.eno/android_tools');

  late EnoSettingsSection _section = widget.initialSection;
  late InferenceMode _activeMode = widget.activeMode;
  late String _persona = widget.persona;
  late String _mode = widget.mode;
  late bool _speakReplies = widget.speakChatReplies;

  // Dynamic Island position state (Android)
  bool _islandUseCustom = false;
  double _islandOffsetX = 0.0;
  double _islandOffsetY = 10.0;
  bool _hasOverlayPerm = false;
  bool _loadingIsland = true;

  // Native Android 16 / ColorOS 16 Live Alerts state
  bool _liveAlertSupported = false;
  String _islandMode = 'custom_overlay'; // 'native_live' | 'custom_overlay'
  bool _liveAlertActive = false;
  bool _liveAlertPromotedAllowed = false;
  String _liveAlertNote = '';

  MascotEngine get _mascot => MascotEngine.instance;

  bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

  List<EnoSettingsSection> get _visibleSections => [
    EnoSettingsSection.general,
    if (_isAndroid) EnoSettingsSection.island,
    EnoSettingsSection.appearance,
    EnoSettingsSection.mascot,
    EnoSettingsSection.connected,
  ];

  @override
  void initState() {
    super.initState();
    if (!_isAndroid && _section == EnoSettingsSection.island) {
      _section = EnoSettingsSection.general;
    }
    if (_isAndroid) {
      unawaited(_loadIslandState());
    } else {
      _loadingIsland = false;
    }
  }

  Future<void> _loadIslandState() async {
    try {
      final pos = await _toolsChannel.invokeMapMethod<String, dynamic>(
        'getIslandPosition',
      );
      final live = await _toolsChannel.invokeMapMethod<String, dynamic>(
        'getLiveAlertStatus',
      );
      final perm = await _mascot.hasAndroidOverlayPermission();
      if (!mounted) return;
      setState(() {
        _islandUseCustom = pos?['useCustom'] == true;
        _islandOffsetX = ((pos?['offsetXDp'] as num?)?.toDouble() ?? 0.0)
            .clamp(-140.0, 140.0);
        _islandOffsetY = ((pos?['offsetYDp'] as num?)?.toDouble() ?? 10.0)
            .clamp(0.0, 160.0);
        _liveAlertSupported = live?['supported'] == true;
        _islandMode = (live?['mode'] as String?) ??
            (_liveAlertSupported ? 'native_live' : 'custom_overlay');
        _liveAlertActive = live?['active'] == true;
        _liveAlertPromotedAllowed = live?['canPostPromoted'] == true;
        _hasOverlayPerm = perm;
        _loadingIsland = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingIsland = false);
    }
  }

  Future<void> _applyIslandPosition({
    required bool useCustom,
    required double x,
    required double y,
  }) async {
    setState(() {
      _islandUseCustom = useCustom;
      _islandOffsetX = x.clamp(-140.0, 140.0);
      _islandOffsetY = y.clamp(0.0, 160.0);
    });
    try {
      await _toolsChannel.invokeMethod<void>('setIslandPosition', {
        'useCustom': _islandUseCustom,
        'offsetXDp': _islandOffsetX,
        'offsetYDp': _islandOffsetY,
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isWide = MediaQuery.of(context).size.width >= 680;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Settings',
          style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.3),
        ),
        centerTitle: false,
      ),
      body: SafeArea(
        child: isWide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 210,
                    child: _buildSidebarNav(cs),
                  ),
                  VerticalDivider(
                    width: 1,
                    color: cs.outlineVariant.withValues(alpha: 0.45),
                  ),
                  Expanded(child: _buildSectionBody(cs)),
                ],
              )
            : Column(
                children: [
                  _buildTopPillNav(cs),
                  Divider(
                    height: 1,
                    color: cs.outlineVariant.withValues(alpha: 0.4),
                  ),
                  Expanded(child: _buildSectionBody(cs)),
                ],
              ),
      ),
    );
  }

  Widget _buildSidebarNav(ColorScheme cs) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      children: [
        for (final s in _visibleSections)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: ListTile(
              dense: true,
              selected: _section == s,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              selectedTileColor: cs.primary.withValues(alpha: 0.12),
              leading: Icon(
                s.icon,
                size: 19,
                color: _section == s ? cs.primary : cs.onSurfaceVariant,
              ),
              title: Text(
                s.label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: _section == s ? FontWeight.w700 : FontWeight.w500,
                  color: _section == s ? cs.primary : cs.onSurface,
                ),
              ),
              onTap: () => setState(() => _section = s),
            ),
          ),
      ],
    );
  }

  Widget _buildTopPillNav(ColorScheme cs) {
    return SizedBox(
      height: 52,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        itemCount: _visibleSections.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final s = _visibleSections[i];
          final active = _section == s;
          return ChoiceChip(
            showCheckmark: false,
            avatar: Icon(
              s.icon,
              size: 16,
              color: active ? cs.onPrimary : cs.onSurfaceVariant,
            ),
            label: Text(
              s.label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? cs.onPrimary : cs.onSurface,
              ),
            ),
            selected: active,
            selectedColor: cs.primary,
            backgroundColor: cs.surfaceContainerLow,
            side: BorderSide(
              color: active
                  ? cs.primary
                  : cs.outlineVariant.withValues(alpha: 0.45),
              width: 0.8,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            onSelected: (_) => setState(() => _section = s),
          );
        },
      ),
    );
  }

  Widget _buildSectionBody(ColorScheme cs) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 36),
      children: switch (_section) {
        EnoSettingsSection.general => _buildGeneralSection(cs),
        EnoSettingsSection.island => _buildIslandSection(cs),
        EnoSettingsSection.appearance => _buildAppearanceSection(cs),
        EnoSettingsSection.mascot => _buildMascotSection(cs),
        EnoSettingsSection.connected => _buildConnectedSection(cs),
      },
    );
  }

  // ------------------------------------------------------------------ GENERAL

  List<Widget> _buildGeneralSection(ColorScheme cs) {
    return [
      _sectionHeader(
        'AI Engine',
        'Choose where ENO thinks — Cloud API, your paired Mac, or 100% offline on this phone.',
      ),
      _settingsCard(
        cs,
        children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: SegmentedButton<InferenceMode>(
              showSelectedIcon: false,
              segments: [
                const ButtonSegment(
                  value: InferenceMode.cloud,
                  label: Text('Cloud'),
                  icon: Icon(Icons.cloud_outlined, size: 16),
                ),
                const ButtonSegment(
                  value: InferenceMode.local,
                  label: Text('Mac Local'),
                  icon: Icon(Icons.desktop_mac_outlined, size: 16),
                ),
                if (_isAndroid)
                  const ButtonSegment(
                    value: InferenceMode.inPhone,
                    label: Text('InPhone'),
                    icon: Icon(Icons.memory_rounded, size: 16),
                  ),
              ],
              selected: {_activeMode},
              onSelectionChanged: (sel) {
                final next = sel.first;
                setState(() => _activeMode = next);
                widget.onSelectEngine(next);
              },
            ),
          ),
          _hairline(cs),
          ListTile(
            leading: const Icon(Icons.key_outlined, size: 20),
            title: const Text('Cloud Provider & API Key'),
            subtitle: const Text('Gemini, Groq, Claude, OpenRouter, ModelUXAI'),
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: widget.onOpenCloudSettings,
          ),
          _hairline(cs),
          ListTile(
            leading: const Icon(Icons.qr_code_scanner_rounded, size: 20),
            title: const Text('Mac Local Server & Pairing'),
            subtitle: const Text('Scan QR from Eno Server or connect via Tailscale'),
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: widget.onOpenLocalSettings,
          ),
          if (_isAndroid) ...[
            _hairline(cs),
            ListTile(
              leading: const Icon(Icons.download_for_offline_outlined, size: 20),
              title: const Text('InPhone Offline Models (LiteRT-LM)'),
              subtitle: const Text('Manage on-device models (LFM2.5, Gemma 3)'),
              trailing: const Icon(Icons.chevron_right_rounded, size: 20),
              onTap: widget.onOpenInPhoneSettings,
            ),
          ],
        ],
      ),
      const SizedBox(height: 22),
      _sectionHeader(
        'Voice & Persona',
        'Pick ENO\'s voice and conversation style.',
      ),
      _settingsCard(
        cs,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Voice Persona',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'Lewis', label: Text('Lewis')),
                    ButtonSegment(value: 'Lucy', label: Text('Lucy')),
                  ],
                  selected: {_persona == 'Lucy' ? 'Lucy' : 'Lewis'},
                  onSelectionChanged: (s) async {
                    final next = s.first;
                    setState(() => _persona = next);
                    await widget.onUpdateVoicePrefs(persona: next);
                  },
                ),
              ],
            ),
          ),
          _hairline(cs),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Response Style',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'Normal', label: Text('Normal')),
                    ButtonSegment(value: 'Academic', label: Text('Academic')),
                  ],
                  selected: {_mode == 'Academic' ? 'Academic' : 'Normal'},
                  onSelectionChanged: (s) async {
                    final next = s.first;
                    setState(() => _mode = next);
                    await widget.onUpdateVoicePrefs(mode: next);
                  },
                ),
              ],
            ),
          ),
          _hairline(cs),
          SwitchListTile(
            title: const Text('Speak chat replies aloud'),
            subtitle: const Text('Read assistant responses automatically in chat'),
            value: _speakReplies,
            onChanged: (v) async {
              setState(() => _speakReplies = v);
              await widget.onUpdateVoicePrefs(speakChatReplies: v);
            },
          ),
        ],
      ),
    ];
  }

  // ----------------------------------------------------------- DYNAMIC ISLAND

  List<Widget> _buildIslandSection(ColorScheme cs) {
    final useNative = _liveAlertSupported && _islandMode == 'native_live';
    return [
      if (_liveAlertSupported) ...[
        _sectionHeader(
          'Dynamic Island Style',
          'Pick one consistent style for Power-button activation and background presence. Dismissing a capsule never switches your chosen mode.',
        ),
        _settingsCard(
          cs,
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: 'native_live',
                    label: Text('Native Live Alert'),
                    icon: Icon(Icons.bolt_rounded, size: 16),
                  ),
                  ButtonSegment(
                    value: 'custom_overlay',
                    label: Text('Custom Overlay'),
                    icon: Icon(Icons.layers_outlined, size: 16),
                  ),
                ],
                selected: {_islandMode},
                onSelectionChanged: (sel) async {
                  final next = sel.first;
                  setState(() => _islandMode = next);
                  await _toolsChannel
                      .invokeMapMethod<String, dynamic>('setIslandMode', {
                        'mode': next,
                      })
                      .catchError((_) => null);
                  if (next == 'native_live') {
                    if (_mascot.overlayActive) {
                      await _mascot.setAndroidFloatingOverlayEnabled(false);
                    }
                    final res = await _toolsChannel
                        .invokeMapMethod<String, dynamic>('startLiveAlert')
                        .catchError((_) => null);
                    if (mounted) {
                      setState(() {
                        _liveAlertActive = res?['active'] == true;
                        _liveAlertPromotedAllowed =
                            res?['canPostPromoted'] == true;
                        _liveAlertNote =
                            'Native Live Alert active — Power button & background updates stay strictly in Native mode.';
                      });
                    }
                  } else {
                    if (mounted) {
                      setState(() {
                        _liveAlertActive = false;
                        _liveAlertNote = '';
                      });
                    }
                  }
                },
              ),
            ),
            if (useNative) ...[
              _hairline(cs),
              SwitchListTile(
                title: const Text('Keep Capsule Pinned Now'),
                subtitle: Text(
                  _liveAlertActive
                      ? 'Visible around punch-hole camera (Dismiss hides it without changing mode)'
                      : 'Hidden until you press Power button or toggle ON here',
                ),
                value: _liveAlertActive,
                onChanged: (v) async {
                  if (v) {
                    final res = await _toolsChannel
                        .invokeMapMethod<String, dynamic>('startLiveAlert')
                        .catchError((_) => null);
                    if (!mounted) return;
                    setState(() {
                      _liveAlertActive = res?['active'] == true;
                      _liveAlertPromotedAllowed =
                          res?['canPostPromoted'] == true;
                      _liveAlertNote = _liveAlertPromotedAllowed
                          ? 'Live Alert capsule pinned around your punch-hole camera.'
                          : 'Posted! Tap "Allow Live Updates" below so ColorOS promotes ENO into the top capsule.';
                    });
                  } else {
                    await _toolsChannel
                        .invokeMapMethod<String, dynamic>('stopLiveAlert')
                        .catchError((_) => null);
                    if (!mounted) return;
                    setState(() {
                      _liveAlertActive = false;
                      _liveAlertNote =
                          'Capsule hidden. Native Live Alert mode stays saved for Power button.';
                    });
                  }
                },
              ),
              if (!_liveAlertPromotedAllowed) ...[
                _hairline(cs),
                ListTile(
                  leading: const Icon(
                    Icons.notifications_active_outlined,
                    size: 20,
                  ),
                  title: const Text('Allow Live Updates / Live Alerts'),
                  subtitle: const Text(
                    'Opens Android 16 / ColorOS Live Updates permission for ENO AI',
                  ),
                  trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                  onTap: () async {
                    await _toolsChannel
                        .invokeMethod<void>('openLiveAlertSettings')
                        .catchError((_) {});
                  },
                ),
              ],
              if (_liveAlertNote.isNotEmpty) ...[
                _hairline(cs),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Text(
                    _liveAlertNote,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ],
        ),
        const SizedBox(height: 22),
      ],
      if (!useNative) ...[
      _sectionHeader(
        'Custom Floating Overlay Placement',
        'Position ENO\'s animated pixel bear pill anywhere on screen — or drag it directly.',
      ),
      _settingsCard(
        cs,
        children: [
          // Live mini phone screen position preview!
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: _buildIslandPreview(cs),
          ),
          _hairline(cs),
          if (_loadingIsland)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: CircularProgressIndicator()),
            )
          else ...[
            SwitchListTile(
              title: const Text('Custom Position'),
              subtitle: Text(
                _islandUseCustom
                    ? 'Manual X: ${_islandOffsetX.round()} dp · Top Y: ${_islandOffsetY.round()} dp'
                    : 'Auto-positioned for your phone display',
              ),
              value: _islandUseCustom,
              onChanged: (v) => _applyIslandPosition(
                useCustom: v,
                x: _islandOffsetX,
                y: _islandOffsetY,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Vertical Top Offset (Y)',
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '${_islandOffsetY.round()} dp',
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: cs.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: _islandOffsetY,
                    min: 0,
                    max: 160,
                    divisions: 80,
                    label: '${_islandOffsetY.round()} dp',
                    onChanged: (v) => _applyIslandPosition(
                      useCustom: true,
                      x: _islandOffsetX,
                      y: v,
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Horizontal Offset (X)',
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        _islandOffsetX.round() == 0
                            ? 'Centered'
                            : '${_islandOffsetX.round() > 0 ? '+' : ''}${_islandOffsetX.round()} dp',
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: cs.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: _islandOffsetX,
                    min: -140,
                    max: 140,
                    divisions: 56,
                    label: '${_islandOffsetX.round()} dp',
                    onChanged: (v) => _applyIslandPosition(
                      useCustom: true,
                      x: v,
                      y: _islandOffsetY,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ActionChip(
                    label: const Text('On Punch-Hole (6 dp)'),
                    onPressed: () =>
                        _applyIslandPosition(useCustom: true, x: 0, y: 6),
                  ),
                  ActionChip(
                    label: const Text('Below Status Bar (46 dp)'),
                    onPressed: () =>
                        _applyIslandPosition(useCustom: true, x: 0, y: 46),
                  ),
                  ActionChip(
                    label: const Text('Lower Top (84 dp)'),
                    onPressed: () =>
                        _applyIslandPosition(useCustom: true, x: 0, y: 84),
                  ),
                  ActionChip(
                    label: const Text('Reset Auto'),
                    onPressed: () =>
                        _applyIslandPosition(useCustom: false, x: 0, y: 10),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
      const SizedBox(height: 18),
      _sectionHeader(
        'Overlay Service',
        'You can also drag the Dynamic Island pill directly on screen anytime — ENO remembers where you drop it.',
      ),
      AnimatedBuilder(
        animation: _mascot,
        builder: (_, _) => _settingsCard(
          cs,
          children: [
            SwitchListTile(
              title: const Text('Show Floating Dynamic Island'),
              subtitle: Text(
                _hasOverlayPerm
                    ? 'Non-blocking top pill while using other apps'
                    : 'Grant "Display over other apps" permission first',
              ),
              value: _mascot.overlayActive,
              onChanged: (v) async {
                if (v && !_hasOverlayPerm) {
                  await _mascot.requestAndroidOverlayPermission();
                  final granted = await _mascot.hasAndroidOverlayPermission();
                  if (mounted) setState(() => _hasOverlayPerm = granted);
                  if (!granted) return;
                }
                if (v && _liveAlertActive) {
                  // Mutually exclusive: disable Native Live Alert when enabling custom overlay
                  await _toolsChannel
                      .invokeMapMethod<String, dynamic>('stopLiveAlert')
                      .catchError((_) => null);
                  if (mounted) setState(() => _liveAlertActive = false);
                }
                await _mascot.setAndroidFloatingOverlayEnabled(v);
              },
            ),
            if (!_hasOverlayPerm) ...[
              _hairline(cs),
              ListTile(
                leading: const Icon(Icons.layers_outlined, size: 20),
                title: const Text('Grant Overlay Permission'),
                subtitle: const Text('Allow ENO to appear above other apps'),
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () async {
                  await _mascot.requestAndroidOverlayPermission();
                  await Future<void>.delayed(const Duration(milliseconds: 600));
                  final granted = await _mascot.hasAndroidOverlayPermission();
                  if (mounted) setState(() => _hasOverlayPerm = granted);
                },
              ),
            ],
          ],
        ),
      ),
      ],
    ];
  }

  Widget _buildIslandPreview(ColorScheme cs) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Scale 0..160dp into 0..76px preview vertical range, -140..140 into -64..64px
    final previewY = _islandUseCustom
        ? (_islandOffsetY / 160.0) * 72.0 + 4.0
        : 22.0;
    final previewX = _islandUseCustom ? (_islandOffsetX / 140.0) * 62.0 : 0.0;

    return Container(
      height: 112,
      width: double.infinity,
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF141918)
            : const Color(0xFFEDE8DC),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: 0.6),
          width: 1.2,
        ),
      ),
      child: Stack(
        alignment: Alignment.topCenter,
        children: [
          // Simulated punch-hole camera dot
          Positioned(
            top: 8,
            child: Container(
              width: 11,
              height: 11,
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.72),
                shape: BoxShape.circle,
              ),
            ),
          ),
          // Simulated Dynamic Island pill moving live!
          Positioned(
            top: previewY,
            child: Transform.translate(
              offset: Offset(previewX, 0),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF0E0E0E),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.18),
                  ),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.pets_rounded, size: 12, color: Color(0xFFE5B84E)),
                    SizedBox(width: 8),
                    Text(
                      'eno.',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 6,
            child: Text(
              'Live screen preview',
              style: TextStyle(
                fontSize: 10.5,
                color: cs.onSurfaceVariant.withValues(alpha: 0.7),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // --------------------------------------------------------------- APPEARANCE

  List<Widget> _buildAppearanceSection(ColorScheme cs) {
    final ctrl = EnoThemeController.instance;
    return [
      _sectionHeader(
        'Theme & Surface',
        'Pick the color palette that feels calmest for your eyes.',
      ),
      ValueListenableBuilder<EnoThemePreset>(
        valueListenable: ctrl.preset,
        builder: (_, current, _) => _settingsCard(
          cs,
          children: [
            for (int i = 0; i < EnoThemePreset.values.length; i++) ...[
              if (i > 0) _hairline(cs),
              _themeTile(cs, EnoThemePreset.values[i], current == EnoThemePreset.values[i], ctrl),
            ],
          ],
        ),
      ),
    ];
  }

  Widget _themeTile(
    ColorScheme cs,
    EnoThemePreset preset,
    bool selected,
    EnoThemeController ctrl,
  ) {
    final swatch = switch (preset) {
      EnoThemePreset.system => cs.primary,
      EnoThemePreset.warmIvory => const Color(0xFFFAF6ED),
      EnoThemePreset.forestDark => const Color(0xFF1A2A24),
      EnoThemePreset.oledMidnight => const Color(0xFF000000),
      EnoThemePreset.warmEspresso => const Color(0xFF231A15),
    };
    return ListTile(
      leading: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: swatch,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? cs.primary : cs.outlineVariant,
            width: selected ? 2.2 : 1.0,
          ),
        ),
        child: Icon(
          preset.icon,
          size: 14,
          color: preset == EnoThemePreset.warmIvory
              ? const Color(0xFF24483C)
              : Colors.white,
        ),
      ),
      title: Text(
        preset.label,
        style: TextStyle(
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      subtitle: Text(preset.subtitle),
      trailing: selected
          ? Icon(Icons.check_circle_rounded, color: cs.primary, size: 20)
          : null,
      onTap: () => unawaited(ctrl.setPreset(preset)),
    );
  }

  // ------------------------------------------------------------ LIVING MASCOT

  List<Widget> _buildMascotSection(ColorScheme cs) {
    return [
      _sectionHeader(
        'Living Bear & Motion',
        'Control how ENO reacts to tilt, gyroscope tosses, touch, and spontaneous speech.',
      ),
      AnimatedBuilder(
        animation: _mascot,
        builder: (_, _) {
          final s = _mascot.settings;
          return _settingsCard(
            cs,
            children: [
              SwitchListTile(
                title: const Text('Enable Living Bear'),
                subtitle: const Text('Animations, blinking, lip-sync & physics'),
                value: s.enabled,
                onChanged: (v) => _mascot.updateSettings(s.copyWith(enabled: v)),
              ),
              _hairline(cs),
              SwitchListTile(
                title: const Text('Gyroscope & Tilt Physics'),
                subtitle: const Text('Tilt phone to lean/slide; flick up to toss ENO'),
                value: s.motionReactionsEnabled && s.tiltPhysicsEnabled,
                onChanged: (v) => _mascot.updateSettings(
                  s.copyWith(
                    motionReactionsEnabled: v,
                    tiltPhysicsEnabled: v,
                  ),
                ),
              ),
              _hairline(cs),
              SwitchListTile(
                title: const Text('Shake & Toss Reactions'),
                subtitle: const Text('React playfully to phone shakes and upward flicks'),
                value: s.shakeReactionsEnabled,
                onChanged: (v) => _mascot.updateSettings(
                  s.copyWith(shakeReactionsEnabled: v),
                ),
              ),
              _hairline(cs),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Motion Sensitivity',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          '${(s.motionSensitivity * 100).round()}%',
                          style: TextStyle(
                            color: cs.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      value: s.motionSensitivity,
                      min: 0.1,
                      max: 1.0,
                      divisions: 9,
                      onChanged: (v) => _mascot.updateSettings(
                        s.copyWith(motionSensitivity: v),
                      ),
                    ),
                  ],
                ),
              ),
              _hairline(cs),
              SwitchListTile(
                title: const Text('Spontaneous Voice in Bear Home'),
                subtitle: const Text('Let ENO speak heartfelt thoughts aloud in its room'),
                value: _mascot.petLife.spaceVoiceEnabled,
                onChanged: (_) => _mascot.toggleSpaceVoice(),
              ),
              _hairline(cs),
              SwitchListTile(
                title: const Text('Haptic Feedback'),
                subtitle: const Text('Gentle vibration on pats, grabs, and tosses'),
                value: s.hapticsEnabled,
                onChanged: (v) => _mascot.updateSettings(
                  s.copyWith(hapticsEnabled: v),
                ),
              ),
              _hairline(cs),
              SwitchListTile(
                title: const Text('Reduced Motion'),
                subtitle: const Text('Calm minimal motion for accessibility'),
                value: s.reducedMotion,
                onChanged: (v) => _mascot.updateSettings(
                  s.copyWith(reducedMotion: v),
                ),
              ),
              _hairline(cs),
              ListTile(
                leading: const Icon(Icons.speed_outlined, size: 20),
                title: const Text('Performance Profile'),
                trailing: DropdownButton<MascotPerformanceMode>(
                  value: s.performanceMode,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(
                      value: MascotPerformanceMode.fullInteractive,
                      child: Text('Full (30 fps)'),
                    ),
                    DropdownMenuItem(
                      value: MascotPerformanceMode.balanced,
                      child: Text('Balanced'),
                    ),
                    DropdownMenuItem(
                      value: MascotPerformanceMode.batterySaver,
                      child: Text('Battery Saver'),
                    ),
                    DropdownMenuItem(
                      value: MascotPerformanceMode.animationOnly,
                      child: Text('Animation Only'),
                    ),
                  ],
                  onChanged: (m) {
                    if (m != null) {
                      _mascot.updateSettings(s.copyWith(performanceMode: m));
                    }
                  },
                ),
              ),
            ],
          );
        },
      ),
    ];
  }

  // ---------------------------------------------------------------- CONNECTED

  List<Widget> _buildConnectedSection(ColorScheme cs) {
    return [
      _sectionHeader(
        'Connected Spaces & Wearables',
        'Manage your health data sources, calendar, and ENO\'s interactive home.',
      ),
      _settingsCard(
        cs,
        children: [
          if (widget.onOpenWellbeing != null)
            ListTile(
              leading: const Icon(Icons.spa_outlined, size: 20),
              title: const Text('Wellbeing, BLE Band & Health Connect'),
              subtitle: const Text('Mi Smart Band 6 BLE, Xiaomi Cloud & Health Connect'),
              trailing: const Icon(Icons.chevron_right_rounded, size: 20),
              onTap: widget.onOpenWellbeing,
            ),
          if (widget.onOpenPlanner != null) ...[
            _hairline(cs),
            ListTile(
              leading: const Icon(Icons.event_outlined, size: 20),
              title: const Text('Google Calendar & Planner'),
              subtitle: const Text('Your Day schedule and verified event sync'),
              trailing: const Icon(Icons.chevron_right_rounded, size: 20),
              onTap: widget.onOpenPlanner,
            ),
          ],
          if (widget.onOpenBearHome != null) ...[
            _hairline(cs),
            ListTile(
              leading: const Icon(Icons.pets_outlined, size: 20),
              title: const Text("Open ENO's Home"),
              subtitle: const Text('Feed, pat, play ball, lift & toss ENO'),
              trailing: const Icon(Icons.chevron_right_rounded, size: 20),
              onTap: widget.onOpenBearHome,
            ),
          ],
        ],
      ),
    ];
  }

  // ------------------------------------------------------------------ HELPERS

  Widget _sectionHeader(String title, String subtitle) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _settingsCard(ColorScheme cs, {required List<Widget> children}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: isDark ? cs.surfaceContainerLow : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: cs.outlineVariant.withValues(alpha: 0.5),
          width: 0.8,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }

  Widget _hairline(ColorScheme cs) => Divider(
    height: 1,
    indent: 16,
    endIndent: 16,
    color: cs.outlineVariant.withValues(alpha: 0.35),
  );
}
