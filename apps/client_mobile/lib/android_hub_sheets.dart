import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'eno_theme.dart';
import 'wellbeing_detail_sheets.dart';

const _androidToolsChannel = MethodChannel('local.eno/android_tools');

/// Opens the Android Google Calendar Planner sheet directly from the AppBar.
Future<void> showAndroidCalendarSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => const AndroidCalendarSheet(),
  );
}

/// Opens the Android Google Health Connect Fitness sheet directly from the AppBar.
Future<void> showAndroidHealthSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => const AndroidHealthSheet(),
  );
}

class AndroidCalendarSheet extends StatefulWidget {
  const AndroidCalendarSheet({super.key, this.loaderOverride, this.adderOverride});

  final Future<Map<String, dynamic>> Function()? loaderOverride;
  final Future<String> Function(String title, int startMillis)? adderOverride;

  @override
  State<AndroidCalendarSheet> createState() => _AndroidCalendarSheetState();
}

class _AndroidCalendarSheetState extends State<AndroidCalendarSheet> {
  bool _loading = true;
  bool _granted = false;
  String _message = '';
  List<Map<String, dynamic>> _events = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final raw = widget.loaderOverride != null
          ? await widget.loaderOverride!()
          : await _androidToolsChannel.invokeMapMethod<String, dynamic>(
              'getCalendarEvents',
            );
      if (!mounted) return;
      final eventsRaw = (raw?['events'] as List?) ?? const [];
      setState(() {
        _granted = raw?['granted'] == true;
        _message = (raw?['message'] as String?) ?? '';
        _events = eventsRaw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = 'Unable to read Android Calendar right now.';
      });
    }
  }

  Future<void> _addEventDialog() async {
    final titleCtrl = TextEditingController();
    int hoursFromNow = 1;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('New Calendar Event'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Event title',
                  hintText: 'e.g. Call with team',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: hoursFromNow,
                decoration: const InputDecoration(labelText: 'When'),
                items: const [
                  DropdownMenuItem(value: 1, child: Text('In 1 hour')),
                  DropdownMenuItem(value: 2, child: Text('In 2 hours')),
                  DropdownMenuItem(value: 4, child: Text('In 4 hours')),
                  DropdownMenuItem(value: 24, child: Text('Tomorrow (same time)')),
                ],
                onChanged: (v) {
                  if (v != null) setDialogState(() => hoursFromNow = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );
    final title = titleCtrl.text.trim();
    titleCtrl.dispose();
    if (confirmed != true || title.isEmpty || !mounted) return;

    final startMillis = DateTime.now()
        .add(Duration(hours: hoursFromNow))
        .millisecondsSinceEpoch;
    String outcome;
    try {
      outcome = widget.adderOverride != null
          ? await widget.adderOverride!(title, startMillis)
          : (await _androidToolsChannel.invokeMethod<String>(
                  'addCalendarEvent',
                  {'title': title, 'startMillis': startMillis},
                )) ??
                'Added event.';
    } catch (_) {
      outcome = 'Could not add calendar event.';
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(outcome)));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.event_outlined, color: cs.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Google Calendar',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh calendar',
                  onPressed: _loading ? null : _load,
                  icon: const Icon(Icons.refresh),
                ),
                FilledButton.tonalIcon(
                  onPressed: _addEventDialog,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (!_granted)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _message.isNotEmpty
                        ? _message
                        : 'Allow Calendar access so ENO can view and add Google Calendar events.',
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: () async {
                          try {
                            await _androidToolsChannel.invokeMethod<bool>(
                              'requestCalendarPermissions',
                            );
                          } catch (_) {}
                          if (!mounted) return;
                          setState(() {
                            _message =
                                'Grant Calendar access in the Android prompt, then tap Refresh.';
                          });
                        },
                        icon: const Icon(Icons.lock_open_outlined),
                        label: const Text('Allow Calendar Access'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          try {
                            await _androidToolsChannel.invokeMethod<bool>(
                              'openAppSettings',
                            );
                          } catch (_) {}
                        },
                        icon: const Icon(Icons.settings_outlined),
                        label: const Text('Open App Settings'),
                      ),
                    ],
                  ),
                ],
              )
            else if (_events.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Text(
                  _message.isNotEmpty
                      ? _message
                      : 'No upcoming calendar events in the next 14 days.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _events.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final e = _events[i];
                    final title = (e['title'] as String?) ?? '(Untitled)';
                    final when = (e['when'] as String?) ?? '';
                    final loc = (e['location'] as String?) ?? '';
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: CircleAvatar(
                        backgroundColor: cs.primaryContainer,
                        child: Icon(
                          Icons.calendar_today_outlined,
                          size: 18,
                          color: cs.onPrimaryContainer,
                        ),
                      ),
                      title: Text(
                        title,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        loc.isEmpty ? when : '$when · $loc',
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class AndroidHealthSheet extends StatefulWidget {
  const AndroidHealthSheet({
    super.key,
    this.loaderOverride,
    this.requestPermissionsOverride,
  });

  final Future<Map<String, dynamic>> Function()? loaderOverride;
  final Future<bool> Function()? requestPermissionsOverride;

  @override
  State<AndroidHealthSheet> createState() => _AndroidHealthSheetState();
}

class _AndroidHealthSheetState extends State<AndroidHealthSheet> {
  bool _loading = true;
  bool _sdkAvailable = true;
  bool _granted = false;
  Map<String, dynamic> _data = const {};
  String _message = '';
  List<Map<String, dynamic>> _workouts = const [];
  int _tabIndex = 0; // 0 = Today, 1 = History, 2 = Connections

  // Multi-day history state
  int _historyDays = 7;
  bool _historyLoading = false;
  bool _historyLoadedOnce = false;
  Map<String, dynamic> _historyData = const {};
  String _historyMessage = '';

  // Direct BLE state
  bool _bleScanning = false;
  bool _bleBusy = false;
  String _bleMessage = '';
  List<Map<String, dynamic>> _bleDevices = const [];
  final TextEditingController _bleAuthKeyCtrl = TextEditingController();
  bool _showBleKeyField = false;
  Timer? _bleLiveTimer;

  // Xiaomi Cloud state
  bool _xiaomiBusy = false;
  String _xiaomiRegion = 'in';
  String _xiaomiMessage = '';
  String _xiaomiVerifyUrl = '';
  bool _xiaomiTokenMode = false;
  final TextEditingController _xiaomiUserCtrl = TextEditingController();
  final TextEditingController _xiaomiPassCtrl = TextEditingController();
  final TextEditingController _xiaomiUidCtrl = TextEditingController();
  final TextEditingController _xiaomiTokenCtrl = TextEditingController();
  final TextEditingController _xiaomiSecCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    if (widget.loaderOverride == null) {
      _bleLiveTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        if (!mounted || _bleData['connected'] != true) return;
        unawaited(_pollBleLive());
      });
    }
  }

  Future<void> _pollBleLive() async {
    try {
      final snap = await _androidToolsChannel.invokeMapMethod<String, dynamic>(
        'bleGetStatus',
      );
      if (!mounted || snap == null) return;
      final bpm = snap['heartRateBpm'] as int?;
      final hrAt = snap['heartRateAt'] as String?;
      final hrMin = snap['heartRateMin'] as int?;
      final hrMax = snap['heartRateMax'] as int?;
      final hrAvg = snap['heartRateAvg'] as int?;
      final bSteps = (snap['steps'] as int?) ?? 0;
      final bSleep = (snap['sleepMinutes'] as int?) ?? 0;
      final bSleepDetail = snap['sleepDetail'] as String?;
      final selected = (_data['selectedHealthSource'] as String?) ?? '';
      final allowBle = selected.isEmpty || selected == 'eno:ble';
      setState(() {
        final next = Map<String, dynamic>.from(_data);
        next['ble'] = snap;
        if (allowBle) {
          if (bpm != null) {
            next['heartRateBpm'] = bpm;
            next['heartRateAt'] = 'BLE Live · ${hrAt ?? 'now'}';
          }
          if (hrMin != null) next['heartRateMin'] = hrMin;
          if (hrMax != null) next['heartRateMax'] = hrMax;
          if (hrAvg != null) next['heartRateAvg'] = hrAvg;
          if (bSteps > ((next['steps'] as int?) ?? 0)) next['steps'] = bSteps;
          if (bSleep > ((next['sleepMinutes'] as int?) ?? 0)) {
            next['sleepMinutes'] = bSleep;
            if (bSleepDetail != null) next['sleepDetail'] = bSleepDetail;
          }
        }
        _data = next;
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _bleLiveTimer?.cancel();
    _bleAuthKeyCtrl.dispose();
    _xiaomiUserCtrl.dispose();
    _xiaomiPassCtrl.dispose();
    _xiaomiUidCtrl.dispose();
    _xiaomiTokenCtrl.dispose();
    _xiaomiSecCtrl.dispose();
    super.dispose();
  }

  Map<String, dynamic> get _bleData {
    final raw = _data['ble'];
    return raw is Map ? Map<String, dynamic>.from(raw) : const {};
  }

  Map<String, dynamic> get _xiaomiData {
    final raw = _data['xiaomi'];
    return raw is Map ? Map<String, dynamic>.from(raw) : const {};
  }

  Future<void> _load({bool triggerExternalSync = false}) async {
    setState(() => _loading = true);
    try {
      if (triggerExternalSync && widget.loaderOverride == null) {
        if (_bleData['connected'] == true) {
          unawaited(_androidToolsChannel.invokeMethod<bool>('bleRefresh').catchError((_) => false));
        }
        if (_xiaomiData['connected'] == true) {
          await _androidToolsChannel
              .invokeMapMethod<String, dynamic>('xiaomiSync')
              .catchError((_) => null);
        }
      }
      final raw = widget.loaderOverride != null
          ? await widget.loaderOverride!()
          : await _androidToolsChannel.invokeMapMethod<String, dynamic>(
              'getHealthSummary',
            );
      if (!mounted) return;
      final map = raw ?? const <String, dynamic>{};
      final wRaw = (map['workouts'] as List?) ?? const [];
      setState(() {
        _data = map;
        _sdkAvailable = map['sdkAvailable'] != false;
        _granted = map['granted'] == true;
        _message = (map['message'] as String?) ?? '';
        _workouts = wRaw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        final xReg = (_xiaomiData['region'] as String?) ?? '';
        if (xReg.isNotEmpty) _xiaomiRegion = xReg;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = 'Unable to read fitness sources right now.';
      });
    }
  }

  Future<void> _connectHealth() async {
    try {
      if (widget.requestPermissionsOverride != null) {
        await widget.requestPermissionsOverride!();
      } else {
        await _androidToolsChannel.invokeMethod<bool>(
          'requestHealthPermissions',
        );
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _message =
          'Grant the Health Connect categories you want to share with ENO AI, then tap Refresh.';
    });
  }

  Future<void> _selectSource(String packageName) async {
    try {
      await _androidToolsChannel.invokeMethod<bool>('setHealthSource', {
        'packageName': packageName,
      });
    } catch (_) {}
    await _load();
    if (_historyLoadedOnce) {
      await _loadHistory(_historyDays);
    }
  }

  Future<void> _loadHistory(int days) async {
    setState(() {
      _historyDays = days;
      _historyLoading = true;
      _historyMessage = '';
    });
    try {
      final raw = widget.loaderOverride != null
          ? const <String, dynamic>{
              'ok': true,
              'daysCount': 7,
              'days': <Map<String, dynamic>>[],
              'workouts': <Map<String, dynamic>>[],
              'totals': <String, dynamic>{},
            }
          : await _androidToolsChannel.invokeMapMethod<String, dynamic>(
              'getHealthHistory',
              {'days': days},
            );
      if (!mounted) return;
      setState(() {
        _historyData = raw ?? const {};
        _historyLoadedOnce = true;
        _historyLoading = false;
        _historyMessage = (raw?['message'] as String?) ?? '';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _historyLoading = false;
        _historyLoadedOnce = true;
        _historyMessage = 'Could not load fitness history right now.';
      });
    }
  }

  Future<void> _scanBle() async {
    setState(() {
      _bleScanning = true;
      _bleMessage = 'Scanning paired and nearby Bluetooth fitness devices...';
    });
    try {
      final hasPerm = (_bleData['hasPermission'] == true);
      if (!hasPerm) {
        final granted = await _androidToolsChannel.invokeMethod<bool>(
          'bleRequestPermissions',
        );
        if (granted != true) {
          if (!mounted) return;
          setState(() {
            _bleScanning = false;
            _bleMessage = 'Allow Nearby Devices (Bluetooth) permission to scan for your band.';
          });
          return;
        }
      }
      final res = await _androidToolsChannel.invokeMapMethod<String, dynamic>(
        'bleScanDevices',
        {'durationMs': 4500},
      );
      if (!mounted) return;
      final devs = ((res?['devices'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      setState(() {
        _bleScanning = false;
        _bleDevices = devs;
        _bleMessage = (res?['message'] as String?)?.isNotEmpty == true
            ? '${res!['message']}'
            : 'Found ${devs.length} Bluetooth device(s). Tap your band to connect.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _bleScanning = false;
        _bleMessage = 'Bluetooth scan failed. Check that Bluetooth is enabled.';
      });
    }
  }

  Future<void> _connectBleDevice(String address, String name) async {
    setState(() {
      _bleBusy = true;
      _bleMessage = 'Connecting to $name...';
    });
    try {
      final res = await _androidToolsChannel.invokeMapMethod<String, dynamic>(
        'bleConnect',
        {
          'address': address,
          'name': name,
          'authKey': _bleAuthKeyCtrl.text.trim(),
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 1600));
      if (!mounted) return;
      setState(() {
        _bleBusy = false;
        _bleMessage = (res?['message'] as String?) ?? 'Connection requested.';
      });
      await _load();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _bleBusy = false;
        _bleMessage = 'Could not connect to $name.';
      });
    }
  }

  Future<void> _disconnectBle({bool forget = false}) async {
    setState(() => _bleBusy = true);
    try {
      await _androidToolsChannel.invokeMethod<bool>('bleDisconnect', {
        'forget': forget,
      });
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _bleBusy = false;
      _bleMessage = forget ? 'Bluetooth band forgotten.' : 'Bluetooth band disconnected.';
    });
    await _load();
  }

  Future<void> _loginXiaomi() async {
    setState(() {
      _xiaomiBusy = true;
      _xiaomiMessage = 'Signing in to Xiaomi Cloud...';
      _xiaomiVerifyUrl = '';
    });
    try {
      final Map<String, dynamic>? res;
      if (_xiaomiTokenMode) {
        res = await _androidToolsChannel.invokeMapMethod<String, dynamic>(
          'xiaomiConnectToken',
          {
            'userId': _xiaomiUidCtrl.text.trim(),
            'serviceToken': _xiaomiTokenCtrl.text.trim(),
            'ssecurity': _xiaomiSecCtrl.text.trim(),
            'region': _xiaomiRegion,
          },
        );
      } else {
        res = await _androidToolsChannel.invokeMapMethod<String, dynamic>(
          'xiaomiLogin',
          {
            'username': _xiaomiUserCtrl.text.trim(),
            'password': _xiaomiPassCtrl.text,
            'region': _xiaomiRegion,
          },
        );
      }
      if (!mounted) return;
      setState(() {
        _xiaomiBusy = false;
        _xiaomiMessage = (res?['message'] as String?) ?? '';
        _xiaomiVerifyUrl = (res?['verificationUrl'] as String?) ?? '';
        if (res?['ok'] == true) {
          _xiaomiPassCtrl.clear();
        }
      });
      if (res?['ok'] == true) {
        await _load();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _xiaomiBusy = false;
        _xiaomiMessage = 'Could not reach Xiaomi Cloud right now.';
      });
    }
  }

  Future<void> _verifyXiaomiInApp() async {
    if (_xiaomiVerifyUrl.isEmpty) return;
    setState(() {
      _xiaomiBusy = true;
      _xiaomiMessage = 'Opening Xiaomi 2FA verification inside ENO...';
    });
    try {
      final res = await _androidToolsChannel.invokeMapMethod<String, dynamic>(
        'xiaomiVerifyInApp',
        {
          'url': _xiaomiVerifyUrl,
          'username': _xiaomiUserCtrl.text.trim(),
          'password': _xiaomiPassCtrl.text,
          'region': _xiaomiRegion,
        },
      );
      if (!mounted) return;
      setState(() {
        _xiaomiBusy = false;
        _xiaomiMessage = (res?['message'] as String?) ?? '';
        _xiaomiVerifyUrl = (res?['verificationUrl'] as String?) ?? '';
        if (res?['ok'] == true) {
          _xiaomiPassCtrl.clear();
          _xiaomiVerifyUrl = '';
        }
      });
      if (res?['ok'] == true) {
        await _load();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _xiaomiBusy = false;
        _xiaomiMessage = 'Could not complete Xiaomi 2FA verification.';
      });
    }
  }

  Future<void> _syncXiaomi() async {
    setState(() {
      _xiaomiBusy = true;
      _xiaomiMessage = 'Syncing today from Xiaomi Cloud...';
    });
    try {
      final res = await _androidToolsChannel.invokeMapMethod<String, dynamic>(
        'xiaomiSync',
      );
      if (!mounted) return;
      setState(() {
        _xiaomiBusy = false;
        _xiaomiMessage = (res?['message'] as String?) ?? 'Sync finished.';
      });
      await _load();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _xiaomiBusy = false;
        _xiaomiMessage = 'Xiaomi Cloud sync failed.';
      });
    }
  }

  Future<void> _disconnectXiaomi() async {
    setState(() => _xiaomiBusy = true);
    try {
      await _androidToolsChannel.invokeMethod<bool>('xiaomiDisconnect');
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _xiaomiBusy = false;
      _xiaomiMessage = 'Disconnected from Xiaomi Cloud.';
      _xiaomiVerifyUrl = '';
    });
    await _load();
  }

  Widget _sectionLabel(BuildContext context, String index, String label) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Text(
            index,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: cs.primary,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            label.toUpperCase(),
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.1,
            ),
          ),
        ],
      ),
    );
  }

  Widget _surfaceCard(
    BuildContext context, {
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.all(16),
    bool highlighted = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: cs.surfaceContainer,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: highlighted
              ? cs.primary.withValues(alpha: 0.45)
              : cs.outlineVariant.withValues(alpha: 0.55),
          width: highlighted ? 1.2 : 0.8,
        ),
      ),
      child: child,
    );
  }

  Widget _ringLegendRow(
    BuildContext context, {
    required Color color,
    required String label,
    required String value,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
        ),
        Text(
          value,
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _pastelBentoCard(
    BuildContext context, {
    required Color tint,
    required IconData icon,
    required String title,
    required String value,
    required String subtitle,
    bool highlighted = false,
    VoidCallback? onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark
        ? Color.alphaBlend(tint.withValues(alpha: 0.11), cs.surfaceContainer)
        : Color.alphaBlend(tint.withValues(alpha: 0.09), cs.surfaceContainerLow);
    final badgeBg = tint.withValues(alpha: isDark ? 0.22 : 0.16);
    final iconColor = isDark
        ? Color.lerp(tint, Colors.white, 0.32)!
        : Color.lerp(tint, Colors.black, 0.18)!;

    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: highlighted
                ? tint.withValues(alpha: 0.65)
                : tint.withValues(alpha: isDark ? 0.22 : 0.18),
            width: highlighted ? 1.2 : 0.8,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: badgeBg,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(icon, size: 15, color: iconColor),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (onTap != null)
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              value,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 3),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontSize: 11.5,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metricPill(BuildContext context, String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: 0.5),
          width: 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusBadge(
    BuildContext context, {
    required IconData icon,
    required String label,
    required bool active,
    VoidCallback? onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    final bg = active
        ? cs.primaryContainer.withValues(alpha: 0.75)
        : cs.surfaceContainerHighest.withValues(alpha: 0.45);
    final fg = active ? cs.onPrimaryContainer : cs.onSurfaceVariant;
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active
                ? cs.primary.withValues(alpha: 0.4)
                : cs.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 5),
            Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: fg,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOverviewTab(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final steps = (_data['steps'] as int?) ?? 0;
    final activeCalories =
        (_data['activeCalories'] as int?) ?? (_data['calories'] as int?) ?? 0;
    final totalCalories = (_data['totalCalories'] as int?) ?? 0;
    final distanceKm = (_data['distanceKm'] as num?)?.toDouble() ?? 0.0;
    final floors = (_data['floors'] as num?)?.toDouble() ?? 0.0;
    final sleepMinutes = (_data['sleepMinutes'] as int?) ?? 0;
    final sleepDetail = _data['sleepDetail'] as String?;
    final heartRateBpm = _data['heartRateBpm'] as int?;
    final heartRateAt = _data['heartRateAt'] as String?;
    final heartRateMin = _data['heartRateMin'] as int?;
    final heartRateMax = _data['heartRateMax'] as int?;
    final heartRateAvg = _data['heartRateAvg'] as int?;
    final restingHrBpm = _data['restingHrBpm'] as int?;
    final hrvMs = _data['hrvMs'] as int?;
    final spo2Pct = _data['spo2Pct'] as int?;
    final bloodPressure = _data['bloodPressure'] as String?;
    final bloodGlucoseMmol = (_data['bloodGlucoseMmol'] as num?)?.toDouble();
    final respiratoryRate = (_data['respiratoryRate'] as num?)?.toDouble();
    final bodyTempC = (_data['bodyTempC'] as num?)?.toDouble();
    final waterMl = (_data['waterMl'] as int?) ?? 0;
    final intakeKcal = (_data['intakeKcal'] as int?) ?? 0;
    final proteinG = (_data['proteinG'] as int?) ?? 0;
    final carbsG = (_data['carbsG'] as int?) ?? 0;
    final fatG = (_data['fatG'] as int?) ?? 0;
    final weightKg = (_data['weightKg'] as num?)?.toDouble();
    final heightCm = _data['heightCm'] as int?;
    final bodyFatPct = (_data['bodyFatPct'] as num?)?.toDouble();
    final cycleNote = _data['cycleNote'] as String?;
    final dataSources = ((_data['dataSources'] as List?) ?? const [])
        .map((e) => '$e')
        .where((e) => e.isNotEmpty)
        .toList();
    final selectedSource = (_data['selectedHealthSource'] as String?) ?? '';
    final availableSources = ((_data['availableHealthSources'] as List?) ?? const [])
        .whereType<Map>()
        .map(
          (m) => (
            packageName: '${m['packageName'] ?? ''}',
            label: '${m['label'] ?? ''}',
          ),
        )
        .where((s) => s.label.isNotEmpty)
        .toList();

    final stepGoal = 10000;
    final progress = (steps / stepGoal).clamp(0.0, 1.0);
    final isBleLiveHr = (heartRateAt ?? '').startsWith('BLE Live');

    if (!_sdkAvailable && !_granted) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _message.isNotEmpty
                ? _message
                : 'Install Google Health Connect or connect a Bluetooth band / Xiaomi Cloud in the Connections tab.',
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => setState(() => _tabIndex = 2),
            icon: const Icon(Icons.hub_outlined),
            label: const Text('Open Connections'),
          ),
        ],
      );
    }

    if (!_granted) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _message.isNotEmpty
                ? _message
                : 'Connect Google Health Connect, a Bluetooth fitness band, or Xiaomi Cloud so ENO can show your live fitness metrics.',
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _connectHealth,
                icon: const Icon(Icons.favorite_outline),
                label: const Text('Connect Google Health'),
              ),
              OutlinedButton.icon(
                onPressed: () => setState(() => _tabIndex = 2),
                icon: const Icon(Icons.bluetooth),
                label: const Text('BLE Band & Xiaomi Cloud'),
              ),
            ],
          ),
        ],
      );
    }

    final vitalChips = <Widget>[
      if (heartRateMin != null && heartRateMax != null)
        _metricPill(
          context,
          'HR range today',
          '$heartRateMin–$heartRateMax bpm${heartRateAvg != null ? ' · avg $heartRateAvg' : ''}',
        ),
      if (restingHrBpm != null) _metricPill(context, 'Resting HR', '$restingHrBpm bpm'),
      if (hrvMs != null) _metricPill(context, 'HRV', '$hrvMs ms'),
      if (spo2Pct != null) _metricPill(context, 'SpO2', '$spo2Pct%'),
      if (bloodPressure != null) _metricPill(context, 'Blood pressure', bloodPressure),
      if (bloodGlucoseMmol != null)
        _metricPill(context, 'Glucose', '$bloodGlucoseMmol mmol/L'),
      if (respiratoryRate != null)
        _metricPill(context, 'Resp rate', '$respiratoryRate/min'),
      if (bodyTempC != null) _metricPill(context, 'Body temp', '$bodyTempC°C'),
    ];

    final extraChips = <Widget>[
      if (totalCalories > 0)
        _metricPill(context, 'Total kcal (incl. BMR)', '$totalCalories kcal'),
      if (distanceKm > 0) _metricPill(context, 'Distance', '$distanceKm km'),
      if (floors > 0) _metricPill(context, 'Floors', '$floors'),
      if (waterMl > 0) _metricPill(context, 'Water', '$waterMl mL'),
      if (intakeKcal > 0)
        _metricPill(
          context,
          'Nutrition',
          '$intakeKcal kcal · ${proteinG}g P / ${carbsG}g C / ${fatG}g F',
        ),
      if (weightKg != null) _metricPill(context, 'Weight', '$weightKg kg'),
      if (heightCm != null) _metricPill(context, 'Height', '$heightCm cm'),
      if (bodyFatPct != null) _metricPill(context, 'Body fat', '$bodyFatPct%'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (availableSources.length > 1) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final src in availableSources)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(src.label),
                      selected: selectedSource == src.packageName,
                      onSelected: (_) => _selectSource(src.packageName),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        // 01 · Concentric Wellness Rings Hero (inspired by calm botanical wellness)
        _sectionLabel(context, '01', 'Daily rhythm'),
        _surfaceCard(
          context,
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
          child: Column(
            children: [
              Row(
                children: [
                  SizedBox(
                    width: 112,
                    height: 112,
                    child: CustomPaint(
                      painter: _ConcentricRingsPainter(
                        stepsProgress: progress,
                        caloriesProgress: (activeCalories / 400.0).clamp(0.0, 1.0),
                        sleepProgress: (sleepMinutes / 480.0).clamp(0.0, 1.0),
                        stepsColor: const Color(0xFF5FA889),
                        caloriesColor: const Color(0xFFE5984E),
                        sleepColor: const Color(0xFF8B9FD9),
                        trackColor: cs.onSurface.withValues(alpha: 0.08),
                      ),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '$steps',
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(
                                    fontWeight: FontWeight.w800,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                            ),
                            Text(
                              'steps',
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    fontSize: 10,
                                    color: cs.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _ringLegendRow(
                          context,
                          color: const Color(0xFF5FA889),
                          label: 'Movement',
                          value: '$steps / 10,000',
                        ),
                        const SizedBox(height: 10),
                        _ringLegendRow(
                          context,
                          color: const Color(0xFFE5984E),
                          label: 'Active energy',
                          value: '$activeCalories kcal',
                        ),
                        const SizedBox(height: 10),
                        _ringLegendRow(
                          context,
                          color: const Color(0xFF8B9FD9),
                          label: 'Sleep',
                          value: sleepMinutes > 0
                              ? '${sleepMinutes ~/ 60}h ${sleepMinutes % 60}m'
                              : 'No data',
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // 02 · Organic Pastel Bento Cards (Heart Rate + Sleep + Burn + Distance)
        _sectionLabel(context, '02', 'Vitals & rest · tap for details'),
        Row(
          children: [
            Expanded(
              child: _pastelBentoCard(
                context,
                tint: const Color(0xFFE07A6A),
                icon: Icons.favorite_rounded,
                title: isBleLiveHr ? 'Live HR' : 'Heart rate',
                value: heartRateBpm != null ? '$heartRateBpm bpm' : 'No data',
                subtitle: heartRateAt ?? 'Connect band or sync',
                highlighted: isBleLiveHr,
                onTap: () => showHeartRateDetailSheet(context, summary: _data),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _pastelBentoCard(
                context,
                tint: const Color(0xFF6B9E78),
                icon: Icons.bedtime_rounded,
                title: 'Sleep',
                value: sleepMinutes > 0
                    ? '${sleepMinutes ~/ 60}h ${sleepMinutes % 60}m'
                    : 'No data',
                subtitle: sleepDetail ?? 'Last night',
                onTap: () => showSleepDetailSheet(context, summary: _data),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _pastelBentoCard(
                context,
                tint: const Color(0xFFE5984E),
                icon: Icons.local_fire_department_rounded,
                title: 'Active burn',
                value: '$activeCalories kcal',
                subtitle: '${_workouts.length} workout(s) today',
                onTap: () => showMovementDetailSheet(context, summary: _data),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _pastelBentoCard(
                context,
                tint: const Color(0xFF5D92A8),
                icon: Icons.route_rounded,
                title: 'Distance',
                value: distanceKm > 0 ? '$distanceKm km' : '0.0 km',
                subtitle: '${(progress * 100).round()}% of daily goal',
                onTap: () => showMovementDetailSheet(context, summary: _data),
              ),
            ),
          ],
        ),
        if (vitalChips.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            'Vitals',
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: vitalChips),
        ],
        if (extraChips.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            'Activity, Nutrition & Body',
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: extraChips),
        ],
        if (cycleNote != null && cycleNote.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            cycleNote,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
        const SizedBox(height: 14),
        Text(
          'Workouts today',
          style: Theme.of(
            context,
          ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        if (_workouts.isEmpty)
          Text(
            'No workouts logged today.',
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
          )
        else
          for (final w in _workouts)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.fitness_center),
              title: Text((w['title'] as String?) ?? 'Workout'),
              subtitle: Text(
                '${w['when'] ?? ''} · ${w['durationMin'] ?? 0} min',
              ),
            ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  dataSources.isNotEmpty
                      ? 'Active sources: ${dataSources.join(' · ')}'
                      : 'No data written by active sources yet.',
                  style: Theme.of(
                    context,
                  ).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _tabIndex = 2),
                child: const Text('Connections'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildHistoryTab(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final daysList = ((_historyData['days'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final workouts = ((_historyData['workouts'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final totalsRaw = _historyData['totals'];
    final totals = totalsRaw is Map
        ? Map<String, dynamic>.from(totalsRaw)
        : const <String, dynamic>{};

    final totalSteps = (totals['totalSteps'] as int?) ?? 0;
    final avgSteps = (totals['avgSteps'] as int?) ?? 0;
    final totalActiveCal = (totals['totalActiveCalories'] as int?) ?? 0;
    final totalDistKm = (totals['totalDistanceKm'] as num?)?.toDouble() ?? 0.0;
    final avgSleepMin = (totals['avgSleepMinutes'] as int?) ?? 0;
    final avgHr = totals['avgHeartRate'] as int?;
    final activeDays = (totals['activeDays'] as int?) ?? 0;

    final maxDaySteps = daysList.fold<int>(
      1,
      (prev, d) => ((d['steps'] as int?) ?? 0) > prev ? ((d['steps'] as int?) ?? 0) : prev,
    );
    final recordedDays = daysList.where((d) {
      return ((d['steps'] as int?) ?? 0) > 0 ||
          ((d['sleepMinutes'] as int?) ?? 0) > 0 ||
          d['heartRateAvg'] != null ||
          ((d['workoutsCount'] as int?) ?? 0) > 0;
    }).toList().reversed.toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Range selector: 7 Days | 30 Days | 90 Days
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final range in const [
              (7, '7 Days'),
              (30, '30 Days'),
              (90, '90 Days'),
            ])
              ChoiceChip(
                label: Text(range.$2),
                selected: _historyDays == range.$1,
                onSelected: (_) => _loadHistory(range.$1),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (_historyLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 32),
            child: Center(child: CircularProgressIndicator()),
          )
        else ...[
          if (_historyMessage.isNotEmpty) ...[
            Text(
              _historyMessage,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: cs.error),
            ),
            const SizedBox(height: 8),
          ],
          // Period summary 2x2 minimalist grid
          _sectionLabel(context, '01', 'Period summary'),
          Row(
            children: [
              Expanded(
                child: _metricPill(context, 'Total steps ($_historyDays d)', '$totalSteps'),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _metricPill(context, 'Daily average', '$avgSteps / day'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _metricPill(
                  context,
                  'Avg sleep',
                  avgSleepMin > 0
                      ? '${avgSleepMin ~/ 60}h ${avgSleepMin % 60}m'
                      : 'No data',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _metricPill(
                  context,
                  'Avg heart rate',
                  avgHr != null ? '$avgHr bpm' : 'No data',
                ),
              ),
            ],
          ),
          if (totalActiveCal > 0 || totalDistKm > 0) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _metricPill(
                    context,
                    'Active kcal',
                    totalActiveCal > 0 ? '$totalActiveCal kcal' : '—',
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _metricPill(
                    context,
                    'Active days',
                    '$activeDays / $_historyDays',
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          // Daily Steps Bar Chart
          if (daysList.isNotEmpty) ...[
            _sectionLabel(context, '02', 'Steps trend'),
            _surfaceCard(
              context,
              padding: const EdgeInsets.fromLTRB(12, 14, 12, 10),
              child: SizedBox(
                height: 126,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  reverse: true,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final d in daysList) ...[
                        Builder(
                          builder: (_) {
                            final s = (d['steps'] as int?) ?? 0;
                            final h = maxDaySteps > 0
                                ? (s / maxDaySteps).clamp(0.0, 1.0) * 76.0
                                : 0.0;
                            final shortLbl = (d['shortLabel'] as String?) ?? '';
                            return Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  if (s > 0)
                                    Text(
                                      s >= 1000
                                          ? '${(s / 1000).toStringAsFixed(1)}k'
                                          : '$s',
                                      style: Theme.of(context).textTheme.labelSmall
                                          ?.copyWith(fontSize: 9.5),
                                    ),
                                  const SizedBox(height: 3),
                                  Container(
                                    width: _historyDays <= 7 ? 24 : 14,
                                    height: s > 0 ? h.clamp(6.0, 76.0) : 3.0,
                                    decoration: BoxDecoration(
                                      color: s > 0
                                          ? cs.primary
                                          : cs.outlineVariant.withValues(alpha: 0.45),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    shortLbl,
                                    style: Theme.of(context).textTheme.labelSmall
                                        ?.copyWith(
                                          fontSize: 9.5,
                                          color: cs.onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          // Daily recorded log (newest first)
          Text(
            'Recorded days (${recordedDays.length})',
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          if (recordedDays.isEmpty)
            Text(
              'No recorded days found in the last $_historyDays days for the selected source. Try switching Data Source to "All" or connect Xiaomi Cloud.',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            )
          else
            for (final d in recordedDays.take(30)) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            (d['label'] as String?) ?? '${d['date'] ?? ''}',
                            style: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Text(
                          '${d['steps'] ?? 0} steps',
                          style: Theme.of(context).textTheme.labelLarge
                              ?.copyWith(
                                color: cs.primary,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 10,
                      runSpacing: 2,
                      children: [
                        if (((d['activeCalories'] as int?) ?? 0) > 0)
                          Text(
                            '${d['activeCalories']} kcal',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        if (((d['distanceKm'] as num?)?.toDouble() ?? 0.0) > 0)
                          Text(
                            '${d['distanceKm']} km',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        if (((d['sleepMinutes'] as int?) ?? 0) > 0)
                          Text(
                            'Sleep ${(d['sleepMinutes'] as int) ~/ 60}h ${(d['sleepMinutes'] as int) % 60}m',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        if (d['heartRateAvg'] != null)
                          Text(
                            'HR ${d['heartRateMin'] ?? d['heartRateAvg']}–${d['heartRateMax'] ?? d['heartRateAvg']} (avg ${d['heartRateAvg']}) bpm',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          if (workouts.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Workouts in last $_historyDays days (${workouts.length})',
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            for (final w in workouts.take(20))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.fitness_center, size: 18),
                title: Text((w['title'] as String?) ?? 'Workout'),
                subtitle: Text('${w['when'] ?? ''} · ${w['durationMin'] ?? 0} min'),
              ),
          ],
        ],
      ],
    );
  }

  Widget _buildConnectionsTab(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ble = _bleData;
    final bleConnected = ble['connected'] == true;
    final bleName = (ble['deviceName'] as String?) ?? '';
    final bleAddr = (ble['deviceAddress'] as String?) ?? '';
    final bleBpm = ble['heartRateBpm'] as int?;
    final bleBat = ble['batteryPct'] as int?;
    final bleSteps = (ble['steps'] as int?) ?? 0;
    final bleCal = (ble['calories'] as int?) ?? 0;
    final bleSleep = (ble['sleepMinutes'] as int?) ?? 0;
    final bleNote = (ble['protocolNote'] as String?) ?? '';

    final xm = _xiaomiData;
    final xmConnected = xm['connected'] == true;
    final xmAccount = (xm['accountLabel'] as String?) ?? '';
    final xmRegion = (xm['region'] as String?) ?? _xiaomiRegion;
    final xmLastSync = (xm['lastSyncAt'] as String?) ?? 'Never';
    final xmSteps = (xm['steps'] as int?) ?? 0;
    final xmHr = xm['heartRateBpm'] as int?;
    final xmSleep = (xm['sleepMinutes'] as int?) ?? 0;
    final xmError = (xm['lastError'] as String?) ?? '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(context, '01', 'Direct bluetooth band'),
        _surfaceCard(
          context,
          highlighted: bleConnected,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.bluetooth_connected, color: cs.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Direct Bluetooth Band (BLE)',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  _statusBadge(
                    context,
                    icon: bleConnected ? Icons.check_circle : Icons.link_off,
                    label: bleConnected ? 'Connected' : 'Off',
                    active: bleConnected,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                bleConnected
                    ? '$bleName ($bleAddr)${bleBat != null ? ' · $bleBat% battery' : ''}'
                    : 'Connect directly to a BLE heart-rate monitor, Mi Band, or smartwatch over Bluetooth.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              if (bleConnected && (bleSteps > 0 || bleBpm != null || bleSleep > 0)) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (bleSteps > 0) _metricPill(context, 'Band Steps', '$bleSteps'),
                    if (bleCal > 0) _metricPill(context, 'Band kcal', '$bleCal kcal'),
                    if (bleBpm != null) _metricPill(context, 'Live HR', '$bleBpm bpm'),
                    if (bleSleep > 0)
                      _metricPill(
                        context,
                        'Band Sleep',
                        '${bleSleep ~/ 60}h ${bleSleep % 60}m',
                      ),
                  ],
                ),
              ],
              if (bleNote.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  bleNote,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
              if (_bleMessage.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  _bleMessage,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: (_bleScanning || _bleBusy) ? null : _scanBle,
                    icon: _bleScanning
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.bluetooth_searching, size: 18),
                    label: Text(_bleScanning ? 'Scanning...' : 'Scan Bands'),
                  ),
                  if (bleConnected) ...[
                    FilledButton.icon(
                      onPressed: _bleBusy
                          ? null
                          : () async {
                              await _androidToolsChannel
                                  .invokeMethod<bool>('bleTriggerHr')
                                  .catchError((_) => false);
                              if (!mounted) return;
                              setState(() {
                                _bleMessage =
                                    'Heart rate sensor triggered on band — watch Today tab for live BPM.';
                              });
                            },
                      icon: const Icon(Icons.favorite, size: 16),
                      label: const Text('Measure HR'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _bleBusy
                          ? null
                          : () async {
                              await _androidToolsChannel
                                  .invokeMethod<bool>('bleSyncHistory', {
                                    'days': 14,
                                  })
                                  .catchError((_) => false);
                              if (!mounted) return;
                              setState(() {
                                _bleMessage =
                                    'Syncing 14-day sleep, HR & steps history directly from band...';
                              });
                            },
                      icon: const Icon(Icons.download_outlined, size: 16),
                      label: const Text('Sync Band History'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _bleBusy ? null : () => _disconnectBle(forget: false),
                      icon: const Icon(Icons.link_off, size: 18),
                      label: const Text('Disconnect'),
                    ),
                  ],
                  TextButton(
                    onPressed: () =>
                        setState(() => _showBleKeyField = !_showBleKeyField),
                    child: Text(_showBleKeyField ? 'Hide Auth Key' : 'Xiaomi Auth Key'),
                  ),
                ],
              ),
              if (bleConnected &&
                  ble['authRequired'] == true &&
                  ble['authenticated'] != true) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Colors.amber.shade700.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Band Firmware Locked (AES-128 Auth Key Needed)',
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: Colors.amber.shade900,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'On a phone without Mi Fitness, Mi Band firmware locks Heart Rate & Sleep history until you enter your 32-hex Auth Key below (or tap Pair Reset Band if the band was factory-reset).',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
              if (_showBleKeyField ||
                  (bleConnected &&
                      ble['authRequired'] == true &&
                      ble['authenticated'] != true)) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _bleAuthKeyCtrl,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: 'Xiaomi 16-byte BLE Auth Key',
                    hintText: '32 hex characters (e.g. a1b2c3...)',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: 'Copy Auth Key',
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      onPressed: () {
                        final k = _bleAuthKeyCtrl.text.trim();
                        if (k.isEmpty) return;
                        Clipboard.setData(ClipboardData(text: k));
                        setState(() {
                          _bleMessage = 'Copied Auth Key to clipboard.';
                        });
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _bleBusy
                          ? null
                          : () async {
                              final key = _bleAuthKeyCtrl.text
                                  .trim()
                                  .replaceAll('0x', '')
                                  .replaceAll(' ', '');
                              if (key.length != 32) {
                                setState(() {
                                  _bleMessage =
                                      'Auth Key must be exactly 32 hex characters.';
                                });
                                return;
                              }
                              await _androidToolsChannel
                                  .invokeMethod<bool>('bleSaveAuthKey', {
                                    'authKey': key,
                                  })
                                  .catchError((_) => false);
                              if (!mounted) return;
                              setState(() {
                                _bleMessage =
                                    'Authenticating band with AES-128 key & unlocking HR + 14d history...';
                              });
                              await Future<void>.delayed(
                                const Duration(milliseconds: 2200),
                              );
                              if (mounted) await _load();
                            },
                      icon: const Icon(Icons.lock_open_rounded, size: 16),
                      label: const Text('Unlock Band Now'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _bleBusy
                          ? null
                          : () async {
                              setState(() {
                                _bleBusy = true;
                                _bleMessage =
                                    'Extracting band Auth Key from your Xiaomi account...';
                              });
                              final res = await _androidToolsChannel
                                  .invokeMapMethod<String, dynamic>(
                                    'xiaomiFetchAuthKey',
                                  )
                                  .catchError((_) => null);
                              if (!mounted) return;
                              final extracted = '${res?['authKey'] ?? ''}'.trim();
                              setState(() {
                                _bleBusy = false;
                                if (extracted.length == 32) {
                                  _bleAuthKeyCtrl.text = extracted;
                                }
                                _bleMessage =
                                    '${res?['message'] ?? 'Could not extract Auth Key.'}';
                              });
                              if (extracted.length == 32) {
                                await Future<void>.delayed(
                                  const Duration(milliseconds: 2200),
                                );
                                if (mounted) await _load();
                              }
                            },
                      icon: const Icon(Icons.vpn_key_rounded, size: 16),
                      label: const Text('Extract from Xiaomi'),
                    ),
                    if (bleConnected)
                      OutlinedButton.icon(
                        onPressed: _bleBusy
                            ? null
                            : () async {
                                final res = await _androidToolsChannel
                                    .invokeMapMethod<String, dynamic>(
                                      'blePairNewKey',
                                    )
                                    .catchError((_) => null);
                                if (!mounted) return;
                                setState(() {
                                  final newKey = '${res?['authKey'] ?? ''}';
                                  if (newKey.length == 32) {
                                    _bleAuthKeyCtrl.text = newKey;
                                  }
                                  _bleMessage =
                                      '${res?['message'] ?? 'Sent standalone pairing request to band.'}';
                                });
                              },
                        icon: const Icon(Icons.watch_rounded, size: 16),
                        label: const Text('Pair Reset Band'),
                      ),
                  ],
                ),
              ],
              if (_bleDevices.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final d in _bleDevices.take(6))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      d['likelyWearable'] == true
                          ? Icons.watch
                          : Icons.bluetooth,
                      size: 20,
                    ),
                    title: Text('${d['name'] ?? 'Device'}'),
                    subtitle: Text(
                      '${d['address'] ?? ''}'
                      '${d['connectedNow'] == true ? ' · Connected BLE' : (d['bonded'] == true ? ' · Paired' : '')}',
                    ),
                    trailing: FilledButton.tonal(
                      onPressed: _bleBusy
                          ? null
                          : () => _connectBleDevice(
                              '${d['address'] ?? ''}',
                              '${d['name'] ?? 'Band'}',
                            ),
                      child: const Text('Connect'),
                    ),
                  ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        _sectionLabel(context, '02', 'Xiaomi cloud (optional)'),
        Material(
          color: cs.surfaceContainer,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: xmConnected
                  ? cs.primary.withValues(alpha: 0.45)
                  : cs.outlineVariant.withValues(alpha: 0.55),
              width: xmConnected ? 1.2 : 0.8,
            ),
          ),
          child: Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              initiallyExpanded: xmConnected,
              tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              leading: Icon(Icons.cloud_sync_outlined, color: cs.primary, size: 20),
              title: Text(
                'Xiaomi Cloud (Mi Fitness)',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              trailing: _statusBadge(
                context,
                icon: xmConnected ? Icons.cloud_done : Icons.expand_more,
                label: xmConnected ? xmRegion.toUpperCase() : 'Setup',
                active: xmConnected,
              ),
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
              if (xmConnected) ...[
                Text(
                  'Signed in as $xmAccount · Last sync: $xmLastSync',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _metricPill(context, 'Xiaomi Steps', '$xmSteps'),
                    if (xmHr != null) _metricPill(context, 'Xiaomi HR', '$xmHr bpm'),
                    if (xmSleep > 0)
                      _metricPill(
                        context,
                        'Xiaomi Sleep',
                        '${xmSleep ~/ 60}h ${xmSleep % 60}m',
                      ),
                  ],
                ),
                if (xmError.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    xmError,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: cs.error,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _xiaomiBusy ? null : _syncXiaomi,
                      icon: _xiaomiBusy
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.sync, size: 18),
                      label: const Text('Sync Now'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _xiaomiBusy ? null : _disconnectXiaomi,
                      icon: const Icon(Icons.logout, size: 18),
                      label: const Text('Disconnect'),
                    ),
                  ],
                ),
              ] else ...[
                Text(
                  'Pull steps, heart rate, and sleep directly from your Mi Fitness Xiaomi Cloud account while Mi Fitness stays paired to your band.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: _xiaomiRegion,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Xiaomi Cloud Region',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'in', child: Text('India (in)')),
                    DropdownMenuItem(value: 'sg', child: Text('Singapore / Asia (sg)')),
                    DropdownMenuItem(value: 'de', child: Text('Europe (de)')),
                    DropdownMenuItem(value: 'us', child: Text('United States / Global (us)')),
                    DropdownMenuItem(value: 'ru', child: Text('Russia (ru)')),
                    DropdownMenuItem(value: 'cn', child: Text('China Mainland (cn)')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _xiaomiRegion = v);
                  },
                ),
                const SizedBox(height: 8),
                if (!_xiaomiTokenMode) ...[
                  TextField(
                    controller: _xiaomiUserCtrl,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'Xiaomi Email, Phone, or Mi ID',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _xiaomiPassCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'Xiaomi Account Password',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ] else ...[
                  TextField(
                    controller: _xiaomiUidCtrl,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'Xiaomi User ID',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _xiaomiTokenCtrl,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'Service Token',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _xiaomiSecCtrl,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'Security Key (ssecurity)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
                if (_xiaomiMessage.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    _xiaomiMessage,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: cs.primary,
                    ),
                  ),
                ],
                if (_xiaomiVerifyUrl.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  FilledButton.tonalIcon(
                    onPressed: _xiaomiBusy ? null : _verifyXiaomiInApp,
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: const Text('Verify in ENO (2FA)'),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _xiaomiBusy ? null : _loginXiaomi,
                      icon: _xiaomiBusy
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.login, size: 18),
                      label: Text(_xiaomiTokenMode ? 'Connect Token' : 'Sign In & Sync'),
                    ),
                    TextButton(
                      onPressed: () =>
                          setState(() => _xiaomiTokenMode = !_xiaomiTokenMode),
                      child: Text(
                        _xiaomiTokenMode ? 'Use Password' : 'Use Session Token',
                      ),
                    ),
                  ],
                ),
              ],
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        _sectionLabel(context, '03', 'Android health connect'),
        _surfaceCard(
          context,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.health_and_safety_outlined, color: cs.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Google Health Connect',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  _statusBadge(
                    context,
                    icon: _granted ? Icons.check_circle : Icons.error_outline,
                    label: _granted ? 'Connected' : 'Setup',
                    active: _granted,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Reads Samsung Health, Google Fit, Gadgetbridge, and any app that writes to Android Health Connect.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _connectHealth,
                    icon: const Icon(Icons.tune, size: 18),
                    label: const Text('Permissions'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      try {
                        await _androidToolsChannel.invokeMethod<bool>(
                          'openHealthSettings',
                        );
                      } catch (_) {}
                    },
                    icon: const Icon(Icons.settings_outlined, size: 18),
                    label: const Text('Health Settings'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bleConnected = _bleData['connected'] == true;
    final xmConnected = _xiaomiData['connected'] == true;

    final activeSummary = bleConnected
        ? '${_bleData['deviceName'] ?? 'BLE Band'} · Live'
        : (xmConnected
            ? 'Xiaomi Cloud · Connected'
            : (_granted ? 'Health Connect · Ready' : 'Connect a band or Health Connect'));

    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        4,
        20,
        24 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.84,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Google Health Fitness',
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.3,
                              ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: (bleConnected || xmConnected || _granted)
                                    ? cs.primary
                                    : cs.outlineVariant,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                activeSummary,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(color: cs.onSurfaceVariant),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Appearance & Theme',
                    onPressed: () => showEnoThemePickerSheet(context),
                    icon: const Icon(Icons.palette_outlined, size: 21),
                  ),
                  IconButton(
                    tooltip: 'Sync all sources',
                    onPressed: _loading
                        ? null
                        : () => _load(triggerExternalSync: true),
                    icon: const Icon(Icons.refresh, size: 21),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 0, label: Text('Today')),
                    ButtonSegment(value: 1, label: Text('History')),
                    ButtonSegment(value: 2, label: Text('Connections')),
                  ],
                  selected: {_tabIndex},
                  onSelectionChanged: (s) {
                    if (s.isNotEmpty) {
                      final next = s.first;
                      setState(() => _tabIndex = next);
                      if (next == 1 && !_historyLoadedOnce) {
                        unawaited(_loadHistory(_historyDays));
                      }
                    }
                  },
                ),
              ),
              const SizedBox(height: 16),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_tabIndex == 0)
                _buildOverviewTab(context)
              else if (_tabIndex == 1)
                _buildHistoryTab(context)
              else
                _buildConnectionsTab(context),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConcentricRingsPainter extends CustomPainter {
  const _ConcentricRingsPainter({
    required this.stepsProgress,
    required this.caloriesProgress,
    required this.sleepProgress,
    required this.stepsColor,
    required this.caloriesColor,
    required this.sleepColor,
    required this.trackColor,
  });

  final double stepsProgress;
  final double caloriesProgress;
  final double sleepProgress;
  final Color stepsColor;
  final Color caloriesColor;
  final Color sleepColor;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    const stroke = 7.5;
    const gap = 3.5;
    final rings = [
      (size.width / 2 - stroke / 2, stepsProgress, stepsColor),
      (size.width / 2 - stroke * 1.5 - gap, caloriesProgress, caloriesColor),
      (size.width / 2 - stroke * 2.5 - gap * 2, sleepProgress, sleepColor),
    ];

    for (final (radius, pct, color) in rings) {
      if (radius <= 0) continue;
      final rect = Rect.fromCircle(center: center, radius: radius);
      final trackPaint = Paint()
        ..color = trackColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawCircle(center, radius, trackPaint);

      final sweep = (pct.clamp(0.0, 1.0)) * 2 * math.pi;
      if (sweep > 0.01) {
        final fgPaint = Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round;
        canvas.drawArc(rect, -math.pi / 2, sweep, false, fgPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ConcentricRingsPainter old) =>
      old.stepsProgress != stepsProgress ||
      old.caloriesProgress != caloriesProgress ||
      old.sleepProgress != sleepProgress ||
      old.trackColor != trackColor;
}
