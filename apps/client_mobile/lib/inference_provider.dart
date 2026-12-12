import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:eno_core/eno_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'audio/device_pcm.dart';
import 'audio/pcm.dart';
import 'cloud.dart';

enum InferenceMode { cloud, local, inPhone }

enum LocalConnectionStatus {
  disconnected,
  connecting,
  connected,
  modelLoading,
  modelReady,
  generating,
  error,
}

class LocalPairingConfig {
  const LocalPairingConfig({
    required this.host,
    required this.port,
    required this.certSha256,
    required this.trustMode,
    required this.deviceId,
    required this.accessToken,
    required this.conversationId,
    this.selectedModel,
  });

  final String host;
  final int port;
  final String certSha256;
  final TrustMode trustMode;
  final String deviceId;
  final String accessToken;
  final String conversationId;
  final String? selectedModel;

  LocalPairingConfig copyWith({
    String? host,
    int? port,
    String? certSha256,
    TrustMode? trustMode,
    String? deviceId,
    String? accessToken,
    String? conversationId,
    String? selectedModel,
  }) => LocalPairingConfig(
    host: host ?? this.host,
    port: port ?? this.port,
    certSha256: certSha256 ?? this.certSha256,
    trustMode: trustMode ?? this.trustMode,
    deviceId: deviceId ?? this.deviceId,
    accessToken: accessToken ?? this.accessToken,
    conversationId: conversationId ?? this.conversationId,
    selectedModel: selectedModel ?? this.selectedModel,
  );

  Map<String, Object?> toJson() => {
    'host': host,
    'port': port,
    'cert_sha256': certSha256,
    'trust_mode': trustMode.name,
    'device_id': deviceId,
    'access_token': accessToken,
    'conversation_id': conversationId,
    'selected_model': selectedModel,
  };

  static LocalPairingConfig? fromJson(Map<String, dynamic> map) {
    final host = map['host'] as String?;
    final port = map['port'] as int?;
    final cert = map['cert_sha256'] as String? ?? '';
    final devId = map['device_id'] as String?;
    final tok = map['access_token'] as String?;
    if (host == null ||
        host.isEmpty ||
        port == null ||
        devId == null ||
        devId.isEmpty ||
        tok == null ||
        tok.isEmpty) {
      return null;
    }
    final trustName = map['trust_mode'] as String? ?? 'pinnedLeaf';
    final trust = TrustMode.values.firstWhere(
      (t) => t.name == trustName,
      orElse: () => TrustMode.pinnedLeaf,
    );
    return LocalPairingConfig(
      host: host,
      port: port,
      certSha256: cert,
      trustMode: trust,
      deviceId: devId,
      accessToken: tok,
      conversationId:
          (map['conversation_id'] as String?) ??
          'local-${devId.substring(0, min(12, devId.length))}',
      selectedModel: map['selected_model'] as String?,
    );
  }

  /// Parses either a QR invitation JSON payload or an `eno-pair://` URI.
  static ({
    String host,
    int port,
    String certSha256,
    String token,
    TrustMode trustMode,
  })
  parseInvitation(String rawInput, {TrustMode? explicitTrust}) {
    final trimmed = rawInput.trim();
    if (trimmed.startsWith('{')) {
      final decoded = jsonDecode(trimmed) as Map<String, dynamic>;
      final host = (decoded['host'] as String? ?? '').trim();
      final port = (decoded['port'] as num?)?.toInt() ?? 8443;
      final token = (decoded['token'] as String? ?? '').trim();
      final cert = (decoded['cert_sha256'] as String? ?? '').trim().toLowerCase();
      if (host.isEmpty || token.isEmpty) {
        throw const FormatException('Missing host or token in invitation JSON');
      }
      final trust =
          explicitTrust ??
          (cert.length == 64 ? TrustMode.pinnedLeaf : TrustMode.tailscaleServeCa);
      return (
        host: host,
        port: port,
        certSha256: cert,
        token: token,
        trustMode: trust,
      );
    }
    final uri = Uri.parse(trimmed);
    final host = uri.host.trim();
    final port = uri.hasPort ? uri.port : 8443;
    final token = (uri.queryParameters['token'] ?? '').trim();
    final cert = (uri.queryParameters['cert_sha256'] ?? '').trim().toLowerCase();
    if (host.isEmpty || token.isEmpty) {
      throw const FormatException('Invalid eno-pair invitation link');
    }
    final trust =
        explicitTrust ??
        (cert.length == 64 ? TrustMode.pinnedLeaf : TrustMode.tailscaleServeCa);
    return (
      host: host,
      port: port,
      certSha256: cert,
      token: token,
      trustMode: trust,
    );
  }
}

/// Pluggable socket session interface so tests can run against deterministic fakes
/// or real pinned loopback TLS listeners.
abstract interface class LocalSocketChannel {
  int? get closeCode;
  Stream<dynamic> get stream;
  void sendJson(Map<String, dynamic> message);
  void sendBytes(Uint8List frame);
  Future<void> close();
}

abstract interface class LocalGatewayTransport {
  Future<Map<String, dynamic>> pair({
    required String host,
    required int port,
    required String certSha256,
    required TrustMode trustMode,
    required String pairingToken,
    required String deviceName,
    required String platform,
  });

  Future<LocalSocketChannel> openSocket(LocalPairingConfig config);

  Future<Map<String, dynamic>> getJson(
    LocalPairingConfig config,
    String path,
  );

  Future<Map<String, dynamic>> postJson(
    LocalPairingConfig config,
    String path,
    Map<String, dynamic> body,
  );

  Future<Map<String, dynamic>> deleteJson(
    LocalPairingConfig config,
    String path,
  );

  Future<Map<String, dynamic>> uploadAttachment(
    LocalPairingConfig config, {
    required String conversationId,
    required String filename,
    required String mimeType,
    required Uint8List bytes,
  });

  Future<Uint8List> downloadAsset(LocalPairingConfig config, String assetId);
}

final class _IoSocketChannel implements LocalSocketChannel {
  _IoSocketChannel(this._ws, this._client);
  final dynamic _ws;
  @override
  int? get closeCode => _ws.closeCode as int?;
  final PinnedClient _client;

  @override
  Stream<dynamic> get stream => _ws as Stream<dynamic>;

  @override
  void sendJson(Map<String, dynamic> message) {
    _ws.add(jsonEncode(message));
  }

  @override
  void sendBytes(Uint8List frame) {
    _ws.add(frame);
  }

  @override
  Future<void> close() async {
    try {
      await _ws.close();
    } catch (_) {}
    _client.close();
  }
}

