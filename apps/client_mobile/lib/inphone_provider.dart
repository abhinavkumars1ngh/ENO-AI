import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Lifecycle states for the on-device LiteRT-LM InPhone engine.
enum InPhoneEngineState {
  notInstalled,
  downloading,
  verifying,
  installed,
  loading,
  ready,
  generating,
  cancelling,
  unloading,
  error,
  unsupported;

  static InPhoneEngineState fromWire(String? raw) => switch (raw) {
    'downloading' => InPhoneEngineState.downloading,
    'verifying' => InPhoneEngineState.verifying,
    'installed' => InPhoneEngineState.installed,
    'loading' => InPhoneEngineState.loading,
    'ready' => InPhoneEngineState.ready,
    'generating' => InPhoneEngineState.generating,
    'cancelling' => InPhoneEngineState.cancelling,
    'unloading' => InPhoneEngineState.unloading,
    'error' => InPhoneEngineState.error,
    'unsupported' => InPhoneEngineState.unsupported,
    _ => InPhoneEngineState.notInstalled,
  };
}

class InPhoneDeviceProfile {
  const InPhoneDeviceProfile({
    required this.manufacturer,
    required this.model,
    required this.device,
    required this.androidVersion,
    required this.apiLevel,
    required this.socModel,
    required this.abis,
    required this.cpuCores,
    required this.totalRamMb,
    required this.availableRamMb,
    required this.lowMemory,
    required this.availableStorageMb,
    required this.thermalStatus,
    required this.batteryPercent,
    required this.charging,
    required this.runtimeVersion,
  });

  final String manufacturer;
  final String model;
  final String device;
  final String androidVersion;
  final int apiLevel;
  final String socModel;
  final List<String> abis;
  final int cpuCores;
  final int totalRamMb;
  final int availableRamMb;
  final bool lowMemory;
  final int availableStorageMb;
  final String thermalStatus;
  final int batteryPercent;
  final bool charging;
  final String runtimeVersion;

  double get totalRamGb => totalRamMb / 1024.0;
  double get availableRamGb => availableRamMb / 1024.0;
  double get availableStorageGb => availableStorageMb / 1024.0;

  bool get isThermalElevated =>
      thermalStatus == 'moderate' ||
      thermalStatus == 'severe' ||
      thermalStatus == 'critical';

  factory InPhoneDeviceProfile.fromMap(Map<Object?, Object?> map) {
    final rawAbis = map['abis'];
    final abis = rawAbis is List
        ? rawAbis.map((e) => '$e').toList(growable: false)
        : const <String>[];
    return InPhoneDeviceProfile(
      manufacturer: '${map['manufacturer'] ?? 'Android'}',
      model: '${map['model'] ?? 'Device'}',
      device: '${map['device'] ?? ''}',
      androidVersion: '${map['androidVersion'] ?? ''}',
      apiLevel: (map['apiLevel'] as num?)?.toInt() ?? 0,
      socModel: '${map['socModel'] ?? 'Unknown SoC'}',
      abis: abis,
      cpuCores: (map['cpuCores'] as num?)?.toInt() ?? 0,
      totalRamMb: (map['totalRamMb'] as num?)?.toInt() ?? 0,
      availableRamMb: (map['availableRamMb'] as num?)?.toInt() ?? 0,
      lowMemory: map['lowMemory'] == true,
      availableStorageMb: (map['availableStorageMb'] as num?)?.toInt() ?? 0,
      thermalStatus: '${map['thermalStatus'] ?? 'unknown'}',
      batteryPercent: (map['batteryPercent'] as num?)?.toInt() ?? -1,
      charging: map['charging'] == true,
      runtimeVersion: '${map['runtimeVersion'] ?? '0.20.1'}',
    );
  }
}

class InPhoneModelSpec {
  const InPhoneModelSpec({
    required this.id,
    required this.displayName,
    required this.subtitle,
    required this.repoId,
    required this.filename,
    required this.sizeMb,
    required this.minTotalRamMb,
    required this.minFreeRamMb,
    required this.minRuntimeVersion,
    required this.tier,
    required this.defaultBackend,
    required this.license,
    required this.installed,
    required this.installedBytes,
    required this.suitability,
    required this.suitabilityReason,
    required this.loaded,
  });

