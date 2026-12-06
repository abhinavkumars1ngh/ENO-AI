import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:eno_server/supervisor.dart';

Future<void> waitFor(bool Function() ready) async {
  for (var i = 0; i < 200; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for owned process');
}

void main() {
  for (final code in [0, 7]) {
    test(
      'intentional shutdown preserves actual exit $code without restart',
      () async {
        final dir = await Directory.systemTemp.createTemp('eno-stop');
        final marker = File('${dir.path}/ready');
        final server = BackendSupervisor(
          repository: Directory.current.parent.parent.path,
          python: 'python3',
          stateDirectory: dir.path,
          host: 'localhost',
          commandOverride: [
            '-u',
            '-c',
            'import signal,sys,time; signal.signal(signal.SIGTERM,lambda *args:sys.exit($code)); open(r"${marker.path}","w").close(); time.sleep(60)',
          ],
        );
        try {
          await server.start();
          await waitFor(marker.existsSync);
          await server.stop();
          expect(server.lastExitCode, code);
          expect(server.restarts, 0);
          expect(server.status, code == 0 ? 'stopped' : 'stopped-abnormal');
        } finally {
          await server.dispose();
          await dir.delete(recursive: true);
        }
      },
    );
  }

  test(
    'signal during intentional shutdown remains abnormal without restart',
    () async {
      final dir = await Directory.systemTemp.createTemp('eno-signaled-');
      final marker = File('${dir.path}/ready');
      final server = BackendSupervisor(
        repository: Directory.current.parent.parent.path,
        python: '/usr/bin/python3',
        stateDirectory: dir.path,
        host: 'localhost',
        commandOverride: [
          '-u',
          '-c',
          'import os,signal,time; signal.signal(signal.SIGTERM,lambda *args:os.kill(os.getpid(),signal.SIGUSR1)); open("${marker.path}","w").close();time.sleep(60)',
        ],
      );
      try {
        await server.start();
        await waitFor(marker.existsSync);
        await server.stop();
        expect(server.lastExitCode, (Platform.isMacOS ? -30 : -10));
        expect(server.status, 'stopped-abnormal');
        expect(server.restarts, 0);
      } finally {
        await server.dispose();
        await dir.delete(recursive: true);
      }
    },
  );
  test(
    'forced shutdown kills owned descendants and preserves unrelated process',
    () async {
      final dir = await Directory.systemTemp.createTemp('eno-tree');
      final marker = File('${dir.path}/child');
      final unrelated = await Process.start('python3', [
        '-c',
        'import time;time.sleep(60)',
      ]);
      final server = BackendSupervisor(
        repository: Directory.current.parent.parent.path,
        python: 'python3',
        stateDirectory: dir.path,
        host: 'localhost',
        commandOverride: [
          '-u',
          '-c',
          'import signal,subprocess,sys,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); p=subprocess.Popen([sys.executable,"-c","import signal,time;signal.signal(signal.SIGTERM,signal.SIG_IGN);time.sleep(60)"]); open(r"${marker.path}","w").write(str(p.pid));time.sleep(60)',
        ],
      );
      int? child;
      try {
        await server.start();
        await waitFor(marker.existsSync);
        child = int.parse(await marker.readAsString());
        await Future<void>.delayed(const Duration(milliseconds: 150));
        await server.stop();
        expect(server.lastShutdownForced, isTrue);
        expect(server.status, 'stopped-forced');
        expect(
          (await Process.run('/bin/kill', ['-0', '$child'])).exitCode,
          isNot(0),
        );
        expect(
          (await Process.run('/bin/kill', ['-0', '${unrelated.pid}'])).exitCode,
          0,
        );
      } finally {
        if (child != null) Process.killPid(child, ProcessSignal.sigkill);
        await server.dispose();
        unrelated.kill();
        await unrelated.exitCode;
        await dir.delete(recursive: true);
      }
    },
  );
}
