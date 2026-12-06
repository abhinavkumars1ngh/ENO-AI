"""Comprehensive integration tests for the Dual-Mode Local Inference Gateway."""
from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator
import io
import json
from pathlib import Path
import uuid

from fastapi import FastAPI
from fastapi.testclient import TestClient
from PIL import Image
import pytest
from starlette.websockets import WebSocketDisconnect

from backend.core.auth import default_token_for
from backend.core.database import SessionLocal, init_db
from backend.mobile.apps import create_apps
from backend.mobile.diagnostics import DiagnosticLog
from backend.mobile.gateway import LocalInferenceGateway
from backend.mobile.models_registry import LocalModelRegistry
from backend.mobile.protocol import pack_audio, parse_audio
from backend.mobile.security import DeviceSecurity, token_hash
from backend.mobile.tailscale import _cli_env, configure_tailscale_serve, inspect_tailscale
from backend.models.schema import PairedDevice, User

ADMIN_KEY = "dual-mode-admin-" + "k" * 40


def _make_jpeg_with_exif(width: int = 1600, height: int = 1200) -> bytes:
    img = Image.new("RGB", (width, height), color=(42, 120, 200))
    exif = img.getexif()
    exif[0x010E] = "Secret GPS / Camera Metadata Sentinel"
    buf = io.BytesIO()
    img.save(buf, format="JPEG", exif=exif.tobytes())
    return buf.getvalue()


def _pair_device(client: TestClient, security: DeviceSecurity, name: str = "Test iPhone", platform: str = "ios") -> dict[str, str]:
    inv = security.invitation("127.0.0.1", 8443, "f" * 64)
    res = client.post(
        "/api/device/pair",
        json={
            "pairing_token": inv["token"],
            "device_name": name,
            "platform": platform,
            "protocol_version": 1,
        },
    )
    assert res.status_code == 200, res.text
    return res.json()


def _ws_handshake(ws, cred: dict[str, str], *, caps: list[str] | None = None) -> tuple[str, dict]:
    ws.send_json(
        {
            "v": 1,
            "type": "hello",
            "id": f"h-{uuid.uuid4().hex[:8]}",
            "payload": {
                "protocol_versions": [1],
                "platform": "ios",
                "capabilities": caps or ["text_chat", "audio_pcm", "vision", "image_gen", "conversation_sync", "model_discovery"],
            },
        }
    )
    server_hello = ws.receive_json()
    assert server_hello["type"] == "hello"
    ws.send_json(
        {
            "v": 1,
            "type": "auth",
            "id": f"a-{uuid.uuid4().hex[:8]}",
            "payload": {
                "device_id": cred["device_id"],
                "access_token": cred["access_token"],
            },
        }
    )
    auth_ok = ws.receive_json()
    assert auth_ok["type"] == "auth" and auth_ok["payload"]["status"] == "ok"
    session_id = auth_ok["session_id"]
    idle_state = ws.receive_json()
    assert idle_state["type"] == "state" and idle_state["payload"]["state"] == "idle"
    model_caps = ws.receive_json()
    assert model_caps["type"] == "model_capabilities"
    return session_id, model_caps["payload"]


