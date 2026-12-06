import 'dart:async';
import 'dart:typed_data';
import 'package:eno_core/eno_core.dart';

typedef AdminRequest =
    Future<Map<String, dynamic>> Function(String path, {String method});

typedef AdminJsonRequest =
    Future<Map<String, dynamic>> Function(
      String path, {
      String method,
      Map<String, dynamic>? body,
    });

/// UI data belongs to one ready backend generation, including native QR work.
final class AdminSession {
  AdminSession({
    required this.renderQr,
    this.onChanged,
    DateTime Function()? clock,
    Timer Function(Duration, void Function())? scheduleExpiry,
  }) : clock = clock ?? DateTime.now,
       scheduleExpiry = scheduleExpiry ?? Timer.new;
  final DateTime Function() clock;
  final Timer Function(Duration, void Function()) scheduleExpiry;
  Timer? _expiryTimer;
  final Future<Uint8List?> Function(Map<String, dynamic>) renderQr;
  void Function()? onChanged;
  AdminRequest? _request;
  AdminJsonRequest? _jsonRequest;
  int _generation = 0;
  bool inviting = false, _polling = false, _pollingExtra = false;
  List<dynamic> devices = [];
  Map<String, dynamic>? invitation;
  Uint8List? qr;
  String? notice;

  // Dual-mode control centre state
  Map<String, dynamic>? modelCapabilities;
  Map<String, dynamic>? tailscale;
  Map<String, dynamic>? scheduler;
  List<dynamic> localConversations = [];
  List<dynamic> diagnostics = [];

  void activate(AdminRequest request, {AdminJsonRequest? jsonRequest}) {
    if (_request == null) {
      _request = request;
      _jsonRequest = jsonRequest;
    }
  }

