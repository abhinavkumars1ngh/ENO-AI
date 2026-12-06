"""Asynchronous local multimodal inference gateway, private asset store, and cross-device sync."""
from __future__ import annotations

import asyncio
import base64
from collections import OrderedDict
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
import hashlib
import io
import json
import os
from pathlib import Path
import re
import time
from typing import Any, Literal
import uuid

from fastapi import HTTPException, WebSocket
from PIL import Image, ImageOps

from backend.core import config
from backend.core.database import SessionLocal
from backend.models.schema import Conversation, LifeState as LifeStateModel, Memory, Message, PairedDevice
from .diagnostics import DiagnosticLog
from .models_registry import CapabilityError, LocalModelRegistry
from .protocol import pack_audio

_ASSET_ID_RE = re.compile(r"^[a-f0-9]{32}$")
_STATE_TAG_RE = re.compile(r"\[\s*(?:mood|name)\s*:[^\[\]\r\n]*\]", re.IGNORECASE)

_ABSTRACT_LOOK_RE = re.compile(
    r"\blook at (?:my|our|this|the) (?:schedule|calendar|agenda|reminders?|steps?|workouts?|health|code|account|messages?)\b",
    re.IGNORECASE,
)
_LIVE_CAMERA_RE = re.compile(
    r"\b(?:look at (?:this|me|my|the (?:photo|picture|meal|food|dish|plate))|take a look(?:\s*[?.!]*$| at (?:this|my|me))|"
    r"(?:open|use) (?:your |the |my )?camera|(?:take|snap) (?:a |the )?(?:photo|picture)|"
    r"(?:can|could) you see(?:\s*[?.!]*$| (?:this|me|my|what|it)\b)|see my (?:meal|food|plate|dish|outfit|hand)|"
    r"check my (?:meal|food|plate|dish|outfit)|is this (?:meal|food|dish|plate) healthy|"
    r"what (?:am i|i am|i'm) (?:holding|wearing|showing)|what do you see|"
    r"(?:read|identify|describe) (?:this|my) (?:label|sign|text|photo|picture|object)|"
    r"read this\s*[?.!]*$|does this look (?:ok|okay|right)|how(?:'s| is| does) my (?:meal|outfit|food)\b|"
    r"what(?:'s| is) this(?:\s*[?.!]*$| (?:thing|object|in my hand)\b))",
    re.IGNORECASE,
)
_PLANNER_ENTITY_RE = re.compile(
    r"\b(?:calendar|schedule|agenda|events?|meetings?|appointments?|reminders?|remind me|reschedule|postpone)\b",
    re.IGNORECASE,
)
_PLANNER_WRITE_RE = re.compile(
    r"\b(?:add|create|schedule|put|book|set(?: up)?|make|remind me|delete|remove|cancel|clear|"
    r"move|reschedule|postpone|push|shift|rename|change|update|edit|complete|finish|mark)\b",
    re.IGNORECASE,
)
_PLANNER_READ_LEAD_RE = re.compile(
    r"^\s*(?:what(?:'s| is| do i have| are)|show|read|list|check|tell me|do i have|am i free|when is|any\b)",
    re.IGNORECASE,
)
_HEALTH_UNRELATED_STEPS_RE = re.compile(
    r"\b(?:steps (?:to|for|of|in) (?:fix|install|build|cook|solve|the recipe)|follow in .*footsteps|retrac(?:e|ing) my steps)\b",
    re.IGNORECASE,
)
_HEALTH_WORKOUT_RE = re.compile(r"\b(?:workouts?|exercise(?:d| sessions?)?|training log|gym sessions?)\b", re.IGNORECASE)
_HEALTH_NUTRITION_RE = re.compile(
    r"\b(?:diet|nutrition|food log|logged meals?|my protein|my fib(?:er|re)|protein intake|fib(?:er|re) intake)\b",
    re.IGNORECASE,
)
_HEALTH_STEPS_RE = re.compile(
    r"\b(?:apple health|footsteps?|step counts?|step track(?:er|ing)|"
    r"(?:my|our|daily|walking|more|today'?s|yesterday'?s|weekly|many) steps|"
    r"steps (?:today|yesterday|this week|so far)|how much (?:did i|have i) walk(?:ed)?|"
    r"(?:track|count|record|monitor) (?:my )?(?:steps|walking)|"
    r"walking (?:tips?|suggestions?|advice|goals?)|(?:fitness|activity) (?:summary|data|suggestions?))\b",
    re.IGNORECASE,
)


def _wants_live_camera(text: str) -> bool:
    norm = text.replace("’", "'").strip()
    if _ABSTRACT_LOOK_RE.search(norm):
        return False
    return bool(_LIVE_CAMERA_RE.search(norm))


def _detect_planner_intent(text: str) -> Literal["read", "manage"] | None:
    norm = text.replace("’", "'").strip()
    if not _PLANNER_ENTITY_RE.search(norm):
        return None
    if _PLANNER_WRITE_RE.search(norm):
        # Questions like "Did I schedule any meetings today?" without imperative intent are reads,
        # whereas "Can you please add/schedule/delete/move..." are writes.
        if re.match(r"^\s*(?:did i|have i|what did i)\b", norm, re.IGNORECASE):
            return "read"
        return "manage"
    if _PLANNER_READ_LEAD_RE.search(norm) or "?" in norm or re.search(r"\b(?:agenda|schedule|calendar|reminders?)\b", norm, re.IGNORECASE):
        return "read"
    return None


def _detect_health_scope(text: str) -> Literal["summary", "steps", "workouts", "nutrition"] | None:
    norm = text.replace("’", "'").strip()
    if _HEALTH_UNRELATED_STEPS_RE.search(norm):
        return None
    has_w = bool(_HEALTH_WORKOUT_RE.search(norm))
    has_n = bool(_HEALTH_NUTRITION_RE.search(norm))
    has_s = bool(_HEALTH_STEPS_RE.search(norm))
    if not (has_w or has_n or has_s):
        return None
    if sum([has_w, has_n, has_s]) > 1 or "apple health" in norm.lower():
        return "summary"
    if has_w:
        return "workouts"
    if has_n:
        return "nutrition"
    return "steps"


def _heuristic_planner_plan(text: str) -> dict[str, Any]:
    norm = text.replace("’", "'").strip()
    low = norm.lower()
    is_rem = bool(re.search(r"\bremind(?:er|ers| me)?\b", low))
    if re.search(r"\b(?:delete|remove|cancel)\b", low):
        action = "delete_reminder" if is_rem else "delete_event"
    elif re.search(r"\b(?:move|reschedule|postpone|push|shift)\b", low):
        action = "move_reminder" if is_rem else "move_event"
    elif re.search(r"\b(?:rename|change title)\b", low):
        action = "rename_reminder" if is_rem else "rename_event"
    elif re.search(r"\b(?:complete|finish|mark .* done)\b", low) and is_rem:
        action = "complete_reminder"
    else:
        action = "create_reminder" if is_rem else "create_event"

    title = ""
    m_named = re.search(
        r"""\b(?:name\s+it(?:\s+as)?|named|called|titled)\s+["“']?([^"”'.,!?]+?)(?=\s+(?:on\s+(?:the\s+|my\s+)?(?:apple\s+)?calendar|from\s+\d|at\s+\d|for\s+\d|tomorrow|today|tonight)\b|\s*[.,!?]*$)""",
        norm,
        re.IGNORECASE,
    )
    if m_named:
        title = m_named.group(1).strip()
    elif is_rem:
        m_rem = re.search(
            r"\bremind me(?:\s+to)?\s+(.+?)(?=\s+(?:at|on|tomorrow|today|tonight|in\s+\d)\b|\s*[.,!?]*$)",
            norm,
            re.IGNORECASE,
        )
        if m_rem:
            title = m_rem.group(1).strip()

    duration_minutes: int | None = None
    m_dur = re.search(r"\bfor\s+(\d+(?:\.\d+)?)\s*(hour|hr|minute|min)s?\b", low)
    if m_dur:
        val = float(m_dur.group(1))
        duration_minutes = int(round(val * 60 if m_dur.group(2).startswith("h") else val))

    return {
        "action": action,
        "title": title,
        "duration_minutes": duration_minutes,
    }