def _build_test_stack(
    tmp_path: Path,
    *,
    slow_tokens: float = 0.0,
    enable_vision: bool = False,
    enable_image_gen: bool = False,
    max_concurrent: int = 1,
    max_queue_size: int = 4,
    allowed_web_origins: set[str] | None = None,
):
    init_db()
    diag = DiagnosticLog(tmp_path)

    async def fake_text(model_id: str, messages: list[dict[str, str]], *, max_tokens: int = 512, cancel_event: asyncio.Event | None = None) -> AsyncIterator[str]:
        user_turns = [m["content"] for m in messages if m["role"] == "user"]
        last = user_turns[-1] if user_turns else ""
        chunks = [f"[{model_id}] ", f"Echo({len(user_turns)}): ", last[:40], ". Second sentence!"]
        for ch in chunks:
            if slow_tokens > 0:
                await asyncio.sleep(slow_tokens)
            if cancel_event and cancel_event.is_set():
                return
            yield ch

    async def fake_vision(model_id: str, messages: list[dict[str, str]], image_paths: list[Path], *, max_tokens: int = 512, cancel_event: asyncio.Event | None = None) -> AsyncIterator[str]:
        with Image.open(image_paths[0]) as im:
            w, h = im.size
        yield f"Vision({w}x{h}): healthy meal with greens."

    def fake_image_gen(model_id: str, prompt: str, *, progress_cb=None, cancel_event=None) -> tuple[bytes, str, int, int]:
        if progress_cb:
            progress_cb(0.5, 2, 4)
        img = Image.new("RGB", (256, 256), color=(200, 100, 50))
        buf = io.BytesIO()
        img.save(buf, format="PNG")
        return buf.getvalue(), "image/png", 256, 256

    def fake_stt(pcm_bytes: bytes, sample_rate: int) -> str:
        assert sample_rate == 16000
        return "Hello from local voice pipeline" if len(pcm_bytes) >= 640 else ""

    def fake_tts(text: str, voice: str | None, speed: str | None) -> bytes:
        # 40 ms of 24 kHz mono PCM16 (960 samples = 1920 bytes)
        return b"\x10\x00" * 960

    # Gateway tests select their available modalities via fixture arguments.
    # A developer downloading new weights must not change the test matrix.
    class FixtureRegistry(LocalModelRegistry):
        def _candidate_roots(self):
            return []

    reg = FixtureRegistry(
        state_dir=tmp_path,
        text_runner=fake_text,
        vision_runner=fake_vision if enable_vision else None,
        image_gen_runner=fake_image_gen if enable_image_gen else None,
        stt_runner=fake_stt,
        tts_runner=fake_tts,
    )
    gw = LocalInferenceGateway(
        state_dir=tmp_path,
        registry=reg,
        diagnostics=diag,
        max_concurrent=max_concurrent,
        max_queue_size=max_queue_size,
    )
    sec = DeviceSecurity()
    device_app, admin_app, _ = create_apps(
        ADMIN_KEY,
        "127.0.0.1",
        8443,
        "f" * 64,
        security=sec,
        legacy_app=FastAPI(),
        state_dir=tmp_path,
        gateway=gw,
        allowed_web_origins=allowed_web_origins,
    )
    return device_app, admin_app, sec, gw


def test_dynamic_model_discovery_and_selection(tmp_path):
    device_app, admin_app, sec, _ = _build_test_stack(tmp_path)
    with TestClient(device_app) as client, TestClient(admin_app, base_url="http://127.0.0.1:8765") as admin:
        cred = _pair_device(client, sec)
        headers = {"Authorization": f"Bearer {cred['access_token']}", "X-Eno-Device-Id": cred["device_id"]}

        # Unauthenticated model listing must fail closed
        assert client.get("/api/device/models").status_code == 401

        assert client.post("/api/device/models/warm", json={"modality": "vision"}).status_code == 401
        assert client.post("/api/device/models/warm", json={"modality": "vision"}, headers=headers).status_code == 400
        r = client.get("/api/device/models", headers=headers)
        assert r.status_code == 200
        caps = r.json()
        assert isinstance(caps["models"], list) and len(caps["models"]) >= 1
        assert caps["stt_available"] is True
        assert caps["tts_available"] is True
        # Without vision adapter, vision_available is honestly False on this Mac
        assert caps["vision_available"] is False
        assert caps["image_generation_available"] is False

        # Admin endpoint sees identical inventory and health state
        ah = admin.get("/admin/mobile/health", headers={"x-eno-admin": ADMIN_KEY})
        assert ah.status_code == 200
        assert ah.json()["active_model"] == caps["active_model"]

        # Selecting a non-existent model returns explicit 400 error
        bad = client.post("/api/device/models/select", json={"model_id": "nonexistent-99b"}, headers=headers)
        assert bad.status_code == 400


