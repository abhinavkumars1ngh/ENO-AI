import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

/// Server identity verification modes:
/// - [pinnedLeaf]: exact SHA-256 DER leaf pin (LAN IP, Bonjour, Tailscale IP, or raw TCP passthrough).
/// - [tailscaleServeCa]: strict OS root-CA + `.ts.net` hostname validation when Tailscale Serve terminates TLS.
/// Never accepts arbitrary untrusted certificates or global bad-certificate overrides.
enum TrustMode { pinnedLeaf, tailscaleServeCa }

final class PinnedClient {
  PinnedClient(
    this.host,
    this.port,
    this.fingerprint, {
    this.trustMode = TrustMode.pinnedLeaf,
  }) {
    if (trustMode == TrustMode.pinnedLeaf &&
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(fingerprint)) {
      throw const FormatException('Invalid certificate fingerprint');
    }
    if (trustMode == TrustMode.tailscaleServeCa &&
        !host.toLowerCase().endsWith('.ts.net')) {
      throw const FormatException(
        'Tailscale Serve CA mode requires a .ts.net MagicDNS hostname',
      );
    }
    if (trustMode == TrustMode.tailscaleServeCa) {
      _http = HttpClient(context: SecurityContext(withTrustedRoots: true));
      _http.findProxy = (_) => 'DIRECT';
      _http.connectionTimeout = const Duration(seconds: 8);
      _http.connectionFactory = (uri, proxyHost, proxyPort) async {
        if ((uri.scheme != 'https' && uri.scheme != 'wss') ||
            uri.host.toLowerCase() != host.toLowerCase() ||
            uri.port != port ||
            proxyHost != null) {
          throw const HandshakeException('Unexpected connection target');
        }
        return SecureSocket.startConnect(
          host,
          port,
          context: SecurityContext(withTrustedRoots: true),
        );
      };
    } else {
      _http = HttpClient(context: SecurityContext(withTrustedRoots: false));
      _http.findProxy = (_) => 'DIRECT';
      _http.connectionTimeout = const Duration(seconds: 6);
      _http.connectionFactory = (uri, proxyHost, proxyPort) async {
        if ((uri.scheme != 'https' && uri.scheme != 'wss') ||
            uri.host != host ||
            uri.port != port ||
            proxyHost != null) {
          throw const HandshakeException('Unexpected connection target');
        }
        final task = await SecureSocket.startConnect(
          host,
          port,
          context: SecurityContext(withTrustedRoots: false),
          onBadCertificate: _matches,
        );
        return ConnectionTask.fromSocket(
          task.socket.then((socket) {
            if (socket.peerCertificate == null ||
                !_matches(socket.peerCertificate!)) {
              socket.destroy();
              throw const HandshakeException('Certificate pin mismatch');
            }
            return socket;
          }),
          task.cancel,
        );
      };
    }
  }

  final String host, fingerprint;
  final int port;
  final TrustMode trustMode;
  late final HttpClient _http;

  bool _matches(X509Certificate cert) {
    final now = DateTime.now().toUtc();
    return sha256.convert(cert.der).toString() == fingerprint &&
        !now.isBefore(cert.startValidity.toUtc()) &&
        !now.isAfter(cert.endValidity.toUtc());
  }

  Uri _uri(String path) =>
      Uri(scheme: 'https', host: host, port: port, path: path);

  void _authHeaders(
    HttpClientRequest req,
    String deviceId,
    String accessToken,
  ) {
    req.followRedirects = false;
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
    req.headers.set('X-Eno-Device-Id', deviceId);
  }

  Future<Map<String, dynamic>> pair(
    String token, {
    String name = 'Dart echo client',
    String platform = 'ios',
  }) async {
    final req = await _http.postUrl(_uri('/api/device/pair'));
    req.followRedirects = false;
    req.headers.contentType = ContentType.json;
    req.write(
      jsonEncode({
        'pairing_token': token,
        'device_name': name,
        'platform': platform,
        'protocol_version': 1,
      }),
    );
    final reply = await req.close();
    if (reply.statusCode != 200) {
      await reply.drain<void>();
      throw HttpException('Pairing rejected (${reply.statusCode})');
    }
    return jsonDecode(await reply.transform(utf8.decoder).join())
        as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> getJson(
    String path, {
    required String deviceId,
    required String accessToken,
  }) async {
    final req = await _http.getUrl(_uri(path));
    _authHeaders(req, deviceId, accessToken);
    final reply = await req.close();
    final text = await reply.transform(utf8.decoder).join();
    if (reply.statusCode != 200) {
      throw HttpException('Device GET $path failed (${reply.statusCode})');
    }
    return jsonDecode(text) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> postJson(
    String path,
    Map<String, dynamic> body, {
    required String deviceId,
    required String accessToken,
  }) async {
    final req = await _http.postUrl(_uri(path));
    _authHeaders(req, deviceId, accessToken);
    req.headers.contentType = ContentType.json;
    req.add(utf8.encode(jsonEncode(body)));
    final reply = await req.close();
    final text = await reply.transform(utf8.decoder).join();
    if (reply.statusCode != 200) {
      throw HttpException('Device POST $path failed (${reply.statusCode})');
    }
    return jsonDecode(text) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> deleteJson(
    String path, {
    required String deviceId,
    required String accessToken,
  }) async {
    final req = await _http.deleteUrl(_uri(path));
    _authHeaders(req, deviceId, accessToken);
    final reply = await req.close();
    final text = await reply.transform(utf8.decoder).join();
    if (reply.statusCode != 200) {
      throw HttpException('Device DELETE $path failed (${reply.statusCode})');
    }
    return jsonDecode(text) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> uploadAttachment({
    required String deviceId,
    required String accessToken,
    required String conversationId,
    required String filename,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    final req = await _http.postUrl(_uri('/api/device/attachments'));
    _authHeaders(req, deviceId, accessToken);
    req.headers.contentType = ContentType.binary;
    req.headers.set('X-Eno-Conversation-Id', conversationId);
    req.headers.set('X-Eno-Filename', Uri.encodeComponent(filename));
    req.headers.set('X-Eno-Mime', mimeType);
    req.contentLength = bytes.length;
    req.add(bytes);
    final reply = await req.close();
    final text = await reply.transform(utf8.decoder).join();
    if (reply.statusCode != 200 && reply.statusCode != 201) {
      throw HttpException('Attachment upload failed (${reply.statusCode})');
    }
    return jsonDecode(text) as Map<String, dynamic>;
  }

  Future<Uint8List> downloadAsset(
    String assetId, {
    required String deviceId,
    required String accessToken,
  }) async {
    final req = await _http.getUrl(
      _uri('/api/device/assets/${Uri.encodeComponent(assetId)}'),
    );
    _authHeaders(req, deviceId, accessToken);
    final reply = await req.close();
    if (reply.statusCode != 200) {
      await reply.drain<void>();
      throw HttpException('Asset download failed (${reply.statusCode})');
    }
    final out = BytesBuilder(copy: false);
    await for (final chunk in reply) {
      if (out.length + chunk.length > 16 * 1024 * 1024) {
        throw const FormatException('Oversized asset');
      }
      out.add(chunk);
    }
    return out.takeBytes();
  }

  Future<WebSocket> connect() => WebSocket.connect(
    Uri(scheme: 'wss', host: host, port: port, path: '/ws/device').toString(),
    customClient: _http,
  );
  void close() => _http.close(force: true);
}

/// Non-redeemable invitation identity for authenticated admin lifecycle checks.
String pairingTokenDigest(String token) =>
    sha256.convert(utf8.encode(token)).toString();