  final String id;
  final String displayName;
  final String subtitle;
  final String repoId;
  final String filename;
  final int sizeMb;
  final int minTotalRamMb;
  final int minFreeRamMb;
  final String minRuntimeVersion;
  final String tier;
  final String defaultBackend;
  final String license;
  final bool installed;
  final int installedBytes;
  final String suitability; // recommended | supported | tight_ram | experimental | low_storage | unsupported
  final String suitabilityReason;
  final bool loaded;

  String get shortName {
    final idx = displayName.indexOf('(');
    return (idx > 0 ? displayName.substring(0, idx) : displayName).trim();
  }

  String get formattedSize {
    if (sizeMb >= 1024) {
      return '${(sizeMb / 1024.0).toStringAsFixed(2)} GB';
    }
    return '$sizeMb MB';
  }

  factory InPhoneModelSpec.fromMap(Map<Object?, Object?> map) {
    return InPhoneModelSpec(
      id: '${map['id'] ?? ''}',
      displayName: '${map['displayName'] ?? ''}',
      subtitle: '${map['subtitle'] ?? ''}',
      repoId: '${map['repoId'] ?? ''}',
      filename: '${map['filename'] ?? ''}',
      sizeMb: (map['sizeMb'] as num?)?.toInt() ?? 0,
      minTotalRamMb: (map['minTotalRamMb'] as num?)?.toInt() ?? 0,
      minFreeRamMb: (map['minFreeRamMb'] as num?)?.toInt() ?? 0,
      minRuntimeVersion: '${map['minRuntimeVersion'] ?? ''}',
      tier: '${map['tier'] ?? 'optional'}',
      defaultBackend: '${map['defaultBackend'] ?? 'cpu'}',
      license: '${map['license'] ?? ''}',
      installed: map['installed'] == true,
      installedBytes: (map['installedBytes'] as num?)?.toInt() ?? 0,
      suitability: '${map['suitability'] ?? 'supported'}',
      suitabilityReason: '${map['suitabilityReason'] ?? ''}',
      loaded: map['loaded'] == true,
    );
  }
}

class InPhoneBenchmarkResult {
  const InPhoneBenchmarkResult({
    required this.modelId,
    required this.backend,
    required this.ttftMs,
    required this.totalMs,
    required this.chunks,
    required this.tokensPerSec,
    required this.availableRamMb,
    required this.thermalStatus,
    required this.sampleOutput,
  });

  final String modelId;
  final String backend;
  final int ttftMs;
  final int totalMs;
  final int chunks;
  final double tokensPerSec;
  final int availableRamMb;
  final String thermalStatus;
  final String sampleOutput;

  factory InPhoneBenchmarkResult.fromMap(Map<Object?, Object?> map) {
    return InPhoneBenchmarkResult(
      modelId: '${map['modelId'] ?? ''}',
      backend: '${map['backend'] ?? 'cpu'}',
      ttftMs: (map['ttftMs'] as num?)?.toInt() ?? -1,
      totalMs: (map['totalMs'] as num?)?.toInt() ?? 0,
      chunks: (map['chunks'] as num?)?.toInt() ?? 0,
      tokensPerSec: (map['tokensPerSec'] as num?)?.toDouble() ?? 0.0,
      availableRamMb: (map['availableRamMb'] as num?)?.toInt() ?? 0,
      thermalStatus: '${map['thermalStatus'] ?? 'unknown'}',
      sampleOutput: '${map['sampleOutput'] ?? ''}',
    );
  }
}

class InPhoneTurnResult {
  const InPhoneTurnResult({
    required this.text,
    required this.ttftMs,
    required this.totalMs,
    required this.tokensPerSec,
    required this.cancelled,
  });

  final String text;
  final int ttftMs;
  final int totalMs;
  final double tokensPerSec;
  final bool cancelled;
}

