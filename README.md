<p align="center"><img src="assets/eno.png" width="108" height="108" alt="ENO’s brown pixel bear in a yellow collar"></p>

# ENO

[![Protocol checks](https://github.com/abhinavkumars1ngh/ENO-AI/actions/workflows/protocol.yml/badge.svg?branch=main)](https://github.com/abhinavkumars1ngh/ENO-AI/actions/workflows/protocol.yml)

I started ENO because I know how much it matters to feel heard. Sometimes you want to talk about a hard day. Sometimes what would help most is remembering one small thing for tomorrow. I want to build for both moments. My hope is for a society that puts people first, and this little bear is my way of working toward that.

— Abhinav, ENO’s creator

---

## What ENO is

**ENO** is an extensible, voice-first personal AI assistant infrastructure designed to put human agency and privacy first. You can run ENO completely locally on your own Apple Silicon Mac, connect over your private [Tailscale](https://tailscale.com) tailnet when away from home, or configure your own cloud-hosted inference providers — without depending on anyone else's personal servers, models, or API accounts.

This repository ships the **open infrastructure** that powers ENO:

- **`apps/server_mac`** — macOS Flutter menu-bar app (`Eno Server`) that supervises the local Python gateway, discovers installed models, manages Tailscale Serve, generates one-time QR pairing invitations, displays sanitized diagnostics, and revokes paired devices.
- **`apps/client_mobile`** — iOS & Android Flutter client with voice, text, camera sheet, iOS Shortcuts / App Intents, optional local Apple Health & Calendar/Reminders integrations, and seamless switching between **Local** (paired Mac / self-hosted gateway) and **Cloud** (user-configured API keys) modes.
- **`backend/`** — Python / FastAPI dual-mode inference gateway supporting local Apple Silicon MLX models (`LLM_BACKEND=mlx`) and OpenAI-compatible remote endpoints (`LLM_BACKEND=openai`), TLS-pinned WebSocket transport, per-device token auth, and SQLite persistence.
- **`packages/eno_core`** — Shared MIT-licensed Dart protocol models, binary PCM audio framing, TLS certificate-pinning / Tailscale Serve CA client, and cross-language contract tests against `docs/fixtures/device-v1`.

### Public infrastructure, private intelligence

Cloning this repository gives you the complete machinery to run, customize, and deploy your own ENO instance. It intentionally **excludes** the author's private fine-tuned weights, training datasets, proprietary persona prompts, personal memories, and private signing credentials. Generic demonstration prompts are included so you can run immediately and substitute your own models and prompts.

---

## Capability status

| Component | Status | Notes |
| --- | --- | --- |
| Device protocol v1 & Dart/Python contract tests | **Implemented** | Verified in CI (`packages/eno_core` + `backend/tests/test_mobile_contract.py`) |
| Mac menu-bar server (`apps/server_mac`) | **Implemented** | Process supervisor, QR pairing, TLS pinning, model selection, Tailscale Serve UI |
| Mobile app (`apps/client_mobile`) — iOS & Android | **Implemented** | Voice, text, camera sheet, Local + Cloud mode switching, secure credential storage |
| Local inference via MLX (Apple Silicon) | **Implemented** | Text (`mlx-lm`), optional vision (`mlx-vlm`), STT (`mlx-whisper`), TTS (`mlx-audio`) |
| Cloud inference (direct mobile & gateway) | **Implemented** | Mobile direct: Gemini, Groq, Claude, OpenRouter, ModelUXAI; Gateway: OpenAI-compatible |
| Private remote access via Tailscale / Tailnet | **Implemented** | Direct tailnet IP (pinned TLS) or `tailscale serve --https` (`.ts.net` CA) |
| iOS App Intents, Health & Calendar/Reminders | **Implemented (iOS)** | Requires user permission on device; Shortcuts templates included |
| iOS Picture-in-Picture floating pet & Live Activity | **Planned / Experimental** | Not yet enabled in this release |
| Android draw-over-apps floating bubble | **Planned** | Standard in-app mobile experience is implemented |

---

## Architecture overview

```mermaid
flowchart LR
    U["You"] -->|Voice, text or photo| M["ENO Mobile (iOS / Android)"]
    M -->|"Local Mode: TLS-pinned / Tailscale Serve WS"| S["ENO Gateway (Mac or Self-Hosted)"]
    S -->|"LLM_BACKEND=mlx"| L["Local MLX Models (Offline)"]
    S -->|"LLM_BACKEND=openai"| C1["Your OpenAI-Compatible Endpoint"]
    M -->|"Cloud Mode: HTTPS (Your API Key)"| C2["Gemini / Groq / Claude / OpenRouter"]
```

- **Local mode**: Phone pairs with your Mac over LAN Wi-Fi or your private Tailscale tailnet. The Mac binds the admin API to `127.0.0.1` only and serves paired devices over TLS on `--device-port` (default `8443`).
- **Cloud mode**: Either configure your own cloud provider API key directly in the mobile app (stored in iOS Keychain / Android Keystore) or deploy `backend/` in cloud mode (`ENO_MODE=cloud`, `LLM_BACKEND=openai`) using `deployment/docker-compose.yml`.

See [docs/architecture.md](docs/architecture.md) and [docs/protocol.md](docs/protocol.md) for full details.

---

## Prerequisites

- **Mac local inference host**: Apple Silicon Mac (M1/M2/M3/M4, 16 GB+ unified memory recommended), macOS 13+, Python 3.12 (arm64), Xcode (for building macOS/iOS apps), Flutter 3.38+ / Dart 3.10.7.
- **iOS physical device setup**: Mac with Xcode, CocoaPods, and an Apple ID (a **free** Apple ID works for personal 7-day device installs; a paid Apple Developer Program account is only needed for TestFlight or App Store distribution).
- **Android setup**: Android SDK + Flutter.
- **Remote access away from home (optional)**: Free [Tailscale](https://tailscale.com) account installed on both your Mac and your phone.

---

## 1. Mac setup (local backend + desktop app)

### A. Create the Python environment

```sh
git clone https://github.com/abhinavkumars1ngh/ENO-AI.git
cd ENO-AI

python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements-mac.txt
echo "$PWD/.venv/bin/python"
```

Copy `.env.example` to `.env` if you want to customize storage paths, model directories (`ENO_MODELS_DIR`), or cloud fallback settings.

### B. Download a local MLX model

ENO runs its backend with Hugging Face in offline mode (`HF_HUB_OFFLINE=1`). Download at least one compatible MLX model once (for example `mlx-community/gemma-2-2b-it-4bit`, ~1.5 GB, subject to its model license):

```sh
HF_HUB_DOWNLOAD_TIMEOUT=120 HF_HUB_ETAG_TIMEOUT=60 HF_HUB_DISABLE_XET=1 \
  .venv/bin/hf download mlx-community/gemma-2-2b-it-4bit \
  --local-dir mlx_models/gemma-2-2b-it-4bit
```

Any complete MLX model folder inside `mlx_models/`, `models/`, `ENO_MODELS_DIR`, or `~/.cache/huggingface/hub` is discovered automatically.

### C. Build and launch `Eno Server.app` (macOS desktop app)

```sh
cd apps/server_mac
flutter pub get --enforce-lockfile
flutter test
flutter build macos --release
open build/macos/Build/Products/Release/"Eno Server.app"
```

In **Eno Server**:
1. Set **Repository folder** to your `ENO-AI` checkout path.
2. Set **MLX Python interpreter** to the absolute `.venv/bin/python` path from step A.
3. Set **Address shown in QR** to your Mac's LAN IP (e.g., `192.168.1.x` — never `127.0.0.1` for a phone) or your Tailscale hostname/IP.
4. Click **Start backend**, choose an installed model under **Local models on this Mac**, and click **New QR invitation**.

See [docs/mac.md](docs/mac.md) for troubleshooting and manual CLI startup.

---

## 2. iOS setup (iPhone)

> **Important:** On an iPhone, `localhost` / `127.0.0.1` refers to the iPhone itself, not your Mac. Always pair using your Mac's LAN IP (same Wi-Fi) or your Tailscale MagicDNS hostname / Tailscale IP.

### Install on your iPhone with a free Apple ID

1. On your Mac, open Xcode → **Settings → Accounts** and sign in with your Apple ID.
2. Connect your iPhone by USB, unlock it, tap **Trust This Computer**, and enable **Settings → Privacy & Security → Developer Mode**.
3. Find your connected iPhone identifier:
   ```sh
   xcrun devicectl list devices
   ```
4. Find your Personal Team ID in Xcode (open `apps/client_mobile/ios/Runner.xcworkspace`, select the `Runner` target → **Signing & Capabilities** → choose your Personal Team; or note the 10-character Team ID).
5. Install the release build onto your iPhone:
   ```sh
   APPLE_TEAM_ID=YOUR_TEAM_ID IPHONE_ID=YOUR_DEVICE_ID ./scripts/install-iphone.sh
   ```
6. On your iPhone, go to **Settings → General → VPN & Device Management** and trust your developer profile.

Free personal profiles expire after 7 days; re-run the same command to renew in place without losing app data. For TestFlight distribution (requires a paid Apple Developer account), see [docs/iphone-distribution.md](docs/iphone-distribution.md).

### Pair the iPhone with your Mac (Local Mode) or configure Cloud Mode

- **Local Mode**: Open ENO → **Settings → Local Mode** → scan the QR code from **Eno Server** (or enter host, port, one-time token, and certificate fingerprint manually).
- **Cloud Mode**: Open ENO → **Settings → Cloud Mode** → choose a provider (Google Gemini, Groq, Anthropic Claude, OpenRouter, or ModelUXAI), enter your own API key and model ID, and save. Keys are stored in iOS Keychain via `flutter_secure_storage`.

---

## 3. Android setup

```sh
cd apps/client_mobile
flutter pub get --enforce-lockfile
flutter test
flutter build apk --release
```

Install the resulting APK from `apps/client_mobile/build/app/outputs/flutter-apk/app-release.apk` (or run `flutter run` with an Android device connected via ADB). To sign release APKs with your own keystore, see `scripts/sign-android-beta.sh`.

---

## 4. Tailscale (Tailnet) setup for remote access

To talk to your Mac's local models from your iPhone or Android phone over cellular or outside Wi-Fi **without ever opening router ports**:

1. Install **Tailscale** on your Mac and on your iPhone/Android phone, and sign both into the **same tailnet**.
2. In the [Tailscale Admin Console](https://login.tailscale.com/admin/dns), enable **MagicDNS** and **HTTPS Certificates** (required for Tailscale Serve `.ts.net` TLS).
3. Start **Eno Server** on your Mac. The gateway automatically detects Tailscale and includes your Mac's Tailscale IP and `.ts.net` MagicDNS name as TLS Subject Alternative Names (SANs).
4. Choose one of two private transport modes:
   - **Option A — Tailscale Serve HTTPS (recommended)**: In **Eno Server**, click **Enable Tailscale Serve** (or run `tailscale serve --bg --https=8443 https+insecure://127.0.0.1:8443`). Generate a QR invitation using your `<mac>.<tailnet>.ts.net` hostname. The phone connects with `TrustMode.tailscaleServeCa` (strict OS root CA + `.ts.net` verification).
   - **Option B — Direct Tailscale IP (`100.x.y.z`)**: Generate a QR invitation with your Mac's `100.x.y.z` Tailscale IP. The phone connects with `TrustMode.pinnedSelfSigned` (exact SHA-256 certificate pinning).

   But of course it may or may not work, so the best thing what I usually do is just copy the json(you will have an option to copy the value) and please do not revoke the connection as long as you are going to connect with that device again, just stop the backend and close it. More than enough :)

> ENO **never** enables `tailscale funnel` (public internet exposure). Your backend remains private to your tailnet.

For full details, CLI commands, and troubleshooting, see [docs/tailscale.md](docs/tailscale.md).

---

## 5. Cloud backend deployment (Docker / Linux)

You can also host the ENO gateway itself on any Linux server using an OpenAI-compatible inference provider:

```sh
cp .env.example .env
# Edit .env with ENO_MODE=cloud, LLM_BACKEND=openai, LLM_BASE_URL, LLM_API_KEY, LLM_MODEL_STANDARD, ENO_ADMIN_TOKEN
cd deployment
docker compose up -d --build
```

See [docs/cloud-deployment.md](docs/cloud-deployment.md) for full configuration and pairing instructions.

---

## Running tests locally

```sh
# 1. Shared Dart protocol & contract fixtures
cd packages/eno_core
dart pub get --enforce-lockfile
dart analyze --fatal-infos
dart test

# 2. Backend protocol, security, lifecycle & dual-mode tests
cd ../..
python3.12 -m pytest backend/tests

# 3. Mac desktop app tests
cd apps/server_mac
flutter pub get --enforce-lockfile
flutter analyze
flutter test

# 4. Mobile app tests
cd ../client_mobile
flutter pub get --enforce-lockfile
flutter analyze
flutter test
```

---

## Security & contributing

- Security policy and vulnerability reporting: [SECURITY.md](SECURITY.md)
- Contribution guidelines: [CONTRIBUTING.md](CONTRIBUTING.md)
- License: [MIT License](LICENSE). The ENO bear artwork (`assets/eno.png` and app launcher icons) is project artwork and is excluded from the MIT code license.
