import 'dart:async';
import 'package:eno_core/eno_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'inference_provider.dart';

class LocalMacSettings extends StatefulWidget {
  const LocalMacSettings({super.key, required this.controller});
  final LocalInferenceController controller;

  @override
  State<LocalMacSettings> createState() => _LocalMacSettingsState();
}

class _LocalMacSettingsState extends State<LocalMacSettings> {
  final invitePaste = TextEditingController();
  final hostCtrl = TextEditingController();
  final portCtrl = TextEditingController(text: '8443');
  final pinCtrl = TextEditingController();
  final tokenCtrl = TextEditingController();
  TrustMode trustMode = TrustMode.pinnedLeaf;
  bool pairingBusy = false;
  String? formError;

  @override
  void initState() {
    super.initState();
    final cfg = widget.controller.config;
    if (cfg != null) {
      hostCtrl.text = cfg.host;
      portCtrl.text = '${cfg.port}';
      pinCtrl.text = cfg.certSha256;
      trustMode = cfg.trustMode;
    }
    widget.controller.addListener(_onControllerChanged);
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    invitePaste.dispose();
    hostCtrl.dispose();
    portCtrl.dispose();
    pinCtrl.dispose();
    tokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final txt = data?.text?.trim() ?? '';
    if (txt.isEmpty || !mounted) return;
    setState(() {
      invitePaste.text = txt;
      try {
        final parsed = LocalPairingConfig.parseInvitation(txt);
        hostCtrl.text = parsed.host;
        portCtrl.text = '${parsed.port}';
        pinCtrl.text = parsed.certSha256;
        tokenCtrl.text = parsed.token;
        trustMode = parsed.trustMode;
        formError = null;
      } catch (_) {
        formError = 'Clipboard did not contain a valid Eno pairing JSON or link.';
      }
    });
  }

