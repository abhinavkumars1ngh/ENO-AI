import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'supervisor.dart';
import 'admin_session.dart';

const bridge = MethodChannel('local.eno/server');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const EnoServerApp());
}

class EnoServerApp extends StatelessWidget {
  const EnoServerApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Eno Server',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff52745c)),
      useMaterial3: true,
    ),
    home: const ServerWindow(),
  );
}

class ServerWindow extends StatefulWidget {
  const ServerWindow({super.key, this.supportDirectory, this.createBackend});
  final Directory? supportDirectory;
  final BackendSupervisor Function(void Function())? createBackend;
  @override
  State<ServerWindow> createState() => _ServerWindowState();
}

class _ServerWindowState extends State<ServerWindow> {
  final repo = TextEditingController(
    text: File(Platform.resolvedExecutable).parent.parent.parent.parent.path,
  );
  final python = TextEditingController(
    text: '${Platform.environment['HOME']}/mlx/.venv/bin/python',
  );
  final host = TextEditingController(text: 'localhost');
  final adminPort = TextEditingController(text: '8765');
  final devicePort = TextEditingController(text: '8443');
  late final Directory support;
  BackendSupervisor? backend;
  Timer? refresh;
  int _pollTick = 0;
  late final AdminSession session;
  Map<String, dynamic>? get invitation => session.invitation;
  List<dynamic> get devices => session.devices;
  Uint8List? get qr => session.qr;
  String? notice;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    support =
        widget.supportDirectory ??
        (const String.fromEnvironment('ENO_VERIFICATION_STATE_DIR').isNotEmpty
            ? Directory(
                const String.fromEnvironment('ENO_VERIFICATION_STATE_DIR'),
              )
            : Directory(
                '${Platform.environment['HOME']}/Library/Application Support/EnoServer',
              ));
    session = AdminSession(
      renderQr: (value) =>
          bridge.invokeMethod<Uint8List>('qr', jsonEncode(value)),
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    unawaited(_loadSettings());
    bridge.setMethodCallHandler((call) async {
      if (call.method == 'toggleBackend') await _toggle();
      if (call.method == 'requestQuit') {
        session.clear();
        await backend?.dispose();
        await bridge.invokeMethod('terminate');
      }
    });
    refresh = Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(_devices());
      _pollTick++;
      if (_pollTick % 2 == 0 && backend?.status == 'ready') {
        unawaited(session.refreshControlCentre());
      }
    });
  }

  Future<void> _loadSettings() async {
    await support.create(recursive: true);
    final file = File('${support.path}/settings.json');
    if (await file.exists()) {
      try {
        final data =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        if (!mounted) return;
        repo.text = data['repository'] as String;
        python.text = data['python'] as String;
        host.text = data['host'] as String;
        adminPort.text = '${data['admin_port']}';
        devicePort.text = '${data['device_port']}';
        final defaultPy =
            '${Platform.environment['HOME']}/mlx/.venv/bin/python';
        if (!File(python.text).existsSync() && File(defaultPy).existsSync()) {
          python.text = defaultPy;
        }
        await _healStaleLanHost();
      } catch (_) {
        notice = 'Saved settings could not be read. Enter paths again.';
      }
    } else {
      final preferred = await _detectPreferredHost();
      if (!mounted) return;
      if (preferred != null) host.text = preferred;
    }
    if (mounted) setState(() {});
  }

  Future<String?> _detectPreferredHost() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      final all = interfaces
          .expand((i) => i.addresses)
          .where((a) => !a.isLoopback)
          .map((a) => a.address)
          .toList();
      for (final addr in all) {
        if (addr.startsWith('100.')) return addr;
      }
      for (final addr in all) {
        if (addr.startsWith('192.168.') ||
            addr.startsWith('10.') ||
            addr.startsWith('172.')) {
          return addr;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _healStaleLanHost() async {
    final saved = host.text.trim();
    final ipv4 = RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}$');
    if (saved.isEmpty ||
        saved == 'localhost' ||
        saved == '127.0.0.1' ||
        !ipv4.hasMatch(saved)) {
      return;
    }
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      final activeIps = interfaces
          .expand((i) => i.addresses)
          .map((a) => a.address)
          .toSet();
      if (!activeIps.contains(saved)) {
        final replacement = await _detectPreferredHost();
        if (replacement != null && mounted) {
          host.text = replacement;
        }
      }
    } catch (_) {}
  }

  Future<void> _useTailscaleHost(String recommendedHost) async {
    host.text = recommendedHost.trim();
    try {
      await File('${support.path}/settings.json').writeAsString(
        jsonEncode({
          'repository': repo.text,
          'python': python.text,
          'host': host.text.trim(),
          'admin_port': int.tryParse(adminPort.text.trim()) ?? 8765,
          'device_port': int.tryParse(devicePort.text.trim()) ?? 8443,
        }),
      );
      if (mounted) {
        setState(() {
          notice =
              'Saved $recommendedHost as default QR host. Click Restart backend or Create Tailscale QR to pair.';
        });
      }
    } catch (_) {}
  }

  Future<void> _toggle() async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      session.clear();
      if (backend?.running == true) {
        await backend!.stop();
      } else {
        final ap = int.parse(adminPort.text), dp = int.parse(devicePort.text);
        if (!File(python.text).existsSync()) {
          throw FormatException('Python not found at ${python.text}');
        }
        if (!File('${repo.text}/backend/mobile/runtime.py').existsSync()) {
          throw FormatException(
            'runtime.py not found in ${repo.text} (choose the extracted ENO folder)',
          );
        }
        if (ap == dp ||
            ap < 1 ||
            ap > 65535 ||
            dp < 1 ||
            dp > 65535 ||
            host.text.trim().isEmpty) {
          throw const FormatException(
            'Check host and two different valid ports',
          );
        }
        await backend?.dispose();
        await File('${support.path}/settings.json').writeAsString(
          jsonEncode({
            'repository': repo.text,
            'python': python.text,
            'host': host.text.trim(),
            'admin_port': ap,
            'device_port': dp,
          }),
        );
        if (!mounted) return;
        late final BackendSupervisor candidate;
        var activatedOnce = false;
        void changed() {
          if (!mounted || !identical(backend, candidate)) return;
          if (candidate.status != 'ready') {
            activatedOnce = false;
            session.clear();
          } else {
            session.activate(candidate.admin, jsonRequest: candidate.adminJson);
            if (!activatedOnce) {
              activatedOnce = true;
              unawaited(session.refreshControlCentre());
            }
          }
          setState(() {});
          unawaited(
            bridge.invokeMethod('status', backend?.status ?? 'stopped'),
          );
        }

        candidate =
            widget.createBackend?.call(changed) ??
            BackendSupervisor(
              repository: repo.text,
              python: python.text,
              stateDirectory: support.path,
              host: host.text.trim(),
              adminPort: ap,
              devicePort: dp,
              onChanged: changed,
            );
        backend = candidate;
        await candidate.start();
      }
    } catch (e) {
      notice = e is FormatException
          ? 'Could not start: ${e.message}'
          : 'Could not start. Check repository, Python path, host and ports.';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> _restartBackend() async {
    if (busy || backend == null) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      session.clear();
      await backend!.restart();
    } catch (_) {
      notice = 'Could not restart backend.';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> _devices() => session.refresh();

  Future<void> _invite({String? hostOverride}) async {
    notice = null;
    await session.invite(hostOverride: hostOverride);
  }

  Future<void> _exportDemo() async {
    if (invitation == null) return;
    final path = '${support.path}/echo-invitation.json';
    final file = File(path);
    // Create with private permissions before writing any invitation bytes.
    await file.writeAsString('');
    await Process.run('/bin/chmod', ['600', path]);
    await file.writeAsString(jsonEncode(invitation));
    if (mounted) {
      setState(() {
        notice =
            'Private CLI invitation saved to $path. It expires after five minutes.';
      });
    }
  }

  String _operationalLabel(Map<String, dynamic>? health) {
    final raw = backend?.status ?? 'stopped';
    if (raw != 'ready') {
      return switch (raw) {
        'starting' || 'restarting' => 'Starting',
        'failed' ||
        'unreachable' ||
        'crash-loop stopped' ||
        'stopped-abnormal' => 'Error ($raw)',
        _ => 'Offline ($raw)',
      };
    }
    final op = health?['operational_state'] as String? ?? 'ready';
    final mem = health?['memory'] as Map<String, dynamic>?;
    final usedPct = (mem?['percent_used'] as num?)?.toDouble() ?? 0;
    if (op == 'loading_model') return 'Loading model';
    if (op == 'generating') return 'Generating';
    if (op == 'queued') return 'Queued';
    if (usedPct >= 92) return 'Resource constrained';
    return 'Ready';
  }

  @override
  void dispose() {
    refresh?.cancel();
    session.dispose();
    bridge.setMethodCallHandler(null);
    unawaited(backend?.dispose());
    for (final field in [repo, python, host, adminPort, devicePort]) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = backend?.status == 'ready';
    final health = backend?.health;
    final opLabel = _operationalLabel(health);
    final ts =
        session.tailscale ?? (health?['tailscale'] as Map<String, dynamic>?);
    final caps = session.modelCapabilities;
    final models = (caps?['models'] as List<dynamic>?) ?? const [];
    final activeModel =
        (caps?['active_model'] as String?) ??
        (health?['active_model'] as String?);
    final sched =
        session.scheduler ?? (health?['scheduler'] as Map<String, dynamic>?);
    final activeRequests = (sched?['requests'] as List<dynamic>?) ?? const [];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Eno Server'),
        actions: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Chip(label: Text(opLabel)),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Your Mac is Eno’s private AI host.',
              style: TextStyle(fontSize: 25, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            const Text(
              'Local Apple Silicon MLX inference, voice STT/TTS, private Tailscale access, and cross-device conversation sync.',
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xfff4f6f3),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xffd2ddd4)),
              ),
              child: const Text(
                'Power & Sleep Notice: Keep this Mac powered on and connected to Wi-Fi/Ethernet for remote Local Mode access. Eno holds a caffeinate assertion while paired devices are connected; closing a MacBook lid on battery may still suspend connections.',
                style: TextStyle(fontSize: 13),
              ),
            ),
            const SizedBox(height: 20),
            _field('Repository folder', repo),
            _field('MLX Python interpreter', python),
            LayoutBuilder(
              builder: (context, constraints) {
                final address = _field(
                  'Address shown in QR (LAN or Tailscale)',
                  host,
                );
                final ports = Row(
                  children: [
                    Expanded(child: _field('Admin port', adminPort)),
                    const SizedBox(width: 12),
                    Expanded(child: _field('TLS port', devicePort)),
                  ],
                );
                if (constraints.maxWidth < 600) {
                  return Column(children: [address, ports]);
                }
                return Row(
                  children: [
                    Expanded(child: address),
                    const SizedBox(width: 12),
                    SizedBox(width: 232, child: ports),
                  ],
                );
              },
            ),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: busy ? null : _toggle,
                  icon: Icon(
                    backend?.running == true ? Icons.stop : Icons.play_arrow,
                  ),
                  label: Text(
                    backend?.running == true ? 'Stop backend' : 'Start backend',
                  ),
                ),
                if (backend?.running == true)
                  OutlinedButton.icon(
                    onPressed: busy ? null : _restartBackend,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Restart backend'),
                  ),
              ],
            ),
            if (notice != null && notice!.startsWith('Could not'))
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  notice!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (health != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'State: $opLabel · ${health['connected_devices']} device(s) connected · Active model: ${activeModel ?? 'unloaded'} '
                  '(${health['models_loaded'] == true ? 'resident in RAM' : 'loads on demand'})\n'
                  'Measured backend peak RSS: ${((health['peak_rss_bytes'] as num) / 1048576).toStringAsFixed(1)} MiB',
                ),
              ),
            const Divider(height: 32),

            // ------------------------------------------------------------ Tailscale Private Network
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Tailscale private network',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  ),
                ),
                if (ready)
                  TextButton(
                    onPressed: session.refreshControlCentre,
                    child: const Text('Refresh network'),
                  ),
              ],
            ),
            if (ts == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'Start the backend to inspect Tailscale tailnet status and MagicDNS.',
                ),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  ts['connected'] == true
                      ? 'Connected · MagicDNS: ${ts['magic_dns_name'] ?? 'n/a'} · IPs: ${(ts['tailscale_ips'] as List<dynamic>? ?? const []).join(', ')}\n'
                            'Private endpoint: ${ts['private_url'] ?? 'https://${ts['recommended_host']}:${devicePort.text}'} · '
                            'Tailscale Serve: ${ts['serve_enabled'] == true ? 'Active (private tailnet)' : 'Not enabled'}'
                      : 'Tailscale status: ${ts['backend_state'] ?? 'Disconnected'}${ts['remediation'] != null ? '\n${ts['remediation']}' : ''}',
                ),
              ),
              if (ts['connected'] == true)
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (ts['recommended_host'] != null)
                      OutlinedButton.icon(
                        onPressed: ready && !session.inviting
                            ? () => _invite(
                                hostOverride: ts['recommended_host'] as String,
                              )
                            : null,
                        icon: const Icon(Icons.qr_code_2),
                        label: const Text('Create Tailscale QR'),
                      ),
                    if (ts['recommended_host'] != null &&
                        host.text.trim() != ts['recommended_host'])
                      OutlinedButton.icon(
                        onPressed: () =>
                            _useTailscaleHost(ts['recommended_host'] as String),
                        icon: const Icon(Icons.dns_outlined),
                        label: const Text('Use MagicDNS as default QR host'),
                      ),
                    OutlinedButton.icon(
                      onPressed: ready
                          ? () {
                              final dp =
                                  int.tryParse(devicePort.text.trim()) ?? 8443;
                              unawaited(
                                session.enableTailscaleServe(
                                  mode: 'tls_passthrough',
                                  httpsPort: dp,
                                ),
                              );
                            }
                          : null,
                      icon: Icon(
                        ts['serve_enabled'] == true
                            ? Icons.verified_user_outlined
                            : Icons.shield_outlined,
                      ),
                      label: Text(
                        ts['serve_enabled'] == true
                            ? 'Re-verify Tailscale Serve'
                            : 'Enable Tailscale Serve (private tailnet only)',
                      ),
                    ),
                  ],
                ),
            ],
            const Divider(height: 32),

            // ------------------------------------------------------------ Device Pairing
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Pair a device',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  ),
                ),
                OutlinedButton(
                  onPressed: ready && !session.inviting
                      ? () => _invite()
                      : null,
                  child: const Text('New QR invitation'),
                ),
              ],
            ),
            if (qr != null)
              Center(
                child: Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(20),
                  child: Image.memory(
                    qr!,
                    width: 320,
                    height: 320,
                    fit: BoxFit.contain,
                    semanticLabel: 'Private one-use pairing QR',
                    filterQuality: FilterQuality.none,
                  ),
                ),
              ),
            if (invitation != null) ...[
              SelectableText(
                'Host: ${invitation!['host']}:${invitation!['port']}\n'
                'Certificate SHA-256\n${invitation!['cert_sha256']}',
              ),
              Wrap(
                spacing: 12,
                children: [
                  TextButton(
                    onPressed: _exportDemo,
                    child: const Text(
                      'Save private invitation for CLI echo demo',
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      Clipboard.setData(
                        ClipboardData(text: jsonEncode(invitation)),
                      );
                      setState(() {
                        notice =
                            'Copied one-use pairing invitation JSON to clipboard.';
                      });
                    },
                    child: const Text('Copy pairing JSON'),
                  ),
                ],
              ),
            ],
            if ((notice ?? session.notice) != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text((notice ?? session.notice)!),
              ),
            const SizedBox(height: 16),
            const Text(
              'Paired devices',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
            if (devices.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('No paired devices to show.'),
              ),
            for (final device in devices)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(device['name'] as String),
                subtitle: Text(
                  '${device['platform']} · ${device['connected'] == true ? 'connected' : 'offline'}',
                ),
                trailing: TextButton(
                  onPressed: () {
                    notice = null;
                    unawaited(session.revoke(device['device_id'] as String));
                  },
                  child: const Text('Revoke'),
                ),
              ),
            const Divider(height: 32),

            // ------------------------------------------------------------ Local Models & Capabilities
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Local models on this Mac',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  ),
                ),
                if (ready)
                  OutlinedButton(
                    onPressed: session.unloadModels,
                    child: const Text('Unload RAM'),
                  ),
              ],
            ),
            if (models.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  ready
                      ? 'Scanning local MLX model inventory…'
                      : 'Start the backend to list locally installed MLX, Whisper, and Kokoro models.',
                ),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 8),
                child: Text(
                  'Capabilities · Vision: ${caps?['vision_available'] == true ? 'Ready' : 'Not installed'} · '
                  'Image Gen: ${caps?['image_generation_available'] == true ? 'Ready' : 'Not installed'} · '
                  'STT: ${caps?['stt_model'] ?? 'none'} · TTS: ${caps?['tts_model'] ?? 'none'}',
                ),
              ),
              for (final m in models.cast<Map<String, dynamic>>())
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    title: Text('${m['display_name']} (${m['id']})'),
                    subtitle: Text(
                      '${m['runtime']} · ${m['modality_kind']} · ~${m['weights_mb'] ?? 0} MiB weights · status: ${m['status']}'
                      '${m['notes'] != null ? '\n${m['notes']}' : ''}',
                    ),
                    trailing:
                        (m['modality_kind'] == 'llm' ||
                                m['modality_kind'] == 'vlm') &&
                            m['available'] == true
                        ? (m['id'] == activeModel
                              ? const Chip(label: Text('Active'))
                              : TextButton(
                                  onPressed: () =>
                                      session.selectModel(m['id'] as String),
                                  child: const Text('Use model'),
                                ))
                        : Chip(label: Text('${m['modality_kind']}')),
                  ),
                ),
            ],
            const Divider(height: 32),

            // ------------------------------------------------------------ Active Requests & Synced Conversations
            const Text(
              'Active requests & synced conversations',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            if (activeRequests.isEmpty)
              const Text('No local inference requests currently running.')
            else
              for (final req in activeRequests.cast<Map<String, dynamic>>())
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    'Turn ${req['turn_id']} · ${req['model_id']} (${req['status']})',
                  ),
                  subtitle: Text(
                    'Device ${req['device_id']} · ${req['elapsed_ms']} ms',
                  ),
                  trailing: TextButton(
                    onPressed: () =>
                        session.cancelRequest(req['turn_id'] as String),
                    child: const Text('Cancel'),
                  ),
                ),
            if (session.localConversations.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                'Synchronized local conversations (${session.localConversations.length})',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              for (final c
                  in session.localConversations
                      .take(8)
                      .cast<Map<String, dynamic>>())
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '• ${c['title']} (${c['message_count']} msgs · ${c['id']})',
                  ),
                ),
            ],
            const Divider(height: 32),

            // ------------------------------------------------------------ Sanitized Diagnostics & Supervisor Events
            const Text(
              'Backend events & sanitized diagnostics',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              color: const Color(0xffeef2ed),
              child: SelectableText(
                [
                  ...(backend?.events.reversed.take(15) ??
                      const ['Start the backend to see events.']),
                  if (session.diagnostics.isNotEmpty)
                    '--- gateway diagnostics ---',
                  ...session.diagnostics.reversed
                      .take(15)
                      .whereType<Map<String, dynamic>>()
                      .map(
                        (d) =>
                            '${d['ts']} [${d['level']}] ${d['subsystem']}:${d['event']}'
                            '${d['model_id'] != null ? ' model=${d['model_id']}' : ''}'
                            '${d['duration_ms'] != null ? ' (${d['duration_ms']} ms)' : ''}',
                      ),
                ].join('\n'),
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Closing this window keeps Eno in the menu bar. Quit from its menu to stop the owned backend.',
            ),
          ],
        ),
      ),
    );
  }

  Widget _field(String label, TextEditingController field) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      controller: field,
      enabled: backend?.running != true,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
    ),
  );
}
