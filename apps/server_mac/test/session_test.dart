import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:eno_server/admin_session.dart';

void main() {
  test(
    'old device poll and invitation cannot repopulate a restarted session',
    () async {
      final poll = Completer<Map<String, dynamic>>();
      final invite = Completer<Map<String, dynamic>>();
      final session = AdminSession(renderQr: (_) async => Uint8List(1));
      addTearDown(session.dispose);
      session.activate(
        (path, {method = 'GET'}) =>
            path.endsWith('devices') ? poll.future : invite.future,
      );
      final p = session.refresh();
      final q = session.invite();
      session.clear();
      addTearDown(session.dispose);
      session.activate((_, {method = 'GET'}) async => {'devices': []});
      poll.complete({
        'devices': [
          {'name': 'old'},
        ],
      });
      invite.complete({
        'pairing_token': 'old',
        'expires_at': DateTime.now()
            .add(const Duration(minutes: 5))
            .toIso8601String(),
      });
      await Future.wait([p, q]);
      expect(session.devices, isEmpty);
      expect(session.invitation, isNull);
      expect(session.qr, isNull);
    },
  );
  test(
    'QR render completion is rejected after stop; invitations serialize',
    () async {
      final render = Completer<Uint8List?>();
      var calls = 0;
      final session = AdminSession(renderQr: (_) => render.future);
      addTearDown(session.dispose);
      session.activate((_, {method = 'GET'}) async {
        calls++;
        return {
          'pairing_token': 'old',
          'expires_at': DateTime.now()
              .add(const Duration(minutes: 5))
              .toIso8601String(),
        };
      });
      final first = session.invite();
      await Future<void>.delayed(Duration.zero);
      await session.invite();
      expect(calls, 1);
      session.clear();
      render.complete(Uint8List(1));
      await first;
      expect(session.qr, isNull);
      expect(session.invitation, isNull);
    },
  );
  test('revoke failure is handled and detached callbacks are silent', () async {
    var changes = 0;
    final session = AdminSession(
      renderQr: (_) async => Uint8List(1),
      onChanged: () => changes++,
    );
    session.activate((_, {method = 'GET'}) async => throw StateError('secret'));
    await session.revoke('device');
    expect(session.notice, contains('could not'));
    expect(session.notice, isNot(contains('secret')));
    session.dispose();
    final before = changes;
    await session.refresh();
    expect(changes, before);
  });

  test(
    'successful invitation, refresh and revoke update only current data',
    () async {
      final paths = <String>[];
      final image = Uint8List.fromList([1, 2]);
      final session = AdminSession(renderQr: (_) async => image);
      addTearDown(session.dispose);
      session.activate((path, {method = 'GET'}) async {
        paths.add('$method $path');
        return path.endsWith('invitation')
            ? {
                'token': 'test-token',
                'expires_at': DateTime.now()
                    .add(const Duration(minutes: 5))
                    .toIso8601String(),
              }
            : {
                'devices': [
                  {'name': 'phone'},
                ],
              };
      });
      await session.refresh();
      expect(session.devices.single['name'], 'phone');
      await session.invite();
      expect(session.invitation!['token'], 'test-token');
      expect(session.qr, image);
      expect(session.inviting, isFalse);
      await session.revoke('phone / id');
      expect(paths, contains('DELETE /admin/mobile/devices/phone%20%2F%20id'));
      session.clear();
      expect(session.devices, isEmpty);
      expect(session.notice, isNull);
      await session.invite();
      await session.revoke('phone');
      expect(paths.length, 5);
    },
  );
  test('transport and QR errors clear invitations with safe notices', () async {
    final session = AdminSession(renderQr: (_) async => null);
    session.activate(
      (_, {method = 'GET'}) async => {
        'token': 'test-token',
        'expires_at': DateTime.now()
            .add(const Duration(minutes: 5))
            .toIso8601String(),
      },
    );
    await session.invite();
    expect(session.invitation, isNull);
    expect(session.notice, contains('could not'));
    expect(session.inviting, isFalse);
    session.clear();
    session.activate((_, {method = 'GET'}) async => throw StateError('secret'));
    await session.invite();
    await session.refresh();
    expect(session.notice, 'Devices could not be refreshed.');
    expect(session.inviting, isFalse);
  });
}
