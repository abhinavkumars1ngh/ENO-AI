import 'package:eno_mobile/generated_reply.dart';
import 'package:eno_mobile/conversation_views.dart';
import 'package:eno_mobile/bear.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget page(String answer) =>
      MaterialApp(home: Scaffold(body: GeneratedReply(answer)));

  testWidgets(
    'Voice docks the bear and scrolls the full reply beneath a fixed header',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(375, 430));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Widget voice(String reply) => MaterialApp(
        home: Scaffold(
          body: VoiceSurface(
            heading: 'ENO',
            detail: reply,
            action: 'Talk',
            actionLabel: 'Talk',
            icon: Icons.mic,
            active: false,
            onAction: () {},
            completedReply: true,
            showReply: reply.isNotEmpty,
          ),
        ),
      );
      await tester.pumpWidget(voice(''));
      final idle = tester.getCenter(find.byType(EnoBear));
      final answer = List.generate(
        80,
        (i) => 'Line $i of the answer',
      ).join('\n');
      await tester.pumpWidget(voice(answer));
      await tester.pumpAndSettle();
      final corner = tester.getCenter(find.byType(EnoBear));
      expect(corner.dx, greaterThan(idle.dx));
      expect(corner.dy, lessThan(idle.dy));
      final view = find.byType(SingleChildScrollView);
      final scroll = tester.state<ScrollableState>(
        find.descendant(of: view, matching: find.byType(Scrollable)).first,
      );
      expect(scroll.position.maxScrollExtent, greaterThan(0));
      await tester.drag(view, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, greaterThan(0));
      expect(tester.getCenter(find.byType(EnoBear)), corner);
      await tester.tap(find.byType(EnoBear));
      await tester.pump();
      expect(tester.getSemantics(find.byType(EnoBear)).value, 'ENO smiles');
    },
  );

  testWidgets('a requested chart can use numeric bullet pairs', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: GeneratedReply(
            'Weekly study\n- Mon: 20 minutes\n- Tue: 35 minutes',
            preferChart: true,
          ),
        ),
      ),
    );
    expect(find.text('Show table'), findsOneWidget);
    await tester.tap(find.text('Show table'));
    await tester.pumpAndSettle();
    expect(find.text('35 minutes'), findsOneWidget);
  });
  testWidgets(
    'numeric comparison has a reversible chart and retains the source values',
    (tester) async {
      await tester.pumpWidget(
        page(
          'For this example:\n| Day | Steps |\n| --- | --- |\n| Monday | 1200 |\n| Tuesday | 1500 |',
        ),
      );
      expect(find.byType(DataTable), findsOneWidget);
      expect(find.text('1500'), findsOneWidget);
      await tester.tap(find.text('Show chart'));
      await tester.pumpAndSettle();
      expect(find.text('Show table'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Show table'));
      await tester.pumpAndSettle();
      expect(find.text('1200'), findsOneWidget);
    },
  );

  testWidgets('renders ordered steps and preserves surrounding prose', (
    tester,
  ) async {
    await tester.pumpWidget(
      page('Try this\n1. Walk outside\n2. Stretch\nEnjoy your break.'),
    );
    expect(find.byType(CircleAvatar), findsNWidgets(2));
    expect(find.text('Walk outside'), findsOneWidget);
    expect(find.text('Enjoy your break.'), findsOneWidget);
  });

  testWidgets('ordinary prose, incomplete tables and code remain text', (
    tester,
  ) async {
    for (final text in [
      'It is four.',
      '| Day | Total |\n| --- | --- |',
      '```text\n1. Walk\n2. Run\n```',
    ]) {
      await tester.pumpWidget(page(text));
      expect(find.text(text), findsOneWidget);
      expect(find.byType(DataTable), findsNothing);
    }
  });

  testWidgets('renders styled Python code block, Mermaid flowchart, and mixed table + code', (
    tester,
  ) async {
    const reply = '''Here is the Python code and workflow:

```python
def greet(name):
    return f"Hello, {name}!"
```

```mermaid
flowchart TD
  A[User Prompt] -->|Analyze| B{Needs Code?}
  B -->|Yes| C[Return Python]
```

| Language | Speed |
| --- | --- |
| Python | 80 |
| Dart | 95 |
''';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: GeneratedReply(reply)),
        ),
      ),
    );
    expect(find.text('PYTHON'), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('FLOWCHART'), findsOneWidget);
    expect(find.text('User Prompt'), findsOneWidget);
    expect(find.text('Return Python'), findsOneWidget);
    expect(find.byType(DataTable), findsOneWidget);
  });
}
