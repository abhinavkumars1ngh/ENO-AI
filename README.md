<p align="center">
  <img src="assets/eno.png" width="128" height="128" alt="ENO, a brown pixel bear in a yellow collar">
</p>

<h1 align="center">ENO</h1>

<p align="center">
  <strong>A voice-first AI companion, built to help people feel heard.</strong>
</p>

<p align="center">
  <a href="https://github.com/abhinavkumars1ngh/ENO-AI/actions/workflows/protocol.yml">
    <img src="https://github.com/abhinavkumars1ngh/ENO-AI/actions/workflows/protocol.yml/badge.svg?branch=main" alt="Protocol checks">
  </a>
  <a href="https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-AI.apk">
    <img src="https://img.shields.io/badge/Android-Download%20APK-3DDC84?logo=android&logoColor=white" alt="Download Android APK">
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="MIT License">
  </a>
  <a href="https://github.com/abhinavkumars1ngh/ENO-AI/releases">
    <img src="https://img.shields.io/github/v/release/abhinavkumars1ngh/ENO-AI?include_prereleases&label=Release" alt="Latest release">
  </a>
</p>

I started ENO because I know how much it matters to feel heard. Sometimes you want to talk about a hard day. Sometimes what would help most is remembering one small thing for tomorrow. I want to build for both moments.

My hope is for a society that puts people first, and this little bear is my way of working toward that.

**— Abhinav :)**

---

## Start here

