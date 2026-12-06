import 'dart:async';
import 'dart:convert';
import 'package:eno_core/eno_core.dart';
import 'package:eno_mobile/audio/device_pcm.dart';
import 'package:eno_mobile/cloud.dart';
import 'package:eno_mobile/cloud_home.dart';
import 'package:eno_mobile/inference_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

final class FakeLocalSocket implements LocalSocketChannel {
  final _serverToClient = StreamController<dynamic>.broadcast(sync: true);
  final List<Map<String, dynamic>> sentJson = [];
  final List<Uint8List> sentBytes = [];
  bool closed = false;
  @override
  int? closeCode;

  @override
  Stream<dynamic> get stream => _serverToClient.stream;

  void pushServerJson(Map<String, dynamic> message) {
    if (!closed) _serverToClient.add(jsonEncode(message));
  }

  void pushServerBytes(Uint8List bytes) {
    if (!closed) _serverToClient.add(bytes);
  }

  @override
  void sendJson(Map<String, dynamic> message) {
    sentJson.add(message);
    if (message['type'] == 'hello') {
      scheduleMicrotask(() {
        pushServerJson({
          'v': 1,
          'type': 'hello',
          'id': 'srv-hello',
          'payload': {
            'protocol_versions': [1],
            'platform': 'macos',
            'capabilities': [
              'echo',
              'text_chat',
              'audio_pcm',
              'vision',
              'image_gen',
              'conversation_sync',
              'model_discovery',
              'apple_health',
              'calendar_planner',
            ],
            'server_id': 'mac-m4-host',
          },
        });
      });
    } else if (message['type'] == 'auth') {
      final p = message['payload'] as Map<String, dynamic>;
      scheduleMicrotask(() {
        pushServerJson({
          'v': 1,
          'type': 'auth',
          'id': 'srv-auth',
          'session_id': 'sess-local-1',
          'payload': {
            'status': 'ok',
            'device_id': p['device_id'],
            'session_id': 'sess-local-1',
          },
        });
        pushServerJson({
          'v': 1,
          'type': 'state',
          'id': 'srv-idle',
          'session_id': 'sess-local-1',
          'payload': {'state': 'idle', 'reason': 'Ready'},
        });
        pushServerJson({
          'v': 1,
          'type': 'model_capabilities',
          'id': 'srv-caps',
          'session_id': 'sess-local-1',
          'payload': {
            'active_model': 'gemma-2-2b-it-4bit',
            'stt_model': 'whisper-base-mlx',
            'tts_model': 'kokoro-82m-bf16',
            'vision_available': visionEnabled,
            'image_generation_available': false,
            'stt_available': true,
            'tts_available': true,
            'models': [
              {
                'id': 'gemma-2-2b-it-4bit',
                'display_name': 'Gemma 2 2B IT (4-bit)',
                'runtime': 'mlx-lm',
                'family': 'gemma2',
                'modality_kind': 'llm',
                'input_modalities': ['text'],
                'output_modalities': ['text'],
                'streaming': true,
                'audio_streaming': false,
                'vision': false,
                'image_generation': false,
                'status': 'ready',
                'available': true,
                'weights_mb': 1520,
              },
              {
                'id': 'qwen2.5-7b-instruct-4bit',
                'display_name': 'Qwen 2.5 7B Instruct (4-bit)',
                'runtime': 'mlx-lm',
                'family': 'qwen2',
                'modality_kind': 'llm',
                'input_modalities': ['text'],
                'output_modalities': ['text'],
                'streaming': true,
                'audio_streaming': false,
                'vision': false,
                'image_generation': false,
                'status': 'unloaded',
                'available': true,
                'weights_mb': 4180,
              },
            ],
          },
        });
      });
    }
  }

  bool visionEnabled = false;

  @override
  void sendBytes(Uint8List frame) {
    sentBytes.add(frame);
  }

  @override
  Future<void> close() async {
    closed = true;
    scheduleMicrotask(_serverToClient.close);
  }
}

final class FakeGatewayTransport implements LocalGatewayTransport {
  FakeGatewayTransport({this.visionEnabled = false});
  final bool visionEnabled;
  FakeLocalSocket? latestSocket;
  int uploadedAttachments = 0;

  @override
  Future<Map<String, dynamic>> pair({
    required String host,
    required int port,
    required String certSha256,
    required TrustMode trustMode,
    required String pairingToken,
    required String deviceName,
    required String platform,
  }) async => {
    'device_id': 'dev-iphone-123456',
    'access_token': 'paired-jwt-token',
    'token_type': 'bearer',
    'protocol_version': 1,
  };

