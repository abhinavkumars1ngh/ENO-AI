import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _toolsChannel = MethodChannel('local.eno/android_tools');

Future<Map<String, Map<String, dynamic>>> _loadDetailedBleDays() async {
  try {
    final raw = await _toolsChannel.invokeMapMethod<String, dynamic>(
      'bleGetDetailedHistory',
    );
    if (raw == null) return const {};
    final out = <String, Map<String, dynamic>>{};
    raw.forEach((k, v) {
      if (v is Map) out[k] = Map<String, dynamic>.from(v);
    });
    return out;
  } catch (_) {
    return const {};
  }
}

List<DateTime> _last7Dates() {
  final today = DateTime.now();
  final base = DateTime(today.year, today.month, today.day);
  return List.generate(7, (i) => base.subtract(Duration(days: 6 - i)));
}

String _isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String _weekdayShort(DateTime d) {
  const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return names[d.weekday - 1];
}

String _monthDay(DateTime d) {
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${months[d.month - 1]} ${d.day}';
}

String _fmtHrMin(int mins) {
  final h = mins ~/ 60;
  final m = mins % 60;
  return '$h hr $m min';
}

/// Opens the detailed Sleep Report & Hypnogram popup sheet.
Future<void> showSleepDetailSheet(
  BuildContext context, {
  required Map<String, dynamic> summary,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _SleepDetailSheet(summary: summary),
  );
}

/// Opens the detailed Heart Rate Curve & Range popup sheet.
Future<void> showHeartRateDetailSheet(
  BuildContext context, {
  required Map<String, dynamic> summary,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _HeartRateDetailSheet(summary: summary),
  );
}

/// Opens the detailed Movement (Steps / Active Burn / Distance) popup sheet.
Future<void> showMovementDetailSheet(
  BuildContext context, {
  required Map<String, dynamic> summary,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _MovementDetailSheet(summary: summary),
  );
}

// ============================================================================
// 1. SLEEP REPORT & HYPNOGRAM DETAIL SHEET
// ============================================================================

class _SleepDetailSheet extends StatefulWidget {
  const _SleepDetailSheet({required this.summary});
  final Map<String, dynamic> summary;

  @override
  State<_SleepDetailSheet> createState() => _SleepDetailSheetState();
}

