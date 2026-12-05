import 'dart:convert';
import 'dart:typed_data';
import 'schema.g.dart';

final _schema = jsonDecode(deviceSchemaJson) as Map<String, dynamic>;

enum Direction { client, server }

Never _invalid() =>
    throw const FormatException('Invalid device protocol message');

void _validate(
  dynamic value,
  Map<String, dynamic> rule,
  Map<String, dynamic> root,
) {
  if (rule['\$ref'] case final String ref) {
    dynamic resolved = root;
    for (final part in ref.substring(2).split('/')) {
      resolved = resolved[part];
    }
    _validate(value, Map<String, dynamic>.from(resolved as Map), root);
    return;
  }
  final choices = rule['anyOf'] ?? rule['oneOf'];
  if (choices is List) {
    var valid = 0;
    for (final choice in choices) {
      try {
        _validate(value, Map<String, dynamic>.from(choice as Map), root);
        valid++;
      } on FormatException {
        /* try next schema variant */
      }
    }
    if (valid == 0 || rule.containsKey('oneOf') && valid != 1) _invalid();
    return;
  }
  if (rule.containsKey('const') && value != rule['const']) _invalid();
  if (rule['enum'] is List && !(rule['enum'] as List).contains(value))
    _invalid();
  final type = rule['type'];
  if (type == 'null') {
    if (value != null) _invalid();
    return;
  }
  if (type == 'string') {
    if (value is! String) _invalid();
    if (value.length < (rule['minLength'] as int? ?? 0) ||
        value.length > (rule['maxLength'] as int? ?? 2147483647))
      _invalid();
    if (rule['pattern'] case final String pattern) {
      if (!RegExp(pattern).hasMatch(value)) _invalid();
    }
  } else if (type == 'integer' || type == 'number') {
    if (type == 'integer' ? value is! int : value is! num) _invalid();
    if (rule['minimum'] case final num minimum) {
      if ((value as num) < minimum) _invalid();
    }
    if (rule['maximum'] case final num maximum) {
      if ((value as num) > maximum) _invalid();
    }
  } else if (type == 'boolean') {
    if (value is! bool) _invalid();
  } else if (type == 'array') {
    if (value is! List) _invalid();
    if (value.length < (rule['minItems'] as int? ?? 0) ||
        value.length > (rule['maxItems'] as int? ?? 2147483647))
      _invalid();
    for (final item in value) {
      _validate(item, Map<String, dynamic>.from(rule['items'] as Map), root);
    }
  } else if (type == 'object') {
    if (value is! Map<String, dynamic>) _invalid();
    final fields = (rule['properties'] as Map?) ?? {};
    for (final key in (rule['required'] as List?) ?? []) {
      if (!value.containsKey(key)) _invalid();
    }
    for (final entry in value.entries) {
      if (!fields.containsKey(entry.key)) {
        if (rule['additionalProperties'] == false) _invalid();
      } else {
        _validate(
          entry.value,
          Map<String, dynamic>.from(fields[entry.key] as Map),
          root,
        );
      }
    }
  }
}

const _turnTypes = {
  'audio_start',
  'audio_end',
  'transcript',
  'assistant_text_delta',
  'interrupt',
  'tool_request',
  'tool_result',
  'chat_submit',
  'turn_status',
  'image_progress',
  'image_completed',
};
const _serverOnly = {
  'state',
  'transcript',
  'assistant_text_delta',
  'tool_request',
  'toast',
  'model_capabilities',
  'turn_status',
  'image_progress',
  'image_completed',
  'sync_event',
};
const _clientOnly = {
  'tool_result',
  'chat_submit',
  'models_list',
  'model_select',
  'conversation_subscribe',
};

/// Sealed envelopes, validated against the schema generated from Pydantic.
/// Payloads are immutable JSON; subtype getters expose common typed fields.
sealed class DeviceMessage {
  DeviceMessage(Map<String, dynamic> data)
    : _data = _freeze(data) as Map<String, dynamic>;
  final Map<String, dynamic> _data;
  String get type => _data['type'] as String;
  String get id => _data['id'] as String;
  String? get sessionId => _data['session_id'] as String?;
  String? get turnId => _data['turn_id'] as String?;
  Map<String, dynamic> get payload => _data['payload'] as Map<String, dynamic>;
  Map<String, dynamic> toJson() =>
      jsonDecode(jsonEncode(_data)) as Map<String, dynamic>;

