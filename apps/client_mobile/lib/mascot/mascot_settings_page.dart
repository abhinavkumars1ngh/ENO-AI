import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../bear.dart';
import 'mascot_engine.dart';
import 'mascot_types.dart';

/// User controls for the Living Companion + kDebugMode-only Mascot Debug Panel.
class MascotSettingsPage extends StatefulWidget {
  const MascotSettingsPage({super.key, this.engine});

  final MascotEngine? engine;

  @override
  State<MascotSettingsPage> createState() => _MascotSettingsPageState();
}

class _MascotSettingsPageState extends State<MascotSettingsPage> {
  MascotEngine get _eng => widget.engine ?? MascotEngine.instance;
  bool _androidOverlayPerm = false;

  @override
  void initState() {
    super.initState();
    _checkOverlayPerm();
  }

  Future<void> _checkOverlayPerm() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final ok = await _eng.hasAndroidOverlayPermission();
    if (mounted) setState(() => _androidOverlayPerm = ok);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Living Companion')),
      body: AnimatedBuilder(
        animation: _eng,
        builder: (context, _) {
          final s = _eng.settings;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              // Live interactive preview card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      LivingEnoBear(size: 72, engine: _eng),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.enabled
                                  ? 'ENO is ${ _eng.state.name }'
                                  : 'Mascot hidden',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _eng.bubbleText ??
                                  'Tap, tilt, or shake gently to preview reactions.',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),

              SwitchListTile(
                title: const Text('Enable interactive bear'),
                subtitle: const Text('Show ENO across voice, planner, and ENO\'s Space'),
                value: s.enabled,
                onChanged: (v) => _eng.updateSettings(s.copyWith(enabled: v)),
              ),
              SwitchListTile(
                title: const Text('In-app floating companion'),
                subtitle: Text(
                  defaultTargetPlatform == TargetPlatform.iOS
                      ? 'Draggable companion inside ENO AI (iOS does not allow third-party overlays above other apps)'
                      : 'Draggable quick-access bear inside ENO AI',
                ),
                value: s.floatingCompanionEnabled,
                onChanged: s.enabled
                    ? (v) => _eng.updateSettings(
                        s.copyWith(floatingCompanionEnabled: v),
                      )
                    : null,
              ),

              if (defaultTargetPlatform == TargetPlatform.android)
                ListTile(
                  leading: const Icon(Icons.layers_outlined),
                  title: const Text('Android floating bear over other apps'),
                  subtitle: Text(
                    _androidOverlayPerm
                        ? (_eng.overlayActive
                              ? 'Active on screen — tap to turn off'
                              : 'Permission granted — tap to show floating bear')
                        : 'Requires Display over other apps permission',
                  ),
                  trailing: Switch(
                    value: _eng.overlayActive,
                    onChanged: (v) async {
                      if (v && !_androidOverlayPerm) {
                        await _eng.requestAndroidOverlayPermission();
                        await _checkOverlayPerm();
                        return;
                      }
                      await _eng.setAndroidFloatingOverlayEnabled(v);
                    },
                  ),
                ),

              const Divider(),
              SwitchListTile(
                title: const Text('Motion reactions'),
                subtitle: const Text('Process accelerometer & gyroscope locally on-device'),
                value: s.motionReactionsEnabled,
                onChanged: s.enabled
                    ? (v) => _eng.updateSettings(
                        s.copyWith(motionReactionsEnabled: v),
                      )
                    : null,
              ),
              ListTile(
                title: const Text('Motion sensitivity'),
                subtitle: Slider(
                  value: s.motionSensitivity,
                  min: 0.1,
                  max: 1.0,
                  divisions: 9,
                  label: '${(s.motionSensitivity * 100).round()}%',
                  onChanged: s.enabled && s.motionReactionsEnabled
                      ? (v) => _eng.updateSettings(
                          s.copyWith(motionSensitivity: v),
                        )
                      : null,
                ),
              ),
              SwitchListTile(
                title: const Text('Tilt physics'),
                value: s.tiltPhysicsEnabled,
                onChanged: s.enabled && s.motionReactionsEnabled
                    ? (v) => _eng.updateSettings(
                        s.copyWith(tiltPhysicsEnabled: v),
                      )
                    : null,
              ),
              SwitchListTile(
                title: const Text('Shake reactions'),
                value: s.shakeReactionsEnabled,
                onChanged: s.enabled && s.motionReactionsEnabled
                    ? (v) => _eng.updateSettings(
                        s.copyWith(shakeReactionsEnabled: v),
                      )
                    : null,
              ),
              SwitchListTile(
                title: const Text('Spoken physical reactions'),
                subtitle: const Text('Off by default (animation-only for motion)'),
                value: s.spokenReactionsEnabled,
                onChanged: s.enabled
                    ? (v) => _eng.updateSettings(
                        s.copyWith(spokenReactionsEnabled: v),
                      )
                    : null,
              ),
              SwitchListTile(
                title: const Text('Haptic feedback'),
                value: s.hapticsEnabled,
                onChanged: s.enabled
                    ? (v) => _eng.updateSettings(s.copyWith(hapticsEnabled: v))
                    : null,
              ),
              ListTile(
                title: const Text('Idle animation intensity'),
                subtitle: Slider(
                  value: s.idleAnimationIntensity,
                  min: 0.0,
                  max: 1.0,
                  divisions: 10,
                  onChanged: s.enabled
                      ? (v) => _eng.updateSettings(
                          s.copyWith(idleAnimationIntensity: v),
                        )
                      : null,
                ),
              ),
              ListTile(
                title: const Text('Reaction voice volume'),
                subtitle: Slider(
                  value: s.voiceVolume,
                  min: 0.0,
                  max: 1.0,
                  divisions: 10,
                  onChanged: s.enabled
                      ? (v) => _eng.updateSettings(s.copyWith(voiceVolume: v))
                      : null,
                ),
              ),
              SwitchListTile(
                title: const Text('Quiet hours (22:00 – 07:00)'),
                subtitle: const Text('Silence spontaneous spoken reactions at night'),
                value: s.quietHoursEnabled,
                onChanged: s.enabled
                    ? (v) => _eng.updateSettings(
                        s.copyWith(quietHoursEnabled: v),
                      )
                    : null,
              ),
              SwitchListTile(
                title: const Text('Reduced motion'),
                subtitle: const Text('Disable tilt physics and minimize animation movement'),
                value: s.reducedMotion,
                onChanged: (v) =>
                    _eng.updateSettings(s.copyWith(reducedMotion: v)),
              ),

              const Divider(),
              ListTile(
                title: const Text('Performance mode'),
                subtitle: DropdownButton<MascotPerformanceMode>(
                  isExpanded: true,
                  value: s.performanceMode,
                  items: const [
                    DropdownMenuItem(
                      value: MascotPerformanceMode.fullInteractive,
                      child: Text('Full interactive (~40 Hz sensors, 30 fps)'),
                    ),
                    DropdownMenuItem(
                      value: MascotPerformanceMode.balanced,
                      child: Text('Balanced (~25 Hz sensors, 20 fps)'),
                    ),
                    DropdownMenuItem(
                      value: MascotPerformanceMode.batterySaver,
                      child: Text('Battery saver (~12 Hz sensors, 10 fps)'),
                    ),
                    DropdownMenuItem(
                      value: MascotPerformanceMode.animationOnly,
                      child: Text('Animation only (sensors off)'),
                    ),
                    DropdownMenuItem(
                      value: MascotPerformanceMode.disabled,
                      child: Text('Disabled'),
                    ),
                  ],
                  onChanged: (m) {
                    if (m != null) {
                      _eng.updateSettings(s.copyWith(performanceMode: m));
                    }
                  },
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _eng.resetPosition(),
                    icon: const Icon(Icons.restart_alt),
                    label: const Text('Reset position'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      _eng.reactions.clearHistory();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Cleared mascot interaction history.'),
                        ),
                      );
                    },
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Clear history'),
                  ),
                ],
              ),

              // Developer-only Mascot Debug Panel (never shown in release builds)
              if (kDebugMode) ...[
                const Divider(height: 32),
                Text(
                  'Mascot Debug Panel (Debug Build Only)',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('State: ${_eng.state.name} · Pose: ${_eng.pose.name}'),
                        Text(
                          'Motion: ${_eng.lastMotion.classification.name} · '
                          'g=(${_eng.lastMotion.gravityX.toStringAsFixed(1)}, '
                          '${_eng.lastMotion.gravityY.toStringAsFixed(1)}, '
                          '${_eng.lastMotion.gravityZ.toStringAsFixed(1)}) · '
                          'rot=${_eng.lastMotion.orientationDegrees}°',
                        ),
                        Text(
                          'Pos=(${_eng.physics.x.toStringAsFixed(2)}, ${_eng.physics.y.toStringAsFixed(2)}) · '
                          'Vel=(${_eng.physics.vx.toStringAsFixed(2)}, ${_eng.physics.vy.toStringAsFixed(2)})',
                        ),
                        Text(
                          'Sensors: ${_eng.sensorStreamActive ? "${_eng.sensorHz} Hz" : "off"} · '
                          'FPS: ${_eng.activeFps} · '
                          'TTS: ${_eng.assistantSpeaking ? "speaking" : "idle"} · '
                          'Overlay: ${_eng.overlayActive ? "on" : "off"}',
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            ActionChip(label: const Text('Tap'), onPressed: () => _eng.handleTap()),
                            ActionChip(label: const Text('Shake'), onPressed: () => _eng.simulateShake()),
                            ActionChip(label: const Text('Tilt L'), onPressed: () => _eng.simulateTilt(-0.65)),
                            ActionChip(label: const Text('Tilt R'), onPressed: () => _eng.simulateTilt(0.65)),
                            ActionChip(label: const Text('Sleep'), onPressed: () => _eng.simulateSleep()),
                            ActionChip(label: const Text('Wake'), onPressed: () => _eng.simulateWake()),
                            ActionChip(label: const Text('Think'), onPressed: () => _eng.notifyThinking(true)),
                            ActionChip(label: const Text('Speak'), onPressed: () => _eng.notifySpeechStarted()),
                            ActionChip(label: const Text('Tool OK'), onPressed: () => _eng.notifyToolCompleted('calendar')),
                            ActionChip(label: const Text('Tool Fail'), onPressed: () => _eng.notifyToolFailed('calendar')),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
