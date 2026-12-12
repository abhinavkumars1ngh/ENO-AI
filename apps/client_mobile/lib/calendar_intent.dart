import 'package:flutter/services.dart';

const _toolsChannel = MethodChannel('local.eno/android_tools');

enum CalendarIntentKind { create, update, delete, none }

class ParsedCalendarRequest {
  const ParsedCalendarRequest({
    required this.kind,
    required this.title,
    this.start,
    this.end,
    this.allDay = false,
    this.reminderMinutes,
    this.defaultDurationUsed = false,
  });

  final CalendarIntentKind kind;
  final String title;
  final DateTime? start;
  final DateTime? end;
  final bool allDay;
  final int? reminderMinutes;
  final bool defaultDurationUsed;
}

final _createPattern = RegExp(
  r'^\s*(?:(?:hey\s+eno|eno)[,\s]+)?(?:please\s+|can you\s+|could you\s+)?(?:schedule|create|add|book|set up|put|remind me to)\s+(.+)',
  caseSensitive: false,
);

final _updatePattern = RegExp(
  r'^\s*(?:(?:hey\s+eno|eno)[,\s]+)?(?:please\s+|can you\s+|could you\s+)?(?:move|reschedule|shift|postpone|change|update)\s+(.+)',
  caseSensitive: false,
);

final _deletePattern = RegExp(
  r'^\s*(?:(?:hey\s+eno|eno)[,\s]+)?(?:please\s+|can you\s+|could you\s+)?(?:cancel|delete|remove)\s+(?:my\s+|the\s+)?(.+)',
  caseSensitive: false,
);

final _calendarKeyword = RegExp(
  r"\b(?:meeting|appointment|event|calendar|reminder|call|sync|standup|session|dinner|lunch|flight|dentist|doctor|tomorrow|today|monday|tuesday|wednesday|thursday|friday|saturday|sunday|\d{1,2}(?::\d{2})?\s*(?:a\.?\s*m\.?|p\.?\s*m\.?|o'?clock))\b",
  caseSensitive: false,
);

/// Deterministic local-timezone natural-language parser for calendar mutations.
/// Returns [CalendarIntentKind.none] when the utterance is not a calendar mutation.
ParsedCalendarRequest parseCalendarMutation(String raw, {DateTime? now}) {
  final clock = now ?? DateTime.now();
  final text = raw.trim();
  if (text.isEmpty) {
    return const ParsedCalendarRequest(kind: CalendarIntentKind.none, title: '');
  }

  final delMatch = _deletePattern.firstMatch(text);
  if (delMatch != null && _calendarKeyword.hasMatch(text)) {
    final target = _cleanTitle(delMatch.group(1) ?? '');
    return ParsedCalendarRequest(kind: CalendarIntentKind.delete, title: target);
  }

  final updMatch = _updatePattern.firstMatch(text);
  if (updMatch != null && _calendarKeyword.hasMatch(text)) {
    final body = updMatch.group(1) ?? '';
    final (start, end, allDay, defaultDur) = _extractDateTime(body, clock);
    final reminder = _extractReminderMinutes(body);
    final target = _cleanTitle(body);
    return ParsedCalendarRequest(
      kind: CalendarIntentKind.update,
      title: target,
      start: start,
      end: end,
      allDay: allDay,
      reminderMinutes: reminder,
      defaultDurationUsed: defaultDur,
    );
  }

  final createMatch = _createPattern.firstMatch(text);
  if (createMatch != null &&
      (_calendarKeyword.hasMatch(text) ||
          text.toLowerCase().contains('remind me to'))) {
    final body = createMatch.group(1) ?? '';
    final (start, end, allDay, defaultDur) = _extractDateTime(body, clock);
    final reminder = _extractReminderMinutes(body);
    final title = _cleanTitle(body);
    return ParsedCalendarRequest(
      kind: CalendarIntentKind.create,
      title: title.isEmpty ? 'ENO Event' : title,
      start: start,
      end: end,
      allDay: allDay,
      reminderMinutes: reminder,
      defaultDurationUsed: defaultDur,
    );
  }

  return const ParsedCalendarRequest(kind: CalendarIntentKind.none, title: '');
}

int? _extractReminderMinutes(String text) {
  final m = RegExp(
    r'(\d+)\s*(?:min|mins|minute|minutes)\s*(?:before|prior)',
    caseSensitive: false,
  ).firstMatch(text);
  if (m != null) return int.tryParse(m.group(1) ?? '');
  if (RegExp(r'\b1\s*hour\s*before\b', caseSensitive: false).hasMatch(text)) {
    return 60;
  }
  return null;
}