  static DeviceMessage parse(Map<String, dynamic> data, Direction direction) {
    _validate(
      data,
      Map<String, dynamic>.from(_schema['controls'] as Map),
      Map<String, dynamic>.from(_schema['controls'] as Map),
    );
    final type = data['type'] as String;
    final p = data['payload'] as Map<String, dynamic>;
    final client = direction == Direction.client;
    if (_turnTypes.contains(type) && data['turn_id'] == null) _invalid();
    if (!_turnTypes.contains(type) &&
        !{'state', 'error'}.contains(type) &&
        data['turn_id'] != null)
      _invalid();
    if (type != 'hello' &&
        !(type == 'auth' && client) &&
        data['session_id'] == null)
      _invalid();
    if (type == 'hello' &&
        (data['session_id'] != null ||
            (!client) != (p['platform'] == 'macos') ||
            (!client) != (p['server_id'] != null)))
      _invalid();
    if (type == 'auth') {
      if (client != p.containsKey('access_token') ||
          client && data['session_id'] != null)
        _invalid();
      if (!client && data['session_id'] != p['session_id']) _invalid();
    }
    if (client && _serverOnly.contains(type) ||
        !client && _clientOnly.contains(type))
      _invalid();
    if (type == 'audio_start' &&
        p['sample_rate_hz'] != (client ? 16000 : 24000))
      _invalid();
    if (type == 'interrupt' && (!client) != (p['ack'] == true)) _invalid();
    if (type == 'chat_submit') {
      final text = (p['text'] as String).trim();
      final attachments = (p['attachments'] as List?) ?? const [];
      if (text.isEmpty && attachments.isEmpty) _invalid();
    }
    if (type == 'tool_request') {
      final rule = Map<String, dynamic>.from(
        (_schema['tool_arguments'] as Map)[p['name']] as Map,
      );
      _validate(p['arguments'], rule, rule);
    }
    if (type == 'tool_result') _validateResult(p);
    return switch (type) {
      'hello' => HelloMessage._(data),
      'auth' => AuthMessage._(data),
      'state' => StateMessage._(data),
      'audio_start' => AudioStartMessage._(data),
      'audio_end' => AudioEndMessage._(data),
      'transcript' => TranscriptMessage._(data),
      'assistant_text_delta' => TextDeltaMessage._(data),
      'interrupt' => InterruptMessage._(data),
      'tool_request' => ToolRequestMessage._(data),
      'tool_result' => ToolResultMessage._(data),
      'chat_submit' => ChatSubmitMessage._(data),
      'models_list' => ModelsListMessage._(data),
      'model_select' => ModelSelectMessage._(data),
      'conversation_subscribe' => ConversationSubscribeMessage._(data),
      'model_capabilities' => ModelCapabilitiesMessage._(data),
      'turn_status' => TurnStatusMessage._(data),
      'image_progress' => ImageProgressMessage._(data),
      'image_completed' => ImageCompletedMessage._(data),
      'sync_event' => SyncEventMessage._(data),
      'toast' => ToastMessage._(data),
      'error' => ErrorMessage._(data),
      'ping' => PingMessage._(data),
      'pong' => PongMessage._(data),
      _ => _invalid(),
    };
  }
}

dynamic _freeze(dynamic v) {
  if (v is Map<String, dynamic>)
    return Map<String, dynamic>.unmodifiable(
      v.map((k, value) => MapEntry(k, _freeze(value))),
    );
  if (v is List) return List<dynamic>.unmodifiable(v.map(_freeze));
  return v;
}

