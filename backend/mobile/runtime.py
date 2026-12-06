"""One owned Python process, two listeners, no inference warmup in Phase 1."""
from contextlib import contextmanager
from collections.abc import Iterator

import argparse
import asyncio
import logging
import os
from pathlib import Path
import signal
import socket
import ssl
import sys

import uvicorn

from backend.core.database import init_db
from .apps import create_apps
from .tailscale import inspect_tailscale
from .tls import ensure_identity


class EventOnly(logging.Handler):
    def emit(self, record):
        # Never serialize untrusted request paths, bodies, exceptions or credentials.
        if record.levelno >= logging.ERROR:
            print("backend_event: request_or_runtime_error", flush=True)


def listener(host, port):
    family = socket.AF_INET6 if ":" in host else socket.AF_INET
    sock = socket.socket(family, socket.SOCK_STREAM)
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind((host, port))
        sock.listen(128)
        sock.setblocking(False)
        return sock
    except BaseException:
        sock.close()
        raise


class OwnedServer(uvicorn.Server):
    # Runtime owns signals for the pair rather than two competing server handlers.
    @contextmanager
    def capture_signals(self) -> Iterator[None]:
        yield


async def run(args):
    key = os.environ.pop("ENO_ADMIN_TOKEN", "")
    if len(key) < 32:
        raise RuntimeError("Missing secure admin credential")
    init_db()
    ts_info = inspect_tailscale(device_port=args.device_port) if os.getenv("ENO_TESTING") != "1" else {"tailscale_ips": [], "magic_dns_name": None}
    extra_sans = list(ts_info.get("tailscale_ips") or [])
    if ts_info.get("magic_dns_name"):
        extra_sans.append(str(ts_info["magic_dns_name"]))
    cert, private, fingerprint = ensure_identity(args.state_dir, args.advertise_host, extra_hosts=extra_sans)
    device, admin, security = create_apps(
        key,
        args.advertise_host,
        args.device_port,
        fingerprint,
        admin_port=args.admin_port,
        state_dir=args.state_dir,
    )
    root = logging.getLogger()
    root.handlers = [EventOnly()]
    for name in ("uvicorn", "uvicorn.error", "uvicorn.access"):
        logger = logging.getLogger(name)
        logger.handlers = []
        logger.propagate = True
    # Bind both before serving either: port collision cannot create a half server.
    sockets = []
    servers = []
    tasks = []
    discovery = None
    try:
        sockets.append(listener("127.0.0.1", args.admin_port))
        sockets.append(listener(args.bind, args.device_port))
        servers = [OwnedServer(uvicorn.Config(admin, host="127.0.0.1", port=args.admin_port, log_config=None, access_log=False, log_level="warning", ws_max_size=65536, ws_max_queue=8, timeout_graceful_shutdown=2, server_header=False, proxy_headers=False)),
                   OwnedServer(uvicorn.Config(device, host=args.bind, port=args.device_port,
                       ssl_certfile=str(cert), ssl_keyfile=str(private), ssl_version=ssl.PROTOCOL_TLS_SERVER, log_config=None, access_log=False, log_level="warning", ws_max_size=2_200_000, ws_max_queue=16, timeout_graceful_shutdown=2, server_header=False, proxy_headers=False))]
        # TLS's OpenSSL context enforces TLS1.2+ via Uvicorn/OpenSSL defaults.
        loop = asyncio.get_running_loop()
        def stop():
            for server in servers:
                server.should_exit = True
        for sig in (signal.SIGINT, signal.SIGTERM):
            loop.add_signal_handler(sig, stop)
        tasks = [asyncio.create_task(server.serve(sockets=[sock])) for server, sock in zip(servers, sockets)]
        if sys.platform == "darwin" and not args.no_discovery:
            discovery = await asyncio.create_subprocess_exec(
                "/usr/bin/dns-sd", "-R", "Eno", "_eno._tcp", "local", str(args.device_port),
                "v=1", "tls=1", f"server_id={fingerprint[:32]}",
                stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.DEVNULL)
        async def parent_watchdog():
            while True:
                await asyncio.sleep(0.5)
                if args.parent_pid and os.getppid() != args.parent_pid:
                    stop()
                    return
        watchdog = asyncio.create_task(parent_watchdog())
        print("backend_event: listeners_starting", flush=True)
        done, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        stop()
        watchdog.cancel()
        await asyncio.gather(watchdog, return_exceptions=True)
        await asyncio.gather(*tasks)
    finally:
        if discovery and discovery.returncode is None:
            discovery.terminate()
            try:
                await asyncio.wait_for(discovery.wait(), 2)
            except asyncio.TimeoutError:
                discovery.kill()
                await discovery.wait()
        for socket_ in list(security.sockets.values()):
            try:
                await socket_.close(code=1001)
            except RuntimeError:
                pass
        for server in servers:
            server.should_exit = True
        for task in tasks:
            if not task.done():
                task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        for sock in sockets:
            sock.close()
        print("backend_event: stopped", flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--state-dir", type=Path, required=True)
    parser.add_argument("--admin-port", type=int, default=8765)
    parser.add_argument("--device-port", type=int, default=8443)
    parser.add_argument("--bind", default="0.0.0.0")
    parser.add_argument("--advertise-host", default=socket.gethostname())
    parser.add_argument("--no-discovery", action="store_true")
    parser.add_argument("--parent-pid", type=int)
    args = parser.parse_args()
    if args.admin_port == args.device_port or not all(1 <= p <= 65535 for p in (args.admin_port, args.device_port)):
        parser.error("Use two different valid ports")
    try:
        asyncio.run(run(args))
    except Exception:
        # No exception repr: env values, URLs and token-bearing objects stay private.
        print("backend_event: startup_failed_check_ports_paths_and_identity", file=sys.stderr, flush=True)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
