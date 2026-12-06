import 'dart:convert';
import 'dart:io';
import 'package:eno_mobile/cloud.dart';
import 'package:flutter_test/flutter_test.dart';

// Capture the production URL, then route only this test's synthetic traffic to
// an ephemeral loopback HTTP listener. The real request and response IO run.
class RedirectForTest implements HttpClient {
  final HttpClient client;
  final int port;
  final String expected;
  RedirectForTest(
    this.client,
    this.port, [
    this.expected = 'https://api.modeluxai.com/v1/chat/completions',
  ]);
  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    expect(url.toString(), expected);
    return client.postUrl(Uri.parse('http://127.0.0.1:$port/test'));
  }

  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;
  @override
  void close({bool force = false}) => client.close(force: force);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  const destinations = {
    CloudProvider.gemini:
        'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
    CloudProvider.groq: 'https://api.groq.com/openai/v1/chat/completions',
    CloudProvider.openrouter: 'https://openrouter.ai/api/v1/chat/completions',
    CloudProvider.claude: 'https://api.anthropic.com/v1/messages',
  };
  for (final entry in destinations.entries) {
    test('${entry.key.label} sends a photo to its own endpoint', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = HttpClient();
      final claude = entry.key == CloudProvider.claude;
      final served = server.first.then((r) async {
        expect(
          r.headers.value('authorization'),
          claude ? isNull : 'Bearer demo',
        );
        expect(r.headers.value('x-api-key'), claude ? 'demo' : isNull);
        final body = jsonDecode(await utf8.decoder.bind(r).join());
        expect(body['model'], 'account-model');
        final image = body['messages'].last['content'].last;
        if (claude) {
          expect(r.headers.value('anthropic-version'), '2023-06-01');
          expect(body['system'], 'prompt');
          expect(body['messages'].length, 1);
          expect(image['source'], {
            'type': 'base64',
            'media_type': 'image/jpeg',
            'data': '/9g=',
          });
          r.response.write(
            '{"content":[{"type":"thinking","thinking":"private"},{"type":"text","text":"Hello"}]}',
          );
        } else {
          expect(image['image_url']['url'], 'data:image/jpeg;base64,/9g=');
          r.response.write('{"choices":[{"message":{"content":"Hello"}}]}');
        }
        await r.response.close();
      });
      try {
        await HttpOverrides.runZoned(
          () async {
            final answer = CloudTurn().send('demo', 'account-model', [
              {'role': 'system', 'content': 'prompt'},
              {
                'role': 'user',
                'content': [
                  {'type': 'text', 'text': 'Describe'},
                  {
                    'type': 'image_url',
                    'image_url': {'url': 'data:image/jpeg;base64,/9g='},
                  },
                ],
              },
            ], provider: entry.key);
            await served;
            expect(await answer, 'Hello');
          },
          createHttpClient: (_) =>
              RedirectForTest(client, server.port, entry.value),
        );
      } finally {
        client.close(force: true);
        await server.close(force: true);
      }
    });
  }
  for (final code in [200, 307, 401, 402, 403, 429, 503]) {
    test('HTTP $code is handled without retries or redirect', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = HttpClient();
      var requests = 0;
      final listener = server.listen((r) async {
        requests++;
        expect(r.headers.value('authorization'), 'Bearer test-only');
        final data = jsonDecode(await utf8.decoder.bind(r).join());
        expect(data['model'], 'demo');
        r.response.statusCode = code;
        if (code == 307) r.response.headers.set('location', '/redirected');
        r.response.write(
          code == 200
              ? '{"choices":[{"message":{"content":"Hello"}}]}'
              : code == 403
              ? '{"error":{"reason":"event_not_eligible","code":1022,"message":"sensitive provider body"}}'
              : 'sensitive provider body',
        );
        await r.response.close();
      });
      try {
        await HttpOverrides.runZoned(() async {
          final response = CloudTurn().send('test-only', 'demo', [
            {'role': 'user', 'content': 'hello'},
          ]);
          if (code == 200) {
            expect(await response, 'Hello');
          } else {
            await expectLater(
              response,
              throwsA(
                isA<CloudFailure>().having(
                  (e) => e.message,
                  'safe message',
                  code == 403
                      ? allOf(
                          contains('Telegram'),
                          isNot(contains('sensitive')),
                        )
                      : isNot(contains('sensitive')),
                ),
              ),
            );
          }
        }, createHttpClient: (_) => RedirectForTest(client, server.port));
        expect(requests, 1);
      } finally {
        await server.close(force: true);
        await listener.cancel();
        client.close(force: true);
      }
    });
  }
}
