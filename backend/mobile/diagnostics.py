"""Sanitized structured runtime diagnostics with bounded memory and disk retention."""
from __future__ import annotations

from collections import deque
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import threading
from typing import Any

_BEARER_RE = re.compile(r"(?i)\b(?:bearer\s+)[A-Za-z0-9\-._~+/]+=*")
_JWT_RE = re.compile(r"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b")
_SECRET_KEYS = {"token", "access_token", "pairing_token", "key", "api_key", "authorization", "prompt", "text", "transcript", "data_base64"}


def sanitize_value(value: Any) -> Any:
    if isinstance(value, str):
        cleaned = _BEARER_RE.sub("Bearer [REDACTED]", value)
        cleaned = _JWT_RE.sub("[REDACTED_JWT]", cleaned)
        return cleaned[:300]
    if isinstance(value, dict):
        return {
            str(k): "[REDACTED]" if str(k).lower() in _SECRET_KEYS else sanitize_value(v)
            for k, v in value.items()
        }
    if isinstance(value, (list, tuple)):
        return [sanitize_value(item) for item in value[:20]]
    return value


def session_ref(session_id: str | None) -> str | None:
    if not session_id:
        return None
    return hashlib.sha256(session_id.encode("utf-8")).hexdigest()[:10]


class DiagnosticLog:
    """Thread-safe sanitized diagnostic ring buffer + bounded rotating JSONL log."""

    def __init__(self, state_dir: Path | None = None, *, max_entries: int = 400, max_file_bytes: int = 524288):
        self._entries: deque[dict[str, Any]] = deque(maxlen=max_entries)
        self._lock = threading.Lock()
        self._max_file_bytes = max_file_bytes
        self._log_path: Path | None = None
        if state_dir is not None:
            state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
            self._log_path = state_dir / "diagnostics.jsonl"

    def record(
        self,
        component: str,
        event: str,
        *,
        level: str = "INFO",
        request_id: str | None = None,
        session_id: str | None = None,
        mode: str = "local",
        model_id: str | None = None,
        duration_ms: float | int | None = None,
        error_code: str | None = None,
        extra: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        entry: dict[str, Any] = {
            "ts": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
            "level": level.upper(),
            "component": sanitize_value(component),
            "event": sanitize_value(event),
            "mode": "local" if mode == "local" else "cloud",
        }
        if request_id:
            entry["request_id"] = sanitize_value(request_id)
        ref = session_ref(session_id)
        if ref:
            entry["session_ref"] = ref
        if model_id:
            entry["model_id"] = sanitize_value(model_id)
        if duration_ms is not None:
            entry["duration_ms"] = round(float(duration_ms), 1)
        if error_code:
            entry["error_code"] = sanitize_value(error_code)
        if extra:
            entry["meta"] = sanitize_value(extra)

        with self._lock:
            self._entries.append(entry)
            if self._log_path is not None:
                self._append_disk(entry)
        return entry

    def _append_disk(self, entry: dict[str, Any]) -> None:
        assert self._log_path is not None
        try:
            if self._log_path.exists() and self._log_path.stat().st_size >= self._max_file_bytes:
                rotated = self._log_path.with_suffix(".jsonl.1")
                self._log_path.replace(rotated)
            fd = os.open(self._log_path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            with os.fdopen(fd, "a", encoding="utf-8") as handle:
                handle.write(json.dumps(entry, separators=(",", ":")) + "\n")
        except OSError:
            pass

    def recent(self, limit: int = 80) -> list[dict[str, Any]]:
        capped = max(1, min(limit, 400))
        with self._lock:
            items = list(self._entries)
        return items[-capped:]