def _utc_iso() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def _envelope(typ: str, payload: dict[str, Any], *, session: str | None = None, turn: str | None = None) -> dict[str, Any]:
    out: dict[str, Any] = {"v": 1, "type": typ, "id": uuid.uuid4().hex, "payload": payload}
    if session:
        out["session_id"] = session
    if turn:
        out["turn_id"] = turn
    return out


class PrivateAssetStore:
    """Private owner-scoped binary media store outside public static directories."""

    def __init__(self, state_dir: Path, *, max_bytes: int = 8 * 1024 * 1024):
        self.root = state_dir / "private_assets"
        self.root.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(self.root, 0o700)
        self.max_bytes = max_bytes
        self._lock = asyncio.Lock()

    def _meta_path(self, asset_id: str) -> Path:
        if not _ASSET_ID_RE.match(asset_id):
            raise HTTPException(400, "Invalid asset identifier")
        return self.root / f"{asset_id}.json"

    def _data_path(self, asset_id: str) -> Path:
        if not _ASSET_ID_RE.match(asset_id):
            raise HTTPException(400, "Invalid asset identifier")
        return self.root / f"{asset_id}.bin"

    def save_image_upload(
        self,
        *,
        user_id: int,
        conversation_id: str,
        filename: str,
        raw_bytes: bytes,
    ) -> dict[str, Any]:
        if not raw_bytes or len(raw_bytes) > self.max_bytes:
            raise HTTPException(413 if len(raw_bytes) > self.max_bytes else 400, "Invalid or oversized attachment")
        try:
            with Image.open(io.BytesIO(raw_bytes)) as img:
                if img.width * img.height > 36_000_000:
                    raise HTTPException(400, "Image dimensions exceed safety limit")
                oriented = ImageOps.exif_transpose(img).convert("RGB")
                max_edge = max(oriented.width, oriented.height)
                if max_edge > 1024:
                    scale = 1024.0 / float(max_edge)
                    oriented = oriented.resize(
                        (max(1, round(oriented.width * scale)), max(1, round(oriented.height * scale))),
                        Image.Resampling.LANCZOS,
                    )
                buf = io.BytesIO()
                oriented.save(buf, format="JPEG", quality=82, optimize=True)
                clean_bytes = buf.getvalue()
                width, height = oriented.size
        except HTTPException:
            raise
        except Exception as exc:
            raise HTTPException(400, "Unsupported or corrupt image file") from exc

        return self._write_asset(
            user_id=user_id,
            conversation_id=conversation_id,
            filename=Path(filename).name[:120] or "photo.jpg",
            mime="image/jpeg",
            width=width,
            height=height,
            kind="input_image",
            data=clean_bytes,
        )

    def save_generated_image(
        self,
        *,
        user_id: int,
        conversation_id: str,
        data: bytes,
        mime: str,
        width: int,
        height: int,
    ) -> dict[str, Any]:
        ext = "png" if mime == "image/png" else "jpg"
        return self._write_asset(
            user_id=user_id,
            conversation_id=conversation_id,
            filename=f"generated.{ext}",
            mime=mime,
            width=width,
            height=height,
            kind="generated_image",
            data=data,
        )

    def _write_asset(
        self,
        *,
        user_id: int,
        conversation_id: str,
        filename: str,
        mime: str,
        width: int,
        height: int,
        kind: str,
        data: bytes,
    ) -> dict[str, Any]:
        asset_id = uuid.uuid4().hex
        meta = {
            "asset_id": asset_id,
            "user_id": user_id,
            "conversation_id": conversation_id,
            "filename": filename,
            "mime": mime,
            "width": width,
            "height": height,
            "size_bytes": len(data),
            "sha256": hashlib.sha256(data).hexdigest(),
            "kind": kind,
            "created_at": _utc_iso(),
        }
        data_path = self._data_path(asset_id)
        meta_path = self._meta_path(asset_id)
        for target, payload in ((data_path, data), (meta_path, json.dumps(meta).encode("utf-8"))):
            fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "wb") as handle:
                handle.write(payload)
        return meta

    def resolve_for_user(self, asset_id: str, user_id: int, *, conversation_id: str | None = None) -> tuple[dict[str, Any], Path]:
        meta_path = self._meta_path(asset_id)
        data_path = self._data_path(asset_id)
        if not meta_path.is_file() or not data_path.is_file():
            raise HTTPException(404, "Asset not found")
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
        if meta.get("user_id") != user_id:
            raise HTTPException(403, "Unauthorized asset access")
        if conversation_id and meta.get("conversation_id") != conversation_id:
            raise HTTPException(403, "Asset belongs to another conversation")
        return meta, data_path


@dataclass
class DeviceSession:
    ws: WebSocket
    device_id: str
    user_id: int
    session_id: str
    platform: str
    capabilities: list[str]
    echo_probe_only: bool
    send_queue: asyncio.Queue[tuple[str, Any]] = field(default_factory=lambda: asyncio.Queue(maxsize=256))
    subscribed_conversations: set[str] = field(default_factory=set)
    active_conversation_id: str | None = None
    seen_ids: OrderedDict[str, None] = field(default_factory=OrderedDict)
    used_streams: set[int] = field(default_factory=set)
    active_uplink_stream: int | None = None
    active_uplink_turn: str | None = None
    expected_uplink_seq: int = 0
    uplink_pcm: bytearray = field(default_factory=bytearray)
    pending_tools: dict[str, asyncio.Future[dict[str, Any]]] = field(default_factory=dict)
    closed: bool = False

    async def send_json(self, msg: dict[str, Any]) -> None:
        if self.closed:
            return
        await self.send_queue.put(("json", msg))

    async def send_bytes(self, data: bytes) -> None:
        if self.closed:
            return
        await self.send_queue.put(("bytes", data))


@dataclass
class ActiveTurn:
    turn_id: str
    conversation_id: str
    device_id: str
    user_id: int
    model_id: str
    started_at: float
    session_id: str
    status: str = "queued"
    cancel_event: asyncio.Event = field(default_factory=asyncio.Event)
    task: asyncio.Task[Any] | None = None


