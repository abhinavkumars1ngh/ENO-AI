# Security Policy

## Scope and philosophy

ENO is designed to keep personal conversations, voice audio, photos, and credentials under the user's control:

- **Loopback-only admin control**: The backend admin API binds strictly to `127.0.0.1` and requires a per-launch random bearer token (`ENO_ADMIN_TOKEN`).
- **Paired devices only**: The device listener serves TLS 1.2+ and rejects unpaired clients. Pairing invitations are one-time, short-lived, and rate-limited (`PairingBoundary`).
- **Certificate verification**: Paired phones verify either the exact pinned SHA-256 certificate fingerprint (`TrustMode.pinnedSelfSigned`) or OS root CAs for `.ts.net` MagicDNS hosts (`TrustMode.tailscaleServeCa`).
- **No silent camera capture**: Vision requests require explicit user confirmation and shutter action.
- **No public Tailscale Funnel**: Remote access is restricted to private tailnets (`tailscale serve`).
- **Local credential storage**: Mobile API keys and pairing tokens are stored via `flutter_secure_storage` (iOS Keychain / Android Keystore).

## Reporting a vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities, exposed credentials, or exploit details.

Instead:
1. Use GitHub's private **Security Advisories** ("Report a vulnerability") on `abhinavkumars1ngh/ENO-AI`, or contact the repository maintainer directly.
2. Include a minimal reproduction using synthetic data only (never include real API keys, personal chats, or health records).
3. Allow reasonable time for triage and remediation before public disclosure.

## Operational hygiene for self-hosters

- Never commit `.env`, `*.pem`, `*.key`, `*.jks`, `*.p12`, `*.mobileprovision`, or `storage/`.
- Rotate `ENO_ADMIN_TOKEN` and provider API keys immediately if a host or `.env` file is compromised.
- Revoke lost or retired phones from **Eno Server → Paired devices**.
