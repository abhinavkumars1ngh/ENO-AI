"""Owned POSIX group with an in-group watchdog for broker/app failure.

Only a process still inside the owned group may signal that group. The Dart app
never sends signals to a numeric process-group ID after its anchor disappears.
"""

from __future__ import annotations

import os
import select
import signal
import subprocess
import sys
import time

GRACE_SECONDS = 5.0


def event(nonce: str, value: str) -> None:
    try:
        os.write(sys.stdout.fileno(), f"\neno_owned:{nonce}:{value}\n".encode())
    except OSError:
        pass  # Reader loss cannot interrupt cleanup; never log exception contents.


def members(excluded: set[int]) -> list[int]:
    """Enumerate our own current group; never select processes by name."""
    probe = subprocess.Popen(
        ["/bin/ps", "-axo", "pid=,pgid=,stat="], stdout=subprocess.PIPE, text=True
    )
    try:
        output, _ = probe.communicate(timeout=1)
        if probe.returncode != 0:
            raise RuntimeError("Owned membership unavailable")
    finally:
        if probe.poll() is None:
            probe.kill()
            probe.wait()
    group = os.getpgrp()
    return [
        int(parts[0])
        for line in output.splitlines()
        if len(parts := line.split()) == 3
        and int(parts[1]) == group
        and int(parts[0]) not in excluded | {probe.pid}
        and not parts[2].startswith("Z")
    ]


def force(nonce: str) -> None:
    event(nonce, "forced")
    # os.getpgrp(), not a remembered/reusable PID. Caller is a live group member.
    os.killpg(os.getpgrp(), signal.SIGKILL)


def watchdog(parent: int, ready_fd: int, nonce: str, monitor_stdin: bool) -> None:
    """Retain ownership after a broker SIGKILL, without external group-PID kills."""
    if os.getpgrp() != parent:
        raise SystemExit(1)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGUSR1, lambda *_: sys.exit(0))
    os.write(ready_fd, b"1")
    os.close(ready_fd)
    while os.getppid() == parent:
        if monitor_stdin:
            try:
                # The Dart app owns the only write end. EOF proves parent loss
                # even if the broker is stopped; no reusable PID is trusted.
                readable, _, _ = select.select([sys.stdin.fileno()], [], [], 0.02)
                if readable and not os.read(sys.stdin.fileno(), 1):
                    break
            except OSError:
                force(nonce)
        else:
            time.sleep(0.02)
    os.killpg(os.getpgrp(), signal.SIGTERM)
    deadline = time.monotonic() + GRACE_SECONDS
    while True:
        try:
            if not members({os.getpid()}):
                return
        except Exception:  # noqa: BLE001 - fail closed while still owning this process group.
            force(nonce)
        if time.monotonic() >= deadline:
            force(nonce)
        time.sleep(0.02)


def main() -> None:
    nonce = os.environ.pop("ENO_PROCESS_NONCE")
    monitor_stdin = os.environ.pop("ENO_PROCESS_MONITOR_STDIN", "") == "1"
    if len(sys.argv) == 4 and sys.argv[1] == "--watchdog":
        watchdog(int(sys.argv[2]), int(sys.argv[3]), nonce, monitor_stdin)
        return
    os.setsid()
    group, parent = os.getpid(), os.getppid()
    stopping = False

    def stop(*_: object) -> None:
        nonlocal stopping
        stopping = True

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    try:
        read_fd, write_fd = os.pipe()
        try:
            environment = {
                k: v
                for k, v in os.environ.items()
                if k not in {"ENO_ADMIN_TOKEN", "JWT_SECRET"}
            }
            environment["ENO_PROCESS_NONCE"] = nonce
            if monitor_stdin:
                environment["ENO_PROCESS_MONITOR_STDIN"] = "1"
            guard = subprocess.Popen(
                [sys.executable, __file__, "--watchdog", str(group), str(write_fd)],
                pass_fds=(write_fd,),
                env=environment,
            )
            os.close(write_fd)
            write_fd = -1
            if (
                not select.select([read_fd], [], [], 2)[0]
                or os.read(read_fd, 1) != b"1"
            ):
                raise RuntimeError("Owned watchdog unavailable")
        finally:
            os.close(read_fd)
            if write_fd != -1:
                os.close(write_fd)
        args = sys.argv[1:]
        if "--parent-pid" in args:
            args[args.index("--parent-pid") + 1] = str(group)
        event(nonce, "ready")
        child = subprocess.Popen([sys.executable, *args])
        deadline = None
        reported = False
        while True:
            code = child.poll()
            if code is not None and not reported:
                event(nonce, f"exit:{code}")
                reported = True
            if (
                code is not None
                or stopping
                or os.getppid() != parent
                or guard.poll() is not None
            ):
                if deadline is None:
                    os.killpg(group, signal.SIGTERM)
                    deadline = time.monotonic() + GRACE_SECONDS
                if not members({group, guard.pid}) and code is not None:
                    if guard.poll() is None:
                        guard.send_signal(signal.SIGUSR1)
                        guard.wait(timeout=1)
                    raise SystemExit(code if code >= 0 else 128 - code)
                if time.monotonic() >= deadline:
                    force(nonce)
            time.sleep(0.02)
    except Exception:  # noqa: BLE001 - all cleanup failures must terminate the owned group.
        event(nonce, "cleanup_or_spawn_failed")
        force(nonce)  # Cleanup errors must not strand owned descendants.


if __name__ == "__main__":
    main()