def test_streaming_text_multiturn_regenerate_and_idempotency(tmp_path):
    device_app, _, sec, _ = _build_test_stack(tmp_path)
    with TestClient(device_app) as client:
        cred = _pair_device(client, sec)
        headers = {"Authorization": f"Bearer {cred['access_token']}", "X-Eno-Device-Id": cred["device_id"]}
        cid = f"conv-{uuid.uuid4().hex[:8]}"

        with client.websocket_connect("/ws/device") as ws:
            session_id, caps = _ws_handshake(ws, cred)
            active_model = caps["active_model"]

            # Turn 1
            t1 = f"turn-{uuid.uuid4().hex[:8]}"
            ws.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "m1",
                    "session_id": session_id,
                    "turn_id": t1,
                    "payload": {
                        "text": "First private local prompt",
                        "conversation_id": cid,
                        "persona": "Eno",
                        "mode": "Normal",
                        "attachments": [],
                        "want_audio": False,
                        "generate_image": False,
                        "regenerate": False,
                    },
                }
            )
            deltas = []
            completed_status = None
            while True:
                msg = ws.receive_json()
                if msg["type"] == "assistant_text_delta" and not msg["payload"]["final"]:
                    deltas.append(msg["payload"]["text"])
                elif msg["type"] == "turn_status" and msg["payload"]["status"] == "completed":
                    completed_status = msg["payload"]
                elif msg["type"] == "state" and msg["payload"]["state"] == "idle" and completed_status is not None:
                    break

            assert len(deltas) >= 2
            full_1 = "".join(deltas)
            assert f"[{active_model}]" in full_1
            assert "Echo(1):" in full_1

            # Idempotent duplicate turn_id does not re-run or duplicate stored messages
            ws.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "m1-dup",
                    "session_id": session_id,
                    "turn_id": t1,
                    "payload": {
                        "text": "First private local prompt",
                        "conversation_id": cid,
                        "persona": "Eno",
                        "mode": "Normal",
                        "attachments": [],
                        "want_audio": False,
                        "generate_image": False,
                        "regenerate": False,
                    },
                }
            )
            dup_reply = ws.receive_json()
            assert dup_reply["type"] == "turn_status" and dup_reply["payload"]["status"] == "completed"

            # Turn 2: multi-turn history should report 2 user turns in prompt context
            t2 = f"turn-{uuid.uuid4().hex[:8]}"
            ws.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "m2",
                    "session_id": session_id,
                    "turn_id": t2,
                    "payload": {
                        "text": "Follow-up question",
                        "conversation_id": cid,
                        "persona": "Eno",
                        "mode": "Academic",
                        "attachments": [],
                        "want_audio": False,
                        "generate_image": False,
                        "regenerate": False,
                    },
                }
            )
            deltas_2 = []
            done_2 = False
            while True:
                msg = ws.receive_json()
                if msg["type"] == "assistant_text_delta" and not msg["payload"]["final"]:
                    deltas_2.append(msg["payload"]["text"])
                elif msg["type"] == "turn_status" and msg["payload"]["status"] == "completed":
                    done_2 = True
                elif msg["type"] == "state" and msg["payload"]["state"] == "idle" and done_2:
                    break
            assert "Echo(2):" in "".join(deltas_2)

            # Regenerate Turn 2 replaces last assistant message instead of growing to 5 messages
            t2_regen = f"turn-{uuid.uuid4().hex[:8]}"
            ws.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "m2-regen",
                    "session_id": session_id,
                    "turn_id": t2_regen,
                    "payload": {
                        "text": "Follow-up question",
                        "conversation_id": cid,
                        "persona": "Eno",
                        "mode": "Normal",
                        "attachments": [],
                        "want_audio": False,
                        "generate_image": False,
                        "regenerate": True,
                    },
                }
            )
            regen_done = False
            while True:
                msg = ws.receive_json()
                assert msg["type"] != "error", msg
                if msg["type"] == "turn_status" and msg["payload"]["status"] == "completed":
                    regen_done = True
                elif msg["type"] == "state" and msg["payload"]["state"] == "idle" and regen_done:
                    break

        conv = client.get(f"/api/device/conversations/{cid}", headers=headers).json()
        assert len(conv["messages"]) == 4  # user1, assistant1, user2, regenerated_assistant2
        assert conv["messages"][-1]["meta"]["provider"] == "local"


def test_in_flight_cancellation_and_queue_scheduling(tmp_path):
    device_app, _, sec, _ = _build_test_stack(tmp_path, slow_tokens=0.06, max_concurrent=1, max_queue_size=1)
    with TestClient(device_app) as client:
        cred = _pair_device(client, sec)
        with client.websocket_connect("/ws/device") as ws:
            session_id, _ = _ws_handshake(ws, cred)
            t_cancel = "turn-cancel-1"
            ws.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "c1",
                    "session_id": session_id,
                    "turn_id": t_cancel,
                    "payload": {
                        "text": "Cancel me mid-generation",
                        "conversation_id": "conv-cancel",
                        "persona": "Eno",
                        "mode": "Normal",
                        "attachments": [],
                        "want_audio": False,
                        "generate_image": False,
                        "regenerate": False,
                    },
                }
            )
            # Wait for first delta then interrupt
            while True:
                m = ws.receive_json()
                if m["type"] == "assistant_text_delta":
                    break
            ws.send_json(
                {
                    "v": 1,
                    "type": "interrupt",
                    "id": "int-1",
                    "session_id": session_id,
                    "turn_id": t_cancel,
                    "payload": {"reason": "user_cancel"},
                }
            )
            saw_ack = False
            saw_cancelled = False
            for _ in range(12):
                m = ws.receive_json()
                if m["type"] == "interrupt" and m["payload"].get("ack") is True:
                    saw_ack = True
                if m["type"] == "turn_status" and m["payload"]["status"] == "cancelled":
                    saw_cancelled = True
                if saw_ack and saw_cancelled:
                    break
            assert saw_ack and saw_cancelled


