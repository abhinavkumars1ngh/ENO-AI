"""Pin-aware CLI/demo client; verifies leaf before sending any credentials."""
import argparse
import asyncio
import hashlib
import json
import ssl
import statistics
import time
from datetime import datetime, timezone

from cryptography import x509
import websockets.asyncio.client


def context():
    # Only a dedicated connection context; identity is checked against QR pin below.
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    return ctx


def verify_pin(der, expected):
    if len(expected) != 64 or not __import__('secrets').compare_digest(hashlib.sha256(der).hexdigest(), expected):
        raise ssl.SSLCertVerificationError("TLS certificate pin mismatch")
    cert = x509.load_der_x509_certificate(der)
    now = datetime.now(timezone.utc)
    if not cert.not_valid_before_utc <= now <= cert.not_valid_after_utc:
        raise ssl.SSLCertVerificationError("TLS certificate outside validity period")


async def pair(host, port, fingerprint, invitation, *, name="Echo test client", platform="ios"):
    reader, writer = await asyncio.open_connection(host, port, ssl=context())
    try:
        verify_pin(writer.get_extra_info("ssl_object").getpeercert(binary_form=True), fingerprint)
        body = json.dumps({"pairing_token": invitation, "device_name": name, "platform": platform, "protocol_version": 1}).encode()
        header = (f"POST /api/device/pair HTTP/1.1\r\nHost: eno\r\nContent-Type: application/json\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n").encode()
        writer.write(header + body)
        await writer.drain()
        status = await reader.readline()
        headers = {}
        while (line := await reader.readline()) != b"\r\n":
            if not line:
                raise ConnectionError("Incomplete response")
            k, v = line.decode().split(":", 1)
            headers[k.lower()] = v.strip()
        response = await reader.readexactly(int(headers.get("content-length", "0")))
        if not status.startswith(b"HTTP/1.1 200"):
            raise PermissionError("Pairing rejected")
        return json.loads(response)
    finally:
        writer.close()
        await writer.wait_closed()


async def connect(host, port, fingerprint, credential):
    uri_host = f"[{host}]" if ":" in host else host
    ws = await websockets.asyncio.client.connect(f"wss://{uri_host}:{port}/ws/device", ssl=context(), proxy=None, open_timeout=5)
    try:
        verify_pin(ws.transport.get_extra_info("ssl_object").getpeercert(binary_form=True), fingerprint)
        await ws.send(json.dumps({"v": 1, "type": "hello", "id": "hello", "payload": {"protocol_versions": [1], "platform": "ios", "capabilities": ["echo"]}}))
        await ws.recv()
        await ws.send(json.dumps({"v": 1, "type": "auth", "id": "auth", "payload": {"device_id": credential["device_id"], "access_token": credential["access_token"]}}))
        authenticated = json.loads(await ws.recv())
        await ws.recv()  # state
        return ws, authenticated["session_id"]
    except BaseException:
        await ws.close()
        raise


async def demo(path):
    # Private QR file is supplied by owner; credentials never printed/saved.
    from pathlib import Path
    qr = json.loads(Path(path).read_text())
    credential = await pair(qr["host"], qr["port"], qr["cert_sha256"], qr["token"])
    ws, session = await connect(qr["host"], qr["port"], qr["cert_sha256"], credential)
    try:
        await ws.send(json.dumps({"v": 1, "type": "ping", "id": "demo", "session_id": session, "payload": {"nonce": "echo-demo"}}))
        reply = json.loads(await ws.recv())
        if reply["type"] != "pong":
            raise RuntimeError("Echo failed")
        samples = []
        for index in range(20):
            start = time.perf_counter()
            await ws.send(json.dumps({"v": 1, "type": "ping", "id": f"measure-{index}", "session_id": session, "payload": {"nonce": f"n-{index}"}}))
            received = json.loads(await ws.recv())
            if received["payload"]["nonce"] != f"n-{index}":
                raise RuntimeError("Echo correlation failed")
            samples.append((time.perf_counter() - start) * 1000)
        print("Pinned pairing and authenticated echo: PASS")
        print(f"20 warm echo RTTs (same Mac): median={statistics.median(samples):.2f} ms, p95={sorted(samples)[18]:.2f} ms")
    finally:
        await ws.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("qr_file", help="Private QR JSON file outside repository")
    asyncio.run(demo(parser.parse_args().qr_file))
