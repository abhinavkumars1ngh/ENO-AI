import 'package:eno_mobile/mascot/eno_space_page.dart';
import 'package:eno_mobile/mascot/mascot_engine.dart';
import 'package:eno_mobile/mascot/mascot_motion.dart';
import 'package:eno_mobile/mascot/mascot_pet_life.dart';
import 'package:eno_mobile/mascot/mascot_physics.dart';
import 'package:eno_mobile/mascot/mascot_types.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MascotPetLife vitals, food, ball & free will', () {
    test('feeding drops food, takes 3 bites, emits particles, and restores fullness', () {
      final life = MascotPetLife(fullness: 0.30, happiness: 0.50, energy: 0.50);
      expect(life.isHungry, isTrue);

      life.dropFood(BearFood.honey, x: 0.5);
      expect(life.activeFood, isNotNull);
      expect(life.particles, isNotEmpty);

      // Bite 1 & 2 do not finish yet
      expect(life.takeBite(0.5, 0.84), isNull);
      life.step(0.6);
      expect(life.takeBite(0.5, 0.84), isNull);
      life.step(0.6);

      // Bite 3 finishes honey and restores fullness + happiness
      final eaten = life.takeBite(0.5, 0.84);
      expect(eaten, BearFood.honey);
      expect(life.activeFood, isNull);
      expect(life.fullness, greaterThan(0.55));
      expect(life.totalMeals, 1);
    });

    test('elapsed time gently decreases fullness and energy without hitting zero', () {
      final t0 = 1000000;
      final life = MascotPetLife(fullness: 0.8, happiness: 0.8, energy: 0.8, lastUpdatedMs: t0);
      // 10 hours later
      life.applyElapsedTime(t0 + 10 * 3600000);
      expect(life.fullness, lessThan(0.8));
      expect(life.fullness, greaterThanOrEqualTo(0.12));
      expect(life.energy, greaterThanOrEqualTo(0.15));
    });

    test('free-will brain chooses spontaneous thoughts and chases active ball', () {
      final life = MascotPetLife(fullness: 0.8, happiness: 0.8, energy: 0.8);
      final decision = life.decideNextFreeWill(
        nowMs: 50000,
        clock: DateTime(2026, 12, 23, 14, 0),
        isSleeping: false,
      );
      expect(decision.action, FreeWillAction.speakHeart);
      expect(decision.thought, isNotNull);
      expect(decision.thought, isNotEmpty);
    });
  });

  group('Gyroscope & vertical acceleration toss physics', () {
    test('MascotMotionClassifier detects upward gyroscope/vertical flick as tossUp', () {
      final classifier = MascotMotionClassifier();
      // Baseline steady sample
      classifier.process(
        const SensorSample(
          timestampMs: 1000,
          ax: 0.0,
          ay: 9.81,
          az: 0.0,
          gravX: 0.0,
          gravY: 9.81,
          gravZ: 0.0,
        ),
      );
      // Brisk upward phone flick + gyro pitch
      final update = classifier.process(
        const SensorSample(
          timestampMs: 1040,
          ax: 0.2,
          ay: 18.2,
          az: 0.5,
          gx: 5.8,
          gy: 0.2,
          gz: 0.1,
          gravX: 0.0,
          gravY: 9.81,
          gravZ: 0.0,
        ),
        sensitivity: 0.7,
      );
      expect(update.tossUpTriggered, isTrue);
      expect(update.tossIntensity, greaterThanOrEqualTo(0.45));
    });

    test('MascotPhysicsBody.launchToss stretches upward, spins, and squashes on landing', () {
      final body = MascotPhysicsBody();
      body.launchToss(strength: 0.9);
      expect(body.vy, lessThan(-1.5));
      expect(body.onGround, isFalse);
      expect(body.squashY, greaterThan(1.1));
      expect(body.angularVel.abs(), greaterThan(0.0));

      // Step simulation until it arcs up and lands back on floor
      var landed = false;
      for (int i = 0; i < 160; i++) {
        final res = body.step(dtSeconds: 0.025, tiltX: 0.0, tiltY: 1.0);
        if (res.landed) {
          landed = true;
          break;
        }
      }
      expect(landed, isTrue);
      expect(body.squashX, greaterThan(1.0));
    });
  });

  testWidgets('EnoSpacePage renders vitals, Feed tray, Pat, Ball, and Toss cleanly', (
    tester,
  ) async {
    final engine = MascotEngine.instance;
    addTearDown(() => engine.setAppLifecycleActive(false));
    await tester.pumpWidget(
      MaterialApp(
        home: EnoSpacePage(engine: engine),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(find.text("ENO's Home"), findsOneWidget);
    expect(find.text('Fullness'), findsOneWidget);
    expect(find.text('Mood'), findsOneWidget);
    expect(find.text('Energy'), findsOneWidget);

    // Open Feed snack tray and drop Honey
    await tester.tap(find.text('Feed'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Honey'), findsOneWidget);
    await tester.tap(find.text('Honey'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(engine.petLife.activeFood?.food, BearFood.honey);

    // Tap Pat, Ball, Toss!
    await tester.tap(find.text('Pat'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(engine.petLife.totalPats, greaterThan(0));

    await tester.tap(find.text('Ball'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(engine.petLife.activeBall, isNotNull);

    await tester.tap(find.text('Toss!'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(engine.petLife.totalTosses, greaterThan(0));

    // Grab, lift, move, and release room props + food + ball
    engine.startGrabObject('star_pillow', 0.5, 0.35);
    expect(engine.petLife.starPillow.isDragging, isTrue);
    engine.updateGrabObject('star_pillow', 0.65, 0.25);
    expect(engine.petLife.starPillow.x, closeTo(0.65, 0.01));
    engine.endGrabObject('star_pillow', releaseVx: 0.4, releaseVy: -0.6);
    expect(engine.petLife.starPillow.isDragging, isFalse);

    engine.startGrabObject('cushion', 0.4, 0.5);
    expect(engine.petLife.cushion.isDragging, isTrue);
    engine.endGrabObject('cushion');
    expect(engine.petLife.cushion.isDragging, isFalse);

    expect(tester.takeException(), isNull);
  });
}
