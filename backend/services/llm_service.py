import asyncio
import gc
import json
import os
import re
import subprocess
import time
from pathlib import Path
from typing import Any, AsyncGenerator, Optional

from backend.core import config

# MLX is imported lazily (inside the local path) because it only exists on Apple Silicon.
# Importing it at module load made the backend impossible to boot on Linux hosts.

# Patterns that indicate the model is hallucinating a new turn or leaking chat template tags
STOP_PATTERNS = [
    "\nuser:", "\nUser:", "\nuser :",
    "\nEno:", "\neno:", "\nassistant:", "\nAssistant:", "\nmodel:", "\nModel:",
    "<|im_start|>", "<|im_end|>", "<|endoftext|>", "<|eot_id|>", "<|im", "<|end",
    "|im_end|>", "|im_start|>", "im_end|>", "im_start|>",
    "<eos>", "<eos", "<end_of_turn>", "<end_of_turn", "<end_of", "<end",
    "end_of_turn>", "_of_turn>",
    "<start_of_turn>", "<start_of_turn", "<start_of", "<start",
    "start_of_turn>",
]

# Full tags whose prefixes should be held back across token boundaries during streaming
_HOLD_STOP_TAGS = (
    "<end_of_turn>",
    "end_of_turn>",
    "<start_of_turn>",
    "start_of_turn>",
    "<|im_end|>",
    "|im_end|>",
    "<|im_start|>",
    "|im_start|>",
    "<|endoftext|>",
    "<|eot_id|>",
    "<eos>",
)

_DISCARD_TAIL_PREFIXES = (
    "<end",
    "end_of",
    "<start",
    "start_of",
    "<|im",
    "|im_",
    "<|end",
    "<|eot",
    "<eos",
)

_THINK_OPEN, _THINK_CLOSE = "<think>", "</think>"


def _split_trailing_stop_prefix(text: str) -> tuple[str, str]:
    """
    If `text` ends with a partial prefix of any known stop tag (e.g. `<`, `<end_of_`,
    `end_of_turn`, `<|im_`, `|im_end|`), splits `text` into `(safe_to_emit, held_back)`.
    Note: single-character `'e'` or `'s'` without `'<'` is only held back if at least
    `'end_'` or `'start_'` has formed, so normal words ending in `'e'` or `'s'` stream immediately.
    """
    if not text:
        return "", ""
    max_len = max(len(t) for t in _HOLD_STOP_TAGS)
    check_len = min(len(text), max_len - 1)
    for n in range(check_len, 0, -1):
        suffix = text[-n:]
        # Avoid holding back normal English letters 'e', 'en', 'end', 's', 'st' unless preceded by '<' or followed by '_'
        if not suffix.startswith(("<", "|")):
            if not (suffix.startswith("end_") or suffix.startswith("start_")):
                continue
        if any(tag.startswith(suffix) for tag in _HOLD_STOP_TAGS):
            return text[:-n], suffix
    return text, ""


def strip_leaked_template_tags(text: str) -> str:
    """Strips any residual Gemma or Qwen template markers from text before display or TTS."""
    if not text:
        return ""
    cleaned = re.sub(
        r"(?:<\|?(?:im_start)\|?>(?:system|user|assistant)?|<?(?:start_of_turn)>(?:user|model)?|<\|?(?:im_end|im_start|endoftext|eot_id)\|?>?|\|?(?:im_end|im_start)\|?>|<?(?:end_of_turn|start_of_turn|eos)>?|<end(?:_of(?:_turn)?)?|<start(?:_of(?:_turn)?)?|<\|(?:im|end)?)",
        "",
        text,
    )
    return cleaned


class _ThinkStripper:
    """Streaming filter that drops <think>...</think> blocks emitted by reasoning models."""

    def __init__(self):
        self.in_think = False
        self.pending = ""

    def feed(self, text: str) -> str:
        self.pending += text
        out = ""
        while True:
            if self.in_think:
                idx = self.pending.find(_THINK_CLOSE)
                if idx == -1:
                    keep = len(_THINK_CLOSE) - 1
                    self.pending = self.pending[-keep:] if len(self.pending) > keep else self.pending
                    return out
                self.pending = self.pending[idx + len(_THINK_CLOSE):].lstrip("\n")
                self.in_think = False
            else:
                idx = self.pending.find(_THINK_OPEN)
                if idx != -1:
                    out += self.pending[:idx]
                    self.pending = self.pending[idx + len(_THINK_OPEN):]
                    self.in_think = True
                    continue
                hold = 0
                for n in range(min(len(_THINK_OPEN) - 1, len(self.pending)), 0, -1):
                    if _THINK_OPEN.startswith(self.pending[-n:]):
                        hold = n
                        break
                if hold:
                    out += self.pending[:-hold]
                    self.pending = self.pending[-hold:]
                else:
                    out += self.pending
                    self.pending = ""
                return out

    def flush(self) -> str:
        tail = "" if self.in_think else self.pending
        self.pending = ""
        return tail


