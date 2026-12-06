import 'package:eno_mobile/bear.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('patting the home bear changes its frame twice', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: EnoBear(interactive: true)),
    );
    String frame() =>
        (tester.widget<Image>(find.byType(Image)).image as AssetImage)
            .assetName;
    final img = tester.widget<Image>(find.byType(Image));
    expect(img.width, 160);
    expect(img.fit, BoxFit.contain);
    expect(frame(), 'assets/bear/idle.png');
    await tester.tap(find.byType(EnoBear));
    await tester.pump();
    expect(frame(), 'assets/bear/happy.png');
    await tester.tap(find.byType(EnoBear));
    await tester.pump();
    expect(frame(), 'assets/bear/hearts.png');
  });
}
