import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:eno_server/supervisor.dart';

Future<void> waitFor(bool Function() condition) async {
  for (var i = 0; i < 450; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Owned lifecycle operation timed out');
}

void main() {
  test(
    'broker SIGKILL cleans owned descendants and preserves unrelated process',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'eno-broker-death-',
      );
      final marker = File('${directory.path}/child.pid');
      final unrelated = await Process.start('/usr/bin/python3', [
        '-c',
        'import time; time.sleep(60)',
      ]);
      final server = BackendSupervisor(
        repository: Directory.current.parent.parent.path,
        python: '/usr/bin/python3',
        stateDirectory: directory.path,
        host: 'localhost',
        maxRestarts: 0,
        commandOverride: [
          '-u',
          '-c',
          'import os,signal,time;signal.signal(signal.SIGTERM,signal.SIG_IGN);open("${marker.path}","w").write(str(os.getpid()));time.sleep(60)',
        ],
      );
      int? owned;
      try {
        await server.start();
        await waitFor(marker.existsSync);
        owned = int.parse(await marker.readAsString());
        Process.killPid(server.childPid!, ProcessSignal.sigkill);
        await waitFor(() => !server.running);
        expect(server.lastBrokerExitCode, -9);
        expect(
          server.lastExitCode,
          isNull,
          reason: 'Do not invent backend status after losing its parent',
        );
        expect(server.lastShutdownForced, isTrue);
        await server.stop().timeout(const Duration(seconds: 5));
        expect(server.status, 'stopped-forced');
        expect(
          (await Process.run('/bin/kill', ['-0', '$owned'])).exitCode,
          isNot(0),
        );
        expect(
          (await Process.run('/bin/kill', ['-0', '${unrelated.pid}'])).exitCode,
          0,
        );
      } finally {
        if (owned != null) Process.killPid(owned, ProcessSignal.sigkill);
        await server.dispose();
        unrelated.kill();
        await unrelated.exitCode;
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'a frozen owned broker cannot hang stop or preserve descendants',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'eno-frozen-broker-',
      );
      final marker = File('${directory.path}/child.pid');
      final unrelated = await Process.start('/usr/bin/python3', [
        '-c',
        'import time;time.sleep(60)',
      ]);
      final server = BackendSupervisor(
        repository: Directory.current.parent.parent.path,
        python: '/usr/bin/python3',
        stateDirectory: directory.path,
        host: 'localhost',
        maxRestarts: 0,
        commandOverride: [
          '-u',
          '-c',
          'import os,signal,time;signal.signal(signal.SIGTERM,signal.SIG_IGN);open("${marker.path}","w").write(str(os.getpid()));time.sleep(60)',
        ],
      );
      int? broker, owned;
      try {
        await server.start();
        await waitFor(marker.existsSync);
        broker = server.childPid!;
        owned = int.parse(await marker.readAsString());
        Process.killPid(broker, ProcessSignal.sigstop);
        await server.stop().timeout(const Duration(seconds: 20));
        expect(server.lastShutdownForced, isTrue);
        expect(server.lastBrokerExitCode, -9);
        expect(server.status, 'stopped-forced');
        expect(server.restarts, 0);
        expect(
          (await Process.run('/bin/kill', ['-0', '$owned'])).exitCode,
          isNot(0),
        );
        expect(
          (await Process.run('/bin/kill', ['-0', '${unrelated.pid}'])).exitCode,
          0,
        );
      } finally {
        if (broker != null) Process.killPid(broker, ProcessSignal.sigkill);
        await server.dispose().timeout(const Duration(seconds: 10));
        unrelated.kill();
        await unrelated.exitCode;
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'large malformed child output cannot break shutdown diagnostics',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'eno-output-bounds-',
      );
      final marker = File('${directory.path}/ready');
      final server = BackendSupervisor(
        repository: Directory.current.parent.parent.path,
        python: '/usr/bin/python3',
        stateDirectory: directory.path,
        host: 'localhost',
        commandOverride: [
          '-u',
          '-c',
          'import os,signal,sys,time;signal.signal(signal.SIGTERM,lambda *args:sys.exit(0));os.write(1,b"x"*2000000+b"\\n\\xff\\xfe\\n"+b"x"*2000000);open("${marker.path}","w").close();time.sleep(60)',
        ],
      );
      try {
        await server.start();
        await waitFor(marker.existsSync);
        await server.stop();
        expect(server.lastExitCode, 0);
        expect(server.lastBrokerExitCode, 0);
        expect(server.events.length, lessThan(200));
        expect(server.events.join(), isNot(contains('xxxxx')));
        expect(server.status, 'stopped');
      } finally {
        await server.dispose();
        await directory.delete(recursive: true);
      }
    },
  );
}
