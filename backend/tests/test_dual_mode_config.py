"""Tests for dual-mode (local MLX + cloud OpenAI-compatible) configuration and registry."""
from __future__ import annotations

import asyncio
import json
from pathlib import Path

from backend.core import config
from backend.mobile.models_registry import LocalModelRegistry
from backend.services.llm_service import llm_service


def test_eno_models_dir_discovers_custom_local_models(tmp_path: Path, monkeypatch):
    model_dir = tmp_path / "custom-demo-4bit"
    model_dir.mkdir()
    (model_dir / "config.json").write_text(json.dumps({"model_type": "qwen2", "max_position_embeddings": 8192}))
    (model_dir / "model.safetensors").write_bytes(b"\x00" * (2 * 1024 * 1024))

    monkeypatch.setenv("ENO_MODELS_DIR", str(tmp_path))
    registry = LocalModelRegistry(state_dir=tmp_path / "state")
    ids = {m["id"] for m in registry.refresh()}
    assert "custom-demo-4bit" in ids


def test_cloud_openai_mode_registers_and_streams_remote_model(tmp_path: Path, monkeypatch):
    monkeypatch.setattr(config, "LLM_BACKEND", "openai")
    monkeypatch.setattr(config, "LLM_BASE_URL", "https://api.example.com/v1")
    monkeypatch.setattr(config, "LLM_MODEL_STANDARD", "demo-cloud-model")
    monkeypatch.setattr(config, "LLM_MODEL_BRO", "demo-cloud-model")

    async def fake_stream_openai(messages, max_tokens, temp, model_type):
        yield "Hello "
        yield "from cloud"

    monkeypatch.setattr(llm_service, "_stream_openai", fake_stream_openai)

    registry = LocalModelRegistry(state_dir=tmp_path / "state")
    caps = registry.capabilities_payload()
    cloud_descs = [m for m in caps["models"] if m["id"] == "demo-cloud-model"]
    assert len(cloud_descs) == 1
    assert cloud_descs[0]["runtime"] == "openai-compatible"
    assert cloud_descs[0]["available"] is True

    async def run_stream():
        await registry.select_model("demo-cloud-model", warm=True)
        chunks = []
        async for piece in registry.stream_text("demo-cloud-model", [{"role": "user", "content": "hi"}]):
            chunks.append(piece)
        return "".join(chunks)

    assert asyncio.run(run_stream()) == "Hello from cloud"