def test_private_attachment_exif_stripping_isolation_and_vision_routing(tmp_path):
    # 1. Text-only stack must reject image turns with explicit unsupported_modality (never silent drop or cloud fallback)
    device_text_only, _, sec_text, _ = _build_test_stack(tmp_path / "text_only", enable_vision=False)
    raw_jpeg = _make_jpeg_with_exif(1600, 1200)
    assert b"Secret GPS" in raw_jpeg

    with TestClient(device_text_only) as client:
        cred = _pair_device(client, sec_text)
        headers = {
            "Authorization": f"Bearer {cred['access_token']}",
            "X-Eno-Device-Id": cred["device_id"],
            "X-Eno-Conversation-Id": "conv-vis",
            "X-Eno-Filename": "meal.jpg",
        }
        up = client.post("/api/device/attachments", content=raw_jpeg, headers=headers)
        assert up.status_code == 201, up.text
        asset = up.json()
        assert asset["width"] == 1024 and asset["height"] == 768

        # Verify EXIF metadata was stripped from stored asset
        dl = client.get(f"/api/device/assets/{asset['asset_id']}", headers=headers)
        assert dl.status_code == 200
        assert b"Secret GPS" not in dl.content

        # Verify cross-user isolation: another user's paired device cannot read this asset
        with SessionLocal() as db:
            other_user = User(username=f"other-{uuid.uuid4().hex[:6]}", email=f"o-{uuid.uuid4().hex[:6]}@local")
            db.add(other_user)
            db.flush()
            other_dev = PairedDevice(user_id=other_user.id, name="Other", platform="android", token_hash="pending", revoked=False)
            db.add(other_dev)
            db.flush()
            other_tok = default_token_for(other_user, device_id=other_dev.device_id)
            other_dev.token_hash = token_hash(other_tok)
            db.commit()
            other_headers = {"Authorization": f"Bearer {other_tok}", "X-Eno-Device-Id": other_dev.device_id}
        assert client.get(f"/api/device/assets/{asset['asset_id']}", headers=other_headers).status_code == 403

        with client.websocket_connect("/ws/device") as ws:
            session_id, _ = _ws_handshake(ws, cred)
            ws.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "v-err",
                    "session_id": session_id,
                    "turn_id": "turn-vis-err",
                    "payload": {
                        "text": "Is this healthy?",
                        "conversation_id": "conv-vis",
                        "persona": "Eno",
                        "mode": "Normal",
                        "attachments": [asset["asset_id"]],
                        "want_audio": False,
                        "generate_image": False,
                        "regenerate": False,
                    },
                }
            )
            err_msg = None
            for _ in range(8):
                m = ws.receive_json()
                if m["type"] == "error":
                    err_msg = m["payload"]
                    break
            assert err_msg is not None and err_msg["code"] == "unsupported_modality"

    # 2. Vision-enabled stack processes downscaled private attachment end-to-end
    device_vis, _, sec_vis, _ = _build_test_stack(tmp_path / "with_vlm", enable_vision=True, enable_image_gen=True)
    with TestClient(device_vis) as client:
        cred = _pair_device(client, sec_vis)
        headers = {
            "Authorization": f"Bearer {cred['access_token']}",
            "X-Eno-Device-Id": cred["device_id"],
            "X-Eno-Conversation-Id": "conv-vlm",
        }
        asset = client.post("/api/device/attachments", content=raw_jpeg, headers=headers).json()
        with client.websocket_connect("/ws/device") as ws:
            session_id, caps = _ws_handshake(ws, cred)
            assert caps["vision_available"] is True
            assert caps["image_generation_available"] is True

            ws.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "v-ok",
                    "session_id": session_id,
                    "turn_id": "turn-vlm-1",
                    "payload": {
                        "text": "Check my plate",
                        "conversation_id": "conv-vlm",
                        "model_id": "test-local-vlm",
                        "persona": "Eno",
                        "mode": "Normal",
                        "attachments": [asset["asset_id"]],
                        "want_audio": False,
                        "generate_image": False,
                        "regenerate": False,
                    },
                }
            )
            vis_chunks = []
            vis_done = False
            while True:
                m = ws.receive_json()
                if m["type"] == "assistant_text_delta" and not m["payload"]["final"]:
                    vis_chunks.append(m["payload"]["text"])
                elif m["type"] == "turn_status" and m["payload"]["status"] == "completed":
                    vis_done = True
                elif m["type"] == "state" and m["payload"]["state"] == "idle" and vis_done:
                    break
            assert "Vision(1024x768):" in "".join(vis_chunks)

            # Image generation turn
            ws.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "img-1",
                    "session_id": session_id,
                    "turn_id": "turn-img-1",
                    "payload": {
                        "text": "A pixel-art bear in space",
                        "conversation_id": "conv-vlm",
                        "model_id": "test-local-image-gen",
                        "persona": "Eno",
                        "mode": "Normal",
                        "attachments": [],
                        "want_audio": False,
                        "generate_image": True,
                        "regenerate": False,
                    },
                }
            )
            generated_asset = None
            img_done = False
            while True:
                m = ws.receive_json()
                assert m["type"] != "error", m
                if m["type"] == "image_completed":
                    generated_asset = m["payload"]["asset_id"]
                elif m["type"] == "turn_status" and m["payload"]["status"] == "completed":
                    img_done = True
                elif m["type"] == "state" and m["payload"]["state"] == "idle" and img_done:
                    break
            assert generated_asset is not None
            gen_dl = client.get(f"/api/device/assets/{generated_asset}", headers=headers)
            assert gen_dl.status_code == 200 and gen_dl.headers["content-type"] == "image/png"


