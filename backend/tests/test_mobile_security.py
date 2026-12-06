"""Phase 1 trust boundaries tested in-process and over actual TCP/TLS listeners."""
import asyncio
import hashlib
import json
import os
from pathlib import Path
import secrets
import socket
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone

import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient
from jose import jwt
from starlette.websockets import WebSocketDisconnect

from backend.core import config
from backend.core.auth import default_token_for, get_or_create_local_owner
from backend.core.database import SessionLocal, init_db
try:
    from backend.main import app as legacy
except ImportError:
    legacy = None
from backend.mobile.apps import create_apps
from backend.mobile.pinned_client import connect, pair as pinned_pair, context
from backend.mobile.security import DeviceSecurity, token_hash, validate_device
from backend.mobile.tls import ensure_identity
from backend.models.schema import PairedDevice

KEY = "test-admin-" + "a" * 48
SENSITIVE = [KEY, "SENSITIVE_SENTINEL"]


async def pair(*args, **kwargs):
    result = await pinned_pair(*args, **kwargs)
    SENSITIVE.append(result["access_token"])
    return result


def legacy_routes(routes=None, prefix=""):
    # FastAPI 0.13x preserves included routers instead of eagerly copying routes.
    for route in list(legacy.routes) if routes is None else routes:
        if hasattr(route, "original_router"):
            yield from legacy_routes(getattr(route, "original_router").routes, prefix + getattr(route, "include_context").prefix)
        else:
            yield prefix + getattr(route, "path"), getattr(route, "methods", None)



def request(base, path, method="GET", body=None, key=KEY, tls=None):
    headers = {"X-Eno-Admin": key, "Content-Type": "application/json"}
    req = urllib.request.Request(base + path, data=json.dumps(body).encode() if body is not None else None, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=3, context=tls) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read()


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


