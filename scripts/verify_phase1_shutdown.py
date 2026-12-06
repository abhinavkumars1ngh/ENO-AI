"""Opt-in production backend/broker SIGTERM probes, with optional cached MLX TTS.

No pytest import guard, no models downloaded, no real user storage or credentials.
Run from repo root using the existing MLX venv; --tts loads cached Kokoro only.
"""
import argparse
import json
import os
from pathlib import Path
import secrets
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request


def free_port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--tts', action='store_true')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='eno-real-shutdown-') as directory:
        key, nonce = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
        ap, dp = free_port(), free_port()
        while ap == dp:
            dp = free_port()
        env = dict(os.environ, ENO_TESTING='0', STORAGE_DIR=directory,
                   DATABASE_URL=f'sqlite:///{directory}/eno.db', ENO_ADMIN_TOKEN=key,
                   ENO_PROCESS_NONCE=nonce, ENO_LIFE_ENGINE='0',
                   HF_HUB_OFFLINE='1', TRANSFORMERS_OFFLINE='1', HF_HUB_DISABLE_XET='1',
                   PYTHONDONTWRITEBYTECODE='1')
        log = Path(directory) / 'runtime.log'
        with log.open('w+') as output:
            started = time.monotonic()
            process = subprocess.Popen([sys.executable, 'backend/mobile/owned_process.py',
                '-m', 'backend.mobile.runtime', '--state-dir', directory, '--admin-port', str(ap),
                '--device-port', str(dp), '--bind', '127.0.0.1', '--advertise-host', 'localhost', '--no-discovery'],
                env=env, stdout=output, stderr=subprocess.STDOUT)
            def request(path, body=None):
                req = urllib.request.Request(f'http://127.0.0.1:{ap}{path}',
                    headers={'X-Eno-Admin': key, 'Content-Type': 'application/json'},
                    data=json.dumps(body).encode() if body is not None else None)
                with urllib.request.urlopen(req, timeout=120) as response:
                    return response.read()
            try:
                for _ in range(300):
                    if process.poll() is not None:
                        raise RuntimeError('Runtime failed before readiness')
                    try:
                        health = json.loads(request('/admin/mobile/health'))
                        break
                    except OSError:
                        time.sleep(.05)
                else:
                    raise RuntimeError('Readiness timeout')
                ready_ms = round((time.monotonic() - started) * 1000)
                wav_bytes = 0
                if args.tts:
                    wav = request('/api/tts', {'text': 'Hello from Eno.', 'play': False})
                    assert wav[:4] == b'RIFF'
                    wav_bytes = len(wav)
                # Refresh RSS after optional model inference.
                health = json.loads(request('/admin/mobile/health'))
                process.send_signal(signal.SIGTERM)
                code = process.wait(timeout=10)
                output.seek(0)
                logs = output.read()
                assert key not in logs
                assert (Path(directory) / "server-key.pem").read_text() not in logs
                assert "BEGIN PRIVATE KEY" not in logs
                assert f'eno_owned:{nonce}:exit:0' in logs
                assert f'eno_owned:{nonce}:forced' not in logs
                assert code == 0
                print(json.dumps({'tts': args.tts, 'ready_ms': ready_ms, 'wav_bytes': wav_bytes,
                    'peak_rss_bytes': health['peak_rss_bytes'], 'backend_exit': 0, 'broker_exit': code,
                    'forced': False, 'credential_in_logs': False}))
            finally:
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=10)


if __name__ == '__main__':
    main()
