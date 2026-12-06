"""Distinct ASGI route sets: device allowlist and authenticated loopback admin."""
from __future__ import annotations

import asyncio
import base64
import json
import os
from pathlib import Path
import re
import resource
import secrets
import time
import uuid

from fastapi import Body, FastAPI, HTTPException, Request, Response, WebSocket, WebSocketDisconnect
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from pydantic import Field, ValidationError

from backend.core import config
from backend.core.auth import get_or_create_local_owner
from backend.core.database import SessionLocal
from backend.models.schema import PairedDevice
from backend.services.llm_service import llm_service
from .boundary import PairingBoundary
from .diagnostics import DiagnosticLog
from .gateway import DeviceSession, LocalInferenceGateway
from .models_registry import CapabilityError, LocalModelRegistry
from .protocol import Strict, parse_audio, parse_control
from .security import DeviceSecurity, validate_device
from .tailscale import configure_tailscale_serve, inspect_tailscale

_MAX_ATTACHMENT_BYTES = 8 * 1024 * 1024
_ID_RE = re.compile(r"^[!-~]{1,128}$")


class PairBody(Strict):
    pairing_token: str = Field(min_length=32, max_length=128, repr=False)
    device_name: str = Field(min_length=1, max_length=80)
    platform: str = Field(pattern=r"^(ios|android|macos|web)$")
    protocol_version: int = Field(ge=1, le=1)


class WarmVisionBody(Strict):
    modality: str = Field(pattern="^vision$")
    model_id: str | None = Field(default=None, min_length=1, max_length=128)


class SelectModelBody(Strict):
    model_id: str = Field(min_length=1, max_length=128)
    warm: bool = False


class CreateConversationBody(Strict):
    conversation_id: str | None = Field(default=None, min_length=1, max_length=128)
    title: str | None = Field(default=None, max_length=120)


class InvitationBody(Strict):
    host_override: str | None = Field(default=None, min_length=1, max_length=255)


class TailscaleServeBody(Strict):
    https_port: int = Field(default=8443, ge=443, le=65535)
    mode: str = Field(default="tls_passthrough", pattern=r"^(tls_passthrough|https_proxy)$")


class AdminBoundary:
    """Raw ASGI boundary: no CORS/Origin trust and no unauthenticated legacy WS."""

    def __init__(self, app, key, security, port):
        self.app, self.key, self.security = app, key, security
        self.hosts = {f"127.0.0.1:{port}".encode(), f"localhost:{port}".encode()}

    async def __call__(self, scope, receive, send):
        if scope["type"] not in {"http", "websocket"}:
            return await self.app(scope, receive, send)
        headers = dict(scope["headers"])
        credential = headers.get(b"x-eno-admin", b"")
        hosts = [value for name, value in scope["headers"] if name == b"host"]
        if len(hosts) != 1 or hosts[0].lower() not in self.hosts or b"origin" in headers:
            if scope["type"] == "websocket":
                return await send({"type": "websocket.close", "code": 1008})
            return await JSONResponse({"detail": "Admin boundary rejected"}, 403)(scope, receive, send)
        # Filtering is additional to the random admin credential.
        if not secrets.compare_digest(credential, self.key.encode()):
            if scope["type"] == "websocket":
                return await send({"type": "websocket.close", "code": 1008})
            return await JSONResponse({"detail": "Admin authentication required"}, 401)(scope, receive, send)
        await self.app(scope, receive, send)
        # Preserve existing revoke APIs while making their live sockets close too.
        if scope.get("method") == "DELETE":
            await self.security.close_revoked()


def control(typ, payload, session=None, turn=None):
    result = {"v": 1, "type": typ, "id": uuid.uuid4().hex, "payload": payload}
    if session:
        result["session_id"] = session
    if turn:
        result["turn_id"] = turn
    return result


def _parse_allowed_web_origins(explicit: set[str] | None) -> set[str]:
    if explicit is not None:
        return {o.strip() for o in explicit if o and o.strip() and o.strip() not in {"*", "null"}}
    raw = os.getenv("ENO_ALLOWED_WEB_ORIGINS", "")
    return {
        item.strip()
        for item in raw.split(",")
        if item.strip() and item.strip() not in {"*", "null"}
    }