/// Abstract bridge so [InPhoneController] can be tested cleanly without native plugins.
abstract interface class InPhoneBridge {
  Stream<Map<Object?, Object?>> get events;
  Future<Map<Object?, Object?>> getDeviceProfile();
  Future<List<Map<Object?, Object?>>> getAvailableModels();
  Future<Map<Object?, Object?>> getModelStatus();
  Future<Map<Object?, Object?>> downloadModel(String modelId);
  Future<void> cancelDownload();
  Future<Map<Object?, Object?>> verifyModel(String modelId);
  Future<Map<Object?, Object?>> deleteModel(String modelId);
  Future<Map<Object?, Object?>> loadModel({
    required String modelId,
    required String backend,
    required String systemPrompt,
  });
  Future<Map<Object?, Object?>> unloadModel();
  Future<Map<Object?, Object?>> sendMessage({
    required String text,
    required String turnId,
  });
  Future<void> cancelGeneration();
  Future<Map<Object?, Object?>> runBenchmark(String prompt);
  Future<String?> getActiveMode();
  Future<void> setActiveMode(String mode);
  Future<bool> resetConversation(String systemPrompt);
}

final class MethodChannelInPhoneBridge implements InPhoneBridge {
  MethodChannelInPhoneBridge({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) : _method = methodChannel ?? const MethodChannel('local.eno/inphone'),
       _events = eventChannel ?? const EventChannel('local.eno/inphone_events');

  final MethodChannel _method;
  final EventChannel _events;
  Stream<Map<Object?, Object?>>? _broadcast;

  @override
  Stream<Map<Object?, Object?>> get events {
    _broadcast ??= _events
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => e as Map<Object?, Object?>)
        .asBroadcastStream();
    return _broadcast!;
  }

  Future<Map<Object?, Object?>> _invokeMap(
    String method, [
    Map<String, Object?>? args,
  ]) async {
    final res = await _method.invokeMethod<Object?>(method, args);
    if (res is Map) return res;
    return const <Object?, Object?>{};
  }

  @override
  Future<Map<Object?, Object?>> getDeviceProfile() =>
      _invokeMap('getDeviceProfile');

  @override
  Future<List<Map<Object?, Object?>>> getAvailableModels() async {
    final res = await _method.invokeMethod<Object?>('getAvailableModels');
    if (res is List) {
      return res.whereType<Map<Object?, Object?>>().toList(growable: false);
    }
    return const [];
  }

  @override
  Future<Map<Object?, Object?>> getModelStatus() => _invokeMap('getModelStatus');

  @override
  Future<Map<Object?, Object?>> downloadModel(String modelId) =>
      _invokeMap('downloadModel', {'modelId': modelId});

  @override
  Future<void> cancelDownload() async {
    await _method.invokeMethod<Object?>('cancelDownload');
  }

  @override
  Future<Map<Object?, Object?>> verifyModel(String modelId) =>
      _invokeMap('verifyModel', {'modelId': modelId});

  @override
  Future<Map<Object?, Object?>> deleteModel(String modelId) =>
      _invokeMap('deleteModel', {'modelId': modelId});

  @override
  Future<Map<Object?, Object?>> loadModel({
    required String modelId,
    required String backend,
    required String systemPrompt,
  }) => _invokeMap('loadModel', {
    'modelId': modelId,
    'backend': backend,
    'systemPrompt': systemPrompt,
  });

  @override
  Future<Map<Object?, Object?>> unloadModel() => _invokeMap('unloadModel');

  @override
  Future<Map<Object?, Object?>> sendMessage({
    required String text,
    required String turnId,
  }) => _invokeMap('sendMessage', {'text': text, 'turnId': turnId});

  @override
  Future<void> cancelGeneration() async {
    await _method.invokeMethod<Object?>('cancelGeneration');
  }

  @override
  Future<Map<Object?, Object?>> runBenchmark(String prompt) =>
      _invokeMap('runBenchmark', {'prompt': prompt});