(DateTime, DateTime, bool, bool) _extractDateTime(String text, DateTime now) {
  final lower = text.toLowerCase();
  var day = DateTime(now.year, now.month, now.day);

  if (lower.contains('tomorrow')) {
    day = day.add(const Duration(days: 1));
  } else {
    const weekdays = {
      'monday': DateTime.monday,
      'tuesday': DateTime.tuesday,
      'wednesday': DateTime.wednesday,
      'thursday': DateTime.thursday,
      'friday': DateTime.friday,
      'saturday': DateTime.saturday,
      'sunday': DateTime.sunday,
    };
    for (final entry in weekdays.entries) {
      if (RegExp('\\b${entry.key}\\b').hasMatch(lower)) {
        var delta = (entry.value - now.weekday) % 7;
        if (delta <= 0) delta += 7;
        day = day.add(Duration(days: delta));
        break;
      }
    }
  }

  int hour = now.hour + 1;
  int minute = 0;
  bool explicitTime = false;

  final timeMatch = RegExp(
    r"(?:\b(?:at|for|from|around)\s+)?\b(\d{1,2})(?::(\d{2}))?\s*(a\.?\s*m\.?|p\.?\s*m\.?)(?=\s|$|[.,!?])",
    caseSensitive: false,
  ).firstMatch(lower);
  if (timeMatch != null) {
    var h = int.parse(timeMatch.group(1)!);
    final m = int.tryParse(timeMatch.group(2) ?? '0') ?? 0;
    final mer = timeMatch.group(3)!.replaceAll(RegExp(r'[\s.]'), '').toLowerCase();
    if (mer == 'pm' && h < 12) h += 12;
    if (mer == 'am' && h == 12) h = 0;
    hour = h;
    minute = m;
    explicitTime = true;
  } else if (lower.contains('morning')) {
    hour = 9;
    explicitTime = true;
  } else if (lower.contains('afternoon')) {
    hour = 14;
    explicitTime = true;
  } else if (lower.contains('evening')) {
    hour = 18;
    explicitTime = true;
  }

  final allDay = !explicitTime && lower.contains('all day');
  final start = allDay
      ? DateTime(day.year, day.month, day.day)
      : DateTime(day.year, day.month, day.day, hour, minute);

  int durationMins = 60;
  bool defaultDur = true;
  final durHour = RegExp(
    r'for\s+(?:an|1|(\d+))\s*hours?',
    caseSensitive: false,
  ).firstMatch(lower);
  final durMin = RegExp(
    r'for\s+(\d+)\s*(?:min|mins|minutes?)',
    caseSensitive: false,
  ).firstMatch(lower);
  if (durHour != null) {
    durationMins = (int.tryParse(durHour.group(1) ?? '1') ?? 1) * 60;
    defaultDur = false;
  } else if (durMin != null) {
    durationMins = int.tryParse(durMin.group(1) ?? '30') ?? 30;
    defaultDur = false;
  } else {
    durationMins = 30;
    defaultDur = true;
  }

  final end = allDay
      ? start.add(const Duration(days: 1))
      : start.add(Duration(minutes: durationMins));
  return (start, end, allDay, defaultDur);
}

