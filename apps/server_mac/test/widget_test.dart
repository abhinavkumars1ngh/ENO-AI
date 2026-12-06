import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:eno_server/main.dart';

void main() {
  testWidgets('server starts stopped and pairing is unavailable', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(bridge, (_) async => null);
    await tester.pumpWidget(const EnoServerApp());
    expect(find.text('Eno Server'), findsOneWidget);
    expect(find.text('Start backend'), findsOneWidget);
    final button = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'New QR invitation'),
    );
    expect(button.onPressed, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
