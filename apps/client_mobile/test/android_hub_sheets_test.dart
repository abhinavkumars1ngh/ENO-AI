import 'package:eno_mobile/android_hub_sheets.dart';
import 'package:flutter/material.dart';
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
    expect(find.text('310 kcal'), findsOneWidget);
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
}
