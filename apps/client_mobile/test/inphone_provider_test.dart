import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:eno_mobile/inphone_provider.dart';
import 'package:eno_mobile/inphone_settings.dart';

class _FakeInPhoneBridge implements InPhoneBridge {
  final _events = StreamController<Map<Object?, Object?>>.broadcast();
  bool installedLfm = false;
  bool loadedLfm = false;
  String backend = 'cpu';
  String state = 'not_installed';
  String? lastSystemPrompt;
  bool cancelledGeneration = false;

  @override
  Stream<Map<Object?, Object?>> get events => _events.stream;

  void emit(Map<Object?, Object?> ev) => _events.add(ev);

  @override
  Future<Map<Object?, Object?>> getDeviceProfile() async => {
    'manufacturer': 'samsung',
    'model': 'SM-G991B',
    'device': 'o1s',
    'androidVersion': '15',
    'apiLevel': 35,
    'socModel': 'Exynos 2100',
    'abis': ['arm64-v8a'],
    'cpuCores': 8,
    'totalRamMb': 7680,
    'availableRamMb': 3400,
    'lowMemory': false,
    'availableStorageMb': 24576,
    'thermalStatus': 'nominal',
    'batteryPercent': 82,
    'charging': false,
    'runtimeVersion': '0.20.1',
  };

  @override
  Future<List<Map<Object?, Object?>>> getAvailableModels() async => [
    {
      'id': 'lfm2.5-1.2b-int4',
      'displayName': 'LFM2.5 1.2B (INT4)',
      'subtitle': 'Primary · Efficient edge instruction model',
      'repoId': 'litert-community/LFM2.5-1.2B-Instruct',
      'filename': 'LFM2.5-1.2B-Instruct_int4_v0200.litertlm',
      'sizeMb': 737,
      'minTotalRamMb': 4096,
      'minFreeRamMb': 1200,
      'minRuntimeVersion': '0.20.0',
      'tier': 'primary',
      'defaultBackend': 'cpu',
      'license': 'LFM Open License v1.0',
      'installed': installedLfm,
      'installedBytes': installedLfm ? 737 * 1024 * 1024 : 0,
      'suitability': 'recommended',
      'suitabilityReason': 'Recommended default for this phone.',
      'loaded': loadedLfm,
    },
    {
      'id': 'gemma3-1b-q4',
      'displayName': 'Gemma 3 1B IT (INT4)',
      'subtitle': 'Lighter fallback · Fast on-device replies',
      'repoId': 'litert-community/Gemma3-1B-IT',
      'filename': 'Gemma3-1B-IT_multi-prefill-seq_q4_block128_ekv4096.task',
      'sizeMb': 689,
      'minTotalRamMb': 3072,
      'minFreeRamMb': 1000,
      'minRuntimeVersion': '0.16.0',
      'tier': 'lighter',
      'defaultBackend': 'cpu',
      'license': 'Gemma Terms of Use',
      'installed': false,
      'installedBytes': 0,
      'suitability': 'supported',
      'suitabilityReason': 'Compatible with this device.',
      'loaded': false,
    },
  ];

  @override
  Future<Map<Object?, Object?>> getModelStatus() async => {
    'state': state,
    'modelId': loadedLfm ? 'lfm2.5-1.2b-int4' : null,
    'backend': backend,
    'runtimeVersion': '0.20.1',
    'error': null,
  };

  @override
  Future<Map<Object?, Object?>> downloadModel(String modelId) async {
    state = 'downloading';
    emit({
      'type': 'download_progress',
      'modelId': modelId,
      'downloadedBytes': 350 * 1024 * 1024,
      'totalBytes': 737 * 1024 * 1024,
      'percent': 48,
    });
    installedLfm = true;
    state = 'installed';
    emit({'type': 'download_done', 'modelId': modelId});
    return {'ok': true, 'started': true};
  }

  @override
  Future<void> cancelDownload() async {
    state = 'not_installed';
    emit({'type': 'download_cancelled'});
  }

  @override
  Future<Map<Object?, Object?>> verifyModel(String modelId) async => {
    'ok': true,
    'modelId': modelId,
    'sha256': 'a' * 64,
  };

  @override
  Future<Map<Object?, Object?>> deleteModel(String modelId) async {
    installedLfm = false;
    loadedLfm = false;
    state = 'not_installed';
    return {'ok': true};
  }

  @override
  Future<Map<Object?, Object?>> loadModel({
    required String modelId,
    required String backend,
    required String systemPrompt,
  }) async {
    this.backend = backend;
    lastSystemPrompt = systemPrompt;
    loadedLfm = true;
    state = 'ready';
    emit({
      'type': 'status',
      'state': 'ready',
      'modelId': modelId,
      'backend': backend,
      'error': null,
    });
    return {'ok': true, 'modelId': modelId, 'backend': backend, 'loadMs': 940};
  }

  @override
  Future<Map<Object?, Object?>> unloadModel() async {
    loadedLfm = false;
    state = installedLfm ? 'installed' : 'not_installed';
    emit({'type': 'status', 'state': state, 'modelId': null, 'backend': backend});
    return {'ok': true};
  }

