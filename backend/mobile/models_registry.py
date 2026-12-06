"""Dynamic local model capability registry and Apple Silicon MLX runtime adapters."""
from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator, Callable
import importlib.util
import json
import os
from pathlib import Path
import re
import threading
import time
from typing import Any

import numpy as np

from backend.core import config
from backend.services.llm_service import (
    STOP_PATTERNS,
    _DISCARD_TAIL_PREFIXES,
    _ThinkStripper,
    _split_trailing_stop_prefix,
    llm_service,
    strip_leaked_template_tags,
)
from backend.services.voice_service import clean_text_for_tts, split_into_sentence_chunks, voice_service


class CapabilityError(Exception):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


_VLM_TYPES = {
    "qwen2_vl",
    "qwen2_5_vl",
    "gemma3",
    "gemma4",
    "llava",
    "llava_next",
    "paligemma",
    "pixtral",
    "idefics2",
    "idefics3",
    "florence2",
    "lfm3_omni",
}
_LLM_TYPES = {"gemma", "gemma2", "qwen2", "qwen3", "llama", "mistral", "phi3", "deepseek_v2", "deepseek_v3"}


def _module_available(name: str) -> bool:
    try:
        return importlib.util.find_spec(name) is not None
    except Exception:
        return False


def _weights_mb(directory: Path) -> int:
    if not directory.is_dir():
        return 0
    total = 0
    for child in directory.iterdir():
        try:
            if (child.is_file() or child.is_symlink()) and child.suffix in {".safetensors", ".npz", ".gguf"}:
                total += child.stat().st_size
        except OSError:
            continue
    return max(1, round(total / (1024 * 1024))) if total > 1024 else 0


def _read_json(path: Path) -> dict[str, Any]:
    try:
        if path.is_file():
            data = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
    except Exception:
        pass
    return {}


