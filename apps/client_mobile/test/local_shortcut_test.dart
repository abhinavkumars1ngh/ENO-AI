import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:eno_mobile/cloud_home.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:eno_core/eno_core.dart';
import 'package:eno_mobile/inference_provider.dart';
import 'package:eno_mobile/local_shortcut.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dual_mode_provider_test.dart' show FakeGatewayTransport;

void main() {
  const pairing = LocalPairingConfig(
    host: 'example.invalid',
    port: 8443,
    certSha256: 'unused-in-fixture',
    trustMode: TrustMode.pinnedLeaf,
    deviceId: 'test-device',
    accessToken: 'fixture',
    conversationId: 'fixture-chat',
  );

  testWidgets(
    'Mac-transcribed planner requests execute on iPhone exactly once; health analysis needs consent',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      FlutterSecureStorage.setMockInitialValues({
        LocalInferenceController.storageKey: jsonEncode({
          "active_mode": "local",
          "pairing": pairing.toJson(),
        }),
      });
      final transport = FakeGatewayTransport();
      final local = LocalInferenceController(
        transport: transport,
        enableAutoReconnect: false,
      );

      final plans = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      const planner = MethodChannel('local.eno/planner'),
          health = MethodChannel('local.eno/fitness');
      messenger.setMockMethodCallHandler(planner, (call) async {
        plans.add(call.arguments as String);
        return 'Reminder saved';
      });
      messenger.setMockMethodCallHandler(
        health,
        (_) async => 'Two workouts this week.',
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(planner, null);
        messenger.setMockMethodCallHandler(health, null);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: CloudHome(
            localController: local,
            createTurn: () => throw StateError('unexpected cloud request'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chat'));
      await tester.pumpAndSettle();

      final socket = transport.latestSocket!;
      expect(
        socket.sentJson.first['payload']['capabilities'],
        contains('calendar_planner'),
      );
      expect(local.isConnected, isTrue);
      local.activeTurnId = 'spoken';
      for (var n = 0; n < 2; n++) {
        socket.pushServerJson({
          'v': 1,
          'type': 'transcript',
          'id': 't-$n',
          'session_id': 'sess-local-1',
          'turn_id': 'spoken',
          'payload': {'final': true, 'text': 'Remind me to buy milk tomorrow'},
        });
        await tester.pump();
      }
      expect(plans, ['Remind me to buy milk tomorrow']);
      Future<void> analysis() async {
        await tester.enterText(find.byType(TextField), 'Analyze my workouts');
        await tester.pump();
        await tester.tap(find.byTooltip('Check Apple Health'));
        await tester.pumpAndSettle();
      }

      await analysis();
      await tester.tap(find.text('Keep on iPhone'));
      await tester.pumpAndSettle();
      expect(socket.sentJson.where((m) => m['type'] == 'chat_submit'), isEmpty);
      await analysis();
      await tester.tap(find.text('Ask my Mac'));
      await tester.pumpAndSettle();
      final m = socket.sentJson.singleWhere((m) => m['type'] == 'chat_submit');
      expect(m['payload']['text'], contains('Two workouts this week.'));
      await tester.pumpWidget(const SizedBox());
      local.dispose();
      await tester.pump();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  test('foreground client yields its connection to Siri until resumed', () async {
    final transport = FakeGatewayTransport();
    final controller = LocalInferenceController(transport: transport);
    controller.config = pairing;
    await controller.connect();
    final previous = transport.latestSocket!;
    previous.closeCode = 4009;
    await previous.close();
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    expect(transport.latestSocket, same(previous));
    expect(controller.isConnected, isFalse);
    await controller.connect();
    expect(transport.latestSocket, isNot(same(previous)));
    expect(controller.isConnected, isTrue);
    controller.dispose();
  });

  test(
    'Siri collects only its own paired Mac turn and releases the socket',
    () async {
      final transport = FakeGatewayTransport();
      final result = localShortcutAnswer(
        pairing,
        'hello',
        persona: 'Eno',
        mode: 'Normal',
        transport: transport,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final socket = transport.latestSocket!;
      final submit = socket.sentJson.singleWhere(
        (e) => e['type'] == 'chat_submit',
      );
      expect(submit['payload']['want_audio'], false);
      void emit(String kind, String turn, Map<String, dynamic> payload) =>
          socket.pushServerJson({
            'v': 1,
            'id': 'fixture',
            'type': kind,
            'session_id': 'sess-local-1',
            'turn_id': turn,
            'payload': payload,
          });
      for (final id in ['wrong', submit['turn_id'] as String]) {
        emit('assistant_text_delta', id, {
          'seq': 0,
          'text': id == 'wrong' ? 'noise' : 'hello from Mac',
          'final': false,
        });
      }
      emit('turn_status', submit['turn_id'], {
        'status': 'completed',
        'conversation_id': 'fixture-chat',
      });
      expect(await result, 'hello from Mac');
      expect(socket.closed, isTrue);
    },
  );
  test(
    'Siri rejects unsupported local vision before uploading a photo',
    () async {
      final transport = FakeGatewayTransport();
      expect(
        await localShortcutAnswer(
          pairing,
          'describe',
          persona: 'Eno',
          mode: 'Normal',
          transport: transport,
          jpeg: Uint8List(2),
        ),
        contains('vision-capable'),
      );
      expect(transport.uploadedAttachments, 0);
      expect(transport.latestSocket!.closed, isTrue);
    },
  );
}
