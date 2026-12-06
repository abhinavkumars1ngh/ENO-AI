import 'dart:typed_data';

/// Reframes native callback boundaries; retains at most one partial PCM frame.
final class PcmFramer {
  PcmFramer({required int samplesPerFrame}) : frameBytes = samplesPerFrame * 2 {
    if (samplesPerFrame <= 0 || samplesPerFrame > 2400) {
      throw ArgumentError('Invalid frame size');
    }
  }
  final int frameBytes;
  Uint8List _tail = Uint8List(0);
  List<Uint8List> add(Uint8List chunk) {
    if (chunk.length > 65536) {
      throw const FormatException('Capture callback too large');
    }
    final joined = Uint8List(_tail.length + chunk.length)
      ..setAll(0, _tail)
      ..setAll(_tail.length, chunk);
    final frames = <Uint8List>[];
    var offset = 0;
    while (offset + frameBytes <= joined.length) {
      frames.add(
        Uint8List.fromList(joined.sublist(offset, offset + frameBytes)),
      );
      offset += frameBytes;
    }
    _tail = Uint8List.fromList(joined.sublist(offset));
    return frames;
  }

  Uint8List? finish() {
    final tail = _tail;
    _tail = Uint8List(0);
    if (tail.length.isOdd) throw const FormatException('Incomplete PCM sample');
    if (tail.isEmpty) return null;
    return Uint8List(frameBytes)..setAll(0, tail);
  }
}
