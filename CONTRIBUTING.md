# Contributing to ENO

Contributions that improve reliability, accessibility, security, documentation, or cross-platform support are welcome.

## Ground rules

- **Never include private data**: No API keys, tokens, `.env` files, personal conversations, health/calendar records, signing certificates, Apple Team IDs, or model weights.
- **Keep protocol changes synchronized**: Any change to the device WebSocket protocol must update `docs/protocol.md`, regenerate or add fixtures in `docs/fixtures/device-v1/`, and pass both Dart (`packages/eno_core`) and Python (`backend/tests/test_mobile_contract.py`) contract tests.
- **Keep local and cloud modes independent**: Do not introduce hard dependencies on any single paid cloud service or hardcoded personal paths.

## Local verification before opening a PR

```sh
# Shared Dart package
cd packages/eno_core && dart pub get --enforce-lockfile && dart analyze --fatal-infos && dart test

# Backend tests
cd ../.. && python3.12 -m pytest backend/tests

# Mac server app
cd apps/server_mac && flutter pub get --enforce-lockfile && flutter analyze && flutter test

# Mobile client app
cd ../client_mobile && flutter pub get --enforce-lockfile && flutter analyze && flutter test
```

## Licensing

Code contributions are licensed under the repository's [MIT License](LICENSE). Project artwork (`assets/eno.png` and launcher icons) remains separate from the code license.
