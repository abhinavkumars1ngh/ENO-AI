import 'dart:convert';
import 'package:eno_mobile/cloud.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('cloud context keeps the selected voice and bounds history', () {
    final history = List.generate(20, (i) => ChatLine(i.isEven, 'message $i'));
    final messages = cloudMessages(
      'Lucy Hinglish',
      'Academic',
      history,
      'hello',
    );
    expect(messages.first['content'], contains('Lucy Hinglish'));
    expect(messages.first['content'], contains('Academic'));
    expect(messages.last, {'role': 'user', 'content': 'hello'});
    expect(messages.length, 14);
  });
  test('provider replies reject absent or empty assistant text', () {
    expect(() => replyText('{"choices":[]}'), throwsFormatException);
    expect(
      () => replyText('{"choices":[{"message":{"content":" "}}]}'),
      throwsFormatException,
    );
    expect(replyText('{"choices":[{"message":{"content":"Hi"}}]}'), 'Hi');
  });
  test('state metadata never reaches chat history or speech', () {
    String reply(String text) => replyText(
      jsonEncode({
        'choices': [
          {
            'message': {'content': text},
          },
        ],
      }),
    );
    expect(
      reply('[mood: Happy | name: Lucy] Hello [there]!\n[NAME: Lucy]'),
      'Hello [there]!',
    );
    expect(reply('All good.\n[MOOD: Calm | NAME: Lewis]'), 'All good.');
    expect(() => reply('[MOOD: Calm | NAME: Lewis]'), throwsFormatException);
  });
  test('native utterances respect limits and preserve Unicode', () {
    final input = List.filled(1500, 'abc🙂 ').join();
    final chunks = speechChunks(input, 17).toList();
    expect(chunks.join(), input);
    expect(
      chunks.every((s) => s.length <= 17 && !s.runes.contains(0xfffd)),
      isTrue,
    );
  });
  test('HUD reports median and nearest-rank p95 of completed turns', () {
    final t = TurnTimings();
    for (final value in [20, 10, 50]) {
      t.add(value);
    }
    expect(t.add(40), 'Median 30ms · p95 50ms · 4 turns');
    t.clear();
    expect(t.add(7), 'Median 7ms · p95 7ms · 1 turns');
  });
  test('parseCameraRequest detects single/double bracket tags and strips them cleanly', () {
    final withLeadIn = parseCameraRequest(
      'Hold on, let me have a look.\n[ENO_CAMERA_REQUEST]',
    );
    expect(withLeadIn.requested, isTrue);
    expect(withLeadIn.cleanText, 'Hold on, let me have a look.');
    expect(withLeadIn.cleanText, isNot(contains('ENO_CAMERA_REQUEST')));

    final exact = parseCameraRequest('[[ENO_CAMERA_REQUEST]]');
    expect(exact.requested, isTrue);
    expect(exact.cleanText, isEmpty);

    final normal = parseCameraRequest('That looks like a sunny day.');
    expect(normal.requested, isFalse);
    expect(normal.cleanText, 'That looks like a sunny day.');
  });
}
