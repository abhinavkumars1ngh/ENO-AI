// Explicit opt-in production-runtime smoke test. Uses isolated state and storage.
import 'dart:async';
import 'dart:io';
import 'package:eno_server/supervisor.dart';

Future<int> freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<void> main() async {
  final root = Directory.current.parent.parent.path;
  final state = await Directory.systemTemp.createTemp('eno-real-supervisor-');
  final ap = await freePort();
  var dp = await freePort();
  while (dp == ap) {
    dp = await freePort();
  }
  final backend = BackendSupervisor(
    repository: root,
    python: '${Platform.environment['HOME']}/mlx/.venv/bin/python',
    stateDirectory: state.path,
    host: 'localhost',
    adminPort: ap,
    devicePort: dp,
    pollInterval: const Duration(milliseconds: 100),
    environmentOverride: {
      'ENO_TESTING': '0',
      'STORAGE_DIR': state.path,
      'DATABASE_URL': 'sqlite:///${state.path}/eno.db',
      'PYTHONDONTWRITEBYTECODE': '1',
      'ENO_LIFE_ENGINE': '0',
    },
  );
  final watch = Stopwatch()..start();
  try {
    await backend.start();
    while (backend.status != 'ready' &&
        watch.elapsed < const Duration(seconds: 30)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!backend.running) throw StateError('Runtime failed');
    }
    if (backend.status != 'ready') throw StateError('Readiness timeout');
    final rss = backend.health!['peak_rss_bytes'];
    final ready = watch.elapsedMilliseconds;
    await backend.stop();
    if (backend.lastExitCode != 0 ||
        backend.lastShutdownForced ||
        backend.restarts != 0) {
      throw StateError(
        'Abnormal shutdown: ${backend.lastExitCode}, ${backend.status}',
      );
    }
    stdout.writeln(
      'Real supervisor: ready_ms=$ready peak_rss_bytes=$rss backend_exit=${backend.lastExitCode} status=${backend.status} restarts=${backend.restarts}',
    );
  } finally {
    await backend.dispose();
    await state.delete(recursive: true);
  }
}
