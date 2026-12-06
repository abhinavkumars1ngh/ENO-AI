import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:eno_server/admin_session.dart';

void main() {
  test(
    'control centre refreshes models, tailscale, sessions, and executes model/serve/cancel actions',
    () async {
      final calls = <String>[];
      final bodies = <String, Map<String, dynamic>?>{};
      final session = AdminSession(
        renderQr: (_) async => Uint8List.fromList([1, 2, 3]),
      );
      addTearDown(session.dispose);

      Future<Map<String, dynamic>> handle(
        String path, {
        String method = 'GET',
        Map<String, dynamic>? body,
      }) async {
        calls.add('$method $path');
        bodies['$method $path'] = body;
        if (path == '/admin/mobile/models') {
          return {
            'active_model': 'gemma-2-2b-it-4bit',
            'vision_available': false,
            'image_generation_available': false,
            'stt_model': 'whisper-base-mlx',
            'tts_model': 'kokoro-82m-bf16',
            'models': [
              {
                'id': 'gemma-2-2b-it-4bit',
                'display_name': 'Gemma 2 2B IT',
                'runtime': 'mlx-lm',
                'modality_kind': 'llm',
                'status': 'ready',
                'available': true,
              },
              {
                'id': 'qwen2.5-7b-instruct-4bit',
                'display_name': 'Qwen 2.5 7B',
                'runtime': 'mlx-lm',
                'modality_kind': 'llm',
                'status': 'unloaded',
                'available': true,
              },
            ],
          };
        }
        if (path == '/admin/mobile/models/select') {
          return {
            'active_model': body?['model_id'],
            'models': const [],
          };
        }
        if (path == '/admin/mobile/models/unload') {
          return {
            'active_model': 'gemma-2-2b-it-4bit',
            'models': const [],
          };
        }
        if (path == '/admin/mobile/tailscale') {
          return {
            'installed': true,
            'connected': true,
            'backend_state': 'Running',
            'magic_dns_name': 'eno-mac.tailnet.ts.net',
            'tailscale_ips': ['100.88.1.2'],
            'recommended_host': 'eno-mac.tailnet.ts.net',
          };
        }
        if (path == '/admin/mobile/tailscale/serve') {
          return {
            'ok': true,
            'status': {
              'installed': true,
              'connected': true,
              'serve_enabled': true,
            },
          };
        }
        if (path == '/admin/mobile/sessions') {
          return {
            'active_count': 1,
            'queue_depth': 0,
            'requests': [
              {
                'turn_id': 'turn-42',
                'model_id': 'gemma-2-2b-it-4bit',
                'device_id': 'iphone-1',
                'status': 'started',
                'elapsed_ms': 420,
              },
            ],
          };
        }
        if (path == '/admin/mobile/conversations') {
          return {
            'conversations': [
              {
                'id': 'local-1',
                'title': 'Private chat',
                'message_count': 4,
              },
            ],
          };
        }
        if (path == '/admin/mobile/diagnostics') {
          return {
            'entries': [
              {
                'ts': '2026-12-01T12:00:00Z',
                'level': 'INFO',
                'subsystem': 'gateway',
                'event': 'inference.completed',
              },
            ],
          };
        }
        if (path == '/admin/mobile/invitation') {
          return {
            'token': 'tailnet-token',
            'host': body?['host_override'] ?? 'localhost',
            'port': 8443,
            'cert_sha256': 'a' * 64,
            'expires_at': DateTime.now()
                .add(const Duration(minutes: 5))
                .toIso8601String(),
          };
        }
        return {'status': 'cancelled'};
      }

      session.activate(
        (path, {method = 'GET'}) => handle(path, method: method),
        jsonRequest: handle,
      );

      await session.refreshControlCentre();
      expect(session.modelCapabilities?['active_model'], 'gemma-2-2b-it-4bit');
      expect(session.tailscale?['magic_dns_name'], 'eno-mac.tailnet.ts.net');
      expect(session.scheduler?['active_count'], 1);
      expect(session.localConversations.length, 1);
      expect(session.diagnostics.length, 1);

      await session.selectModel('qwen2.5-7b-instruct-4bit');
      expect(session.modelCapabilities?['active_model'], 'qwen2.5-7b-instruct-4bit');

      await session.enableTailscaleServe(mode: 'tls_passthrough', httpsPort: 8443);
      expect(session.tailscale?['serve_enabled'], isTrue);

      await session.invite(hostOverride: 'eno-mac.tailnet.ts.net');
      expect(session.invitation?['host'], 'eno-mac.tailnet.ts.net');

      await session.cancelRequest('turn-42');
      expect(calls, contains('POST /admin/mobile/requests/turn-42/cancel'));

      await session.unloadModels();
      expect(calls, contains('POST /admin/mobile/models/unload'));
    },
  );
}
