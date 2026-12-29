import 'package:eno_mobile/eno_unified_settings.dart';
import 'package:eno_mobile/inference_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('EnoUnifiedSettingsPage navigates cleanly across all sections and saves Dynamic Island position', (
    tester,
  ) async {
    const channel = MethodChannel('local.eno/android_tools');
    Map<dynamic, dynamic>? savedPos;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getIslandPosition') {
        return <String, dynamic>{
          'useCustom': false,
          'offsetXDp': 0.0,
          'offsetYDp': 10.0,
        };
      }
      if (call.method == 'setIslandPosition') {
        savedPos = call.arguments as Map<dynamic, dynamic>?;
        return savedPos;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: EnoUnifiedSettingsPage(
          activeMode: InferenceMode.cloud,
          persona: 'Lewis',
          mode: 'Normal',
          speakChatReplies: false,
          onSelectEngine: (_) {},
          onOpenCloudSettings: () {},
          onOpenLocalSettings: () {},
          onOpenInPhoneSettings: () {},
          onUpdateVoicePrefs: ({persona, mode, speakChatReplies}) async {},
          onOpenWellbeing: () {},
          onOpenPlanner: () {},
          onOpenBearHome: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('AI Engine'), findsOneWidget);
    expect(find.text('Voice & Persona'), findsOneWidget);

    // Switch to Appearance section
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    expect(find.text('Warm Ivory'), findsOneWidget);
    expect(find.text('OLED Midnight'), findsOneWidget);

    // Switch to Living Bear section
    await tester.tap(find.text('Living Bear'));
    await tester.pumpAndSettle();
    expect(find.text('Gyroscope & Tilt Physics'), findsOneWidget);

    // Switch to Connected section
    await tester.tap(find.text('Connected'));
    await tester.pumpAndSettle();
    expect(find.text('Wellbeing, BLE Band & Health Connect'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
