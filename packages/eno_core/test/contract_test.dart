import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:eno_core/eno_core.dart';
import 'package:test/test.dart';

void main() {
  final root = Directory('../../docs/fixtures/device-v1');
  final manifest =
      jsonDecode(File('${root.path}/manifest.json').readAsStringSync())
          as Map<String, dynamic>;
  for (final fixture in manifest['controls'] as List) {
    test('shared ${fixture['path']}', () {
      final data =
          jsonDecode(File('${root.path}/${fixture['path']}').readAsStringSync())
              as Map<String, dynamic>;
      final direction = fixture['direction'] == 'client'
          ? Direction.client
          : Direction.server;
      if (fixture['valid'] == true) {
        final msg = DeviceMessage.parse(data, direction);
        expect(msg.toJson(), equals(data));
        expect(
          () => msg.payload['untrusted_mutation'] = true,
          throwsUnsupportedError,
        );
      } else {
        expect(
          () => DeviceMessage.parse(data, direction),
          throwsFormatException,
        );
      }
    });
  }
  for (final fixture in manifest['binary'] as List) {
    test('binary ${fixture['hex']} ${fixture['direction']}', () {
      final hex = fixture['hex'] as String;
      final bytes = Uint8List.fromList([
        for (var i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ]);
      final direction = fixture['direction'] == 'client'
          ? Direction.client
          : Direction.server;
      if (fixture['valid'] == true) {
        expect(AudioFrame.parse(bytes, direction).pcm.length, 2);
      } else {
        expect(() => AudioFrame.parse(bytes, direction), throwsFormatException);
      }
    });
  }
}