def test_bidirectional_pcm_voice_pipeline_and_sequence_validation(tmp_path):
    device_app, _, sec, _ = _build_test_stack(tmp_path)
    with TestClient(device_app) as client:
        cred = _pair_device(client, sec)
        with client.websocket_connect("/ws/device") as ws:
            session_id, _ = _ws_handshake(ws, cred)

            # Uplink 16 kHz PCM16 stream -> STT -> LLM -> 24 kHz PCM16 downlink
            ws.send_json(
                {
                    "v": 1,
                    "type": "audio_start",
                    "id": "as-1",
                    "session_id": session_id,
                    "turn_id": "voice-turn-1",
                    "payload": {
                        "stream_id": 1,
                        "encoding": "pcm_s16le",
                        "sample_rate_hz": 16000,
                        "channels": 1,
                        "frame_ms": 20,
                    },
                }
            )
            assert ws.receive_json()["payload"]["state"] == "listening"

            for seq in range(3):
                ws.send_bytes(pack_audio(1, seq, b"\x05\x00" * 320, "client"))

            ws.send_json(
                {
                    "v": 1,
                    "type": "audio_end",
                    "id": "ae-1",
                    "session_id": session_id,
                    "turn_id": "voice-turn-1",
                    "payload": {"stream_id": 1, "final_seq": 2, "reason": "complete"},
                }
            )

            saw_transcript = False
            downlink_pcm_bytes = 0
            saw_audio_end = False
            saw_turn_done = False

            for _ in range(60):
                raw_msg = ws.receive()
                if raw_msg.get("bytes") is not None:
                    _, _, pcm = parse_audio(raw_msg["bytes"], "server")
                    downlink_pcm_bytes += len(pcm)
                    continue
                m = json.loads(raw_msg["text"])
                if m["type"] == "transcript" and m["payload"]["final"] is True:
                    assert m["payload"]["text"] == "Hello from local voice pipeline"
                    saw_transcript = True
                elif m["type"] == "audio_end":
                    saw_audio_end = True
                elif m["type"] == "turn_status" and m["payload"]["status"] == "completed":
                    saw_turn_done = True
                elif m["type"] == "state" and m["payload"]["state"] == "idle" and saw_turn_done:
                    break

            assert saw_transcript and saw_audio_end and saw_turn_done
            assert downlink_pcm_bytes > 0


