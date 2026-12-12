import 'package:flutter/material.dart';
import 'inphone_provider.dart';

/// InPhone On-Device Model Manager & Hardware Diagnostics screen.
class InPhoneSettingsPage extends StatefulWidget {
  const InPhoneSettingsPage({
    super.key,
    required this.controller,
    required this.systemPrompt,
  });

  final InPhoneController controller;
  final String systemPrompt;

  @override
  State<InPhoneSettingsPage> createState() => _InPhoneSettingsPageState();
}

class _InPhoneSettingsPageState extends State<InPhoneSettingsPage> {
  @override
  void initState() {
    super.initState();
    widget.controller.refreshAll();
  }

  Color _suitabilityColor(String s, ColorScheme cs) => switch (s) {
    'recommended' => const Color(0xFF4CAF7D),
    'supported' => cs.primary,
    'tight_ram' => const Color(0xFFE5B84E),
    'experimental' => const Color(0xFFE09F3E),
    'low_storage' => const Color(0xFFE07A5F),
    _ => cs.error,
  };

  String _suitabilityLabel(String s) => switch (s) {
    'recommended' => 'Recommended',
    'supported' => 'Supported',
    'tight_ram' => 'Tight RAM',
    'experimental' => 'Experimental',
    'low_storage' => 'Low Storage',
    _ => 'Unsupported',
  };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final profile = ctrl.deviceProfile;
        return Scaffold(
          appBar: AppBar(
            title: const Text('InPhone · On-Device AI'),
            actions: [
              IconButton(
                tooltip: 'Refresh hardware & models',
                icon: const Icon(Icons.refresh_rounded),
                onPressed: ctrl.refreshAll,
              ),
            ],
          ),
          body: !ctrl.isSupported
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'InPhone on-device LiteRT-LM inference is currently available on Android devices.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                  children: [
                    _buildStatusBanner(ctrl, cs),
                    if (ctrl.lastError != null && ctrl.lastError!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: cs.errorContainer.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: cs.error.withValues(alpha: 0.45),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.error_outline, color: cs.error, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  ctrl.lastError!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: cs.onErrorContainer,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    const SizedBox(height: 14),
                    _buildDeviceCard(profile, ctrl, cs),
                    const SizedBox(height: 14),
                    _buildBackendCard(ctrl, cs),
                    const SizedBox(height: 18),
                    Text(
                      'CURATED ON-DEVICE MODELS',
                      style: TextStyle(
                        fontSize: 11,
                        letterSpacing: 1.1,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final model in ctrl.catalogue)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _buildModelCard(model, ctrl, cs),
                      ),
                    const SizedBox(height: 8),
                    _buildBenchmarkCard(ctrl, cs),
                  ],
                ),
        );
      },
    );
  }

  Widget _buildStatusBanner(InPhoneController ctrl, ColorScheme cs) {
    final ready = ctrl.isReady;
    final accent = ready ? const Color(0xFF4CAF7D) : const Color(0xFFE5B84E);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(
            ready ? Icons.offline_bolt_rounded : Icons.memory_rounded,
            color: accent,
            size: 24,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ctrl.statusBanner,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                    color: accent,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  ready
                      ? 'Active: ${ctrl.activeModelSpec?.displayName ?? ctrl.loadedModelId} (${ctrl.selectedBackend.toUpperCase()}) · Works completely offline.'
                      : 'Runs locally via Google LiteRT-LM ${ctrl.runtimeVersion}. No Mac, Tailscale, or internet required after download.',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          if (ready)
            TextButton(
              onPressed: ctrl.unloadModel,
              child: const Text('Unload'),
            ),
        ],
      ),
    );
  }

  Widget _buildDeviceCard(
    InPhoneDeviceProfile? p,
    InPhoneController ctrl,
    ColorScheme cs,
  ) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.phone_android_rounded, size: 16, color: cs.primary),
              const SizedBox(width: 6),
              Text(
                'DETECTED PHONE HARDWARE',
                style: TextStyle(
                  fontSize: 11,
                  letterSpacing: 0.9,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (p == null)
            Text(
              'Reading device capabilities…',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            )
          else
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                _metricChip('Device', '${p.manufacturer} ${p.model}', cs),
                _metricChip('SoC', p.socModel, cs),
                _metricChip('Android', '${p.androidVersion} (API ${p.apiLevel})', cs),
                _metricChip(
                  'RAM',
                  '${p.availableRamGb.toStringAsFixed(1)} / ${p.totalRamGb.toStringAsFixed(1)} GB free',
                  cs,
                ),
                _metricChip(
                  'Storage',
                  '${p.availableStorageGb.toStringAsFixed(1)} GB free',
                  cs,
                ),
                _metricChip('Thermal', p.thermalStatus.toUpperCase(), cs),
                if (p.batteryPercent >= 0)
                  _metricChip(
                    'Battery',
                    '${p.batteryPercent}%${p.charging ? ' · Charging' : ''}',
                    cs,
                  ),
                _metricChip('Runtime', 'LiteRT-LM ${p.runtimeVersion}', cs),
              ],
            ),
        ],
      ),
    );
  }

  Widget _metricChip(String label, String value, ColorScheme cs) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surface.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              color: cs.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          Text(
            value,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Widget _buildBackendCard(InPhoneController ctrl, ColorScheme cs) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Execution Backend',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
                Text(
                  'CPU is the safest baseline across Exynos & Snapdragon. Test GPU separately.',
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'cpu', label: Text('CPU')),
              ButtonSegment(value: 'gpu', label: Text('GPU')),
            ],
            selected: {ctrl.selectedBackend},
            onSelectionChanged: (s) => ctrl.setBackend(s.first),
          ),
        ],
      ),
    );
  }

  Widget _buildModelCard(
    InPhoneModelSpec model,
    InPhoneController ctrl,
    ColorScheme cs,
  ) {
    final isDownloadingThis = ctrl.downloadingModelId == model.id;
    final isLoaded = ctrl.loadedModelId == model.id && ctrl.isReady;
    final badgeColor = _suitabilityColor(model.suitability, cs);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isLoaded
            ? const Color(0xFF4CAF7D).withValues(alpha: 0.10)
            : cs.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isLoaded
              ? const Color(0xFF4CAF7D).withValues(alpha: 0.55)
              : cs.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  model.displayName,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: badgeColor.withValues(alpha: 0.4)),
                ),
                child: Text(
                  isLoaded ? 'LOADED' : _suitabilityLabel(model.suitability),
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: badgeColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            model.subtitle,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 6),
          Text(
            '${model.formattedSize} · Min ${model.minTotalRamMb ~/ 1024} GB RAM · ${model.license}',
            style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Text(
            model.suitabilityReason,
            style: TextStyle(
              fontSize: 11,
              color: badgeColor,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (isDownloadingThis) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: ctrl.downloadProgressPercent > 0
                  ? ctrl.downloadProgressPercent / 100.0
                  : null,
              borderRadius: BorderRadius.circular(6),
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Downloading… ${ctrl.downloadProgressPercent}%',
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
                TextButton(
                  onPressed: ctrl.cancelDownload,
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ],
          if (ctrl.verifiedModelId == model.id && ctrl.verifiedSha256 != null) ...[
            const SizedBox(height: 6),
            Text(
              'SHA-256: ${ctrl.verifiedSha256!.substring(0, 20)}…',
              style: TextStyle(
                fontSize: 10,
                fontFamily: 'monospace',
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (!model.installed && !isDownloadingThis)
                FilledButton.icon(
                  onPressed: model.suitability == 'unsupported' || ctrl.isDownloading
                      ? null
                      : () => ctrl.downloadModel(model.id),
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: Text('Download (${model.formattedSize})'),
                ),
              if (model.installed && !isLoaded)
                FilledButton.icon(
                  onPressed: ctrl.engineState == InPhoneEngineState.loading
                      ? null
                      : () => ctrl.loadModel(
                          model.id,
                          systemPrompt: widget.systemPrompt,
                        ),
                  icon: const Icon(Icons.play_arrow_rounded, size: 16),
                  label: Text('Load (${ctrl.selectedBackend.toUpperCase()})'),
                ),
              if (isLoaded)
                OutlinedButton.icon(
                  onPressed: ctrl.unloadModel,
                  icon: const Icon(Icons.stop_rounded, size: 16),
                  label: const Text('Unload'),
                ),
              if (model.installed)
                OutlinedButton(
                  onPressed: () => ctrl.verifyModel(model.id),
                  child: const Text('Verify'),
                ),
              if (model.installed)
                TextButton(
                  onPressed: () => ctrl.deleteModel(model.id),
                  child: Text('Delete', style: TextStyle(color: cs.error)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBenchmarkCard(InPhoneController ctrl, ColorScheme cs) {
    final res = ctrl.lastBenchmark;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.speed_rounded, size: 18, color: cs.primary),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'On-Device Benchmark',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
              ),
              FilledButton.tonal(
                onPressed: (!ctrl.isReady || ctrl.benchmarkRunning)
                    ? null
                    : () => ctrl.runBenchmark(),
                child: Text(ctrl.benchmarkRunning ? 'Running…' : 'Run test'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Measures real time-to-first-token, generation speed, free RAM, and thermal state on this phone.',
            style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
          ),
          if (res != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 6,
              children: [
                _metricChip('TTFT', '${res.ttftMs} ms', cs),
                _metricChip(
                  'Speed',
                  '${res.tokensPerSec.toStringAsFixed(1)} tok/s',
                  cs,
                ),
                _metricChip('Total', '${res.totalMs} ms', cs),
                _metricChip('Free RAM', '${res.availableRamMb} MB', cs),
                _metricChip('Thermal', res.thermalStatus.toUpperCase(), cs),
              ],
            ),
            if (res.sampleOutput.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                res.sampleOutput,
                style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
