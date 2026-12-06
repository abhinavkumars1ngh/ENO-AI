import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:eno_mobile/main.dart';
import 'package:eno_mobile/audio/device_pcm.dart';

class FakePcm implements PcmDevice {
  @override
  int generation = 0;
  @override
  int remainingFrames = 0;
  @override
  void Function(int)? onRemaining;
  @override
  Future<void> dispose() async {}
  @override
  Future<void> flush() async {}
  @override
  Future<void> stopCapture() async {}
  @override
  Future<void> setupPlayback() async {}
  @override
  Future<void> play(Uint8List bytes, int epoch) async {}
  @override
  Future<bool> microphonePermission({bool request = true}) async => false;
  @override
  Future<Stream<Uint8List>> capture() async =>
      throw StateError('Must not capture without explicit permission');
}

void main() {
  testWidgets('audio spike starts idle and handles permission denial', (
    tester,
  ) async {
    await tester.pumpWidget(MaterialApp(home: AudioSpike(device: FakePcm())));
    expect(find.text('Idle'), findsOneWidget);
    await tester.tap(find.text('Capture 5 seconds (counters only)'));
    await tester.pump();
    expect(
      find.text('Microphone denied — enable in app Settings'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
