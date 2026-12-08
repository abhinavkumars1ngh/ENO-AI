import 'dart:async';
import 'dart:convert';
import 'camera_sheet_test.dart' show FakePhotoSession;

import 'package:eno_mobile/cloud.dart';
import 'package:eno_mobile/cloud_home.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeTurn implements CloudTurn {
  final result = Completer<String>();
  List<Map<String, Object>>? messages;
  String? sentModel;
  bool cancelled = false;

  @override
  Future<String> send(
    String key,
    String model,
    List<Map<String, Object>> value, {
    CloudProvider provider = CloudProvider.modeluxai,
  }) {
    expect(key, 'fixture');
    sentModel = model;
    messages = value;
    return result.future;
  }

  @override
  void cancel() {
    cancelled = true;
  }
}

void main() {
  setUp(() {
    rootBundle.clear();
  });
  testWidgets('cloud reply renders a fenced comparison on Voice and Chat', (tester) async {
    FlutterSecureStorage.setMockInitialValues({
      'eno.cloud.v1': '{"key":"fixture","model":"enabled-model"}',
    });
    final turn = _FakeTurn();
    await tester.pumpWidget(MaterialApp(home: CloudHome(createTurn: () => turn)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Compare study minutes in a chart');
    await tester.tap(find.byTooltip('Send to ModelUXAI'));
    await tester.pumpAndSettle();
    turn.result.complete('Study time\n```markdown\nDay | Time\n--- | ---\nMon | 20 min\nTue | 35 min\n```');
    await tester.pumpAndSettle();
    expect(find.text('Show table'), findsOneWidget);
    await tester.ensureVisible(find.text('Show table'));
    await tester.tap(find.text('Show table'));
    await tester.pumpAndSettle();
    expect(find.byType(DataTable), findsOneWidget);
    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();
    expect(find.text('Show table'), findsOneWidget);
  });
  testWidgets(
    'Siri camera handoff opens a live shutter without capturing or sending',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({
        'eno.cloud.v1': '{"key":"fixture","model":"enabled-model"}',
      });
      const channel = MethodChannel('local.eno/siri_camera');
      final messenger = tester.binding.defaultBinaryMessenger;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      String? pending = 'Look at my plushy';
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'take');
        final value = pending;
        pending = null;
        return value;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final photo = FakePhotoSession();
      final turn = _FakeTurn();
      await tester.pumpWidget(
        MaterialApp(
          home: CloudHome(
            createTurn: () => turn,
            createPhotoSession: () => photo,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Take photo'), findsOneWidget);
      expect(photo.starts, 1);
      expect(photo.shots, 0);
      expect(turn.messages, isNull);
      await tester.tap(find.byTooltip('Take photo'));
      await tester.pumpAndSettle();
      expect(turn.messages, isNull);
      await tester.tap(find.text('Send photo to ModelUXAI'));
      await tester.pumpAndSettle();
      expect(turn.sentModel, visionModel);
      expect(
        (turn.messages!.last['content'] as List).first['text'],
        'Look at my plushy',
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
  testWidgets(
    'dictated visual question offers the shutter and sends pixels only on consent',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({
        'eno.cloud.v1': '{"key":"fixture","model":"enabled-model"}',
      });
      const channel = MethodChannel('local.eno/dictation');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async =>
            call.method == 'dictate' ? 'Can you see what I am holding?' : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final turn = _FakeTurn();
      final photo = FakePhotoSession();
      await tester.pumpWidget(
        MaterialApp(
          home: CloudHome(
            createTurn: () => turn,
            createPhotoSession: () => photo,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Dictate draft'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open camera'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Take photo'));
      await tester.pumpAndSettle();
      expect(turn.messages, isNull);
      await tester.tap(find.text('Send photo to ModelUXAI'));
      await tester.pumpAndSettle();
      expect(turn.sentModel, visionModel);
      expect(turn.messages!.last['content'], [
        {'type': 'text', 'text': 'Can you see what I am holding?'},
        {
          'type': 'image_url',
          'image_url': {
            'url':
                'data:image/png;base64,${base64Encode(await FakePhotoSession().capture())}',
          },
        },
      ]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
  testWidgets(
    'reviewed draft gets persona instructions, successful context and a turn HUD; Stop drops late content',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({
        'eno.cloud.v1': '{"key":"fixture","model":"enabled-model"}',
      });
      final spoken = <String>[];
      const channel = MethodChannel('flutter_tts');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'speak') spoken.add(call.arguments as String);
        return call.method == 'getMaxSpeechInputLength' ? 4000 : 1;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final requests = <_FakeTurn>[];
      await tester.pumpWidget(
        MaterialApp(
          home: CloudHome(
            createTurn: () {
              final req = _FakeTurn();
              requests.add(req);
              return req;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Read this label');
      await tester.tap(find.byTooltip('Send to ModelUXAI'));
      await tester.pumpAndSettle();
      expect(find.text('Open camera'), findsOneWidget);
      expect(requests, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Read this label',
      );
      await tester.enterText(find.byType(TextField), 'How are you?');
      expect(requests, isEmpty);
      await tester.tap(find.text('Chat'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'How are you?',
      );
      await tester.tap(find.text('Voice'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Dictate draft'), findsOneWidget);
      await tester.tap(find.byTooltip('Send to ModelUXAI'));
      await tester.pumpAndSettle();
      expect(
        requests.single.messages!.first['content'],
        contains('PERSONA: Lewis'),
      );
      requests.single.result.complete('Doing well, cheers!');
      await tester.pumpAndSettle();
      expect(find.text('Doing well, cheers!'), findsOneWidget);
      expect(find.textContaining('p95'), findsOneWidget);
      expect(spoken, ['Doing well, cheers!']);
      await tester.tap(find.text('Chat'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Typed follow-up');
      await tester.tap(find.byTooltip('Send to ModelUXAI'));
      await tester.pumpAndSettle();
      requests.last.result.complete('Text only.');
      await tester.pumpAndSettle();
      expect(spoken, ['Doing well, cheers!']);
      await tester.enterText(find.byType(TextField), 'Second turn');
      await tester.tap(find.byTooltip('Send to ModelUXAI'));
      await tester.pumpAndSettle();
      expect(
        requests.last.messages!
            .where((m) => m['role'] == 'assistant')
            .first['content'],
        'Doing well, cheers!',
      );
      await tester.tap(find.text('Stop'));
      requests.last.result.complete('Late reply');
      await tester.pumpAndSettle();
      expect(requests.last.cancelled, isTrue);
      expect(find.text('Late reply'), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Second turn',
      );
    },
  );
}