class _SleepDetailSheetState extends State<_SleepDetailSheet> {
  final _dates = _last7Dates();
  late int _selectedIdx = _dates.length - 1;
  Map<String, Map<String, dynamic>> _days = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final map = await _loadDetailedBleDays();
    if (!mounted) return;
    setState(() {
      _days = map;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final selectedDate = _dates[_selectedIdx];
    final dayKey = _isoDate(selectedDate);
    final dayData = _days[dayKey] ?? const <String, dynamic>{};

    final sleepMin = (dayData['sleepMinutes'] as int?) ?? 0;
    final deepMin = (dayData['deepMin'] as int?) ?? 0;
    final lightMin = (dayData['lightMin'] as int?) ?? 0;
    final remMin = (dayData['remMin'] as int?) ?? 0;
    final awakeMin = (dayData['awakeMin'] as int?) ?? 0;
    final timeInBedMin = (dayData['timeInBedMin'] as int?) ?? (sleepMin > 0 ? (sleepMin + awakeMin) : 0);
    final efficiency = (dayData['sleepEfficiency'] as int?) ??
        (timeInBedMin > 0 ? ((sleepMin * 100) / timeInBedMin).round() : 0);
    final score = (dayData['sleepScore'] as int?) ??
        (sleepMin > 0 ? ((sleepMin / 480.0).clamp(0.0, 1.0) * 90).round() : 0);
    final sleepStart = (dayData['sleepStart'] as String?) ?? '';
    final sleepWake = (dayData['sleepWake'] as String?) ?? '';
    final stagesRaw = (dayData['sleepStages'] as List?) ?? const [];
    final stages = stagesRaw
        .whereType<Map>()
        .map(
          (m) => (
            stage: '${m['stage'] ?? 'light'}',
            minutes: (m['minutes'] as int?) ?? 1,
          ),
        )
        .toList();

    const warmSand = Color(0xFFD9B282);
    final cardColor = isDark ? cs.surfaceContainer : Colors.white;
    final borderColor = cs.outlineVariant.withValues(alpha: 0.45);

    final totalSpan = (sleepMin + awakeMin).clamp(1, 10000);
    final awakePct = ((awakeMin * 100) / totalSpan).round();
    final remPct = ((remMin * 100) / totalSpan).round();
    final corePct = ((lightMin * 100) / totalSpan).round();
    final deepPct = ((deepMin * 100) / totalSpan).round();

    final moodNote = sleepMin == 0
        ? 'No sleep recorded for ${_monthDay(selectedDate)} yet.'
        : (score >= 80
            ? 'Good sleep, keep it up'
            : (score >= 60
                ? 'Steady rest — a consistent bedtime helps recovery'
                : 'Short rest — take today at an easy pace'));

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.88,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Date pill header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: warmSand.withValues(alpha: isDark ? 0.2 : 0.22),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      _monthDay(selectedDate),
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // 7-day mini progress ring strip
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (int i = 0; i < _dates.length; i++)
                    _miniRingDay(
                      context,
                      date: _dates[i],
                      selected: i == _selectedIdx,
                      progress:
                          (((_days[_isoDate(_dates[i])]?['sleepMinutes'] as int?) ?? 0) /
                                  480.0)
                              .clamp(0.0, 1.0),
                      ringColor: warmSand,
                      onTap: () => setState(() => _selectedIdx = i),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                )
              else ...[
                // Sleep Report Card
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: cardColor,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: borderColor, width: 0.8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Sleep Report',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          SizedBox(
                            width: 82,
                            height: 82,
                            child: CustomPaint(
                              painter: _DoubleRingPainter(
                                outerProgress: (score / 100.0).clamp(0.0, 1.0),
                                innerProgress: (efficiency / 100.0).clamp(0.0, 1.0),
                                outerColor: warmSand,
                                innerColor: warmSand.withValues(alpha: 0.55),
                                trackColor: cs.onSurface.withValues(alpha: 0.08),
                              ),
                              child: Center(
                                child: Text(
                                  sleepMin > 0 ? '$score' : '—',
                                  style: Theme.of(context).textTheme.titleLarge
                                      ?.copyWith(
                                        fontWeight: FontWeight.w800,
                                        color: warmSand,
                                      ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 18),
                          Expanded(
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: _statBlock(
                                        context,
                                        'Sleep Score',
                                        sleepMin > 0 ? '$score' : '—',
                                        valueColor: warmSand,
                                      ),
                                    ),
                                    Expanded(
                                      child: _statBlock(
                                        context,
                                        'Efficiency',
                                        sleepMin > 0 ? '$efficiency%' : '—',
                                        valueColor: warmSand,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  children: [
                                    Expanded(
                                      child: _statBlock(
                                        context,
                                        'Sleep Duration',
                                        sleepMin > 0
                                            ? '${sleepMin ~/ 60}h ${sleepMin % 60}m'
                                            : 'No data',
                                      ),
                                    ),
                                    Expanded(
                                      child: _statBlock(
                                        context,
                                        'Time in Bed',
                                        timeInBedMin > 0
                                            ? '${timeInBedMin ~/ 60}h ${timeInBedMin % 60}m'
                                            : '—',
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                // Calm feedback banner
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  decoration: BoxDecoration(
                    color: cardColor,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: borderColor, width: 0.8),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          moodNote,
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: warmSand.withValues(alpha: 0.22),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          sleepMin >= 420
                              ? Icons.sentiment_satisfied_rounded
                              : Icons.bedtime_rounded,
                          color: warmSand,
                          size: 20,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                // Sleep Stages Hypnogram Card
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: cardColor,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: borderColor, width: 0.8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Sleep Stages',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 14),
                      if (stages.isNotEmpty) ...[
                        // Stage Legend + Stepped Hypnogram with Left Y-Axis Labels
                        SizedBox(
                          height: 156,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: 44,
                                height: 156,
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    for (final lbl in const ['Awake', 'REM', 'Core', 'Deep'])
                                      Text(
                                        lbl,
                                        style: Theme.of(context).textTheme.labelSmall
                                            ?.copyWith(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w600,
                                              color: cs.onSurfaceVariant,
                                            ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: SizedBox(
                                  height: 156,
                                  child: CustomPaint(
                                    painter: _SleepHypnogramPainter(
                                      stages: stages,
                                      gridColor: cs.outlineVariant.withValues(alpha: 0.35),
                                      awakeColor: const Color(0xFFE89A78),
                                      remColor: const Color(0xFF8DA2E8),
                                      lightColor: const Color(0xFF6FB596),
                                      deepColor: const Color(0xFF4B6FA8),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                        Padding(
                          padding: const EdgeInsets.only(left: 50),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                sleepStart.isNotEmpty ? 'Sleep $sleepStart' : 'Sleep start',
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(color: cs.onSurfaceVariant),
                              ),
                              Text(
                                sleepWake.isNotEmpty ? 'Wake $sleepWake' : 'Wake up',
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(color: cs.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        // Sleek proportional stage composition bar
                        if (deepMin + lightMin + remMin + awakeMin > 0) ...[
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: SizedBox(
                              height: 8,
                              child: Row(
                                children: [
                                  if (deepMin > 0)
                                    Expanded(
                                      flex: deepMin,
                                      child: Container(color: const Color(0xFF4B6FA8)),
                                    ),
                                  if (lightMin > 0)
                                    Expanded(
                                      flex: lightMin,
                                      child: Container(color: const Color(0xFF6FB596)),
                                    ),
                                  if (remMin > 0)
                                    Expanded(
                                      flex: remMin,
                                      child: Container(color: const Color(0xFF8DA2E8)),
                                    ),
                                  if (awakeMin > 0)
                                    Expanded(
                                      flex: awakeMin,
                                      child: Container(color: const Color(0xFFE89A78)),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],
                      ] else ...[
                        Text(
                          'Connect your Mi Band and sync history to see your minute-by-minute sleep hypnogram.',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      // 2x2 Stage Breakdown with matching palette swatches
                      Row(
                        children: [
                          Expanded(
                            child: _stageBreakdownCell(
                              context,
                              'Awake $awakePct%',
                              _fmtHrMin(awakeMin),
                              const Color(0xFFE89A78),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _stageBreakdownCell(
                              context,
                              'REM $remPct%',
                              _fmtHrMin(remMin),
                              const Color(0xFF8DA2E8),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _stageBreakdownCell(
                              context,
                              'Core $corePct%',
                              _fmtHrMin(lightMin),
                              const Color(0xFF6FB596),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _stageBreakdownCell(
                              context,
                              'Deep $deepPct%',
                              _fmtHrMin(deepMin),
                              const Color(0xFF4B6FA8),
                            ),
                          ),
                        ],
                      ),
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

// ============================================================================
// 2. HEART RATE CURVE & RANGE DETAIL SHEET
// ============================================================================

class _HeartRateDetailSheet extends StatefulWidget {
  const _HeartRateDetailSheet({required this.summary});
  final Map<String, dynamic> summary;

  @override
  State<_HeartRateDetailSheet> createState() => _HeartRateDetailSheetState();
}

class _HeartRateDetailSheetState extends State<_HeartRateDetailSheet> {
  final _dates = _last7Dates();
  late int _selectedIdx = _dates.length - 1;
  Map<String, Map<String, dynamic>> _days = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final map = await _loadDetailedBleDays();
    if (!mounted) return;
    setState(() {
      _days = map;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final selectedDate = _dates[_selectedIdx];
    final dayKey = _isoDate(selectedDate);
    final dayData = _days[dayKey] ?? const <String, dynamic>{};
    final isToday = _selectedIdx == _dates.length - 1;

    final liveBpm = isToday ? (widget.summary['heartRateBpm'] as int?) : null;
    final hrAvg = (dayData['heartRateAvg'] as int?) ??
        (isToday ? (widget.summary['heartRateAvg'] as int?) : null);
    final hrMin = (dayData['heartRateMin'] as int?) ??
        (isToday ? (widget.summary['heartRateMin'] as int?) : null);
    final hrMax = (dayData['heartRateMax'] as int?) ??
        (isToday ? (widget.summary['heartRateMax'] as int?) : null);

    final hourlyRaw = (dayData['hrHourly'] as List?) ?? const [];
    final hourly = hourlyRaw
        .whereType<Map>()
        .map(
          (m) => (
            hour: (m['hour'] as int?) ?? 0,
            avg: (m['avg'] as int?) ?? 0,
          ),
        )
        .where((p) => p.avg > 0)
        .toList();

    const accent = Color(0xFFE07A6A);
    final cardColor = isDark ? cs.surfaceContainer : Colors.white;
    final borderColor = cs.outlineVariant.withValues(alpha: 0.45);
    final headlineBpm = liveBpm ?? hrAvg;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.86,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'Heart Rate · ${_monthDay(selectedDate)}',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (int i = 0; i < _dates.length; i++)
                    _miniRingDay(
                      context,
                      date: _dates[i],
                      selected: i == _selectedIdx,
                      progress:
                          (_days[_isoDate(_dates[i])]?['heartRateAvg'] != null)
                              ? 1.0
                              : 0.0,
                      ringColor: accent,
                      onTap: () => setState(() => _selectedIdx = i),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                )
              else ...[
                // Hero BPM + Hourly Curve
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: cardColor,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: borderColor, width: 0.8),
                  ),
                  child: Column(
                    children: [
                      Text(
                        liveBpm != null ? 'Live Heart Rate' : 'Daily Average',
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(
                            headlineBpm != null ? '$headlineBpm' : '—',
                            style: Theme.of(context).textTheme.displaySmall
                                ?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'BPM',
                            style: Theme.of(context).textTheme.titleSmall
                                ?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      if (hourly.length >= 2) ...[
                        SizedBox(
                          height: 132,
                          width: double.infinity,
                          child: CustomPaint(
                            painter: _HrCurvePainter(
                              points: hourly,
                              lineColor: accent,
                              gridColor: cs.outlineVariant.withValues(alpha: 0.3),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '00:00',
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(color: cs.onSurfaceVariant),
                            ),
                            Text(
                              '12:00',
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(color: cs.onSurfaceVariant),
                            ),
                            Text(
                              '23:00',
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(color: cs.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ] else
                        Text(
                          'Hourly heart rate curve will appear after your band syncs day history.',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: borderColor, width: 0.8),
                        ),
                        child: _statBlock(
                          context,
                          'Range',
                          (hrMin != null && hrMax != null)
                              ? '$hrMin–$hrMax bpm'
                              : '—',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: borderColor, width: 0.8),
                        ),
                        child: _statBlock(
                          context,
                          'Daily Avg',
                          hrAvg != null ? '$hrAvg bpm' : '—',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// 3. MOVEMENT (STEPS / ACTIVE BURN / DISTANCE) DETAIL SHEET
// ============================================================================

class _MovementDetailSheet extends StatefulWidget {
  const _MovementDetailSheet({required this.summary});
  final Map<String, dynamic> summary;

  @override
  State<_MovementDetailSheet> createState() => _MovementDetailSheetState();
}

class _MovementDetailSheetState extends State<_MovementDetailSheet> {
  final _dates = _last7Dates();
  late int _selectedIdx = _dates.length - 1;
  Map<String, Map<String, dynamic>> _days = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final map = await _loadDetailedBleDays();
    if (!mounted) return;
    setState(() {
      _days = map;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final selectedDate = _dates[_selectedIdx];
    final dayKey = _isoDate(selectedDate);
    final isToday = _selectedIdx == _dates.length - 1;
    final dayData = _days[dayKey] ?? const <String, dynamic>{};

    final steps = (dayData['steps'] as int?) ??
        (isToday ? ((widget.summary['steps'] as int?) ?? 0) : 0);
    final activeCal = isToday
        ? ((widget.summary['activeCalories'] as int?) ??
            (widget.summary['calories'] as int?) ??
            0)
        : (steps * 0.04).round();
    final distanceKm = isToday
        ? ((widget.summary['distanceKm'] as num?)?.toDouble() ?? 0.0)
        : double.parse((steps * 0.00072).toStringAsFixed(2));

    final maxSteps = _dates.fold<int>(1, (prev, d) {
      final s = (_days[_isoDate(d)]?['steps'] as int?) ?? 0;
      return s > prev ? s : prev;
    });

    const accent = Color(0xFF4F9D7A);
    final cardColor = isDark ? cs.surfaceContainer : Colors.white;
    final borderColor = cs.outlineVariant.withValues(alpha: 0.45);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.86,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'Activity · ${_monthDay(selectedDate)}',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                )
              else ...[
                // Rounded Pill Bar Chart with floating callout on selected day
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
                  decoration: BoxDecoration(
                    color: cardColor,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: borderColor, width: 0.8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Walking Steps',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 14),
                      SizedBox(
                        height: 150,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            for (int i = 0; i < _dates.length; i++)
                              Builder(
                                builder: (_) {
                                  final d = _dates[i];
                                  final s = (_days[_isoDate(d)]?['steps'] as int?) ??
                                      (i == _dates.length - 1
                                          ? ((widget.summary['steps'] as int?) ?? 0)
                                          : 0);
                                  final sel = i == _selectedIdx;
                                  final barH = maxSteps > 0
                                      ? ((s / maxSteps).clamp(0.0, 1.0) * 92.0)
                                          .clamp(8.0, 92.0)
                                      : 8.0;
                                  return GestureDetector(
                                    onTap: () => setState(() => _selectedIdx = i),
                                    child: Column(
                                      mainAxisAlignment: MainAxisAlignment.end,
                                      children: [
                                        if (sel)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 3,
                                            ),
                                            margin: const EdgeInsets.only(bottom: 6),
                                            decoration: BoxDecoration(
                                              color: isDark ? Colors.white : Colors.black87,
                                              borderRadius: BorderRadius.circular(10),
                                            ),
                                            child: Text(
                                              '$s',
                                              style: TextStyle(
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w700,
                                                color: isDark ? Colors.black : Colors.white,
                                              ),
                                            ),
                                          ),
                                        Container(
                                          width: 30,
                                          height: s > 0 ? barH : 8,
                                          decoration: BoxDecoration(
                                            color: sel
                                                ? const Color(0xFFE5984E)
                                                : (s > 0
                                                    ? accent.withValues(alpha: 0.85)
                                                    : cs.outlineVariant.withValues(alpha: 0.35)),
                                            borderRadius: BorderRadius.circular(12),
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          _weekdayShort(d),
                                          style: Theme.of(context).textTheme.labelSmall
                                              ?.copyWith(
                                                fontWeight: sel
                                                    ? FontWeight.w700
                                                    : FontWeight.w500,
                                                color: sel
                                                    ? cs.onSurface
                                                    : cs.onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: borderColor, width: 0.8),
                        ),
                        child: _statBlock(context, 'Steps', '$steps'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: borderColor, width: 0.8),
                        ),
                        child: _statBlock(context, 'Active Burn', '$activeCal kcal'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: borderColor, width: 0.8),
                        ),
                        child: _statBlock(context, 'Distance', '$distanceKm km'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: borderColor, width: 0.8),
                        ),
                        child: _statBlock(
                          context,
                          'Daily Goal',
                          '${((steps / 10000.0).clamp(0.0, 1.0) * 100).round()}%',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// SHARED MINI RING, STAT BLOCK & CUSTOM PAINTERS
// ============================================================================

Widget _miniRingDay(
  BuildContext context, {
  required DateTime date,
  required bool selected,
  required double progress,
  required Color ringColor,
  required VoidCallback onTap,
}) {
  final cs = Theme.of(context).colorScheme;
  return GestureDetector(
    onTap: onTap,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _weekdayShort(date),
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            fontSize: 10.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? cs.onSurface : cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        SizedBox(
          width: 30,
          height: 30,
          child: CustomPaint(
            painter: _DoubleRingPainter(
              outerProgress: progress,
              innerProgress: progress * 0.85,
              outerColor: ringColor,
              innerColor: ringColor.withValues(alpha: 0.45),
              trackColor: cs.onSurface.withValues(alpha: 0.08),
              strokeWidth: 3.0,
            ),
          ),
        ),
        const SizedBox(height: 5),
        Container(
          width: 20,
          height: 20,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? ringColor : Colors.transparent,
            shape: BoxShape.circle,
          ),
          child: Text(
            '${date.day}',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: selected ? Colors.white : cs.onSurfaceVariant,
            ),
          ),
        ),
      ],
    ),
  );
}

Widget _statBlock(
  BuildContext context,
  String label,
  String value, {
  Color? valueColor,
}) {
  final cs = Theme.of(context).colorScheme;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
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
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w800,
          color: valueColor,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    ],
  );
}

Widget _stageBreakdownCell(
  BuildContext context,
  String label,
  String duration,
  Color swatch,
) {
  final cs = Theme.of(context).colorScheme;
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Container(
        width: 3,
        height: 34,
        margin: const EdgeInsets.only(top: 2, right: 8),
        decoration: BoxDecoration(
          color: swatch,
          borderRadius: BorderRadius.circular(3),
        ),
      ),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: Theme.of(
                context,
              ).textTheme.labelSmall?.copyWith(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 2),
            Text(
              duration,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

class _DoubleRingPainter extends CustomPainter {
  const _DoubleRingPainter({
    required this.outerProgress,
    required this.innerProgress,
    required this.outerColor,
    required this.innerColor,
    required this.trackColor,
    this.strokeWidth = 6.5,
  });

  final double outerProgress;
  final double innerProgress;
  final Color outerColor;
  final Color innerColor;
  final Color trackColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outerR = size.width / 2 - strokeWidth / 2;
    final innerR = outerR - strokeWidth - 2.5;

    for (final (r, p, c) in [
      (outerR, outerProgress, outerColor),
      (innerR, innerProgress, innerColor),
    ]) {
      if (r <= 0) continue;
      final rect = Rect.fromCircle(center: center, radius: r);
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..color = trackColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth,
      );
      final sweep = p.clamp(0.0, 1.0) * 2 * math.pi;
      if (sweep > 0.01) {
        canvas.drawArc(
          rect,
          -math.pi / 2,
          sweep,
          false,
          Paint()
            ..color = c
            ..style = PaintingStyle.stroke
            ..strokeWidth = strokeWidth
            ..strokeCap = StrokeCap.round,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DoubleRingPainter old) =>
      old.outerProgress != outerProgress || old.innerProgress != innerProgress;
}

class _SleepHypnogramPainter extends CustomPainter {
  const _SleepHypnogramPainter({
    required this.stages,
    required this.gridColor,
    required this.awakeColor,
    required this.remColor,
    required this.lightColor,
    required this.deepColor,
  });

  final List<({String stage, int minutes})> stages;
  final Color gridColor;
  final Color awakeColor;
  final Color remColor;
  final Color lightColor;
  final Color deepColor;

  int _rowFor(String s) {
    switch (s) {
      case 'awake':
        return 0;
      case 'rem':
        return 1;
      case 'light':
        return 2;
      case 'deep':
        return 3;
      default:
        return 2;
    }
  }

  Color _colorFor(String s) {
    switch (s) {
      case 'awake':
        return awakeColor;
      case 'rem':
        return remColor;
      case 'deep':
        return deepColor;
      default:
        return lightColor;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final totalMin = stages.fold<int>(0, (sum, e) => sum + e.minutes);
    if (totalMin <= 0) return;

    final rowH = size.height / 4.0;

    // Subtle alternating lane background tints for visual depth
    for (int r = 0; r < 4; r++) {
      if (r.isOdd) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(0, r * rowH + 2, size.width, rowH - 4),
            const Radius.circular(6),
          ),
          Paint()..color = gridColor.withValues(alpha: 0.14),
        );
      }
    }

    // Dotted horizontal dividers between stage lanes
    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.55)
      ..strokeWidth = 0.8;
    for (int r = 1; r < 4; r++) {
      final y = r * rowH;
      double dx = 0;
      while (dx < size.width) {
        canvas.drawLine(Offset(dx, y), Offset(math.min(dx + 4, size.width), y), gridPaint);
        dx += 8;
      }
    }

    double x = 0;
    double? prevCenterY;
    Color? prevColor;

    for (final seg in stages) {
      final w = (seg.minutes / totalMin) * size.width;
      final row = _rowFor(seg.stage);
      final color = _colorFor(seg.stage);
      final top = row * rowH + 6;
      final h = rowH - 12;
      final centerY = top + h / 2;

      if (prevCenterY != null &&
          prevColor != null &&
          (prevCenterY - centerY).abs() > 0.5) {
        final connPaint = Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [prevColor.withValues(alpha: 0.55), color.withValues(alpha: 0.55)],
          ).createShader(
            Rect.fromPoints(Offset(x, prevCenterY), Offset(x, centerY)),
          )
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(Offset(x, prevCenterY), Offset(x, centerY), connPaint);
      }

      final blockRect = Rect.fromLTWH(x, top, math.max(w, 3.0), h);
      final rrect = RRect.fromRectAndRadius(blockRect, const Radius.circular(6));
      final fillPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color, color.withValues(alpha: 0.78)],
        ).createShader(blockRect);
      canvas.drawRRect(rrect, fillPaint);

      x += w;
      prevCenterY = centerY;
      prevColor = color;
    }
  }

  @override
  bool shouldRepaint(covariant _SleepHypnogramPainter old) =>
      old.stages != stages;
}

class _HrCurvePainter extends CustomPainter {
  const _HrCurvePainter({
    required this.points,
    required this.lineColor,
    required this.gridColor,
  });

  final List<({int hour, int avg})> points;
  final Color lineColor;
  final Color gridColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    final minHr = (points.map((e) => e.avg).reduce(math.min) - 8).clamp(35, 180);
    final maxHr = (points.map((e) => e.avg).reduce(math.max) + 8).clamp(minHr + 10, 220);

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 0.7;
    for (int i = 1; i <= 3; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final linePath = Path();
    final fillPath = Path();
    for (int i = 0; i < points.length; i++) {
      final p = points[i];
      final x = (p.hour / 23.0) * size.width;
      final norm = (p.avg - minHr) / (maxHr - minHr);
      final y = size.height - norm.clamp(0.0, 1.0) * (size.height - 16) - 8;
      if (i == 0) {
        linePath.moveTo(x, y);
        fillPath.moveTo(x, size.height);
        fillPath.lineTo(x, y);
      } else {
        linePath.lineTo(x, y);
        fillPath.lineTo(x, y);
      }
      if (i == points.length - 1) {
        fillPath.lineTo(x, size.height);
        fillPath.close();
      }
    }

    canvas.drawPath(
      fillPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            lineColor.withValues(alpha: 0.28),
            lineColor.withValues(alpha: 0.02),
          ],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height)),
    );
    canvas.drawPath(
      linePath,
      Paint()
        ..color = lineColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _HrCurvePainter old) => old.points != points;
}
