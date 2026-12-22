import 'dart:async';
import 'dart:math';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'audio/device_pcm.dart';
import 'audio/pcm.dart';
import 'assist_overlay.dart';
import 'cloud_home.dart';
import 'package:flutter/services.dart';
import 'inference_provider.dart';
import 'eno_theme.dart';
import 'local_shortcut.dart';
import 'cloud.dart';

@pragma('vm:entry-point')
Future<void> siriLocalTurn() async {
  WidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('local.eno/shortcut_turn');
  String reply;
  try {
    final data = (await channel.invokeMapMethod<String, dynamic>('request'))!;
    if (data['googleKey'] case final String key) {
      try {
        reply = await CloudTurn().send(
          key,
          data['model'] as String,
          cloudMessages(
            data['persona'] as String,
            data['mode'] as String,
            [],
            data['question'] as String,
            photo: data['jpeg'] as Uint8List?,
          ),
          provider: CloudProvider.gemini,
        );
      } on CloudFailure catch (e) {
        reply = e.message;
      } catch (_) {
        reply =
            'Google could not finish this request. Check your connection and AI Studio model access.';
      }
    } else {
      final config = LocalPairingConfig.fromJson(
        Map<String, dynamic>.from(data['pairing'] as Map),
      )!;
      reply = await localShortcutAnswer(
        config,
        data['question'] as String,
        persona: data['persona'] as String,
        mode: data['mode'] as String,
        jpeg: data['jpeg'] as Uint8List?,
      );
    }
  } on ShortcutFailure catch (error) {
    reply = error.description;
  } on TimeoutException {
    reply =
        'Your Mac took too long to reply. Try again when the model is ready.';
  } on HandshakeException {
    reply =
        'ENO could not verify the Mac connection. Check the saved host and pairing in Local Mode.';
  } on SocketException {
    reply =
        'Your iPhone could not reach the Mac. Check that ENO Server is running and Wi-Fi or Tailscale is connected.';
  } catch (_) {
    reply =
        'Your Mac could not finish this request. Check Local Mode in ENO and try again.';
  }
  await channel.invokeMethod<void>('finish', reply);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await EnoThemeController.instance.load();
  runApp(
    ValueListenableBuilder<EnoThemePreset>(
      valueListenable: EnoThemeController.instance.preset,
      builder: (_, _, _) => MaterialApp(
        title: 'ENO AI',
        debugShowCheckedModeBanner: false,
        themeMode: EnoThemeController.instance.themeMode,
        theme: EnoThemeController.instance.buildLightTheme(),
        darkTheme: EnoThemeController.instance.buildDarkTheme(),
        routes: {
          '/': (_) => const CloudHome(),
          '/assist': (_) => const AssistOverlay(),
        },
      ),
    ),
  );
}

/// Temporary first-gate harness. No credentials, network, files or user recordings.
class AudioSpike extends StatefulWidget {
  const AudioSpike({super.key, this.device});
  final PcmDevice? device;
  @override
  State<AudioSpike> createState() => _AudioSpikeState();
}

class _AudioSpikeState extends State<AudioSpike> with WidgetsBindingObserver {
  late final PcmDevice audio = widget.device ?? DevicePcm();
  StreamSubscription<Uint8List>? capture;
  Timer? repaint;
  String status = 'Idle';
  int captureBytes = 0,
      frames = 0,
      playbackFrames = 0,
      nativeCallbacks = 0,
      flushUs = 0;
  int? firstCaptureUs;
  final feedUs = <int>[];
  bool busy = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    repaint = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _capture() async {
    if (busy) return;
    setState(() {
      busy = true;
      status = 'Requesting microphone';
    });
    try {
      if (!await audio.microphonePermission()) {
        status = 'Microphone denied — enable in app Settings';
        return;
      }
      final framing = PcmFramer(samplesPerFrame: 320);
      final watch = Stopwatch()..start();
      final stream = await audio.capture();
      status = 'Capturing PCM16 16000 Hz mono';
      captureBytes = 0;
      frames = 0;
      firstCaptureUs = null;
      capture = stream.listen(
        (bytes) {
          firstCaptureUs ??= watch.elapsedMicroseconds;
          captureBytes += bytes.length;
          frames += framing.add(bytes).length;
        },
        onError: (_) {
          status = 'Capture failed';
        },
      );
      await Future<void>.delayed(const Duration(seconds: 5));
      await audio.stopCapture();
      await capture?.cancel();
      capture = null;
      if (framing.finish() != null) frames++;
      status = captureBytes > 0
          ? 'Capture complete — counters only, no recording saved'
          : 'No PCM received — capture unproven';
    } catch (_) {
      status = 'Audio capture unavailable';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> _play() async {
    if (busy) return;
    setState(() {
      busy = true;
      status = 'Streaming generated PCM tone';
    });
    try {
      await audio.setupPlayback();
      final epoch = audio.generation;
      feedUs.clear();
      playbackFrames = 0;
      nativeCallbacks = 0;
      audio.onRemaining = (_) {
        nativeCallbacks++;
      };
      // Each frame is generated immediately before feed, not a complete sound file.
      for (
        var frame = 0;
        frame < 150 && mounted && epoch == audio.generation;
        frame++
      ) {
        final samples = ByteData(960);
        for (var i = 0; i < 480; i++) {
          samples.setInt16(
            i * 2,
            (sin((frame * 480 + i) * 2 * pi * 220 / 24000) * 1600).round(),
            Endian.little,
          );
        }
        final watch = Stopwatch()..start();
        await audio.play(samples.buffer.asUint8List(), epoch);
        feedUs.add(watch.elapsedMicroseconds);
        playbackFrames++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final watch = Stopwatch()..start();
      await audio.flush();
      flushUs = watch.elapsedMicroseconds;
      status = 'Playback/flush complete — judge audio on the device';
    } catch (_) {
      status = 'PCM playback unavailable';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  double percentile(double p) {
    if (feedUs.isEmpty) return 0;
    final s = [...feedUs]..sort();
    return s[((s.length - 1) * p).ceil()] / 1000;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      unawaited(audio.stopCapture());
      unawaited(audio.flush());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    repaint?.cancel();
    unawaited(capture?.cancel());
    unawaited(audio.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Eno · raw PCM spike')),
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Checkpoint 2a first gate · foreground only'),
          const Text(
            'Capture uses live native callbacks. Playback uses generated 20 ms PCM chunks. Nothing is saved.',
          ),
          const SizedBox(height: 20),
          Text(status),
          FilledButton(
            onPressed: busy ? null : _capture,
            child: const Text('Capture 5 seconds (counters only)'),
          ),
          FilledButton(
            onPressed: busy ? null : _play,
            child: const Text('Stream tone and flush'),
          ),
          Text(
            'Capture: $captureBytes bytes · $frames frames\nFirst capture callback: ${firstCaptureUs == null ? 'unmeasured' : (firstCaptureUs! / 1000).toStringAsFixed(1)} ms\n'
            'Playback: $playbackFrames frames · native callbacks: $nativeCallbacks\n'
            'Feed call median/p95: ${percentile(.5).toStringAsFixed(2)} / ${percentile(.95).toStringAsFixed(2)} ms\n'
            'Flush method: ${(flushUs / 1000).toStringAsFixed(2)} ms · queued estimate: ${audio.remainingFrames}\n'
            'These are API timings, not acoustic latency or proof of audible flush.',
          ),
        ],
      ),
    ),
  );
}
