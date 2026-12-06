// Native UI evidence only. Synthetic token is never redeemable; no device listener.
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:eno_server/main.dart';
import 'package:eno_server/supervisor.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const statePath = String.fromEnvironment('ENO_VERIFICATION_STATE_DIR');
  if (statePath.isEmpty) {
    throw StateError('Disposable state directory required');
  }
  final state = Directory(statePath);
  await state.create(recursive: true);
  final root = const String.fromEnvironment('ENO_VERIFICATION_REPOSITORY');
  if (root.isEmpty) throw StateError('Verification repository required');
  final admin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  const token = 'DOCUMENTATION-ONLY-NONREDEEMABLE-FIXTURE-000000000000';
  var device = true;
  admin.listen((request) async {
    request.response.headers.contentType = ContentType.json;
    if (request.headers.value('X-Eno-Admin') == null) {
      request.response.statusCode = 401;
    } else if (request.uri.path.endsWith('health')) {
      request.response.write(
        jsonEncode({
          'connected_devices': 0,
          'peak_rss_bytes': 0,
          'invitation_hashes': [
            '09c3e141d43b57f0746be7c212dab8e47388cf3d68a6f6c9c61c1b2da1a32825',
          ],
        }),
      );
    } else if (request.uri.path.endsWith('invitation')) {
      request.response.write(
        jsonEncode({
          'v': 1,
          'scheme': 'eno-pair',
          'host': '127.0.0.1',
          'port': 8443,
          'token': token,
          'cert_sha256': '0' * 64,
          'expires_at': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 5))
              .toIso8601String(),
        }),
      );
    } else if (request.method == 'DELETE') {
      device = false;
      request.response.write('{}');
    } else if (request.uri.path.endsWith('devices')) {
      request.response.write(
        jsonEncode({
          'devices': device
              ? [
                  {
                    'device_id': 'fixture',
                    'name': 'Synthetic test device',
                    'platform': 'ios',
                    'connected': false,
                  },
                ]
              : [],
        }),
      );
    } else {
      request.response.statusCode = 404;
    }
    await request.response.close();
  });
  await File('${state.path}/settings.json').writeAsString(
    jsonEncode({
      'repository': root,
      'python': '/usr/bin/python3',
      'host': '127.0.0.1',
      'admin_port': admin.port,
      'device_port': 8443,
    }),
  );
  runApp(
    MaterialApp(
      home: Banner(
        message: 'SYNTHETIC QA',
        location: BannerLocation.topEnd,
        child: ServerWindow(
          supportDirectory: state,
          createBackend: (changed) => BackendSupervisor(
            repository: root,
            python: '/usr/bin/python3',
            stateDirectory: state.path,
            host: '127.0.0.1',
            adminPort: admin.port,
            onChanged: changed,
            pollInterval: const Duration(milliseconds: 100),
            commandOverride: [
              '-u',
              '-c',
              'import signal,sys,time;signal.signal(signal.SIGTERM,lambda *a:sys.exit(0));time.sleep(3600)',
            ],
          ),
        ),
      ),
    ),
  );
}
