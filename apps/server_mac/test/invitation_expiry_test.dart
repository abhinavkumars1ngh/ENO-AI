import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:eno_server/admin_session.dart';

void main() {
  test(
    'expired invitation clears QR and cannot reappear after slow rendering',
    () async {
      var now = DateTime.utc(2026, 1, 1);
      final render = Completer<Uint8List?>();
      final session = AdminSession(
        renderQr: (_) => render.future,
        clock: () => now,
      );
      session.activate(
        (_, {method = 'GET'}) async => {
          'token': 'fixture',
          'expires_at': now.add(const Duration(seconds: 1)).toIso8601String(),
        },
      );
      final pending = session.invite();
      await Future<void>.delayed(Duration.zero);
      now = now.add(const Duration(seconds: 2));
      render.complete(Uint8List(1));
      await pending;
      expect(session.qr, isNull);
      expect(session.invitation, isNull);
      expect(session.notice, contains('expired'));
      session.dispose();
    },
  );
  test(
    'displayed invitation expires on timer and clear invalidates pending QR',
    () async {
      final session = AdminSession(
        renderQr: (_) async => Uint8List(1),
        clock: () => DateTime.utc(2026),
        scheduleExpiry: (delay, expire) {
          expire();
          return Timer(Duration.zero, () {});
        },
      );
      session.activate(
        (_, {method = 'GET'}) async => {
          'token': 'fixture',
          'expires_at': '2026-01-01T00:01:00Z',
        },
      );
      await session.invite();
      expect(session.qr, isNull);
      expect(session.invitation, isNull);
      session.dispose();
    },
  );

  test(
    'consumed or superseded invitation is removed on authenticated refresh',
    () async {
      final session = AdminSession(renderQr: (_) async => Uint8List(1));
      session.activate(
        (path, {method = 'GET'}) async => path.endsWith('invitation')
            ? {
                'token': 'fixture',
                'expires_at': DateTime.now()
                    .add(const Duration(minutes: 5))
                    .toIso8601String(),
              }
            : path.endsWith('devices')
            ? {'devices': []}
            : {'invitation_hashes': []},
      );
      await session.invite();
      expect(session.qr, isNotNull);
      await session.refresh();
      expect(session.qr, isNull);
      expect(session.notice, contains('invalidated'));
      session.dispose();
    },
  );
}