class LocalModelRegistry:
    """
    Discovers locally installed models on disk without downloading weights, computes
    honest per-model capability descriptors, and executes text/vision/image/STT/TTS
    through pluggable Apple Silicon adapters.
    """

    def __init__(
        self,
        *,
        state_dir: Path | None = None,
        text_runner: Callable[..., AsyncIterator[str]] | None = None,
        vision_runner: Callable[..., AsyncIterator[str]] | None = None,
        image_gen_runner: Callable[..., tuple[bytes, str, int, int]] | None = None,
        stt_runner: Callable[[bytes, int], str] | None = None,
        tts_runner: Callable[[str, str | None, str | None], bytes] | None = None,
    ):
        self.state_dir = state_dir
        self._custom_text = text_runner
        self._custom_vision = vision_runner
        self._custom_image_gen = image_gen_runner
        self._custom_stt = stt_runner
        self._custom_tts = tts_runner
        self._paths: dict[str, Path] = {}
        self._descriptors: dict[str, dict[str, Any]] = {}
        self._loaded_custom_llms: dict[str, dict[str, Any]] = {}
        self._active_llm: str = "gemma-2-2b-it-4bit"
        self._active_stt: str | None = None
        self._active_tts: str | None = None
        self._loading_id: str | None = None
        self._vision_cache = None
        self._mlx_lock = threading.Lock()
        self.refresh()

    def _candidate_roots(self) -> list[tuple[str, Path]]:
        roots: list[tuple[str, Path]] = []
        seen_real: set[str] = set()

        def add_dir(suggested_id: str, p: Path):
            if not p.is_dir():
                return
            try:
                real = str(p.resolve())
            except OSError:
                return
            if real in seen_real:
                return
            seen_real.add(real)
            roots.append((suggested_id, p))

        base = config.PROJECT_ROOT
        add_dir("gemma-2-2b-it-4bit", base / "mlx_models" / "gemma-2-2b-it-4bit")
        add_dir("qwen2.5-7b-instruct-4bit", base / "qwen_local_weights")
        add_dir("whisper-tiny-mlx", base / "whisper-tiny-mlx")
        models_sub = base / "models"
        if models_sub.is_dir():
            for child in sorted(models_sub.iterdir()):
                if child.is_dir():
                    add_dir(child.name.lower(), child)

        extra_dirs = (os.getenv("ENO_MODELS_DIR") or getattr(config, "ENO_MODELS_DIR", "") or "").strip()
        for raw_dir in [p.strip() for p in extra_dirs.split(os.pathsep) if p.strip()]:
            custom_root = Path(raw_dir).expanduser()
            if not custom_root.is_dir():
                continue
            if _weights_mb(custom_root) > 0:
                add_dir(custom_root.name.lower(), custom_root)
            else:
                for child in sorted(custom_root.iterdir()):
                    if child.is_dir():
                        add_dir(child.name.lower(), child)

        hf_hub = Path.home() / ".cache" / "huggingface" / "hub"
        if hf_hub.is_dir():
            for repo in sorted(hf_hub.glob("models--*")):
                snaps = repo / "snapshots"
                if not snaps.is_dir():
                    continue
                parts = repo.name.split("--")[1:]
                slug = (parts[-1] if parts else repo.name).lower()
                for snap in sorted(snaps.iterdir(), reverse=True):
                    if snap.is_dir() and _weights_mb(snap) > 0:
                        add_dir(slug, snap)
                        break
        return roots

    def refresh(self) -> list[dict[str, Any]]:
        has_mlx_lm = _module_available("mlx_lm")
        has_mlx_vlm = _module_available("mlx_vlm")
        has_whisper = _module_available("mlx_whisper")
        has_mlx_audio = _module_available("mlx_audio")
        has_image_gen = _module_available("mflux") or _module_available("diffusers")

        mem = llm_service.get_memory_stats()
        total_ram_mb = int(mem.get("total_ram_mb") or 16384)

        discovered: dict[str, dict[str, Any]] = {}
        paths: dict[str, Path] = {}

        for slug, path in self._candidate_roots():
            w_mb = _weights_mb(path)
            if w_mb <= 0:
                continue
            cfg = _read_json(path / "config.json")
            mtype = str(cfg.get("model_type") or "").lower()
            name_low = slug.lower()
            ctx_len = cfg.get("max_position_embeddings") or cfg.get("max_sequence_length")
            ctx_int = int(ctx_len) if isinstance(ctx_len, int) and ctx_len > 0 else None
            est_ram = int(round(w_mb * 1.18))

            if "kokoro" in name_low or mtype == "qwen3_tts" or "csm-" in name_low:
                kind = "tts"
                runtime = "mlx-audio"
                in_mod, out_mod = ["text"], ["audio"]
                avail = has_mlx_audio
                status = "ready" if name_low in [k.lower() for k in voice_service._models_cache] else ("unloaded" if avail else "missing_runtime")
                display = {
                    "kokoro-82m-bf16": "Kokoro 82M TTS (BF16 · 24 kHz)",
                    "kokoro-82m": "Kokoro 82M TTS (24 kHz)",
                    "qwen3-tts-12hz-1.7b-voicedesign-4bit": "Qwen3 TTS 1.7B VoiceDesign (4-bit)",
                    "qwen3-tts-12hz-0.6b-customvoice-4bit": "Qwen3 TTS 0.6B (4-bit)",
                    "csm-1b-8bit": "Sesame CSM 1B TTS (8-bit)",
                }.get(name_low, slug)
                desc = {
                    "id": slug,
                    "display_name": display,
                    "runtime": runtime,
                    "family": mtype or "kokoro",
                    "modality_kind": kind,
                    "input_modalities": in_mod,
                    "output_modalities": out_mod,
                    "context_length": None,
                    "streaming": True,
                    "audio_streaming": True,
                    "vision": False,
                    "image_generation": False,
                    "status": status,
                    "available": avail,
                    "estimated_ram_mb": est_ram,
                    "weights_mb": w_mb,
                    "notes": "24 kHz sentence-streamed local speech synthesis.",
                }
            elif mtype == "whisper" or "whisper" in name_low:
                avail = has_whisper
                desc = {
                    "id": slug,
                    "display_name": f"Whisper STT ({slug})",
                    "runtime": "mlx-whisper",
                    "family": "whisper",
                    "modality_kind": "stt",
                    "input_modalities": ["audio"],
                    "output_modalities": ["text"],
                    "context_length": None,
                    "streaming": False,
                    "audio_streaming": False,
                    "vision": False,
                    "image_generation": False,
                    "status": "unloaded" if avail else "missing_runtime",
                    "available": avail,
                    "estimated_ram_mb": est_ram,
                    "weights_mb": w_mb,
                    "notes": "16 kHz PCM local speech recognition on Apple Silicon.",
                }
            elif mtype == "lfm_audio" or "lfm2.5-audio" in name_low:
                avail = has_mlx_audio
                desc = {
                    "id": slug,
                    "display_name": "Liquid AI LFM2.5-Audio 1.5B (4-bit)",
                    "runtime": "mlx-audio-sts",
                    "family": "lfm_audio",
                    "modality_kind": "sts",
                    "input_modalities": ["audio", "text"],
                    "output_modalities": ["audio", "text"],
                    "context_length": ctx_int or 4096,
                    "streaming": True,
                    "audio_streaming": True,
                    "vision": False,
                    "image_generation": False,
                    "status": "unloaded" if avail else "missing_runtime",
                    "available": avail,
                    "estimated_ram_mb": est_ram,
                    "weights_mb": w_mb,
                    "notes": "Native speech-to-speech model (24 kHz output).",
                }
            elif mtype in _VLM_TYPES or any(tag in name_low for tag in ("-vl", "llava", "pixtral", "paligemma")):
                avail = has_mlx_vlm or self._custom_vision is not None
                desc = {
                    "id": slug,
                    "display_name": f"{slug} (Vision-Language)",
                    "runtime": "mlx-vlm",
                    "family": mtype or "vlm",
                    "modality_kind": "vlm",
                    "input_modalities": ["text", "image"],
                    "output_modalities": ["text"],
                    "context_length": ctx_int or 8192,
                    "streaming": True,
                    "audio_streaming": False,
                    "vision": True,
                    "image_generation": False,
                    "status": "ready" if self._vision_cache and self._vision_cache[0] == path else "unloaded" if avail else "missing_runtime",
                    "available": avail,
                    "estimated_ram_mb": est_ram,
                    "weights_mb": w_mb,
                    "notes": None if avail else "Requires mlx-vlm package in the Mac Python environment.",
                }
            elif any(tag in name_low for tag in ("flux", "stable-diffusion", "sdxl")):
                avail = has_image_gen or self._custom_image_gen is not None
                desc = {
                    "id": slug,
                    "display_name": f"{slug} (Image Generation)",
                    "runtime": "mflux",
                    "family": mtype or "diffusion",
                    "modality_kind": "image_gen",
                    "input_modalities": ["text"],
                    "output_modalities": ["image"],
                    "context_length": None,
                    "streaming": False,
                    "audio_streaming": False,
                    "vision": False,
                    "image_generation": True,
                    "status": "unloaded" if avail else "missing_runtime",
                    "available": avail,
                    "estimated_ram_mb": est_ram,
                    "weights_mb": w_mb,
                    "notes": None if avail else "Requires mflux or diffusers in the Mac Python environment.",
                }
            elif mtype in _LLM_TYPES:
                avail = has_mlx_lm or self._custom_text is not None
                constrained = est_ram > int(total_ram_mb * 0.68)
                is_loaded = (
                    slug in self._loaded_custom_llms
                    or (slug == "gemma-2-2b-it-4bit" and "standard" in llm_service.loaded_models)
                    or (slug == "qwen2.5-7b-instruct-4bit" and "bro" in llm_service.loaded_models)
                )
                if self._loading_id == slug:
                    status = "loading"
                elif is_loaded:
                    status = "ready"
                elif not avail:
                    status = "missing_runtime"
                elif constrained:
                    status = "memory_constrained"
                else:
                    status = "unloaded"
                friendly = {
                    "gemma-2-2b-it-4bit": "Gemma 2 2B IT (4-bit · Fast)",
                    "qwen2.5-7b-instruct-4bit": "Qwen 2.5 7B Instruct (4-bit · Deep)",
                    "qwen2.5-0.5b-instruct-4bit": "Qwen 2.5 0.5B Instruct (4-bit · Ultra-Light)",
                    "qwen3-14b-4bit": "Qwen 3 14B (4-bit · High RAM)",
                }.get(name_low, slug)
                notes = (
                    f"Large footprint (~{est_ram} MiB) on a {round(total_ram_mb / 1024)} GB Mac; other models unload before use."
                    if constrained
                    else "Text-only Apple Silicon MLX language model."
                )
                desc = {
                    "id": slug,
                    "display_name": friendly,
                    "runtime": "mlx-lm",
                    "family": mtype,
                    "modality_kind": "llm",
                    "input_modalities": ["text"],
                    "output_modalities": ["text"],
                    "context_length": ctx_int or 8192,
                    "streaming": True,
                    "audio_streaming": False,
                    "vision": False,
                    "image_generation": False,
                    "status": status,
                    "available": avail,
                    "estimated_ram_mb": est_ram,
                    "weights_mb": w_mb,
                    "notes": notes,
                }
            else:
                continue

            if slug not in discovered:
                discovered[slug] = desc
                paths[slug] = path

        # Support test-injected synthetic adapters even if no VLM/image-gen weights exist on disk.
        if self._custom_vision is not None and not any(m["vision"] for m in discovered.values()):
            discovered["test-local-vlm"] = {
                "id": "test-local-vlm",
                "display_name": "Local Vision Adapter",
                "runtime": "mlx-vlm",
                "family": "vlm",
                "modality_kind": "vlm",
                "input_modalities": ["text", "image"],
                "output_modalities": ["text"],
                "context_length": 8192,
                "streaming": True,
                "audio_streaming": False,
                "vision": True,
                "image_generation": False,
                "status": "ready",
                "available": True,
                "estimated_ram_mb": 512,
                "weights_mb": 512,
                "notes": "Configured local vision adapter.",
            }
        if self._custom_image_gen is not None and not any(m["image_generation"] for m in discovered.values()):
            discovered["test-local-image-gen"] = {
                "id": "test-local-image-gen",
                "display_name": "Local Image Generator",
                "runtime": "mflux",
                "family": "diffusion",
                "modality_kind": "image_gen",
                "input_modalities": ["text"],
                "output_modalities": ["image"],
                "context_length": None,
                "streaming": False,
                "audio_streaming": False,
                "vision": False,
                "image_generation": True,
                "status": "ready",
                "available": True,
                "estimated_ram_mb": 1024,
                "weights_mb": 1024,
                "notes": "Configured local image generation adapter.",
            }
        if self._custom_text is not None and not any(m["modality_kind"] in {"llm", "vlm"} for m in discovered.values()):
            discovered["local-default-llm"] = {
                "id": "local-default-llm",
                "display_name": "Local Language Model",
                "runtime": "mlx-lm",
                "family": "qwen2",
                "modality_kind": "llm",
                "input_modalities": ["text"],
                "output_modalities": ["text"],
                "context_length": 8192,
                "streaming": True,
                "audio_streaming": False,
                "vision": False,
                "image_generation": False,
                "status": "ready",
                "available": True,
                "estimated_ram_mb": 512,
                "weights_mb": 512,
                "notes": "Configured local text adapter.",
            }

        if config.LLM_BACKEND == "openai":
            base_url = getattr(config, "LLM_BASE_URL", "").strip()
            std_model = getattr(config, "LLM_MODEL_STANDARD", "").strip()
            bro_model = getattr(config, "LLM_MODEL_BRO", "").strip()
            for slot_name, remote_id in (("standard", std_model), ("bro", bro_model)):
                if not (base_url and remote_id) or remote_id in discovered:
                    continue
                discovered[remote_id] = {
                    "id": remote_id,
                    "display_name": f"{remote_id} (Cloud OpenAI-Compatible)",
                    "runtime": "openai-compatible",
                    "family": "openai",
                    "modality_kind": "llm",
                    "input_modalities": ["text"],
                    "output_modalities": ["text"],
                    "context_length": 32768,
                    "streaming": True,
                    "audio_streaming": False,
                    "vision": False,
                    "image_generation": False,
                    "status": "ready",
                    "available": True,
                    "estimated_ram_mb": 0,
                    "weights_mb": 0,
                    "notes": f"Remote OpenAI-compatible model ({slot_name} slot).",
                }

        self._paths = paths
        self._descriptors = discovered

        chat_models = [m["id"] for m in discovered.values() if m["modality_kind"] in {"llm", "vlm"} and m["available"]]
        if self._active_llm not in chat_models and chat_models:
            for preferred in ("gemma-2-2b-it-4bit", "qwen2.5-7b-instruct-4bit", "qwen2.5-0.5b-instruct-4bit"):
                if preferred in chat_models:
                    self._active_llm = preferred
                    break
            else:
                self._active_llm = chat_models[0]

        stt_models = [m["id"] for m in discovered.values() if m["modality_kind"] == "stt" and m["available"]]
        if self._active_stt not in stt_models:
            self._active_stt = "whisper-base-mlx" if "whisper-base-mlx" in stt_models else (stt_models[0] if stt_models else None)

        tts_models = [m["id"] for m in discovered.values() if m["modality_kind"] == "tts" and m["available"]]
        if self._active_tts not in tts_models:
            self._active_tts = "kokoro-82m-bf16" if "kokoro-82m-bf16" in tts_models else (tts_models[0] if tts_models else None)

        return list(self._descriptors.values())

    def capabilities_payload(self) -> dict[str, Any]:
        models = self.refresh()
        return {
            "active_model": self._active_llm,
            "stt_model": self._active_stt,
            "tts_model": self._active_tts,
            "vision_available": any(m["vision"] and m["available"] for m in models),
            "image_generation_available": any(m["image_generation"] and m["available"] for m in models),
            "stt_available": bool(self._active_stt or self._custom_stt is not None),
            "tts_available": bool(self._active_tts or self._custom_tts is not None),
            "models": models,
        }

    def get_descriptor(self, model_id: str | None) -> dict[str, Any] | None:
        if not model_id:
            return self._descriptors.get(self._active_llm)
        alias_map = {
            "standard": "gemma-2-2b-it-4bit",
            "bro": "qwen2.5-7b-instruct-4bit",
        }
        resolved = alias_map.get(model_id, model_id)
        return self._descriptors.get(resolved)

    async def select_model(self, model_id: str, *, warm: bool = False) -> dict[str, Any]:
        alias_map = {
            "standard": "gemma-2-2b-it-4bit",
            "bro": "qwen2.5-7b-instruct-4bit",
        }
        target = alias_map.get(model_id, model_id)
        self.refresh()
        desc = self._descriptors.get(target)
        if not desc or not desc["available"]:
            raise CapabilityError("model_unavailable", f"Local model '{model_id}' is not installed or available on this Mac.")
        if desc["modality_kind"] == "stt":
            self._active_stt = target
            if target in self._paths:
                voice_service.model_name = str(self._paths[target])
            return self.capabilities_payload()
        if desc["modality_kind"] == "tts":
            self._active_tts = target
            if target in self._paths:
                voice_service.tts_model_name = str(self._paths[target])
            return self.capabilities_payload()
        if desc["modality_kind"] not in {"llm", "vlm"}:
            raise CapabilityError("invalid_model_kind", f"Model '{target}' is a {desc['modality_kind']} model, not a chat model.")

        self._active_llm = target
        if warm and self._custom_text is None and desc["modality_kind"] == "llm" and desc.get("runtime") != "openai-compatible":
            self._loading_id = target
            try:
                async with llm_service.generation_lock:
                    await asyncio.to_thread(self._ensure_mlx_llm_loaded, target)
            finally:
                self._loading_id = None
        if warm and desc["modality_kind"] == "vlm" and self._custom_vision is None:
            await self.warm_vision(target)
        return self.capabilities_payload()

    async def unload_all(self) -> dict[str, Any]:
        async with llm_service.generation_lock:
            self._vision_cache = None
            self._loaded_custom_llms.clear()
            llm_service.unload_all()
            voice_service.unload_tts()
        return self.capabilities_payload()

    def _ensure_mlx_llm_loaded(self, model_id: str) -> dict[str, Any]:
        with self._mlx_lock:
            self._vision_cache = None
            if model_id in self._loaded_custom_llms:
                return self._loaded_custom_llms[model_id]
            path = self._paths.get(model_id)
            if path is None:
                raise CapabilityError("model_unavailable", f"Weights directory not found for '{model_id}'.")

            mem = llm_service.get_memory_stats()
            if not mem.get("keep_both_resident", False):
                self._loaded_custom_llms.clear()
                llm_service.unload_all()

            import mlx_lm

            t0 = time.perf_counter()
            model, tokenizer = mlx_lm.load(str(path))[:2]
            stop_ids = llm_service._collect_stop_ids(tokenizer)
            data = {
                "model": model,
                "tokenizer": tokenizer,
                "stop_token_ids": stop_ids,
                "resolved_path": str(path),
                "load_time_ms": round((time.perf_counter() - t0) * 1000, 1),
            }
            self._loaded_custom_llms[model_id] = data
            return data

    @staticmethod
    def _format_messages_for_tokenizer(tokenizer: Any, family: str, messages: list[dict[str, str]]) -> str:
        # Deduplicate system messages cleanly into a single leading system block.
        sys_parts: list[str] = []
        turns: list[dict[str, str]] = []
        for msg in messages:
            role = msg.get("role", "user")
            content = (msg.get("content") or "").strip()
            if not content:
                continue
            if role == "system":
                if content not in sys_parts:
                    sys_parts.append(content)
            else:
                turns.append({"role": "assistant" if role in {"assistant", "model"} else "user", "content": content})

        system_text = "\n\n".join(sys_parts).strip()
        normalized: list[dict[str, str]] = []
        if family.startswith("gemma"):
            for idx, turn in enumerate(turns):
                text = f"{system_text}\n\n{turn['content']}" if idx == 0 and turn["role"] == "user" and system_text else turn["content"]
                normalized.append({"role": turn["role"], "content": text})
        else:
            if system_text:
                normalized.append({"role": "system", "content": system_text})
            normalized.extend(turns)

        if hasattr(tokenizer, "apply_chat_template"):
            try:
                kwargs: dict[str, Any] = {"tokenize": False, "add_generation_prompt": True}
                # Disable long internal <think> chain on Qwen3 for responsive interactive voice/chat turns.
                if family == "qwen3":
                    try:
                        return str(tokenizer.apply_chat_template(normalized, enable_thinking=False, **kwargs))
                    except TypeError:
                        pass
                return str(tokenizer.apply_chat_template(normalized, **kwargs))
            except Exception:
                pass

        return llm_service.format_prompt_for_model(
            ([{"role": "system", "content": system_text}] if system_text else []) + turns,
            "standard" if family.startswith("gemma") else "bro",
        )

    async def stream_text(
        self,
        model_id: str | None,
        messages: list[dict[str, str]],
        *,
        max_tokens: int = 512,
        temp: float = 0.65,
        cancel_event: asyncio.Event | None = None,
    ) -> AsyncIterator[str]:
        desc = self.get_descriptor(model_id)
        target = desc["id"] if desc else self._active_llm

        if self._custom_text is not None:
            async for chunk in self._custom_text(target, messages, max_tokens=max_tokens, cancel_event=cancel_event):
                if cancel_event and cancel_event.is_set():
                    break
                if chunk:
                    yield chunk
            return

        if not desc or not desc["available"]:
            raise CapabilityError("model_unavailable", f"Local model '{model_id or target}' is not available on this Mac.")

        if desc.get("runtime") == "openai-compatible":
            slot = "bro" if target == getattr(config, "LLM_MODEL_BRO", "") and target != getattr(config, "LLM_MODEL_STANDARD", "") else "standard"
            async for chunk in llm_service._stream_openai(messages, max_tokens=max_tokens, temp=temp, model_type=slot):
                if cancel_event and cancel_event.is_set():
                    break
                if chunk:
                    yield chunk
            return

        if desc["modality_kind"] == "vlm":
            async for chunk in self.stream_vision(target, messages, [], max_tokens=max_tokens, cancel_event=cancel_event, temperature=temp):
                yield chunk
            return

        queue: asyncio.Queue[tuple[str, Any]] = asyncio.Queue(maxsize=64)
        loop = asyncio.get_running_loop()
        worker_stop = threading.Event()

        def is_stopped() -> bool:
            return worker_stop.is_set() or bool(cancel_event and cancel_event.is_set())

        def worker():
            try:
                model_data = self._ensure_mlx_llm_loaded(target)
                model = model_data["model"]
                tokenizer = model_data["tokenizer"]
                stop_ids = model_data["stop_token_ids"]
                prompt = self._format_messages_for_tokenizer(tokenizer, desc["family"], messages)

                from mlx_lm import stream_generate as mlx_stream_generate
                import mlx_lm.sample_utils as su

                try:
                    sampler = su.make_sampler(temp=temp, top_p=0.9, min_p=0.05)
                except Exception:
                    sampler = su.make_sampler(temp=temp)
                try:
                    logits_processors = su.make_logits_processors(repetition_penalty=1.12, repetition_context_size=100)
                except Exception:
                    logits_processors = None

                stripper = _ThinkStripper()
                pending_tag = ""
                current_text = ""

                for res in mlx_stream_generate(
                    model,
                    tokenizer,
                    prompt,
                    max_tokens=max_tokens,
                    sampler=sampler,
                    logits_processors=logits_processors,
                ):
                    if is_stopped():
                        break
                    if res.token in stop_ids:
                        break
                    piece = stripper.feed(res.text)
                    if not piece:
                        continue
                    text_chunk = pending_tag + piece
                    pending_tag = ""
                    if re.search(r"[一-鿿]", text_chunk):
                        break
                    text_chunk, pending_tag = _split_trailing_stop_prefix(text_chunk)
                    current_text += text_chunk + pending_tag
                    should_stop = False
                    for pattern in STOP_PATTERNS:
                        if pattern in current_text[-60:]:
                            if pattern in text_chunk:
                                text_chunk = text_chunk.split(pattern)[0]
                            pending_tag = ""
                            should_stop = True
                            break
                    if text_chunk:
                        cleaned = strip_leaked_template_tags(text_chunk)
                        if cleaned:
                            asyncio.run_coroutine_threadsafe(queue.put(("delta", cleaned)), loop).result(timeout=10)
                    if should_stop:
                        break

                if not is_stopped():
                    tail = stripper.flush() + pending_tag
                    low = tail.strip()
                    if low and not any(low.startswith(p) for p in _DISCARD_TAIL_PREFIXES) and low not in {"<", "<|", "|"}:
                        cleaned_tail = strip_leaked_template_tags(tail)
                        if cleaned_tail:
                            asyncio.run_coroutine_threadsafe(queue.put(("delta", cleaned_tail)), loop).result(timeout=10)
                asyncio.run_coroutine_threadsafe(queue.put(("done", None)), loop).result(timeout=10)
            except Exception as exc:
                asyncio.run_coroutine_threadsafe(queue.put(("err", exc)), loop).result(timeout=10)

        async with llm_service.generation_lock:
            fut = asyncio.to_thread(worker)
            task = asyncio.create_task(fut)
            try:
                while True:
                    kind, payload = await queue.get()
                    if kind == "delta":
                        if cancel_event and cancel_event.is_set():
                            break
                        yield str(payload)
                    elif kind == "err":
                        if isinstance(payload, CapabilityError):
                            raise payload
                        raise CapabilityError("inference_failed", f"Local MLX inference failed on '{target}'.") from payload
                    else:
                        break
            finally:
                worker_stop.set()
                await asyncio.gather(task, return_exceptions=True)

    def _vision_path(self, model_id: str | None) -> Path:
        desc = self.get_descriptor(model_id)
        if not desc or not desc.get("vision"):
            vlm_candidates = [m for m in self._descriptors.values() if m["vision"] and m["available"]]
            if not vlm_candidates:
                raise CapabilityError(
                    "unsupported_modality",
                    f"Selected local model '{desc['display_name'] if desc else (model_id or self._active_llm)}' supports text only, and no local vision-language model (mlx-vlm) is installed on this Mac. Local Mode never uploads photos to cloud providers.",
                )
            desc = vlm_candidates[0]

        if not desc["available"] or not _module_available("mlx_vlm"):
            raise CapabilityError(
                "unsupported_modality",
                "Local image understanding requires mlx-vlm and a compatible local vision-language model on this Mac.",
            )

        path = self._paths.get(desc["id"])
        if path is None:
            raise CapabilityError("model_unavailable", f"Vision model weights missing for '{desc['id']}'.")

        return path

    def _load_vision(self, path: Path):
        from mlx_vlm import load

        if self._vision_cache is None or self._vision_cache[0] != path:
            self._vision_cache = None
            self._loaded_custom_llms.clear()
            llm_service.unload_all()
            model, processor = load(str(path))[:2]
            self._vision_cache = (path, model, processor)
        return self._vision_cache[1:]

    async def warm_vision(self, model_id: str | None):
        # Preview is speculative. An active reply takes priority over preloading.
        if llm_service.generation_lock.locked():
            return {"status": "busy"}
        async with llm_service.generation_lock:
            path = self._vision_path(model_id)
            await asyncio.to_thread(self._load_vision, path)
        return {"status": "ready"}

    async def stream_vision(
        self,
        model_id: str | None,
        messages: list[dict[str, str]],
        image_paths: list[Path],
        *,
        max_tokens: int = 512,
        temperature: float = 0.0,
        cancel_event: asyncio.Event | None = None,
    ) -> AsyncIterator[str]:
        if self._custom_vision is not None:
            async for chunk in self._custom_vision(model_id or self._active_llm, messages, image_paths, max_tokens=max_tokens, cancel_event=cancel_event):
                if cancel_event and cancel_event.is_set():
                    break
                if chunk:
                    yield chunk
            return

        path = self._vision_path(model_id)

        # The output queue holds at most one bounded turn. The producer never
        # waits on a consumer that may already have cancelled its async generator.
        loop = asyncio.get_running_loop()
        output = asyncio.Queue()
        stop = threading.Event()

        def worker():
            try:
                from mlx_vlm import stream_generate
                from mlx_vlm.prompt_utils import apply_chat_template

                with self._mlx_lock:
                    model, processor = self._load_vision(path)
                    prompt = apply_chat_template(processor, model.config, messages,
                                                 num_images=len(image_paths), num_audios=0)
                    for result in stream_generate(model, processor, prompt,
                                                  image=[str(p) for p in image_paths] or None,
                                                  max_tokens=min(max_tokens, 512), temperature=temperature):
                        if stop.is_set() or (cancel_event and cancel_event.is_set()):
                            break
                        if result.text:
                            loop.call_soon_threadsafe(output.put_nowait, result.text)
            except Exception as exc:
                loop.call_soon_threadsafe(output.put_nowait, exc)
            finally:
                loop.call_soon_threadsafe(output.put_nowait, None)

        async with llm_service.generation_lock:
            task = asyncio.create_task(asyncio.to_thread(worker))
            try:
                while (part := await output.get()) is not None:
                    if isinstance(part, Exception):
                        raise CapabilityError("inference_failed", "Local multimodal inference failed.") from part
                    if cancel_event and cancel_event.is_set():
                        break
                    yield part
            finally:
                stop.set()
                await task

    async def generate_image(
        self,
        model_id: str | None,
        prompt: str,
        *,
        progress_cb: Callable[[float, int, int], None] | None = None,
        cancel_event: asyncio.Event | None = None,
    ) -> tuple[bytes, str, int, int]:
        if self._custom_image_gen is not None:
            return await asyncio.to_thread(
                self._custom_image_gen,
                model_id,
                prompt,
                progress_cb=progress_cb,
                cancel_event=cancel_event,
            )

        self.refresh()
        img_models = [m for m in self._descriptors.values() if m["image_generation"] and m["available"]]
        if not img_models:
            raise CapabilityError(
                "unsupported_modality",
                "No local image-generation model (mflux / diffusers) is installed on this Mac. Local Mode never returns placeholder images or calls cloud image APIs.",
            )
        raise CapabilityError("unsupported_modality", "Local image-generation runtime is not configured for the selected weights.")

    async def transcribe_pcm16(self, pcm_bytes: bytes, sample_rate: int = 16000) -> str:
        if not pcm_bytes:
            return ""
        if self._custom_stt is not None:
            return await asyncio.to_thread(self._custom_stt, pcm_bytes, sample_rate)

        usable = len(pcm_bytes) - (len(pcm_bytes) % 2)
        if usable <= 0:
            return ""

        def run_stt() -> str:
            waveform = np.frombuffer(pcm_bytes[:usable], dtype="<i2").astype(np.float32) / 32768.0
            if sample_rate != 16000 and sample_rate > 0 and waveform.size > 1:
                target_len = max(2, int(round(waveform.size * 16000.0 / float(sample_rate))))
                x_old = np.linspace(0.0, 1.0, num=waveform.size, endpoint=False)
                x_new = np.linspace(0.0, 1.0, num=target_len, endpoint=False)
                waveform = np.interp(x_new, x_old, waveform).astype(np.float32)
            if self._active_stt and self._active_stt in self._paths:
                voice_service.model_name = str(self._paths[self._active_stt])
            return voice_service.transcribe_audio(waveform, raise_on_error=True)

        return await asyncio.to_thread(run_stt)

    async def synthesize_pcm24k(
        self,
        text: str,
        *,
        voice: str | None = None,
        mood: str | None = None,
        cancel_event: asyncio.Event | None = None,
    ) -> AsyncIterator[bytes]:
        clean = clean_text_for_tts(text)
        if not clean:
            return
        if self._custom_tts is not None:
            pcm = await asyncio.to_thread(self._custom_tts, clean, voice, mood)
            if pcm and not (cancel_event and cancel_event.is_set()):
                yield pcm
            return

        chunks = split_into_sentence_chunks(clean, max_words_per_chunk=22)
        for sentence in chunks:
            if cancel_event and cancel_event.is_set():
                return
            arr, sr = await asyncio.to_thread(
                voice_service._synthesize_chunk,
                chunk_text=sentence,
                voice=voice,
                mood=mood,
            )
            if cancel_event and cancel_event.is_set():
                return
            if arr.size == 0:
                continue
            if sr != 24000 and sr > 0:
                target_len = max(2, int(round(len(arr) * 24000.0 / float(sr))))
                x_old = np.linspace(0.0, 1.0, num=len(arr), endpoint=False)
                x_new = np.linspace(0.0, 1.0, num=target_len, endpoint=False)
                arr = np.interp(x_new, x_old, arr).astype(np.float32)
            pcm16 = np.clip(arr * 32767.0, -32768, 32767).astype("<i2")
            yield pcm16.tobytes()
