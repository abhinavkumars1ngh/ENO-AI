import 'dart:async';
import 'dart:convert';
import 'dart:io';

const googleModelChoices = {
  'Gemma 4 · 26B': 'gemma-4-26b-a4b-it',
  'Gemma 4 · 31B': 'gemma-4-31b-it',
  'Gemini 4 Live': 'gemini-4-live',
};

bool hostedGemma4(String model) =>
    model.startsWith('gemma-4-') && RegExp(r'^[a-z0-9-]+$').hasMatch(model);

class GoogleTurnInput {
  GoogleTurnInput(List<Map<String, Object>> messages) {
    for (final message in messages) {
      final content = message['content'];
      if (message['role'] == 'system') {
        instructions.add(content as String);
        continue;
      }
      final parts = <Map<String, Object>>[];
      if (content is String) {
        parts.add({'text': content});
      } else {
        for (final part in content as List) {
          if (part['type'] == 'text') {
            parts.add({'text': part['text'] as String});
          } else if (part['type'] == 'image_url') {
            final data = UriData.parse(part['image_url']['url'] as String);
            parts.add({
              'inlineData': {
                'mimeType': data.mimeType,
                'data': data.contentText,
              },
            });
          } else {
            throw const FormatException('Unsupported message part');
          }
        }
      }
      turns.add({
        'role': message['role'] == 'assistant' ? 'model' : 'user',
        'parts': parts,
      });
    }
  }

  final instructions = <String>[];
  final turns = <Map<String, Object>>[];
  Map<String, Object> get system => {
    'parts': [
      {'text': instructions.join('\n')},
    ],
  };

  int get budget {
    final parts = turns.last['parts'] as List;
    final question = parts.map((part) => part['text'] ?? '').join(' ');
    final detailed = RegExp(
      r'\b(detail(?:ed)?|step.by.step|explain|essay|code|table|chart|compare|list|plan|thorough|comprehensive)\b',
      caseSensitive: false,
    );
    final academic = instructions.any(
      (s) => s.contains('mode is Academic') || s.contains('Mode: Academic'),
    );
    return academic || detailed.hasMatch(question) ? 1024 : 128;
  }

  Map<String, Object> get gemmaPayload => {
    'systemInstruction': system,
    'contents': turns,
    'generationConfig': {
      'maxOutputTokens': budget,
      'thinkingConfig': {'thinkingLevel': 'MINIMAL'},
    },
  };
}

String gemmaAnswer(Map response) {
  final candidates = response['candidates'];
  if (candidates is List && candidates.isNotEmpty) {
    final parts = candidates.first['content']?['parts'];
    if (parts is List) {
      final text = parts
          .whereType<Map>()
          .where((p) => p['thought'] != true)
          .map((p) => p['text'])
          .whereType<String>()
          .join()
          .trim();
      if (text.isNotEmpty) return text;
    }
  }
  throw const FormatException('Google returned no answer');
}

// A single Live turn fits the same cancel/retry and history boundaries as chat.
Future<String> googleLiveReply(WebSocket socket, GoogleTurnInput input) async {
  socket.add(
    jsonEncode({
      'setup': {
        'model': 'models/gemini-4-live',
        'systemInstruction': input.system,
        'generationConfig': {
          'responseModalities': ['AUDIO'],
        },
        'outputAudioTranscription': {},
      },
    }),
  );
  var sent = false;
  final answer = StringBuffer();
  await for (final frame in socket) {
    final event =
        jsonDecode(frame is String ? frame : utf8.decode(frame as List<int>))
            as Map;
    if (event.containsKey('setupComplete') && !sent) {
      sent = true;
      socket.add(
        jsonEncode({
          'clientContent': {'turns': input.turns, 'turnComplete': true},
        }),
      );
    }
    final content = event['serverContent'];
    if (content is! Map) continue;
    final fragment = content['outputTranscription']?['text'];
    if (fragment is String) answer.write(fragment);
    if (answer.length > 16000) throw const FormatException('Reply too long');
    if (content['interrupted'] == true) {
      throw const FormatException('Live turn interrupted');
    }
    if (content['turnComplete'] == true &&
        answer.toString().trim().isNotEmpty) {
      return answer.toString().trim();
    }
    if (content['turnComplete'] == true) break;
  }
  throw const FormatException('Live session ended without a reply');
}
