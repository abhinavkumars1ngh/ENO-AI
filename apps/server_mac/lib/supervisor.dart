import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// Owns a POSIX lifecycle broker; descendants inherit its private process group.
final class BackendSupervisor {
  BackendSupervisor({
    required this.repository,
    required this.python,
    required this.stateDirectory,
    required this.host,
    this.adminPort = 8765,
    this.devicePort = 8443,
    this.onChanged,
    this.commandOverride,
    this.environmentOverride = const {},
    this.pollInterval = const Duration(seconds: 1),
    this.maxRestarts = 3,
  });
  final String repository, python, stateDirectory, host;
  final int adminPort, devicePort, maxRestarts;
  final Duration pollInterval;
  final void Function()? onChanged;
  final List<String>? commandOverride;
  final Map<String, String> environmentOverride;
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 2);
  final events = <String>[];
  Map<String, dynamic>? health;
  String status = 'stopped';
  Process? _child, _awake;
  Future<int>? _exit;
  Timer? _poll, _retry;
  bool _wanted = false, _polling = false;
  int _generation = 0, restarts = 0;
  int? lastExitCode, lastBrokerExitCode;
  bool lastShutdownForced = false;
  Future<void>? _stopping;
  Future<void>? _launching;
  late String _adminKey;
  int? get childPid => _child?.pid;
  bool get running => _wanted;

  void _event(String event) {
    events.add('${DateTime.now().toIso8601String()} $event');
    if (events.length > 200) events.removeAt(0);
    onChanged?.call();
  }

  Future<void> start() async {
    if (_stopping != null) await _stopping;
    if (_wanted) return;
    _wanted = true;
    restarts = 0;
    await (_launching = _launch());
  }

  Future<void> _launch() async {
    final generation = ++_generation;
    status = 'starting';
    health = null;
    _event('Starting owned backend');
    _adminKey = base64UrlEncode(
      List.generate(32, (_) => Random.secure().nextInt(256)),
    );
    lastExitCode = null;
    lastBrokerExitCode = null;
    lastShutdownForced = false;
    final nonce = base64UrlEncode(
      List.generate(32, (_) => Random.secure().nextInt(256)),
    );
    try {
      final args =
          commandOverride ??
          [
            '-m',
            'backend.mobile.runtime',
            '--state-dir',
            stateDirectory,
            '--admin-port',
            '$adminPort',
            '--device-port',
            '$devicePort',
            '--advertise-host',
            host,
            '--parent-pid',
            '$pid',
          ];
      final child = await Process.start(
        python,
        ['$repository/backend/mobile/owned_process.py', ...args],
        workingDirectory: repository,
        environment: {
          ...environmentOverride,
          'ENO_ADMIN_TOKEN': _adminKey,
          'ENO_PROCESS_NONCE': nonce,
          'ENO_PROCESS_MONITOR_STDIN': '1',
          'HF_HUB_OFFLINE': '1',
          'TRANSFORMERS_OFFLINE': '1',
          'HF_HUB_DISABLE_XET': '1',
          'TERM': Platform.environment['TERM'] ?? 'dumb',
          'SHLVL': Platform.environment['SHLVL'] ?? '1',
          'PATH':
              '/opt/homebrew/bin:/usr/local/bin:${Platform.environment['PATH'] ?? '/usr/bin:/bin:/usr/sbin:/sbin'}',
        },
        mode: ProcessStartMode.normal,
      );
      _child = child;
      final streamsDone = <Future<void>>[];
      final subscriptions = <StreamSubscription<List<int>>>[];
      for (final stream in [child.stdout, child.stderr]) {
        final done = Completer<void>();
        streamsDone.add(done.future);
        final bytes = <int>[];
        var discarding = false;
        void finish() {
          if (!done.isCompleted) done.complete();
        }

        void line(String line) {
          if (line == 'eno_owned:$nonce:forced') {
            lastShutdownForced = true;
          } else if (line.startsWith('eno_owned:$nonce:exit:')) {
            lastExitCode = int.tryParse(
              line.substring('eno_owned:$nonce:exit:'.length),
            );
          } else {
            const allowed = {
              'backend_event: listeners_starting',
              'backend_event: stopped',
              'backend_event: startup_failed_check_ports_paths_and_identity',
              'backend_event: request_or_runtime_error',
            };
            if (allowed.contains(line)) _event(line);
          }
        }

        subscriptions.add(
          stream.listen(
            (chunk) {
              // Bounded framing before decoding: LineSplitter buffers without limit
              // when an inference library emits a long/non-UTF8 line.
              for (final byte in chunk) {
                if (byte == 10) {
                  if (!discarding) {
                    line(utf8.decode(bytes, allowMalformed: true));
                  }
                  bytes.clear();
                  discarding = false;
                } else if (!discarding) {
                  if (bytes.length == 1024) {
                    bytes.clear();
                    discarding = true;
                  } else {
                    bytes.add(byte);
                  }
                }
              }
            },
            onError: (_) {
              _event('Backend output stream closed');
              finish();
            },
            onDone: finish,
            cancelOnError: true,
          ),
        );
      }
      Future<int> recordedExit() async {
        final code = await child.exitCode;
        lastBrokerExitCode = code;
        try {
          // The same-group watchdog needs its five-second graceful window after
          // an unexpected broker loss. Deliberately detached writers are bounded.
          await Future.wait(streamsDone).timeout(const Duration(seconds: 7));
        } on TimeoutException {
          _event('Backend output drain timed out');
          for (final subscription in subscriptions) {
            unawaited(subscription.cancel());
          }
        }
        return code;
      }

      final recorded = recordedExit();
      _exit = recorded;
      if (!_wanted || generation != _generation) {
        await _terminateOwned(child, recorded);
        if (identical(_child, child)) _child = null;
        return;
      }
      final began = DateTime.now();
      _poll?.cancel();
      _poll = Timer.periodic(pollInterval, (_) async {
        if (_polling || generation != _generation) return;
        _polling = true;
        try {
          final response = await admin('/admin/mobile/health');
          if (generation != _generation) return;
          health = response;
          if (status != 'ready') {
            status = 'ready';
            _event('Both listeners ready');
          }
          await _setAwake((response['connected_devices'] as int? ?? 0) > 0);
          onChanged?.call();
        } catch (_) {
          if (generation != _generation) return;
          if (status == 'ready') {
            status = 'unreachable';
            health = null;
            _event('Backend health check failed');
          }
          if (DateTime.now().difference(began) > const Duration(seconds: 15) &&
              status == 'starting') {
            status = 'failed';
            _event('Readiness timed out; stopping owned child');
            unawaited(_terminateOwned(child, recorded));
          }
        } finally {
          _polling = false;
        }
      });
      unawaited(
        _exit!.then((code) async {
          if (generation != _generation) return;
          _child = null;
          _poll?.cancel();
          health = null;
          await _setAwake(false);
          _event(
            'Owned backend exited (${lastExitCode ?? 'unknown'}; broker $code)',
          );
          if (_wanted && restarts < maxRestarts) {
            final delay = Duration(seconds: 1 << restarts++);
            status = 'restarting';
            _retry = Timer(delay, () {
              if (_wanted) unawaited(_launching = _launch());
            });
          } else {
            status = _wanted ? 'crash-loop stopped' : 'stopped';
            _wanted = false;
          }
          onChanged?.call();
        }),
      );
    } catch (_) {
      status = 'failed';
      _wanted = false;
      _event('Could not launch backend; check Python and repository paths');
    }
  }

  Future<Map<String, dynamic>> admin(
    String path, {
    String method = 'GET',
  }) => adminJson(path, method: method, timeout: const Duration(seconds: 3));

  Future<Map<String, dynamic>> adminJson(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final request = await _http.openUrl(
      method,
      Uri(scheme: 'http', host: '127.0.0.1', port: adminPort, path: path),
    );
    request.followRedirects = false;
    request.headers.set('X-Eno-Admin', _adminKey);
    if (body != null) {
      final encoded = utf8.encode(jsonEncode(body));
      request.headers.set('Content-Type', 'application/json');
      request.contentLength = encoded.length;
      request.add(encoded);
    }
    final response = await request.close().timeout(timeout);
    final text = await response
        .transform(utf8.decoder)
        .join()
        .timeout(timeout);
    if (response.statusCode != 200) {
      throw const HttpException('Admin request failed');
    }
    return jsonDecode(text) as Map<String, dynamic>;
  }

  Future<void> restart() async {
    await stop();
    await start();
  }

  Future<void> _setAwake(bool value) async {
    if (!Platform.isMacOS) return;
    if (value && _awake == null && _child != null) {
      final process = await Process.start('/usr/bin/caffeinate', [
        '-dimsu',
        '-w',
        '${_child!.pid}',
      ]);
      if (!_wanted || _child == null) {
        process.kill();
        await process.exitCode;
        return;
      }
      _awake = process;
      unawaited(
        process.exitCode.then((_) {
          if (identical(_awake, process)) _awake = null;
        }),
      );
    } else if (!value && _awake != null) {
      final awake = _awake!;
      _awake = null;
      awake.kill();
      await awake.exitCode;
    }
  }

  Future<void> _terminateOwned(Process child, Future<int> recorded) async {
    child.kill(ProcessSignal.sigterm);
    // The broker gives its owned group five seconds. If the broker itself is
    // frozen, killing only its live Process lets the in-group guard clean up.
    try {
      await recorded.timeout(const Duration(seconds: 8));
    } on TimeoutException {
      lastShutdownForced = true;
      _event('Owned broker did not stop; forcing its watchdog cleanup');
      child.kill(ProcessSignal.sigkill);
      await recorded;
    }
  }

  Future<void> stop() =>
      _stopping ??= _stop().whenComplete(() => _stopping = null);

  Future<void> _stop() async {
    _wanted = false;
    _generation++;
    _retry?.cancel();
    _poll?.cancel();
    await _launching;
    final child = _child;
    if (child != null) {
      await _terminateOwned(child, _exit!);
      _child = null;
    }
    await _setAwake(false);
    health = null;
    status = lastShutdownForced
        ? 'stopped-forced'
        : ((lastExitCode == 0 && lastBrokerExitCode == 0) ||
              (lastExitCode == null && lastBrokerExitCode == null))
        ? 'stopped'
        : 'stopped-abnormal';
    _event(
      'Backend $status (exit ${lastExitCode ?? 'unknown'}; broker ${lastBrokerExitCode ?? 'not started'})',
    );
  }

  Future<void> dispose() async {
    await stop();
    _http.close(force: true);
  }
}
