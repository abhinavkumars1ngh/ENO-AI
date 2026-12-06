import io
import json
import logging
import os
import re
import wave
from pathlib import Path
from typing import Any, Protocol, cast
from collections.abc import Iterator
import numpy as np

class SpeechResult(Protocol):
    audio: Any  # MLX/numpy arrays meet at np.asarray at this boundary.
    sample_rate: int


class SpeechModel(Protocol):
    def generate(self, **kwargs: Any) -> Iterator[SpeechResult]: ...


logger = logging.getLogger(__name__)

# Regex to strip emojis and pictographs before TTS synthesis
_EMOJI_RE = re.compile(
    "["
    "\U0001F600-\U0001F64F"
    "\U0001F300-\U0001F5FF"
    "\U0001F680-\U0001F6FF"
    "\U0001F700-\U0001F77F"
    "\U0001F780-\U0001F7FF"
    "\U0001F800-\U0001F8FF"
    "\U0001F900-\U0001F9FF"
    "\U0001FA00-\U0001FA6F"
    "\U0001FA70-\U0001FAFF"
    "\U00002702-\U000027B0"
    "\U000024C2-\U0001F251"
    "]+",
    flags=re.UNICODE,
)

CONFIG_FILE_PATH = Path(__file__).resolve().parent.parent / "config" / "voice_descriptions.json"


def clean_text_for_tts(text: str) -> str:
    """Strip template stop tags, mood tags, stage directions, markdown, signatures, and emojis before TTS."""
    if not text:
        return ""
    text = re.sub(
        r"(?:<\|?(?:im_end|im_start|endoftext|eot_id)\|?>?|\|?(?:im_end|im_start)\|?>|<?(?:end_of_turn|start_of_turn|eos)>?|<end(?:_of(?:_turn)?)?|<start(?:_of(?:_turn)?)?|<\|(?:im|end)?)",
        "",
        text,
        flags=re.IGNORECASE,
    )
    text = re.sub(r"\[MOOD:\s*[A-Za-z]+(?:\s*\|\s*NAME:\s*[^\]\n]+)?\]?", "", text, flags=re.IGNORECASE)
    text = re.sub(r"\[(?:CRITICAL|SYSTEM|DIRECTIVE|USER).*?\]", "", text, flags=re.IGNORECASE)
    text = re.sub(
        r"[\*\(\[](?:laughs|sighs|chuckles|giggles|gasps|grins|smiles|pauses|snickers|whispers|clears throat|groans|coughs|winks|shrugs|nods)[^\*\)\]]*[\*\)\]]",
        "",
        text,
        flags=re.IGNORECASE,
    )
    text = re.sub(r"(?:\s*[—–-]{1,2}\s*Eno\s*)$", "", text, flags=re.IGNORECASE)
    text = _EMOJI_RE.sub("", text)
    text = re.sub(r"(?:\.{3,}|…)", ", ", text)
    text = re.sub(r"\s*(?:—|–|--)\s*", ", ", text)
    text = re.sub(r"[*_~`#|>[\]\(\)]", "", text)
    text = re.sub(r"\s+", " ", text).strip()
    return text