class LocalInferenceGateway:
    """
    Coordinates authenticated mobile/desktop/web sessions, fair Apple Silicon scheduling,
    multimodal local MLX execution, private attachments, and cross-device conversation sync.
    """

    def __init__(
        self,
        *,
        state_dir: Path,
        registry: LocalModelRegistry | None = None,
        diagnostics: DiagnosticLog | None = None,
        max_concurrent: int = 1,
        max_queue_size: int = 16,
    ):
        self.state_dir = state_dir
        self.diagnostics = diagnostics or DiagnosticLog(state_dir)
        self.registry = registry or LocalModelRegistry(state_dir=state_dir)
        self.assets = PrivateAssetStore(state_dir)
        self.max_concurrent = max(1, max_concurrent)
        self.max_queue_size = max(1, max_queue_size)
        self._semaphore = asyncio.Semaphore(self.max_concurrent)
        self._sessions: dict[str, DeviceSession] = {}
        self._active_turns: dict[str, ActiveTurn] = {}
        self._cancelled_turns: OrderedDict[str, float] = OrderedDict()
        self._completed_turns: OrderedDict[str, dict[str, Any]] = OrderedDict()
        self._session_images: OrderedDict[str, list[str]] = OrderedDict()
        self._next_downlink_stream = 100
        self._lock = asyncio.Lock()

    def register_session(self, sess: DeviceSession) -> None:
        self._sessions[sess.session_id] = sess
        self.diagnostics.record(
            "gateway",
            "session.connected",
            session_id=sess.session_id,
            extra={"device_id": sess.device_id, "platform": sess.platform},
        )

    async def unregister_session(self, sess: DeviceSession) -> None:
        sess.closed = True
        self._sessions.pop(sess.session_id, None)
        for fut in list(sess.pending_tools.values()):
            if not fut.done():
                fut.cancel()
        sess.pending_tools.clear()
        for turn in list(self._active_turns.values()):
            if turn.session_id == sess.session_id:
                turn.cancel_event.set()
        self.diagnostics.record(
            "gateway",
            "session.disconnected",
            session_id=sess.session_id,
            extra={"device_id": sess.device_id},
        )

    def resolve_tool_result(
        self,
        sess: DeviceSession,
        *,
        tool_call_id: str,
        name: str,
        status: str,
        result: dict[str, Any],
        error_code: str | None = None,
    ) -> bool:
        fut = sess.pending_tools.get(tool_call_id)
        if fut is None or fut.done():
            return False
        fut.set_result(
            {
                "tool_call_id": tool_call_id,
                "name": name,
                "status": status,
                "result": result,
                "error_code": error_code,
            }
        )
        return True

    async def request_device_tool(
        self,
        sess: DeviceSession,
        active: ActiveTurn,
        *,
        name: str,
        arguments: dict[str, Any],
        timeout_s: float = 90.0,
    ) -> dict[str, Any]:
        tool_call_id = f"tc-{uuid.uuid4().hex[:16]}"
        loop = asyncio.get_running_loop()
        fut: asyncio.Future[dict[str, Any]] = loop.create_future()
        sess.pending_tools[tool_call_id] = fut
        expires = (datetime.now(timezone.utc) + timedelta(seconds=int(timeout_s))).isoformat().replace("+00:00", "Z")
        await sess.send_json(
            _envelope(
                "tool_request",
                {
                    "tool_call_id": tool_call_id,
                    "name": name,
                    "arguments": arguments,
                    "expires_at": expires,
                },
                session=sess.session_id,
                turn=active.turn_id,
            )
        )
        cancel_wait = asyncio.create_task(active.cancel_event.wait())
        try:
            done, _ = await asyncio.wait(
                {fut, cancel_wait},
                timeout=timeout_s,
                return_when=asyncio.FIRST_COMPLETED,
            )
            if fut in done and not fut.cancelled():
                return fut.result()
            if active.cancel_event.is_set() or sess.closed:
                return {"status": "cancelled", "result": {}, "error_code": "turn_cancelled"}
            return {"status": "error", "result": {}, "error_code": "tool_timeout"}
        finally:
            cancel_wait.cancel()
            sess.pending_tools.pop(tool_call_id, None)

    async def _extract_planner_command_json(
        self,
        model_id: str,
        prompt_text: str,
        *,
        cancel_event: asyncio.Event,
    ) -> str:
        fallback = _heuristic_planner_plan(prompt_text)
        now = datetime.now().astimezone()
        tomorrow = now + timedelta(days=1)
        sys_prompt = (
            "You extract structured Apple Calendar / Reminders parameters as ONE JSON object only.\n"
            f"Current local time: {now.strftime('%A, %Y-%m-%d %H:%M')} ({now.strftime('%z')}). "
            f"Tomorrow: {tomorrow.strftime('%Y-%m-%d')}.\n"
            "Output ONLY raw JSON (no prose) matching one of:\n"
            '{"action":"create_event","title":"Event Name","start":"YYYY-MM-DDTHH:MM","end":"YYYY-MM-DDTHH:MM","duration_minutes":60}\n'
            '{"action":"create_reminder","title":"Reminder text","due":"YYYY-MM-DDTHH:MM"}\n'
            '{"action":"delete_event","title":"Event Name"} (or "delete_reminder")\n'
            '{"action":"move_event","title":"Event Name","new_start":"YYYY-MM-DDTHH:MM"} (or "move_reminder")\n'
            '{"action":"rename_event","title":"Old Name","new_title":"New Name"} (or "rename_reminder")\n'
            '{"action":"complete_reminder","title":"Reminder Name"}\n'
            "Strip filler words ('please', 'like what', 'name it as', 'called', 'on the Apple Calendar') from title."
        )
        parsed: dict[str, Any] = {}
        try:
            pieces: list[str] = []
            async for chunk in self.registry.stream_text(
                model_id,
                [{"role": "system", "content": sys_prompt}, {"role": "user", "content": prompt_text}],
                max_tokens=140,
                temp=0.0,
                cancel_event=cancel_event,
            ):
                pieces.append(chunk)
            raw_out = "".join(pieces).strip()
            m_obj = re.search(r"\{[\s\S]*\}", raw_out)
            if m_obj:
                candidate = json.loads(m_obj.group(0))
                if isinstance(candidate, dict) and isinstance(candidate.get("action"), str):
                    parsed = candidate
        except Exception:
            parsed = {}

        action = str(parsed.get("action") or fallback["action"])
        # Prefer explicit "name it as / called <Title>" heuristic if LLM left filler words, else LLM title.
        llm_title = str(parsed.get("title") or "").strip().strip("\"'“”‘’")
        title = fallback["title"] or llm_title
        out: dict[str, Any] = {
            "action": action,
            "title": title[:120],
            "raw_query": prompt_text[:200],
        }
        if parsed.get("new_title"):
            out["new_title"] = str(parsed["new_title"]).strip()[:100]
        for k in ("start", "end", "due", "new_start", "date"):
            if isinstance(parsed.get(k), str) and parsed[k].strip():
                out[k] = parsed[k].strip()[:32]
        dur = fallback["duration_minutes"] or parsed.get("duration_minutes")
        if isinstance(dur, (int, float)) and 1 <= dur <= 1440:
            out["duration_minutes"] = int(round(dur))

        encoded = json.dumps(out, separators=(",", ":"))
        if len(encoded) > 495:
            out["raw_query"] = prompt_text[:80]
            encoded = json.dumps(out, separators=(",", ":"))
        return encoded[:500]

    def next_stream_id(self) -> int:
        self._next_downlink_stream += 1
        if self._next_downlink_stream > 2_000_000_000:
            self._next_downlink_stream = 100
        return self._next_downlink_stream

    def owner_id_for_device(self, device_id: str) -> int:
        with SessionLocal() as db:
            dev = db.query(PairedDevice).filter_by(device_id=device_id, revoked=False).first()
            if dev is None:
                raise HTTPException(401, "Invalid or revoked device")
            return int(dev.user_id)

    def current_life_state(self) -> dict[str, Any] | None:
        try:
            with SessionLocal() as db:
                row = db.get(LifeStateModel, 1)
                if row:
                    return {
                        "mood": str(row.mood or "chill"),
                        "energy": float(max(0.0, min(1.0, row.energy or 0.85))),
                        "activity": str(row.activity or "observing"),
                    }
        except Exception:
            pass
        return None

    # ------------------------------------------------------------------ Conversations & Sync
    def list_conversations(self, user_id: int, limit: int = 40) -> list[dict[str, Any]]:
        with SessionLocal() as db:
            rows = (
                db.query(Conversation)
                .filter(Conversation.user_id == user_id, Conversation.mode == "local_gateway")
                .order_by(Conversation.updated.desc().nullslast(), Conversation.created.desc())
                .limit(max(1, min(limit, 100)))
                .all()
            )
            return [
                {
                    "id": c.id,
                    "title": c.title or "Local conversation",
                    "created_at": c.created.isoformat() if c.created else None,
                    "updated_at": c.updated.isoformat() if c.updated else None,
                    "message_count": len(c.messages),
                }
                for c in rows
            ]

    def create_conversation(self, user_id: int, *, conversation_id: str | None = None, title: str | None = None) -> dict[str, Any]:
        cid = conversation_id or f"local-{uuid.uuid4().hex[:16]}"
        if not re.match(r"^[!-~]{1,128}$", cid):
            raise HTTPException(400, "Invalid conversation identifier")
        now = datetime.now(timezone.utc)
        with SessionLocal() as db:
            existing = db.get(Conversation, cid)
            if existing is not None:
                if existing.user_id != user_id:
                    raise HTTPException(403, "Unauthorized conversation access")
                return {"id": existing.id, "title": existing.title or "Local conversation"}
            conv = Conversation(
                id=cid,
                user_id=user_id,
                title=(title or "Local conversation")[:120],
                mode="local_gateway",
                created=now,
                updated=now,
            )
            db.add(conv)
            db.commit()
            return {"id": cid, "title": conv.title}

    def get_conversation(self, user_id: int, conversation_id: str) -> dict[str, Any]:
        with SessionLocal() as db:
            conv = db.get(Conversation, conversation_id)
            if conv is None:
                raise HTTPException(404, "Conversation not found")
            if conv.user_id != user_id:
                raise HTTPException(403, "Unauthorized conversation access")
            msgs = sorted(conv.messages, key=lambda m: m.id or 0)
            return {
                "id": conv.id,
                "title": conv.title or "Local conversation",
                "mode": "local",
                "created_at": conv.created.isoformat() if conv.created else None,
                "updated_at": conv.updated.isoformat() if conv.updated else None,
                "messages": [
                    {
                        "id": m.id,
                        "role": m.role,
                        "content": m.content or "",
                        "timestamp": m.timestamp.isoformat() if m.timestamp else None,
                        "meta": m.references if isinstance(m.references, dict) else {},
                    }
                    for m in msgs
                ],
            }

    async def delete_conversation(self, user_id: int, conversation_id: str, *, actor_device_id: str | None = None) -> dict[str, Any]:
        with SessionLocal() as db:
            conv = db.get(Conversation, conversation_id)
            if conv is None:
                raise HTTPException(404, "Conversation not found")
            if conv.user_id != user_id:
                raise HTTPException(403, "Unauthorized conversation access")
            db.query(Message).filter(Message.conversation_id == conversation_id).delete()
            db.delete(conv)
            db.commit()
        self._session_images.pop(conversation_id, None)
        await self._broadcast_sync(
            user_id,
            conversation_id,
            {
                "action": "conversation_deleted",
                "conversation_id": conversation_id,
                "sender_device_id": actor_device_id,
                "asset_ids": [],
            },
            exclude_session_id=None,
        )
        return {"status": "deleted", "conversation_id": conversation_id}

    def subscribe_session(self, sess: DeviceSession, conversation_id: str) -> None:
        with SessionLocal() as db:
            conv = db.get(Conversation, conversation_id)
            if conv is not None and conv.user_id != sess.user_id:
                raise CapabilityError("unauthorized_conversation", "Conversation belongs to another user.")
        sess.subscribed_conversations.add(conversation_id)
        sess.active_conversation_id = conversation_id

    async def _broadcast_sync(
        self,
        user_id: int,
        conversation_id: str,
        payload: dict[str, Any],
        *,
        exclude_session_id: str | None,
    ) -> None:
        for peer in list(self._sessions.values()):
            if peer.closed or peer.user_id != user_id or peer.session_id == exclude_session_id:
                continue
            if peer.echo_probe_only:
                continue
            if conversation_id in peer.subscribed_conversations or "*" in peer.subscribed_conversations:
                await peer.send_json(_envelope("sync_event", payload, session=peer.session_id))

    async def broadcast_model_capabilities(self, caps: dict[str, Any] | None = None) -> dict[str, Any]:
        payload = caps or self.registry.capabilities_payload()
        for peer in list(self._sessions.values()):
            if peer.closed or peer.echo_probe_only:
                continue
            await peer.send_json(_envelope("model_capabilities", payload, session=peer.session_id))
        return payload

    # ------------------------------------------------------------------ Prompt Assembly
    def _build_prompt_messages(
        self,
        *,
        user_id: int,
        conversation_id: str,
        user_text: str,
        persona: str,
        mode: str,
        regenerate: bool = False,
    ) -> list[dict[str, str]]:
        persona_slug = persona.lower().replace(" ", "_")
        prompt_parts = [
            f"You are Eno, a warm, perceptive personal AI companion running privately on the user's Mac. Persona: {persona}. Mode: {mode}."
        ]
        persona_file = config.PROJECT_ROOT / "backend" / "core" / "prompts" / "personas" / f"{persona_slug}.txt"
        if re.fullmatch(r"[a-z0-9_]+", persona_slug) and persona_file.is_file():
            try:
                prompt_parts.append(persona_file.read_text(encoding="utf-8").strip()[:1200])
            except OSError:
                pass
        if mode.lower() == "academic":
            prompt_parts.append("Explain step by step, distinguish evidence from inference, and help the user learn clearly.")
        else:
            prompt_parts.append("Give natural, direct conversational replies in one to three sentences unless asked for detail. Omit bracketed [MOOD:...] or [NAME:...] tags.")

        prompt_parts.append("For a step-by-step plan use a numbered list. For requested tables, comparisons or charts use a Markdown pipe table with a header and divider. Keep units in column headers.")

        with SessionLocal() as db:
            memories = (
                db.query(Memory)
                .filter(Memory.user_id == user_id)
                .order_by(Memory.id.desc())
                .limit(6)
                .all()
            )
            if memories:
                facts = "; ".join(m.fact.strip() for m in memories if m.fact and m.fact.strip())
                if facts:
                    prompt_parts.append(f"Remembered user context: {facts[:600]}")

            conv = db.get(Conversation, conversation_id)
            history_pairs: list[tuple[str, str]] = []
            if conv is not None and conv.user_id == user_id:
                # Fetch only the rows that fit the context. One extra row
                # preserves the twelve preceding turns during regeneration.
                tail = (
                    db.query(Message)
                    .filter(Message.conversation_id == conversation_id)
                    .order_by(Message.id.desc()).limit(13).all()
                )
                if regenerate and tail and tail[0].role == "assistant":
                    db.delete(tail.pop(0))
                    db.commit()
                history_pairs = [
                    (row.role, row.content) for row in reversed(tail[:12])
                    if row.role in {"user", "assistant"} and row.content
                ]

        messages: list[dict[str, str]] = [{"role": "system", "content": "\n".join(prompt_parts)}]
        for role_name, content_text in history_pairs:
            messages.append({"role": role_name, "content": content_text})
        if not (messages and messages[-1]["role"] == "user" and messages[-1]["content"] == user_text):
            messages.append({"role": "user", "content": user_text})
        return messages

    def _persist_message(
        self,
        *,
        user_id: int,
        conversation_id: str,
        role: str,
        content: str,
        title_hint: str | None,
        meta: dict[str, Any],
    ) -> int:
        now = datetime.now(timezone.utc)
        with SessionLocal() as db:
            conv = db.get(Conversation, conversation_id)
            if conv is None:
                conv = Conversation(
                    id=conversation_id,
                    user_id=user_id,
                    title=(title_hint or "Local conversation")[:80],
                    mode="local_gateway",
                    created=now,
                    updated=now,
                )
                db.add(conv)
                db.flush()
            elif conv.user_id != user_id:
                raise HTTPException(403, "Unauthorized conversation access")
            else:
                conv.updated = now
                if (not conv.title or conv.title == "Local conversation") and title_hint:
                    conv.title = title_hint[:80]

            msg = Message(
                conversation_id=conversation_id,
                role=role,
                content=content,
                timestamp=now,
                references=meta,
            )
            db.add(msg)
            db.commit()
            db.refresh(msg)
            return int(msg.id)

    # ------------------------------------------------------------------ Active Request Admin & Cancellation
    def active_requests_snapshot(self) -> dict[str, Any]:
        items = [
            {
                "turn_id": t.turn_id,
                "conversation_id": t.conversation_id,
                "device_id": t.device_id,
                "model_id": t.model_id,
                "status": t.status,
                "elapsed_ms": round((time.monotonic() - t.started_at) * 1000),
            }
            for t in self._active_turns.values()
        ]
        queued = sum(1 for t in self._active_turns.values() if t.status == "queued")
        running = sum(1 for t in self._active_turns.values() if t.status in {"started", "loading_model"})
        return {
            "active_count": running,
            "queue_depth": queued,
            "max_concurrent": self.max_concurrent,
            "max_queue_size": self.max_queue_size,
            "requests": items,
            "sessions": [
                {
                    "session_id": s.session_id[:8],
                    "device_id": s.device_id,
                    "platform": s.platform,
                    "subscribed": list(s.subscribed_conversations),
                }
                for s in self._sessions.values()
                if not s.closed
            ],
        }

    async def cancel_turn(self, turn_id: str, *, reason: str = "user_cancel", notify_session: DeviceSession | None = None) -> bool:
        self._cancelled_turns[turn_id] = time.monotonic()
        while len(self._cancelled_turns) > 256:
            self._cancelled_turns.popitem(last=False)
        active = self._active_turns.get(turn_id)
        if active is not None:
            active.cancel_event.set()
        if notify_session is not None:
            await notify_session.send_json(
                _envelope("interrupt", {"reason": reason, "ack": True}, session=notify_session.session_id, turn=turn_id)
            )
            await notify_session.send_json(
                _envelope("state", {"state": "idle", "life_state": self.current_life_state(), "reason": "Interrupted"}, session=notify_session.session_id, turn=turn_id)
            )
        self.diagnostics.record("gateway", "generation.cancelled", request_id=turn_id, session_id=notify_session.session_id if notify_session else None)
        return active is not None

    # ------------------------------------------------------------------ Turn Execution
    async def submit_chat_turn(
        self,
        sess: DeviceSession,
        *,
        turn_id: str,
        text: str,
        conversation_id: str | None = None,
        model_id: str | None = None,
        persona: str = "Eno",
        mode: str = "Normal",
        attachments: list[str] | None = None,
        want_audio: bool = False,
        generate_image: bool = False,
        regenerate: bool = False,
    ) -> None:
        if turn_id in self._cancelled_turns:
            return
        dedup_key = f"{sess.user_id}:{turn_id}"
        if dedup_key in self._completed_turns:
            prev = self._completed_turns[dedup_key]
            await sess.send_json(_envelope("turn_status", prev, session=sess.session_id, turn=turn_id))
            return

        if len(self._active_turns) >= self.max_queue_size + self.max_concurrent:
            await sess.send_json(
                _envelope(
                    "error",
                    {
                        "code": "queue_full",
                        "message": "Mac local inference queue is full. Wait for active requests to finish or cancel one.",
                        "retryable": True,
                        "related_id": turn_id,
                    },
                    session=sess.session_id,
                    turn=turn_id,
                )
            )
            return

        cid = conversation_id or f"local-{sess.device_id[:12]}"
        with SessionLocal() as db:
            existing = db.get(Conversation, cid)
            if existing is not None and existing.user_id != sess.user_id:
                await sess.send_json(
                    _envelope(
                        "error",
                        {
                            "code": "unauthorized_conversation",
                            "message": "Conversation belongs to another user.",
                            "retryable": False,
                            "related_id": turn_id,
                        },
                        session=sess.session_id,
                        turn=turn_id,
                    )
                )
                return

        sess.subscribed_conversations.add(cid)
        sess.active_conversation_id = cid
        chosen_desc = self.registry.get_descriptor(model_id)
        chosen_model = chosen_desc["id"] if chosen_desc else (model_id or self.registry._active_llm)

        active = ActiveTurn(
            turn_id=turn_id,
            conversation_id=cid,
            device_id=sess.device_id,
            user_id=sess.user_id,
            model_id=chosen_model,
            started_at=time.monotonic(),
            session_id=sess.session_id,
        )
        self._active_turns[turn_id] = active

        await sess.send_json(
            _envelope(
                "turn_status",
                {"status": "accepted", "conversation_id": cid, "model_id": chosen_model},
                session=sess.session_id,
                turn=turn_id,
            )
        )
        if self._semaphore.locked():
            qpos = sum(1 for t in self._active_turns.values() if t.status == "queued")
            await sess.send_json(
                _envelope(
                    "turn_status",
                    {"status": "queued", "conversation_id": cid, "model_id": chosen_model, "queue_position": max(1, qpos)},
                    session=sess.session_id,
                    turn=turn_id,
                )
            )

        task = asyncio.create_task(
            self._execute_turn(
                sess,
                active,
                text=text,
                persona=persona,
                mode=mode,
                attachments=attachments or [],
                want_audio=want_audio,
                generate_image=generate_image,
                regenerate=regenerate,
            )
        )
        active.task = task

    async def _execute_turn(
        self,
        sess: DeviceSession,
        active: ActiveTurn,
        *,
        text: str,
        persona: str,
        mode: str,
        attachments: list[str],
        want_audio: bool,
        generate_image: bool,
        regenerate: bool,
    ) -> None:
        turn_id = active.turn_id
        cid = active.conversation_id
        t0 = time.perf_counter()
        self.diagnostics.record(
            "gateway",
            "inference.accepted",
            request_id=turn_id,
            session_id=sess.session_id,
            model_id=active.model_id,
        )
        try:
            async with self._semaphore:
                if active.cancel_event.is_set() or sess.closed:
                    await self._finish_cancelled(sess, active, partial_text="")
                    return

                active.status = "started"
                await sess.send_json(
                    _envelope("state", {"state": "thinking", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id)
                )
                await sess.send_json(
                    _envelope("turn_status", {"status": "started", "conversation_id": cid, "model_id": active.model_id}, session=sess.session_id, turn=turn_id)
                )

                # Resolve and verify any private attachments before persisting/executing.
                image_paths: list[Path] = []
                for aid in attachments:
                    try:
                        _, path = self.assets.resolve_for_user(aid, sess.user_id, conversation_id=cid)
                        image_paths.append(path)
                    except HTTPException as exc:
                        raise CapabilityError("invalid_attachment", str(exc.detail)) from exc

                prompt_text = text.strip() or "Describe what you see in this image."
                if not regenerate:
                    self._persist_message(
                        user_id=sess.user_id,
                        conversation_id=cid,
                        role="user",
                        content=prompt_text,
                        title_hint=prompt_text,
                        meta={
                            "provider": "local",
                            "model_id": active.model_id,
                            "request_id": turn_id,
                            "device_id": sess.device_id,
                            "attachments": attachments,
                            "status": "completed",
                        },
                    )
                    await self._broadcast_sync(
                        sess.user_id,
                        cid,
                        {
                            "action": "message_created",
                            "conversation_id": cid,
                            "request_id": turn_id,
                            "role": "user",
                            "text": prompt_text,
                            "model_id": active.model_id,
                            "sender_device_id": sess.device_id,
                            "asset_ids": attachments,
                        },
                        exclude_session_id=sess.session_id,
                    )

                # Pathway 1: Local Image Generation
                if generate_image:
                    def on_progress(p: float, step: int, total: int):
                        if not sess.closed and not active.cancel_event.is_set():
                            asyncio.run_coroutine_threadsafe(
                                sess.send_json(
                                    _envelope(
                                        "image_progress",
                                        {"progress": max(0.0, min(1.0, p)), "step": step, "total_steps": total},
                                        session=sess.session_id,
                                        turn=turn_id,
                                    )
                                ),
                                loop,
                            )

                    loop = asyncio.get_running_loop()
                    img_bytes, mime, width, height = await self.registry.generate_image(
                        active.model_id,
                        prompt_text,
                        progress_cb=on_progress,
                        cancel_event=active.cancel_event,
                    )
                    if active.cancel_event.is_set():
                        await self._finish_cancelled(sess, active, partial_text="")
                        return
                    saved = self.assets.save_generated_image(
                        user_id=sess.user_id,
                        conversation_id=cid,
                        data=img_bytes,
                        mime=mime,
                        width=width,
                        height=height,
                    )
                    caption = f"Generated image ({width}×{height})"
                    msg_id = self._persist_message(
                        user_id=sess.user_id,
                        conversation_id=cid,
                        role="assistant",
                        content=caption,
                        title_hint=None,
                        meta={
                            "provider": "local",
                            "model_id": active.model_id,
                            "request_id": turn_id,
                            "status": "completed",
                            "generated_assets": [saved["asset_id"]],
                        },
                    )
                    await sess.send_json(
                        _envelope(
                            "image_completed",
                            {"asset_id": saved["asset_id"], "mime": mime, "width": width, "height": height},
                            session=sess.session_id,
                            turn=turn_id,
                        )
                    )
                    elapsed_ms = round((time.perf_counter() - t0) * 1000)
                    done_payload = {
                        "status": "completed",
                        "conversation_id": cid,
                        "model_id": active.model_id,
                        "message_id": msg_id,
                        "elapsed_ms": elapsed_ms,
                    }
                    self._record_completed(sess.user_id, turn_id, done_payload)
                    await sess.send_json(_envelope("turn_status", done_payload, session=sess.session_id, turn=turn_id))
                    await sess.send_json(_envelope("state", {"state": "idle", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id))
                    await self._broadcast_sync(
                        sess.user_id,
                        cid,
                        {
                            "action": "completed",
                            "conversation_id": cid,
                            "request_id": turn_id,
                            "role": "assistant",
                            "text": caption,
                            "model_id": active.model_id,
                            "sender_device_id": sess.device_id,
                            "asset_ids": [saved["asset_id"]],
                        },
                        exclude_session_id=sess.session_id,
                    )
                    return

                # Pathway 2: Agentic Device Tools (Camera, Apple Calendar/Reminders, Apple Health) + Streaming Reply
                tool_facts: list[str] = []

                if attachments:
                    self._session_images[cid] = list(attachments[-2:])
                    while len(self._session_images) > 64:
                        self._session_images.popitem(last=False)

                # 2a. Agentic Camera Tool (`take_photo`)
                if not image_paths and _wants_live_camera(prompt_text):
                    caps_now = self.registry.capabilities_payload()
                    if not caps_now.get("vision_available"):
                        raise CapabilityError(
                            "unsupported_modality",
                            f"Selected local model '{active.model_id}' supports text only, and no local vision-language model (mlx-vlm) is installed on this Mac. Local Mode never uploads photos to cloud APIs.",
                        )
                    if "camera_jpeg" in sess.capabilities:
                        await sess.send_json(
                            _envelope("state", {"state": "looking", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id)
                        )
                        cam_res = await self.request_device_tool(
                            sess,
                            active,
                            name="take_photo",
                            arguments={"purpose": prompt_text[:500]},
                            timeout_s=90.0,
                        )
                        if active.cancel_event.is_set() or sess.closed:
                            await self._finish_cancelled(sess, active, partial_text="")
                            return
                        await sess.send_json(
                            _envelope("state", {"state": "thinking", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id)
                        )
                        if cam_res.get("status") == "ok" and isinstance(cam_res.get("result"), dict) and "image" in cam_res["result"]:
                            raw_img = base64.b64decode(cam_res["result"]["image"]["data_base64"])
                            saved_cam = await asyncio.to_thread(
                                self.assets.save_image_upload,
                                user_id=sess.user_id,
                                conversation_id=cid,
                                filename="camera.jpg",
                                raw_bytes=raw_img,
                            )
                            _, cam_path = self.assets.resolve_for_user(saved_cam["asset_id"], sess.user_id, conversation_id=cid)
                            image_paths.append(cam_path)
                            self._session_images[cid] = [saved_cam["asset_id"]]
                        else:
                            tool_facts.append(
                                "[CAMERA TOOL RESULT]: The user cancelled or closed the camera sheet on their phone without sending a photo. Acknowledge politely without guessing visual contents."
                            )

                # Reuse session visual context for follow-up questions in the same conversation when vision is available
                if not image_paths and cid in self._session_images and self.registry.capabilities_payload().get("vision_available"):
                    for prev_aid in self._session_images[cid]:
                        try:
                            _, prev_path = self.assets.resolve_for_user(prev_aid, sess.user_id, conversation_id=cid)
                            image_paths.append(prev_path)
                        except HTTPException:
                            continue

                has_phone_summary = "Summary from my iPhone (data only):" in prompt_text

                # 2b. Agentic Apple Calendar & Reminders Tool (`manage_planner`)
                planner_op = None if has_phone_summary else _detect_planner_intent(prompt_text)
                if planner_op is not None:
                    if "calendar_planner" in sess.capabilities:
                        if planner_op == "manage":
                            cmd_payload = await self._extract_planner_command_json(
                                active.model_id,
                                prompt_text,
                                cancel_event=active.cancel_event,
                            )
                            timeout_planner = 90.0
                        else:
                            cmd_payload = prompt_text[:500]
                            timeout_planner = 25.0

                        if active.cancel_event.is_set() or sess.closed:
                            await self._finish_cancelled(sess, active, partial_text="")
                            return

                        plan_res = await self.request_device_tool(
                            sess,
                            active,
                            name="manage_planner",
                            arguments={"command": cmd_payload, "operation": planner_op},
                            timeout_s=timeout_planner,
                        )
                        if active.cancel_event.is_set() or sess.closed:
                            await self._finish_cancelled(sess, active, partial_text="")
                            return
                        p_status = plan_res.get("status")
                        p_summary = (
                            str(plan_res.get("result", {}).get("summary") or "").strip()
                            if isinstance(plan_res.get("result"), dict)
                            else ""
                        )
                        self.diagnostics.record(
                            "gateway",
                            "tool.manage_planner",
                            request_id=turn_id,
                            session_id=sess.session_id,
                            extra={"operation": planner_op, "status": p_status},
                        )
                        if p_status == "ok" and p_summary:
                            tool_facts.append(
                                f"[VERIFIED IPHONE APPLE CALENDAR & REMINDERS RESULT]:\n{p_summary}\n"
                                "CRITICAL INSTRUCTION: Base your response STRICTLY on this verified iPhone result. "
                                "If it says 'Saved ...' or 'Deleted ...' or 'Moved ...' or 'Renamed ...', confirm that exact title and time clearly. "
                                "If it says Cancelled, access not enabled, or could not find, explain that honestly and NEVER falsely claim the calendar was modified."
                            )
                        else:
                            tool_facts.append(
                                "[APPLE CALENDAR TOOL ERROR]: The iPhone calendar bridge did not complete the request. "
                                "Tell the user honestly that the calendar action could not be completed and suggest checking Calendar Full Access in iPhone Settings → Privacy & Security → Calendars → ENO AI."
                            )
                    else:
                        tool_facts.append(
                            "[APPLE CALENDAR TOOL UNAVAILABLE]: This connected device has not advertised iPhone Calendar / EventKit support. "
                            "NEVER claim that you added, edited, deleted, or read any Apple Calendar event or reminder. "
                            "Tell the user honestly to install the latest ENO AI build on their iPhone and allow Calendar Full Access."
                        )

                # 2c. Agentic Apple Health Tool (`read_health`)
                health_scope = None if has_phone_summary else _detect_health_scope(prompt_text)
                if health_scope is not None:
                    if "apple_health" in sess.capabilities:
                        h_res = await self.request_device_tool(
                            sess,
                            active,
                            name="read_health",
                            arguments={"query": prompt_text[:500], "scope": health_scope},
                            timeout_s=20.0,
                        )
                        if active.cancel_event.is_set() or sess.closed:
                            await self._finish_cancelled(sess, active, partial_text="")
                            return
                        h_status = h_res.get("status")
                        h_summary = (
                            str(h_res.get("result", {}).get("summary") or "").strip()
                            if isinstance(h_res.get("result"), dict)
                            else ""
                        )
                        self.diagnostics.record(
                            "gateway",
                            "tool.read_health",
                            request_id=turn_id,
                            session_id=sess.session_id,
                            extra={"scope": health_scope, "status": h_status},
                        )
                        if h_status == "ok" and h_summary:
                            tool_facts.append(
                                f"[VERIFIED IPHONE APPLE HEALTH DATA]:\n{h_summary}\n"
                                "CRITICAL INSTRUCTION: Cite ONLY these exact Apple Health numbers from the user's iPhone; never invent step counts, workouts, or nutrition values."
                            )
                        else:
                            tool_facts.append(
                                "[APPLE HEALTH TOOL ERROR]: Could not read Apple Health on iPhone right now. Tell the user to unlock their iPhone and check Fitness / Apple Health access in ENO AI."
                            )
                    else:
                        tool_facts.append(
                            "[APPLE HEALTH TOOL UNAVAILABLE]: This device session does not provide Apple Health data. Never invent personal step or workout readings."
                        )

                # Reset generation stopwatch after user-interactive phone tools finish so TTFT reflects MLX inference.
                if tool_facts or image_paths:
                    t0 = time.perf_counter()

                messages = self._build_prompt_messages(
                    user_id=sess.user_id,
                    conversation_id=cid,
                    user_text=prompt_text,
                    persona=persona,
                    mode=mode,
                    regenerate=regenerate,
                )
                if tool_facts and messages and messages[0]["role"] == "system":
                    messages[0]["content"] = messages[0]["content"] + "\n\n" + "\n\n".join(tool_facts)

                tts_queue: asyncio.Queue[str | None] = asyncio.Queue()
                tts_task: asyncio.Task[None] | None = None
                if want_audio:
                    tts_task = asyncio.create_task(self._stream_tts_worker(sess, active, tts_queue))

                seq = 0
                assembled: list[str] = []
                sentence_buf = ""
                ttft_ms: int | None = None
                token_chunks = 0

                stream_iter = (
                    self.registry.stream_vision(active.model_id, messages, image_paths, cancel_event=active.cancel_event)
                    if image_paths
                    else self.registry.stream_text(active.model_id, messages, cancel_event=active.cancel_event)
                )

                try:
                    async for delta in stream_iter:
                        if active.cancel_event.is_set() or sess.closed:
                            break
                        clean_delta = _STATE_TAG_RE.sub("", delta)
                        if not clean_delta:
                            continue
                        if ttft_ms is None:
                            ttft_ms = max(1, round((time.perf_counter() - t0) * 1000))
                            if not want_audio:
                                await sess.send_json(
                                    _envelope("state", {"state": "speaking", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id)
                                )
                        assembled.append(clean_delta)
                        token_chunks += 1
                        await sess.send_json(
                            _envelope(
                                "assistant_text_delta",
                                {"text": clean_delta, "seq": seq, "final": False},
                                session=sess.session_id,
                                turn=turn_id,
                            )
                        )
                        await self._broadcast_sync(
                            sess.user_id,
                            cid,
                            {
                                "action": "delta",
                                "conversation_id": cid,
                                "request_id": turn_id,
                                "role": "assistant",
                                "text": clean_delta,
                                "seq": seq,
                                "model_id": active.model_id,
                                "sender_device_id": sess.device_id,
                                "asset_ids": [],
                            },
                            exclude_session_id=sess.session_id,
                        )
                        seq += 1

                        if want_audio:
                            sentence_buf += clean_delta
                            while True:
                                match = re.search(r"(?<=[.!?])\s+", sentence_buf)
                                if not match:
                                    break
                                ready_sentence = sentence_buf[: match.start() + 1].strip()
                                sentence_buf = sentence_buf[match.end() :]
                                if ready_sentence:
                                    await tts_queue.put(ready_sentence)
                finally:
                    if want_audio:
                        if not active.cancel_event.is_set() and sentence_buf.strip():
                            await tts_queue.put(sentence_buf.strip())
                        await tts_queue.put(None)
                        if tts_task is not None:
                            await asyncio.gather(tts_task, return_exceptions=True)

                full_reply = "".join(assembled).strip()
                if active.cancel_event.is_set():
                    await self._finish_cancelled(sess, active, partial_text=full_reply)
                    return

                await sess.send_json(
                    _envelope(
                        "assistant_text_delta",
                        {"text": "", "seq": seq, "final": True},
                        session=sess.session_id,
                        turn=turn_id,
                    )
                )

                elapsed_s = max(0.001, time.perf_counter() - t0)
                elapsed_ms = round(elapsed_s * 1000)
                approx_words = max(1, len(full_reply.split()))
                tps = round((max(token_chunks, approx_words)) / elapsed_s, 1)

                msg_id = self._persist_message(
                    user_id=sess.user_id,
                    conversation_id=cid,
                    role="assistant",
                    content=full_reply or "(empty response)",
                    title_hint=None,
                    meta={
                        "provider": "local",
                        "model_id": active.model_id,
                        "request_id": turn_id,
                        "ttft_ms": ttft_ms,
                        "elapsed_ms": elapsed_ms,
                        "tokens_per_sec": tps,
                        "status": "completed",
                    },
                )
                done_payload = {
                    "status": "completed",
                    "conversation_id": cid,
                    "model_id": active.model_id,
                    "message_id": msg_id,
                    "ttft_ms": ttft_ms or elapsed_ms,
                    "elapsed_ms": elapsed_ms,
                    "tokens_per_sec": tps,
                }
                self._record_completed(sess.user_id, turn_id, done_payload)
                await sess.send_json(_envelope("turn_status", done_payload, session=sess.session_id, turn=turn_id))
                await sess.send_json(_envelope("state", {"state": "idle", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id))
                await self._broadcast_sync(
                    sess.user_id,
                    cid,
                    {
                        "action": "completed",
                        "conversation_id": cid,
                        "request_id": turn_id,
                        "role": "assistant",
                        "text": full_reply,
                        "model_id": active.model_id,
                        "sender_device_id": sess.device_id,
                        "asset_ids": [],
                    },
                    exclude_session_id=sess.session_id,
                )
                self.diagnostics.record(
                    "gateway",
                    "inference.completed",
                    request_id=turn_id,
                    session_id=sess.session_id,
                    model_id=active.model_id,
                    duration_ms=elapsed_ms,
                    extra={"ttft_ms": ttft_ms, "tps": tps},
                )
        except CapabilityError as cap:
            self.diagnostics.record(
                "gateway",
                "inference.capability_error",
                level="WARN",
                request_id=turn_id,
                session_id=sess.session_id,
                model_id=active.model_id,
                error_code=cap.code,
            )
            await sess.send_json(
                _envelope(
                    "error",
                    {"code": cap.code, "message": cap.message, "retryable": False, "related_id": turn_id},
                    session=sess.session_id,
                    turn=turn_id,
                )
            )
            await sess.send_json(_envelope("state", {"state": "idle", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id))
        except Exception as exc:
            self.diagnostics.record(
                "gateway",
                "inference.runtime_error",
                level="ERROR",
                request_id=turn_id,
                session_id=sess.session_id,
                model_id=active.model_id,
                error_code=type(exc).__name__,
            )
            await sess.send_json(
                _envelope(
                    "error",
                    {
                        "code": "local_inference_error",
                        "message": "Local model execution failed on your Mac. Check Mac server diagnostics.",
                        "retryable": True,
                        "related_id": turn_id,
                    },
                    session=sess.session_id,
                    turn=turn_id,
                )
            )
            await sess.send_json(_envelope("state", {"state": "idle", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id))
        finally:
            self._active_turns.pop(turn_id, None)

    async def _stream_tts_worker(
        self,
        sess: DeviceSession,
        active: ActiveTurn,
        sentence_queue: asyncio.Queue[str | None],
    ) -> None:
        stream_id: int | None = None
        seq = 0
        frame_bytes = 960  # 20 ms at 24 kHz mono PCM16 (480 samples * 2 bytes)
        try:
            while True:
                item = await sentence_queue.get()
                if item is None or active.cancel_event.is_set() or sess.closed:
                    break
                async for pcm_block in self.registry.synthesize_pcm24k(item, cancel_event=active.cancel_event):
                    if active.cancel_event.is_set() or sess.closed:
                        break
                    if stream_id is None:
                        stream_id = self.next_stream_id()
                        await sess.send_json(
                            _envelope("state", {"state": "speaking", "life_state": self.current_life_state()}, session=sess.session_id, turn=active.turn_id)
                        )
                        await sess.send_json(
                            _envelope(
                                "audio_start",
                                {
                                    "stream_id": stream_id,
                                    "encoding": "pcm_s16le",
                                    "sample_rate_hz": 24000,
                                    "channels": 1,
                                    "frame_ms": 20,
                                },
                                session=sess.session_id,
                                turn=active.turn_id,
                            )
                        )
                    for offset in range(0, len(pcm_block), frame_bytes):
                        if active.cancel_event.is_set() or sess.closed:
                            break
                        piece = pcm_block[offset : offset + frame_bytes]
                        if len(piece) % 2:
                            piece = piece + b"\x00"
                        await sess.send_bytes(pack_audio(stream_id, seq, piece, "server"))
                        seq += 1
        except Exception as exc:
            self.diagnostics.record(
                "tts",
                "tts.failed",
                level="WARN",
                request_id=active.turn_id,
                session_id=sess.session_id,
                error_code=type(exc).__name__,
            )
            if stream_id is not None and not sess.closed:
                await sess.send_json(
                    _envelope(
                        "audio_end",
                        {"stream_id": stream_id, "final_seq": seq - 1, "reason": "error"},
                        session=sess.session_id,
                        turn=active.turn_id,
                    )
                )
                return
        if stream_id is not None and not sess.closed:
            reason = "cancelled" if active.cancel_event.is_set() else "complete"
            await sess.send_json(
                _envelope(
                    "audio_end",
                    {"stream_id": stream_id, "final_seq": seq - 1, "reason": reason},
                    session=sess.session_id,
                    turn=active.turn_id,
                )
            )

    async def _finish_cancelled(self, sess: DeviceSession, active: ActiveTurn, *, partial_text: str) -> None:
        if partial_text:
            self._persist_message(
                user_id=active.user_id,
                conversation_id=active.conversation_id,
                role="assistant",
                content=partial_text,
                title_hint=None,
                meta={
                    "provider": "local",
                    "model_id": active.model_id,
                    "request_id": active.turn_id,
                    "status": "cancelled",
                },
            )
        if not sess.closed:
            await sess.send_json(
                _envelope(
                    "turn_status",
                    {"status": "cancelled", "conversation_id": active.conversation_id, "model_id": active.model_id},
                    session=sess.session_id,
                    turn=active.turn_id,
                )
            )
            await sess.send_json(
                _envelope("state", {"state": "idle", "life_state": self.current_life_state()}, session=sess.session_id, turn=active.turn_id)
            )
        await self._broadcast_sync(
            active.user_id,
            active.conversation_id,
            {
                "action": "cancelled",
                "conversation_id": active.conversation_id,
                "request_id": active.turn_id,
                "role": "assistant",
                "text": partial_text,
                "model_id": active.model_id,
                "sender_device_id": active.device_id,
                "asset_ids": [],
            },
            exclude_session_id=sess.session_id,
        )

    def _record_completed(self, user_id: int, turn_id: str, status_payload: dict[str, Any]) -> None:
        self._completed_turns[f"{user_id}:{turn_id}"] = status_payload
        while len(self._completed_turns) > 256:
            self._completed_turns.popitem(last=False)

    # ------------------------------------------------------------------ Uplink Voice Stream (16 kHz PCM16)
    async def handle_audio_start(self, sess: DeviceSession, *, turn_id: str, stream_id: int) -> None:
        if stream_id in sess.used_streams or sess.active_uplink_stream is not None:
            await sess.send_json(
                _envelope(
                    "error",
                    {"code": "invalid_audio_stream", "message": "Stream ID reused or uplink already active.", "retryable": False, "related_id": turn_id},
                    session=sess.session_id,
                    turn=turn_id,
                )
            )
            return
        sess.used_streams.add(stream_id)
        sess.active_uplink_stream = stream_id
        sess.active_uplink_turn = turn_id
        sess.expected_uplink_seq = 0
        sess.uplink_pcm.clear()
        await sess.send_json(
            _envelope("state", {"state": "listening", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id)
        )

    async def handle_audio_chunk(self, sess: DeviceSession, *, stream_id: int, seq: int, pcm: bytes) -> None:
        if sess.active_uplink_stream != stream_id:
            if sess.echo_probe_only and sess.active_uplink_stream is None:
                await sess.send_bytes(pack_audio(stream_id, seq, pcm, "client"))
                return
            return
        if seq != sess.expected_uplink_seq:
            turn_id = sess.active_uplink_turn
            sess.active_uplink_stream = None
            sess.uplink_pcm.clear()
            await sess.send_json(
                _envelope(
                    "error",
                    {"code": "audio_sequence_mismatch", "message": "Out-of-order PCM frame.", "retryable": True, "related_id": turn_id},
                    session=sess.session_id,
                    turn=turn_id,
                )
            )
            return
        if len(sess.uplink_pcm) + len(pcm) > 90 * 32000:  # 90 seconds at 16 kHz PCM16
            turn_id = sess.active_uplink_turn
            sess.active_uplink_stream = None
            sess.uplink_pcm.clear()
            await sess.send_json(
                _envelope(
                    "error",
                    {"code": "audio_backpressure", "message": "Voice recording exceeded 90-second buffer limit.", "retryable": True, "related_id": turn_id},
                    session=sess.session_id,
                    turn=turn_id,
                )
            )
            return
        sess.uplink_pcm.extend(pcm)
        sess.expected_uplink_seq += 1

    async def handle_audio_end(self, sess: DeviceSession, *, turn_id: str, stream_id: int, reason: str) -> None:
        if sess.active_uplink_stream != stream_id:
            return
        pcm_bytes = bytes(sess.uplink_pcm)
        sess.active_uplink_stream = None
        sess.active_uplink_turn = None
        sess.uplink_pcm.clear()

        if reason != "complete" or turn_id in self._cancelled_turns or not pcm_bytes:
            await sess.send_json(
                _envelope("state", {"state": "idle", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id)
            )
            return

        await sess.send_json(
            _envelope("state", {"state": "thinking", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id)
        )
        t_stt = time.perf_counter()
        pcm_duration_ms = round((len(pcm_bytes) / 32000.0) * 1000, 1)
        try:
            transcript = await self.registry.transcribe_pcm16(pcm_bytes, sample_rate=16000)
        except Exception as exc:
            stt_ms = round((time.perf_counter() - t_stt) * 1000, 1)
            self.diagnostics.record(
                "stt",
                "transcription.failed",
                level="ERROR",
                request_id=turn_id,
                session_id=sess.session_id,
                model_id=self.registry._active_stt,
                duration_ms=stt_ms,
                error_code=type(exc).__name__,
                extra={"pcm_ms": pcm_duration_ms},
            )
            await sess.send_json(
                _envelope(
                    "error",
                    {
                        "code": "stt_failed",
                        "message": "Speech recognition failed on your Mac. Restart the backend in Eno Server and try again.",
                        "retryable": True,
                        "related_id": turn_id,
                    },
                    session=sess.session_id,
                    turn=turn_id,
                )
            )
            await sess.send_json(
                _envelope("state", {"state": "idle", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id)
            )
            return

        stt_ms = round((time.perf_counter() - t_stt) * 1000, 1)
        self.diagnostics.record(
            "stt",
            "transcription.completed",
            request_id=turn_id,
            session_id=sess.session_id,
            model_id=self.registry._active_stt,
            duration_ms=stt_ms,
            extra={"has_speech": bool(transcript), "pcm_ms": pcm_duration_ms},
        )
        await sess.send_json(
            _envelope("transcript", {"text": transcript, "final": True}, session=sess.session_id, turn=turn_id)
        )
        if not transcript.strip():
            await sess.send_json(
                _envelope("toast", {"message": "No clear speech heard. Try speaking again.", "level": "info"}, session=sess.session_id)
            )
            await sess.send_json(
                _envelope("state", {"state": "idle", "life_state": self.current_life_state()}, session=sess.session_id, turn=turn_id)
            )
            return

        # iPhones advertising both phone tools dispatch the final transcript
        # through their ordinary request router. Only ordinary chat comes back.
        if sess.platform == "ios" and {"apple_health", "calendar_planner"}.issubset(sess.capabilities):
            return

        await self.submit_chat_turn(
            sess,
            turn_id=turn_id,
            text=transcript,
            conversation_id=sess.active_conversation_id or f"local-{sess.device_id[:12]}",
            want_audio=True,
        )
