"""Broker ownership regressions use only disposable child processes."""

import os
import signal
import subprocess
import sys
import time
from pathlib import Path


def test_process_enumeration_failure_cannot_skip_owned_group_cleanup(tmp_path):
    marker = tmp_path / "child.pid"
    broker = Path(__file__).resolve().parents[1] / "mobile" / "owned_process.py"
    child = (
        "import os,signal,time;signal.signal(signal.SIGTERM,signal.SIG_IGN);"
        f"open({str(marker)!r},'w').write(str(os.getpid()));time.sleep(60)"
    )
    script = """
import runpy,subprocess,sys
original = subprocess.Popen
def spawn(args,*a,**kw):
    if args[0] == '/bin/ps': raise OSError('synthetic enumeration failure')
    return original(args,*a,**kw)
subprocess.Popen=spawn
sys.argv=[sys.argv[1],'-c',sys.argv[2]]
runpy.run_path(sys.argv[0],run_name='__main__')
"""
    process = subprocess.Popen(
        [sys.executable, "-c", script, str(broker), child],
        env=dict(os.environ, ENO_PROCESS_NONCE="test-only-nonce"),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    owned = None
    try:
        for _ in range(200):
            if marker.exists() and marker.read_text():
                owned = int(marker.read_text())
                break
            time.sleep(0.01)
        assert owned is not None
        process.terminate()
        output, error = process.communicate(timeout=8)
        assert process.returncode == -signal.SIGKILL
        assert b":forced" in output and b"Traceback" not in error
        result = subprocess.run(
            ["/bin/ps", "-p", str(owned), "-o", "stat="],
            capture_output=True,
            text=True,
            check=False,
        )
        assert not result.stdout.strip() or result.stdout.strip().startswith("Z")
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=8)
        if owned:
            try:
                os.kill(owned, signal.SIGKILL)
            except ProcessLookupError:
                pass


def test_app_pipe_eof_cleans_group_even_if_broker_is_frozen(tmp_path):
    marker = tmp_path / "child.pid"
    broker = Path(__file__).resolve().parents[1] / "mobile" / "owned_process.py"
    child = (
        "import os,signal,time;signal.signal(signal.SIGTERM,signal.SIG_IGN);"
        f"open({str(marker)!r},'w').write(str(os.getpid()));time.sleep(60)"
    )
    process = subprocess.Popen(
        [sys.executable, str(broker), "-c", child],
        env=dict(
            os.environ,
            ENO_PROCESS_NONCE="test-only-nonce",
            ENO_PROCESS_MONITOR_STDIN="1",
        ),
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    owned = None
    try:
        for _ in range(200):
            if marker.exists() and marker.read_text():
                owned = int(marker.read_text())
                break
            time.sleep(0.01)
        assert owned is not None
        process.send_signal(signal.SIGSTOP)
        assert process.stdin is not None
        process.stdin.close()  # App death closes its owned write end, without PID assumptions.
        process.wait(timeout=8)
        assert process.returncode == -signal.SIGKILL
        result = subprocess.run(
            ["/bin/ps", "-p", str(owned), "-o", "stat="],
            capture_output=True,
            text=True,
            check=False,
        )
        assert not result.stdout.strip() or result.stdout.strip().startswith("Z")
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=8)
        if owned:
            try:
                os.kill(owned, signal.SIGKILL)
            except ProcessLookupError:
                pass
