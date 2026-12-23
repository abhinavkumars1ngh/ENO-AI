<p align="center"><img src="assets/eno.png" width="108" height="108" alt="ENO’s brown pixel bear in a yellow collar"></p>

# ENO

[![Protocol checks](https://github.com/abhinavkumars1ngh/ENO-AI/actions/workflows/protocol.yml/badge.svg?branch=main)](https://github.com/abhinavkumars1ngh/ENO-AI/actions/workflows/protocol.yml)
[![Download Android APK](https://img.shields.io/badge/Android-Download%20APK-3DDC84?logo=android&logoColor=white)](https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-AI.apk)

I started ENO because I know how much it matters to feel heard. Sometimes you want to talk about a hard day. Sometimes what would help most is remembering one small thing for tomorrow. I want to build for both moments. My hope is for a society that puts people first, and this little bear is my way of working toward that.

— Abhinav :)

---

## Download & Install (Quick Links)

| Platform | Direct Download / Install | Source Location | Full Guide |
| --- | --- | --- | --- |
| **Android** | **[Download `ENO-AI.apk` (Direct APK)](https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-AI.apk)** · [SHA-256](https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-AI.apk.sha256) · [All Releases](https://github.com/abhinavkumars1ngh/ENO-AI/releases) | [`apps/client_mobile/android/`](apps/client_mobile/android) (shared Flutter app in [`apps/client_mobile/`](apps/client_mobile)) | [Android guide](docs/android.md) |
| **iPhone (iOS)** | **No direct `.ipa` download** (Apple requires signing). Install free via Xcode with `./scripts/install-iphone.sh`, or upload to TestFlight with `./scripts/upload-testflight.sh` (paid Apple Developer account). | [`apps/client_mobile/ios/`](apps/client_mobile/ios) (shared Flutter app in [`apps/client_mobile/`](apps/client_mobile)) | [iOS guide](docs/iphone-distribution.md) |
| **macOS (Local Server)** | Build `Eno Server.app` from source on Apple Silicon (M1–M4). | [`apps/server_mac/`](apps/server_mac) + [`backend/`](backend) | [Mac guide](docs/mac.md) |
| **Cloud / Docker Gateway** | Self-host `backend/` with any OpenAI-compatible API via Docker Compose. | [`deployment/`](deployment) + [`backend/`](backend) | [Cloud guide](docs/cloud-deployment.md) |

> **Where is the Android app in this repo?**
> Both Android and iOS share the same Flutter codebase in **[`apps/client_mobile/`](apps/client_mobile)**:
> - Shared Dart UI & logic: [`apps/client_mobile/lib/`](apps/client_mobile/lib)
> - Android project: [`apps/client_mobile/android/`](apps/client_mobile/android)
> - iOS project: [`apps/client_mobile/ios/`](apps/client_mobile/ios)

---

## What ENO is

**ENO** is an extensible, voice-first personal AI assistant infrastructure designed to put human agency and privacy first. You can run ENO completely locally on your own Apple Silicon Mac, connect over your private [Tailscale](https://tailscale.com) tailnet when away from home, or configure your own cloud-hosted inference providers — without depending on anyone else's personal servers, models, or API accounts.

This repository ships the **open infrastructure** that powers ENO:

- **`apps/client_mobile`** — Cross-platform **Android + iOS** Flutter app with voice, text, camera sheet, native Generative UI cards, 5 persisted themes, a frosted 3×3 **ENO Space** folder menu, an interactive **Personal Wellbeing Space** (Google Health Connect, Direct BLE fitness band sync, Xiaomi Cloud, Apple Health, and Calendar/Reminders), and one-tap switching between **Cloud Mode** (your own API keys), **Mac Local Mode** (paired Mac / self-hosted gateway), and **InPhone Mode** (fully on-device Android inference via LiteRT-LM).
- **`apps/server_mac`** — macOS Flutter menu-bar app (`Eno Server`) that supervises the local Python gateway, discovers installed models, manages Tailscale Serve, generates one-time QR pairing invitations, displays sanitized diagnostics, and revokes paired devices.
- **`backend/`** — Python / FastAPI dual-mode inference gateway supporting local Apple Silicon MLX models (`LLM_BACKEND=mlx`) and OpenAI-compatible remote endpoints (`LLM_BACKEND=openai`), TLS-pinned WebSocket transport, per-device token auth, and SQLite persistence.
- **`packages/eno_core`** — Shared MIT-licensed Dart protocol models, binary PCM audio framing, TLS certificate-pinning / Tailscale Serve CA client, and cross-language contract tests against `docs/fixtures/device-v1`.

### Public infrastructure, private intelligence

Cloning this repository gives you the complete machinery to run, customize, and deploy your own ENO instance. It intentionally **excludes** the author's private fine-tuned weights, training datasets, proprietary persona prompts, personal memories, and private signing credentials. Generic demonstration prompts are included so you can run immediately and substitute your own models and prompts.

---

## What's new (latest: `v1.9.5`)

- **InPhone — Fully On-Device AI (Android)**: Run small language models (such as `LFM2.5-1.2B-Instruct` and `Gemma 3 1B IT`) directly on your phone via **Google AI Edge LiteRT-LM** with offline on-device speech recognition — no internet, Mac, or cloud API required after downloading a model.
- **Single-Surface Non-Blocking Dynamic Island (Android)**: One continuous, un-dimmed morphing overlay anchored around the camera cutout that keeps the living interactive ENO bear alive across listening, compact thinking, and speaking states while letting you keep using other apps normally. Supports Cloud, Mac Local, and offline InPhone modes plus live fitness tracking.
- **Personal Wellbeing Space & Interactive Detail Sheets (Android)**: Concentric-ring Wellness Hero, 2×2 pastel bento cards, 7/30/90-day History tab, and tappable detail sheets for **Sleep Report & Hypnogram** (4-stage Awake/REM/Core/Deep chart with Y-axis labels, composition bar, sleep score & efficiency), **24-Hour Heart Rate Curve**, and **Walking Steps & Activity**.
- **Direct Bluetooth (BLE) Fitness Band + Health Connect + Xiaomi Cloud (Android)**: Connect directly to supported BLE wearables (including Mi Smart Band 6 live 2s heart rate, real-time steps/calories/distance, AES-128 auth, and minute-by-minute sleep/HR/steps history sync with midnight rollover), alongside parallelized Google Health Connect queries with source filtering.
- **Minimalist Layered UI & 5-Theme Appearance Picker**: Decluttered top bar with a frosted top-right **3×3 ENO Space folder popup**, **5 persisted themes** (System, Warm Ivory, Forest Dark, OLED Midnight, Warm Espresso), and native **Generative UI** cards for code, tables, and flowcharts.

---

## Capability status

| Component | Status | Notes |
| --- | --- | --- |
| Device protocol v1 & Dart/Python contract tests | **Implemented** | Verified in CI (`packages/eno_core` + `backend/tests/test_mobile_contract.py`) |
| Android app (`apps/client_mobile/android`) & signed APK release | **Implemented** | Direct APK download via GitHub Releases; source build supported |
| iOS app (`apps/client_mobile/ios`) & install/TestFlight scripts | **Implemented** | Free personal Xcode install (`install-iphone.sh`) + TestFlight pipeline (`upload-testflight.sh`) |
| Mac menu-bar server (`apps/server_mac`) | **Implemented** | Process supervisor, QR pairing, TLS pinning, model selection, Tailscale Serve UI |
| Local inference via MLX (Apple Silicon) | **Implemented** | Text (`mlx-lm`), optional vision (`mlx-vlm`), STT (`mlx-whisper`), TTS (`mlx-audio`) |
| **InPhone** on-device inference via LiteRT-LM | **Implemented (Android)** | Fully offline on-device LLMs (`LFM2.5-1.2B`, `Gemma 3 1B`, etc.) + on-device STT |
| Cloud inference (direct mobile & gateway) | **Implemented** | Mobile direct: Gemini, Groq, Claude, OpenRouter, ModelUXAI; Gateway: OpenAI-compatible; Generative UI cards |
| Private remote access via Tailscale / Tailnet | **Implemented** | Direct tailnet IP (pinned TLS) or `tailscale serve --https` (`.ts.net` CA) |
| Living Mascot Engine, 2D physics & ENO's Space | **Implemented (iOS + Android)** | Local on-device Core Motion (iOS) & SensorManager (Android), 19 character states, TTS lip-sync, tiered reactions |
| Non-blocking Dynamic Island & Default Digital Assistant | **Implemented (Android)** | Single-surface morphing overlay around the camera cutout; Power/corner-swipe activation; works with Cloud, Mac Local & offline InPhone |
| Personal Wellbeing Space, BLE Band & Health Connect | **Implemented (Android)** | Direct BLE wearable sync (Mi Smart Band 6), parallelized Health Connect, Xiaomi Cloud, Sleep Hypnogram, 24h HR Curve, Steps & 7/30/90d History |
| Android Companion & Wellbeing Home Widgets | **Implemented (Android)** | ENO Mini (2×2), ENO Companion (4×2), ENO Wellbeing (4×3/4×4), and Ask ENO AI pill widget |
| Verified Google Calendar & Personal Planner ("Your Day") | **Implemented (Android)** | Prefers writable `com.google` calendars, read-back verified CRUD, origin badges & sync log |
| Minimalist 3×3 Space Folder & 5-Theme Appearance System | **Implemented (Android + iOS)** | Frosted top-right folder menu + System, Warm Ivory, Forest Dark, OLED Midnight & Warm Espresso themes |
| iOS App Intents, Health & Calendar/Reminders | **Implemented (iOS)** | Requires user permission on device; Shortcuts templates included |
| iOS In-App Floating Companion | **Implemented (iOS)** | Draggable in-app companion (iOS does not allow third-party overlays above unrelated apps) |
| iOS Picture-in-Picture floating pet & Live Activity | **Planned / Experimental** | Not yet enabled in this release |

---

## Architecture overview

```mermaid
flowchart LR
    U["You"] -->|Voice, text or photo| M["ENO Mobile (Android / iOS)"]
    M -->|"InPhone Mode (Android): Offline"| P["On-Device LiteRT-LM"]
    M -->|"Local Mode: TLS-pinned / Tailscale Serve WS"| S["ENO Gateway (Mac or Self-Hosted)"]
    S -->|"LLM_BACKEND=mlx"| L["Local MLX Models (Offline)"]
    S -->|"LLM_BACKEND=openai"| C1["Your OpenAI-Compatible Endpoint"]
    M -->|"Cloud Mode: HTTPS (Your API Key)"| C2["Gemini / Groq / Claude / OpenRouter"]
    W["BLE Band / Health Connect / Calendar"] -.->|"On-device context"| M
```

See [docs/architecture.md](docs/architecture.md) and [docs/protocol.md](docs/protocol.md) for full details.

---

## 1. Android Setup (Easiest {No seriously!!} Direct APK Download)

### Option A: Download & install the APK directly on your phone (no computer needed)

1. On your Android phone, tap the direct download link:
   - **[Download `ENO-AI.apk`](https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-AI.apk)**
   - Optional checksum: [`ENO-AI.apk.sha256`](https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-AI.apk.sha256)
2. Open the downloaded `ENO-AI.apk` from your notifications or **Files** app.
3. If Android asks for permission, tap **Settings** → enable **Allow from this source** → go back and tap **Install**.
4. Open **ENO AI** and choose your AI engine:
   - **Cloud Mode (fastest start)**: Pick a provider (Google Gemini, Groq, Anthropic Claude, OpenRouter, or ModelUXAI), paste your own API key and model ID, and start chatting immediately.
   - **InPhone Mode (100% offline on Android)**: Switch the AI engine to **InPhone**, download a curated LiteRT-LM model (such as `LFM2.5-1.2B-Instruct` or `Gemma 3 1B IT`), and run completely offline — including from the Dynamic Island.
   - **Mac Local Mode (private on your Mac)**: Complete [Section 3 (Mac Setup)](#3-mac-setup-local-backend--desktop-app) below, then scan the QR code from **Eno Server**.
5. **Optional — Dynamic Island Default Assistant, Home Widgets & Wellbeing Space**:
   - **Default Assistant**: Go to Android **Settings → Apps → Default apps → Digital assistant app** → choose **ENO AI**. Long-press the Power button, swipe up from a bottom corner, or long-press Home from any screen to summon the non-blocking ENO Dynamic Island while continuing to use other apps.
   - **Home Screen Widgets**: Long-press your home screen → **Widgets** → choose **ENO Mini (2×2)**, **ENO Companion (4×2)**, **ENO Wellbeing (4×3/4×4)**, or **Ask ENO AI**.
   - **Wellbeing Space**: Open the top-right **ENO Space** folder → **Wellbeing** to connect your BLE fitness band (e.g., Mi Smart Band 6), Google Health Connect, or Xiaomi Cloud and inspect your Sleep Hypnogram, 24h Heart Rate Curve, and Walking Steps.
   - Full details in [docs/android.md](docs/android.md).

### Option B: Build the Android APK from source

```sh
git clone https://github.com/abhinavkumars1ngh/ENO-AI.git
cd ENO-AI/apps/client_mobile
flutter pub get --enforce-lockfile
flutter test
flutter build apk --release
```

The APK is output to `apps/client_mobile/build/app/outputs/flutter-apk/app-release.apk`. See [docs/android.md](docs/android.md) for ADB install and custom keystore signing (`scripts/sign-android-beta.sh`).

---

## 2. iPhone (iOS) Setup (Too broke to push the app, please don't take this route)

> **Why isn't there a direct `.ipa` download button for iOS?**
> Unlike Android APKs, Apple does not allow stock iPhones to install unsigned `.ipa` files downloaded from a web link. Every iOS install must be signed by either your own free Apple ID via Xcode or distributed through Apple's TestFlight / App Store Connect (which requires a paid Apple Developer account). Public TestFlight links are not yet published.

> **Important:** On an iPhone, `localhost` / `127.0.0.1` refers to the iPhone itself, not your Mac. Always pair using your Mac's LAN IP (same Wi-Fi) or your Tailscale MagicDNS hostname / Tailscale IP.

### Option A: Install directly on your iPhone with a free Apple ID (recommended)

**Requirements:** A Mac with Xcode, CocoaPods, Flutter 3.38+, a USB cable, and any free Apple ID.

1. Open **Xcode → Settings → Accounts** on your Mac and sign in with your Apple ID.
2. Connect your iPhone via USB, unlock it, tap **Trust This Computer**, and enable **Settings → Privacy & Security → Developer Mode** on the iPhone.
3. Clone `ENO-AI` and find your connected iPhone's identifier:
   ```sh
   git clone https://github.com/abhinavkumars1ngh/ENO-AI.git
   cd ENO-AI
   xcrun devicectl list devices
   ```
4. Find your 10-character Personal Team ID in Xcode (open `apps/client_mobile/ios/Runner.xcworkspace`, select `Runner` → **Signing & Capabilities** → select your Personal Team).
5. Run the included one-command iPhone installer:
   ```sh
   APPLE_TEAM_ID=YOUR_TEAM_ID IPHONE_ID=YOUR_DEVICE_ID ./scripts/install-iphone.sh
   ```
6. On your iPhone, go to **Settings → General → VPN & Device Management** and trust your developer profile, then open **ENO**.

Free Apple ID profiles expire every 7 days; re-run the exact same command to renew in place without losing any app data.

### Option B: TestFlight pipeline (for enrolled Apple Developer teams)

If you have a paid Apple Developer Program account and an App Store CONTACT ME PLEASE!!!! I can't afford that yet ;-;

```sh
APPLE_TEAM_ID=ENROLLED_TEAM_ID BUILD_NUMBER=1 ./scripts/upload-testflight.sh
```

See [docs/iphone-distribution.md](docs/iphone-distribution.md) for full iOS details.

### After installing on iPhone

- **Cloud Mode**: Open **Settings → Cloud Mode** → choose a provider (Google Gemini, Groq, Anthropic Claude, OpenRouter, or ModelUXAI) and enter your own API key (stored securely in iOS Keychain).
- **Local Mode**: Open **Settings → Local Mode** → scan the QR code from **Eno Server** on your Mac (or enter host, port, token, and certificate fingerprint manually).

---

## 3. Mac Setup (Local Backend + Desktop App)

**Requirements:** Apple Silicon Mac (M1/M2/M3/M4, 16 GB+ RAM recommended), macOS 13+, Python 3.12 (arm64), Xcode, Flutter 3.38+ / Dart 3.10.7.

### A. Create the Python environment

```sh
git clone https://github.com/abhinavkumars1ngh/ENO-AI.git
cd ENO-AI

python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements-mac.txt
echo "$PWD/.venv/bin/python"
```

Copy [`.env.example`](.env.example) to `.env` if you want to customize storage paths, model directories (`ENO_MODELS_DIR`), or cloud fallback settings.

### B. Download a local MLX model

ENO runs its backend with Hugging Face in offline mode (`HF_HUB_OFFLINE=1`). Download at least one compatible MLX model once (for example `mlx-community/gemma-2-2b-it-4bit`, ~1.5 GB, subject to its model license):

```sh
HF_HUB_DOWNLOAD_TIMEOUT=120 HF_HUB_ETAG_TIMEOUT=60 HF_HUB_DISABLE_XET=1 \
  .venv/bin/hf download mlx-community/gemma-2-2b-it-4bit \
  --local-dir mlx_models/gemma-2-2b-it-4bit
```

Any complete MLX model folder inside `mlx_models/`, `models/`, `ENO_MODELS_DIR`, or `~/.cache/huggingface/hub` is discovered automatically.

### C. Build and launch `Eno Server.app`

```sh
cd apps/server_mac
flutter pub get --enforce-lockfile
flutter test
flutter build macos --release
open build/macos/Build/Products/Release/"Eno Server.app"
```

In **Eno Server**:
1. Set **Repository folder** to your `ENO-AI` checkout path.
2. Set **MLX Python interpreter** to the absolute `.venv/bin/python` path printed in step A.
3. Set **Address shown in QR** to your Mac's LAN IP (e.g., `192.168.1.x` — never `127.0.0.1` for a phone) or your Tailscale hostname/IP.
4. Click **Start backend**, choose an installed model under **Local models on this Mac**, and click **New QR invitation**.

See [docs/mac.md](docs/mac.md) for troubleshooting and manual CLI startup.

---

## 4. Tailscale (Tailnet) Setup for Remote Access

To talk to your Mac's local models from your iPhone or Android phone over cellular or outside Wi-Fi **without ever opening router ports**:

1. Install **Tailscale** on your Mac and on your phone, and sign both into the **same tailnet**.
2. In the [Tailscale Admin Console](https://login.tailscale.com/admin/dns), enable **MagicDNS** and **HTTPS Certificates** (required for Tailscale Serve `.ts.net` TLS).
3. Start **Eno Server** on your Mac. The gateway automatically detects Tailscale and adds your Tailscale IP and `.ts.net` MagicDNS name to its TLS certificate SANs.
4. Choose one of two private transport modes:
   - **Option A — Tailscale Serve HTTPS (recommended)**: In **Eno Server**, click **Enable Tailscale Serve** (or run `tailscale serve --bg --https=8443 https+insecure://127.0.0.1:8443`). Generate a QR invitation using your `<mac>.<tailnet>.ts.net` hostname.
   - **Option B — Direct Tailscale IP (`100.x.y.z`)**: Generate a QR invitation with your Mac's `100.x.y.z` Tailscale IP. The phone pins the exact SHA-256 certificate fingerprint.

   But of course it may or may not work, so the best thing what I usually do is just copy the json(you will have an option to copy the value) and please do not revoke the connection as long as you are going to connect with that device again, just stop the backend and close it. More than enough :)

> ENO **never** enables `tailscale funnel` (public internet exposure). Your backend remains private to your tailnet.

For full details and troubleshooting, see [docs/tailscale.md](docs/tailscale.md).

---

## 5. Cloud Backend Deployment (Docker / Linux)

You can also host the ENO gateway itself on any Linux server using an OpenAI-compatible inference provider:

```sh
cp .env.example .env
# Edit .env with ENO_MODE=cloud, LLM_BACKEND=openai, LLM_BASE_URL, LLM_API_KEY, LLM_MODEL_STANDARD, ENO_ADMIN_TOKEN
cd deployment
docker compose --env-file ../.env up -d --build
```

See [docs/cloud-deployment.md](docs/cloud-deployment.md) for full configuration and pairing instructions.

---

## Running tests locally

```sh
# 1. Repository isolation & link integrity
python3 scripts/check_repo_integrity.py

# 2. Shared Dart protocol & contract fixtures
cd packages/eno_core
dart pub get --enforce-lockfile
dart analyze --fatal-infos
dart test

# 3. Backend protocol, security, lifecycle & dual-mode tests
cd ../..
python3.12 -m pytest backend/tests

# 4. Mac desktop app tests
cd apps/server_mac
flutter pub get --enforce-lockfile
flutter analyze
flutter test

# 5. Android & iOS mobile app tests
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
