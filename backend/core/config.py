"""
Central runtime configuration for the ENO Open-Source Local Living Entity Backend.

Runs 100% locally on Apple Silicon (MLX inference, embedded Qdrant, SQLite)
and supports companion connections (Web UI, Flutter iOS/Android app, Cozmo bridge).
"""
import os
import secrets
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[2]


def _load_dotenv(path: Path) -> None:
    if not path.is_file():
        return
    for raw in path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        delimiter = None
        if "=" in line and ":" in line:
            eq_idx = line.find("=")
            col_idx = line.find(":")
            delimiter = "=" if eq_idx < col_idx else ":"
        elif "=" in line:
            delimiter = "="
        elif ":" in line:
            delimiter = ":"
        else:
            continue
        key, _, value = line.partition(delimiter)
        key = key.strip()
        value = value.strip().strip('"').strip("'")
        if key:
            os.environ.setdefault(key, value)


_load_dotenv(PROJECT_ROOT / ".env")


def _bool(name: str, default: bool = False) -> bool:
    val = os.getenv(name)
    if val is None:
        return default
    return val.strip().lower() in {"1", "true", "yes", "on"}


def _csv(name: str, default: str) -> list[str]:
    return [p.strip() for p in os.getenv(name, default).split(",") if p.strip()]


# --- Runtime Mode -------------------------------------------------------
ENO_MODE = os.getenv("ENO_MODE", "local").strip().lower()
if ENO_MODE not in {"local", "cloud"}:
    ENO_MODE = "local"
ENO_TESTING = _bool("ENO_TESTING", default=False)

# Host network binding (0.0.0.0 allows Flutter mobile companion on LAN to connect;
# override with ENO_HOST=127.0.0.1 for loopback-only)
BACKEND_HOST = os.getenv("ENO_HOST", "0.0.0.0")
BACKEND_PORT = int(os.getenv("ENO_PORT", "8000"))

QUEUE_TIMEOUT_SECONDS = float(os.getenv("QUEUE_TIMEOUT_SECONDS", "60.0"))

# --- Storage & Database -------------------------------------------------
STORAGE_DIR = Path(os.getenv("STORAGE_DIR") or PROJECT_ROOT / "storage")


def _normalize_db_url(url: str) -> str:
    if url.startswith("postgres://"):
        return "postgresql://" + url[len("postgres://"):]
    return url


DATABASE_URL = _normalize_db_url(
    os.getenv("DATABASE_URL") or f"sqlite:///{STORAGE_DIR}/db/eno.db"
)


# --- Local Auth & Companion Pairing -------------------------------------
def _resolve_jwt_secret() -> str:
    env_secret = os.getenv("JWT_SECRET", "").strip()
    if env_secret:
        return env_secret
    try:
        os.makedirs(STORAGE_DIR, exist_ok=True)
        secret_file = STORAGE_DIR / ".jwt_secret"
        if secret_file.is_file():
            saved = secret_file.read_text(encoding="utf-8").strip()
            if saved:
                return saved
        generated = secrets.token_urlsafe(32)
        with open(secret_file, "x", encoding="utf-8", opener=lambda path, flags: os.open(path, flags, 0o600)) as f:
                f.write(generated)
        return generated
    except OSError as exc:
        raise RuntimeError("Cannot initialize signing secret in local storage") from exc


JWT_SECRET = _resolve_jwt_secret()
JWT_ALGORITHM = "HS256"
ACCESS_TOKEN_EXPIRE_MINUTES = 60 * 24 * 365  # 1 year for paired companion devices

# Require pairing token for non-loopback LAN devices (default True)
REQUIRE_PAIRING_FOR_LAN = _bool("ENO_REQUIRE_PAIRING_FOR_LAN", default=False)

# CORS Configuration
DEFAULT_CORS_ORIGINS = [
    "http://localhost:3000",
    "http://127.0.0.1:3000",
    "http://localhost:8000",
    "http://127.0.0.1:8000",
]
_env_cors = os.getenv("CORS_ORIGINS")
if _env_cors:
    CORS_ORIGINS = [p.strip() for p in _env_cors.split(",") if p.strip()]
