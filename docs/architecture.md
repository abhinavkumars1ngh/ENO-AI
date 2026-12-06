# ENO Architecture

ENO is structured around a single principle: **ship the open infrastructure, keep personal intelligence and credentials under the user's control**.

## High-level topology

```text
ENO-AI/
├── apps/
│   ├── server_mac/          # macOS Flutter menu-bar app & backend supervisor
│   └── client_mobile/       # iOS & Android Flutter client (voice, text, camera, local/cloud)
├── backend/
│   ├── core/                # Config, SQLite/SQLAlchemy DB, JWT/local auth, network guards
│   ├── mobile/              # Dual-listener TLS gateway, protocol, pairing, model registry, Tailscale
│   ├── models/              # ORM schema (users, conversations, messages, memories, paired devices)
│   ├── services/            # MLX & OpenAI-compatible LLM streaming, Whisper/Kokoro voice service
│   └── tests/               # Contract, security, lifecycle, gateway, and dual-mode tests
├── packages/
│   └── eno_core/            # Shared Dart protocol models, PCM framing, TLS-pinned WS client
├── configs/                 # Safe example YAML configs (local & cloud)
├── deployment/              # Dockerfile & docker-compose.yml for self-hosted cloud gateway
├── scripts/                 # Contract generator, iOS/Android build & signing helpers
└── docs/                    # Protocol spec, shared JSON fixtures, Mac/iOS/Tailscale/Cloud guides
```

## Dual-mode operation

ENO supports two independent operating modes through consistent interfaces:

1. **Local Mode (`ENO_MODE=local`, `LLM_BACKEND=mlx`)**:
   - `apps/server_mac` spawns `python -m backend.mobile.runtime` as an owned child process with `HF_HUB_OFFLINE=1` and `TRANSFORMERS_OFFLINE=1`.
   - Two listeners bind atomically before serving:
     - **Admin listener** (`127.0.0.1:<admin_port>`, default `8765`): loopback-only, protected by a per-launch random `ENO_ADMIN_TOKEN` (32+ chars) passed via environment and popped immediately at boot.
     - **Device listener** (`0.0.0.0:<device_port>`, default `8443`): TLS 1.2+ with a locally generated self-signed X.509 certificate (including LAN and Tailscale SANs). Only paired devices with valid per-device tokens may connect.
   - `LocalModelRegistry` scans `mlx_models/`, `models/`, `ENO_MODELS_DIR`, and `~/.cache/huggingface/hub` for complete local weights and exposes capabilities (`llm`, `vlm`, `stt`, `tts`) to both the Mac UI and paired phones.

2. **Cloud Mode**:
   - **Mobile direct cloud mode**: Users select Gemini, Groq, Anthropic Claude, OpenRouter, or ModelUXAI in `apps/client_mobile` and supply their own API key (stored in OS secure storage). Switching between Local and Cloud requires no code changes.
   - **Self-hosted cloud gateway (`ENO_MODE=cloud`, `LLM_BACKEND=openai`)**: Run `backend.mobile.runtime` on any Linux or Docker host pointing at an OpenAI-compatible `/v1/chat/completions` endpoint (`LLM_BASE_URL`, `LLM_API_KEY`, `LLM_MODEL_STANDARD`). Paired phones connect using the exact same WebSocket protocol.

## Shared protocol & contract fixtures

All device WebSocket control messages and binary PCM audio frames are specified in [protocol.md](protocol.md) and validated by shared fixtures in `docs/fixtures/device-v1/`. Both Dart (`packages/eno_core`) and Python (`backend/mobile/protocol.py`) run automated contract tests against the exact same fixtures.

## Security & privacy boundaries

- **No silent capture**: Camera requests always present an explicit user confirmation and shutter UI.
- **No public port forwarding**: Remote access uses Tailscale's private WireGuard tailnet (`tailscale serve`), never `tailscale funnel` or router port forwarding.
- **Bounded pairing boundary**: `PairingBoundary` enforces per-client rate limiting and strict request body limits before FastAPI parses JSON.
- **Event-only logging**: `runtime.py` uses an `EventOnly` log handler so tokens, request paths, and conversation payloads are never printed to stderr/stdout logs.
- **Public vs. private separation**: Proprietary fine-tuned weights, personal datasets, private prompts, and signing keys are never tracked in this repository.