  void clear() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    _generation++;
    _request = null;
    _jsonRequest = null;
    invitation = null;
    qr = null;
    devices = [];
    modelCapabilities = null;
    tailscale = null;
    scheduler = null;
    localConversations = [];
    diagnostics = [];
    notice = null;
    inviting = false;
    _polling = false;
    _pollingExtra = false;
    onChanged?.call();
  }

  bool _current(int generation, AdminRequest request) =>
      generation == _generation && identical(request, _request);

  Future<void> refresh() async {
    final request = _request;
    if (request == null || _polling) return;
    final generation = _generation;
    _polling = true;
    try {
      final result = await request('/admin/mobile/devices', method: 'GET');
      if (_current(generation, request)) {
        devices = result['devices'] as List<dynamic>;
        final displayed = invitation;
        if (displayed != null) {
          final status = await request('/admin/mobile/health', method: 'GET');
          if (_current(generation, request) &&
              identical(invitation, displayed) &&
              !(status['invitation_hashes'] as List<dynamic>? ?? []).contains(
                pairingTokenDigest(displayed['token'] as String),
              )) {
            _expiryTimer?.cancel();
            invitation = null;
            qr = null;
            notice = 'Invitation used or invalidated. Create a new QR.';
          }
        }
      }
    } catch (_) {
      if (_current(generation, request)) {
        notice = 'Devices could not be refreshed.';
      }
    } finally {
      if (_current(generation, request)) {
        _polling = false;
        onChanged?.call();
      }
    }
  }

  /// Polls local models, Tailscale state, active requests, local conversations, and sanitized diagnostics.
  Future<void> refreshControlCentre() async {
    final request = _request;
    if (request == null || _pollingExtra) return;
    final generation = _generation;
    _pollingExtra = true;
    try {
      final modelsRes = await request('/admin/mobile/models', method: 'GET');
      if (_current(generation, request) && modelsRes['models'] is List) {
        modelCapabilities = modelsRes;
      }
      final tsRes = await request('/admin/mobile/tailscale', method: 'GET');
      if (_current(generation, request) && tsRes.containsKey('installed')) {
        tailscale = tsRes;
      }
      final sessRes = await request('/admin/mobile/sessions', method: 'GET');
      if (_current(generation, request) && sessRes['requests'] is List) {
        scheduler = sessRes;
      }
      final convRes = await request(
        '/admin/mobile/conversations',
        method: 'GET',
      );
      if (_current(generation, request) && convRes['conversations'] is List) {
        localConversations = convRes['conversations'] as List<dynamic>;
      }
      final diagRes = await request('/admin/mobile/diagnostics', method: 'GET');
      if (_current(generation, request) && diagRes['entries'] is List) {
        diagnostics = diagRes['entries'] as List<dynamic>;
      }
    } catch (_) {
      // Optional control-centre telemetry fails softly without masking primary status.
    } finally {
      if (_current(generation, request)) {
        _pollingExtra = false;
        onChanged?.call();
      }
    }
  }

  Future<void> invite({String? hostOverride}) async {
    final request = _request;
    final jsonReq = _jsonRequest;
    if (request == null || inviting) return;
    final generation = _generation;
    _expiryTimer?.cancel();
    inviting = true;
    invitation = null;
    qr = null;
    onChanged?.call();
    try {
      final result = (hostOverride != null &&
              hostOverride.trim().isNotEmpty &&
              jsonReq != null)
          ? await jsonReq(
              '/admin/mobile/invitation',
              method: 'POST',
              body: {'host_override': hostOverride.trim()},
            )
          : await request('/admin/mobile/invitation', method: 'POST');
      if (!_current(generation, request)) return;
      final expires = DateTime.parse(result['expires_at'] as String).toUtc();
      if (!expires.isAfter(clock().toUtc())) {
        notice = 'Invitation expired. Create a new QR.';
        return;
      }
      final image = await renderQr(result);
      if (!_current(generation, request)) return;
      if (!expires.isAfter(clock().toUtc())) {
        notice = 'Invitation expired. Create a new QR.';
        return;
      }
      if (image == null) throw StateError('QR unavailable');
      invitation = result;
      qr = image;
      notice =
          'One use · expires at ${expires.toLocal().toIso8601String().substring(11, 19)}. Keep this QR private.';
      final remaining = expires.difference(clock().toUtc());
      _expiryTimer = scheduleExpiry(
        remaining > const Duration(minutes: 5)
            ? const Duration(minutes: 5)
            : remaining,
        () {
          if (!_current(generation, request) || !identical(invitation, result)) {
            return;
          }
          invitation = null;
          qr = null;
          notice = 'Invitation expired. Create a new QR.';
          onChanged?.call();
        },
      );
    } catch (_) {
      if (_current(generation, request)) {
        notice = 'Pairing invitation could not be created.';
      }
    } finally {
      if (_current(generation, request)) {
        inviting = false;
        onChanged?.call();
      }
    }
  }

  Future<void> revoke(String id) async {
    final request = _request;
    if (request == null) return;
    final generation = _generation;
    try {
      await request(
        '/admin/mobile/devices/${Uri.encodeComponent(id)}',
        method: 'DELETE',
      );
      if (_current(generation, request)) await refresh();
    } catch (_) {
      if (_current(generation, request)) {
        notice = 'Device could not be revoked. Try again.';
        onChanged?.call();
      }
    }
  }

  Future<void> selectModel(String modelId, {bool warm = false}) async {
    final request = _request;
    final jsonReq = _jsonRequest;
    if (request == null || jsonReq == null) return;
    final generation = _generation;
    try {
      final res = await jsonReq(
        '/admin/mobile/models/select',
        method: 'POST',
        body: {'model_id': modelId, 'warm': warm},
      );
      if (_current(generation, request)) {
        modelCapabilities = res;
        notice = 'Selected local model: $modelId';
        onChanged?.call();
      }
    } catch (_) {
      if (_current(generation, request)) {
        notice = 'Local model selection failed.';
        onChanged?.call();
      }
    }
  }

  Future<void> unloadModels() async {
    final request = _request;
    if (request == null) return;
    final generation = _generation;
    try {
      final res = await request('/admin/mobile/models/unload', method: 'POST');
      if (_current(generation, request)) {
        modelCapabilities = res;
        notice = 'Unloaded resident local models from RAM.';
        onChanged?.call();
      }
    } catch (_) {
      if (_current(generation, request)) {
        notice = 'Could not unload local models.';
        onChanged?.call();
      }
    }
  }

  Future<void> enableTailscaleServe({
    String mode = 'tls_passthrough',
    int httpsPort = 8443,
  }) async {
    final request = _request;
    final jsonReq = _jsonRequest;
    if (request == null || jsonReq == null) return;
    final generation = _generation;
    try {
      final res = await jsonReq(
        '/admin/mobile/tailscale/serve',
        method: 'POST',
        body: {'mode': mode, 'https_port': httpsPort},
      );
      if (_current(generation, request)) {
        if (res['status'] is Map<String, dynamic>) {
          tailscale = res['status'] as Map<String, dynamic>;
        }
        notice = 'Tailscale Serve configured privately on port $httpsPort.';
        onChanged?.call();
      }
    } catch (_) {
      if (_current(generation, request)) {
        notice =
            'Tailscale Serve could not be enabled. Verify Tailscale is connected.';
        onChanged?.call();
      }
    }
  }

  Future<void> cancelRequest(String turnId) async {
    final request = _request;
    if (request == null) return;
    final generation = _generation;
    try {
      await request(
        '/admin/mobile/requests/${Uri.encodeComponent(turnId)}/cancel',
        method: 'POST',
      );
      if (_current(generation, request)) {
        notice = 'Cancelled active request $turnId.';
        await refreshControlCentre();
      }
    } catch (_) {
      if (_current(generation, request)) {
        notice = 'Could not cancel request.';
        onChanged?.call();
      }
    }
  }

  void dispose() {
    onChanged = null;
    clear();
  }
}