else:
    CORS_ORIGINS = ["*"]

# --- Local Attachment Limits --------------------------------------------
MAX_ATTACHMENT_SIZE_MB = int(os.getenv("MAX_ATTACHMENT_SIZE_MB", "50"))
MAX_ATTACHMENT_SIZE_BYTES = MAX_ATTACHMENT_SIZE_MB * 1024 * 1024
MAX_FILES_PER_MESSAGE = int(os.getenv("MAX_FILES_PER_MESSAGE", "10"))
_daily_attachment_uploads = os.getenv("DAILY_ATTACHMENT_UPLOADS")
DAILY_ATTACHMENT_UPLOADS = (
    int(_daily_attachment_uploads)
    if _daily_attachment_uploads
    else None
)


def get_attachment_limits() -> dict:
    return {
        "max_attachment_size_mb": MAX_ATTACHMENT_SIZE_MB,
        "max_attachment_size_bytes": MAX_ATTACHMENT_SIZE_BYTES,
        "max_files_per_message": MAX_FILES_PER_MESSAGE,
        "daily_attachment_uploads": DAILY_ATTACHMENT_UPLOADS,
    }


# --- Inference (Local MLX or Cloud OpenAI-Compatible) -------------------
_default_llm_backend = "openai" if ENO_MODE == "cloud" else "mlx"
LLM_BACKEND = os.getenv("LLM_BACKEND", _default_llm_backend).strip().lower()
if LLM_BACKEND not in {"mlx", "openai"}:
    LLM_BACKEND = _default_llm_backend
LLM_MAX_TOKENS = int(os.getenv("LLM_MAX_TOKENS", "512"))

# Optional colon-separated directories for discovering local model folders
ENO_MODELS_DIR = os.getenv("ENO_MODELS_DIR", "").strip()

# OpenAI-compatible cloud endpoint settings (used when LLM_BACKEND=openai)
LLM_BASE_URL = os.getenv("LLM_BASE_URL", "").strip().rstrip("/")
LLM_API_KEY = os.getenv("LLM_API_KEY", "").strip()
LLM_MODEL_STANDARD = os.getenv("LLM_MODEL_STANDARD", "").strip()
LLM_MODEL_BRO = os.getenv("LLM_MODEL_BRO", "").strip() or LLM_MODEL_STANDARD

# Default MLX LLM models (tuned for Apple Silicon M-series 16 GB unified memory)
ENO_STANDARD_MODEL = os.getenv(
    "ENO_STANDARD_MODEL",
    "mlx-community/Qwen2.5-7B-Instruct-4bit",
)
ENO_BRO_MODEL = os.getenv(
    "ENO_BRO_MODEL",
    "mlx-community/Llama-3.2-3B-Instruct-4bit",
)
ENO_FAST_MODEL = os.getenv(
    "ENO_FAST_MODEL",
    "mlx-community/gemma-2-2b-it-4bit",
)

# Local STT (mlx_whisper) — whisper-base-mlx or whisper-large-v3-turbo
STT_MODEL = os.getenv("STT_MODEL", "mlx-community/whisper-large-v3-turbo")

# --- Living Entity (Inner Life Engine) ----------------------------------
LIFE_ENGINE_ENABLED = _bool("ENO_LIFE_ENGINE", default=True)
LIFE_TICK_INTERVAL_SECONDS = float(os.getenv("ENO_LIFE_TICK_SECONDS", "15.0"))
LIFE_SPONTANEOUS_COOLDOWN_SECONDS = float(os.getenv("ENO_SPONTANEOUS_COOLDOWN_SECONDS", "300.0"))

# --- Full Local Stack ---------------------------------------------------
LOCAL_STACK_ENABLED = True
URL_AUGMENT_ENABLED = _bool("ENO_ENABLE_URL_AUGMENT", default=False)
