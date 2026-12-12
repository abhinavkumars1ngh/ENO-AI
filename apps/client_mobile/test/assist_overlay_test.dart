import 'dart:async';
import 'package:eno_mobile/assist_overlay.dart';
import 'package:eno_mobile/bear.dart';
import 'package:eno_mobile/mascot/mascot_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Dynamic Island separates activity from user-controlled presentation, preserves continuous interactive bear, and never auto-expands',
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

      final initialKey =
          tester.widget<LivingEnoBear>(find.byType(LivingEnoBear)).key;

      // Toggle voice model between Lewis (British male) and Lucy (British female)
      await tester.tap(find.text('Lewis · British'));
      await tester.pumpAndSettle();
      expect(find.text('Lucy · British'), findsOneWidget);

      // Submit a question -> shows Thinking status cleanly with zero spinners
      await tester.tap(find.text('Type'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'What classes do I have?');
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Thinking'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      // Collapse explicitly to Compact Pill while thinking continues in background
      await tester.tap(find.byTooltip('Collapse to pill'));
      await tester.pumpAndSettle();
      expect(find.text('Thinking'), findsOneWidget);
      final compactBear =
          tester.widget<LivingEnoBear>(find.byType(LivingEnoBear));
      expect(compactBear.key, equals(initialKey));
      expect(compactBear.size, closeTo(22.0, 2.0));

      // Tapping the bear directly while thinking pets it without cancelling or dismissing
      await tester.tap(find.byType(LivingEnoBear));
      await tester.pump();
      expect(MascotEngine.instance.isBeingPetted, isTrue);
      expect(find.text('Thinking'), findsOneWidget);
      expect(dismissed, isFalse);

      // Complete AI response while collapsed -> stays compact (never auto-expands!)
      completer.complete(
        'You have two classes today. Want me to read your schedule?',
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<LivingEnoBear>(find.byType(LivingEnoBear)).size,
        closeTo(22.0, 2.0),
      );

      // User explicitly taps the compact pill to expand and view the completed response
      await tester.tap(find.text('eno.'));
      await tester.pumpAndSettle();
      expect(find.text('You have two classes today.'), findsOneWidget);
      expect(find.text('Want me to read your schedule?'), findsOneWidget);
      expect(
        tester.widget<LivingEnoBear>(find.byType(LivingEnoBear)).key,
        equals(initialKey),
      );
      expect(dismissed, isFalse);

      MascotEngine.instance.setAppLifecycleActive(false);
    },
  );
}
