import 'dart:typed_data';
import 'package:record/record.dart';
import 'package:flutter_pcm_sound/flutter_pcm_sound.dart' as pcm;

abstract interface class PcmDevice {
  int get generation;
  int get remainingFrames;
  set onRemaining(void Function(int)? callback);
  Future<bool> microphonePermission({bool request = true});
  Future<Stream<Uint8List>> capture();
  Future<void> stopCapture();
  Future<void> setupPlayback();
  Future<void> play(Uint8List bytes, int epoch);
  Future<void> flush();
  Future<void> dispose();
}

/// Foreground-only PCM bridge. No paths, file encoders, or WAV buffering.
final class DevicePcm implements PcmDevice {
  final _recorder = AudioRecorder();
  @override
  int generation = 0;
  @override
  int remainingFrames = 0;
  @override
  void Function(int)? onRemaining;
  @override
  Future<bool> microphonePermission({bool request = true}) =>
      _recorder.hasPermission(request: request);
  @override
  Future<Stream<Uint8List>> capture() => _recorder.startStream(
    const RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: 16000,
      numChannels: 1,
      autoGain: false,
      echoCancel: false,
      noiseSuppress: false,
    ),
  );
  @override
  Future<void> stopCapture() async {
    await _recorder.stop();
  }

  @override
  Future<void> setupPlayback() async {
    final epoch = ++generation;
    await pcm.FlutterPcmSound.setLogLevel(pcm.LogLevel.none);
    await pcm.FlutterPcmSound.setup(
      sampleRate: 24000,
      channelCount: 1,
      iosAudioCategory: pcm.IosAudioCategory.playback,
      iosAllowBackgroundAudio: true,
    );
    await pcm.FlutterPcmSound.setFeedThreshold(960);
    pcm.FlutterPcmSound.setFeedCallback((frames) {
      if (epoch != generation) return;
      remainingFrames = frames;
      onRemaining?.call(frames);
    });
  }

  @override
  Future<void> play(Uint8List bytes, int epoch) async {
    if (epoch != generation) return;
    if (bytes.isEmpty || bytes.length.isOdd || bytes.length > 65536) {
      throw const FormatException('Invalid playback frame');
    }
    // FlutterPcmSound.feed accesses `.bytes.buffer.asUint8List()` directly,
    // ignoring ByteData slice offsets; always pass a buffer-owning Uint8List.
    final owned =
        (bytes.offsetInBytes == 0 &&
            bytes.lengthInBytes == bytes.buffer.lengthInBytes)
        ? bytes
        : Uint8List.fromList(bytes);
    await pcm.FlutterPcmSound.feed(
      pcm.PcmArrayInt16(bytes: ByteData.sublistView(owned)),
    );
  }

  @override
  Future<void> flush() async {
    generation++;
    pcm.FlutterPcmSound.setFeedCallback(null);
    await pcm.FlutterPcmSound.release();
    remainingFrames = 0;
  }

  @override
  Future<void> dispose() async {
    await _recorder.dispose();
    await flush();
  }
}
