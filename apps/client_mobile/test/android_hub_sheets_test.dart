import 'package:eno_mobile/android_hub_sheets.dart';
import 'package:eno_mobile/wellbeing_detail_sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('AndroidCalendarSheet displays upcoming Google Calendar events', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AndroidCalendarSheet(
            loaderOverride: () async => {
              'granted': true,
              'events': [
                {
                  'title': 'Design Sync',
                  'when': 'Tue, Dec 8 · 2:00 PM',
                  'location': 'Meet',
                },
              ],
              'message': '',
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Google Calendar'), findsOneWidget);
    expect(find.text('Design Sync'), findsOneWidget);
    expect(find.text('Tue, Dec 8 · 2:00 PM · Meet'), findsOneWidget);
  });

  testWidgets('AndroidHealthSheet displays Google Health steps, calories, and workouts', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AndroidHealthSheet(
            loaderOverride: () async => {
              'sdkAvailable': true,
              'granted': true,
              'steps': 6420,
              'calories': 310,
              'workouts': [
                {'title': 'Morning Run', 'when': '7:30 AM', 'durationMin': 28},
              ],
              'message': '',
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Google Health Fitness'), findsOneWidget);
    expect(find.text('6420'), findsOneWidget);
    expect(find.text('310 kcal'), findsWidgets);
    expect(find.text('Morning Run'), findsOneWidget);

    // Switch to History tab and verify 7/30/90-day range selector
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    expect(find.text('7 Days'), findsOneWidget);
    expect(find.text('30 Days'), findsOneWidget);
    expect(find.text('90 Days'), findsOneWidget);

    // Switch to Connections tab and verify BLE Band + Xiaomi Cloud + Health Connect cards
    await tester.tap(find.text('Connections').first);
    await tester.pumpAndSettle();
    expect(find.text('Direct Bluetooth Band (BLE)'), findsOneWidget);
    expect(find.text('Xiaomi Cloud (Mi Fitness)'), findsOneWidget);
    expect(find.text('Google Health Connect'), findsOneWidget);
  });

  testWidgets('Sleep detail sheet renders hypnogram without unbounded layout errors', (
    tester,
  ) async {
    const channel = MethodChannel('local.eno/android_tools');
    final today = DateTime.now();
    final todayKey =
        '${today.year.toString().padLeft(4, '0')}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'bleGetDetailedHistory') {
        return <String, dynamic>{
          todayKey: <String, dynamic>{
            'sleepMinutes': 450,
            'deepMin': 90,
            'lightMin': 240,
            'remMin': 120,
            'awakeMin': 15,
            'timeInBedMin': 465,
            'sleepEfficiency': 97,
            'sleepScore': 88,
            'sleepStart': '23:15',
            'sleepWake': '07:00',
            'sleepStages': [
              {'stage': 'light', 'minutes': 80},
              {'stage': 'deep', 'minutes': 90},
              {'stage': 'rem', 'minutes': 120},
              {'stage': 'awake', 'minutes': 15},
              {'stage': 'light', 'minutes': 160},
            ],
          },
        };
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showSleepDetailSheet(
                context,
                summary: const {'sleepMinutes': 450},
              ),
              child: const Text('Open Sleep'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Sleep'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Sleep Report'), findsOneWidget);
    expect(find.text('Sleep Stages'), findsOneWidget);
    expect(find.text('Awake'), findsOneWidget);
    expect(find.text('REM'), findsOneWidget);
    expect(find.text('Core'), findsOneWidget);
    expect(find.text('Deep'), findsOneWidget);
    expect(find.text('Sleep 23:15'), findsOneWidget);
    expect(find.text('Wake 07:00'), findsOneWidget);
  });
}