def create_apps(
    admin_key,
    host,
    port,
    fingerprint,
    *,
    security=None,
    legacy_app=None,
    handshake_timeout: float = 5,
    admin_port=8765,
    pairing_attempts=30,
    state_dir: Path | None = None,
    gateway: LocalInferenceGateway | None = None,
    allowed_web_origins: set[str] | None = None,
):
    security = security or DeviceSecurity()
    if len(admin_key) < 32:
        raise ValueError("Admin key must have at least 256-bit random entropy")

    resolved_state_dir = state_dir or (Path(config.STORAGE_DIR) / "mobile_gateway")
    resolved_state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        os.chmod(resolved_state_dir, 0o700)
    except OSError:
        pass

    if gateway is None:
        diag = DiagnosticLog(resolved_state_dir)
        reg = LocalModelRegistry(state_dir=resolved_state_dir)
        gateway = LocalInferenceGateway(state_dir=resolved_state_dir, registry=reg, diagnostics=diag)

    allowed_origins = _parse_allowed_web_origins(allowed_web_origins)

    device = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
    admin = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
    device.add_middleware(PairingBoundary, attempts=pairing_attempts)
    server_id = fingerprint[:32]
    started = time.monotonic()
    ts_cache: dict[str, object] = {"at": 0.0, "data": None}

    @device.middleware("http")
    async def device_origin_and_cache_boundary(request: Request, call_next):
        origin = request.headers.get("origin")
        if origin is not None:
            if not origin or origin == "null" or origin not in allowed_origins:
                return JSONResponse({"detail": "Origin rejected"}, status_code=403)
            if request.method == "OPTIONS":
                return Response(
                    status_code=204,
                    headers={
                        "Access-Control-Allow-Origin": origin,
                        "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
                        "Access-Control-Allow-Headers": "Authorization, Content-Type, X-Eno-Device-Id, X-Eno-Conversation-Id, X-Eno-Filename",
                        "Access-Control-Max-Age": "600",
                        "Vary": "Origin",
                        "Cache-Control": "no-store",
                    },
                )
        response = await call_next(request)
        response.headers.setdefault("Cache-Control", "private, no-store")
        if origin is not None and origin in allowed_origins:
            response.headers["Access-Control-Allow-Origin"] = origin
            response.headers["Vary"] = "Origin"
        return response

    @device.exception_handler(ValidationError)
    @device.exception_handler(Exception)
    async def safe_error(request, exc):
        return JSONResponse({"detail": "Invalid request"}, 400)

    # Never let request validation echo credentials from an invalid request body.
    @device.exception_handler(RequestValidationError)
    async def safe_validation(request, exc):
        return JSONResponse({"detail": "Invalid request"}, 422)

    def require_device(request: Request) -> tuple[str, int]:
        auth_header = request.headers.get("authorization", "")
        if not auth_header.lower().startswith("bearer "):
            raise HTTPException(401, "Missing bearer credential")
        token = auth_header[7:].strip()
        dev_id = request.headers.get("x-eno-device-id", "").strip()
        validate_device(token, dev_id)
        return dev_id, gateway.owner_id_for_device(dev_id)

    # ------------------------------------------------------------------ Device HTTPS Endpoints (/api/device/*)
    @device.post("/api/device/pair")
    async def pair(body: PairBody):
        res = await security.pair(body.pairing_token, body.device_name, body.platform)
        gateway.diagnostics.record("security", "device.paired", extra={"device_id": res["device_id"], "platform": body.platform})
        return res

    @device.get("/api/device/status")
    async def device_status(request: Request):
        require_device(request)
        snap = gateway.active_requests_snapshot()
        return {
            "status": "ready",
            "server_id": server_id,
            "protocol_version": 1,
            "capabilities": gateway.registry.capabilities_payload(),
            "scheduler": {
                "active_count": snap["active_count"],
                "queue_depth": snap["queue_depth"],
                "max_concurrent": snap["max_concurrent"],
            },
        }

    @device.get("/api/device/models")
    async def device_models(request: Request):
        require_device(request)
        return gateway.registry.capabilities_payload()

    @device.post("/api/device/models/warm")
    async def device_warm_model(request: Request, body: WarmVisionBody):
        require_device(request)
        try:
            return await gateway.registry.warm_vision(body.model_id)
        except CapabilityError as exc:
            raise HTTPException(400, exc.message) from exc

    @device.post("/api/device/models/select")
    async def device_select_model(request: Request, body: SelectModelBody):
        require_device(request)
        try:
            caps = await gateway.registry.select_model(body.model_id, warm=body.warm)
            await gateway.broadcast_model_capabilities(caps)
            return caps
        except CapabilityError as exc:
            raise HTTPException(400, exc.message) from exc

    @device.get("/api/device/conversations")
    async def device_list_conversations(request: Request):
        _, user_id = require_device(request)
        return {"conversations": gateway.list_conversations(user_id)}

    @device.post("/api/device/conversations")
    async def device_create_conversation(request: Request, body: CreateConversationBody):
        _, user_id = require_device(request)
        return gateway.create_conversation(user_id, conversation_id=body.conversation_id, title=body.title)

    @device.get("/api/device/conversations/{conversation_id}")
    async def device_get_conversation(conversation_id: str, request: Request):
        _, user_id = require_device(request)
        return gateway.get_conversation(user_id, conversation_id)

    @device.delete("/api/device/conversations/{conversation_id}")
    async def device_delete_conversation(conversation_id: str, request: Request):
        dev_id, user_id = require_device(request)
        return await gateway.delete_conversation(user_id, conversation_id, actor_device_id=dev_id)

    @device.post("/api/device/attachments", status_code=201)
    async def device_upload_attachment(request: Request):
        _, user_id = require_device(request)
        cid = request.headers.get("x-eno-conversation-id", "").strip()
        if not cid or not _ID_RE.match(cid):
            raise HTTPException(400, "Valid X-Eno-Conversation-Id header required")
        filename = request.headers.get("x-eno-filename", "photo.jpg").strip() or "photo.jpg"

        cl = request.headers.get("content-length")
        if cl is not None:
            try:
                if int(cl) > _MAX_ATTACHMENT_BYTES or int(cl) <= 0:
                    raise HTTPException(413 if int(cl) > _MAX_ATTACHMENT_BYTES else 400, "Attachment size invalid")
            except ValueError as exc:
                raise HTTPException(400, "Invalid Content-Length") from exc

        buf = bytearray()
        async for chunk in request.stream():
            if len(buf) + len(chunk) > _MAX_ATTACHMENT_BYTES:
                raise HTTPException(413, "Attachment exceeds 8 MiB limit")
            buf.extend(chunk)

        saved = await asyncio.to_thread(
            gateway.assets.save_image_upload,
            user_id=user_id,
            conversation_id=cid,
            filename=filename,
            raw_bytes=bytes(buf),
        )
        return {
            "asset_id": saved["asset_id"],
            "mime": saved["mime"],
            "width": saved["width"],
            "height": saved["height"],
            "size_bytes": saved["size_bytes"],
            "sha256": saved["sha256"],
        }

    @device.get("/api/device/assets/{asset_id}")
    async def device_download_asset(asset_id: str, request: Request):
        _, user_id = require_device(request)
        meta, path = gateway.assets.resolve_for_user(asset_id, user_id)
        data = await asyncio.to_thread(path.read_bytes)
        return Response(
            content=data,
            media_type=str(meta.get("mime") or "application/octet-stream"),
            headers={
                "Cache-Control": "private, no-store",
                "X-Content-Type-Options": "nosniff",
            },
        )

    # ------------------------------------------------------------------ Device WebSocket (/ws/device)
    @device.websocket("/ws/device")
    async def device_ws(ws: WebSocket):
        # Native clients omit Origin. Any unapproved browser Origin (including null)
        # fails before upgrade, independently of the later mandatory device credential.
        origin = ws.headers.get("origin")
        if origin is not None and (not origin or origin == "null" or origin not in allowed_origins):
            await ws.close(code=1008)
            return
        await ws.accept()
        dev_id = None
        session = None
        sess: DeviceSession | None = None
        writer_task: asyncio.Task[None] | None = None
        try:
            if ws.query_params:
                await ws.close(code=1008)
                return
            hello = parse_control(await asyncio.wait_for(ws.receive_json(), handshake_timeout), "client")
            if hello.type != "hello":
                raise ValueError("hello required")
            client_caps = list(hello.payload.capabilities)
            echo_only = client_caps == ["echo"]
            server_caps = (
                ["echo"]
                if echo_only
                else [
                    "echo",
                    "text_chat",
                    "audio_pcm",
                    "camera_jpeg",
                    "local_reminders",
                    "apple_health",
                    "calendar_planner",
                    "vision",
                    "image_gen",
                    "conversation_sync",
                    "model_discovery",
                ]
            )
            await ws.send_json(
                control(
                    "hello",
                    {
                        "protocol_versions": [1],
                        "platform": "macos",
                        "capabilities": server_caps,
                        "server_id": server_id,
                    },
                )
            )
            auth = parse_control(await asyncio.wait_for(ws.receive_json(), handshake_timeout), "client")
            if auth.type != "auth":
                raise ValueError("auth required")
            dev_id = auth.payload.device_id
            token = auth.payload.access_token
            await security.admit(ws, token, dev_id)
            user_id = gateway.owner_id_for_device(dev_id)
            session = uuid.uuid4().hex
            sess = DeviceSession(
                ws=ws,
                device_id=dev_id,
                user_id=user_id,
                session_id=session,
                platform=hello.payload.platform,
                capabilities=client_caps,
                echo_probe_only=echo_only,
            )
            gateway.register_session(sess)

            await ws.send_json(control("auth", {"status": "ok", "device_id": dev_id, "session_id": session}, session))
            await ws.send_json(
                control(
                    "state",
                    {
                        "state": "idle",
                        "life_state": gateway.current_life_state(),
                        "reason": "Phase 1 echo; inference not loaded" if echo_only else "Local inference gateway ready",
                    },
                    session,
                )
            )
            if not echo_only:
                await ws.send_json(control("model_capabilities", gateway.registry.capabilities_payload(), session))

            async def writer_loop():
                assert sess is not None
                try:
                    while not sess.closed:
                        kind, payload = await sess.send_queue.get()
                        if kind == "stop":
                            break
                        if kind == "json":
                            await ws.send_json(payload)
                        elif kind == "bytes":
                            await ws.send_bytes(payload)
                except (WebSocketDisconnect, RuntimeError):
                    pass

            writer_task = asyncio.create_task(writer_loop())

            while True:
                try:
                    frame = await asyncio.wait_for(ws.receive(), timeout=300)
                except asyncio.TimeoutError:
                    if any(t.device_id == dev_id for t in gateway._active_turns.values()):
                        continue
                    raise
                if frame["type"] == "websocket.disconnect":
                    break
                validate_device(token, dev_id)

                if frame.get("bytes") is not None:
                    stream_id, seq, pcm = parse_audio(frame["bytes"], "client")
                    if echo_only and sess.active_uplink_stream is None:
                        await sess.send_bytes(frame["bytes"])
                    else:
                        await gateway.handle_audio_chunk(sess, stream_id=stream_id, seq=seq, pcm=pcm)
                    continue

                raw = frame.get("text", "")
                raw_bytes_len = len(raw.encode("utf-8"))
                if raw_bytes_len > 2_100_000:
                    raise ValueError("message too large")
                if raw_bytes_len > 65536 and '"tool_result"' not in raw[:256]:
                    raise ValueError("message too large")

                msg = parse_control(json.loads(raw), "client")
                if msg.session_id != session or msg.id in sess.seen_ids or msg.type in {"auth", "hello"}:
                    raise ValueError("invalid session or duplicate id")
                sess.seen_ids[msg.id] = None
                if echo_only and len(sess.seen_ids) > 4096:
                    raise ValueError("echo session message limit")
                while len(sess.seen_ids) > 8192:
                    sess.seen_ids.popitem(last=False)

                if msg.type == "ping":
                    await sess.send_json(control("pong", {"nonce": msg.payload.nonce}, session))
                    continue
                if msg.type == "error":
                    gateway.diagnostics.record(
                        "client",
                        "client.error_reported",
                        level="WARN",
                        session_id=session,
                        error_code=msg.payload.code,
                    )
                    continue
                if echo_only:
                    await sess.send_json(
                        control(
                            "error",
                            {
                                "code": "unsupported_in_phase",
                                "message": "Only ping and binary framing echo are active on echo-only probe sessions",
                                "retryable": False,
                            },
                            session,
                        )
                    )
                    continue

                if msg.type == "models_list":
                    await sess.send_json(control("model_capabilities", gateway.registry.capabilities_payload(), session))
                elif msg.type == "model_select":
                    try:
                        caps = await gateway.registry.select_model(msg.payload.model_id)
                        await gateway.broadcast_model_capabilities(caps)
                    except CapabilityError as cap:
                        await sess.send_json(
                            control(
                                "error",
                                {"code": cap.code, "message": cap.message, "retryable": False, "related_id": msg.id},
                                session,
                            )
                        )
                elif msg.type == "conversation_subscribe":
                    try:
                        gateway.subscribe_session(sess, msg.payload.conversation_id)
                    except CapabilityError as cap:
                        await sess.send_json(
                            control(
                                "error",
                                {"code": cap.code, "message": cap.message, "retryable": False, "related_id": msg.id},
                                session,
                            )
                        )
                elif msg.type == "chat_submit":
                    p = msg.payload
                    await gateway.submit_chat_turn(
                        sess,
                        turn_id=msg.turn_id,
                        text=p.text,
                        conversation_id=p.conversation_id,
                        model_id=p.model_id,
                        persona=p.persona or "Eno",
                        mode=p.mode or "Normal",
                        attachments=list(p.attachments),
                        want_audio=p.want_audio,
                        generate_image=p.generate_image,
                        regenerate=p.regenerate,
                    )
                elif msg.type == "interrupt":
                    await gateway.cancel_turn(msg.turn_id, reason=msg.payload.reason, notify_session=sess)
                elif msg.type == "audio_start":
                    await gateway.handle_audio_start(sess, turn_id=msg.turn_id, stream_id=msg.payload.stream_id)
                elif msg.type == "audio_end":
                    await gateway.handle_audio_end(
                        sess,
                        turn_id=msg.turn_id,
                        stream_id=msg.payload.stream_id,
                        reason=msg.payload.reason,
                    )
                elif msg.type == "tool_result":
                    p = msg.payload
                    matched = gateway.resolve_tool_result(
                        sess,
                        tool_call_id=p.tool_call_id,
                        name=p.name,
                        status=p.status,
                        result=dict(p.result),
                        error_code=p.error_code,
                    )
                    if not matched and p.name == "take_photo" and p.status == "ok" and "image" in p.result:
                        cid = sess.active_conversation_id or f"local-{sess.device_id[:12]}"
                        raw_img = base64.b64decode(p.result["image"]["data_base64"])
                        saved = await asyncio.to_thread(
                            gateway.assets.save_image_upload,
                            user_id=sess.user_id,
                            conversation_id=cid,
                            filename="camera.jpg",
                            raw_bytes=raw_img,
                        )
                        await gateway.submit_chat_turn(
                            sess,
                            turn_id=msg.turn_id,
                            text="Describe what you see and answer my question.",
                            conversation_id=cid,
                            attachments=[saved["asset_id"]],
                            want_audio=True,
                        )
        except HTTPException:
            await ws.close(code=4003)
        except (ValueError, ValidationError, asyncio.TimeoutError, json.JSONDecodeError, KeyError):
            await ws.close(code=1008)
        except (WebSocketDisconnect, RuntimeError):
            pass  # Concurrent revoke/replacement has already closed the socket.
        finally:
            if sess is not None:
                await gateway.unregister_session(sess)
                try:
                    sess.send_queue.put_nowait(("stop", None))
                except asyncio.QueueFull:
                    pass
            if writer_task is not None:
                writer_task.cancel()
                await asyncio.gather(writer_task, return_exceptions=True)
            if dev_id:
                security.remove(dev_id, ws)

    # ------------------------------------------------------------------ Loopback Admin Endpoints (/admin/mobile/*)
    def _cached_tailscale() -> dict:
        if os.getenv("ENO_TESTING") == "1":
            return {
                "installed": False,
                "cli_path": None,
                "backend_state": "Testing",
                "connected": False,
                "magic_dns_name": None,
                "tailscale_ips": [],
                "serve_enabled": False,
                "serve_urls": [],
                "recommended_host": None,
                "private_url": None,
                "remediation": None,
            }
        now = time.monotonic()
        if ts_cache["data"] is None or (now - float(ts_cache["at"])) > 5.0:
            ts_cache["data"] = inspect_tailscale(device_port=port)
            ts_cache["at"] = now
        return ts_cache["data"]  # type: ignore[return-value]

    @admin.get("/admin/mobile/health")
    async def health():
        # macOS ru_maxrss is bytes. This is measured process peak RSS, not MLX RAM.
        snap = gateway.active_requests_snapshot()
        models_loaded = bool(gateway.registry._loaded_custom_llms or llm_service.loaded_models)
        mem = llm_service.get_memory_stats()
        op_state = "ready"
        if gateway.registry._loading_id:
            op_state = "loading_model"
        elif snap["active_count"] > 0:
            op_state = "generating"
        elif snap["queue_depth"] > 0:
            op_state = "queued"
        return {
            "status": "ready",
            "operational_state": op_state,
            "phase": 2,
            "models_loaded": models_loaded,
            "active_model": gateway.registry._active_llm,
            "loading_model": gateway.registry._loading_id,
            "connected_devices": len(security.sockets),
            "uptime_s": round(time.monotonic() - started, 2),
            "peak_rss_bytes": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
            "cert_sha256": fingerprint,
            "device_port": port,
            "advertise_host": host,
            "scheduler": snap,
            "memory": mem,
            "tailscale": _cached_tailscale(),
            "invitation_hashes": [
                digest for digest, expiry in security.invitations.items() if expiry > security.clock()
            ],
        }

    @admin.post("/admin/mobile/invitation")
    async def invitation(body: InvitationBody | None = Body(default=None)):
        target_host = (body.host_override.strip() if body and body.host_override else None) or host
        return security.invitation(target_host, port, fingerprint)

    @admin.get("/admin/mobile/devices")
    async def devices():
        with SessionLocal() as db:
            return {
                "devices": [
                    {
                        "device_id": d.device_id,
                        "name": d.name,
                        "platform": d.platform,
                        "connected": d.device_id in security.sockets,
                        "last_seen": d.last_seen.isoformat() if d.last_seen else None,
                    }
                    for d in db.query(PairedDevice).filter_by(revoked=False)
                ]
            }

    @admin.delete("/admin/mobile/devices/{device_id}")
    async def revoke(device_id: str):
        await security.revoke(device_id)
        gateway.diagnostics.record("security", "device.revoked", extra={"device_id": device_id})
        return {"status": "revoked"}

    @admin.get("/admin/mobile/models")
    async def admin_models():
        return gateway.registry.capabilities_payload()

    @admin.post("/admin/mobile/models/select")
    async def admin_select_model(body: SelectModelBody):
        try:
            caps = await gateway.registry.select_model(body.model_id, warm=body.warm)
            await gateway.broadcast_model_capabilities(caps)
            gateway.diagnostics.record("models", "model.selected", model_id=body.model_id)
            return caps
        except CapabilityError as exc:
            raise HTTPException(400, exc.message) from exc

    @admin.post("/admin/mobile/models/unload")
    async def admin_unload_models():
        caps = await gateway.registry.unload_all()
        await gateway.broadcast_model_capabilities(caps)
        gateway.diagnostics.record("models", "models.unloaded")
        return caps

    @admin.get("/admin/mobile/tailscale")
    async def admin_tailscale():
        data = await asyncio.to_thread(inspect_tailscale, port)
        ts_cache["data"] = data
        ts_cache["at"] = time.monotonic()
        return data

    @admin.post("/admin/mobile/tailscale/serve")
    async def admin_tailscale_serve(body: TailscaleServeBody):
        res = await asyncio.to_thread(
            configure_tailscale_serve,
            device_port=port,
            https_port=body.https_port,
            mode=body.mode,
        )
        ts_cache["data"] = res.get("status")
        ts_cache["at"] = time.monotonic()
        gateway.diagnostics.record(
            "tailscale",
            "serve.configured" if res.get("ok") else "serve.failed",
            level="INFO" if res.get("ok") else "WARN",
            extra={"mode": body.mode, "https_port": body.https_port, "ok": bool(res.get("ok"))},
        )
        if not res.get("ok"):
            raise HTTPException(400, str(res.get("error") or "Tailscale Serve failed"))
        return res

    @admin.get("/admin/mobile/sessions")
    async def admin_sessions():
        return gateway.active_requests_snapshot()

    @admin.post("/admin/mobile/requests/{turn_id}/cancel")
    async def admin_cancel_request(turn_id: str):
        was_active = await gateway.cancel_turn(turn_id, reason="user_cancel")
        return {"status": "cancelled", "turn_id": turn_id, "was_active": was_active}

    @admin.get("/admin/mobile/conversations")
    async def admin_conversations():
        with SessionLocal() as db:
            owner = get_or_create_local_owner(db)
            owner_id = int(owner.id)
        return {"conversations": gateway.list_conversations(owner_id)}

    @admin.get("/admin/mobile/conversations/{conversation_id}")
    async def admin_conversation_detail(conversation_id: str):
        with SessionLocal() as db:
            owner = get_or_create_local_owner(db)
            owner_id = int(owner.id)
        return gateway.get_conversation(owner_id, conversation_id)

    @admin.get("/admin/mobile/diagnostics")
    async def admin_diagnostics(limit: int = 150):
        return {"entries": gateway.diagnostics.recent(limit=limit)}

    if legacy_app is not None:
        admin.mount("/", legacy_app)
    return device, AdminBoundary(admin, admin_key, security, admin_port), security
