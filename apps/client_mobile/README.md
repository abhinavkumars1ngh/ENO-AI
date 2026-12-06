# ENO Mobile Client (iOS & Android)

The iOS and Android Flutter client supports both **Local Mode** (paired with your Apple Silicon Mac or self-hosted ENO gateway over LAN or Tailscale) and **Cloud Mode** (direct connection to Google Gemini, Groq, Anthropic Claude, OpenRouter, or ModelUXAI using your own API keys stored in OS secure storage).

See the [root README](../../README.md), [architecture guide](../../docs/architecture.md), [iPhone installation guide](../../docs/iphone-distribution.md), and [Tailscale remote access guide](../../docs/tailscale.md).

## Development & testing

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
```

- **Android APK**: `flutter build apk --release` (or `flutter run` with an ADB-connected device).
- **iPhone**: Sign into Xcode with your Apple ID and run `APPLE_TEAM_ID=YOUR_TEAM_ID IPHONE_ID=YOUR_DEVICE_ID ../../scripts/install-iphone.sh`. Keep personal team identifiers outside committed project files. Free personal-team profiles expire after 7 days; TestFlight and App Store distribution require an enrolled Apple Developer account.