| I want to... | Choose this |
| --- | --- |
| Use ENO on Android now | [Download the APK](#download-the-android-apk) |
| Use ENO on iPhone | [Build and install with Xcode](#install-on-iphone) |
| Keep text and voice processing on my Mac | [Set up Mac Local Mode](#set-up-mac-local-mode) |
| Use ENO away from home through my own network | [Configure Tailscale](#private-remote-access-with-tailscale) |
| Host ENO on my own server | [Deploy the Docker gateway](#deploy-the-docker-gateway) |
| Explore or contribute to the source | [Understand the architecture](#architecture) |

<details open>
<summary><strong>Which mode should I choose?</strong></summary>

| Mode | Runs with | Internet | API key needed | Best for |
| --- | --- | --- | --- | --- |
| **InPhone** | LiteRT-LM on Android | No, after model download | No | Private, offline conversations |
| **Mac Local** | MLX gateway on Apple Silicon | Only for the initial setup and optional downloads | No | Higher-quality local text, vision, STT, and TTS |
| **Cloud** | Gemini, Groq, Claude, OpenRouter, or ModelUXAI | Yes | Yes | Fastest setup and access to hosted models |
| **Self-hosted gateway** | OpenAI-compatible backend | Depends on provider | Depends on provider | Full control, Docker deployment, and custom endpoints |

</details>

---

## What is ENO?

ENO is an extensible, voice-first personal AI assistant infrastructure designed around **human agency, privacy, and control**.

It can run:

- completely on an Android phone;
- locally on Apple Silicon with MLX;
- privately over a Tailscale tailnet;
- through your own cloud or OpenAI-compatible provider.

### Public infrastructure, private intelligence

This repository contains the open infrastructure used to run and customize ENO. It intentionally excludes the author's private fine-tuned weights, training data, proprietary persona prompts, personal memories, and private signing credentials.

That means you can clone it, choose an open or hosted model, and give ENO your own persona and context without pretending the public demo is the author's private setup.

---

## Highlights

<table>
  <tr>
    <td><strong>Voice, text, and camera</strong><br>Talk to ENO, type naturally, or share a photo through the mobile interface.</td>
    <td><strong>On-device Android AI</strong><br>Run curated LiteRT-LM models completely offline after download.</td>
  </tr>
  <tr>
    <td><strong>Cloud or local</strong><br>Switch between hosted providers, a paired Mac, or on-device inference.</td>
    <td><strong>Tailscale access</strong><br>Reach a Mac gateway privately from your phone without public port forwarding.</td>
  </tr>
  <tr>
    <td><strong>Living mascot</strong><br>A 2D animated bear with character states, reactions, physics, and lip-synced speech.</td>
    <td><strong>Personal wellbeing</strong><br>Health data, fitness bands, calendars, reminders, and interactive history views.</td>
  </tr>
  <tr>
    <td><strong>Native generative UI</strong><br>Render code, tables, flowcharts, and useful detail cards in the app.</td>
    <td><strong>Open protocol</strong><br>Shared Dart/Python contracts, TLS-pinned transport, and cross-language tests.</td>
  </tr>
</table>

<details>
<summary><strong>Android platform features</strong></summary>

- Direct APK distribution
- LiteRT-LM on-device inference
- On-device speech recognition
- Non-blocking Dynamic Island-style companion
- 5 persisted appearance themes
- 3×3 frosted ENO Space folder
- ENO Mini, Companion, Wellbeing, and Ask ENO widgets
- Google Health Connect
- Direct BLE fitness band sync
- Xiaomi Cloud integration
- Verified Google Calendar and planner CRUD
- Sleep, heart-rate, steps, and history detail sheets

</details>

<details>
<summary><strong>iOS platform features</strong></summary>

- Shared Flutter codebase
- Free personal Apple ID installation with Xcode
- Optional TestFlight upload pipeline
- Apple Health and calendar/reminders integrations
- App Intents and Shortcuts templates
- In-app floating companion
- Cloud and paired-Mac local modes

</details>

---

## Download the Android APK

### Fastest path

1. Open the latest release and download [`ENO-AI.apk`](https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-AI.apk).
2. Open the APK from **Notifications** or the **Files** app.
3. If Android blocks it, allow **Install unknown apps** for that source.
4. Launch ENO and choose an AI mode.

Optional files:

- [`ENO-AI.apk.sha256`](https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-AI.apk.sha256)
- [All releases](https://github.com/abhinavkumars1ngh/ENO-AI/releases)

### Build it yourself

```sh
git clone https://github.com/abhinavkumars1ngh/ENO-AI.git
cd ENO-AI/apps/client_mobile
flutter pub get --enforce-lockfile
flutter test
flutter build apk --release
```

The output is `apps/client_mobile/build/app/outputs/flutter-apk/app-release.apk`.

> For signing and ADB installation, see [docs/android.md](docs/android.md).

---

## Install on iPhone

Apple requires every iPhone build to be signed. There is no direct `.ipa` download like Android.

**Requirements**

- macOS with Xcode
- CocoaPods
- Flutter 3.38+
- A USB cable
- An iPhone with Developer Mode enabled
- A free Apple ID, or a paid Apple Developer account for TestFlight/App Store distribution

### Personal-device installation

```sh
git clone https://github.com/abhinavkumars1ngh/ENO-AI.git
cd ENO-AI

open apps/client_mobile/ios/Runner.xcworkspace
xcrun devicectl list devices
```

In Xcode:

1. Sign in under **Settings → Accounts**.
2. Select `Runner` → **Signing & Capabilities**.
3. Choose your Personal Team.
4. Run the app on your connected iPhone.

The repository also provides one-command installation:

```sh
APPLE_TEAM_ID=YOUR_TEAM_ID \
IPHONE_ID=YOUR_DEVICE_ID \
./scripts/install-iphone.sh
```

Free Apple IDs use profiles that expire periodically, so rerun the same command to renew them.

### TestFlight

```sh
APPLE_TEAM_ID=ENROLLED_TEAM_ID \
BUILD_NUMBER=1 \
./scripts/upload-testflight.sh
```

See [docs/iphone-distribution.md](docs/iphone-distribution.md) for the complete workflow.

---

## Set up Mac Local Mode

Mac Local Mode runs the ENO gateway and compatible MLX models on Apple Silicon.

**Requirements**

- Apple Silicon Mac: M1–M4
- macOS 13 or newer
- Python 3.12 for arm64
- Xcode
- Flutter 3.38+ / Dart 3.10.7
- 16 GB RAM recommended

<details open>
<summary><strong>1. Create the Python environment</strong></summary>

```sh
git clone https://github.com/abhinavkumars1ngh/ENO-AI.git
cd ENO-AI

python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements-mac.txt
echo "$PWD/.venv/bin/python"
```

Copy `.env.example` to `.env` when you need to customize model directories or storage paths.

</details>

<details>
<summary><strong>2. Download a local MLX model</strong></summary>

For example:

```sh
HF_HUB_DOWNLOAD_TIMEOUT=120 \
HF_HUB_ETAG_TIMEOUT=60 \
HF_HUB_DISABLE_XET=1 \
.venv/bin/hf download mlx-community/gemma-2-2b-it-4bit \
  --local-dir mlx_models/gemma-2-2b-it-4bit
```

ENO discovers complete model folders in `mlx_models/`, `models/`, `ENO_MODELS_DIR`, or the Hugging Face cache.

</details>

<details>
<summary><strong>3. Build and launch Eno Server</strong></summary>

```sh
cd apps/server_mac
flutter pub get --enforce-lockfile
flutter test
flutter build macos --release
open build/macos/Build/Products/Release/"Eno Server.app"
```

In **Eno Server**:

1. Set **Repository folder** to the `ENO-AI` checkout.
2. Set **MLX Python interpreter** to the absolute `.venv/bin/python` path.
3. Set the QR address to your Mac's LAN IP or Tailscale hostname.
4. Start the backend and choose an installed model.
5. Generate a new QR invitation and scan it from ENO on your phone.

</details>

See [docs/mac.md](docs/mac.md) for manual startup and troubleshooting.

---

## Private remote access with Tailscale

With Tailscale, your phone can reach the Mac gateway over cellular or outside your local Wi-Fi without opening router ports.

1. Install Tailscale on the Mac and phone.
2. Sign both devices into the same tailnet.
3. Enable **MagicDNS** and **HTTPS Certificates** in the Tailscale admin console.
4. Start Eno Server on the Mac.
5. Create a QR invitation using either:
   - a Tailscale Serve `*.ts.net` HTTPS name; or
   - the Mac's direct `100.x.y.z` Tailscale IP.

Save the pairing JSON while it remains useful. The connection normally does not need to be revoked unless it is compromised or no longer belongs to a device you trust.

> ENO does not enable Tailscale Funnel. The gateway stays inside your tailnet.

See [docs/tailscale.md](docs/tailscale.md) for transport and certificate details.

---

## Deploy the Docker gateway

The Docker gateway can proxy requests to an OpenAI-compatible provider.

```sh
cp .env.example .env

# Set ENO_MODE, LLM_BACKEND, LLM_BASE_URL, LLM_API_KEY,
# LLM_MODEL_STANDARD, and ENO_ADMIN_TOKEN in .env.

cd deployment
docker compose --env-file ../.env up -d --build
```

See [docs/cloud-deployment.md](docs/cloud-deployment.md) for configuration and pairing instructions.

---

## Architecture

```mermaid
flowchart LR
    U["You"] -->|Voice, text, or photo| M["ENO Mobile<br/>Android / iOS"]
    M -->|InPhone, Android| P["LiteRT-LM"]
    M -->|TLS-pinned WebSocket| S["ENO Gateway<br/>Mac or Docker"]
    S -->|LLM_BACKEND=mlx| L["MLX models"]
    S -->|LLM_BACKEND=openai| C["OpenAI-compatible endpoint"]
    M -->|Direct HTTPS| H["Gemini / Groq / Claude / OpenRouter"]
    W["BLE / Health / Calendar"] -.-> M
```

### Repository map

| Path | Purpose |
| --- | --- |
| [`apps/client_mobile/`](apps/client_mobile) | Shared Flutter app for Android and iOS |
| [`apps/client_mobile/android/`](apps/client_mobile/android) | Android host project |
| [`apps/client_mobile/ios/`](apps/client_mobile/ios) | iOS host project |
| [`apps/server_mac/`](apps/server_mac) | macOS menu-bar server application |
| [`backend/`](backend) | Python / FastAPI inference gateway |
| [`packages/eno_core/`](packages/eno_core) | Shared Dart protocol and audio contracts |
| [`deployment/`](deployment) | Docker deployment configuration |
| [`docs/`](docs) | Platform, architecture, protocol, and security documentation |
| [`scripts/`](scripts) | Setup, validation, signing, and distribution scripts |

More detail:

- [Architecture](docs/architecture.md)
- [Device protocol](docs/protocol.md)
- [Android guide](docs/android.md)
- [iPhone guide](docs/iphone-distribution.md)
- [Mac guide](docs/mac.md)
- [Tailscale guide](docs/tailscale.md)
- [Cloud deployment](docs/cloud-deployment.md)

---

## Capability status

| Component | Status | Notes |
| --- | --- | --- |
| Device protocol v1 and contract tests | Implemented | Verified in CI |
| Android app and APK releases | Implemented | Direct downloads and source builds |
| iOS app and installation scripts | Implemented | Personal Xcode install and TestFlight pipeline |
| Mac menu-bar server | Implemented | Model discovery, supervision, pairing, and diagnostics |
| Apple Silicon MLX inference | Implemented | Local text, optional vision, STT, and TTS |
| Android LiteRT-LM inference | Implemented | Offline on-device LLM and STT |
| Direct hosted provider support | Implemented | Provider APIs and API-key configuration |
| Tailscale private access | Implemented | Serve HTTPS or direct tailnet IP |
| Wellbeing and wearable integrations | Implemented on Android | Permissions and device support vary |
| iOS Health and calendar/reminders | Implemented | Requires user permissions |
| iOS floating companion | Implemented | In-app companion due to iOS overlay restrictions |
| iOS Picture-in-Picture and Live Activity | Planned / experimental | Not enabled in the current public release |

---

## Privacy and security notes

- API keys and signing secrets should stay outside source control.
- The mobile app can keep cloud keys in platform-secured storage.
- Direct Tailscale IP transport uses the pinned certificate fingerprint.
- Tailscale Serve uses a tailnet certificate.
- ENO does not expose the backend through Tailscale Funnel.
- Generic demo prompts are included; private persona and memory content are not.

Please review [SECURITY.md](SECURITY.md) before reporting a vulnerability.

---

## Running tests locally

```sh
# Repository isolation and link integrity
python3 scripts/check_repo_integrity.py

# Shared Dart protocol and fixtures
cd packages/eno_core
dart pub get --enforce-lockfile
dart analyze --fatal-infos
dart test

# Backend protocol, security, and lifecycle tests
cd ../..
python3.12 -m pytest backend/tests

# macOS desktop app
cd apps/server_mac
flutter pub get --enforce-lockfile
flutter analyze
flutter test

# Android and iOS shared app
cd ../client_mobile
flutter pub get --enforce-lockfile
flutter analyze
flutter test
```

---

## Contribute

ENO is being built openly, with equal care for the technical and human sides of AI companions.

- Read [CONTRIBUTING.md](CONTRIBUTING.md) for setup and pull-request guidance.
- Review [SECURITY.md](SECURITY.md) for private vulnerability reporting.
- Open an issue for bugs, feature requests, platform compatibility, or documentation gaps.
- Licensed under the [MIT License](LICENSE).

<p align="center">
  <sub>The ENO bear artwork in <code>assets/eno.png</code> and the app launcher icons is project artwork and is not covered by the MIT code license.</sub>
</p>