MODEL_METADATA = {
    "standard": {
        "id": "standard",
        "label": "Standard (Gemma 2 2B)",
        "short_label": "Gemma 2B",
        "family": "gemma",
        "hf_id": "mlx-community/gemma-2-2b-it-4bit",
        "estimated_size_mb": 1493,
        "chat_template": "gemma",
        "description": "Fast, lightweight Google Gemma-2-2B-IT 4-bit conversational model.",
    },
    "bro": {
        "id": "bro",
        "label": "Bro (Qwen 2.5 7B)",
        "short_label": "Qwen 7B",
        "family": "qwen",
        "hf_id": "mlx-community/Qwen2.5-7B-Instruct-4bit",
        "estimated_size_mb": 4284,
        "chat_template": "chatml",
        "description": "Deep-reasoning Qwen2.5-7B-Instruct 4-bit model with richer nuance.",
    },
}


class LLMService:
    def __init__(self):
        # Lazy-loaded models with smart RAM-aware residency management
        self.loaded_models: dict[str, dict[str, Any]] = {}
        self.active_model_name: Optional[str] = None
        self.active_model_data: Optional[dict[str, Any]] = None
        self.model_paths = {
            "standard": str(config.PROJECT_ROOT / "mlx_models" / "gemma-2-2b-it-4bit"),
            "bro": str(config.PROJECT_ROOT / "qwen_local_weights"),
        }
        # Global lock to prevent concurrent generations or model swaps from colliding
        self.generation_lock = asyncio.Lock()
        # Configurable sampling parameters (updated per persona/mode by ConversationEngine)
        self.active_sampling_config = {
            "temp": 0.65,
            "top_p": 0.9,
            "min_p": 0.05,
            "repetition_penalty": 1.12,
        }
        # Swap telemetry & Team/Host model access settings
        self.last_swap_info: dict[str, Any] = {
            "swap_time_ms": 0,
            "strategy": "none",
            "from_model": None,
            "to_model": None,
            "fallback": False,
            "message": "Initial state",
        }
        self.allowed_models: list[str] = ["standard", "bro"]

    # ------------------------------------------------------------------ Memory & Hardware Inspection
    @staticmethod
    def _dir_has_safetensors(p: Path) -> bool:
        if not p.is_dir():
            return False
        return any(
            f.suffix == ".safetensors" and f.stat().st_size > 1024
            for f in p.iterdir()
            if f.is_file() or f.is_symlink()
        )

    @staticmethod
    def _dir_weights_size_mb(p: Path) -> float:
        if not p.is_dir():
            return 0.0
        total = sum(
            f.stat().st_size
            for f in p.iterdir()
            if (f.is_file() or f.is_symlink()) and f.suffix == ".safetensors"
        )
        return round(total / (1024 * 1024), 1)

    def get_memory_stats(self) -> dict[str, Any]:
        """
        Detects total system RAM, available system RAM, and active MLX Metal GPU memory.
        Decides whether both models can stay resident simultaneously or if we must unload on switch.
        """
        total_mb = 16384.0
        available_mb = 6000.0
        try:
            out = subprocess.check_output(["sysctl", "-n", "hw.memsize"], timeout=1.0).decode().strip()
            total_mb = round(int(out) / (1024 * 1024), 1)
        except Exception:
            pass

        try:
            vm_out = subprocess.check_output(["vm_stat"], timeout=1.0).decode()
            page_size = 16384
            m_ps = re.search(r"page size of (\d+) bytes", vm_out)
            if m_ps:
                page_size = int(m_ps.group(1))
            free_pages = 0
            for key in ("Pages free", "Pages inactive", "Pages speculative", "Pages purgeable"):
                m_p = re.search(rf"{key}:\s+(\d+)\.", vm_out)
                if m_p:
                    free_pages += int(m_p.group(1))
            if free_pages > 0:
                available_mb = round((free_pages * page_size) / (1024 * 1024), 1)
        except Exception:
            pass

        mlx_active_mb = 0.0
        mlx_peak_mb = 0.0
        mlx_cache_mb = 0.0
        try:
            import mlx.core as mx
            if hasattr(mx, "get_active_memory"):
                mlx_active_mb = round(mx.get_active_memory() / (1024 * 1024), 1)
                mlx_peak_mb = round(mx.get_peak_memory() / (1024 * 1024), 1)
                mlx_cache_mb = round(mx.get_cache_memory() / (1024 * 1024), 1)
            elif hasattr(mx, "metal"):
                mlx_active_mb = round(mx.metal.get_active_memory() / (1024 * 1024), 1)
                mlx_peak_mb = round(mx.metal.get_peak_memory() / (1024 * 1024), 1)
                mlx_cache_mb = round(mx.metal.get_cache_memory() / (1024 * 1024), 1)
        except Exception:
            pass

        swap_total_mb = 0.0
        swap_used_mb = 0.0
        swap_free_mb = 0.0
        try:
            swap_out = subprocess.check_output(["sysctl", "vm.swapusage"], timeout=1.0).decode()
            m_tot = re.search(r"total\s*=\s*([\d.]+)M", swap_out)
            m_used = re.search(r"used\s*=\s*([\d.]+)M", swap_out)
            m_free = re.search(r"free\s*=\s*([\d.]+)M", swap_out)
            if m_tot:
                swap_total_mb = round(float(m_tot.group(1)), 1)
            if m_used:
                swap_used_mb = round(float(m_used.group(1)), 1)
            if m_free:
                swap_free_mb = round(float(m_free.group(1)), 1)
        except Exception:
            pass

        pressure_level = 1
        pressure_label = "normal"
        try:
            p_out = subprocess.check_output(
                ["sysctl", "-n", "kern.memorystatus_vm_pressure_level"], timeout=1.0
            ).decode().strip()
            pressure_level = int(p_out)
            if pressure_level >= 4:
                pressure_label = "critical"
            elif pressure_level >= 2:
                pressure_label = "warn"
            else:
                pressure_label = "normal"
        except Exception:
            pass

        # On a 16 GB Mac running Whisper (~150-480 MB), Kokoro TTS (~355 MB), BGE+Qdrant (~300 MB),
        # and macOS/Browser, keeping both Qwen-7B (4.3 GB) and Gemma-2B (1.5 GB) resident simultaneously
        # risks swap pressure. We only keep both resident if total RAM >= 24 GB and available >= 6.5 GB.
        keep_both_resident = bool(total_mb >= 24000 and available_mb >= 6500)
        return {
            "total_ram_mb": total_mb,
            "total_ram_gb": round(total_mb / 1024, 1),
            "available_ram_mb": available_mb,
            "mlx_active_mb": mlx_active_mb,
            "mlx_peak_mb": mlx_peak_mb,
            "mlx_cache_mb": mlx_cache_mb,
            "swap_total_mb": swap_total_mb,
            "swap_used_mb": swap_used_mb,
            "swap_free_mb": swap_free_mb,
            "memory_pressure_level": pressure_level,
            "memory_pressure": pressure_label,
            "keep_both_resident": keep_both_resident,
            "recommended_strategy": "keep_both_resident" if keep_both_resident else "unload_on_switch",
        }

    def has_dedicated_weights(self, model_type: str) -> tuple[bool, Optional[str]]:
        """
        Checks if `model_type` has its own dedicated `.safetensors` weights on local disk
        (without falling back to the other slot's weights and without downloading from HF).
        """
        configured = self.model_paths.get(model_type, "")
        if configured:
            cfg_path = Path(configured)
            if self._dir_has_safetensors(cfg_path):
                return True, str(cfg_path)

        hf_hub = Path.home() / ".cache" / "huggingface" / "hub"
        if model_type == "standard":
            gemma_Dirs = [
                config.PROJECT_ROOT / "mlx_models" / "gemma-2-2b-it-4bit",
            ]
            for d in gemma_Dirs:
                if self._dir_has_safetensors(d):
                    return True, str(d)
            for repo_dir in ("models--mlx-community--gemma-2-2b-it-4bit", "models--mlx-community--gemma-2-2b-it"):
                snaps = hf_hub / repo_dir / "snapshots"
                if snaps.is_dir():
                    for snap in sorted(snaps.iterdir(), reverse=True):
                        if self._dir_has_safetensors(snap):
                            return True, str(snap)
            return False, None

        if model_type == "bro":
            qwen_dirs = [
                config.PROJECT_ROOT / "qwen_local_weights",
            ]
            for d in qwen_dirs:
                if self._dir_has_safetensors(d):
                    return True, str(d)
            for repo_dir in (
                "models--mlx-community--Qwen2.5-7B-Instruct-4bit",
                "models--mlx-community--Qwen3-14B-4bit",
            ):
                snaps = hf_hub / repo_dir / "snapshots"
                if snaps.is_dir():
                    for snap in sorted(snaps.iterdir(), reverse=True):
                        if self._dir_has_safetensors(snap):
                            return True, str(snap)
            return False, None

        return False, None

    def _resolve_loadable_path(self, model_type: str) -> str:
        """
        Resolves the best available local MLX model directory.
        NEVER triggers an unsolicited Hugging Face download.
        If a slot's dedicated directory only contains tokenizer/config files without `.safetensors` weights,
        automatically falls back to locally present weight directories.
        """
        has_own, own_path = self.has_dedicated_weights(model_type)
        if has_own and own_path:
            return own_path

        configured = self.model_paths.get(model_type) or self.model_paths.get("standard", "")
        cfg_path = Path(configured)
        if self._dir_has_safetensors(cfg_path):
            return str(cfg_path)

        # Fallback candidate local weight directories with real .safetensors weights
        candidates = [
            config.PROJECT_ROOT / "mlx_models" / "gemma-2-2b-it-4bit",
            config.PROJECT_ROOT / "qwen_local_weights",
        ]
        if model_type == "bro":
            candidates = [
                config.PROJECT_ROOT / "qwen_local_weights",
                config.PROJECT_ROOT / "mlx_models" / "gemma-2-2b-it-4bit",
            ]

        for cand in candidates:
            if self._dir_has_safetensors(cand):
                return str(cand)

        hf_hub = Path.home() / ".cache" / "huggingface" / "hub"
        hf_order = (
            ["models--mlx-community--Qwen3-14B-4bit", "models--mlx-community--Qwen2.5-0.5B-Instruct-4bit"]
            if model_type == "bro"
            else ["models--mlx-community--Qwen2.5-0.5B-Instruct-4bit", "models--mlx-community--Qwen3-14B-4bit"]
        )
        for repo_dir_name in hf_order:
            snaps_dir = hf_hub / repo_dir_name / "snapshots"
            if snaps_dir.is_dir():
                for snap in sorted(snaps_dir.iterdir(), reverse=True):
                    if self._dir_has_safetensors(snap):
                        return str(snap)

        return configured

    def detect_template_family(self, model_type: str) -> str:
        """
        Returns the chat template family ('gemma' or 'chatml') for `model_type`.
        Each model slot keeps its own canonical chat template ('gemma' for standard,
        'chatml' for bro) unless overridden by a loaded model's explicit tokenizer config.
        """
        return "gemma" if model_type == "standard" else "chatml"

    def format_prompt_for_model(self, messages: list[dict[str, str]], model_type: str) -> str:
        """
        Formats a list of chat messages using the canonical chat template for `model_type`:
        - 'standard' (Gemma): <start_of_turn>user / <end_of_turn> / <start_of_turn>model
        - 'bro' (Qwen): <|im_start|>system / <|im_end|> / <|im_start|>user / <|im_start|>assistant
        """
        sys_parts = [m["content"] for m in messages if m.get("role") == "system" and m.get("content")]
        system_prompt = "\n\n".join(sys_parts).strip()
        turns = [m for m in messages if m.get("role") != "system"]

        if self.detect_template_family(model_type) == "gemma":
            prompt = ""
            for i, mem in enumerate(turns):
                role = "user" if mem.get("role") == "user" else "model"
                content = mem.get("content", "")
                if i == 0 and role == "user" and system_prompt:
                    content = f"{system_prompt}\n\n{content}"
                prompt += f"<start_of_turn>{role}\n{content}<end_of_turn>\n"
            prompt += "<start_of_turn>model\n"
            return prompt

        prompt = f"<|im_start|>system\n{system_prompt}<|im_end|>\n" if system_prompt else ""
        for mem in turns:
            role = "user" if mem.get("role") == "user" else "assistant"
            content = mem.get("content", "")
            prompt += f"<|im_start|>{role}\n{content}<|im_end|>\n"
        prompt += "<|im_start|>assistant\n"
        return prompt

    @staticmethod
    def _clear_mlx_cache() -> None:
        gc.collect()
        try:
            import mlx.core as mx
            if hasattr(mx, "clear_cache"):
                mx.clear_cache()
            elif hasattr(mx, "metal") and hasattr(mx.metal, "clear_cache"):
                mx.metal.clear_cache()
        except Exception:
            pass

    def unload_all(self) -> list[str]:
        """Unloads all resident MLX text models and prompt caches (used when entering Instant Voice mode)."""
        unloaded = list(self.loaded_models.keys())
        self.loaded_models.clear()
        self.active_model_data = None
        self._clear_mlx_cache()
        return unloaded

    def _prepare_cached_prompt(
        self,
        model_data: dict[str, Any],
        prompt: str,
        static_prefix: Optional[str] = None,
    ) -> tuple[Any, Optional[Any]]:
        """
        If `static_prefix` is provided (and `prompt` starts with `static_prefix`),
        computes and caches the `mlx_lm` KV state for `static_prefix` using `make_prompt_cache`,
        returning `(suffix_token_ids, cloned_prompt_cache)` so each turn skips prefilling the static prefix.
        """
        if not static_prefix or not prompt.startswith(static_prefix):
            return prompt, None
        suffix_str = prompt[len(static_prefix) :]
        if not suffix_str.strip():
            return prompt, None

        try:
            import copy
            import mlx.core as mx
            from mlx_lm.models.cache import make_prompt_cache

            tokenizer = model_data["tokenizer"]
            model = model_data["model"]
            cache_map: dict[str, tuple[list[int], Any]] = model_data.setdefault("prefix_caches", {})

            if static_prefix not in cache_map:
                if len(cache_map) >= 4:
                    oldest_key = next(iter(cache_map))
                    cache_map.pop(oldest_key, None)
                prefix_ids = tokenizer.encode(static_prefix, add_special_tokens=True)
                if not prefix_ids:
                    return prompt, None
                base_cache = make_prompt_cache(model)
                model(mx.array(prefix_ids)[None], cache=base_cache)
                mx.eval([c.state for c in base_cache])
                cache_map[static_prefix] = (prefix_ids, base_cache)

            _, base_cache = cache_map[static_prefix]
            suffix_ids = tokenizer.encode(suffix_str, add_special_tokens=False)
            if not suffix_ids:
                return prompt, None
            return suffix_ids, copy.deepcopy(base_cache)
        except Exception:
            return prompt, None

    @staticmethod
    def _collect_stop_ids(tokenizer: Any) -> set[int]:
        stop_ids: set[int] = set()
        for special in [
            "<|im_end|>",
            "<|im_start|>",
            "<|endoftext|>",
            "<|eot_id|>",
            "<eos>",
            "<end_of_turn>",
            "<start_of_turn>",
        ]:
            try:
                ids = tokenizer.encode(special, add_special_tokens=False)
                if len(ids) == 1:
                    stop_ids.add(ids[0])
            except Exception:
                pass
        if hasattr(tokenizer, "eos_token_id") and tokenizer.eos_token_id is not None:
            if isinstance(tokenizer.eos_token_id, (list, tuple, set)):
                stop_ids.update(int(x) for x in tokenizer.eos_token_id)
            else:
                stop_ids.add(int(tokenizer.eos_token_id))
        return stop_ids

    # ------------------------------------------------------------------ MLX Load & Switch
    def _get_model(self, model_type: str):
        if model_type in self.loaded_models:
            self.active_model_name = model_type
            self.active_model_data = self.loaded_models[model_type]
            return self.active_model_data

        import mlx_lm  # local-only dependency

        t0 = time.perf_counter()
        resolved_path = self._resolve_loadable_path(model_type)

        # Reuse already-loaded model if another slot resolved to the exact same path
        for existing_type, existing_data in self.loaded_models.items():
            if existing_data.get("resolved_path") == resolved_path:
                self.loaded_models[model_type] = existing_data
                self.active_model_name = model_type
                self.active_model_data = existing_data
                return existing_data

        mem = self.get_memory_stats()
        keep_both = mem["keep_both_resident"]

        # Save previous state in case load fails so we never leave the UI without a working model
        prev_name = self.active_model_name
        prev_data = self.active_model_data
        evicted_models: dict[str, dict[str, Any]] = {}

        if not keep_both and self.loaded_models:
            evicted_models = dict(self.loaded_models)
            self.loaded_models.clear()
            self._clear_mlx_cache()

        print(f"Loading MLX model ({model_type}): {resolved_path}")
        try:
            m, t = mlx_lm.load(resolved_path)[:2]
            stop_ids = self._collect_stop_ids(t)
            weights_mb = self._dir_weights_size_mb(Path(resolved_path)) or MODEL_METADATA.get(
                model_type, {}
            ).get("estimated_size_mb", 0)
            elapsed_ms = round((time.perf_counter() - t0) * 1000, 1)

            model_data = {
                "model": m,
                "tokenizer": t,
                "stop_token_ids": stop_ids,
                "resolved_path": resolved_path,
                "weights_mb": weights_mb,
                "load_time_ms": elapsed_ms,
            }
            self.loaded_models[model_type] = model_data
            self.active_model_data = model_data
            self.active_model_name = model_type
            evicted_models.clear()
            print(f"{model_type.capitalize()} model loaded in {elapsed_ms} ms ({weights_mb} MB)!")
            return model_data
        except Exception as e:
            print(f"Failed to load {model_type}: {e}")
            # Restore previously loaded model so the UI is NEVER left without a working model
            if evicted_models:
                self.loaded_models.update(evicted_models)
            if prev_name and prev_data:
                self.active_model_name = prev_name
                self.active_model_data = prev_data
                self.loaded_models[prev_name] = prev_data
            return None

    async def switch_model(self, target_model: str, require_dedicated_weights: bool = False) -> dict[str, Any]:
        """
        Safely switches between 'standard' (Gemma) and 'bro' (Qwen).
        - Detects RAM and decides between keeping both resident vs unload-on-switch.
        - Measures swap time (ms) and memory footprint (MB).
        - Never leaves the UI without a working model: if target fails to load, stays on previous model.
        """
        async with self.generation_lock:
            t0 = time.perf_counter()
            prev_model = self.active_model_name or "standard"
            prev_data = self.active_model_data

            if target_model not in self.model_paths:
                return {
                    "ok": False,
                    "active_model": prev_model,
                    "requested_model": target_model,
                    "fallback": True,
                    "swap_time_ms": 0.0,
                    "strategy": "invalid_model",
                    "message": f"Unknown model '{target_model}'. Staying on '{prev_model}'.",
                    "memory": self.get_memory_stats(),
                }

            if target_model not in self.allowed_models:
                return {
                    "ok": False,
                    "active_model": prev_model,
                    "requested_model": target_model,
                    "fallback": True,
                    "swap_time_ms": 0.0,
                    "strategy": "restricted",
                    "message": f"Model '{target_model}' is restricted by Team Models & Access settings. Staying on '{prev_model}'.",
                    "memory": self.get_memory_stats(),
                }

            has_own, own_path = self.has_dedicated_weights(target_model)
            if require_dedicated_weights and not has_own:
                meta = MODEL_METADATA.get(target_model, {})
                msg = (
                    f"{meta.get('label', target_model)} weights ({meta.get('hf_id')}, "
                    f"~{meta.get('estimated_size_mb')} MB) are not downloaded on disk yet. "
                    f"Staying on working model ({prev_model})."
                )
                return {
                    "ok": False,
                    "active_model": prev_model,
                    "requested_model": target_model,
                    "fallback": True,
                    "swap_time_ms": round((time.perf_counter() - t0) * 1000, 1),
                    "strategy": "missing_weights_fallback",
                    "message": msg,
                    "memory": self.get_memory_stats(),
                }

            mem_before = self.get_memory_stats()
            was_already_loaded = target_model in self.loaded_models
            resolved_target = self._resolve_loadable_path(target_model)
            shared_with_prev = bool(prev_data and prev_data.get("resolved_path") == resolved_target)

            try:
                loaded = self._get_model(target_model)
            except Exception as exc:
                loaded = None
                err_detail = str(exc)
            else:
                err_detail = "Model failed to initialize."

            elapsed_ms = round((time.perf_counter() - t0) * 1000, 1)
            mem_after = self.get_memory_stats()

            if not loaded:
                # Ensure previous model remains active if we had one, or try loading the other slot
                if prev_data and prev_model:
                    self.active_model_name = prev_model
                    self.active_model_data = prev_data
                    self.loaded_models[prev_model] = prev_data
                else:
                    other = "bro" if target_model == "standard" else "standard"
                    fallback_loaded = self._get_model(other)
                    if fallback_loaded:
                        prev_model = other

                info = {
                    "ok": False,
                    "active_model": self.active_model_name or prev_model,
                    "requested_model": target_model,
                    "fallback": True,
                    "swap_time_ms": elapsed_ms,
                    "strategy": "failed_load_fallback",
                    "message": f"Failed to load '{target_model}' ({err_detail}). Stayed on '{self.active_model_name or prev_model}'.",
                    "memory": mem_after,
                }
                self.last_swap_info = info
                return info

            if shared_with_prev and not has_own:
                strategy = "shared_resident_fallback"
                meta = MODEL_METADATA.get(target_model, {})
                msg = (
                    f"Switched to {meta.get('label', target_model)} template & sampling profile in {elapsed_ms} ms "
                    f"(sharing resident {loaded.get('weights_mb', 4284)} MB weights because "
                    f"{meta.get('hf_id')} weights are not downloaded yet)."
                )
            elif was_already_loaded:
                strategy = "already_resident"
                msg = (
                    f"Switched to {MODEL_METADATA.get(target_model, {}).get('label', target_model)} "
                    f"in {elapsed_ms} ms ({loaded.get('weights_mb', 0)} MB resident)."
                )
            elif mem_before["keep_both_resident"]:
                strategy = "keep_both_resident"
                msg = (
                    f"Loaded {MODEL_METADATA.get(target_model, {}).get('label', target_model)} "
                    f"in {elapsed_ms} ms ({loaded.get('weights_mb', 0)} MB; keeping both models resident)."
                )
            else:
                strategy = "unload_on_switch"
                msg = (
                    f"Swapped to {MODEL_METADATA.get(target_model, {}).get('label', target_model)} "
                    f"in {elapsed_ms} ms (unloaded previous model; {loaded.get('weights_mb', 0)} MB resident, "
                    f"{mem_after['available_ram_mb']} MB RAM free)."
                )

            info = {
                "ok": True,
                "active_model": target_model,
                "requested_model": target_model,
                "fallback": False,
                "has_dedicated_weights": has_own,
                "resolved_path": loaded.get("resolved_path"),
                "weights_mb": loaded.get("weights_mb", 0),
                "swap_time_ms": elapsed_ms,
                "strategy": strategy,
                "resident_models": list(self.loaded_models.keys()),
                "message": msg,
                "memory": mem_after,
            }
            self.last_swap_info = info
            return info

    def get_models_status(self) -> dict[str, Any]:
        """Returns comprehensive status of all models, RAM, resident state, and access rules."""
        mem = self.get_memory_stats()
        models_info = {}
        for key, meta in MODEL_METADATA.items():
            has_own, own_path = self.has_dedicated_weights(key)
            resolved = self._resolve_loadable_path(key)
            is_resident = key in self.loaded_models
            weights_mb = (
                self.loaded_models[key].get("weights_mb")
                if is_resident
                else (self._dir_weights_size_mb(Path(own_path)) if own_path else meta["estimated_size_mb"])
            )
            models_info[key] = {
                **meta,
                "configured_path": self.model_paths.get(key),
                "resolved_path": resolved,
                "has_dedicated_weights": has_own,
                "is_resident": is_resident,
                "is_active": (self.active_model_name or "standard") == key,
                "allowed": key in self.allowed_models,
                "weights_mb": weights_mb,
            }
        return {
            "active_model": self.active_model_name or "standard",
            "allowed_models": list(self.allowed_models),
            "resident_models": list(self.loaded_models.keys()),
            "models": models_info,
            "memory": mem,
            "last_swap": self.last_swap_info,
        }

    # ------------------------------------------------------------------ Streaming Generation
    async def _stream_mlx(
        self,
        prompt: str,
        max_tokens: int,
        model_type: str,
        temp: float = 0.65,
        top_p: Optional[float] = None,
        min_p: Optional[float] = None,
        repetition_penalty: Optional[float] = None,
        static_prefix: Optional[str] = None,
    ) -> AsyncGenerator[str, None]:
        async with self.generation_lock:
            if model_type not in self.model_paths:
                model_type = "standard"

            prev_name = self.active_model_name
            prev_data = self.active_model_data
            try:
                model_data = self._get_model(model_type)
            except ImportError:
                model_data = None

            # Fallback to previous resident model or alternate slot if requested model fails
            if not model_data and prev_data:
                model_data = prev_data
                self.active_model_name = prev_name
                self.active_model_data = prev_data
            elif not model_data:
                alt = "bro" if model_type == "standard" else "standard"
                try:
                    model_data = self._get_model(alt)
                except Exception:
                    model_data = None

            if not model_data:
                yield "I am offline. The model failed to load."
                return

            target_model = model_data["model"]
            target_tokenizer = model_data["tokenizer"]
            stop_ids = model_data["stop_token_ids"]

            tokens_generated = 0
            current_text = ""

            eff_top_p = top_p if top_p is not None else self.active_sampling_config.get("top_p", 0.9)
            eff_min_p = min_p if min_p is not None else self.active_sampling_config.get("min_p", 0.05)
            eff_rep_pen = (
                repetition_penalty
                if repetition_penalty is not None
                else self.active_sampling_config.get("repetition_penalty", 1.12)
            )

            from mlx_lm import stream_generate as mlx_stream_generate
            import mlx_lm.sample_utils as su

            try:
                sampler = su.make_sampler(temp=temp, top_p=eff_top_p, min_p=eff_min_p)
            except Exception:
                sampler = su.make_sampler(temp=temp)

            try:
                logits_processors = su.make_logits_processors(
                    repetition_penalty=eff_rep_pen,
                    repetition_context_size=100,
                )
            except Exception:
                logits_processors = None

            eff_static_prefix = (
                static_prefix if static_prefix is not None else getattr(self, "active_static_prefix", None)
            )
            prompt_input, cached_kv = self._prepare_cached_prompt(model_data, prompt, eff_static_prefix)
            gen_kwargs: dict[str, Any] = {
                "max_tokens": max_tokens,
                "sampler": sampler,
                "logits_processors": logits_processors,
            }
            if cached_kv is not None:
                gen_kwargs["prompt_cache"] = cached_kv

            gen = mlx_stream_generate(
                target_model,
                target_tokenizer,
                prompt_input,
                **gen_kwargs,
            )

            pending_tag_buf = ""
            for res in gen:
                token_id = res.token
                if token_id in stop_ids:
                    break

                text_chunk = pending_tag_buf + res.text
                pending_tag_buf = ""

                # ABORT ON MANDARIN: If the model starts hallucinating Chinese characters, stop immediately
                if re.search(r"[一-鿿]", text_chunk):
                    break

                # Hold back any trailing partial stop-tag prefix (Gemma <end_of_turn>/end_of_turn>, Qwen <|im_end|>)
                text_chunk, pending_tag_buf = _split_trailing_stop_prefix(text_chunk)

                current_text += text_chunk + pending_tag_buf

                should_stop = False
                for pattern in STOP_PATTERNS:
                    if pattern in current_text[-60:]:
                        if pattern in text_chunk:
                            text_chunk = text_chunk.split(pattern)[0]
                        pending_tag_buf = ""
                        should_stop = True
                        break

                if text_chunk:
                    cleaned_chunk = strip_leaked_template_tags(text_chunk)
                    if cleaned_chunk:
                        yield cleaned_chunk
                        tokens_generated += 1

                if should_stop:
                    break

                if tokens_generated % 4 == 0:
                    await asyncio.sleep(0)

            # Flush pending_tag_buf only if it is NOT a stop tag or stop-tag fragment
            if pending_tag_buf:
                low_buf = pending_tag_buf.strip()
                if not any(low_buf.startswith(p) for p in _DISCARD_TAIL_PREFIXES) and low_buf not in {"<", "<|", "|"}:
                    cleaned_tail = strip_leaked_template_tags(pending_tag_buf)
                    if cleaned_tail:
                        yield cleaned_tail

    # --------------------------------------------------- OpenAI-compatible
    def remote_model_name(self, model_type: str) -> str:
        return getattr(config, "LLM_MODEL_BRO", "") if model_type == "bro" else getattr(config, "LLM_MODEL_STANDARD", "")

    async def _stream_openai(
        self, messages: list[dict], max_tokens: int, temp: float, model_type: str
    ) -> AsyncGenerator[str, None]:
        import httpx

        model_name = self.remote_model_name(model_type)
        base_url = getattr(config, "LLM_BASE_URL", "")
        api_key = getattr(config, "LLM_API_KEY", "")
        if not base_url or not model_name:
            print("LLM_BASE_URL / LLM_MODEL_* not configured for the openai backend.")
            yield "The model endpoint is not configured on this server."
            return

        headers = {"Content-Type": "application/json"}
        if api_key:
            headers["Authorization"] = f"Bearer {api_key}"
        payload = {
            "model": model_name,
            "messages": messages,
            "stream": True,
            "temperature": temp,
            "max_tokens": min(max_tokens, config.LLM_MAX_TOKENS),
        }

        stripper = _ThinkStripper()
        timeout = httpx.Timeout(connect=10.0, read=90.0, write=20.0, pool=10.0)
        try:
            async with httpx.AsyncClient(timeout=timeout) as client:
                async with client.stream(
                    "POST", f"{base_url}/chat/completions", headers=headers, json=payload
                ) as resp:
                    if resp.status_code != 200:
                        print(f"LLM endpoint returned HTTP {resp.status_code}")
                        yield "The model is temporarily unavailable. Please try again in a moment."
                        return
                    async for line in resp.aiter_lines():
                        if not line or not line.startswith("data:"):
                            continue
                        data = line[5:].strip()
                        if data == "[DONE]":
                            break
                        try:
                            delta = json.loads(data)["choices"][0].get("delta", {}).get("content")
                        except (ValueError, KeyError, IndexError):
                            continue
                        if not delta:
                            continue
                        cleaned = stripper.feed(delta)
                        if cleaned:
                            yield cleaned
            tail = stripper.flush()
            if tail:
                yield tail
        except httpx.HTTPError as e:
            print(f"LLM endpoint error: {type(e).__name__}")
            yield "The model is temporarily unavailable. Please try again in a moment."

    # ------------------------------------------------------------- public
    async def stream_generate(
        self,
        prompt: Optional[str] = None,
        max_tokens: int = 512,
        temp: float = 0.65,
        top_p: Optional[float] = None,
        min_p: Optional[float] = None,
        repetition_penalty: Optional[float] = None,
        model_type: str = "standard",
        messages: Optional[list[dict]] = None,
        static_prefix: Optional[str] = None,
    ) -> AsyncGenerator[str, None]:
        if top_p is not None:
            self.active_sampling_config["top_p"] = top_p
        if min_p is not None:
            self.active_sampling_config["min_p"] = min_p
        if repetition_penalty is not None:
            self.active_sampling_config["repetition_penalty"] = repetition_penalty
        self.active_static_prefix = static_prefix
        if config.LLM_BACKEND == "openai":
            async for chunk in self._stream_openai(messages or [], max_tokens, temp, model_type):
                yield chunk
        else:
            async for chunk in self._stream_mlx(
                prompt or "",
                max_tokens,
                model_type,
                temp=temp,
            ):
                yield chunk


llm_service = LLMService()