final class PinnedGatewayTransport implements LocalGatewayTransport {
  PinnedClient _make(LocalPairingConfig c) =>
      PinnedClient(c.host, c.port, c.certSha256, trustMode: c.trustMode);

  @override
  Future<Map<String, dynamic>> pair({
    required String host,
    required int port,
    required String certSha256,
    required TrustMode trustMode,
    required String pairingToken,
    required String deviceName,
    required String platform,
  }) async {
    final client = PinnedClient(host, port, certSha256, trustMode: trustMode);
    try {
      return await client.pair(
        pairingToken,
        name: deviceName,
        platform: platform,
      );
    } finally {
      client.close();
    }
  }

  @override
  Future<LocalSocketChannel> openSocket(LocalPairingConfig config) async {
    final client = _make(config);
    try {
      final ws = await client.connect();
      return _IoSocketChannel(ws, client);
    } catch (_) {
      client.close();
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> getJson(
    LocalPairingConfig config,
    String path,
  ) async {
    final client = _make(config);
    try {
      return await client.getJson(
        path,
        deviceId: config.deviceId,
        accessToken: config.accessToken,
      );
    } finally {
      client.close();
    }
  }

  @override
  Future<Map<String, dynamic>> postJson(
    LocalPairingConfig config,
    String path,
    Map<String, dynamic> body,
  ) async {
    final client = _make(config);
    try {
      return await client.postJson(
        path,
        body,
        deviceId: config.deviceId,
        accessToken: config.accessToken,
      );
    } finally {
      client.close();
    }
  }

  @override
  Future<Map<String, dynamic>> deleteJson(
    LocalPairingConfig config,
    String path,
  ) async {
    final client = _make(config);
    try {
      return await client.deleteJson(
        path,
        deviceId: config.deviceId,
        accessToken: config.accessToken,
      );
    } finally {
      client.close();
    }
  }

  @override
  Future<Map<String, dynamic>> uploadAttachment(
    LocalPairingConfig config, {
    required String conversationId,
    required String filename,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    final client = _make(config);
    try {
      return await client.uploadAttachment(
        deviceId: config.deviceId,
        accessToken: config.accessToken,
        conversationId: conversationId,
        filename: filename,
        mimeType: mimeType,
        bytes: bytes,
      );
    } finally {
      client.close();
    }
  }

  @override
  Future<Uint8List> downloadAsset(
    LocalPairingConfig config,
    String assetId,
  ) async {
    final client = _make(config);
    try {
      return await client.downloadAsset(
        assetId,
        deviceId: config.deviceId,
        accessToken: config.accessToken,
      );
    } finally {
      client.close();
    }
  }
}

/// Manages private Local Mode connection, model capabilities, streaming chat/vision/image-gen,
/// real-time 16 kHz / 24 kHz PCM voice loop, and cross-device conversation sync.
/// Strictly isolated from Cloud Mode: never touches `'eno.cloud.v1'` or any cloud endpoint.
class LocalInferenceController extends ChangeNotifier {
  LocalInferenceController({
    LocalGatewayTransport? transport,
    PcmDevice Function()? createPcmDevice,
    FlutterSecureStorage? secureStorage,
    this.enableAutoReconnect = true,
    this.advertiseDeviceTools = false,
  }) : _transport = transport ?? PinnedGatewayTransport(),
       _createPcm = createPcmDevice ?? DevicePcm.new,
       _storage =
           secureStorage ??
           const FlutterSecureStorage(
             iOptions: IOSOptions(
               accessibility: KeychainAccessibility.unlocked_this_device,
             ),
           );

  static const storageKey = 'eno.local.v1';
  static const _plannerChannel = MethodChannel('local.eno/planner');
  static const _fitnessChannel = MethodChannel('local.eno/fitness');

  final LocalGatewayTransport _transport;
  final PcmDevice Function() _createPcm;
  final FlutterSecureStorage _storage;
  final bool enableAutoReconnect;
  final bool advertiseDeviceTools;

  LocalPairingConfig? config;
  void Function(String)? onVoiceRequest;
  Future<Uint8List?> Function(String purpose)? onCameraToolRequested;
  bool isAwaitingTool = false;
  bool _routeTranscriptOnPhone = false;

  InferenceMode preferredMode = InferenceMode.cloud;
  LocalConnectionStatus connectionStatus = LocalConnectionStatus.disconnected;
  String statusMessage = '';
  String? lastError;

  // Discovered capabilities on Mac
  String? activeModel;
  String? sttModel;
  String? ttsModel;
  bool visionAvailable = false;
  bool imageGenAvailable = false;
  bool sttAvailable = false;
  bool ttsAvailable = false;
  List<Map<String, dynamic>> models = const [];
  List<Map<String, dynamic>> conversations = const [];

  // Isolated Local Mode conversation thread
  final List<ChatLine> history = <ChatLine>[];
  String? activeTurnId;
  bool isRecording = false;
  bool isSpeaking = false;

  LocalSocketChannel? _socket;
  StreamSubscription<dynamic>? _socketSub;
  String? _sessionId;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;
  int _msgSeq = 0;
  int _uplinkStreamId = 1;
  int _uplinkSeq = 0;
  StreamSubscription<Uint8List>? _micSub;
  PcmDevice? _pcm;
  int _playbackEpoch = 0;
  int? _activeDownlinkStreamId;
  bool _downlinkStreamEnded = false;
  bool _playbackCancelled = false;
  bool _playbackReady = false;
  Future<void> _audioQueue = Future<void>.value();
  Timer? _speakingDrainTimer;
  int _fedDownlinkBytes = 0;
  DateTime? _downlinkStartedAt;
  bool _disposed = false;
  bool _wantConnected = false;

  bool get isPaired => config != null;
  bool get isConnected =>
      connectionStatus == LocalConnectionStatus.connected ||
      connectionStatus == LocalConnectionStatus.modelReady ||
      connectionStatus == LocalConnectionStatus.modelLoading ||
      connectionStatus == LocalConnectionStatus.generating;
  bool get isBusy =>
      activeTurnId != null ||
      isRecording ||
      isSpeaking ||
      connectionStatus == LocalConnectionStatus.generating ||
      connectionStatus == LocalConnectionStatus.modelLoading;

  String get connectionBadge {
    if (!isPaired) return 'Local · Not paired';
    return switch (connectionStatus) {
      LocalConnectionStatus.disconnected => 'Local · Disconnected (${config!.host})',
      LocalConnectionStatus.connecting => 'Local · Connecting to ${config!.host}…',
      LocalConnectionStatus.connected => 'Local · Connected (${config!.host})',
      LocalConnectionStatus.modelLoading =>
        'Local · Loading ${activeModel ?? 'model'}…',
      LocalConnectionStatus.modelReady =>
        'Local · Ready (${activeModel ?? config!.host})',
      LocalConnectionStatus.generating =>
        'Local · Generating (${activeModel ?? 'MLX'})',
      LocalConnectionStatus.error => 'Local · Error (${config!.host})',
    };
  }

  String _nextId(String prefix) =>
      '$prefix-${DateTime.now().microsecondsSinceEpoch}-${++_msgSeq}';

  String get _platformName =>
      defaultTargetPlatform == TargetPlatform.android ? 'android' : 'ios';

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> loadSavedState() async {
    try {
      final raw = await _storage.read(key: storageKey);
      if (raw != null && raw.isNotEmpty) {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        preferredMode = switch (data['active_mode']) {
          'local' => InferenceMode.local,
          'inPhone' => InferenceMode.inPhone,
          _ => InferenceMode.cloud,
        };
        if (data['pairing'] is Map<String, dynamic>) {
          config = LocalPairingConfig.fromJson(
            data['pairing'] as Map<String, dynamic>,
          );
        }
      }
    } catch (_) {
      lastError = 'Could not read Local Mode secure storage.';
    }
    _notify();
    if (preferredMode == InferenceMode.local && config != null && !isConnected) {
      unawaited(connect());
    }
  }

  Future<void> savePreferredMode(InferenceMode mode) async {
    preferredMode = mode;
    await _persist();
    if (mode == InferenceMode.local && config != null && !isConnected) {
      unawaited(connect());
    }
    _notify();
  }

  Future<void> _persist() async {
    final payload = jsonEncode({
      'active_mode': preferredMode.name,
      'pairing': config?.toJson(),
    });
    await _storage.write(key: storageKey, value: payload);
  }

  Future<void> pairWithMac({
    required String host,
    required int port,
    required String certSha256,
    required String pairingToken,
    required TrustMode trustMode,
    String deviceName = 'ENO Mobile',
  }) async {
    connectionStatus = LocalConnectionStatus.connecting;
    lastError = null;
    statusMessage = 'Verifying TLS identity and pairing with $host:$port…';
    _notify();
    try {
      final res = await _transport.pair(
        host: host.trim(),
        port: port,
        certSha256: certSha256.trim().toLowerCase(),
        trustMode: trustMode,
        pairingToken: pairingToken.trim(),
        deviceName: deviceName,
        platform: _platformName,
      );
      final devId = res['device_id'] as String;
      final accessTok = res['access_token'] as String;
      config = LocalPairingConfig(
        host: host.trim(),
        port: port,
        certSha256: certSha256.trim().toLowerCase(),
        trustMode: trustMode,
        deviceId: devId,
        accessToken: accessTok,
        conversationId: 'local-${devId.substring(0, min(12, devId.length))}',
      );
      preferredMode = InferenceMode.local;
      await _persist();
      await connect();
    } catch (e) {
      connectionStatus = LocalConnectionStatus.error;
      lastError =
          'Pairing failed ($e). Check that Eno Server is running on your Mac, Tailscale/Wi-Fi is connected, and the QR invitation has not expired.';
      statusMessage = lastError!;
      _notify();
      rethrow;
    }
  }

  Future<void> unpair() async {
    _wantConnected = false;
    _reconnectTimer?.cancel();
    await _teardownSocket();
    config = null;
    models = const [];
    conversations = const [];
    activeModel = null;
    history.clear();
    connectionStatus = LocalConnectionStatus.disconnected;
    statusMessage = 'Unpaired from Mac.';
    lastError = null;
    preferredMode = InferenceMode.cloud;
    await _storage.delete(key: storageKey);
    _notify();
  }

  Future<void> connect() async {
    final cfg = config;
    if (cfg == null) return;
    _wantConnected = true;
    _reconnectTimer?.cancel();
    if (connectionStatus == LocalConnectionStatus.connecting && _socket != null) {
      return;
    }
    await _teardownSocket();
    connectionStatus = LocalConnectionStatus.connecting;
    lastError = null;
    statusMessage = 'Connecting privately to ${cfg.host}:${cfg.port}…';
    _notify();

    try {
      final sock = await _transport.openSocket(cfg);
      _socket = sock;
      final requestPhoneRouting = _platformName == 'ios' && onVoiceRequest != null;
      _routeTranscriptOnPhone = false;
      final handshakeDone = Completer<void>();
      var step = 0;

      _socketSub = sock.stream.listen(
        (frame) {
          if (frame is List<int>) {
            _onBinaryFrame(
              frame is Uint8List ? frame : Uint8List.fromList(frame),
            );
            return;
          }
          if (frame is! String) return;
          final raw = jsonDecode(frame) as Map<String, dynamic>;
          final msg = DeviceMessage.parse(raw, Direction.server);

          if (!handshakeDone.isCompleted) {
            if (step == 0 && msg is HelloMessage) {
              _routeTranscriptOnPhone = requestPhoneRouting && msg.capabilities.contains('apple_health') && msg.capabilities.contains('calendar_planner');
              step = 1;
              sock.sendJson({
                'v': 1,
                'type': 'auth',
                'id': _nextId('auth'),
                'payload': {
                  'device_id': cfg.deviceId,
                  'access_token': cfg.accessToken,
                },
              });
              return;
            }
            if (step == 1 && msg is AuthMessage) {
              _sessionId = msg.sessionId;
              step = 2;
              handshakeDone.complete();
              return;
            }
          }
          _onControlMessage(msg);
        },
        onError: (Object err) {
          if (!handshakeDone.isCompleted) {
            handshakeDone.completeError(err);
          }
          _handleSocketDisconnect('Connection lost. Your Mac may be asleep or out of network range.');
        },
        onDone: () {
          if (!handshakeDone.isCompleted) {
            handshakeDone.completeError(
              StateError('Handshake closed by server (check pairing or revocation)'),
            );
          }
          if (!identical(_socket, sock)) return;
          // The Mac gives this device one socket. Siri now owns it until its
          // turn finishes. Resume or an explicit app request will reconnect.
          final replaced = sock.closeCode == 4009;
          if (replaced) {
            _wantConnected = false;
            _reconnectTimer?.cancel();
          }
          _handleSocketDisconnect(replaced
              ? 'Another ENO session is using this connection.'
              : 'Disconnected from Mac.');
          unawaited(sock.close());
        },
        cancelOnError: true,
      );

      sock.sendJson({
        'v': 1,
        'type': 'hello',
        'id': _nextId('hello'),
        'payload': {
          'protocol_versions': [1],
          'platform': _platformName,
          'capabilities': [
            if (requestPhoneRouting || advertiseDeviceTools) ...[
              'apple_health',
              'calendar_planner',
            ],
            'text_chat',
            'audio_pcm',
            'camera_jpeg',
            'local_reminders',
            'vision',
            'image_gen',
            'conversation_sync',
            'model_discovery',
          ],
        },
      });

      await handshakeDone.future.timeout(const Duration(seconds: 8));
      _reconnectAttempts = 0;
      if (connectionStatus == LocalConnectionStatus.connecting) {
        connectionStatus = LocalConnectionStatus.connected;
      }
      statusMessage = 'Connected privately to ${cfg.host}';
      _startHeartbeat();

      // Subscribe to active local conversation & hydrate synced history
      _sendControl('conversation_subscribe', {
        'conversation_id': cfg.conversationId,
      });
      if (cfg.selectedModel != null && cfg.selectedModel!.isNotEmpty) {
        _sendControl('model_select', {'model_id': cfg.selectedModel});
      }
      unawaited(refreshConversationsAndHistory());
      _notify();
    } catch (e) {
      await _teardownSocket();
      connectionStatus = LocalConnectionStatus.error;
      lastError =
          'Could not connect to Mac (${cfg.host}:${cfg.port}). Ensure Eno Server is running, your Mac is awake, and Tailscale/Wi-Fi is active.';
      statusMessage = lastError!;
      _notify();
      _scheduleReconnect();
    }
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (_socket != null && _sessionId != null) {
        _sendControl('ping', {'nonce': _nextId('hb')});
      }
    });
  }

  void _handleSocketDisconnect(String reason) {
    if (_disposed) return;
    _heartbeatTimer?.cancel();
    _socket = null;
    _sessionId = null;
    activeTurnId = null;
    isRecording = false;
    isSpeaking = false;
    connectionStatus = LocalConnectionStatus.disconnected;
    statusMessage = reason;
    _notify();
    if (_wantConnected && enableAutoReconnect && config != null) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (!enableAutoReconnect || !_wantConnected || config == null || _disposed) {
      return;
    }
    _reconnectTimer?.cancel();
    final expSecs = min(30, 1 << min(5, _reconnectAttempts++));
    final jitterMs = Random().nextInt(400);
    _reconnectTimer = Timer(
      Duration(seconds: expSecs, milliseconds: jitterMs),
      () {
        if (_wantConnected && !_disposed) unawaited(connect());
      },
    );
  }

  Future<void> _teardownSocket() async {
    _heartbeatTimer?.cancel();
    final sub = _socketSub;
    _socketSub = null;
    await sub?.cancel();
    final sock = _socket;
    _socket = null;
    _sessionId = null;
    await sock?.close();
  }

  void _sendControl(
    String type,
    Map<String, dynamic> payload, {
    String? turnId,
  }) {
    final sock = _socket;
    final sid = _sessionId;
    if (sock == null || sid == null) return;
    sock.sendJson({
      'v': 1,
      'type': type,
      'id': _nextId(type),
      'session_id': sid,
      'turn_id': ?turnId,
      'payload': payload,
    });
  }

  Future<void> refreshConversationsAndHistory() async {
    final cfg = config;
    if (cfg == null) return;
    try {
      final listRes = await _transport.getJson(cfg, '/api/device/conversations');
      if (listRes['conversations'] is List) {
        conversations = (listRes['conversations'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
      try {
        final convRes = await _transport.getJson(
          cfg,
          '/api/device/conversations/${Uri.encodeComponent(cfg.conversationId)}',
        );
        if (convRes['messages'] is List && activeTurnId == null) {
          final msgs = (convRes['messages'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e));
          history
            ..clear()
            ..addAll(
              msgs.map((m) {
                final role = m['role'] as String? ?? 'assistant';
                final meta = m['meta'] is Map
                    ? Map<String, dynamic>.from(m['meta'] as Map)
                    : const <String, dynamic>{};
                final modelId = meta['model_id'] as String?;
                final tps = meta['tokens_per_sec'];
                final ttft = meta['ttft_ms'];
                return ChatLine(
                  role == 'user',
                  (m['content'] as String?) ?? '',
                  modelBadge: role == 'assistant' && modelId != null
                      ? 'Local · $modelId'
                      : null,
                  metricsBadge:
                      role == 'assistant' && (ttft != null || tps != null)
                          ? [
                              if (ttft != null) 'TTFT ${ttft}ms',
                              if (tps != null) '$tps tok/s',
                            ].join(' · ')
                          : null,
                  cancelled: meta['status'] == 'cancelled',
                );
              }),
            );
        }
      } catch (_) {
        // Conversation not yet persisted on first session; created on first turn.
      }
      _notify();
    } catch (_) {}
  }

  Future<void> switchConversation(String conversationId) async {
    final cfg = config;
    if (cfg == null || isBusy) return;
    config = cfg.copyWith(conversationId: conversationId);
    history.clear();
    await _persist();
    if (isConnected) {
      _sendControl('conversation_subscribe', {
        'conversation_id': conversationId,
      });
      await refreshConversationsAndHistory();
    }
    _notify();
  }

  Future<void> startNewConversation() async {
    final newId = 'local-${DateTime.now().millisecondsSinceEpoch}';
    await switchConversation(newId);
  }

  Future<void> deleteCurrentConversation() async {
    final cfg = config;
    if (cfg == null || isBusy) return;
    try {
      await _transport.deleteJson(
        cfg,
        '/api/device/conversations/${Uri.encodeComponent(cfg.conversationId)}',
      );
    } catch (_) {}
    await startNewConversation();
  }

  Future<void> selectModel(String modelId) async {
    final cfg = config;
    if (cfg == null) return;
    config = cfg.copyWith(selectedModel: modelId);
    activeModel = modelId;
    await _persist();
    if (isConnected) {
      _sendControl('model_select', {'model_id': modelId});
    } else {
      await _transport.postJson(cfg, '/api/device/models/select', {
        'model_id': modelId,
        'warm': false,
      });
    }
    _notify();
  }

  /// Pre-warms the Mac's local vision model in unified memory while the user frames a camera shot.
  Future<void> warmVisionModel() async {
    final cfg = config;
    if (cfg == null || !visionAvailable) return;
    try {
      await _transport.postJson(cfg, '/api/device/models/warm', {
        'modality': 'vision',
        if (activeModel != null) 'model_id': activeModel,
      });
    } catch (_) {
      // Non-fatal background optimization; never interrupt camera preview.
    }
  }

  /// Submits a local text, vision, or image-generation turn over `/ws/device`.
  /// Never falls back to any cloud provider under any circumstance.
  Future<void> submitTurn({
    required String text,
    required String persona,
    required String mode,
    required bool wantAudio,
    Uint8List? photoBytes,
    bool generateImage = false,
    bool regenerate = false,
  }) async {
    final cfg = config;
    if (cfg == null) {
      lastError = 'Pair with your Mac first to use Local Mode.';
      statusMessage = lastError!;
      _notify();
      return;
    }
    if (!isConnected) {
      await connect();
      if (!isConnected) return;
    }

    if (photoBytes != null && !visionAvailable) {
      lastError =
          'Local model "${activeModel ?? 'selected'}" supports text only, and no local vision model (mlx-vlm) is installed on your Mac. Local Mode never uploads photos to cloud APIs.';
      statusMessage = lastError!;
      _notify();
      return;
    }
    if (generateImage && !imageGenAvailable) {
      lastError =
          'No local image-generation model (mflux / diffusers) is installed on your Mac. Local Mode never calls cloud image APIs.';
      statusMessage = lastError!;
      _notify();
      return;
    }

    lastError = null;
    final turnId = _nextId('turn');
    activeTurnId = turnId;
    connectionStatus = LocalConnectionStatus.generating;

    final attachmentIds = <String>[];
    if (photoBytes != null) {
      statusMessage = 'Uploading encrypted private attachment to your Mac…';
      _notify();
      try {
        final uploaded = await _transport.uploadAttachment(
          cfg,
          conversationId: cfg.conversationId,
          filename: 'photo.jpg',
          mimeType: 'image/jpeg',
          bytes: photoBytes,
        );
        attachmentIds.add(uploaded['asset_id'] as String);
      } catch (e) {
        activeTurnId = null;
        connectionStatus = LocalConnectionStatus.modelReady;
        lastError = 'Private attachment upload to Mac failed.';
        statusMessage = lastError!;
        _notify();
        return;
      }
    }

    if (regenerate) {
      if (history.isNotEmpty && !history.last.user) {
        history.removeLast();
      }
    } else {
      history.add(ChatLine(true, text, imageBytes: photoBytes));
    }
    history.add(
      ChatLine(
        false,
        '',
        modelBadge: 'Local · ${activeModel ?? 'MLX'}',
        streaming: true,
      ),
    );
    statusMessage = 'Local · Thinking on ${cfg.host}…';
    _playbackCancelled = false;
    _playbackReady = false;
    _notify();

    if (wantAudio) {
      _enqueueAudio(_prepareDownlinkAudio);
    }

    _sendControl(
      'chat_submit',
      {
        'text': text,
        'conversation_id': cfg.conversationId,
        if (activeModel != null) 'model_id': activeModel,
        'persona': persona,
        'mode': mode,
        'attachments': attachmentIds,
        'want_audio': wantAudio,
        'generate_image': generateImage,
        'regenerate': regenerate,
      },
      turnId: turnId,
    );
  }

  Future<void> regenerateLastTurn({
    required String persona,
    required String mode,
    required bool wantAudio,
  }) async {
    if (isBusy) return;
    final lastUser = history.lastWhere(
      (l) => l.user,
      orElse: () => const ChatLine(true, ''),
    );
    if (lastUser.text.isEmpty) return;
    await submitTurn(
      text: lastUser.text,
      persona: persona,
      mode: mode,
      wantAudio: wantAudio,
      regenerate: true,
    );
  }

  // ------------------------------------------------------------------ 16 kHz PCM Uplink -> Whisper -> MLX -> 24 kHz PCM Downlink
  Future<void> toggleVoiceRecording() async {
    if (isRecording) {
      await finishVoiceRecording();
      return;
    }
    if (!isConnected) {
      await connect();
      if (!isConnected) return;
    }
    if (!sttAvailable) {
      lastError = 'No local speech-to-text model (Whisper) is available on your Mac.';
      statusMessage = lastError!;
      _notify();
      return;
    }

    final pcm = _pcm ??= _createPcm();
    final granted = await pcm.microphonePermission();
    if (!granted) {
      lastError = 'Allow microphone access in Settings to speak to your Mac.';
      statusMessage = lastError!;
      _notify();
      return;
    }

      await pcm.flush();
    _speakingDrainTimer?.cancel();
    _playbackCancelled = true;
    _playbackReady = false;
    isSpeaking = false;
    final turnId = _nextId('vturn');
    final streamId = _uplinkStreamId++;
    _uplinkSeq = 0;
    activeTurnId = turnId;
    isRecording = true;
    lastError = null;
    statusMessage = 'Listening (streaming 16 kHz PCM privately to Mac)…';
    _notify();

    _sendControl(
      'audio_start',
      {
        'stream_id': streamId,
        'encoding': 'pcm_s16le',
        'sample_rate_hz': 16000,
        'channels': 1,
        'frame_ms': 20,
      },
      turnId: turnId,
    );

    final framer = PcmFramer(samplesPerFrame: 320); // 20 ms @ 16 kHz mono
    try {
      final rawStream = await pcm.capture();
      _micSub = rawStream.listen(
        (chunk) {
          if (!isRecording || _socket == null) return;
          for (final frame20ms in framer.add(chunk)) {
            _socket!.sendBytes(
              AudioFrame.encode(
                streamId: streamId,
                sequence: _uplinkSeq++,
                pcm: frame20ms,
                direction: Direction.client,
              ),
            );
          }
        },
        onError: (_) {
          unawaited(cancelActiveTurn(bargeIn: false));
        },
      );
      _activeVoiceFramer = framer;
      _activeVoiceStreamId = streamId;
    } catch (_) {
      isRecording = false;
      activeTurnId = null;
      lastError = 'Microphone capture unavailable on this device.';
      statusMessage = lastError!;
      _notify();
    }
  }

  PcmFramer? _activeVoiceFramer;
  int? _activeVoiceStreamId;

  Future<void> finishVoiceRecording() async {
    if (!isRecording) return;
    isRecording = false;
    final sub = _micSub;
    _micSub = null;
    await sub?.cancel();
    try {
      await _pcm?.stopCapture();
    } catch (_) {}

    final tail = _activeVoiceFramer?.finish();
    final streamId = _activeVoiceStreamId;
    final turnId = activeTurnId;
    _activeVoiceFramer = null;
    _activeVoiceStreamId = null;

    if (streamId != null && turnId != null && _socket != null) {
      if (tail != null && tail.isNotEmpty) {
        _socket!.sendBytes(
          AudioFrame.encode(
            streamId: streamId,
            sequence: _uplinkSeq++,
            pcm: tail,
            direction: Direction.client,
          ),
        );
      }
      _playbackCancelled = false;
      _playbackReady = false;
      _sendControl(
        'audio_end',
        {
          'stream_id': streamId,
          'final_seq': _uplinkSeq - 1,
          'reason': 'complete',
        },
        turnId: turnId,
      );
      statusMessage = 'Transcribing speech on Mac…';
    }
    _notify();
  }

  void _enqueueAudio(Future<void> Function() op) {
    _audioQueue = _audioQueue.then((_) => op()).catchError((_) {});
  }

  Future<void> _prepareDownlinkAudio() async {
    if (_playbackCancelled) return;
    try {
      final pcm = _pcm ??= _createPcm();
      await pcm.setupPlayback();
      _playbackEpoch = pcm.generation;
      _playbackReady = true;
      pcm.onRemaining = (rem) {
        if (rem == 0 && _downlinkStreamEnded && isSpeaking) {
          _speakingDrainTimer?.cancel();
          isSpeaking = false;
          _notify();
        }
      };
    } catch (_) {}
  }

  Future<void> cancelActiveTurn({bool bargeIn = false}) async {
    final turnId = activeTurnId;
    _playbackCancelled = true;
    _playbackReady = false;
    _activeDownlinkStreamId = null;
    _speakingDrainTimer?.cancel();
    if (isRecording) {
      isRecording = false;
      final sub = _micSub;
      _micSub = null;
      await sub?.cancel();
      try {
        await _pcm?.stopCapture();
      } catch (_) {}
      final streamId = _activeVoiceStreamId;
      _activeVoiceFramer = null;
      _activeVoiceStreamId = null;
      if (streamId != null && turnId != null) {
        _sendControl(
          'audio_end',
          {
            'stream_id': streamId,
            'final_seq': _uplinkSeq - 1,
            'reason': 'cancelled',
          },
          turnId: turnId,
        );
      }
    }
    isSpeaking = false;
    try {
      await _pcm?.flush();
    } catch (_) {}
    if (turnId != null) {
      _sendControl(
        'interrupt',
        {'reason': bargeIn ? 'barge_in' : 'user_cancel'},
        turnId: turnId,
      );
    }
    activeTurnId = null;
    if (history.isNotEmpty && !history.last.user && history.last.streaming) {
      final last = history.removeLast();
      if (last.text.trim().isNotEmpty) {
        history.add(last.copyWith(streaming: false, cancelled: true));
      }
    }
    if (isConnected) {
      connectionStatus = LocalConnectionStatus.modelReady;
    }
    statusMessage = 'Stopped';
    _notify();
  }

  // ------------------------------------------------------------------ Incoming Server Frame Dispatch
  void _onBinaryFrame(Uint8List rawBytes) {
    if (_playbackCancelled) return;
    try {
      final frame = AudioFrame.parse(rawBytes, Direction.server);
      if (_activeDownlinkStreamId != null &&
          frame.streamId != _activeDownlinkStreamId) {
        return;
      }
      isSpeaking = true;
      _downlinkStartedAt ??= DateTime.now();
      _fedDownlinkBytes += frame.pcm.length;
      final copy = Uint8List.fromList(frame.pcm);
      _enqueueAudio(() async {
        if (_playbackCancelled) return;
        if (!_playbackReady) {
          await _prepareDownlinkAudio();
        }
        final pcm = _pcm;
        if (pcm == null || _playbackCancelled) return;
        for (var off = 0; off < copy.length; off += 1920) {
          if (_playbackCancelled) break;
          final end = min(off + 1920, copy.length);
          await pcm.play(copy.sublist(off, end), _playbackEpoch);
        }
      });
      _notify();
    } catch (_) {}
  }

  void _onControlMessage(DeviceMessage msg) {
    switch (msg) {
      case AudioStartMessage():
        _speakingDrainTimer?.cancel();
        _activeDownlinkStreamId = msg.streamId;
        _downlinkStreamEnded = false;
        _playbackCancelled = false;
        _fedDownlinkBytes = 0;
        _downlinkStartedAt = DateTime.now();
        isSpeaking = true;
        _enqueueAudio(_prepareDownlinkAudio);
        _notify();

      case ModelCapabilitiesMessage():
        activeModel = msg.activeModel;
        sttModel = msg.payload['stt_model'] as String?;
        ttsModel = msg.payload['tts_model'] as String?;
        visionAvailable = msg.visionAvailable;
        imageGenAvailable = msg.imageGenAvailable;
        sttAvailable = msg.sttAvailable;
        ttsAvailable = msg.ttsAvailable;
        models = msg.models;
        if (activeTurnId == null) {
          connectionStatus = LocalConnectionStatus.modelReady;
        }
        _notify();

      case StateMessage():
        if (msg.state == 'idle' && activeTurnId == null && !_downlinkStreamEnded && _fedDownlinkBytes == 0) {
          isSpeaking = false;
          connectionStatus = LocalConnectionStatus.modelReady;
        } else if (msg.state == 'speaking') {
          isSpeaking = true;
        }
        _notify();

      case TranscriptMessage():
        if (_routeTranscriptOnPhone) {
          if (!msg.isFinal || activeTurnId == null || msg.turnId != activeTurnId || msg.sessionId != _sessionId) return;
          activeTurnId = null;
          connectionStatus = LocalConnectionStatus.modelReady;
          final text = msg.text.trim();
          _notify();
          if (text.isNotEmpty) onVoiceRequest?.call(text);
          return;
        }
        if (msg.isFinal && msg.text.trim().isNotEmpty) {
          history.add(ChatLine(true, msg.text.trim()));
          history.add(
            ChatLine(
              false,
              '',
              modelBadge: 'Local · ${activeModel ?? 'MLX'}',
              streaming: true,
            ),
          );
          statusMessage = 'Generating reply on Mac…';
          _notify();
        }

      case TextDeltaMessage():
        if (!msg.isFinal && msg.text.isNotEmpty) {
          if (history.isNotEmpty && !history.last.user) {
            final last = history.removeLast();
            history.add(last.copyWith(text: last.text + msg.text));
          } else {
            history.add(
              ChatLine(
                false,
                msg.text,
                modelBadge: 'Local · ${activeModel ?? 'MLX'}',
                streaming: true,
              ),
            );
          }
          _notify();
        }

      case ImageProgressMessage():
        statusMessage =
            'Generating image on Mac (${(msg.progress * 100).round()}%)…';
        _notify();

      case ImageCompletedMessage():
        final cfg = config;
        if (cfg != null) {
          unawaited(
            _transport.downloadAsset(cfg, msg.assetId).then((bytes) {
              if (_disposed) return;
              if (history.isNotEmpty && !history.last.user) {
                final last = history.removeLast();
                history.add(
                  last.copyWith(
                    text: last.text.isEmpty
                        ? 'Generated image (${msg.width}×${msg.height})'
                        : last.text,
                    imageBytes: bytes,
                    streaming: false,
                  ),
                );
              }
              _notify();
            }).catchError((_) {}),
          );
        }

      case TurnStatusMessage():
        if (msg.status == 'queued') {
          statusMessage =
              'Queued on Mac (position ${msg.queuePosition ?? 1})…';
        } else if (msg.status == 'loading_model') {
          connectionStatus = LocalConnectionStatus.modelLoading;
          statusMessage = 'Loading ${msg.modelId ?? activeModel} into Mac RAM…';
        } else if (msg.status == 'started') {
          connectionStatus = LocalConnectionStatus.generating;
        } else if (msg.status == 'completed') {
          final metrics = [
            if (msg.ttftMs != null) 'TTFT ${msg.ttftMs}ms',
            if (msg.tokensPerSec != null) '${msg.tokensPerSec} tok/s',
            if (msg.elapsedMs != null) '${msg.elapsedMs}ms total',
          ].join(' · ');
          if (history.isNotEmpty && !history.last.user) {
            final last = history.removeLast();
            history.add(
              last.copyWith(
                streaming: false,
                modelBadge: 'Local · ${msg.modelId ?? activeModel ?? 'MLX'}',
                metricsBadge: metrics.isEmpty ? null : metrics,
              ),
            );
          }
          activeTurnId = null;
          if (_fedDownlinkBytes == 0) {
            isSpeaking = false;
          }
          connectionStatus = LocalConnectionStatus.modelReady;
          statusMessage = metrics.isEmpty
              ? 'Local reply complete'
              : 'Local · $metrics';
        } else if (msg.status == 'cancelled') {
          activeTurnId = null;
          isSpeaking = false;
          connectionStatus = LocalConnectionStatus.modelReady;
          statusMessage = 'Cancelled';
        }
        _notify();

      case AudioEndMessage():
        _downlinkStreamEnded = true;
        // Keep `isSpeaking` active while buffered 24 kHz PCM drains through the speaker
        // (48,000 bytes/sec = 24,000 samples * 2 bytes), with OnFeedSamples(0) clearing earlier if done.
        final totalAudioMs = (_fedDownlinkBytes * 1000 / 48000).round();
        final elapsedMs = _downlinkStartedAt != null
            ? DateTime.now().difference(_downlinkStartedAt!).inMilliseconds
            : 0;
        final remainingMs = max(120, totalAudioMs - elapsedMs + 150);
        _speakingDrainTimer?.cancel();
        _speakingDrainTimer = Timer(Duration(milliseconds: remainingMs), () {
          if (!_disposed) {
            isSpeaking = false;
            _fedDownlinkBytes = 0;
            _downlinkStartedAt = null;
            _notify();
          }
        });
        _notify();

      case SyncEventMessage():
        if (msg.conversationId != config?.conversationId) return;
        if (msg.action == 'message_created' && msg.role == 'user') {
          history.add(ChatLine(true, msg.text ?? ''));
          history.add(
            ChatLine(
              false,
              '',
              modelBadge: 'Local · ${msg.payload['model_id'] ?? activeModel ?? 'Synced'}',
              streaming: true,
            ),
          );
        } else if (msg.action == 'delta' && msg.text != null) {
          if (history.isNotEmpty && !history.last.user) {
            final last = history.removeLast();
            history.add(last.copyWith(text: last.text + msg.text!));
          }
        } else if (msg.action == 'completed') {
          if (history.isNotEmpty && !history.last.user) {
            final last = history.removeLast();
            history.add(
              last.copyWith(
                text: (msg.text != null && msg.text!.isNotEmpty)
                    ? msg.text!
                    : last.text,
                streaming: false,
              ),
            );
          } else if (msg.text != null) {
            history.add(
              ChatLine(
                false,
                msg.text!,
                modelBadge: 'Local · ${msg.payload['model_id'] ?? 'Synced'}',
              ),
            );
          }
        } else if (msg.action == 'conversation_deleted') {
          history.clear();
        }
        _notify();

      case ToastMessage():
        statusMessage = msg.message;
        _notify();

      case ToolRequestMessage():
        unawaited(_handleToolRequest(msg));

      case ErrorMessage():
        activeTurnId = null;
        isRecording = false;
        isSpeaking = false;
        if (history.isNotEmpty &&
            !history.last.user &&
            history.last.streaming &&
            history.last.text.isEmpty) {
          history.removeLast();
        }
        connectionStatus = isConnected
            ? LocalConnectionStatus.modelReady
            : LocalConnectionStatus.error;
        lastError = msg.message;
        statusMessage = msg.message;
        _notify();

      default:
        break;
    }
  }

  static (int, int) _probeImageDimensions(Uint8List bytes) {
    // PNG IHDR (offset 16..24 big-endian uint32 width, height)
    if (bytes.length >= 24 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      final bd = ByteData.sublistView(bytes, 16, 24);
      final w = bd.getUint32(0);
      final h = bd.getUint32(4);
      if (w >= 1 && w <= 4096 && h >= 1 && h <= 4096) return (w, h);
    }
    // JPEG SOF scan
    if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
      var i = 2;
      while (i + 9 < bytes.length) {
        if (bytes[i] != 0xFF) {
          i++;
          continue;
        }
        final marker = bytes[i + 1];
        if (marker == 0xFF) {
          i++;
          continue;
        }
        if (marker == 0xD8 || marker == 0xD9) {
          i += 2;
          continue;
        }
        final segLen = (bytes[i + 2] << 8) | bytes[i + 3];
        if (segLen < 2 || i + 2 + segLen > bytes.length) break;
        if ((marker >= 0xC0 && marker <= 0xC3) ||
            (marker >= 0xC5 && marker <= 0xC7) ||
            (marker >= 0xC9 && marker <= 0xCB) ||
            (marker >= 0xCD && marker <= 0xCF)) {
          final h = (bytes[i + 5] << 8) | bytes[i + 6];
          final w = (bytes[i + 7] << 8) | bytes[i + 8];
          if (w >= 1 && w <= 4096 && h >= 1 && h <= 4096) return (w, h);
          break;
        }
        i += 2 + segLen;
      }
    }
    return (768, 768);
  }

  Future<void> _handleToolRequest(ToolRequestMessage msg) async {
    final turnId = msg.turnId ?? activeTurnId;
    try {
      if (msg.name == 'manage_planner') {
        final op = (msg.arguments['operation'] as String?) ?? 'read';
        final command = (msg.arguments['command'] as String?) ?? '';
        statusMessage = op == 'manage'
            ? 'Confirm calendar change on iPhone…'
            : 'Reading iPhone Calendar & Reminders…';
        _notify();
        final dynamic raw = await _plannerChannel.invokeMethod<dynamic>(
          op == 'manage' ? 'manageWithStatus' : 'snapshot',
          command,
        );
        final bool authorized;
        final String summary;
        if (raw is Map) {
          authorized = raw['authorized'] == true;
          summary = (raw['summary'] as String?) ?? 'Calendar action completed.';
        } else if (raw is String) {
          authorized = !raw.startsWith('Open Planner');
          summary = raw;
        } else {
          authorized = false;
          summary = 'Calendar bridge unavailable on this device.';
        }
        _sendControl(
          'tool_result',
          {
            'tool_call_id': msg.toolCallId,
            'name': 'manage_planner',
            'status': 'ok',
            'result': {'authorized': authorized, 'summary': summary},
          },
          turnId: turnId,
        );
        return;
      }

      if (msg.name == 'read_health') {
        final query = (msg.arguments['query'] as String?) ?? '';
        statusMessage = 'Reading Apple Health on iPhone…';
        _notify();
        final dynamic raw = await _fitnessChannel.invokeMethod<dynamic>(
          'snapshot',
          query,
        );
        final bool authorized;
        final String summary;
        if (raw is Map) {
          authorized = raw['authorized'] == true;
          summary = (raw['summary'] as String?) ?? 'Apple Health read complete.';
        } else if (raw is String) {
          authorized = !raw.startsWith('Tap the walking-person');
          summary = raw;
        } else {
          authorized = false;
          summary = 'Apple Health bridge unavailable on this device.';
        }
        _sendControl(
          'tool_result',
          {
            'tool_call_id': msg.toolCallId,
            'name': 'read_health',
            'status': 'ok',
            'result': {'authorized': authorized, 'summary': summary},
          },
          turnId: turnId,
        );
        return;
      }

      if (msg.name == 'take_photo') {
        final hook = onCameraToolRequested;
        if (hook == null) {
          _sendControl(
            'tool_result',
            {
              'tool_call_id': msg.toolCallId,
              'name': 'take_photo',
              'status': 'cancelled',
              'result': const <String, dynamic>{},
            },
            turnId: turnId,
          );
          return;
        }
        final purpose =
            (msg.arguments['purpose'] as String?) ?? 'Show Eno with your camera';
        isAwaitingTool = true;
        statusMessage = 'Point your camera and tap the shutter…';
        _notify();
        Uint8List? bytes;
        try {
          bytes = await hook(purpose);
        } finally {
          isAwaitingTool = false;
        }
        if (bytes == null || bytes.isEmpty) {
          _sendControl(
            'tool_result',
            {
              'tool_call_id': msg.toolCallId,
              'name': 'take_photo',
              'status': 'cancelled',
              'result': const <String, dynamic>{},
            },
            turnId: turnId,
          );
          return;
        }
        for (var i = history.length - 1; i >= 0; i--) {
          if (history[i].user) {
            history[i] = ChatLine(history[i].user, history[i].text, imageBytes: bytes);
            break;
          }
        }
        final (w, h) = _probeImageDimensions(bytes);
        final mime = (bytes.length >= 4 && bytes[0] == 0x89 && bytes[1] == 0x50)
            ? 'image/png'
            : 'image/jpeg';
        statusMessage = 'Analyzing photo privately on your Mac…';
        _notify();
        _sendControl(
          'tool_result',
          {
            'tool_call_id': msg.toolCallId,
            'name': 'take_photo',
            'status': 'ok',
            'result': {
              'image': {
                'mime': mime,
                'width': w,
                'height': h,
                'data_base64': base64Encode(bytes),
              },
            },
          },
          turnId: turnId,
        );
        return;
      }

      if (msg.name == 'get_time') {
        final now = DateTime.now();
        _sendControl(
          'tool_result',
          {
            'tool_call_id': msg.toolCallId,
            'name': 'get_time',
            'status': 'ok',
            'result': {
              'iso_now': now.toIso8601String(),
              'tz': now.timeZoneName,
            },
          },
          turnId: turnId,
        );
        return;
      }

      _sendControl(
        'tool_result',
        {
          'tool_call_id': msg.toolCallId,
          'name': msg.name,
          'status': 'error',
          'error_code': 'unsupported_tool',
          'result': const <String, dynamic>{},
        },
        turnId: turnId,
      );
    } on PlatformException catch (e) {
      _sendControl(
        'tool_result',
        {
          'tool_call_id': msg.toolCallId,
          'name': msg.name,
          'status': 'error',
          'error_code': e.code.isEmpty ? 'platform_error' : e.code.substring(0, min(64, e.code.length)),
          'result': const <String, dynamic>{},
        },
        turnId: turnId,
      );
    } on MissingPluginException {
      _sendControl(
        'tool_result',
        {
          'tool_call_id': msg.toolCallId,
          'name': msg.name,
          'status': 'error',
          'error_code': 'missing_plugin',
          'result': const <String, dynamic>{},
        },
        turnId: turnId,
      );
    } catch (_) {
      _sendControl(
        'tool_result',
        {
          'tool_call_id': msg.toolCallId,
          'name': msg.name,
          'status': 'error',
          'error_code': 'tool_execution_failed',
          'result': const <String, dynamic>{},
        },
        turnId: turnId,
      );
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _wantConnected = false;
    _reconnectTimer?.cancel();
    _heartbeatTimer?.cancel();
    _speakingDrainTimer?.cancel();
    unawaited(_micSub?.cancel());
    unawaited(_pcm?.dispose());
    unawaited(_teardownSocket());
    super.dispose();
  }
}
