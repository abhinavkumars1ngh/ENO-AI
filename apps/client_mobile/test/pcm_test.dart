import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:eno_mobile/audio/pcm.dart';

void main() {
  test(
    'arbitrary capture chunks become exact 20ms PCM frames without loss',
    () {
      final framer = PcmFramer(samplesPerFrame: 320);
      final bytes = Uint8List.fromList(List.generate(1280, (i) => i % 256));
      final frames = <Uint8List>[];
      for (var i = 0; i < bytes.length; i += 7) {
        frames.addAll(
          framer.add(bytes.sublist(i, (i + 7).clamp(0, bytes.length))),
        );
      }
      expect(frames.map((x) => x.length), [640, 640]);
      expect(frames.expand((x) => x).toList(), bytes);
      expect(framer.finish(), isNull);
    },
  );
  test(
    'tail is zero padded, odd final sample and oversized callback rejected',
    () {
      final framer = PcmFramer(samplesPerFrame: 320);
      framer.add(Uint8List.fromList([1, 2]));
      final tail = framer.finish()!;
      expect(tail.length, 640);
      expect(tail.take(2), [1, 2]);
      expect(tail.skip(2).every((x) => x == 0), isTrue);
      expect(() => framer.add(Uint8List(65537)), throwsFormatException);
      framer.add(Uint8List(1));
      expect(framer.finish, throwsFormatException);
    },
  );
}
