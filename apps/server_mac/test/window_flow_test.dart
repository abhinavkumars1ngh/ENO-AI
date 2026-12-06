import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:eno_server/main.dart';
import 'package:eno_server/supervisor.dart';
import 'package:eno_core/eno_core.dart';

Future<void> settleUntil(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 200; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  fail('UI operation did not complete');
}

void main() {
  for (final width in [520.0, 820.0]) {
    testWidgets('start, poll, pair, export, failed revoke, stop and quit $width', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      HttpOverrides.global = null;
      final root = Directory.current.parent.parent.path;
      final directory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('eno-window-'),
      );
      final http = await tester.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      final settings = File('${directory!.path}/settings.json');
      await tester.runAsync(
        () => settings.writeAsString(
          jsonEncode({
            'repository': root,
            'python': '/usr/bin/python3',
            'host': 'localhost',
            'admin_port': http!.port,
            'device_port': 8443,
          }),
        ),
      );
      var revoked = false;
      var terminated = false;
      final requests = <String>[];
      http!.listen((request) async {
        if ((request.headers.value('X-Eno-Admin')?.length ?? 0) < 32) {
          throw StateError('Missing admin credential');
        }
        requests.add(request.uri.path);
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path.endsWith('health')) {
          request.response.write(
            jsonEncode({
              'connected_devices': 1,
              'peak_rss_bytes': 1048576,
              'invitation_hashes': [pairingTokenDigest('test-only-token')],
            }),
          );
        } else if (request.method == 'DELETE') {
          revoked = true;
          request.response.statusCode = 500;
        } else if (request.uri.path.endsWith('devices')) {
          request.response.write(
            jsonEncode({
              'devices': [
                {
                  'device_id': 'phone',
                  'name': 'Phone',
                  'platform': 'ios',
                  'connected': true,
                },
              ],
            }),
          );
        } else {
          request.response.write(
            jsonEncode({
              'token': 'test-only-token',
              'cert_sha256': 'a' * 64,
              'expires_at': DateTime.now()
                  .add(const Duration(minutes: 5))
                  .toIso8601String(),
            }),
          );
        }
        await request.response.close();
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(bridge, (call) async {
            if (call.method == 'qr') {
              return Uint8List.fromList(
                base64Decode(
                  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII=',
                ),
              );
            }
            if (call.method == 'terminate') {
              terminated = true;
            }
            return null;
          });
      BackendSupervisor? server;
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: ServerWindow(
              supportDirectory: directory,
              createBackend: (changed) => server = BackendSupervisor(
                repository: root,
                python: '/usr/bin/python3',
                stateDirectory: directory.path,
                host: 'localhost',
                adminPort: http.port,
                pollInterval: const Duration(milliseconds: 50),
                onChanged: changed,
                commandOverride: [
                  '-u',
                  '-c',
                  'import signal,sys,time; signal.signal(signal.SIGTERM,lambda *args:sys.exit(0)); print("backend_event: listeners_starting");time.sleep(60)',
                ],
              ),
            ),
          ),
        );
        await settleUntil(
          tester,
          () =>
              tester
                  .widget<TextField>(find.byType(TextField).first)
                  .controller!
                  .text ==
              root,
        );
        await tester.ensureVisible(find.text('Start backend'));
        await tester.runAsync(() => tester.tap(find.text('Start backend')));
        await settleUntil(tester, () => server?.status == 'ready');
        await tester.ensureVisible(find.text('New QR invitation'));
        await tester.runAsync(() => tester.tap(find.text('New QR invitation')));
        await settleUntil(
          tester,
          () => find.byType(Image).evaluate().isNotEmpty,
        );
        final save = find.text('Save private invitation for CLI echo demo');
        await tester.ensureVisible(save);
        await tester.runAsync(() => tester.tap(save));
        final exported = File('${directory.path}/echo-invitation.json');
        await settleUntil(
          tester,
          () => find
              .textContaining('Private CLI invitation saved')
              .evaluate()
              .isNotEmpty,
        );
        await tester.runAsync(() async {
          expect(
            jsonDecode(await exported.readAsString())['token'],
            'test-only-token',
          );
          final stat = await Process.run('/usr/bin/stat', [
            '-f',
            '%Lp',
            exported.path,
          ]);
          expect(stat.stdout.toString().trim(), '600');
        });
        await settleUntil(
          tester,
          () => find.text('Phone').evaluate().isNotEmpty,
        );
        await tester.ensureVisible(find.text('Revoke'));
        await tester.runAsync(() => tester.tap(find.text('Revoke')));
        await settleUntil(tester, () => revoked);
        await settleUntil(
          tester,
          () =>
              find.textContaining('could not be revoked').evaluate().isNotEmpty,
        );
        await tester.ensureVisible(find.text('Stop backend'));
        await tester.runAsync(() => tester.tap(find.text('Stop backend')));
        await settleUntil(tester, () => server?.status == 'stopped');
        expect(find.byType(Image), findsNothing);
        expect(find.text('Phone'), findsNothing);
        final pairing = tester.widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'New QR invitation'),
        );
        expect(pairing.onPressed, isNull);
        expect(server!.lastExitCode, 0);
        expect(server!.restarts, 0);
        expect(requests, contains('/admin/mobile/devices'));
        // Native quit is handled through the registered platform channel.
        final message = const StandardMethodCodec().encodeMethodCall(
          const MethodCall('requestQuit'),
        );
        await tester.runAsync(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .handlePlatformMessage(bridge.name, message, (_) {}),
        );
        await settleUntil(tester, () => terminated);
      } finally {
        await tester.runAsync(() async {
          await server?.dispose();
        });
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() async {
          await http.close(force: true);
          await directory.delete(recursive: true);
        });
      }
    });
  }
}