  @override
  Future<Map<Object?, Object?>> sendMessage({
    required String text,
    required String turnId,
  }) async {
    cancelledGeneration = false;
    Future<void>.microtask(() async {
      emit({'type': 'token_delta', 'turnId': turnId, 'delta': 'Hello '});
      emit({'type': 'token_delta', 'turnId': turnId, 'delta': 'offline!'});
      emit({
        'type': 'generation_done',
        'turnId': turnId,
        'text': 'Hello offline!',
        'ttftMs': 180,
        'totalMs': 640,
        'chunks': 2,
        'tokensPerSec': 14.5,
      });
    });
    return {'ok': true, 'turnId': turnId};
  }

  @override
  Future<void> cancelGeneration() async {
    cancelledGeneration = true;
  }

  @override
  Future<Map<Object?, Object?>> runBenchmark(String prompt) async => {
    'ok': true,
    'modelId': 'lfm2.5-1.2b-int4',
    'backend': backend,
    'ttftMs': 210,
    'totalMs': 1400,
    'chunks': 24,
    'tokensPerSec': 17.1,
    'availableRamMb': 2750,
    'thermalStatus': 'nominal',
    'sampleOutput': 'On-device AI keeps your thoughts private on your phone.',
  };

  String activeMode = 'cloud';

  @override
  Future<String?> getActiveMode() async => activeMode;

  @override
  Future<void> setActiveMode(String mode) async {
    activeMode = mode;
  }

  @override
  Future<bool> resetConversation(String systemPrompt) async => true;

  Future<void> dispose() => _events.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    final store = <String, String>{};
    const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final args = (call.arguments as Map?) ?? const {};
      final key = args['key'] as String?;
      switch (call.method) {
        case 'read':
          return key == null ? null : store[key];
        case 'write':
          if (key != null && args['value'] != null) {
            store[key] = '${args['value']}';
          }
          return null;
        case 'delete':
          if (key != null) store.remove(key);
          return null;
        default:
          return null;
      }
    });
  });

  test('InPhoneController downloads, loads, streams, verifies, and benchmarks', () async {
    final bridge = _FakeInPhoneBridge();
    final ctrl = InPhoneController(bridge: bridge, isAndroidOverride: true);
    await ctrl.init();

    expect(ctrl.isSupported, isTrue);
    expect(ctrl.deviceProfile?.model, 'SM-G991B');
    expect(ctrl.deviceProfile?.socModel, 'Exynos 2100');
    expect(ctrl.catalogue.length, 2);
    expect(ctrl.catalogue.first.suitability, 'recommended');

    final dlOk = await ctrl.downloadModel('lfm2.5-1.2b-int4');
    expect(dlOk, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(ctrl.catalogue.first.installed, isTrue);

    final sha = await ctrl.verifyModel('lfm2.5-1.2b-int4');
    expect(sha, hasLength(64));

    final loaded = await ctrl.loadModel(
      'lfm2.5-1.2b-int4',
      systemPrompt: 'You are ENO.',
    );
    expect(loaded, isTrue);
    expect(ctrl.isReady, isTrue);
    expect(ctrl.statusBanner, 'INPHONE · OFFLINE READY');
    expect(ctrl.compactLabel, 'InPhone · LFM2.5 1.2B');
    expect(bridge.lastSystemPrompt, 'You are ENO.');

    final deltas = <String>[];
    final res = await ctrl.sendTurn('Hi ENO', onDelta: deltas.add);
    expect(deltas, ['Hello ', 'offline!']);
    expect(res.text, 'Hello offline!');
    expect(res.ttftMs, 180);
    expect(res.tokensPerSec, closeTo(14.5, 0.01));

    final bench = await ctrl.runBenchmark();
    expect(bench, isNotNull);
    expect(bench!.tokensPerSec, closeTo(17.1, 0.01));
    expect(bench.thermalStatus, 'nominal');

    await ctrl.unloadModel();
    expect(ctrl.isReady, isFalse);

    ctrl.dispose();
    await bridge.dispose();
  });

  testWidgets('InPhoneSettingsPage renders hardware profile and curated models', (
    tester,
  ) async {
    final bridge = _FakeInPhoneBridge();
    final ctrl = InPhoneController(bridge: bridge, isAndroidOverride: true);
    await ctrl.init();

    await tester.pumpWidget(
      MaterialApp(
        home: InPhoneSettingsPage(controller: ctrl, systemPrompt: 'You are ENO.'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('InPhone · On-Device AI'), findsOneWidget);
    expect(find.text('DETECTED PHONE HARDWARE'), findsOneWidget);
    expect(find.text('Exynos 2100'), findsOneWidget);
    expect(find.text('LFM2.5 1.2B (INT4)'), findsOneWidget);
    expect(find.text('Recommended'), findsOneWidget);
    expect(find.text('Execution Backend'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Gemma 3 1B IT (INT4)'), 200);
    expect(find.text('Gemma 3 1B IT (INT4)'), findsOneWidget);

    ctrl.dispose();
    await bridge.dispose();
  });
}