void _validateResult(Map<String, dynamic> p) {
  final result = p['result'] as Map<String, dynamic>;
  if (p['status'] != 'ok') {
    if (result.isNotEmpty) _invalid();
    return;
  }
  final fields = switch (p['name']) {
    'remember' => {'memory_id': 'string'},
    'forget' => {'deleted': 'boolean'},
    'set_reminder' => {'notification_id': 'string', 'scheduled_at': 'string'},
    'get_time' => {'now': 'string', 'timezone': 'string'},
    'read_health' => {'authorized': 'boolean', 'summary': 'string'},
    'manage_planner' => {'authorized': 'boolean', 'summary': 'string'},
    _ => null,
  };
  if (fields != null) {
    if (result.length != fields.length) _invalid();
    for (final entry in fields.entries)
      _validate(result[entry.key], {'type': entry.value}, {});
    return;
  }
  if (result.length != 1 || result['image'] is! Map<String, dynamic>)
    _invalid();
  final image = result['image'] as Map<String, dynamic>;
  if (image.length != 4 ||
      image['mime'] != 'image/jpeg' ||
      image['data_base64'] is! String)
    _invalid();
  for (final k in ['width', 'height']) {
    if (image[k] is! int || image[k] < 1 || image[k] > 1024) _invalid();
  }
  Uint8List bytes;
  try {
    bytes = base64Decode(image['data_base64'] as String);
  } catch (_) {
    _invalid();
  }
  if (bytes.length < 4 ||
      bytes.length > 1048576 ||
      bytes[0] != 255 ||
      bytes[1] != 216 ||
      bytes[bytes.length - 2] != 255 ||
      bytes.last != 217)
    _invalid();
  // Structural JPEG SOF validation; Mac additionally verifies using an image decoder.
  var offset = 2;
  var dimensions = false;
  while (offset + 4 <= bytes.length && bytes[offset] == 255) {
    final marker = bytes[offset + 1];
    if (marker == 218 || marker == 217) break;
    final length = bytes[offset + 2] * 256 + bytes[offset + 3];
    if (length < 2 || offset + 2 + length > bytes.length) _invalid();
    if ({192, 193, 194}.contains(marker)) {
      if (length < 8) _invalid();
      if (bytes[offset + 5] * 256 + bytes[offset + 6] != image['height'] ||
          bytes[offset + 7] * 256 + bytes[offset + 8] != image['width'])
        _invalid();
      dimensions = true;
    }
    offset += length + 2;
  }
  if (!dimensions) _invalid();
}

final class HelloMessage extends DeviceMessage {
  HelloMessage._(super.data);
  String get platform => payload['platform'] as String;
  List<String> get capabilities =>
      (payload['capabilities'] as List).cast<String>();
}

final class AuthMessage extends DeviceMessage {
  AuthMessage._(super.data);
  String get deviceId => payload['device_id'] as String;
}

final class StateMessage extends DeviceMessage {
  StateMessage._(super.data);
  String get state => payload['state'] as String;
  String? get reason => payload['reason'] as String?;
}

final class AudioStartMessage extends DeviceMessage {
  AudioStartMessage._(super.data);
  int get streamId => payload['stream_id'] as int;
  int get sampleRateHz => payload['sample_rate_hz'] as int;
  int get frameMs => payload['frame_ms'] as int;
}

final class AudioEndMessage extends DeviceMessage {
  AudioEndMessage._(super.data);
  int get streamId => payload['stream_id'] as int;
  int get finalSeq => payload['final_seq'] as int;
  String get reason => payload['reason'] as String;
}

final class TranscriptMessage extends DeviceMessage {
  TranscriptMessage._(super.data);
  String get text => payload['text'] as String;
  bool get isFinal => payload['final'] as bool;
}

final class TextDeltaMessage extends DeviceMessage {
  TextDeltaMessage._(super.data);
  String get text => payload['text'] as String;
  int get seq => payload['seq'] as int;
  bool get isFinal => payload['final'] as bool;
}

final class InterruptMessage extends DeviceMessage {
  InterruptMessage._(super.data);
  String get reason => payload['reason'] as String;
}

final class ToolRequestMessage extends DeviceMessage {
  ToolRequestMessage._(super.data);
  String get toolCallId => payload['tool_call_id'] as String;
  String get name => payload['name'] as String;
  Map<String, dynamic> get arguments =>
      payload['arguments'] as Map<String, dynamic>;
}

final class ToolResultMessage extends DeviceMessage {
  ToolResultMessage._(super.data);
  String get toolCallId => payload['tool_call_id'] as String;
  String get name => payload['name'] as String;
  String get status => payload['status'] as String;
  Map<String, dynamic> get result =>
      Map<String, dynamic>.from(payload['result'] as Map);
}

final class ChatSubmitMessage extends DeviceMessage {
  ChatSubmitMessage._(super.data);
  String get text => payload['text'] as String;
  String? get conversationId => payload['conversation_id'] as String?;
  String? get modelId => payload['model_id'] as String?;
}

final class ModelsListMessage extends DeviceMessage {
  ModelsListMessage._(super.data);
}