  Future<void> _pair() async {
    setState(() {
      pairingBusy = true;
      formError = null;
    });
    try {
      String host = hostCtrl.text.trim();
      int port = int.tryParse(portCtrl.text.trim()) ?? 8443;
      String pin = pinCtrl.text.trim().toLowerCase();
      String tok = tokenCtrl.text.trim();
      TrustMode tm = trustMode;

      if (invitePaste.text.trim().isNotEmpty) {
        final parsed = LocalPairingConfig.parseInvitation(
          invitePaste.text,
          explicitTrust: trustMode,
        );
        host = parsed.host;
        port = parsed.port;
        pin = parsed.certSha256;
        tok = parsed.token;
        tm = parsed.trustMode;
      }

      if (host.isEmpty || tok.isEmpty) {
        throw const FormatException(
          'Paste the QR pairing JSON from Eno Server on your Mac, or enter host + one-time token.',
        );
      }
      if (tm == TrustMode.pinnedLeaf && pin.length != 64) {
        throw const FormatException(
          'Pinned TLS requires the 64-character SHA-256 certificate fingerprint from Eno Server.',
        );
      }

      await widget.controller.pairWithMac(
        host: host,
        port: port,
        certSha256: pin,
        pairingToken: tok,
        trustMode: tm,
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          formError = e is FormatException
              ? e.message
              : (widget.controller.lastError ?? '$e');
        });
      }
    } finally {
      if (mounted) setState(() => pairingBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Local Mac Host')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  c.connectionBadge,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'In Local Mode, all prompts, voice recordings, and photos stay privately between this phone and your Apple Silicon Mac over Wi-Fi or Tailscale. Nothing is sent to external AI cloud APIs.',
                ),
                if (c.isPaired) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: c.connect,
                        icon: const Icon(Icons.sync),
                        label: const Text('Reconnect'),
                      ),
                      OutlinedButton.icon(
                        onPressed: c.startNewConversation,
                        icon: const Icon(Icons.add_comment_outlined),
                        label: const Text('New local chat'),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          await c.unpair();
                          if (context.mounted) Navigator.pop(context);
                        },
                        icon: const Icon(Icons.link_off),
                        label: const Text('Unpair Mac'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),

          if (c.isPaired && c.models.isNotEmpty) ...[
            const SizedBox(height: 24),
            Text('Models on your Mac', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              'Vision: ${c.visionAvailable ? 'Supported' : 'Not installed'} · '
              'Image Gen: ${c.imageGenAvailable ? 'Supported' : 'Not installed'} · '
              'STT: ${c.sttModel ?? 'none'} · TTS: ${c.ttsModel ?? 'none'}',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            for (final m in c.models)
              if (m['modality_kind'] == 'llm' || m['modality_kind'] == 'vlm')
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    enabled: m['available'] == true,
                    leading: Icon(
                      m['id'] == c.activeModel
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: m['id'] == c.activeModel
                          ? theme.colorScheme.primary
                          : null,
                    ),
                    onTap: m['available'] == true
                        ? () => unawaited(c.selectModel(m['id'] as String))
                        : null,
                    title: Text('${m['display_name']}'),
                    subtitle: Text(
                      '${m['runtime']} · ~${m['weights_mb'] ?? 0} MiB · ${m['status']}'
                      '${m['vision'] == true ? ' · Vision' : ' · Text-only'}',
                    ),
                  ),
                ),
          ],

          if (c.isPaired && c.conversations.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text(
              'Synchronized local conversations',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            for (final conv in c.conversations.take(10))
              ListTile(
                contentPadding: EdgeInsets.zero,
                selected: conv['id'] == c.config?.conversationId,
                leading: const Icon(Icons.forum_outlined),
                title: Text('${conv['title']}'),
                subtitle: Text('${conv['message_count']} messages'),
                onTap: () async {
                  await c.switchConversation(conv['id'] as String);
                  if (context.mounted) Navigator.pop(context);
                },
              ),
          ],

          const Divider(height: 36),
          Text(
            c.isPaired ? 'Pair with another Mac / rotate QR' : 'Pair with your Mac',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          const Text(
            '1. Open Eno Server on your Mac (and enable Tailscale on both devices for remote access).\n'
            '2. Click “New QR invitation” (or “Create Tailscale QR”) and “Copy pairing JSON”, or scan the QR payload.\n'
            '3. Paste the invitation below or enter the host, TLS port, SHA-256 fingerprint, and one-time token.',
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: invitePaste,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Invitation JSON or eno-pair:// link',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    try {
                      final p = LocalPairingConfig.parseInvitation(v);
                      hostCtrl.text = p.host;
                      portCtrl.text = '${p.port}';
                      pinCtrl.text = p.certSha256;
                      tokenCtrl.text = p.token;
                      setState(() {
                        trustMode = p.trustMode;
                        formError = null;
                      });
                    } catch (_) {}
                  },
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: 'Paste invitation from clipboard',
                onPressed: _pasteClipboard,
                icon: const Icon(Icons.content_paste),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SegmentedButton<TrustMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: TrustMode.pinnedLeaf,
                label: Text('Pinned TLS (LAN / Tailscale TCP)'),
              ),
              ButtonSegment(
                value: TrustMode.tailscaleServeCa,
                label: Text('Tailscale Serve HTTPS (.ts.net)'),
              ),
            ],
            selected: {trustMode},
            onSelectionChanged: (s) => setState(() => trustMode = s.single),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: hostCtrl,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Mac Host (Tailscale MagicDNS / IP / LAN)',
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: portCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Port'),
                ),
              ),
            ],
          ),
          if (trustMode == TrustMode.pinnedLeaf)
            TextField(
              controller: pinCtrl,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Certificate SHA-256 Fingerprint (64 hex chars)',
              ),
            ),
          TextField(
            controller: tokenCtrl,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: 'One-time pairing token',
            ),
          ),
          if (formError != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                formError!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: pairingBusy ? null : _pair,
            icon: const Icon(Icons.lock_outline),
            label: Text(
              pairingBusy ? 'Pairing privately…' : 'Pair & Connect to Mac',
            ),
          ),
        ],
      ),
    );
  }
}
