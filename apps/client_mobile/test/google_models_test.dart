import 'dart:convert';
import 'dart:io';
import 'package:eno_mobile/cloud.dart';
import 'package:eno_mobile/google_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'cloud_transport_test.dart' show RedirectForTest;

void main() {
  final messages = cloudMessages('Eno', 'Normal', const [
    ChatLine(true, 'Hi'),
    ChatLine(false, 'Hello'),
  ], 'How are you?');
  test(
    'hosted Gemma uses native roles, minimal thinking and short default budget',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = HttpClient();
      final served = server.first.then((request) async {
        expect(request.headers.value('x-goog-api-key'), 'fixture');
        final body = jsonDecode(await utf8.decoder.bind(request).join());
        expect(body['generationConfig'], {
          'maxOutputTokens': 128,
          'thinkingConfig': {'thinkingLevel': 'MINIMAL'},
        });
        expect(body['contents'][1]['role'], 'model');
        request.response.write(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'private reasoning', 'thought': true},
                    {'text': 'Doing well.'},
                  ],
                },
              },
            ],
          }),
        );
        await request.response.close();
      });
      try {
        await HttpOverrides.runZoned(
          () async {
            final answer = CloudTurn().send(
              'fixture',
              'gemma-4-26b-a4b-it',
              messages,
              provider: CloudProvider.gemini,
            );
            await served;
            expect(await answer, 'Doing well.');
          },
          createHttpClient: (_) => RedirectForTest(
            client,
            server.port,
            'https://generativelanguage.googleapis.com/v1beta/models/gemma-4-26b-a4b-it:generateContent',
          ),
        );
      } finally {
        client.close(force: true);
        await server.close(force: true);
      }
      expect(
        GoogleTurnInput(
          cloudMessages(
            'Eno',
            'Normal',
            [],
            'Explain photosynthesis in detail',
          ),
        ).budget,
        1024,
      );
      expect(
        GoogleTurnInput(
          cloudMessages('Eno', 'Academic', [], 'What is entropy?'),
        ).budget,
        1024,
      );
    },
  );
  test(
    'Live setup precedes turn submission and only the output transcript reaches chat',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final served = server.first.then((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        await for (final frame in ws) {
          final event = jsonDecode(frame as String);
          if (event.containsKey('setup')) {
            expect(event['setup']['model'], 'models/gemini-4-live');
            expect(event['setup']['outputAudioTranscription'], {});
            ws.add('{"setupComplete":{}}');
          } else {
            expect(event['clientContent']['turns'][1]['role'], 'model');
            ws.add(
              utf8.encode(
                '{"serverContent":{"outputTranscription":{"text":"Hi"}}}',
              ),
            );
            ws.add(
              '{"serverContent":{"outputTranscription":{"text":" there"},"turnComplete":true}}',
            );
            break;
          }
        }
        await ws.close();
      });
      final socket = await WebSocket.connect('ws://127.0.0.1:${server.port}');
      try {
        expect(
          await googleLiveReply(socket, GoogleTurnInput(messages)),
          'Hi there',
        );
      } finally {
        await socket.close();
        await served;
        await server.close(force: true);
      }
    },
  );
}
