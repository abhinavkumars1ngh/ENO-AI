# Cloud Deployment & Provider Configuration

ENO supports two independent cloud workflows. Neither requires the author's accounts, endpoints, or credentials.

## Option 1: Direct cloud providers from the mobile app

The iOS and Android app (`apps/client_mobile`) can talk directly to your own API accounts without running a Mac or server:

- **Google Gemini** (`https://generativelanguage.googleapis.com/v1beta/openai/chat/completions`)
- **Groq** (`https://api.groq.com/openai/chat/completions`)
- **Anthropic Claude** (`https://api.anthropic.com/v1/messages`)
- **OpenRouter** (`https://openrouter.ai/api/v1/chat/completions`)
- **ModelUXAI** (`https://api.modeluxai.com/v1/chat/completions`)

Open **Settings → Cloud Mode**, pick a provider, enter your own API key and model ID, and save. Keys are stored locally in iOS Keychain / Android Keystore via `flutter_secure_storage`.

## Option 2: Self-hosted ENO gateway (Docker / Linux)

To run the ENO mobile gateway on your own Linux VPS or container host backed by an OpenAI-compatible inference API:

1. Copy `.env.example` to `.env` and fill in your values:
   ```sh
   ENO_MODE=cloud
   LLM_BACKEND=openai
   ENO_ADMIN_TOKEN=<generate-32-plus-random-chars>
   LLM_BASE_URL=https://api.openai.com/v1
   LLM_API_KEY=<your-api-key>
   LLM_MODEL_STANDARD=<your-model-id>
   ENO_ADVERTISE_HOST=<your-server-hostname-or-tailscale-host>
   ```
2. Build and start the container:
   ```sh
   cd deployment
   docker compose --env-file ../.env up -d --build
   ```
3. Generate a one-time pairing invitation via the loopback admin API inside the container:
   ```sh
   docker compose exec eno-gateway python -c '
   import os, urllib.request
   req = urllib.request.Request(
       "http://127.0.0.1:8765/admin/mobile/invitation",
       method="POST",
       headers={"Authorization": f"Bearer {os.environ[\"ENO_ADMIN_TOKEN\"]}"},
   )
   print(urllib.request.urlopen(req).read().decode())
   '
   ```
4. Pair your phone using the returned host, port, token, and `cert_sha256` fingerprint (or expose privately over Tailscale).

## Security reminders

- Never commit `.env`, API keys, or `ENO_ADMIN_TOKEN`.
- Keep the admin port (`8765`) bound strictly to `127.0.0.1` (not published in `docker-compose.yml`).
- Prefer putting a self-hosted gateway on your private Tailscale tailnet rather than exposing port `8443` publicly.
