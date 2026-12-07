import 'package:eno_mobile/assist_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('AssistOverlay submits a question, shows reply, and dismisses', (
    tester,
  ) async {
    var dismissed = false;
    var openedApp = false;

    await tester.pumpWidget(
      MaterialApp(
        home: AssistOverlay(
          autoListen: false,
          answerOverride: (q) async => 'Reply to: $q',
          onDismiss: () => dismissed = true,
          onOpenFullApp: () => openedApp = true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('ENO AI'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Hello ENO');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();

    expect(find.text('Reply to: Hello ENO'), findsOneWidget);

    await tester.tap(find.text('Open app'));
    await tester.pumpAndSettle();
    expect(openedApp, isTrue);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(dismissed, isTrue);
  });
}