def test_cross_device_live_conversation_sync(tmp_path):
    device_app, _, sec, _ = _build_test_stack(tmp_path)
    with TestClient(device_app) as client:
        iphone = _pair_device(client, sec, name="iPhone", platform="ios")
        mac_peer = _pair_device(client, sec, name="Mac Companion", platform="macos")
        shared_cid = f"sync-{uuid.uuid4().hex[:8]}"

        with client.websocket_connect("/ws/device") as ws_a, client.websocket_connect("/ws/device") as ws_b:
            sid_a, _ = _ws_handshake(ws_a, iphone)
            sid_b, _ = _ws_handshake(ws_b, mac_peer)

            ws_b.send_json(
                {
                    "v": 1,
                    "type": "conversation_subscribe",
                    "id": "sub-b",
                    "session_id": sid_b,
                    "payload": {"conversation_id": shared_cid},
                }
            )

            ws_a.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "sub-turn",
                    "session_id": sid_a,
                    "turn_id": "sync-turn-1",
                    "payload": {
                        "text": "Sync me across devices",
                        "conversation_id": shared_cid,
                        "persona": "Eno",
                        "mode": "Normal",
                        "attachments": [],
                        "want_audio": False,
                        "generate_image": False,
                        "regenerate": False,
                    },
                }
            )

            done_a = False
            while True:
                m = ws_a.receive_json()
                if m["type"] == "turn_status" and m["payload"]["status"] == "completed":
                    done_a = True
                elif m["type"] == "state" and m["payload"]["state"] == "idle" and done_a:
                    break

            sync_actions = []
            while True:
                ev = ws_b.receive_json()
                if ev["type"] == "sync_event":
                    sync_actions.append(ev["payload"]["action"])
                    if ev["payload"]["action"] == "completed":
                        break
            assert "message_created" in sync_actions
            assert "delta" in sync_actions
            assert "completed" in sync_actions


def test_explicit_web_origin_allowlist_and_diagnostic_redaction(tmp_path):
    device_app, _, sec, gw = _build_test_stack(tmp_path, allowed_web_origins={"https://eno-private.vercel.app"})
    with TestClient(device_app) as client:
        # Unapproved origin rejected on HTTP and WebSocket
        assert client.options("/api/device/models", headers={"Origin": "https://evil.example"}).status_code == 403
        with pytest.raises(WebSocketDisconnect) as exc:
            with client.websocket_connect("/ws/device", headers={"origin": "https://evil.example"}):
                pass
        assert exc.value.code == 1008

        # Exact allowlisted origin receives CORS preflight without wildcard
        pre = client.options("/api/device/models", headers={"Origin": "https://eno-private.vercel.app"})
        assert pre.status_code == 204
        assert pre.headers["access-control-allow-origin"] == "https://eno-private.vercel.app"

        # Allowlisted origin still requires full PairedDevice authentication on WebSocket
        cred = _pair_device(client, sec, name="Web Browser", platform="web")
        with client.websocket_connect("/ws/device", headers={"origin": "https://eno-private.vercel.app"}) as ws:
            sid, _ = _ws_handshake(ws, cred)
            assert sid

        # Diagnostic sanitization check: secrets and prompt contents are redacted
        gw.diagnostics.record(
            "test",
            "redaction.check",
            extra={
                "access_token": cred["access_token"],
                "prompt": "Sensitive personal medical prompt",
                "safe_count": 3,
            },
        )
        entries = gw.diagnostics.recent(limit=10)
        serialized = json.dumps(entries)
        assert cred["access_token"] not in serialized
        assert "Sensitive personal medical prompt" not in serialized
        assert '"[REDACTED]"' in serialized


def test_tailscale_inspector_and_never_funnel_guard(monkeypatch):
    calls: list[list[str]] = []

    def fake_find():
        return "/usr/local/bin/tailscale"

    def fake_run(cli: str, args: list[str], timeout: float = 3.0):
        calls.append(args)
        assert "funnel" not in args, "Tailscale Funnel must NEVER be invoked"
        if args == ["status", "--json"]:
            return 0, json.dumps({"BackendState": "Running", "Self": {"DNSName": "macbook.tailnet.ts.net.", "TailscaleIPs": ["100.101.102.103"]}}), ""
        if args == ["serve", "status", "--json"]:
            return 0, json.dumps({"TCP": {"9999": {"TCPForward": "127.0.0.1:9999"}}}), ""
        return 0, "ok", ""

    monkeypatch.setattr("backend.mobile.tailscale.find_tailscale_cli", fake_find)
    monkeypatch.setattr("backend.mobile.tailscale._run_cli", fake_run)

    info = inspect_tailscale(device_port=8443)
    assert info["connected"] is True
    assert info["magic_dns_name"] == "macbook.tailnet.ts.net"
    assert info["recommended_host"] == "macbook.tailnet.ts.net"

    # Refuses to overwrite unrelated port 9999
    conflict = configure_tailscale_serve(device_port=8443, https_port=9999, mode="tls_passthrough")
    assert conflict["ok"] is False

    # Configures private tailnet TCP TLS passthrough on port 8443 cleanly
    ok = configure_tailscale_serve(device_port=8443, https_port=8443, mode="tls_passthrough")
    assert ok["ok"] is True
    assert any("--tcp=8443" in a for c in calls for a in c)

    # Regression guard: macOS GUI apps lack TERM/SHLVL and set __CFBundleIdentifier,
    # which would cause /Applications/Tailscale.app/Contents/MacOS/Tailscale to fail with CLIError 3.
    monkeypatch.delenv("TERM", raising=False)
    monkeypatch.delenv("SHLVL", raising=False)
    monkeypatch.setenv("__CFBundleIdentifier", "local.eno.enoServer")
    sanitized = _cli_env()
    assert sanitized["TERM"] == "dumb"
    assert sanitized["SHLVL"] == "1"
    assert "__CFBundleIdentifier" not in sanitized