def split_into_sentence_chunks(text: str, max_words_per_chunk: int = 25) -> list[str]:
    """
    Split text into individual sentences on [.!?]+, handling common abbreviations,
    and cap each chunk at max_words_per_chunk words by splitting on sub-clause boundaries.
    Never sends a whole multi-sentence paragraph in a single call.
    """
    clean = clean_text_for_tts(text)
    if not clean:
        return []

    # Protect common abbreviations from premature splitting
    abbrevs = ["Mr.", "Mrs.", "Ms.", "Dr.", "Prof.", "Sr.", "Jr.", "vs.", "etc.", "e.g.", "i.e.", "p.m.", "a.m.", "P.M.", "A.M."]
    protected = clean
    for i, abb in enumerate(abbrevs):
        protected = protected.replace(abb, f"__ABB_{i}__")

    # Split on sentence boundaries: (. ! ?) followed by whitespace, uppercase letter, or end of string
    raw_sentences = re.split(r"(?<=[.!?])\s+", protected)

    # Restore abbreviations
    sentences: list[str] = []
    for s in raw_sentences:
        for i, abb in enumerate(abbrevs):
            s = s.replace(f"__ABB_{i}__", abb)
        s = s.strip()
        if s:
            sentences.append(s)

    if not sentences:
        sentences = [clean]

    # Sub-chunk sentences that exceed max_words_per_chunk
    final_chunks: list[str] = []
    for s in sentences:
        words = s.split()
        if len(words) <= max_words_per_chunk:
            final_chunks.append(s)
            continue

        # Split long sentence by secondary punctuation (; : , -)
        sub_clauses = re.split(r"(?<=[;:,—–])\s+", s)
        current_chunk: list[str] = []
        current_len = 0

        for clause in sub_clauses:
            clause_words = clause.split()
            if not clause_words:
                continue

            if current_len + len(clause_words) <= max_words_per_chunk:
                current_chunk.append(clause)
                current_len += len(clause_words)
            else:
                if current_chunk:
                    final_chunks.append(" ".join(current_chunk).strip())
                    current_chunk = []
                    current_len = 0

                # If a single clause itself exceeds max_words_per_chunk, hard-slice words
                if len(clause_words) > max_words_per_chunk:
                    for i in range(0, len(clause_words), max_words_per_chunk):
                        sliced = " ".join(clause_words[i : i + max_words_per_chunk])
                        final_chunks.append(sliced)
                else:
                    current_chunk.append(clause)
                    current_len = len(clause_words)

        if current_chunk:
            final_chunks.append(" ".join(current_chunk).strip())

    return [c for c in final_chunks if c.strip()]


def trim_audio_silence(audio: np.ndarray, sample_rate: int, threshold_db: float = -40.0) -> np.ndarray:
    """Trim leading and trailing silence/sub-audible noise from audio array, leaving 50ms padding."""
    if audio.size == 0:
        return audio

    abs_audio = np.abs(audio)
    max_val = float(np.max(abs_audio))
    if max_val < 1e-5:
        return audio

    threshold = max_val * (10.0 ** (threshold_db / 20.0))
    non_silent = np.where(abs_audio > threshold)[0]
    if len(non_silent) == 0:
        return audio

    pad = int(0.05 * sample_rate)
    start_idx = max(0, non_silent[0] - pad)
    end_idx = min(len(audio), non_silent[-1] + pad)
    return audio[start_idx:end_idx]


def check_noisy_tail(audio: np.ndarray, sample_rate: int, max_tail_sec: float = 0.8) -> bool:
    """
    Check if audio has a prolonged low-energy or noisy tail after the main speech has ended.
    Returns True if an unnatural runaway tail is detected.
    """
    if audio.size == 0:
        return False

    duration_sec = len(audio) / float(sample_rate)
    if duration_sec < 1.0:
        return False

    # Calculate RMS in 100ms frames
    frame_len = int(0.1 * sample_rate)
    num_frames = len(audio) // frame_len
    if num_frames < 3:
        return False

    rms_values = []
    for f in range(num_frames):
        seg = audio[f * frame_len : (f + 1) * frame_len]
        rms_values.append(np.sqrt(np.mean(seg**2)))

    rms_arr = np.array(rms_values)
    peak_rms = float(np.max(rms_arr))
    if peak_rms < 1e-4:
        return False

    # Audible speech threshold: ~8% of peak RMS (-22dB)
    audible_thresh = 0.08 * peak_rms
    audible_indices = np.where(rms_arr > audible_thresh)[0]
    if len(audible_indices) == 0:
        return False

    last_audible_frame = audible_indices[-1]
    tail_frames = num_frames - 1 - last_audible_frame
    tail_sec = tail_frames * 0.1

    # If tail exceeds max_tail_sec, check if the tail has non-negligible energy (noise/panting)
    if tail_sec > max_tail_sec:
        tail_audio = audio[(last_audible_frame + 1) * frame_len :]
        tail_rms = np.sqrt(np.mean(tail_audio**2))
        # If the tail is not dead silence (>1.5% peak RMS), it's a noisy/panting runaway tail
        if tail_rms > 0.015 * peak_rms:
            return True

    return False