String _cleanTitle(String raw) {
  // If user explicitly named the event ("called X", "titled X", "named X"),
  // preserve words like "Morning" inside the explicit title.
  final named = RegExp(
    r'\b(?:called|titled|named)\s+(.+)$',
    caseSensitive: false,
  ).firstMatch(raw);
  if (named != null) {
    return named
        .group(1)!
        .replaceAll(
          RegExp(
            r'\b(?:on|to|in)\s+(?:my\s+|the\s+)?(?:google\s+)?calendar\b',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(
            r"(?:\b(?:at|for|from|around)\s+)?\b\d{1,2}(?::\d{2})?\s*(?:a\.?\s*m\.?|p\.?\s*m\.?|o'?clock)(?=\s|$|[.,!?])",
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
  var s = raw
      .replaceAll(
        RegExp(
          r'\b(?:on|to|in)\s+(?:my\s+|the\s+)?(?:google\s+)?calendar\b',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(
          r'\b(?:tomorrow|today|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(
          r"(?:\b(?:at|for|from|around)\s+)?\b\d{1,2}(?::\d{2})?\s*(?:a\.?\s*m\.?|p\.?\s*m\.?|o'?clock)(?=\s|$|[.,!?])",
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(
          r'\bfor\s+(?:an|\d+)\s*(?:hours?|mins?|minutes?)\b',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(r'\b(?:morning|afternoon|evening|all day)\b', caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp(
          r'^(?:a|an|my|the)\s+(?:calendar\s+)?(?:event|reminder)?\s*',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(r'^(?:event|reminder)\s+(?:for|about|called|named|titled)?\s*', caseSensitive: false),
        '',
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  while (s.endsWith(' to') ||
      s.endsWith(' on') ||
      s.endsWith(' at') ||
      s.endsWith(' for')) {
    s = s.replaceFirst(RegExp(r'\s+(?:to|on|at|for)$', caseSensitive: false), '').trim();
  }
  final low = s.toLowerCase();
  if (low == 'event' || low == 'reminder' || low == 'for' || low == 'at') {
    return '';
  }
  return s;
}

/// Truthfully formats a structured native CalendarOperationResult so ENO never
/// hallucinates a successful calendar mutation.
String formatTruthfulCalendarResult(
  Map<String, dynamic> result, {
  bool defaultDurationUsed = false,
}) {
  final verified = result['verified'] == true;
  final opType = (result['operationType'] as String?) ?? 'create';
  final title = (result['title'] as String?) ?? 'event';
  final syncStatus = (result['syncStatus'] as String?) ?? 'failed';
  final calName = (result['calendarName'] as String?) ?? '';
  final account = (result['accountName'] as String?) ?? '';
  final err = (result['errorMessage'] as String?) ?? 'The calendar operation did not complete.';

  if (!verified) {
    return "I couldn't $opType '$title' — $err";
  }

  final durNote = (opType == 'create' && defaultDurationUsed)
      ? ' (using the default 30-minute duration)'
      : '';
  final target = account.isNotEmpty ? account : calName;

  if (opType == 'delete') {
    return "I've removed '$title' from your calendar on this device. Google synchronization is pending.";
  }
  if (opType == 'update') {
    if (syncStatus == 'google_synced') {
      return "I've updated '$title' in Google Calendar.";
    }
    return "I've updated '$title' on your device calendar. Google synchronization is still pending.";
  }

  // Create
  if (syncStatus == 'google_synced') {
    return "I've added '$title' to Google Calendar ($target)$durNote.";
  }
  if (syncStatus == 'pending_google_sync') {
    return "I've added '$title' to your Google Calendar ($target) on this device$durNote. Google cloud synchronization is still pending.";
  }
  return "I've added '$title' to your device calendar ($calName)$durNote. Select a Google account in Planner to sync with Google Calendar.";
}

/// Executes a real, verified Android calendar mutation when [utterance] is a
/// calendar create/update/delete request. Returns null if not a calendar mutation.
Future<String?> tryExecuteAndroidCalendarMutation(String utterance) async {
  final parsed = parseCalendarMutation(utterance);
  if (parsed.kind == CalendarIntentKind.none) return null;

  final opId =
      '${parsed.kind.name}-${utterance.trim().toLowerCase().hashCode}-${DateTime.now().millisecondsSinceEpoch ~/ 60000}';

  try {
    if (parsed.kind == CalendarIntentKind.create) {
      final res = await _toolsChannel.invokeMapMethod<String, dynamic>(
        'createCalendarEvent',
        {
          'operationId': opId,
          'title': parsed.title,
          'startMillis': parsed.start!.millisecondsSinceEpoch,
          'endMillis': parsed.end!.millisecondsSinceEpoch,
          'allDay': parsed.allDay,
          'reminderMinutes': parsed.reminderMinutes ?? 15,
        },
      );
      if (res == null) {
        return "I couldn't reach Android Calendar to create '${parsed.title}'.";
      }
      return formatTruthfulCalendarResult(
        res,
        defaultDurationUsed: parsed.defaultDurationUsed,
      );
    }

    // For update/delete, look up real upcoming events and find a reliable match.
    final listRes = await _toolsChannel.invokeMapMethod<String, dynamic>(
      'getCalendarEvents',
    );
    if (listRes == null || listRes['granted'] != true) {
      return "I couldn't access your calendar because Calendar permission hasn't been granted yet.";
    }
    final events = ((listRes['events'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final needle = parsed.title.toLowerCase();
    final matches = events.where((e) {
      final t = ((e['title'] as String?) ?? '').toLowerCase();
      return needle.isNotEmpty && (t.contains(needle) || needle.contains(t));
    }).toList();

    if (matches.isEmpty) {
      return "I couldn't find an upcoming event matching '${parsed.title}'. Open Planner to check the exact title.";
    }
    if (matches.length > 1) {
      final sample = matches.take(3).map((e) => "'${e['title']}' (${e['when']})").join(', ');
      return "I found multiple matching events: $sample. Which one should I change?";
    }

    final target = matches.first;
    final eventId = (target['eventId'] as num?)?.toInt() ?? -1;
    if (parsed.kind == CalendarIntentKind.delete) {
      final res = await _toolsChannel.invokeMapMethod<String, dynamic>(
        'deleteCalendarEvent',
        {'operationId': opId, 'eventId': eventId},
      );
      if (res == null) return "I couldn't delete '${target['title']}'.";
      res['title'] = target['title'];
      return formatTruthfulCalendarResult(res);
    }

    final res = await _toolsChannel.invokeMapMethod<String, dynamic>(
      'updateCalendarEvent',
      {
        'operationId': opId,
        'eventId': eventId,
        'startMillis': parsed.start?.millisecondsSinceEpoch,
        'endMillis': parsed.end?.millisecondsSinceEpoch,
        'reminderMinutes': parsed.reminderMinutes,
      },
    );
    if (res == null) return "I couldn't update '${target['title']}'.";
    return formatTruthfulCalendarResult(res);
  } catch (_) {
    return "I couldn't complete the calendar operation right now. Please try again in Planner.";
  }
}
