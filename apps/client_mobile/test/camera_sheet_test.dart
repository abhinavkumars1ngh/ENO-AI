import 'dart:convert';
import 'dart:typed_data';

import 'package:eno_mobile/camera_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class FakePhotoSession implements PhotoSession {
  int starts = 0, shots = 0, closes = 0;
  @override
  Future<void> start() async {
    starts++;
  }

  @override
  Widget preview() => const Text('Live view');
  @override
  Future<Uint8List> capture() async {
    shots++;
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/aZkAAAAASUVORK5CYII=',
    );
  }

  @override
  Future<void> close() async {
    closes++;
  }
}

void main() {
  test('visual requests trigger a preview suggestion', () {
    for (final question in [
      "What’s this?",
      'How does my meal look?',
      'Read this label',
      'Can you see what I am holding?',
      'Eno, please look at this for me',
      'Can you see?',
      'Open the camera please',
      'Does this look OK?',
      'See my meal and tell me if it is healthy or not',
      'Is this meal healthy?',
      'What am I looking at?',
      'Can you read this?',
      'What is this object?',
      'Explain this chart.',
      'Look at this error message.',
    ]) {
      expect(needsCamera(question), isTrue);
    }
    expect(needsCamera('What is this algorithm called?'), isFalse);
    expect(needsCamera('Look at my calendar tomorrow'), isFalse);
    expect(needsCamera('Look at my steps today'), isFalse);
    expect(needsCamera('See you tomorrow'), isFalse);
  });
  testWidgets('camera opens on request and captures only on shutter', (
    tester,
  ) async {
    final fake = FakePhotoSession();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CameraSheet(
            question: 'Read this label',
            createSession: () => fake,
          ),
        ),
      ),
    );
    expect(fake.starts, 0);
    await tester.tap(find.text('Open camera'));
    await tester.pumpAndSettle();
    expect(fake.starts, 1);
    expect(fake.shots, 0);
    await tester.tap(find.byTooltip('Take photo'));
    await tester.pumpAndSettle();
    expect(fake.shots, 1);
    expect(fake.closes, 1);
    expect(find.text('Retake'), findsOneWidget);
    await tester.tap(find.text('Retake'));
    await tester.pumpAndSettle();
    expect(fake.starts, 2);
    expect(fake.shots, 1);
  });
}
