import 'package:eno_mobile/assist_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'AssistOverlay renders top frosted card, toggles voice preset, types question, and shows reply',
    (tester) async {
      var dismissed = false;

      await tester.pumpWidget(
        MaterialApp(
          home: AssistOverlay(
            autoListen: false,
            answerOverride: (q, {photo}) async => 'Reply to: $q',
            onDismiss: () => dismissed = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ENO AI'), findsOneWidget);
      expect(find.text('Type'), findsOneWidget);
      expect(find.text('Photo'), findsOneWidget);
      expect(find.text('Lewis · British'), findsOneWidget);

      // Toggle voice model between Lewis (British male) and Lucy (British female)
      await tester.tap(find.text('Lewis · British'));
      await tester.pumpAndSettle();
      expect(find.text('Lucy · British'), findsOneWidget);

      // Open inline Type bar and submit a question
      await tester.tap(find.text('Type'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Hello ENO');
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();

      expect(find.text('Reply to: Hello ENO'), findsOneWidget);
      expect(find.text('ENO sends hearts'), findsOneWidget);
      expect(dismissed, isFalse);
    },
  );
}
