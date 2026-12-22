import 'dart:convert';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:eno_mobile/cloud_home.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'calendar and reminder changes stay on the iPhone without a cloud key',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      const channel = MethodChannel('local.eno/planner');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'manage');
        calls.add(call.arguments as String);
        return 'Planner result';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(
          home: CloudHome(
            createTurn: () => throw StateError('unexpected cloud request'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chat'));
      const requests = [
        'Add lunch to my calendar tomorrow at noon',
        'Reschedule team sync to Friday at 4',
        'Delete my event Team lunch',
        'Remind me to water the plants tonight',
        'Rename my reminder Groceries to Fresh fruit',
        'Mark my reminder Fresh fruit as done',
      ];
      for (final request in requests) {
        await tester.enterText(find.byType(TextField), request);
        await tester.pump();
        await tester.tap(find.byTooltip('Check Planner'));
        await tester.pumpAndSettle();
      }
      expect(calls, requests);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
  testWidgets(
    'planner answers tomorrow locally without a cloud key',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      const channel = MethodChannel('local.eno/planner');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'summary') {
          expect(call.arguments, 'What’s on my schedule tomorrow?');
          return 'Example agenda';
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(
          home: CloudHome(
            createTurn: () => throw StateError('unexpected cloud request'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('ENO Space folder'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Planner'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chat'));
      await tester.enterText(
        find.byType(TextField),
        'What’s on my schedule tomorrow?',
      );
      await tester.pump();
      await tester.tap(find.byTooltip('Check Planner'));
      await tester.pumpAndSettle();
      expect(find.text('Example agenda'), findsOneWidget);
      expect(calls, ['open', 'summary']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
  testWidgets(
    'iPhone Fitness opens locally without cloud settings',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      const channel = MethodChannel('local.eno/fitness');
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(const MaterialApp(home: CloudHome()));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.tap(find.byTooltip('Wellbeing Space'));
      expect(calls, ['open']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
  testWidgets(
    'personal step question bypasses cloud and conversation history',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({
        'eno.cloud.v1': '{"key":"test-only","model":"fixture"}',
      });
      const channel = MethodChannel('local.eno/fitness');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'coachReply');
        if (call.arguments == 'steps: Any suggestions?') {
          return 'Try a short walk.';
        }
        if (call.arguments == 'Analyse my workout and diet') {
          return 'Workout and nutrition summary.';
        }
        if (call.arguments == 'workouts nutrition: Any suggestions?') {
          return 'Workout and nutrition suggestions.';
        }
        expect(call.arguments, 'Can you track my footsteps?');
        return 'You’ve taken 432 steps today.';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(
          home: CloudHome(
            createTurn: () => throw StateError('Unexpected cloud call'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chat'));
      await tester.enterText(
        find.byType(TextField),
        'Can you track my footsteps?',
      );
      await tester.pump();
      await tester.tap(find.byTooltip('Check Apple Health'));
      await tester.pumpAndSettle();
      expect(find.text('You’ve taken 432 steps today.'), findsOneWidget);
      expect(find.text('Can you track my footsteps?'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Any suggestions?');
      await tester.pump();
      await tester.tap(find.byTooltip('Check Apple Health'));
      await tester.pumpAndSettle();
      expect(find.text('Try a short walk.'), findsOneWidget);
      for (final entry in {
        'Analyse my workout and diet': 'Workout and nutrition summary.',
        'Any suggestions?': 'Workout and nutrition suggestions.',
      }.entries) {
        await tester.enterText(find.byType(TextField), entry.key);
        await tester.pump();
        await tester.tap(find.byTooltip('Check Apple Health'));
        await tester.pumpAndSettle();
        expect(find.text(entry.value), findsOneWidget);
      }
      await tester.enterText(
        find.byType(TextField),
        'What are the steps to install Flutter?',
      );
      await tester.pump();
      expect(find.byTooltip('Send to ModelUXAI'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
  testWidgets('legacy credentials use Eno and preferences save from Settings', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({
      'eno.cloud.v1': '{"key":"fixture","model":"demo"}',
    });
    await tester.pumpWidget(const MaterialApp(home: CloudHome()));
    await tester.pumpAndSettle();
    expect(find.text('Talk to Lewis'), findsOneWidget);
    expect(find.byType(DropdownButtonFormField<String>), findsNothing);
    await tester.tap(find.byTooltip('Cloud settings'));
    await tester.pumpAndSettle();
    expect(find.text('Lewis · British (Male)'), findsOneWidget);
    await tester.ensureVisible(find.text('Read Chat replies aloud'));
    await tester.tap(find.text('Read Chat replies aloud'));
    await tester.ensureVisible(find.text('Save on this phone'));
    await tester.tap(find.text('Save on this phone'));
    await tester.pumpAndSettle();
    final saved = await const FlutterSecureStorage().read(key: 'eno.cloud.v1');
    expect(jsonDecode(saved!), {
      'provider': 'modeluxai',
      'key': 'fixture',
      'model': 'demo',
      'persona': 'Lewis',
      'mode': 'Normal',
      'spoken': true,
    });
  });

  testWidgets('switching provider requires a fresh key and model', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    FlutterSecureStorage.setMockInitialValues({
      'eno.cloud.v1': '{"key":"old","model":"old-model"}',
    });
    await tester.pumpWidget(const MaterialApp(home: CloudHome()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Cloud settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ModelUXAI'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Google Gemini').last);
    await tester.pumpAndSettle();
    final save = find.text('Save on this phone');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid personal key'), findsOneWidget);
    expect(find.text('Enter your model ID'), findsOneWidget);
    final fields = find.byType(TextField);
    await tester.ensureVisible(fields.first);
    await tester.enterText(fields.first, 'new-key');
    await tester.ensureVisible(find.text('Gemma 4 · 26B'));
    await tester.tap(find.text('Gemma 4 · 26B'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    final record = jsonDecode(
      (await const FlutterSecureStorage().read(key: 'eno.cloud.v1'))!,
    );
    expect(record['provider'], 'gemini');
    expect(record['key'], 'new-key');
    expect(record['model'], 'gemma-4-26b-a4b-it');
  });

  testWidgets('setup explains destination and blocks missing credentials', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: CloudSettings(hasKey: false, model: '')),
    );
    expect(find.textContaining('ModelUXAI receives'), findsOneWidget);
    await tester.ensureVisible(find.text('Save on this phone'));
    await tester.tap(find.text('Save on this phone'));
    await tester.pump();
    expect(find.text('Enter a valid personal key'), findsOneWidget);
    expect(find.text('Enter your model ID'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField).first).obscureText,
      isTrue,
    );
  });

  testWidgets(
    'Android dictation locks draft and ignores a result after background',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({
        'eno.cloud.v1': '{"key":"test-only","model":"fixture"}',
      });
      const channel = MethodChannel('local.eno/dictation');
      final result = Completer<String?>();
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'dictate') return result.future;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(const MaterialApp(home: CloudHome()));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Original');
      await tester.tap(find.byTooltip('Dictate draft'));
      await tester.pump();
      expect(tester.widget<TextField>(find.byType(TextField)).enabled, false);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      result.complete('late transcript');
      await tester.pump();
      expect(calls, containsAllInOrder(['dictate', 'cancel']));
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Original',
      );
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