@pytest.fixture(scope="module")
def live(tmp_path_factory):
    init_db()
    directory = tmp_path_factory.mktemp("mobile-live")
    admin_port, device_port = free_port(), free_port()
    while admin_port == device_port:
        device_port = free_port()
    env = dict(os.environ, ENO_ADMIN_TOKEN=KEY, HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", DATABASE_URL=config.DATABASE_URL, STORAGE_DIR=str(config.STORAGE_DIR))
    process = subprocess.Popen([sys.executable, "-m", "backend.mobile.runtime", "--state-dir", str(directory),
        "--admin-port", str(admin_port), "--device-port", str(device_port), "--bind", "127.0.0.1",
        "--advertise-host", "127.0.0.1", "--no-discovery"], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    admin_url, device_url = f"http://127.0.0.1:{admin_port}", f"https://127.0.0.1:{device_port}"
    try:
        for _ in range(100):
            try:
                code, body = request(admin_url, "/admin/mobile/health")
                if code == 200:
                    break
            except OSError:
                pass
            if process.poll() is not None:
                assert process.stdout is not None
                pytest.fail("Runtime failed: " + process.stdout.read())
            time.sleep(0.03)
        else:
            pytest.fail("Runtime readiness timeout")
        health = json.loads(body)
        yield {"admin": admin_url, "device": device_url, "port": device_port, "pin": health["cert_sha256"], "process": process, "directory": directory}
    finally:
        process.terminate()
        output, _ = process.communicate(timeout=5)
        assert process.returncode == 0, output
        # Known test tokens/values must not appear even in failure paths.
        assert all(secret not in output for secret in SENSITIVE)


def invite(live):
    code, body = request(live["admin"], "/admin/mobile/invitation", method="POST")
    assert code == 200
    qr = json.loads(body)
    SENSITIVE.append(qr["token"])
    return qr


def test_strict_device_validator_never_resolves_local_owner():
    init_db()
    with SessionLocal() as db:
        owner = get_or_create_local_owner(db)
        ordinary = default_token_for(owner)
        dev = PairedDevice(user_id=owner.id, name="strict", platform="ios", token_hash="pending")
        db.add(dev); db.flush()
        valid = default_token_for(owner, dev.device_id)
        dev.token_hash = token_hash(valid)
        db.commit()
        device_id = dev.device_id
        owner_id = owner.id
    assert device_id is not None
    assert validate_device(valid, device_id) == device_id
    expired = jwt.encode({"sub": str(owner_id), "device_id": device_id, "exp": datetime.now(timezone.utc) - timedelta(seconds=1)}, config.JWT_SECRET, algorithm=config.JWT_ALGORITHM)
    wrong_owner = jwt.encode({"sub": str(owner_id + 100), "device_id": device_id, "exp": datetime.now(timezone.utc) + timedelta(hours=1)}, config.JWT_SECRET, algorithm=config.JWT_ALGORITHM)
    rotated = jwt.encode({"sub": str(owner_id), "device_id": device_id, "jti": "different", "exp": datetime.now(timezone.utc) + timedelta(hours=1)}, config.JWT_SECRET, algorithm=config.JWT_ALGORITHM)
    for token, ident in [(None, device_id), ("", device_id), ("local", device_id), (ordinary, device_id),
                          (expired, device_id), (wrong_owner, device_id), (rotated, device_id), (valid, "missing"), ("garbage", device_id)]:
        with pytest.raises(HTTPException) as error:
            validate_device(token, ident)
        assert error.value.status_code == 401


def test_invitation_single_use_expiry_and_concurrent_redemption():
    init_db()
    now = [100.0]
    security = DeviceSecurity(clock=lambda: now[0])
    async def exercise():
        invitation = security.invitation("localhost", 8443, "a" * 64)
        results = await asyncio.gather(*(security.pair(invitation["token"], "race", "ios") for _ in range(2)), return_exceptions=True)
        assert sum(isinstance(result, dict) for result in results) == 1
        assert sum(isinstance(result, HTTPException) for result in results) == 1
        invitation = security.invitation("localhost", 8443, "a" * 64)
        now[0] += 300
        with pytest.raises(HTTPException):
            await security.pair(invitation["token"], "expired", "ios")
    asyncio.run(exercise())


@pytest.mark.skipif(legacy is None, reason="Legacy web app is not mounted in standalone mobile gateway repo")
def test_listener_isolation_complete_legacy_route_table(live):
    """Every registered legacy HTTP method/path, both listeners, no allowlist guesses."""
    import re
    tls = context()  # No credentials sent to device; production pin client tested below.
    tested = set()
    for route_path, methods in legacy_routes():
        path = re.sub(r"\{[^}]+\}", "SENSITIVE_SENTINEL", route_path)
        if path == "/public":
            path += "/SENSITIVE_SENTINEL.jpg"
        if methods:
            for method in methods:
                if method in {"HEAD", "OPTIONS"}:
                    continue
                status, _ = request(live["device"], path, method, tls=tls)
                assert status in {403, 404}, (method, path, status)
                status, _ = request(live["admin"], path, method, key="wrong")
                assert status == 401, (method, path, status)
                tested.add((method, path))
    # Explicit coverage for mounts, docs aliases, and all common mutation methods.
    for path in ["/api/pair/start", "/api/pair/verify", "/api/devices", "/admin/mobile/invitation",
                 "/public/SENSITIVE_SENTINEL.jpg", "/docs", "/docs/oauth2-redirect", "/redoc", "/openapi.json"]:
        for method in ("GET", "POST", "DELETE", "PUT", "PATCH", "HEAD", "OPTIONS"):
            assert request(live["device"], path, method, tls=tls)[0] in {403, 404}
    assert tested == {(method, re.sub(r"\{[^}]+\}", "SENSITIVE_SENTINEL", path)) for path, methods in legacy_routes() if methods for method in methods if method not in {"HEAD", "OPTIONS"}}
    # Authorized loopback listener still serves legacy route set, device TLS does not.
    attachment = Path(config.STORAGE_DIR) / "public" / "SENSITIVE_SENTINEL.jpg"
    attachment.parent.mkdir(parents=True, exist_ok=True)
    attachment.write_bytes(b"LOCAL_ATTACHMENT_SENTINEL")
    assert request(live["admin"], "/public/SENSITIVE_SENTINEL.jpg") == (200, b"LOCAL_ATTACHMENT_SENTINEL")
    assert b"LOCAL_ATTACHMENT_SENTINEL" not in request(live["device"], "/public/SENSITIVE_SENTINEL.jpg", tls=tls)[1]
    assert request(live["admin"], "/health")[0] == 200
    assert request(live["admin"], "/openapi.json")[0] == 200
    assert request(live["admin"], "/api/pair/start", "POST")[0] == 200
    assert request(live["admin"], "/api/device/pair", "POST")[0] == 404
    assert request(live["device"], "/health", tls=tls)[0] == 404
    assert request(live["device"], "/api/device/pair", "POST", {"pairing_token": "SENSITIVE_SENTINEL"}, tls=tls)[0] == 422


def test_pinned_pair_echo_and_immediate_idle_revoke(live):
    async def exercise():
        qr = invite(live)
        credential = await pair("127.0.0.1", live["port"], live["pin"], qr["token"])
        with pytest.raises(PermissionError):
            await pair("127.0.0.1", live["port"], live["pin"], qr["token"])
        ws, session = await connect("127.0.0.1", live["port"], live["pin"], credential)
        await ws.send(json.dumps({"v": 1, "type": "ping", "id": "p1", "session_id": session, "payload": {"nonce": "probe"}}))
        assert json.loads(await ws.recv())["payload"]["nonce"] == "probe"
        from backend.mobile.protocol import HEADER
        binary = HEADER.pack(b"EN", 1, 1, 7, 0, 2) + b"\x00\x00"
        await ws.send(binary)
        assert await ws.recv() == binary
        start = time.monotonic()
        status, _ = await asyncio.to_thread(request, live["admin"], "/admin/mobile/devices/" + credential["device_id"], "DELETE")
        assert status == 200
        await asyncio.wait_for(ws.wait_closed(), 1)
        assert ws.close_code == 4003
        assert time.monotonic() - start < 1
        with pytest.raises(Exception):
            await connect("127.0.0.1", live["port"], live["pin"], credential)
    asyncio.run(exercise())


def test_wrong_certificate_never_consumes_invitation_or_authenticates(live):
    async def exercise():
        qr = invite(live)
        with pytest.raises(ssl.SSLCertVerificationError):
            await pair("127.0.0.1", live["port"], "0" * 64, qr["token"])
        credential = await pair("127.0.0.1", live["port"], live["pin"], qr["token"])
        with pytest.raises(ssl.SSLCertVerificationError):
            await connect("127.0.0.1", live["port"], "0" * 64, credential)
        assert json.loads(request(live["admin"], "/admin/mobile/health")[1])["connected_devices"] == 0
    asyncio.run(exercise())


@pytest.mark.skipif(legacy is None, reason="Legacy web app is not mounted in standalone mobile gateway repo")
def test_live_revoke_through_existing_legacy_api(live):
    async def exercise():
        qr = invite(live)
        credential = await pair("127.0.0.1", live["port"], live["pin"], qr["token"])
        ws, _ = await connect("127.0.0.1", live["port"], live["pin"], credential)
        status, _ = await asyncio.to_thread(request, live["admin"], "/api/devices/" + credential["device_id"], "DELETE")
        assert status == 200
        await asyncio.wait_for(ws.wait_closed(), 1)
        assert ws.close_code == 4003
    asyncio.run(exercise())


def test_unpaired_local_ws_and_legacy_ws_isolation(live):
    import websockets.asyncio.client
    from websockets.exceptions import InvalidStatus
    async def exercise():
        for path in ("/ws/chat/test?token=local", "/admin/ws", "/public/test"):
            with pytest.raises(InvalidStatus):
                await websockets.asyncio.client.connect(live["device"].replace("https", "wss") + path, ssl=context(), proxy=None)
        for value in ("local", "", "SENSITIVE_SENTINEL"):
            async with websockets.asyncio.client.connect(live["device"].replace("https", "wss") + "/ws/device", ssl=context(), proxy=None) as ws:
                await ws.send(json.dumps({"v": 1, "type": "hello", "id": "h", "payload": {"protocol_versions": [1], "platform": "ios", "capabilities": ["echo"]}}))
                await ws.recv()
                await ws.send(json.dumps({"v": 1, "type": "auth", "id": "a", "payload": {"device_id": "invalid", "access_token": value}}))
                await asyncio.wait_for(ws.wait_closed(), 1)
                assert ws.close_code in {1008, 4003}
    asyncio.run(exercise())


def test_admin_rejects_browser_origin_even_with_key():
    device, admin, _ = create_apps(KEY, "localhost", 8443, "a" * 64)
    with TestClient(admin, base_url="http://127.0.0.1:8765") as client:
        assert client.get("/health", headers={"x-eno-admin": KEY, "origin": "http://evil.invalid"}).status_code == 403


def test_tls_key_is_private_and_persistent(tmp_path):
    cert, key, pin = ensure_identity(tmp_path, "localhost")
    assert key.stat().st_mode & 0o777 == 0o600
    assert ensure_identity(tmp_path, "100.64.0.1")[2] == pin
    assert pin != "0" * 64


@pytest.mark.timeout(30)
def test_dart_pin_aware_client_against_real_tls(live):
    qr = invite(live)
    root = Path(__file__).resolve().parents[2]
    result = subprocess.run(['dart', 'run', 'test/pinned_probe.dart'], cwd=root / 'packages/eno_core',
                            input=json.dumps(qr), text=True, capture_output=True, timeout=20)
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == 'Dart pinned pair, wrong-cert rejection, authenticated echo: PASS'
    assert qr['token'] not in result.stdout + result.stderr


def test_impostor_certificate_receives_no_http_credentials(live, tmp_path):
    async def exercise():
        certificate, private, _ = ensure_identity(tmp_path, 'localhost')
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(certificate, private)
        received = bytearray()
        closed = asyncio.Event()
        async def impostor(reader, writer):
            try:
                received.extend(await reader.read(65536))
            finally:
                writer.close()
                await writer.wait_closed()
                closed.set()
        server = await asyncio.start_server(impostor, '127.0.0.1', 0, ssl=tls)
        try:
            port = server.sockets[0].getsockname()[1]
            qr = invite(live)
            with pytest.raises(ssl.SSLCertVerificationError):
                await pair('127.0.0.1', port, live['pin'], qr['token'])
            await asyncio.wait_for(closed.wait(), 1)
            assert received == b''  # Not even an HTTP request sent after bad TLS.
            credential = await pair('localhost', live['port'], live['pin'], qr['token'])
            ws, _ = await connect('localhost', live['port'], live['pin'], credential)
            await ws.close()
        finally:
            server.close()
            await server.wait_closed()
    asyncio.run(exercise())


def test_handshake_deadline_and_auth_order_fail_closed():
    device, _, _ = create_apps(KEY, 'localhost', 8443, 'a' * 64, handshake_timeout=0.02)
    with TestClient(device) as client:
        with client.websocket_connect('/ws/device') as ws:
            with pytest.raises(WebSocketDisconnect) as closed:
                ws.receive_json()
            assert closed.value.code == 1008
        with client.websocket_connect('/ws/device') as ws:
            ws.send_json({'v': 1, 'type': 'auth', 'id': 'early', 'payload': {'device_id': 'none', 'access_token': 'local'}})
            with pytest.raises(WebSocketDisconnect) as closed:
                ws.receive_json()
            assert closed.value.code == 1008


def test_second_device_socket_replaces_first_without_losing_registry(live):
    async def exercise():
        qr = invite(live)
        credential = await pair('127.0.0.1', live['port'], live['pin'], qr['token'])
        first, _ = await connect('127.0.0.1', live['port'], live['pin'], credential)
        second, _ = await connect('127.0.0.1', live['port'], live['pin'], credential)
        await asyncio.wait_for(first.wait_closed(), 1)
        assert first.close_code == 4009
        request(live['admin'], '/admin/mobile/devices/' + credential['device_id'], 'DELETE')
        await asyncio.wait_for(second.wait_closed(), 1)
        assert second.close_code == 4003
    asyncio.run(exercise())


def test_live_admin_host_origin_and_device_browser_origin_boundaries(live):
    for headers in ({'Host': 'attacker.invalid'}, {'Origin': 'null'}, {'Origin': 'http://attacker.invalid'}):
        req = urllib.request.Request(live['admin'] + '/admin/mobile/health', headers={'X-Eno-Admin': KEY, **headers})
        with pytest.raises(urllib.error.HTTPError) as error:
            urllib.request.urlopen(req, timeout=3)
        assert error.value.code == 403
    # Native absent-Origin authentication and revocation are exercised above.
    async def browser():
        from websockets.asyncio.client import connect as raw_connect
        from websockets.exceptions import InvalidStatus
        from websockets.typing import Origin
        for origin in ('null', 'http://attacker.invalid'):
            with pytest.raises(InvalidStatus) as error:
                async with raw_connect(live['device'].replace('https', 'wss') + '/ws/device',
                                       ssl=context(), origin=Origin(origin), proxy=None):
                    raise AssertionError('Browser WebSocket upgraded')
            assert error.value.response.status_code == 403
    asyncio.run(browser())


def test_live_pairing_size_and_attempt_probes(live):
    def raw(body):
        req = urllib.request.Request(live['device'] + '/api/device/pair', data=body,
                                     headers={'Content-Type': 'application/json'}, method='POST')
        try:
            with urllib.request.urlopen(req, context=context(), timeout=3) as response:
                return response.status, response.read()
        except urllib.error.HTTPError as error:
            return error.code, error.read()
    assert raw(b' ' * 16384 + b'{}')[0] == 413
    assert raw(b'{')[0] == 422
    statuses = [raw(json.dumps({'pairing_token': 'SENSITIVE_SENTINEL' * 3,
                 'device_name': 'probe', 'platform': 'ios', 'protocol_version': 1}).encode())[0]
                for _ in range(31)]
    assert 401 in statuses and statuses[-1] == 429
