import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'bear.dart';

const _toolsChannel = MethodChannel('local.eno/android_tools');

// Warm ENO Design System palette
const _kIvory = Color(0xFFFAF6ED);
const _kSage = Color(0xFFDDE8D5);
const _kForest = Color(0xFF24483C);
const _kCocoa = Color(0xFF805334);
const _kGold = Color(0xFFE5B84E);

/// Dedicated warm in-app Planner ("Your Day") integrated into ENO AI.
class PlannerPage extends StatefulWidget {
  const PlannerPage({
    super.key,
    this.loaderOverride,
    this.highlightEventId,
  });

  final Future<Map<String, dynamic>> Function()? loaderOverride;
  final int? highlightEventId;

  @override
  State<PlannerPage> createState() => _PlannerPageState();
}

class _PlannerPageState extends State<PlannerPage> {
  bool _loading = true;
  bool _granted = false;
  bool _showMonthView = false;
  String _message = '';
  String _search = '';
  String _filter = 'all'; // all | added_by_eno | updated_by_eno | ops
  DateTime _selectedDay = DateTime.now();
  int? _selectedCalendarId;
  DateTime? _lastSyncedAt;

  List<Map<String, dynamic>> _events = const [];
  List<Map<String, dynamic>> _calendars = const [];
  List<Map<String, dynamic>> _operations = const [];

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
          : await _toolsChannel.invokeMapMethod<String, dynamic>(
              'getCalendarEvents',
            );
      if (!mounted) return;
      final eventsRaw = (raw?['events'] as List?) ?? const [];
      final calsRaw = (raw?['calendars'] as List?) ?? const [];
      final opsRaw = (raw?['operations'] as List?) ?? const [];
      final syncedMs = (raw?['lastSyncedAt'] as num?)?.toInt();
      setState(() {
        _granted = raw?['granted'] == true;
        _message = (raw?['message'] as String?) ?? '';
        _selectedCalendarId = (raw?['selectedCalendarId'] as num?)?.toInt();
        _lastSyncedAt = syncedMs != null
            ? DateTime.fromMillisecondsSinceEpoch(syncedMs)
            : DateTime.now();
        _events = eventsRaw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _calendars = calsRaw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _operations = opsRaw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = 'Could not load calendar right now.';
      });
    }
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good morning. One thing at a time.';
    if (h < 17) return "Let's make today manageable.";
    return 'Enjoy your evening.';
  }

  BearPose _greetingPose() {
    final h = DateTime.now().hour;
    if (h < 12) return BearPose.waving;
    if (h < 17) return BearPose.reading;
    return BearPose.relaxing;
  }

  String _originLabel(String origin) => switch (origin) {
    'added_by_eno' => 'Added by ENO',
    'updated_by_eno' => 'Updated by ENO',
    'google_calendar' => 'Google Calendar',
    _ => 'Device calendar only',
  };

  List<Map<String, dynamic>> get _filteredEvents {
    final q = _search.trim().toLowerCase();
    return _events.where((e) {
      if (_filter == 'added_by_eno' && e['origin'] != 'added_by_eno') {
        return false;
      }
      if (_filter == 'updated_by_eno' && e['origin'] != 'updated_by_eno') {
        return false;
      }
      if (q.isNotEmpty) {
        final t = ((e['title'] as String?) ?? '').toLowerCase();
        final l = ((e['location'] as String?) ?? '').toLowerCase();
        if (!t.contains(q) && !l.contains(q)) return false;
      }
      return true;
    }).toList();
  }

  Future<void> _selectCalendar(int calId) async {
    try {
      await _toolsChannel.invokeMapMethod<String, dynamic>('selectCalendar', {
        'calendarId': calId,
      });
    } catch (_) {}
    await _load();
  }

  Future<void> _openCreateOrEditDialog({Map<String, dynamic>? existing}) async {
    final isEdit = existing != null;
    final titleCtrl = TextEditingController(
      text: (existing?['title'] as String?) ?? '',
    );
    final locCtrl = TextEditingController(
      text: (existing?['location'] as String?) ?? '',
    );
    var start = existing?['startMillis'] != null
        ? DateTime.fromMillisecondsSinceEpoch(
            (existing!['startMillis'] as num).toInt(),
          )
        : DateTime(
            _selectedDay.year,
            _selectedDay.month,
            _selectedDay.day,
            (DateTime.now().hour + 1).clamp(8, 21),
            0,
          );
    int durationMins = 60;
    int reminderMins = 15;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(isEdit ? 'Edit Event' : 'New Calendar Event'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: titleCtrl,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: 'Title'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: locCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Location (optional)',
                  ),
                ),
                const SizedBox(height: 12),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.schedule),
                  title: Text(
                    '${start.year}-${start.month.toString().padLeft(2, '0')}-${start.day.toString().padLeft(2, '0')} · '
                    '${start.hour.toString().padLeft(2, '0')}:${start.minute.toString().padLeft(2, '0')}',
                  ),
                  subtitle: const Text('Tap to change date & time'),
                  onTap: () async {
                    final d = await showDatePicker(
                      context: ctx,
                      initialDate: start,
                      firstDate: DateTime.now().subtract(
                        const Duration(days: 1),
                      ),
                      lastDate: DateTime.now().add(const Duration(days: 365)),
                    );
                    if (d == null || !ctx.mounted) return;
                    final t = await showTimePicker(
                      context: ctx,
                      initialTime: TimeOfDay.fromDateTime(start),
                    );
                    if (t == null) return;
                    setDlg(() {
                      start = DateTime(d.year, d.month, d.day, t.hour, t.minute);
                    });
                  },
                ),
                DropdownButtonFormField<int>(
                  initialValue: durationMins,
                  decoration: const InputDecoration(labelText: 'Duration'),
                  items: const [
                    DropdownMenuItem(value: 30, child: Text('30 minutes')),
                    DropdownMenuItem(value: 60, child: Text('1 hour')),
                    DropdownMenuItem(value: 90, child: Text('1.5 hours')),
                    DropdownMenuItem(value: 120, child: Text('2 hours')),
                  ],
                  onChanged: (v) {
                    if (v != null) setDlg(() => durationMins = v);
                  },
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<int>(
                  initialValue: reminderMins,
                  decoration: const InputDecoration(labelText: 'Reminder'),
                  items: const [
                    DropdownMenuItem(value: 0, child: Text('At time of event')),
                    DropdownMenuItem(value: 10, child: Text('10 min before')),
                    DropdownMenuItem(value: 15, child: Text('15 min before')),
                    DropdownMenuItem(value: 30, child: Text('30 min before')),
                    DropdownMenuItem(value: 60, child: Text('1 hour before')),
                  ],
                  onChanged: (v) {
                    if (v != null) setDlg(() => reminderMins = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(isEdit ? 'Save' : 'Add'),
            ),
          ],
        ),
      ),
    );
    final title = titleCtrl.text.trim();
    final loc = locCtrl.text.trim();
    titleCtrl.dispose();
    locCtrl.dispose();
    if (saved != true || title.isEmpty || !mounted) return;

    final end = start.add(Duration(minutes: durationMins));
    Map<String, dynamic>? res;
    try {
      if (isEdit) {
        res = await _toolsChannel.invokeMapMethod<String, dynamic>(
          'updateCalendarEvent',
          {
            'eventId': (existing['eventId'] as num).toInt(),
            'title': title,
            'startMillis': start.millisecondsSinceEpoch,
            'endMillis': end.millisecondsSinceEpoch,
            'location': loc,
            'reminderMinutes': reminderMins,
          },
        );
      } else {
        res = await _toolsChannel.invokeMapMethod<String, dynamic>(
          'createCalendarEvent',
          {
            'title': title,
            'startMillis': start.millisecondsSinceEpoch,
            'endMillis': end.millisecondsSinceEpoch,
            'location': loc,
            'allDay': false,
            'reminderMinutes': reminderMins,
            'calendarId': _selectedCalendarId,
          },
        );
      }
    } catch (_) {}

    if (!mounted) return;
    final ok = res?['verified'] == true;
    final syncStatus = (res?['syncStatus'] as String?) ?? '';
    final msg = ok
        ? (syncStatus == 'google_synced'
              ? 'Verified in Google Calendar.'
              : 'Saved on device calendar (Google sync pending).')
        : ((res?['errorMessage'] as String?) ?? 'Calendar operation failed.');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    await _load();
  }

  Future<void> _deleteEvent(Map<String, dynamic> event) async {
    final eid = (event['eventId'] as num?)?.toInt() ?? -1;
    if (eid <= 0) return;
    final res = await _toolsChannel.invokeMapMethod<String, dynamic>(
      'deleteCalendarEvent',
      {'eventId': eid},
    );
    if (!mounted) return;
    final ok = res?['verified'] == true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Removed "${event['title']}".'
              : ((res?['errorMessage'] as String?) ?? 'Could not delete event.'),
        ),
      ),
    );
    await _load();
  }

  void _openEventDetails(Map<String, dynamic> event) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              (event['title'] as String?) ?? '(Untitled)',
              style: Theme.of(
                ctx,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text((event['when'] as String?) ?? ''),
            if (((event['location'] as String?) ?? '').isNotEmpty) ...[
              const SizedBox(height: 4),
              Text('Location: ${event['location']}'),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                Chip(label: Text(_originLabel((event['origin'] as String?) ?? ''))),
                if (((event['accountName'] as String?) ?? '').isNotEmpty)
                  Chip(label: Text(event['accountName'] as String)),
              ],
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    unawaited(_openCreateOrEditDialog(existing: event));
                  },
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('Edit'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await _toolsChannel.invokeMethod<bool>(
                      'openNativeCalendarEvent',
                      {
                        'eventId': (event['eventId'] as num?)?.toInt(),
                        'startMillis': (event['startMillis'] as num?)?.toInt(),
                      },
                    );
                  },
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open in Calendar'),
                ),
                TextButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    unawaited(_deleteEvent(event));
                  },
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Delete'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF141D1A) : _kIvory;
    final cardBg = isDark ? const Color(0xFF1E2D27) : _kSage;
    final ink = isDark ? _kIvory : _kForest;
    final writableCals = _calendars.where((c) => c['writable'] == true).toList();

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        title: const Text('Your Day · Planner'),
        actions: [
          IconButton(
            tooltip: _showMonthView ? 'Agenda view' : 'Month view',
            icon: Icon(
              _showMonthView ? Icons.view_agenda_outlined : Icons.calendar_month,
            ),
            onPressed: () => setState(() => _showMonthView = !_showMonthView),
          ),
          IconButton(
            tooltip: 'Widget & privacy settings',
            icon: const Icon(Icons.widgets_outlined),
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              showDragHandle: true,
              builder: (_) => const WidgetSettingsSheet(),
            ),
          ),
          IconButton(
            tooltip: 'Refresh calendar',
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      floatingActionButton: _granted
          ? FloatingActionButton.extended(
              backgroundColor: _kForest,
              foregroundColor: _kIvory,
              onPressed: () => _openCreateOrEditDialog(),
              icon: const Icon(Icons.add),
              label: const Text('Add event'),
            )
          : null,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
        children: [
          // Warm ENO Bear header card
          Container(
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(24),
            ),
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                EnoBear(size: 64, interactive: true, pose: _greetingPose()),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _greeting(),
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: ink,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _lastSyncedAt == null
                            ? 'Not synced yet'
                            : 'Synced ${_lastSyncedAt!.hour.toString().padLeft(2, '0')}:${_lastSyncedAt!.minute.toString().padLeft(2, '0')}',
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? const Color(0xFFB4C5BC) : _kCocoa,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Google Calendar Account Selector
          if (_granted && writableCals.isNotEmpty) ...[
            DropdownButtonFormField<int>(
              isExpanded: true,
              initialValue: writableCals.any((c) => c['id'] == _selectedCalendarId)
                  ? _selectedCalendarId
                  : (writableCals.first['id'] as num).toInt(),
              decoration: InputDecoration(
                labelText: 'Active Google / Android Calendar',
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              items: [
                for (final c in writableCals)
                  DropdownMenuItem(
                    value: (c['id'] as num).toInt(),
                    child: Text(
                      '${c['isGoogle'] == true ? 'Google · ' : 'Device · '}${c['displayName']} (${c['accountName']})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (v) {
                if (v != null) unawaited(_selectCalendar(v));
              },
            ),
            const SizedBox(height: 12),
          ],

          // Permission onboarding when not granted
          if (!_loading && !_granted) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _message.isNotEmpty
                          ? _message
                          : 'Allow Calendar access so ENO can manage your Google Calendar events.',
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: () async {
                            await _toolsChannel.invokeMethod<bool>(
                              'requestCalendarPermissions',
                            );
                          },
                          icon: const Icon(Icons.lock_open_outlined),
                          label: const Text('Allow Calendar Access'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () async {
                            await _toolsChannel.invokeMethod<bool>(
                              'openAppSettings',
                            );
                          },
                          icon: const Icon(Icons.settings_outlined),
                          label: const Text('Open App Settings'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],

          if (_granted) ...[
            // Week date strip OR Monthly calendar view
            if (_showMonthView)
              Card(
                child: CalendarDatePicker(
                  initialDate: _selectedDay,
                  firstDate: DateTime.now().subtract(const Duration(days: 30)),
                  lastDate: DateTime.now().add(const Duration(days: 365)),
                  onDateChanged: (d) => setState(() => _selectedDay = d),
                ),
              )
            else
              SizedBox(
                height: 68,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: 7,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, idx) {
                    final d = DateTime.now().add(Duration(days: idx));
                    final selected =
                        d.year == _selectedDay.year &&
                        d.month == _selectedDay.month &&
                        d.day == _selectedDay.day;
                    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
                    return GestureDetector(
                      onTap: () => setState(() => _selectedDay = d),
                      child: Container(
                        width: 56,
                        decoration: BoxDecoration(
                          color: selected ? _kForest : cardBg,
                          borderRadius: BorderRadius.circular(16),
                          border: selected
                              ? Border.all(color: _kGold, width: 1.5)
                              : null,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              names[d.weekday - 1],
                              style: TextStyle(
                                fontSize: 11,
                                color: selected ? _kIvory : ink,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${d.day}',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: selected ? _kIvory : ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            const SizedBox(height: 12),

            // Search bar
            TextField(
              onChanged: (v) => setState(() => _search = v),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Search events…',
                isDense: true,
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 10),

            // Filter chips
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final entry in const [
                  ('all', 'All events'),
                  ('added_by_eno', 'Added by ENO'),
                  ('updated_by_eno', 'Updated by ENO'),
                  ('ops', 'Sync log'),
                ])
                  ChoiceChip(
                    label: Text(entry.$2),
                    selected: _filter == entry.$1,
                    onSelected: (_) => setState(() => _filter = entry.$1),
                  ),
              ],
            ),
            const SizedBox(height: 12),

            if (_loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_filter == 'ops') ...[
              if (_operations.isEmpty)
                const Text('No ENO calendar operations recorded yet.')
              else
                for (final op in _operations)
                  Card(
                    child: ListTile(
                      leading: Icon(
                        op['verified'] == true
                            ? Icons.check_circle_outline
                            : Icons.error_outline,
                        color: op['verified'] == true ? _kForest : Colors.red,
                      ),
                      title: Text(
                        '${(op['operationType'] ?? '').toString().toUpperCase()} · ${op['title'] ?? ''}',
                      ),
                      subtitle: Text(
                        'Status: ${op['status']} · Sync: ${op['syncStatus']}${op['errorMessage'] != null ? '\n${op['errorMessage']}' : ''}',
                      ),
                    ),
                  ),
            ] else if (_filteredEvents.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Text(
                  _message.isNotEmpty
                      ? _message
                      : 'No matching upcoming events.',
                ),
              )
            else
              for (final e in _filteredEvents)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    onTap: () => _openEventDetails(e),
                    leading: CircleAvatar(
                      backgroundColor: e['origin'] == 'added_by_eno'
                          ? _kGold.withValues(alpha: 0.35)
                          : _kSage,
                      child: const Icon(
                        Icons.event_outlined,
                        color: _kForest,
                        size: 20,
                      ),
                    ),
                    title: Text(
                      (e['title'] as String?) ?? '(Untitled)',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '${e['when'] ?? ''}\n${_originLabel((e['origin'] as String?) ?? '')}',
                    ),
                    isThreeLine: true,
                    trailing: const Icon(Icons.chevron_right),
                  ),
                ),
          ],
        ],
      ),
    );
  }
}

/// Privacy, personality, and Wellbeing metric settings for Android home-screen widgets.
class WidgetSettingsSheet extends StatefulWidget {
  const WidgetSettingsSheet({super.key});

  @override
  State<WidgetSettingsSheet> createState() => _WidgetSettingsSheetState();
}

class _WidgetSettingsSheetState extends State<WidgetSettingsSheet> {
  bool _loading = true;
  bool _genericOnly = false;
  bool _showEvents = true;
  bool _hideHealth = false;
  bool _hideEventTitles = false;
  int _intervalMins = 30;
  Set<String> _selectedMetrics = {'steps', 'sleep', 'heart_rate', 'activity'};

  static const _allMetrics = [
    ('steps', 'Steps today'),
    ('sleep', 'Sleep'),
    ('heart_rate', 'Latest HR'),
    ('resting_hr', 'Resting HR'),
    ('activity', 'Activity'),
    ('distance', 'Distance'),
    ('calories', 'Calories'),
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final raw = await _toolsChannel.invokeMapMethod<String, dynamic>(
        'getWidgetPreferences',
      );
      if (raw != null && mounted) {
        setState(() {
          _genericOnly = raw['genericMessagesOnly'] == true;
          _showEvents = raw['showUpcomingEvents'] != false;
          _hideHealth = raw['hideHealthStats'] == true;
          _hideEventTitles = raw['hideEventTitles'] == true;
          _intervalMins = (raw['updateIntervalMinutes'] as num?)?.toInt() ?? 30;
          final list = (raw['selectedMetrics'] as List?)
              ?.map((e) => e.toString())
              .toSet();
          if (list != null && list.isNotEmpty) _selectedMetrics = list;
        });
      }
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save() async {
    try {
      await _toolsChannel.invokeMethod<bool>('saveWidgetPreferences', {
        'genericMessagesOnly': _genericOnly,
        'showUpcomingEvents': _showEvents,
        'hideHealthStats': _hideHealth,
        'hideEventTitles': _hideEventTitles,
        'updateIntervalMinutes': _intervalMins,
        'selectedMetrics': _selectedMetrics.take(4).toList(),
      });
    } catch (_) {}
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: _loading
          ? const SizedBox(
              height: 160,
              child: Center(child: CircularProgressIndicator()),
            )
          : SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Home-Screen Widget Settings',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Generic messages only'),
                    subtitle: const Text(
                      'Disable personalized context in widget speech bubbles',
                    ),
                    value: _genericOnly,
                    onChanged: (v) => setState(() => _genericOnly = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Show upcoming calendar events'),
                    value: _showEvents,
                    onChanged: (v) => setState(() => _showEvents = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Hide event titles on widgets'),
                    subtitle: const Text(
                      'Show "Upcoming event" instead of the private title',
                    ),
                    value: _hideEventTitles,
                    onChanged: (v) => setState(() => _hideEventTitles = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Hide health statistics on Wellbeing widget'),
                    value: _hideHealth,
                    onChanged: (v) => setState(() => _hideHealth = v),
                  ),
                  DropdownButtonFormField<int>(
                    initialValue: _intervalMins,
                    decoration: const InputDecoration(
                      labelText: 'Widget refresh frequency',
                    ),
                    items: const [
                      DropdownMenuItem(value: 15, child: Text('Every 15 min')),
                      DropdownMenuItem(value: 30, child: Text('Every 30 min')),
                      DropdownMenuItem(value: 60, child: Text('Every hour')),
                      DropdownMenuItem(value: 120, child: Text('Every 2 hours')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _intervalMins = v);
                    },
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Wellbeing widget metrics (choose up to 4):',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final m in _allMetrics)
                        FilterChip(
                          label: Text(m.$2),
                          selected: _selectedMetrics.contains(m.$1),
                          onSelected: (sel) {
                            setState(() {
                              if (sel && _selectedMetrics.length < 4) {
                                _selectedMetrics.add(m.$1);
                              } else if (!sel && _selectedMetrics.length > 1) {
                                _selectedMetrics.remove(m.$1);
                              }
                            });
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton(
                          onPressed: _save,
                          child: const Text('Save & Refresh Widgets'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: () async {
                      await _toolsChannel.invokeMethod<bool>('clearHealthCache');
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Cleared cached health widget summary.',
                            ),
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.cleaning_services_outlined),
                    label: const Text('Clear cached health widget summary'),
                  ),
                ],
              ),
            ),
    );
  }
}