  @override
  Future<String?> getActiveMode() async {
    try {
      return await _method.invokeMethod<String>('getActiveMode');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> setActiveMode(String mode) async {
    try {
      await _method.invokeMethod<Object?>('setActiveMode', {'mode': mode});
    } catch (_) {}
  }

  @override
  Future<bool> resetConversation(String systemPrompt) async {
    try {
      final res = await _invokeMap('resetConversation', {
        'systemPrompt': systemPrompt,
      });
      return res['ok'] == true;
    } catch (_) {
      return false;
    }
  }
}

class InPhoneController extends ChangeNotifier {
  InPhoneController({
    InPhoneBridge? bridge,
    FlutterSecureStorage? storage,
    bool? isAndroidOverride,
  }) : _bridge = bridge ?? MethodChannelInPhoneBridge(),
       _storage = storage ?? const FlutterSecureStorage(),
       _isAndroid =
           isAndroidOverride ??
           (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static const _prefModelKey = 'eno_inphone_selected_model_v1';
  static const _prefBackendKey = 'eno_inphone_backend_v1';

  final InPhoneBridge _bridge;
  final FlutterSecureStorage _storage;
  final bool _isAndroid;

  StreamSubscription<Map<Object?, Object?>>? _eventSub;
  bool _disposed = false;
  bool _initialized = false;

  InPhoneEngineState engineState = InPhoneEngineState.notInstalled;
  InPhoneDeviceProfile? deviceProfile;
  List<InPhoneModelSpec> catalogue = const [];
  String? selectedModelId;
  String? loadedModelId;
  String selectedBackend = 'cpu'; // cpu default; gpu opt-in
  String runtimeVersion = '0.20.1';
  String? lastError;

  // Download progress state
  String? downloadingModelId;
  int downloadProgressPercent = 0;
  int downloadedBytes = 0;
  int downloadTotalBytes = 0;

  // Verification / benchmark state
  String? verifiedSha256;
  String? verifiedModelId;
  bool benchmarkRunning = false;
  InPhoneBenchmarkResult? lastBenchmark;

  // Active streaming turn
  String? _activeTurnId;
  Completer<InPhoneTurnResult>? _turnCompleter;
  void Function(String delta)? _onDelta;
  final StringBuffer _turnBuffer = StringBuffer();
  int _turnSeq = 0;

  bool get isSupported => _isAndroid;
  bool get isReady =>
      engineState == InPhoneEngineState.ready && loadedModelId != null;
  bool get isGenerating => engineState == InPhoneEngineState.generating;
  bool get isDownloading =>
      engineState == InPhoneEngineState.downloading ||
      downloadingModelId != null;

  InPhoneModelSpec? get activeModelSpec {
    final id = loadedModelId ?? selectedModelId;
    if (id == null) return null;
    for (final m in catalogue) {
      if (m.id == id) return m;
    }
    return null;
  }

  /// Concise chip label shown in the ENO header when InPhone is active.
  String get compactLabel {
    final spec = activeModelSpec;
    if (spec != null) {
      return 'InPhone · ${spec.shortName}';
    }
    return 'InPhone · Setup model';
  }

  /// Subtle status banner shown below the provider selector.
  String get statusBanner {
    if (!isSupported) return 'INPHONE · ANDROID ONLY';
    return switch (engineState) {
      InPhoneEngineState.ready => 'INPHONE · OFFLINE READY',
      InPhoneEngineState.generating => 'RUNNING ON THIS PHONE',
      InPhoneEngineState.loading => 'LOADING MODEL ON PHONE…',
      InPhoneEngineState.downloading =>
        'DOWNLOADING MODEL ($downloadProgressPercent%)',
      InPhoneEngineState.verifying => 'VERIFYING MODEL…',
      InPhoneEngineState.error => 'INPHONE · NEEDS ATTENTION',
      _ =>
        catalogue.any((m) => m.installed)
            ? 'INPHONE · MODEL INSTALLED'
            : 'INPHONE · DOWNLOAD A MODEL',
    };
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    if (!_isAndroid) {
      engineState = InPhoneEngineState.unsupported;
      _notify();
      return;
    }
    try {
      selectedModelId = await _storage.read(key: _prefModelKey);
      final savedBackend = await _storage.read(key: _prefBackendKey);
      if (savedBackend == 'cpu' || savedBackend == 'gpu') {
        selectedBackend = savedBackend!;
      }
    } catch (_) {}

    _eventSub?.cancel();
    _eventSub = _bridge.events.listen(
      _handleNativeEvent,
      onError: (Object err) {
        lastError = 'InPhone event stream error: $err';
        _notify();
      },
    );

    await refreshAll();
  }

  Future<void> refreshAll() async {
    if (!_isAndroid) return;
    try {
      final results = await Future.wait([
        _bridge.getDeviceProfile(),
        _bridge.getAvailableModels(),
        _bridge.getModelStatus(),
      ]);
      final profileMap = results[0] as Map<Object?, Object?>;
      if (profileMap.isNotEmpty) {
        deviceProfile = InPhoneDeviceProfile.fromMap(profileMap);
        runtimeVersion = deviceProfile!.runtimeVersion;
      }
      final modelsList = results[1] as List<Map<Object?, Object?>>;
      catalogue = modelsList
          .map(InPhoneModelSpec.fromMap)
          .toList(growable: false);

      final statusMap = results[2] as Map<Object?, Object?>;
      engineState = InPhoneEngineState.fromWire(statusMap['state'] as String?);
      loadedModelId = statusMap['modelId'] as String?;
      if (statusMap['backend'] is String) {
        selectedBackend = statusMap['backend'] as String;
      }
      if (statusMap['runtimeVersion'] is String) {
        runtimeVersion = statusMap['runtimeVersion'] as String;
      }
      lastError = statusMap['error'] as String?;

      if (selectedModelId == null && statusMap['lastModelId'] is String) {
        selectedModelId = statusMap['lastModelId'] as String;
      }
      if (selectedModelId == null && catalogue.isNotEmpty) {
        final installed = catalogue.where((m) => m.installed);
        selectedModelId = installed.isNotEmpty
            ? installed.first.id
            : catalogue.first.id;
      }
      if (engineState == InPhoneEngineState.notInstalled &&
          catalogue.any((m) => m.installed)) {
        engineState = InPhoneEngineState.installed;
      }
    } catch (e) {
      lastError = 'Could not query InPhone engine: $e';
    }
    _notify();
  }

  void _handleNativeEvent(Map<Object?, Object?> event) {
    final type = event['type'] as String?;
    switch (type) {
      case 'status':
        final next = InPhoneEngineState.fromWire(event['state'] as String?);
        engineState = next;
        loadedModelId = event['modelId'] as String?;
        lastError = event['error'] as String?;
        if (next != InPhoneEngineState.downloading) {
          downloadingModelId = null;
        }
        _notify();
        break;
      case 'download_progress':
        downloadingModelId = event['modelId'] as String?;
        downloadedBytes = (event['downloadedBytes'] as num?)?.toInt() ?? 0;
        downloadTotalBytes = (event['totalBytes'] as num?)?.toInt() ?? 0;
        downloadProgressPercent = (event['percent'] as num?)?.toInt() ?? 0;
        engineState = InPhoneEngineState.downloading;
        _notify();
        break;
      case 'download_done':
      case 'download_complete':
        downloadingModelId = null;
        downloadProgressPercent = 100;
        final doneId = event['modelId'] as String?;
        if (doneId != null) {
          selectedModelId = doneId;
          unawaited(
            _storage.write(key: _prefModelKey, value: doneId).catchError((_) {}),
          );
        }
        unawaited(refreshAll());
        break;
      case 'download_cancelled':
        downloadingModelId = null;
        downloadProgressPercent = 0;
        unawaited(refreshAll());
        break;
      case 'download_error':
        downloadingModelId = null;
        lastError = '${event['error'] ?? 'Model download failed.'}';
        engineState = InPhoneEngineState.error;
        _notify();
        break;
      case 'token_delta':
        final turnId = event['turnId'] as String?;
        if (turnId == null || turnId != _activeTurnId) return;
        final delta = '${event['delta'] ?? ''}';
        if (delta.isNotEmpty) {
          _turnBuffer.write(delta);
          _onDelta?.call(delta);
        }
        break;
      case 'generation_done':
        final turnId = event['turnId'] as String?;
        if (turnId == null || turnId != _activeTurnId) return;
        final completer = _turnCompleter;
        final finalText = (event['text'] as String?) ?? _turnBuffer.toString();
        _clearActiveTurn();
        if (completer != null && !completer.isCompleted) {
          completer.complete(
            InPhoneTurnResult(
              text: finalText.trim(),
              ttftMs: (event['ttftMs'] as num?)?.toInt() ?? -1,
              totalMs: (event['totalMs'] as num?)?.toInt() ?? 0,
              tokensPerSec: (event['tokensPerSec'] as num?)?.toDouble() ?? 0.0,
              cancelled: false,
            ),
          );
        }
        break;
      case 'generation_cancelled':
        final turnId = event['turnId'] as String?;
        if (turnId == null || turnId != _activeTurnId) return;
        final completer = _turnCompleter;
        final partialText = (event['text'] as String?) ?? _turnBuffer.toString();
        _clearActiveTurn();
        if (completer != null && !completer.isCompleted) {
          completer.complete(
            InPhoneTurnResult(
              text: partialText.trim(),
              ttftMs: -1,
              totalMs: 0,
              tokensPerSec: 0,
              cancelled: true,
            ),
          );
        }
        break;
      case 'generation_error':
        final turnId = event['turnId'] as String?;
        if (turnId == null || turnId != _activeTurnId) return;
        final completer = _turnCompleter;
        final err = '${event['error'] ?? 'On-device generation failed.'}';
        lastError = err;
        _clearActiveTurn();
        if (completer != null && !completer.isCompleted) {
          completer.completeError(StateError(err));
        }
        _notify();
        break;
    }
  }

  void _clearActiveTurn() {
    _activeTurnId = null;
    _turnCompleter = null;
    _onDelta = null;
    _turnBuffer.clear();
  }

  Future<String?> getSavedActiveMode() async {
    if (!_isAndroid) return null;
    return _bridge.getActiveMode();
  }

  Future<void> setSavedActiveMode(String mode) async {
    if (!_isAndroid) return;
    await _bridge.setActiveMode(mode);
  }

  Future<void> setBackend(String backend) async {
    if (backend != 'cpu' && backend != 'gpu') return;
    selectedBackend = backend;
    try {
      await _storage.write(key: _prefBackendKey, value: backend);
    } catch (_) {}
    _notify();
  }

  Future<bool> downloadModel(String modelId) async {
    if (!_isAndroid) return false;
    lastError = null;
    downloadingModelId = modelId;
    downloadProgressPercent = 0;
    downloadedBytes = 0;
    downloadTotalBytes = 0;
    _notify();

    final res = await _bridge.downloadModel(modelId);
    if (res['ok'] != true) {
      downloadingModelId = null;
      lastError = '${res['error'] ?? 'Could not start download.'}';
      _notify();
      return false;
    }
    if (res['alreadyInstalled'] == true) {
      downloadingModelId = null;
      await refreshAll();
    }
    return true;
  }

  Future<void> cancelDownload() async {
    if (!_isAndroid) return;
    await _bridge.cancelDownload();
    downloadingModelId = null;
    downloadProgressPercent = 0;
    _notify();
  }

  Future<String?> verifyModel(String modelId) async {
    if (!_isAndroid) return null;
    lastError = null;
    final res = await _bridge.verifyModel(modelId);
    if (res['ok'] == true) {
      verifiedModelId = modelId;
      verifiedSha256 = res['sha256'] as String?;
      _notify();
      return verifiedSha256;
    }
    lastError = '${res['error'] ?? 'Verification failed.'}';
    _notify();
    return null;
  }

  Future<bool> deleteModel(String modelId) async {
    if (!_isAndroid) return false;
    final res = await _bridge.deleteModel(modelId);
    if (res['ok'] == true) {
      if (verifiedModelId == modelId) {
        verifiedModelId = null;
        verifiedSha256 = null;
      }
      await refreshAll();
      return true;
    }
    lastError = '${res['error'] ?? 'Delete failed.'}';
    _notify();
    return false;
  }

  Future<bool> loadModel(
    String modelId, {
    String? backend,
    String systemPrompt = '',
  }) async {
    if (!_isAndroid) return false;
    lastError = null;
    final useBackend = backend ?? selectedBackend;
    engineState = InPhoneEngineState.loading;
    _notify();

    final res = await _bridge.loadModel(
      modelId: modelId,
      backend: useBackend,
      systemPrompt: systemPrompt,
    );
    if (res['ok'] == true) {
      selectedModelId = modelId;
      loadedModelId = modelId;
      selectedBackend = useBackend;
      try {
        await _storage.write(key: _prefModelKey, value: modelId);
        await _storage.write(key: _prefBackendKey, value: useBackend);
      } catch (_) {}
      await refreshAll();
      return true;
    }
    lastError = '${res['error'] ?? 'Failed to load model on phone.'}';
    engineState = InPhoneEngineState.error;
    _notify();
    return false;
  }

  /// Ensures the preferred installed model is loaded before sending a turn.
  Future<bool> ensureModelLoaded({String systemPrompt = ''}) async {
    if (!_isAndroid) return false;
    if (isReady) return true;
    await refreshAll();
    if (isReady) return true;

    final installed = catalogue.where((m) => m.installed).toList();
    if (installed.isEmpty) {
      lastError =
          'No InPhone model is downloaded yet. Tap "InPhone · Setup model" to download LFM2.5 1.2B or Gemma 3 1B.';
      _notify();
      return false;
    }
    final targetId = installed.any((m) => m.id == selectedModelId)
        ? selectedModelId!
        : installed.first.id;
    return loadModel(targetId, systemPrompt: systemPrompt);
  }

  Future<void> unloadModel() async {
    if (!_isAndroid) return;
    await _bridge.unloadModel();
    loadedModelId = null;
    await refreshAll();
  }

  Future<void> resetConversation({String systemPrompt = ''}) async {
    if (!_isAndroid || !isReady) return;
    await _bridge.resetConversation(systemPrompt);
  }

  Future<InPhoneTurnResult> sendTurn(
    String text, {
    void Function(String delta)? onDelta,
    String systemPrompt = '',
  }) async {
    if (!_isAndroid) {
      throw StateError('InPhone on-device inference is currently Android-only.');
    }
    if (!isReady) {
      final loaded = await ensureModelLoaded(systemPrompt: systemPrompt);
      if (!loaded) {
        throw StateError(
          lastError ?? 'No InPhone model is loaded on this phone.',
        );
      }
    }
    if (_activeTurnId != null) {
      await cancelGeneration();
    }

    final turnId = 'turn-${DateTime.now().microsecondsSinceEpoch}-${++_turnSeq}';
    _activeTurnId = turnId;
    _onDelta = onDelta;
    _turnBuffer.clear();
    final completer = Completer<InPhoneTurnResult>();
    _turnCompleter = completer;

    final res = await _bridge.sendMessage(text: text, turnId: turnId);
    if (res['ok'] != true) {
      _clearActiveTurn();
      final err = '${res['error'] ?? 'InPhone could not start generation.'}';
      lastError = err;
      _notify();
      throw StateError(err);
    }

    return completer.future;
  }

  Future<void> cancelGeneration() async {
    if (!_isAndroid) return;
    await _bridge.cancelGeneration();
  }

  Future<InPhoneBenchmarkResult?> runBenchmark({
    String prompt =
        'In two short sentences, explain what makes an on-device assistant private.',
  }) async {
    if (!_isAndroid) return null;
    if (!isReady) {
      lastError = 'Load a model before running the benchmark.';
      _notify();
      return null;
    }
    benchmarkRunning = true;
    lastError = null;
    _notify();
    try {
      final res = await _bridge.runBenchmark(prompt);
      if (res['ok'] == true) {
        lastBenchmark = InPhoneBenchmarkResult.fromMap(res);
        return lastBenchmark;
      }
      lastError = '${res['error'] ?? 'Benchmark failed.'}';
      return null;
    } finally {
      benchmarkRunning = false;
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _eventSub?.cancel();
    super.dispose();
  }
}