final class ModelSelectMessage extends DeviceMessage {
  ModelSelectMessage._(super.data);
  String get modelId => payload['model_id'] as String;
}

final class ConversationSubscribeMessage extends DeviceMessage {
  ConversationSubscribeMessage._(super.data);
  String get conversationId => payload['conversation_id'] as String;
}

final class ModelCapabilitiesMessage extends DeviceMessage {
  ModelCapabilitiesMessage._(super.data);
  String get activeModel => payload['active_model'] as String;
  bool get visionAvailable => payload['vision_available'] as bool;
  bool get imageGenAvailable => payload['image_generation_available'] as bool;
  bool get sttAvailable => payload['stt_available'] as bool;
  bool get ttsAvailable => payload['tts_available'] as bool;
  List<Map<String, dynamic>> get models => (payload['models'] as List)
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();
}

final class TurnStatusMessage extends DeviceMessage {
  TurnStatusMessage._(super.data);
  String get status => payload['status'] as String;
  String? get conversationId => payload['conversation_id'] as String?;
  String? get modelId => payload['model_id'] as String?;
  int? get queuePosition => payload['queue_position'] as int?;
  int? get ttftMs => payload['ttft_ms'] as int?;
  int? get elapsedMs => payload['elapsed_ms'] as int?;
  double? get tokensPerSec => (payload['tokens_per_sec'] as num?)?.toDouble();
}

final class ImageProgressMessage extends DeviceMessage {
  ImageProgressMessage._(super.data);
  double get progress => (payload['progress'] as num).toDouble();
}

final class ImageCompletedMessage extends DeviceMessage {
  ImageCompletedMessage._(super.data);
  String get assetId => payload['asset_id'] as String;
  String get mime => payload['mime'] as String;
  int get width => payload['width'] as int;
  int get height => payload['height'] as int;
}

final class SyncEventMessage extends DeviceMessage {
  SyncEventMessage._(super.data);
  String get action => payload['action'] as String;
  String get conversationId => payload['conversation_id'] as String;
  String? get requestId => payload['request_id'] as String?;
  String? get role => payload['role'] as String?;
  String? get text => payload['text'] as String?;
  int? get seq => payload['seq'] as int?;
  String? get senderDeviceId => payload['sender_device_id'] as String?;
}

final class ToastMessage extends DeviceMessage {
  ToastMessage._(super.data);
  String get message => payload['message'] as String;
}

final class ErrorMessage extends DeviceMessage {
  ErrorMessage._(super.data);
  String get code => payload['code'] as String;
  String get message => payload['message'] as String;
  bool get retryable => payload['retryable'] as bool;
}

final class PingMessage extends DeviceMessage {
  PingMessage._(super.data);
  String get nonce => payload['nonce'] as String;
}

final class PongMessage extends DeviceMessage {
  PongMessage._(super.data);
  String get nonce => payload['nonce'] as String;
}

final class AudioFrame {
  AudioFrame(this.streamId, this.sequence, this.pcm);
  final int streamId, sequence;
  final Uint8List pcm;

  static Uint8List encode({
    required int streamId,
    required int sequence,
    required Uint8List pcm,
    required Direction direction,
  }) {
    if (streamId <= 0 ||
        sequence < 0 ||
        pcm.length > 131056 ||
        pcm.length.isOdd) {
      _invalid();
    }
    final out = Uint8List(16 + pcm.length);
    final h = ByteData.sublistView(out);
    h.setUint16(0, 0x454e);
    out[2] = 1;
    out[3] = direction == Direction.client ? 1 : 2;
    h.setUint32(4, streamId);
    h.setUint32(8, sequence);
    h.setUint32(12, pcm.length);
    out.setRange(16, out.length, pcm);
    return out;
  }

  static AudioFrame parse(Uint8List bytes, Direction direction) {
    if (bytes.length < 16 || bytes.length > 131072) _invalid();
    final h = ByteData.sublistView(bytes);
    final size = h.getUint32(12);
    if (h.getUint16(0) != 0x454e ||
        bytes[2] != 1 ||
        bytes[3] != (direction == Direction.client ? 1 : 2) ||
        h.getUint32(4) == 0 ||
        size != bytes.length - 16 ||
        size.isOdd)
      _invalid();
    return AudioFrame(
      h.getUint32(4),
      h.getUint32(8),
      Uint8List.fromList(bytes.sublist(16)),
    );
  }
}
