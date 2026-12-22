import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = 'Unable to read Google Health Connect right now.';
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

  Widget _metricPill(BuildContext context, String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(14),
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
          const SizedBox(height: 2),
          Text(
            value,
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Future<void> _selectSource(String packageName) async {
    try {
      await _androidToolsChannel.invokeMethod<bool>('setHealthSource', {
        'packageName': packageName,
      });
    } catch (_) {}
    await _load();
  }

  @override
  Widget build(BuildContext context) {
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

    final vitalChips = <Widget>[
      if (heartRateBpm != null)
        _metricPill(
          context,
          heartRateAt != null ? 'Heart rate · $heartRateAt' : 'Heart rate',
          '$heartRateBpm bpm',
        ),
      if (heartRateMin != null && heartRateMax != null)
        _metricPill(
          context,
          'HR today (continuous)',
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
      if (sleepMinutes > 0)
        _metricPill(
          context,
          'Sleep (last night)',
          '${sleepMinutes ~/ 60}h ${sleepMinutes % 60}m${sleepDetail != null ? ' · $sleepDetail' : ''}',
        ),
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

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 560),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.directions_walk, color: cs.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Google Health Fitness',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Manage Health permissions',
                    onPressed: _connectHealth,
                    icon: const Icon(Icons.tune),
                  ),
                  IconButton(
                    tooltip: 'Refresh fitness',
                    onPressed: _loading ? null : _load,
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (!_sdkAvailable)
                Text(
                  _message.isNotEmpty
                      ? _message
                      : 'Install Google Health Connect from the Play Store to view health data here.',
                )
              else if (!_granted)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _message.isNotEmpty
                          ? _message
                          : 'Connect Google Health Connect so ENO can show your Activity, Sleep, Vitals, Nutrition, Body, and Cycle data.',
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
                          onPressed: () async {
                            try {
                              await _androidToolsChannel.invokeMethod<bool>(
                                'openHealthSettings',
                              );
                            } catch (_) {}
                          },
                          icon: const Icon(Icons.settings_outlined),
                          label: const Text('Open Health Settings'),
                        ),
                      ],
                    ),
                  ],
                )
              else ...[
                if (availableSources.length > 1) ...[
                  Text(
                    'Data source',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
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
                Row(
                  children: [
                    Expanded(
                      child: Card(
                        elevation: 0,
                        color: cs.primaryContainer.withValues(alpha: 0.45),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Steps today',
                                style: Theme.of(context).textTheme.labelMedium,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '$steps',
                                style: Theme.of(context).textTheme.headlineMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: 6),
                              LinearProgressIndicator(value: progress),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Card(
                        elevation: 0,
                        color: cs.secondaryContainer.withValues(alpha: 0.45),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Active kcal today',
                                style: Theme.of(context).textTheme.labelMedium,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '$activeCalories kcal',
                                style: Theme.of(context).textTheme.headlineSmall
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '${_workouts.length} workout(s) today',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (extraChips.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Activity, Sleep, Nutrition & Body',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: extraChips),
                ],
                if (vitalChips.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text(
                    'Vitals',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: vitalChips),
                ],
                if (cycleNote != null && cycleNote.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    cycleNote,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Text(
                  'Workouts today',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                if (_workouts.isEmpty)
                  Text(
                    'No workouts logged in Google Health Connect today.',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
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
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        dataSources.isNotEmpty
                            ? 'Active Health Connect sources: ${dataSources.join(' · ')}'
                            : (selectedSource.isNotEmpty
                                  ? 'No records written to Health Connect by this source yet.'
                                  : 'No Health Connect records found yet.'),
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (dataSources.isEmpty ||
                          !dataSources.any((s) => s.toLowerCase().contains('mi fitness'))) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Using Mi Fitness? Open Mi Fitness → Profile → Third-party data → Health Connect → Connect & Allow all, then pull down to sync your band and tap Refresh here.',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
