import 'package:eno_mobile/bear.dart';
import 'package:eno_mobile/calendar_intent.dart';
import 'package:eno_mobile/planner_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseCalendarMutation', () {
    final baseNow = DateTime(2026, 12, 8, 10, 0); // Tuesday 10:00 AM local

    test('parses create intent with explicit time and duration', () {
      final parsed = parseCalendarMutation(
        'Schedule a team standup tomorrow at 3:30 pm for 45 minutes',
        now: baseNow,
      );
      expect(parsed.kind, CalendarIntentKind.create);
      expect(parsed.title.toLowerCase(), contains('team standup'));
      expect(parsed.start, DateTime(2026, 12, 9, 15, 30));
      expect(parsed.end, DateTime(2026, 12, 9, 16, 15));
      expect(parsed.defaultDurationUsed, isFalse);
    });

    test('parses create intent with default duration flagged', () {
      final parsed = parseCalendarMutation(
        'Add Dentist Appointment at 5 pm to my calendar',
        now: baseNow,
      );
      expect(parsed.kind, CalendarIntentKind.create);
      expect(parsed.title.toLowerCase(), contains('dentist'));
      expect(parsed.start, DateTime(2026, 12, 8, 17, 0));
      expect(parsed.end, DateTime(2026, 12, 8, 17, 30));
      expect(parsed.defaultDurationUsed, isTrue);
    });

    test('parses reschedule/update intent', () {
      final parsed = parseCalendarMutation(
        'Reschedule team standup to tomorrow at 4 pm',
        now: baseNow,
      );
      expect(parsed.kind, CalendarIntentKind.update);
      expect(parsed.title.toLowerCase(), contains('team standup'));
      expect(parsed.start, DateTime(2026, 12, 9, 16, 0));
    });

    test('parses delete/cancel intent', () {
      final parsed = parseCalendarMutation(
        'Cancel Dentist Appointment on my calendar',
        now: baseNow,
      );
      expect(parsed.kind, CalendarIntentKind.delete);
      expect(parsed.title.toLowerCase(), contains('dentist'));
    });

    test('ignores non-calendar conversational utterances', () {
      final parsed = parseCalendarMutation(
        'How many steps did I walk today?',
        now: baseNow,
      );
      expect(parsed.kind, CalendarIntentKind.none);
    });
  });

  group('formatTruthfulCalendarResult', () {
    test('reports verified Google Calendar sync', () {
      final msg = formatTruthfulCalendarResult(
        {
          'verified': true,
          'operationType': 'create',
          'title': 'Design Review',
          'calendarName': 'Personal',
          'accountName': 'alex@gmail.com',
          'syncStatus': 'google_synced',
        },
        defaultDurationUsed: true,
      );
      expect(msg, contains("added 'Design Review' to Google Calendar"));
      expect(msg, contains('alex@gmail.com'));
      expect(msg, contains('30-minute duration'));
    });

    test('reports pending_google_sync honestly without overclaiming', () {
      final msg = formatTruthfulCalendarResult({
        'verified': true,
        'operationType': 'create',
        'title': 'Dentist',
        'calendarName': 'Primary',
        'accountName': 'alex@gmail.com',
        'syncStatus': 'pending_google_sync',
      });
      expect(msg, contains('Google cloud synchronization is still pending'));
    });

    test('warns when saved only to a local device calendar', () {
      final msg = formatTruthfulCalendarResult({
        'verified': true,
        'operationType': 'create',
        'title': 'Errand',
        'calendarName': 'My calendar',
        'accountName': '',
        'syncStatus': 'device_only',
      });
      expect(msg, contains('device calendar'));
      expect(msg, contains('Select a Google account in Planner'));
    });

    test('never claims success when verification or permission fails', () {
      final msg = formatTruthfulCalendarResult({
        'verified': false,
        'operationType': 'create',
        'title': 'Team Sync',
        'syncStatus': 'failed',
        'errorMessage': 'Calendar permission is not granted yet.',
      });
      expect(msg.toLowerCase(), isNot(contains("i've added")));
      expect(msg, contains('Calendar permission'));
    });

    test('parses 6 a.m. dotted meridiem and strips boilerplate title', () {
      final now = DateTime(2026, 12, 13, 2, 55);
      final bare = parseCalendarMutation(
        'create an event on my google calendar for 6 a.m.',
        now: now,
      );
      expect(bare.kind, CalendarIntentKind.create);
      expect(bare.start?.hour, 6);
      expect(bare.start?.minute, 0);
      expect(bare.title, 'ENO Event');

      final named = parseCalendarMutation(
        'create an event on my google calendar for 6 a.m. called Morning Run',
        now: now,
      );
      expect(named.kind, CalendarIntentKind.create);
      expect(named.start?.hour, 6);
      expect(named.title, 'Morning Run');
    });
  });

  group('EnoBear 12 poses', () {
    testWidgets('renders every BearPose cleanly', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Wrap(
              children: [
                for (final pose in BearPose.values)
                  EnoBear(size: 48, pose: pose, interactive: false),
              ],
            ),
          ),
        ),
      );
      expect(find.byType(Image), findsNWidgets(BearPose.values.length));
    });
  });

  group('PlannerPage widget', () {
    testWidgets('shows warm Planner UI, Google account, and origin filters',
        (tester) async {
      final now = DateTime.now();
      final startMs =
          DateTime(now.year, now.month, now.day, 14, 0).millisecondsSinceEpoch;
      final endMs =
          DateTime(now.year, now.month, now.day, 15, 0).millisecondsSinceEpoch;

      await tester.pumpWidget(
        MaterialApp(
          home: PlannerPage(
            loaderOverride: () async => {
              'granted': true,
              'selectedCalendarId': 7,
              'lastSyncedAt': startMs,
              'calendars': [
                {
                  'id': 7,
                  'name': 'Abhinav Calendar',
                  'accountName': 'abhinav@gmail.com',
                  'accountType': 'com.google',
                  'isGoogle': true,
                  'isPrimary': true,
                  'writable': true,
                },
              ],
              'events': [
                {
                  'eventId': 101,
                  'title': 'Afternoon Walk',
                  'when': '2:00 PM – 3:00 PM',
                  'startMillis': startMs,
                  'endMillis': endMs,
                  'allDay': false,
                  'location': 'Park',
                  'description': 'Fresh air',
                  'calendarId': 7,
                  'calendarName': 'Abhinav Calendar',
                  'accountName': 'abhinav@gmail.com',
                  'isGoogle': true,
                  'origin': 'added_by_eno',
                  'syncStatus': 'google_synced',
                },
                {
                  'eventId': 102,
                  'title': 'Product Sync',
                  'when': '4:00 PM – 5:00 PM',
                  'startMillis': startMs + 7200000,
                  'endMillis': endMs + 7200000,
                  'allDay': false,
                  'location': '',
                  'description': '',
                  'calendarId': 7,
                  'calendarName': 'Abhinav Calendar',
                  'accountName': 'abhinav@gmail.com',
                  'isGoogle': true,
                  'origin': 'google_calendar',
                  'syncStatus': 'google_synced',
                },
              ],
              'operations': [
                {
                  'operationId': 'op-1',
                  'operationType': 'create',
                  'title': 'Afternoon Walk',
                  'calendarName': 'Abhinav Calendar',
                  'accountName': 'abhinav@gmail.com',
                  'verified': true,
                  'syncStatus': 'google_synced',
                  'timestamp': startMs,
                },
              ],
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Your Day · Planner'), findsOneWidget);
      expect(find.textContaining('abhinav@gmail.com'), findsWidgets);
      expect(find.text('Afternoon Walk'), findsOneWidget);
      expect(find.text('Product Sync'), findsOneWidget);
      expect(find.text('Added by ENO'), findsWidgets);

      // Filter to ENO-added events only
      await tester.tap(find.text('Added by ENO').first);
      await tester.pumpAndSettle();
      expect(find.text('Afternoon Walk'), findsOneWidget);
      expect(find.text('Product Sync'), findsNothing);

      // Switch to Sync log tab
      await tester.tap(find.text('Sync log'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Afternoon Walk'), findsWidgets);
    });
  });
}
