import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'google_models.dart';

const visionModel = 'bansos/deepseek-v4.1-flash';
const cameraRequest = '[[ENO_CAMERA_REQUEST]]';

final _cameraRequestTag = RegExp(
  r'\[\[?\s*ENO_CAMERA_REQUEST\s*\]?\]',
  caseSensitive: false,
);

/// Strips internal camera-request markers from model replies so they are never
/// displayed or spoken to the user, and reports whether a camera capture was requested.
({bool requested, String cleanText}) parseCameraRequest(String raw) {
  final requested = _cameraRequestTag.hasMatch(raw);
  final cleanText = raw
      .replaceAll(_cameraRequestTag, '')
      .replaceAll(RegExp(r'[ \t]+\n'), '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
  return (requested: requested, cleanText: cleanText);
}

enum CloudProvider {
  modeluxai('ModelUXAI', 'https://api.modeluxai.com/v1/chat/completions'),
  gemini(
    'Google Gemini',
    'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
  ),
  groq('Groq', 'https://api.groq.com/openai/v1/chat/completions'),
  claude('Anthropic Claude', 'https://api.anthropic.com/v1/messages'),
  openrouter('OpenRouter', 'https://openrouter.ai/api/v1/chat/completions');

  const CloudProvider(this.label, this.endpoint);
  final String label, endpoint;

  String photoModel(String model) => this == modeluxai ? visionModel : model;

  Map<String, Object> payload(
    String model,
    List<Map<String, Object>> messages,
  ) {
    if (this != claude) {
      return {
        'model': model,
        'messages': messages,
        'max_tokens': 4096,
        'stream': false,
      };
    }
    Object blocks(Object content) {
      if (content is! List) return content;
      return content.map((part) {
        if (part['type'] != 'image_url') return part;
        final data = UriData.parse(part['image_url']['url'] as String);
        return {
          'type': 'image',
          'source': {
            'type': 'base64',
            'media_type': data.mimeType,
            'data': data.contentText,
          },
        };
      }).toList();
    }

    return {
      'model': model,
      'max_tokens': 4096,
      'system': messages
          .where((m) => m['role'] == 'system')
          .map((m) => m['content'])
          .join('\n'),
      'messages': [
        for (final m in messages)
          if (m['role'] != 'system')
            {'role': m['role'], 'content': blocks(m['content']!)},
      ],
    };
  }
}

class ChatLine {
  final bool user;
  final String text;
  final String? modelBadge;
  final String? metricsBadge;
  final Uint8List? imageBytes;
  final bool cancelled;
  final bool streaming;
  const ChatLine(
    this.user,
    this.text, {
    this.modelBadge,
    this.metricsBadge,
    this.imageBytes,
    this.cancelled = false,
    this.streaming = false,
  });

  ChatLine copyWith({
    String? text,
    String? modelBadge,
    String? metricsBadge,
    Uint8List? imageBytes,
    bool? cancelled,
    bool? streaming,
  }) => ChatLine(
    user,
    text ?? this.text,
    modelBadge: modelBadge ?? this.modelBadge,
    metricsBadge: metricsBadge ?? this.metricsBadge,
    imageBytes: imageBytes ?? this.imageBytes,
    cancelled: cancelled ?? this.cancelled,
    streaming: streaming ?? this.streaming,
  );
}

List<Map<String, Object>> cloudMessages(
  String persona,
  String mode,
  List<ChatLine> history,
  String draft, {
  String instructions = '',
  Uint8List? photo,
  bool allowCameraRequest = false,
}) {
  final language = persona.endsWith('Hinglish')
      ? 'Speak in natural conversational Hindi and English mixed together.'
      : 'Speak in conversational English.';
  final style = mode == 'Academic'
      ? 'Explain carefully, distinguish evidence from inference and help the user learn.'
      : 'Give warm, concise conversational replies.';
  // Never ask the LLM to emit [[ENO_CAMERA_REQUEST]] automatically; small models
  // frequently hallucinate it on normal questions and cause unwanted camera popups.
  // Camera is opened only on explicit user button tap or explicit "take a photo" request.
  const cameraInstruction = '';
  return [
    {
      'role': 'system',
      'content':
          'You are Eno, a personal AI companion. Your persona is $persona and your mode is $mode. $language $style\n$instructions\nFor simple everyday questions, answer concisely in 1-2 sentences without filler. Whenever the user asks for code, a script, a table, a chart, a flowchart/diagram, or detailed steps, ALWAYS deliver the complete, runnable output directly in this reply—never say "I will give it to you" or stop early. For code, always use a complete fenced code block with the language tag (for example ```python). For flowcharts or diagrams, use a ```mermaid fenced block with flowchart TD or flowchart LR and clear A[Label] --> B[Label] edges. For a step-by-step plan use a numbered list. For tables, comparisons or charts use a Markdown pipe table with a header and divider. Keep units in column headers.$cameraInstruction',
    },
    for (final line in history.skip(
      history.length > 12 ? history.length - 12 : 0,
    ))
      {'role': line.user ? 'user' : 'assistant', 'content': line.text},
    {
      'role': 'user',
      'content': photo == null
          ? draft
          : [
              {'type': 'text', 'text': draft},
              {
                'type': 'image_url',
                'image_url': {
                  'url':
                      'data:${photo.length >= 2 && photo[0] == 0xFF && photo[1] == 0xD8 ? 'image/jpeg' : 'image/png'};base64,${base64Encode(photo)}',
                },
              },
            ],
    },
  ];
}

final _stateTag = RegExp(
  r'\[\s*(?:mood|name)\s*:[^\[\]\r\n]*\]',
  caseSensitive: false,
);

String replyText(
  String body, [
  CloudProvider provider = CloudProvider.modeluxai,
]) {
  var data = jsonDecode(body);
  if (provider == CloudProvider.claude &&
      data is Map &&
      data['content'] is List) {
    final text = (data['content'] as List)
        .whereType<Map>()
        .where((b) => b['type'] == 'text')
        .map((b) => b['text'])
        .whereType<String>()
        .join('\n');
    data = {
      'choices': [
        {
          'message': {'content': text},
        },
      ],
    };
  }
  if (data case {
    'choices': [{'message': {'content': final String content}}, ...],
  }) {
    if (content.length <= 32000) {
      final spokenText = content.replaceAll(_stateTag, '').trim();
      if (spokenText.isNotEmpty) return spokenText;
    }
  }
  throw const FormatException('Invalid reply');
}

class CloudFailure implements Exception {
  final String message;
  const CloudFailure(this.message);
}

class CloudTurn {
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  WebSocket? _live;
  bool _cancelled = false;
  void cancel() {
    _cancelled = true;
    unawaited(_live?.close());
    _http.close(force: true);
  }

  Future<String> send(
    String key,
    String model,
    List<Map<String, Object>> messages, {
    CloudProvider provider = CloudProvider.modeluxai,
  }) async {
    try {
      return await _send(
        key,
        model,
        messages,
        provider,
      ).timeout(const Duration(seconds: 60));
    } finally {
      cancel();
    }
  }

  Future<String> _send(
    String key,
    String model,
    List<Map<String, Object>> messages,
    CloudProvider provider,
  ) async {
    if (provider == CloudProvider.gemini && model == 'gemini-4-live') {
      try {
        final socket = await WebSocket.connect(
          'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent',
          headers: {'x-goog-api-key': key},
          customClient: _http,
        );
        if (_cancelled) {
          await socket.close();
          throw const CloudFailure('Live turn stopped.');
        }
        _live = socket;
        return (await googleLiveReply(
          socket,
          GoogleTurnInput(messages),
        )).replaceAll(_stateTag, '').trim();
      } on WebSocketException {
        throw const CloudFailure(
          'Google could not open Gemini Live. Check your AI Studio key and Live API access.',
        );
      } on FormatException {
        throw const CloudFailure(
          'Gemini Live ended without a usable reply. Check model access or retry.',
        );
      }
    }
    final gemma = provider == CloudProvider.gemini && hostedGemma4(model);
    final request = await _http.postUrl(
      gemma
          ? Uri.https(
              'generativelanguage.googleapis.com',
              '/v1beta/models/$model:generateContent',
            )
          : Uri.parse(provider.endpoint),
    );
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    if (gemma) {
      request.headers.set('x-goog-api-key', key);
    } else if (provider == CloudProvider.claude) {
      request.headers.set('x-api-key', key);
      request.headers.set('anthropic-version', '2023-06-01');
    } else {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
    }
    request.add(
      utf8.encode(
        jsonEncode(
          gemma
              ? GoogleTurnInput(messages).gemmaPayload
              : provider.payload(model, messages),
        ),
      ),
    );
    final response = await request.close();
    if (response.statusCode != 200) {
      throw CloudFailure(switch (response.statusCode) {
        401 =>
          '${provider.label} rejected the API key. Check the key saved on this phone.',
        403 =>
          provider == CloudProvider.modeluxai
              ? await _accessFailure(response)
              : '${provider.label} denied model access.',
        402 => 'Check your ${provider.label} balance.',
        429 =>
          '${provider.label} is busy or your quota was reached. Try again later.',
        400 || 404 =>
          'Check the ${provider.label} model ID and whether the model accepts your input.',
        _ => '${provider.label} could not complete this turn.',
      });
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 262144) {
        throw const FormatException('Oversized reply');
      }
      bytes.addAll(chunk);
    }
    if (gemma) {
      return gemmaAnswer(
        jsonDecode(utf8.decode(bytes)) as Map,
      ).replaceAll(_stateTag, '').trim();
    }
    return replyText(utf8.decode(bytes), provider);
  }

  Future<String> _accessFailure(HttpClientResponse response) async {
    const fallback =
        'ModelUXAI denied access. Check model permissions in your dashboard.';
    final bytes = <int>[];
    await for (final part in response) {
      if (bytes.length + part.length > 8192) return fallback;
      bytes.addAll(part);
    }
    try {
      final body = jsonDecode(utf8.decode(bytes));
      final error = body is Map && body['error'] is Map ? body['error'] : body;
      if (error case {'reason': 'event_not_eligible', 'code': 1022}) {
        return 'ModelUXAI requires profile verification for this model. Verify your email and Telegram account, join the required Telegram group, then retry.';
      }
    } on FormatException {
      return fallback;
    }
    return fallback;
  }
}

/// Bound native utterances in UTF-16 code units without splitting surrogate pairs.
Iterable<String> speechChunks(String text, int platformLimit) sync* {
  final limit = platformLimit.clamp(2, 1000);
  var start = 0;
  while (start < text.length) {
    var end = (start + limit).clamp(start, text.length);
    if (end < text.length) {
      if (text.codeUnitAt(end) >= 0xdc00 && text.codeUnitAt(end) <= 0xdfff) {
        end--;
      }
      final space = text.lastIndexOf(' ', end - 1);
      if (space > start) end = space + 1;
    }
    yield text.substring(start, end);
    start = end;
  }
}

class TurnTimings {
  final _milliseconds = <int>[];
  void clear() => _milliseconds.clear();
  String add(int elapsed) {
    _milliseconds.add(elapsed);
    if (_milliseconds.length > 50) _milliseconds.removeAt(0);
    final ordered = List<int>.of(_milliseconds)..sort();
    final n = ordered.length;
    final median = ((ordered[(n - 1) ~/ 2] + ordered[n ~/ 2]) / 2).round();
    final p95 = ordered[(n * .95).ceil() - 1];
    return 'Median ${median}ms · p95 ${p95}ms · $n turns';
  }
}
