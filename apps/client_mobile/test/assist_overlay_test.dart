import 'dart:async';
import 'package:eno_mobile/assist_overlay.dart';
import 'package:eno_mobile/bear.dart';
import 'package:eno_mobile/mascot/mascot_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Dynamic Island morphs through compact Thinking pill and expanded Speaking reply while preserving continuous interactive bear',
    (tester) async {
      var dismissed = false;
      final completer = Completer<String>();

      await tester.pumpWidget(
        MaterialApp(
          home: AssistOverlay(
            autoListen: false,
            answerOverride: (q, {photo}) => completer.future,
            onDismiss: () => dismissed = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Expanded island controls and living bear are present
      expect(find.text('eno.'), findsOneWidget);
      expect(find.text('ENO AI'), findsOneWidget);
      expect(find.text('Type'), findsOneWidget);
      expect(find.text('Photo'), findsOneWidget);
      expect(find.text('Lewis · British'), findsOneWidget);
      expect(find.byType(LivingEnoBear), findsOneWidget);

      // Capture mascot key before transition to verify continuity
      final initialKey = tester.widget<LivingEnoBear>(find.byType(LivingEnoBear)).key;

      // Toggle voice model between Lewis (British male) and Lucy (British female)
      await tester.tap(find.text('Lewis · British'));
      await tester.pumpAndSettle();
      expect(find.text('Lucy · British'), findsOneWidget);

      // Open inline Type bar and submit a question -> enters Compact Thinking Pill
      await tester.tap(find.text('Type'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'What classes do I have?');
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Compact Thinking Pill: living bear (~22 dp) on left, "Thinking" on right, NO spinner, and compact height (<= 44 dp)
      expect(find.text('Thinking'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      final pillBox = tester.getSize(find.byType(AnimatedContainer).first);
      expect(pillBox.height, lessThanOrEqualTo(44.0));
      final compactBear = tester.widget<LivingEnoBear>(find.byType(LivingEnoBear));
      expect(compactBear.key, equals(initialKey));
      expect(compactBear.size, closeTo(22.0, 2.0));

      // Tapping the bear directly while thinking pets it without cancelling or dismissing
      await tester.tap(find.byType(LivingEnoBear));
      await tester.pump();
      expect(MascotEngine.instance.isBeingPetted, isTrue);
      expect(find.text('Thinking'), findsOneWidget);
      expect(dismissed, isFalse);

      // Complete AI response -> expands smoothly into Speaking / Reply Island
      completer.complete(
        'You have two classes today. Want me to read your schedule?',
      );
      await tester.pumpAndSettle();

      expect(find.text('You have two classes today.'), findsOneWidget);
      expect(find.text('Want me to read your schedule?'), findsOneWidget);
      final expandedBear = tester.widget<LivingEnoBear>(find.byType(LivingEnoBear));
      expect(expandedBear.key, equals(initialKey));
      expect(expandedBear.size, greaterThan(48.0));

      // Collapse to pill -> keeps the exact same living bear
      await tester.tap(find.byTooltip('Collapse to pill'));
      await tester.pumpAndSettle();
      final collapsedBear = tester.widget<LivingEnoBear>(find.byType(LivingEnoBear));
      expect(collapsedBear.key, equals(initialKey));
      expect(collapsedBear.size, closeTo(22.0, 2.0));
      expect(dismissed, isFalse);

      // Clean up MascotEngine timers before test exits
      MascotEngine.instance.setAppLifecycleActive(false);
    },
  );
}
