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
  int _steps = 0;
  int _calories = 0;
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
      final wRaw = (raw?['workouts'] as List?) ?? const [];
      setState(() {
        _sdkAvailable = raw?['sdkAvailable'] != false;
        _granted = raw?['granted'] == true;
        _steps = (raw?['steps'] as int?) ?? 0;
        _calories = (raw?['calories'] as int?) ?? 0;
        _message = (raw?['message'] as String?) ?? '';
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
          'Grant Steps, Calories, and Exercise in Google Health Connect, then tap Refresh.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final stepGoal = 10000;
    final progress = (_steps / stepGoal).clamp(0.0, 1.0);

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
                    : 'Install Google Health Connect from the Play Store to view steps and workouts here.',
              )
            else if (!_granted)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _message.isNotEmpty
                        ? _message
                        : 'Connect Google Health Connect so ENO can show your steps, calories, and workouts.',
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
                              '$_steps',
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
                              'Calories burned',
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '$_calories kcal',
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
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _workouts.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final w = _workouts[i];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.fitness_center),
                        title: Text((w['title'] as String?) ?? 'Workout'),
                        subtitle: Text(
                          '${w['when'] ?? ''} · ${w['durationMin'] ?? 0} min',
                        ),
                      );
                    },
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