  @override
  Future<LocalSocketChannel> openSocket(LocalPairingConfig config) async {
    final sock = FakeLocalSocket()..visionEnabled = visionEnabled;
    latestSocket = sock;
    return sock;
  }

  @override
  Future<Map<String, dynamic>> getJson(
    LocalPairingConfig config,
    String path,
  ) async {
    if (path == '/api/device/conversations') {
      return {'conversations': const []};
    }
    throw StateError('Not found');
  }

  @override
  Future<Map<String, dynamic>> postJson(
    LocalPairingConfig config,
    String path,
    Map<String, dynamic> body,
  ) async => {'status': 'ok'};

  @override
  Future<Map<String, dynamic>> deleteJson(
    LocalPairingConfig config,
    String path,
  ) async => {'status': 'deleted'};

  @override
  Future<Map<String, dynamic>> uploadAttachment(
    LocalPairingConfig config, {
    required String conversationId,
    required String filename,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    uploadedAttachments++;
    return {'asset_id': 'a' * 32, 'mime': 'image/jpeg', 'width': 640, 'height': 480};
  }

  @override
  Future<Uint8List> downloadAsset(LocalPairingConfig config, String assetId) async =>
      Uint8List.fromList([137, 80, 78, 71]);
}

final class FakePcmDevice implements PcmDevice {
  final micController = StreamController<Uint8List>.broadcast();
  final List<Uint8List> playedFrames = [];
  bool flushed = false;
  @override
  int generation = 1;
  @override
  int remainingFrames = 0;
  @override
  void Function(int)? onRemaining;

  @override
  Future<bool> microphonePermission({bool request = true}) async => true;

  @override
  Future<Stream<Uint8List>> capture() async => micController.stream;

  @override
  Future<void> stopCapture() async {}

  @override
  Future<void> setupPlayback() async {
    generation++;
  }

  @override
  Future<void> play(Uint8List bytes, int epoch) async {
    if (epoch == generation) playedFrames.add(bytes);
  }

  @override
  Future<void> flush() async {
    flushed = true;
    generation++;
  }

  @override
  Future<void> dispose() async {
    await micController.close();
  }
}

class _SpyCloudTurn implements CloudTurn {
  List<Map<String, Object>>? capturedMessages;
  int calls = 0;

  @override
  Future<String> send(
    String key,
    String model,
    List<Map<String, Object>> messages, {
    CloudProvider provider = CloudProvider.modeluxai,
  }) async {
    calls++;
    capturedMessages = messages;
    return 'Cloud reply ok';
  }

