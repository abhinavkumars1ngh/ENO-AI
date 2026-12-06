# Run ENO on your Mac

**Eno Server** (`apps/server_mac`) is the macOS menu-bar app that supervises the local Python gateway, discovers installed Apple Silicon MLX models, manages Tailscale Serve, and pairs phones via one-time QR invitations.

## Prerequisites

- Apple Silicon Mac (M1/M2/M3/M4, 16 GB+ unified memory recommended)
- Native arm64 Python 3.12
- Xcode and Flutter (tested with Flutter 3.38+ / Dart 3.10.7)

## 1. Clone and set up the Python environment

```sh
git clone https://github.com/abhinavkumars1ngh/ENO-AI.git
cd ENO-AI

python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements-mac.txt
echo "$PWD/.venv/bin/python"
```

Optionally copy [`.env.example`](../.env.example) to `.env` to customize `ENO_MODELS_DIR`, `STORAGE_DIR`, or cloud provider settings.

## 2. Download a local MLX model

ENO launches the local backend with Hugging Face and Transformers in offline mode (`HF_HUB_OFFLINE=1`, `TRANSFORMERS_OFFLINE=1`). Download at least one compatible MLX model once (for example `mlx-community/gemma-2-2b-it-4bit`, ~1.5 GB, subject to its model license):

```sh
HF_HUB_DOWNLOAD_TIMEOUT=120 HF_HUB_ETAG_TIMEOUT=60 HF_HUB_DISABLE_XET=1 \
  .venv/bin/hf download mlx-community/gemma-2-2b-it-4bit \
  --local-dir mlx_models/gemma-2-2b-it-4bit
```

Repeat the same command to resume an interrupted download. Complete MLX model folders placed in `mlx_models/`, `models/`, `ENO_MODELS_DIR`, or `~/.cache/huggingface/hub` are discovered automatically.

## 3. Build and launch `Eno Server.app`

```sh
cd apps/server_mac
flutter pub get --enforce-lockfile
flutter test
flutter build macos --release
open build/macos/Build/Products/Release/"Eno Server.app"
```

## 4. First launch and pairing

1. For **Repository folder**, enter the full path to your `ENO-AI` checkout.
2. For **MLX Python interpreter**, paste the absolute `.venv/bin/python` path printed in step 1.
3. Set **Address shown in QR** to your Mac's reachable Wi-Fi LAN IP (never `127.0.0.1` for a phone) or your Tailscale hostname/IP. Keep the admin and device TLS ports distinct (defaults: `8765` and `8443`).
4. Click **Start backend**, select an installed model under **Local models on this Mac**, and click **New QR invitation**.
5. On your phone, open ENO → **Settings → Local Mode** and scan the QR code.
6. Use the paw icon in the macOS menu bar to reopen the window. Click **Stop backend** to terminate the owned backend process cleanly.

For remote access outside your home Wi-Fi, see [Tailscale (Tailnet) setup](tailscale.md).