def check_duration_guardrail(audio: np.ndarray, sample_rate: int, word_count: int) -> tuple[bool, str]:
    """
    Sanity check generated audio duration against expected speech rate (2.2 to 3.2 words/sec).
    Flags audio exceeding 1.6x expected duration or containing a long noisy tail.
    """
    duration_sec = len(audio) / float(sample_rate)
    wc = max(1, word_count)

    # Conversational speech benchmark: 2.2 words/sec minimum baseline
    # Add a base minimum duration of 0.75s to allow for expressive short single-word greetings
    expected_sec = max(0.75, wc / 2.2)
    max_allowed = 1.6 * expected_sec

    if duration_sec > max_allowed:
        return (
            False,
            f"Audio duration ({duration_sec:.2f}s) exceeded 1.6x expected ({max_allowed:.2f}s for {wc} words)",
        )

    if check_noisy_tail(audio, sample_rate):
        return (
            False,
            f"Audio has long low-energy/noisy tail (duration {duration_sec:.2f}s for {wc} words)",
        )

    return (True, "")


class VoiceService:
    def __init__(self, stt_model: str | None = None, tts_model: str | None = None):
        self.model_name = (
            stt_model
            or os.getenv("WHISPER_MODEL_PATH")
            or os.getenv("STT_MODEL")
            or self._resolve_best_local_whisper()
        )
        self.tts_model_name = tts_model or os.getenv("TTS_MODEL", "mlx-community/Kokoro-82M-bf16")
        self.default_voice = os.getenv("TTS_VOICE", "bm_george")
        self.voice_description = os.getenv("TTS_VOICE_DESCRIPTION", "")
        self.fallback_model_name = "mlx-community/Kokoro-82M-bf16"
        self.fallback_voice = "bm_george"
        self._models_cache: dict[str, SpeechModel] = {}
        self.voice_descriptions_config = self._load_descriptions_config()

        print(
            f"VoiceService initialized. STT={self.model_name}, "
            f"TTS={self.tts_model_name} (voice={self.default_voice}, fallback={self.fallback_model_name})"
        )

    @staticmethod
    def _resolve_best_local_whisper() -> str:
        """Resolves the fastest accurate local Whisper MLX snapshot available on disk."""
        hf_hub = Path.home() / ".cache" / "huggingface" / "hub"
        for repo in ("models--mlx-community--whisper-base-mlx", "models--mlx-community--whisper-small-mlx"):
            snaps = hf_hub / repo / "snapshots"
            if snaps.is_dir():
                for snap in sorted(snaps.iterdir(), reverse=True):
                    if (snap / "weights.npz").exists() or any(snap.glob("*.safetensors")):
                        return str(snap)
        local_tiny = Path(__file__).resolve().parent.parent.parent / "whisper-tiny-mlx"
        if local_tiny.is_dir():
            return str(local_tiny)
        return "mlx-community/whisper-base-mlx"

    def _load_descriptions_config(self) -> dict:
        """Load mood-keyed voice descriptions from JSON config."""
        config_path = os.getenv("VOICE_CONFIG_PATH") or str(CONFIG_FILE_PATH)
        try:
            if os.path.exists(config_path):
                with open(config_path, "r", encoding="utf-8") as f:
                    return json.load(f)
        except Exception as e:
            logger.warning(f"[VoiceService] Could not load voice descriptions config from {config_path}: {e}")

        # In-code fallback table if config file is not found
        return {
            "base_persona": "a warm, relaxed Australian man in his late twenties, clear Australian accent",
            "moods": {
                "greeting": "a warm, relaxed Australian man in his late twenties, clear Australian accent, delivering a bright and smiling greeting, friendly, enthusiastic, upbeat and engaging cadence",
                "happy": "a warm, relaxed Australian man in his late twenties, clear Australian accent, bright and smiling delivery, cheerful, warm, energetic conversational tone",
                "neutral": "a warm, relaxed Australian man in his late twenties, clear Australian accent, natural conversational tone, easygoing, friendly, unhurried pace",
                "sad": "a warm, relaxed Australian man in his late twenties, clear Australian accent, soft and slow delivery, gentle, compassionate, deeply supportive and comforting tone",
                "supportive": "a warm, relaxed Australian man in his late twenties, clear Australian accent, soft and slow delivery, reassuring, empathetic, caring and gentle tone",
                "playful": "a warm, relaxed Australian man in his late twenties, clear Australian accent, playful delivery, cheeky, amused, lighthearted and witty cadence",
                "joking": "a warm, relaxed Australian man in his late twenties, clear Australian accent, playful delivery, humorous, cheeky, lighthearted and chuckling cadence",
                "technical": "a warm, relaxed Australian man in his late twenties, clear Australian accent, clear and steady delivery, articulate, informative, composed and confident pace",
                "serious": "a warm, relaxed Australian man in his late twenties, clear Australian accent, clear and steady delivery, focused, calm, articulate and deliberate pace",
            },
            "default_mood": "neutral",
        }

    def get_voice_description(self, mood: str | None = None) -> str:
        """
        Return the VoiceDesign prompt for a given mood from the configuration table.
        Falls back to neutral when mood is missing, unknown, or empty.
        """
        if self.voice_description and not mood:
            return self.voice_description

        moods_table = self.voice_descriptions_config.get("moods", {})
        aliases = self.voice_descriptions_config.get("aliases", {})
        default_mood = self.voice_descriptions_config.get("default_mood", "neutral")

        if not mood:
            return moods_table.get(default_mood, "a warm, relaxed Australian man in his late twenties, natural conversational tone")

        key = mood.strip().lower()
        # Direct lookup
        if key in moods_table:
            return moods_table[key]

        # Check aliases
        if key in aliases and aliases[key] in moods_table:
            return moods_table[aliases[key]]

        # Partial substring matching (e.g. 'sad-user reply' -> 'sad', 'joke reply' -> 'joking')
        for m_key in moods_table:
            if m_key in key or key in m_key:
                return moods_table[m_key]

        return moods_table.get(default_mood, "a warm, relaxed Australian man in his late twenties, natural conversational tone")

    def strip_for_tts(self, text: str) -> str:
        return clean_text_for_tts(text)

    def _load_model_instance(self, model_name: str) -> SpeechModel:
        if model_name in self._models_cache:
            return self._models_cache[model_name]

        from mlx_audio.tts.utils import load_model
        from huggingface_hub import snapshot_download

        print(f"Loading TTS model weights for '{model_name}' (strictly local_files_only)...")
        # Enforce local_files_only to ensure no remote downloading occurs
        if os.path.exists(model_name):
            target_path = Path(model_name)
        else:
            target_path = Path(snapshot_download(model_name, local_files_only=True))

        # mlx_audio loads heterogeneous third-party model classes dynamically.
        # The service requires only their documented generator interface.
        model = cast(SpeechModel, load_model(target_path))
        self._models_cache[model_name] = model
        return model

    def _get_tts_model(self, model_override: str | None = None) -> tuple[SpeechModel, str]:
        target_name = model_override or self.tts_model_name
        try:
            return self._load_model_instance(target_name), target_name
        except Exception as e:
            print(f"Warning: Failed to load target TTS model '{target_name}': {e}. Falling back to '{self.fallback_model_name}'.")
            if target_name != self.fallback_model_name:
                try:
                    return self._load_model_instance(self.fallback_model_name), self.fallback_model_name
                except Exception as fb_err:
                    print(f"Critical: Failed to load fallback TTS model '{self.fallback_model_name}': {fb_err}")
                    raise fb_err
            raise e

    def warmup(self):
        """Warm up the active TTS model with a dummy generation to eliminate cold-start latency."""
        try:
            print(f"Warming up TTS model ({self.tts_model_name})...")
            self.synthesize_speech("Hi", voice=self.default_voice)
            print("TTS model warmed up successfully.")
        except Exception as e:
            print(f"TTS warmup warning (continuing): {e}")

    def warm_tts(self) -> bool:
        """Ensures the primary TTS model is loaded in memory and warmed up."""
        try:
            self._get_tts_model(self.tts_model_name)
            return True
        except Exception:
            return False

    def unload_tts(self) -> list[str]:
        """Unloads cached TTS models (Kokoro / Qwen3-TTS) and frees MLX Metal memory."""
        import gc

        unloaded = list(self._models_cache.keys())
        self._models_cache.clear()
        gc.collect()
        try:
            import mlx.core as mx
            if hasattr(mx, "clear_cache"):
                mx.clear_cache()
            elif hasattr(mx, "metal") and hasattr(mx.metal, "clear_cache"):
                mx.metal.clear_cache()
        except Exception:
            pass
        return unloaded

    def get_available_voices(self) -> dict:
        """Return active model status and curated list of voices for settings / picker UI."""
        return {
            "active_model": self.tts_model_name,
            "active_voice": self.default_voice,
            "voice_description": self.voice_description,
            "voices": [
                {"id": "bm_george", "name": "George (British - Baseline)", "gender": "male", "accent": "british"},
                {"id": "bm_daniel", "name": "Daniel (British - Warm)", "gender": "male", "accent": "british"},
                {"id": "bm_lewis", "name": "Lewis (British - Conversational)", "gender": "male", "accent": "british"},
                {"id": "am_liam", "name": "Liam (Young Male - Casual)", "gender": "male", "accent": "american"},
                {"id": "bm_george,am_liam", "name": "Aussie Blend (George + Liam)", "gender": "male", "accent": "blend"},
                {"id": "bm_daniel,am_adam", "name": "Warm Blend (Daniel + Adam)", "gender": "male", "accent": "blend"},
                {"id": "am_adam", "name": "Adam (Deep - Warm)", "gender": "male", "accent": "american"},
                {"id": "am_michael", "name": "Michael (Clear - Natural)", "gender": "male", "accent": "american"},
            ],
        }

    def transcribe_audio(self, audio_source: str | np.ndarray, *, raise_on_error: bool = False) -> str:
        # Ensure Homebrew binaries (e.g. /opt/homebrew/bin/ffmpeg) are reachable when launched from macOS GUI apps.
        cur_path = os.environ.get("PATH", "")
        for extra_bin in ("/opt/homebrew/bin", "/usr/local/bin"):
            if extra_bin not in cur_path.split(":"):
                cur_path = f"{extra_bin}:{cur_path}" if cur_path else extra_bin
        os.environ["PATH"] = cur_path

        try:
            import mlx_whisper

            print(f"Transcribing with {self.model_name}...")
            result = mlx_whisper.transcribe(
                audio_source,
                path_or_hf_repo=self.model_name,
                language="en",
                condition_on_previous_text=False,
            )
            transcript = result.get("text")
            text = transcript.strip() if isinstance(transcript, str) else ""
            # Filter out common Whisper silence / noise hallucinations
            hallucinations = {
                "you",
                "thank you.",
                "thank you",
                "thanks for watching.",
                "thanks for watching",
                "bye.",
                ".",
                "...",
                "subtitles by the amara.org community",
            }
            if text.lower() in hallucinations:
                return ""
            return text
        except ImportError as exc:
            print("mlx_whisper is not installed. Returning empty transcription.")
            if raise_on_error:
                raise RuntimeError("mlx_whisper is not installed") from exc
            return ""
        except Exception as e:
            print(f"Error during MLX transcription: {e}")
            if raise_on_error:
                raise
            return ""

    def _prepare_generation_kwargs(
        self,
        model,
        model_name: str,
        text: str,
        voice: str | None,
        speed: float,
        mood: str | None = None,
    ) -> tuple[dict, str]:
        chosen_voice = voice or self.default_voice
        gen_kwargs = {
            "text": text,
            "speed": speed,
        }
        name_lower = model_name.lower()
        if "kokoro" in name_lower:
            gen_kwargs["voice"] = chosen_voice
            gen_kwargs["lang_code"] = "b" if chosen_voice.startswith("b") else "a"
        elif "qwen3" in name_lower:
            # Drop CustomVoice candidate; VoiceDesign is the single supported Qwen3 path
            tts_type = getattr(getattr(model, "config", None), "tts_model_type", "voice_design")
            if tts_type == "voice_design":
                gen_kwargs["instruct"] = self.get_voice_description(mood)
            gen_kwargs["stream"] = True
        elif "csm" in name_lower or "sesame" in name_lower:
            gen_kwargs["voice"] = chosen_voice or "conversational_a"
            gen_kwargs["stream"] = True
        else:
            if chosen_voice:
                gen_kwargs["voice"] = chosen_voice
        return gen_kwargs, chosen_voice

    def _generate_with_fallback(
        self,
        chunk_text: str,
        speed: float,
    ) -> tuple[np.ndarray, int]:
        """Fall back to Kokoro baseline voice for a specific sentence chunk upon Qwen3 failure."""
        fb_model, fb_name = self._get_tts_model(self.fallback_model_name)
        fb_kwargs, _ = self._prepare_generation_kwargs(
            fb_model, fb_name, chunk_text, self.fallback_voice, speed
        )
        chunks = []
        sample_rate = getattr(fb_model, "sample_rate", 24000)
        for res in fb_model.generate(**fb_kwargs):
            arr = np.asarray(res.audio, dtype=np.float32).flatten()
            if arr.size > 0:
                chunks.append(arr)
            if getattr(res, "sample_rate", None):
                sample_rate = int(res.sample_rate)

        if not chunks:
            return np.array([], dtype=np.float32), sample_rate

        audio = np.concatenate(chunks)
        return trim_audio_silence(audio, sample_rate), sample_rate

    def _synthesize_chunk(
        self,
        chunk_text: str,
        voice: str | None = None,
        speed: float = 1.04,
        mood: str | None = None,
        model_name: str | None = None,
    ) -> tuple[np.ndarray, int]:
        """
        Synthesize an individual sentence chunk with hallucination guardrails:
        - Word count based max_tokens capping (~0.45s/word + 1s margin)
        - Reduced temperature (0.7) and top_p (0.9)
        - Duration check (>1.6x expected) and noisy tail check
        - Retry once with lower temperature (0.4) on failure
        - Fallback to Kokoro for this chunk if retry also fails
        """
        model, actual_model_name = self._get_tts_model(model_name)
        name_lower = actual_model_name.lower()
        is_qwen = "qwen3" in name_lower
        word_count = max(1, len(re.findall(r"\b\w+\b", chunk_text)))

        if not is_qwen:
            # Baseline / Kokoro generation
            gen_kwargs, _ = self._prepare_generation_kwargs(
                model, actual_model_name, chunk_text, voice, speed, mood=mood
            )
            chunks = []
            sample_rate = getattr(model, "sample_rate", 24000)
            for res in model.generate(**gen_kwargs):
                arr = np.asarray(res.audio, dtype=np.float32).flatten()
                if arr.size > 0:
                    chunks.append(arr)
                if getattr(res, "sample_rate", None):
                    sample_rate = int(res.sample_rate)

            if not chunks:
                return np.array([], dtype=np.float32), sample_rate

            audio = np.concatenate(chunks)
            return trim_audio_silence(audio, sample_rate), sample_rate

        # Guardrailed Qwen3 VoiceDesign synthesis with retry and Kokoro fallback
        max_sec = (word_count * 0.45) + 1.0
        # 12.5 codec tokens per second for Qwen3 12Hz
        chunk_max_tokens = max(25, int(np.ceil(max_sec * 12.5)))

        attempts = [
            {"temp": 0.7, "top_p": 0.9, "desc": "standard"},
            {"temp": 0.4, "top_p": 0.8, "desc": "retry_lower_temp"},
        ]

        for att_idx, att in enumerate(attempts):
            try:
                gen_kwargs, _ = self._prepare_generation_kwargs(
                    model, actual_model_name, chunk_text, voice, speed, mood=mood
                )
                gen_kwargs["max_tokens"] = chunk_max_tokens
                gen_kwargs["temperature"] = att["temp"]
                gen_kwargs["top_p"] = att["top_p"]
                gen_kwargs["repetition_penalty"] = 1.1

                chunks = []
                sample_rate = getattr(model, "sample_rate", 24000)
                for res in model.generate(**gen_kwargs):
                    arr = np.asarray(res.audio, dtype=np.float32).flatten()
                    if arr.size > 0:
                        chunks.append(arr)
                    if getattr(res, "sample_rate", None):
                        sample_rate = int(res.sample_rate)

                if not chunks:
                    logger.warning(
                        f"[VoiceService] Qwen3 produced empty audio chunk on attempt {att_idx + 1}."
                    )
                    continue

                audio = np.concatenate(chunks)
                audio = trim_audio_silence(audio, sample_rate)

                valid, reason = check_duration_guardrail(audio, sample_rate, word_count)
                if valid:
                    return audio, sample_rate

                logger.warning(
                    f"[VoiceService] Guardrail triggered on attempt {att_idx + 1} ({att['desc']}): {reason}. "
                    f"Chunk: '{chunk_text[:35]}...'"
                )
            except Exception as e:
                logger.warning(
                    f"[VoiceService] Error in Qwen3 generation attempt {att_idx + 1}: {e}"
                )

        # Both attempts failed guardrails or errored -> Fall back to Kokoro for this chunk
        logger.warning(
            f"[VoiceService] Qwen3 VoiceDesign failed guardrails after retry. "
            f"Falling back to Kokoro ({self.fallback_voice}) for chunk: '{chunk_text[:35]}...'"
        )
        return self._generate_with_fallback(chunk_text, speed)

    def synthesize_speech(
        self,
        text: str,
        output_path: str | None = None,
        voice: str | None = None,
        speed: float = 1.04,
        play_audio: bool = False,
        model_name: str | None = None,
        mood: str | None = None,
    ) -> bytes:
        """
        Synthesize speech per sentence chunk with hallucination guardrails,
        concatenate results, and return complete 16-bit PCM WAV bytes.
        """
        clean = clean_text_for_tts(text)
        if not clean:
            return b""

        sentence_chunks = split_into_sentence_chunks(clean, max_words_per_chunk=25)
        if not sentence_chunks:
            return b""

        audio_parts: list[np.ndarray] = []
        sample_rate = 24000

        for chunk in sentence_chunks:
            arr, sr = self._synthesize_chunk(
                chunk_text=chunk,
                voice=voice,
                speed=speed,
                mood=mood,
                model_name=model_name,
            )
            if arr.size > 0:
                audio_parts.append(arr)
                sample_rate = sr

        if not audio_parts:
            return b""

        # Concatenate sentence audio parts with a brief natural inter-sentence pause (50ms)
        if len(audio_parts) > 1:
            pause = np.zeros(int(0.05 * sample_rate), dtype=np.float32)
            interleaved: list[np.ndarray] = []
            for i, part in enumerate(audio_parts):
                interleaved.append(part)
                if i < len(audio_parts) - 1:
                    interleaved.append(pause)
            audio_f32 = np.concatenate(interleaved)
        else:
            audio_f32 = audio_parts[0]

        if play_audio:
            try:
                import sounddevice as sd

                sd.play(audio_f32, samplerate=sample_rate)
                sd.wait()
            except Exception as e:
                print(f"Audio playback warning: {e}")

        pcm16 = np.clip(audio_f32 * 32767.0, -32768, 32767).astype(np.int16)
        buf = io.BytesIO()
        with wave.open(buf, "wb") as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(sample_rate)
            wf.writeframes(pcm16.tobytes())

        wav_bytes = buf.getvalue()
        if output_path:
            with open(output_path, "wb") as f:
                f.write(wav_bytes)
        return wav_bytes

    def synthesize_stream(
        self,
        text: str,
        voice: str | None = None,
        speed: float = 1.04,
        model_name: str | None = None,
        mood: str | None = None,
    ):
        """
        Yield streaming audio chunks sentence-by-sentence as self-contained WAV segments
        for immediate incremental playback without paragraph delay or runaway hallucination.
        """
        clean = clean_text_for_tts(text)
        if not clean:
            return

        sentence_chunks = split_into_sentence_chunks(clean, max_words_per_chunk=25)
        if not sentence_chunks:
            return

        for chunk in sentence_chunks:
            arr, sr = self._synthesize_chunk(
                chunk_text=chunk,
                voice=voice,
                speed=speed,
                mood=mood,
                model_name=model_name,
            )
            if arr.size == 0:
                continue

            pcm16 = np.clip(arr * 32767.0, -32768, 32767).astype(np.int16)
            buf = io.BytesIO()
            with wave.open(buf, "wb") as wf:
                wf.setnchannels(1)
                wf.setsampwidth(2)
                wf.setframerate(sr)
                wf.writeframes(pcm16.tobytes())
            yield buf.getvalue()


voice_service = VoiceService()