  @override
  void cancel() {}
}

void main() {
  test('invitation parser handles QR JSON and eno-pair URI cleanly', () {
    final p1 = LocalPairingConfig.parseInvitation(
      jsonEncode({
        'v': 1,
        'scheme': 'eno-pair',
        'host': 'macbook.tailnet.ts.net',
        'port': 8443,
        'token': 'secret-one-use-token',
        'cert_sha256': 'a' * 64,
      }),
    );
    expect(p1.host, 'macbook.tailnet.ts.net');
    expect(p1.port, 8443);
    expect(p1.trustMode, TrustMode.pinnedLeaf);

    final p2 = LocalPairingConfig.parseInvitation(
      'eno-pair://macbook.tailnet.ts.net:8443?token=tok123',
    );
    expect(p2.trustMode, TrustMode.tailscaleServeCa);
  });

  testWidgets('local streamed chart is available in Voice and Chat after completion', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final transport = FakeGatewayTransport();
    final local = LocalInferenceController(transport: transport, enableAutoReconnect: false);

    await local.pairWithMac(host: 'example.invalid', port: 8443, certSha256: 'b' * 64,
        pairingToken: 't' * 40, trustMode: TrustMode.pinnedLeaf);
    await tester.pumpWidget(MaterialApp(home: CloudHome(localController: local)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Compare study minutes in a chart');
    await tester.tap(find.byTooltip('Send privately to Mac'));
    await tester.pump();
    final socket = transport.latestSocket!;
    final turn = socket.sentJson.lastWhere((m) => m['type'] == 'chat_submit')['turn_id'];
    void emit(String type, Map<String, Object> payload) => socket.pushServerJson({
      'v': 1, 'type': type, 'id': type, 'session_id': 'sess-local-1',
      'turn_id': turn, 'payload': payload,
    });
    emit('assistant_text_delta', {'text': 'Day | Minutes\n--- | ---\nMon | 20\nTue | 35', 'seq': 0, 'final': false});
    await tester.pump();
    emit('turn_status', {'status': 'completed', 'conversation_id': local.config!.conversationId});
    await tester.pumpAndSettle();
    expect(find.text('Show table'), findsOneWidget);
    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();
    expect(find.text('Show table'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    local.dispose();
    await tester.pump();
  });
  testWidgets(
    'Local Mode streams tokens, blocks mid-turn mode switch, never falls back to cloud on error, and isolates history from Cloud Mode',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({
        'eno.cloud.v1': '{"key":"cloud-secret","model":"cloud-model"}',
      });
      final transport = FakeGatewayTransport(visionEnabled: false);
      final pcm = FakePcmDevice();
      final local = LocalInferenceController(
        transport: transport,
        createPcmDevice: () => pcm,
        enableAutoReconnect: false,
      );
      addTearDown(local.dispose);

      await local.pairWithMac(
        host: '100.90.1.2',
        port: 8443,
        certSha256: 'b' * 64,
        pairingToken: 't' * 40,
        trustMode: TrustMode.pinnedLeaf,
      );

      final spyCloud = _SpyCloudTurn();
      await tester.pumpWidget(
        MaterialApp(
          home: CloudHome(
            createTurn: () => spyCloud,
            localController: local,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Chat tab in Local Mode
      expect(find.textContaining('Local · Ready'), findsWidgets);
      await tester.tap(find.text('Chat'));
      await tester.pumpAndSettle();

      // Submit a private local prompt
      await tester.enterText(find.byType(TextField), 'Secret local medical note');
      await tester.pump();
      await tester.tap(find.byTooltip('Send privately to Mac'));
      await tester.pump();

      final chatSubmits = transport.latestSocket!.sentJson
          .where((m) => m['type'] == 'chat_submit')
          .toList();
      expect(chatSubmits.length, 1);
      final turnId = chatSubmits.single['turn_id'] as String;

      // Attempt to switch to Cloud Mode mid-generation -> MUST be blocked
      await tester.tap(find.text('Cloud Mode'));
      await tester.pump();
      expect(
        find.text('Cancel or wait for the current turn before switching modes.'),
        findsOneWidget,
      );
      expect(spyCloud.calls, 0);

      // Stream incremental deltas including Markdown code fence
      transport.latestSocket!.pushServerJson({
        'v': 1,
        'type': 'assistant_text_delta',
        'id': 'd1',
        'session_id': 'sess-local-1',
        'turn_id': turnId,
        'payload': {'text': 'Private answer:\n```dart\nfinal x = 42;\n```', 'seq': 0, 'final': false},
      });
      await tester.pump();
      expect(find.text('final x = 42;'), findsOneWidget);

      transport.latestSocket!.pushServerJson({
        'v': 1,
        'type': 'turn_status',
        'id': 'ts-done',
        'session_id': 'sess-local-1',
        'turn_id': turnId,
        'payload': {
          'status': 'completed',
          'conversation_id': local.config!.conversationId,
          'model_id': 'gemma-2-2b-it-4bit',
          'ttft_ms': 140,
          'elapsed_ms': 520,
          'tokens_per_sec': 48.5,
        },
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('48.5 tok/s'), findsWidgets);

      // Text-only vision guard: asking a visual question in Local Mode warns cleanly without calling Cloud Mode
      await tester.enterText(find.byType(TextField), 'Is this meal healthy?');
      await tester.pump();
      await tester.tap(find.byTooltip('Send privately to Mac'));
      await tester.pumpAndSettle();
      expect(find.textContaining('supports text only'), findsWidgets);
      expect(spyCloud.calls, 0);

      // Local Mode error never auto-falls back to Cloud Mode
      await tester.enterText(find.byType(TextField), 'Trigger error');
      await tester.pump();
      await tester.tap(find.byTooltip('Send privately to Mac'));
      await tester.pump();
      final errTurnId = transport.latestSocket!.sentJson.last['turn_id'] as String;
      transport.latestSocket!.pushServerJson({
        'v': 1,
        'type': 'error',
        'id': 'srv-err',
        'session_id': 'sess-local-1',
        'turn_id': errTurnId,
        'payload': {
          'code': 'local_inference_error',
          'message': 'Local model execution failed on your Mac.',
          'retryable': true,
        },
      });
      await tester.pumpAndSettle();
      expect(spyCloud.calls, 0);
      expect(find.text('Switch explicitly to Cloud Mode'), findsOneWidget);

      // Explicitly switch to Cloud Mode and verify zero local history leaked into cloud payload
      await tester.tap(find.text('Switch explicitly to Cloud Mode'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Public cloud question');
      await tester.pump();
      await tester.tap(find.byTooltip('Send to ModelUXAI'));
      await tester.pumpAndSettle();
      expect(spyCloud.calls, 1);
      final serializedCloudPayload = jsonEncode(spyCloud.capturedMessages);
      expect(serializedCloudPayload, isNot(contains('Secret local medical note')));
      expect(serializedCloudPayload, isNot(contains('final x = 42')));
      await tester.pumpWidget(const SizedBox.shrink());
      local.dispose();
    },
  );

  test(
    'Local voice pipeline streams 16 kHz PCM frames, plays 24 kHz PCM chunks, and syncs cross-device events',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final transport = FakeGatewayTransport(visionEnabled: true);
      final pcm = FakePcmDevice();
      final local = LocalInferenceController(
        transport: transport,
        createPcmDevice: () => pcm,
        enableAutoReconnect: false,
      );
      addTearDown(local.dispose);

      await local.pairWithMac(
        host: '127.0.0.1',
        port: 8443,
        certSha256: 'c' * 64,
        pairingToken: 'p' * 40,
        trustMode: TrustMode.pinnedLeaf,
      );

      await local.toggleVoiceRecording();
      expect(local.isRecording, isTrue);

      // Emit 40 ms of 16 kHz mono PCM16 (640 samples = 1280 bytes -> 2 frames of 640 bytes)
      pcm.micController.add(Uint8List(1280));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(transport.latestSocket!.sentBytes.length, 2);

      await local.finishVoiceRecording();
      final vTurnId = transport.latestSocket!.sentJson
          .firstWhere((m) => m['type'] == 'audio_start')['turn_id'] as String;

      // Server returns Whisper transcript + streamed 24 kHz PCM audio + completion
      transport.latestSocket!.pushServerJson({
        'v': 1,
        'type': 'transcript',
        'id': 'tr-1',
        'session_id': 'sess-local-1',
        'turn_id': vTurnId,
        'payload': {'text': 'Hello Eno on Mac', 'final': true},
      });
      transport.latestSocket!.pushServerBytes(
        AudioFrame.encode(
          streamId: 101,
          sequence: 0,
          pcm: Uint8List(960),
          direction: Direction.server,
        ),
      );
      transport.latestSocket!.pushServerJson({
        'v': 1,
        'type': 'assistant_text_delta',
        'id': 'vd-1',
        'session_id': 'sess-local-1',
        'turn_id': vTurnId,
        'payload': {'text': 'Hi from Kokoro!', 'seq': 0, 'final': false},
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(pcm.playedFrames.length, 1);
      expect(local.history.first.text, 'Hello Eno on Mac');
      expect(local.history.last.text, 'Hi from Kokoro!');

      // Barge-in cancellation flushes audio immediately
      await local.cancelActiveTurn(bargeIn: true);
      expect(pcm.flushed, isTrue);
      expect(
        transport.latestSocket!.sentJson.any(
          (m) => m['type'] == 'interrupt' && m['payload']['reason'] == 'barge_in',
        ),
        isTrue,
      );

      // Cross-device live sync event from another paired device
      transport.latestSocket!.pushServerJson({
        'v': 1,
        'type': 'sync_event',
        'id': 'sync-1',
        'session_id': 'sess-local-1',
        'payload': {
          'action': 'message_created',
          'conversation_id': local.config!.conversationId,
          'role': 'user',
          'text': 'Sent from Mac companion',
        },
      });
      transport.latestSocket!.pushServerJson({
        'v': 1,
        'type': 'sync_event',
        'id': 'sync-2',
        'session_id': 'sess-local-1',
        'payload': {
          'action': 'completed',
          'conversation_id': local.config!.conversationId,
          'role': 'assistant',
          'text': 'Synced reply across devices',
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(local.history.any((l) => l.text == 'Sent from Mac companion'), isTrue);
      expect(local.history.last.text, 'Synced reply across devices');
    },
  );

  testWidgets(
    'LocalInferenceController executes manage_planner, read_health, and take_photo ToolRequestMessages',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final transport = FakeGatewayTransport(visionEnabled: true);
      final local = LocalInferenceController(
        transport: transport,
        enableAutoReconnect: false,
        advertiseDeviceTools: true,
      );
      addTearDown(local.dispose);

      const plannerChannel = MethodChannel('local.eno/planner');
      const fitnessChannel = MethodChannel('local.eno/fitness');
      final messenger = tester.binding.defaultBinaryMessenger;
      String? lastPlannerMethod;
      String? lastPlannerArg;
      messenger.setMockMethodCallHandler(plannerChannel, (call) async {
        lastPlannerMethod = call.method;
        lastPlannerArg = call.arguments as String?;
        return <String, dynamic>{
          'authorized': true,
          'summary': 'Saved calendar event ‘Aloo Head Day’ for 10:00 PM – 11:00 PM.',
        };
      });
      messenger.setMockMethodCallHandler(fitnessChannel, (call) async {
        return <String, dynamic>{
          'authorized': true,
          'summary': 'Today: 9,150 steps',
        };
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(plannerChannel, null);
        messenger.setMockMethodCallHandler(fitnessChannel, null);
      });

      await local.pairWithMac(
        host: '127.0.0.1',
        port: 8443,
        certSha256: 'c' * 64,
        pairingToken: 'p' * 40,
        trustMode: TrustMode.pinnedLeaf,
      );

      final sock = transport.latestSocket!;
      expect(
        sock.sentJson.first['payload']['capabilities'],
        containsAll(['apple_health', 'calendar_planner']),
      );

      // 1. manage_planner ToolRequestMessage
      sock.pushServerJson({
        'v': 1,
        'type': 'tool_request',
        'id': 'req-cal-1',
        'session_id': 'sess-local-1',
        'turn_id': 'turn-cal-1',
        'payload': {
          'tool_call_id': 'tc-cal-1',
          'name': 'manage_planner',
          'expires_at': '2026-12-31T23:59:59Z',
          'arguments': {
            'command': '{"action":"create_event","title":"Aloo Head Day","raw_query":"add event today 10 p.m. to 11 p.m."}',
            'operation': 'manage',
          },
        },
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      expect(lastPlannerMethod, 'manageWithStatus');
      expect(lastPlannerArg, contains('Aloo Head Day'));
      final calResult = sock.sentJson.singleWhere(
        (m) =>
            m['type'] == 'tool_result' &&
            (m['payload'] as Map)['tool_call_id'] == 'tc-cal-1',
      );
      expect((calResult['payload'] as Map)['status'], 'ok');
      expect(
        ((calResult['payload'] as Map)['result'] as Map)['summary'],
        contains('Aloo Head Day'),
      );

      // 2. read_health ToolRequestMessage
      sock.pushServerJson({
        'v': 1,
        'type': 'tool_request',
        'id': 'req-hlth-1',
        'session_id': 'sess-local-1',
        'turn_id': 'turn-hlth-1',
        'payload': {
          'tool_call_id': 'tc-hlth-1',
          'name': 'read_health',
          'expires_at': '2026-12-31T23:59:59Z',
          'arguments': {'query': 'steps today', 'scope': 'steps'},
        },
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      final healthResult = sock.sentJson.singleWhere(
        (m) =>
            m['type'] == 'tool_result' &&
            (m['payload'] as Map)['tool_call_id'] == 'tc-hlth-1',
      );
      expect(
        ((healthResult['payload'] as Map)['result'] as Map)['summary'],
        contains('9,150 steps'),
      );

      // 3. take_photo ToolRequestMessage (cancelled when user dismisses camera)
      local.onCameraToolRequested = (_) async => null;
      sock.pushServerJson({
        'v': 1,
        'type': 'tool_request',
        'id': 'req-cam-1',
        'session_id': 'sess-local-1',
        'turn_id': 'turn-cam-1',
        'payload': {
          'tool_call_id': 'tc-cam-1',
          'name': 'take_photo',
          'expires_at': '2026-12-31T23:59:59Z',
          'arguments': {'purpose': 'Check my meal'},
        },
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      final camCancel = sock.sentJson.singleWhere(
        (m) =>
            m['type'] == 'tool_result' &&
            (m['payload'] as Map)['tool_call_id'] == 'tc-cam-1',
      );
      expect((camCancel['payload'] as Map)['status'], 'cancelled');
      local.dispose();
    },
  );
}
