// Launched by the Python integration test against both real listeners.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:eno_core/eno_core.dart';

Future<void> main() async {
  final config =
      jsonDecode(await stdin.transform(utf8.decoder).join())
          as Map<String, dynamic>;
  final host = config['host'] as String, pin = config['cert_sha256'] as String;
  final port = config['port'] as int, token = config['token'] as String;
  final wrong = PinnedClient(host, port, '0' * 64),
      right = PinnedClient(host, port, pin);
  try {
    var rejected = false;
    try {
      await wrong.pair(token);
    } catch (_) {
      rejected = true;
    }
    if (!rejected) throw StateError('Wrong certificate accepted');
    rejected = false;
    try {
      final socket = await wrong.connect();
      await socket.close();
    } catch (_) {
      rejected = true;
    }
    if (!rejected) throw StateError('Wrong WebSocket certificate accepted');
    final credential = await right.pair(token);
    final socket = await right.connect();
    final stream = StreamIterator<dynamic>(socket);
    try {
      socket.add(
        jsonEncode({
          'v': 1,
          'type': 'hello',
          'id': 'dart-hello',
          'payload': {
            'protocol_versions': [1],
            'platform': 'android',
            'capabilities': ['echo'],
          },
        }),
      );
      await stream.moveNext();
      DeviceMessage.parse(
        jsonDecode(stream.current as String) as Map<String, dynamic>,
        Direction.server,
      );
      socket.add(
        jsonEncode({
          'v': 1,
          'type': 'auth',
          'id': 'dart-auth',
          'payload': {
            'device_id': credential['device_id'],
            'access_token': credential['access_token'],
          },
        }),
      );
      await stream.moveNext();
      final auth = DeviceMessage.parse(
        jsonDecode(stream.current as String) as Map<String, dynamic>,
        Direction.server,
      );
      await stream.moveNext();
      socket.add(
        jsonEncode({
          'v': 1,
          'type': 'ping',
          'id': 'dart-ping',
          'session_id': auth.sessionId,
          'payload': {'nonce': 'dart-echo'},
        }),
      );
      await stream.moveNext();
      final pong = DeviceMessage.parse(
        jsonDecode(stream.current as String) as Map<String, dynamic>,
        Direction.server,
      );
      if (pong is! PongMessage || pong.nonce != 'dart-echo')
        throw StateError('Invalid echo');
      print('Dart pinned pair, wrong-cert rejection, authenticated echo: PASS');
    } finally {
      await socket.close();
      await stream.cancel();
    }
  } finally {
    wrong.close();
    right.close();
  }
}
