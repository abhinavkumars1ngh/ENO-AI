import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:eno_core/eno_core.dart';
import 'inference_provider.dart';

class ShortcutFailure implements Exception {
  const ShortcutFailure(this.description);
  final String description;
}

/// One background Siri turn. Shares the app's certificate checks and device
/// transport. Siri owns playback, so this connection requests text only.
Future<String> localShortcutAnswer(
  LocalPairingConfig config,
  String question, {
  required String persona,
  required String mode,
  Uint8List? jpeg,
  LocalGatewayTransport? transport,
}) async {
  final gateway = transport ?? PinnedGatewayTransport();
  final socket = await gateway.openSocket(config);
  final frames = StreamIterator(socket.stream);
  final watch = Stopwatch()..start();
  final turn =
      'siri-${Random.secure().nextInt(1 << 32)}-${DateTime.now().microsecondsSinceEpoch}';
  String? session;
  var sequence = 0;
  void send(String type, Map<String, dynamic> payload) {
    socket.sendJson({
      'v': 1,
      'type': type,
      'id': '$turn-${++sequence}',
      'payload': payload,
      'session_id': ?session,
      if (type == 'chat_submit') 'turn_id': turn,
    });
  }

  Future<Map<String, dynamic>> next() async {
    if (!await frames.moveNext().timeout(
      const Duration(seconds: 50) - watch.elapsed,
    )) {
      throw ShortcutFailure(switch (socket.closeCode) {
        4009 => 'Another ENO session took over. Return to the Home Screen and ask Siri again.',
        4003 => 'The Mac rejected this pairing. Pair again in ENO Local Mode.',
        _ => 'The connection to your Mac closed before the reply arrived.',
      });
    }
    final raw = jsonDecode(frames.current as String) as Map<String, dynamic>;
    DeviceMessage.parse(raw, Direction.server);
    if (raw['type'] == 'error') {
      throw ShortcutFailure(switch (raw['payload']['code']) {
        'model_unavailable' => 'The selected model is unavailable. Choose an installed model in ENO Local Mode.',
        'queue_full' => 'Your Mac is answering other requests. Try again in a moment.',
        'unsupported_modality' => 'The selected Mac model cannot handle this request.',
        _ => 'Your Mac received the request but returned an error. Check the server in ENO.',
      });
    }
    return raw;
  }

  try {
    send('hello', {
      'protocol_versions': [1],
      'platform': 'ios',
      'capabilities': ['text_chat', 'camera_jpeg'],
    });
    if ((await next())['type'] != 'hello') throw StateError('Expected hello');
    send('auth', {
      'device_id': config.deviceId,
      'access_token': config.accessToken,
    });
    final auth = await next();
    if (auth['type'] != 'auth' ||
        auth['payload']['status'] != 'ok' ||
        auth['payload']['device_id'] != config.deviceId) {
      throw StateError('Pairing rejected');
    }
    session = auth['session_id'] as String;
    final attachments = <String>[];
    if (jpeg != null) {
      while (true) {
        final event = await next();
        if (event['session_id'] != session ||
            event['type'] != 'model_capabilities') {
          continue;
        }
        if (event['payload']['vision_available'] != true) {
          return 'Select a vision-capable model on your Mac to ask about a photo.';
        }
        break;
      }
      final upload = await gateway.uploadAttachment(
        config,
        conversationId: config.conversationId,
        filename: 'photo.jpg',
        mimeType: 'image/jpeg',
        bytes: jpeg,
      );
      attachments.add(upload['asset_id'] as String);
    }
    send('chat_submit', {
      'conversation_id': config.conversationId,
      'text': question,
      'persona': persona,
      'mode': mode,
      'attachments': attachments,
      'want_audio': false,
      if (config.selectedModel != null) 'model_id': config.selectedModel,
    });
    final answer = StringBuffer();
    while (true) {
      final event = await next();
      if (event['session_id'] != session || event['turn_id'] != turn) continue;
      final payload = event['payload'] as Map;
      if (event['type'] == 'assistant_text_delta') {
        answer.write(payload['text'] as String);
        if (answer.length > 16000) throw StateError('Reply too long');
      }
      if (event['type'] == 'turn_status') {
        if (payload['status'] == 'completed' &&
            answer.toString().trim().isNotEmpty) {
          return answer.toString().trim();
        }
        if (['completed', 'failed', 'cancelled'].contains(payload['status'])) {
          throw StateError('No reply');
        }
      }
    }
  } finally {
    try {
      await socket.close();
    } finally {
      await frames.cancel();
    }
  }
}
