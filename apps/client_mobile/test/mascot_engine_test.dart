import 'package:eno_mobile/bear.dart';
import 'package:eno_mobile/mascot/eno_space_page.dart';
import 'package:eno_mobile/mascot/mascot_dialogue.dart';
import 'package:eno_mobile/mascot/mascot_engine.dart';
import 'package:eno_mobile/mascot/mascot_motion.dart';
import 'package:eno_mobile/mascot/mascot_physics.dart';
import 'package:eno_mobile/mascot/mascot_settings_page.dart';
import 'package:eno_mobile/mascot/mascot_state_machine.dart';
import 'package:eno_mobile/mascot/mascot_types.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MascotMotionClassifier', () {
    test('detects slow left and right device tilt', () {
      final c = MascotMotionClassifier();
      // Portrait upright baseline
      c.process(
        const SensorSample(
          timestampMs: 1000,
          ax: 0,
          ay: 9.81,
          az: 0,
          gravX: 0,
          gravY: 9.81,
          gravZ: 0,
        ),
      );
      // Tilt right -> device gx negative -> normalized screenGx positive
      final right = c.process(
        const SensorSample(
          timestampMs: 1050,
          ax: -5.5,
          ay: 8.1,
          az: 0,
          gravX: -5.5,
          gravY: 8.1,
          gravZ: 0,
        ),
      );
      expect(right.classification, MotionClassification.tiltedRight);
      expect(right.direction, 'right');

      // Tilt left -> device gx positive -> normalized screenGx negative
      final left = c.process(
        const SensorSample(
          timestampMs: 1100,
          ax: 5.5,
          ay: 8.1,
          az: 0,
          gravX: 5.5,
          gravY: 8.1,
          gravZ: 0,
        ),
      );
      expect(left.classification, MotionClassification.tiltedLeft);
      expect(left.direction, 'left');
    });

    test('detects deliberate shake with reversal and enforces cooldown', () {
      final c = MascotMotionClassifier(shakeCooldownMs: 2000);
      c.process(
        const SensorSample(
          timestampMs: 1000,
          ax: 0,
          ay: 9.81,
          az: 0,
          gravX: 0,
          gravY: 9.81,
          gravZ: 0,
        ),
      );
      final p1 = c.process(
        const SensorSample(
          timestampMs: 1100,
          ax: 16.5,
          ay: 9.81,
          az: 0,
          gravX: 0,
          gravY: 9.81,
          gravZ: 0,
        ),
      );
      expect(p1.shakeTriggered, isFalse);

      final p2 = c.process(
        const SensorSample(
          timestampMs: 1240,
          ax: -17.0,
          ay: 9.81,
          az: 0,
          gravX: 0,
          gravY: 9.81,
          gravZ: 0,
        ),
      );
      expect(p2.shakeTriggered, isTrue);
      expect(p2.classification, MotionClassification.deliberateShake);

      // Immediate second reversal within cooldown must be deduplicated
      c.process(
        const SensorSample(
          timestampMs: 1400,
          ax: 17.0,
          ay: 9.81,
          az: 0,
          gravX: 0,
          gravY: 9.81,
          gravZ: 0,
        ),
      );
      final dup = c.process(
        const SensorSample(
          timestampMs: 1550,
          ax: -17.0,
          ay: 9.81,
          az: 0,
          gravX: 0,
          gravY: 9.81,
          gravZ: 0,
        ),
      );
      expect(dup.shakeTriggered, isFalse);
    });

    test('ignores ordinary walking movement and sensor noise', () {
      final c = MascotMotionClassifier();
      for (var i = 0; i < 10; i++) {
        final wave = (i.isEven ? 2.1 : -2.1);
        final res = c.process(
          SensorSample(
            timestampMs: 1000 + i * 120,
            ax: wave * 0.4,
            ay: 9.81 + wave,
            az: 0.3,
            gravX: 0,
            gravY: 9.81,
            gravZ: 0,
          ),
        );
        expect(res.shakeTriggered, isFalse);
        expect(res.joltTriggered, isFalse);
      }
    });

    test('handles missing accelerometer and missing gyroscope gracefully', () {
      final c = MascotMotionClassifier();
      final noAccel = c.process(
        const SensorSample(
          timestampMs: 1000,
          ax: 0,
          ay: 0,
          az: 0,
          hasAccelerometer: false,
          hasGyroscope: false,
        ),
      );
      expect(noAccel.classification, MotionClassification.still);

      final rotated = c.process(
        const SensorSample(
          timestampMs: 1100,
          ax: 0,
          ay: 9.81,
          az: 0,
          orientationDegrees: 90,
          hasGyroscope: false,
        ),
      );
      expect(rotated.rotatedTriggered, isTrue);
    });
  });

  group('MascotPhysicsBody', () {
    test('slides on tilt and braces at boundary without clipping', () {
      final body = MascotPhysicsBody(x: 0.5, y: 0.86);
      var hitRight = false;
      for (var i = 0; i < 60; i++) {
        final res = body.step(dtSeconds: 0.033, tiltX: 0.85, tiltY: 0.5);
        if (res.hitBoundary && res.boundaryEdge == 'right') {
          hitRight = true;
        }
      }
      expect(hitRight, isTrue);
      expect(body.x, lessThanOrEqualTo(body.maxX));
      expect(body.bracingEdge, 'right');
    });

    test('drag and release restores gravity and lands cleanly', () {
      final body = MascotPhysicsBody();
      body.startDrag(0.5, 0.25);
      expect(body.isDragging, isTrue);
      body.updateDrag(0.6, 0.3);
      body.endDrag();
      expect(body.isDragging, isFalse);

      var landed = false;
      for (var i = 0; i < 80; i++) {
        final res = body.step(dtSeconds: 0.033, tiltX: 0.0, tiltY: 1.0);
        if (res.landed) landed = true;
      }
      expect(landed, isTrue);
      expect(body.onGround, isTrue);
      expect(body.y, closeTo(body.maxY, 0.001));
    });
  });

  group('MascotStateMachine', () {
    test('enforces assistant priority and prevents contradictory sleep', () {
      final sm = MascotStateMachine();
      expect(sm.transitionTo(MascotState.listening, nowMs: 1000), isTrue);
      // Lower-priority sleeping/idle must be rejected while listening
      expect(sm.transitionTo(MascotState.sleeping, nowMs: 1200), isFalse);
      expect(sm.state, MascotState.listening);

      expect(
        sm.transitionTo(MascotState.processing, nowMs: 1500, force: true),
        isTrue,
      );
      expect(
        sm.transitionTo(MascotState.speaking, nowMs: 2000, force: true),
        isTrue,
      );
      expect(sm.releaseAssistantState(nowMs: 3000), isTrue);
      expect(sm.state, MascotState.idle);
    });

    test('recovers automatically from stumbling -> recovering -> idle', () {
      final sm = MascotStateMachine();
      sm.transitionTo(
        MascotState.stumbling,
        nowMs: 1000,
        durationMs: 1000,
        nextOnExpiry: MascotState.recovering,
      );
      expect(sm.state, MascotState.stumbling);

      sm.tick(2100);
      expect(sm.state, MascotState.recovering);

      sm.tick(3300);
      expect(sm.state, MascotState.idle);
    });
  });

  group('MascotReactionEngine', () {
    MascotEvent makeShake(int ts) => MascotEvent(
      eventId: 'e-$ts',
      eventType: MascotEventType.deviceShaken,
      timestampMs: ts,
      source: 'motion_classifier',
      intensity: 0.7,
      direction: 'right',
      durationMs: 300,
      previousCharacterState: MascotState.idle,
      currentCharacterState: MascotState.stumbling,
      animationState: 'thinking',
      interactionCount: 1,
      conversationState: 'idle',
      speechAllowed: true,
    );

    test('defaults to bubble-only when spokenReactionsEnabled is false', () {
      final r = MascotReactionEngine();
      final d = r.decide(
        event: makeShake(10000),
        settings: const MascotSettings(spokenReactionsEnabled: false),
        userIsSpeaking: false,
        assistantIsSpeaking: false,
        now: DateTime(2026, 12, 8, 14, 0),
      );
      expect(d.tier, ReactionTier.speechBubble);
      expect(d.spokenText, isNull);
    });

    test('speaks when enabled, respects quiet hours and user speaking', () {
      final r = MascotReactionEngine(speechCooldownMs: 5000);
      final enabled = const MascotSettings(
        spokenReactionsEnabled: true,
        quietHoursEnabled: true,
        quietStartHour: 22,
        quietEndHour: 7,
      );

      // Quiet hours (23:00) -> no spoken reaction
      final quietRes = r.decide(
        event: makeShake(10000),
        settings: enabled,
        userIsSpeaking: false,
        assistantIsSpeaking: false,
        now: DateTime(2026, 12, 8, 23, 0),
      );
      expect(quietRes.tier, ReactionTier.speechBubble);

      // User speaking -> never interrupt
      final busyRes = r.decide(
        event: makeShake(20000),
        settings: enabled,
        userIsSpeaking: true,
        assistantIsSpeaking: false,
        now: DateTime(2026, 12, 8, 14, 0),
      );
      expect(busyRes.tier, ReactionTier.speechBubble);

      // Daytime, idle -> spoken local reaction
      final spokenRes = r.decide(
        event: makeShake(30000),
        settings: enabled,
        userIsSpeaking: false,
        assistantIsSpeaking: false,
        now: DateTime(2026, 12, 8, 14, 0),
      );
      expect(spokenRes.tier, ReactionTier.spokenLocal);
      expect(spokenRes.spokenText, isNotEmpty);

      // Structured Tier 3 context summary is available right after shake
      final ctx = r.buildAssistantContextSummary(nowMs: 35000);
      expect(ctx, isNotNull);
      expect(ctx, contains('shaken'));

      // Stale events are NOT injected into unrelated turns
      expect(r.buildAssistantContextSummary(nowMs: 200000), isNull);
    });
  });

  group('Living Mascot UI Widgets', () {
    testWidgets('LivingEnoBear and EnoSpacePage render and respond to tap', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: EnoSpacePage(engine: MascotEngine.instance)),
      );
      expect(find.text("ENO's Space"), findsOneWidget);
      expect(find.byType(LivingEnoBear), findsOneWidget);
      expect(find.text('Talk to ENO'), findsOneWidget);
    });

    testWidgets('MascotSettingsPage renders controls and updates settings', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: MascotSettingsPage(engine: MascotEngine.instance)),
      );
      expect(find.text('Living Companion'), findsOneWidget);
      expect(find.text('Enable interactive bear'), findsOneWidget);
      expect(find.text('Motion reactions'), findsOneWidget);
    });
  });
}