def test_transcribe_pcm16_bypasses_ffmpeg_with_in_memory_waveform(monkeypatch, tmp_path):
    captured: dict[str, object] = {}

    def fake_transcribe(audio_source, *, raise_on_error: bool = False) -> str:
        captured["source"] = audio_source
        captured["raise_on_error"] = raise_on_error
        return "Hello from iPhone over Tailscale"

    monkeypatch.setattr("backend.mobile.models_registry.voice_service.transcribe_audio", fake_transcribe)
    reg = LocalModelRegistry(state_dir=tmp_path)
    # 100 ms of 16 kHz mono PCM16 (1600 int16 samples)
    pcm = (b"\x00\x20" * 1600)
    out = asyncio.run(reg.transcribe_pcm16(pcm, sample_rate=16000))
    assert out == "Hello from iPhone over Tailscale"
    assert captured["raise_on_error"] is True
    arr = captured["source"]
    import numpy as np

    assert isinstance(arr, np.ndarray)
    assert arr.dtype == np.float32
    assert arr.shape == (1600,)


def test_agentic_calendar_health_and_camera_tool_roundtrips(tmp_path):
    import base64

    init_db()
    seen_system_prompts: list[str] = []

    async def tool_aware_text(model_id: str, messages: list[dict[str, str]], *, max_tokens: int = 512, cancel_event: asyncio.Event | None = None) -> AsyncIterator[str]:
        sys_txt = messages[0]["content"] if messages and messages[0]["role"] == "system" else ""
        if "ONE JSON object only" in sys_txt:
            yield '{"action":"create_event","title":"Aloo Head Day","start":"2026-12-02T22:00","end":"2026-12-02T23:00","duration_minutes":60}'
            return
        seen_system_prompts.append(sys_txt)
        yield "Confirmed from verified iPhone tool result."

    async def fake_vision(model_id: str, messages: list[dict[str, str]], image_paths: list[Path], *, max_tokens: int = 512, cancel_event: asyncio.Event | None = None) -> AsyncIterator[str]:
        with Image.open(image_paths[0]) as im:
            w, h = im.size
        yield f"LocalVLM({w}x{h}) analyzed your meal."

    reg = LocalModelRegistry(state_dir=tmp_path, text_runner=tool_aware_text, vision_runner=fake_vision)
    gw = LocalInferenceGateway(state_dir=tmp_path, registry=reg)
    device_app, _, security = create_apps(ADMIN_KEY, "127.0.0.1", 8443, "f" * 64, security=DeviceSecurity(), state_dir=tmp_path, gateway=gw)

    with TestClient(device_app) as client:
        cred = _pair_device(client, security)
        with client.websocket_connect("/ws/device") as ws:
            session_id, _ = _ws_handshake(
                ws,
                cred,
                caps=["text_chat", "audio_pcm", "camera_jpeg", "apple_health", "calendar_planner", "vision", "conversation_sync", "model_discovery"],
            )

            # 1. Natural spoken Apple Calendar add ("Aloo Head Day") -> tool_request(manage_planner) -> tool_result -> verified LLM confirmation
            ws.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "cal-1",
                    "session_id": session_id,
                    "turn_id": "turn-cal-1",
                    "payload": {
                        "text": "Can you please add a new event for today at like what? 10 p.m. to 11 p.m. and name it as Aloo Head Day. On the Apple Calendar.",
                        "conversation_id": "conv-tools-1",
                        "want_audio": False,
                    },
                }
            )
            tool_req = None
            for _ in range(10):
                ev = ws.receive_json()
                if ev["type"] == "tool_request":
                    tool_req = ev
                    break
            assert tool_req is not None
            assert tool_req["payload"]["name"] == "manage_planner"
            assert tool_req["payload"]["arguments"]["operation"] == "manage"
            cmd_obj = json.loads(tool_req["payload"]["arguments"]["command"])
            assert cmd_obj["action"] == "create_event"
            assert cmd_obj["title"] == "Aloo Head Day"
            assert "10 p.m. to 11 p.m." in cmd_obj["raw_query"]

            ws.send_json(
                {
                    "v": 1,
                    "type": "tool_result",
                    "id": "tr-cal-1",
                    "session_id": session_id,
                    "turn_id": "turn-cal-1",
                    "payload": {
                        "tool_call_id": tool_req["payload"]["tool_call_id"],
                        "name": "manage_planner",
                        "status": "ok",
                        "result": {
                            "authorized": True,
                            "summary": "Saved calendar event ‘Aloo Head Day’ for Dec 2, 2026 at 10:00 PM – 11:00 PM.",
                        },
                    },
                }
            )
            while True:
                ev = ws.receive_json()
                if ev["type"] == "turn_status" and ev["payload"]["status"] == "completed":
                    break
            assert any("Saved calendar event ‘Aloo Head Day’" in s for s in seen_system_prompts)

            # 2. Apple Health read -> tool_request(read_health) -> tool_result -> verified LLM context
            ws.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "hlth-1",
                    "session_id": session_id,
                    "turn_id": "turn-hlth-1",
                    "payload": {
                        "text": "How many steps did I walk today in Apple Health?",
                        "conversation_id": "conv-tools-1",
                        "want_audio": False,
                    },
                }
            )
            h_req = None
            for _ in range(10):
                ev = ws.receive_json()
                if ev["type"] == "tool_request":
                    h_req = ev
                    break
            assert h_req is not None and h_req["payload"]["name"] == "read_health"
            ws.send_json(
                {
                    "v": 1,
                    "type": "tool_result",
                    "id": "tr-hlth-1",
                    "session_id": session_id,
                    "turn_id": "turn-hlth-1",
                    "payload": {
                        "tool_call_id": h_req["payload"]["tool_call_id"],
                        "name": "read_health",
                        "status": "ok",
                        "result": {"authorized": True, "summary": "Today: 8,420 steps"},
                    },
                }
            )
            while True:
                ev = ws.receive_json()
                if ev["type"] == "turn_status" and ev["payload"]["status"] == "completed":
                    break
            assert any("8,420 steps" in s for s in seen_system_prompts)

            # 3. Camera visual pre-router -> tool_request(take_photo) -> tool_result(JPEG) -> Local VLM
            ws.send_json(
                {
                    "v": 1,
                    "type": "chat_submit",
                    "id": "cam-1",
                    "session_id": session_id,
                    "turn_id": "turn-cam-1",
                    "payload": {
                        "text": "Take a look at my meal, is this plate healthy?",
                        "conversation_id": "conv-tools-1",
                        "want_audio": False,
                    },
                }
            )
            c_req = None
            for _ in range(10):
                ev = ws.receive_json()
                if ev["type"] == "tool_request":
                    c_req = ev
                    break
            assert c_req is not None and c_req["payload"]["name"] == "take_photo"
            jpeg_bytes = _make_jpeg_with_exif(640, 480)
            ws.send_json(
                {
                    "v": 1,
                    "type": "tool_result",
                    "id": "tr-cam-1",
                    "session_id": session_id,
                    "turn_id": "turn-cam-1",
                    "payload": {
                        "tool_call_id": c_req["payload"]["tool_call_id"],
                        "name": "take_photo",
                        "status": "ok",
                        "result": {
                            "image": {
                                "mime": "image/jpeg",
                                "width": 640,
                                "height": 480,
                                "data_base64": base64.b64encode(jpeg_bytes).decode("ascii"),
                            }
                        },
                    },
                }
            )
            deltas = []
            while True:
                ev = ws.receive_json()
                if ev["type"] == "assistant_text_delta":
                    deltas.append(ev["payload"]["text"])
                if ev["type"] == "turn_status" and ev["payload"]["status"] == "completed":
                    break
            assert "LocalVLM(640x480)" in "".join(deltas)
