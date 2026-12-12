import 'package:eno_mobile/interaction_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('InteractionStateMachine', () {
    test('stitches multi-segment speech across pauses and rejects stale tokens', () {
      final sm = InteractionStateMachine();
      final t1 = sm.beginListening();
      expect(sm.phase, InteractionPhase.listening);

      sm.updatePartialTranscript(t1, 'Schedule a meeting');
      expect(sm.stitchedTranscript, 'Schedule a meeting');

      sm.commitSegment(t1, 'Schedule a meeting tomorrow');
      sm.updatePartialTranscript(t1, 'at 4 pm');
      expect(sm.stitchedTranscript, 'Schedule a meeting tomorrow at 4 pm');

      // Starting a new session invalidates t1 callbacks
      final t2 = sm.beginListening();
      sm.updatePartialTranscript(t1, 'stale ghost words');
      expect(sm.stitchedTranscript, isEmpty);

      sm.commitSegment(t2, 'Fresh question');
      expect(sm.stitchedTranscript, 'Fresh question');
      sm.dispose();
    });

    test('supports barge-in interruption during processing and responding', () {
      final sm = InteractionStateMachine();
      final p1 = sm.beginProcessing();
      expect(sm.phase, InteractionPhase.processing);

      sm.beginResponding(p1);
      expect(sm.phase, InteractionPhase.responding);

      // User interrupts ENO while speaking
      final nextToken = sm.interrupt();
      expect(nextToken, greaterThan(p1));
      expect(sm.phase, InteractionPhase.idle);

      // Late completion for p1 must not alter state
      sm.finishToIdle(expectedToken: p1);
      final l2 = sm.beginListening();
      sm.finishToIdle(expectedToken: p1);
      expect(sm.phase, InteractionPhase.listening);
      expect(l2, greaterThan(nextToken));
      sm.dispose();
    });

    test('watchdog recovers stuck processing state to error then idle', () async {
      var timedOut = false;
      final sm = InteractionStateMachine(
        processingTimeout: const Duration(milliseconds: 60),
        errorRecoveryDelay: const Duration(milliseconds: 60),
      );
      sm.beginProcessing(onTimeout: () => timedOut = true);
      expect(sm.isProcessing, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(timedOut, isTrue);
      expect(sm.phase, InteractionPhase.error);
      expect(sm.lastError, isNotNull);

      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(sm.phase, InteractionPhase.idle);
      sm.dispose();
    });
  });
}
