import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:eno_server/supervisor.dart';

Future<void> until(bool Function() condition) async {
  for (var i = 0; i < 150; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  fail('Expected supervisor condition timed out');
}

void main() {
  test(
    'stopping affects only owned child; raw output never reaches logs',
    () async {
      final directory = await Directory.systemTemp.createTemp('eno-supervisor');
      final unrelated = await Process.start('python3', [
        '-c',
        'import time; time.sleep(60)',
      ]);
      final server = BackendSupervisor(
        repository: Directory.current.parent.parent.path,
        python: 'python3',
        stateDirectory: directory.path,
        host: 'localhost',
        commandOverride: [
          '-u',
          '-c',
          'import time; print("SENSITIVE_DEVICE_TOKEN"); print("backend_event: listeners_starting"); time.sleep(60)',
        ],
      );
      try {
        await server.start();
        expect(server.childPid, isNotNull);
        await until(
          () => server.events.any((e) => e.contains('listeners_starting')),
        );
        final owned = server.childPid!;
        await server.stop();
        expect(server.childPid, isNull);
        expect(
          (await Process.run('/bin/kill', ['-0', '$owned'])).exitCode,
          isNot(0),
        );
        expect(
          (await Process.run('/bin/kill', ['-0', '${unrelated.pid}'])).exitCode,
          0,
        );
        expect(
          server.events.join('\n'),
          isNot(contains('SENSITIVE_DEVICE_TOKEN')),
        );
      } finally {
        await server.dispose();
        unrelated.kill();
        await unrelated.exitCode;
        await directory.delete(recursive: true);
      }
    },
  );

  test('crash loop backs off and stops after bounded retries', () async {
    final directory = await Directory.systemTemp.createTemp('eno-crash');
    final server = BackendSupervisor(
      repository: Directory.current.parent.parent.path,
      python: 'python3',
      stateDirectory: directory.path,
      host: 'localhost',
      commandOverride: ['-c', 'raise SystemExit(7)'],
      maxRestarts: 1,
    );
    try {
      await server.start();
      await until(() => server.status == 'crash-loop stopped');
      expect(server.restarts, 1);
      expect(
        server.events.where((e) => e.contains('Starting owned backend')).length,
        2,
      );
      expect(server.running, isFalse);
    } finally {
      await server.dispose();
      await directory.delete(recursive: true);
    }
  });

  test('stop during asynchronous spawn does not orphan a process', () async {
    final directory = await Directory.systemTemp.createTemp('eno-race');
    final server = BackendSupervisor(
      repository: Directory.current.parent.parent.path,
      python: 'python3',
      stateDirectory: directory.path,
      host: 'localhost',
      commandOverride: ['-c', 'import time; time.sleep(60)'],
    );
    try {
      final launching = server.start();
      await server.stop();
      await launching;
      expect(server.childPid, isNull);
      expect(server.running, isFalse);
    } finally {
      await server.dispose();
      await directory.delete(recursive: true);
    }
  });
}
