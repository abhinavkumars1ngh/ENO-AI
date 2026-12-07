# Android Setup, Digital Assistant Overlay & Home Screen Widget

The Android app lives inside the shared Flutter mobile project at [`apps/client_mobile/`](../apps/client_mobile) (specifically [`apps/client_mobile/android/`](../apps/client_mobile/android)).

## 1. Install `ENO-AI.apk` directly on your Android phone

1. Download the signed APK directly from GitHub Releases:
   - **[Download `ENO-AI.apk`](https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-AI.apk)**
   - SHA-256 checksum: [`ENO-AI.apk.sha256`](https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-AI.apk.sha256)
2. Open the downloaded file on your Android phone.
3. If Android displays a security prompt, tap **Settings** → enable **Install unknown apps** for your browser or Files app, then tap **Install**.
4. Open **ENO AI** once to configure either:
   - **Cloud Mode**: Enter your own API key (Google Gemini, Groq, Anthropic Claude, OpenRouter, or ModelUXAI). Keys are stored in Android Keystore via `flutter_secure_storage`.
   - **Local Mode**: Scan the QR invitation from **Eno Server** on your Mac over LAN Wi-Fi or your private [Tailscale tailnet](tailscale.md).

---

## 2. Set ENO AI as your Default Digital Assistant (Gemini-style floating popup card)

ENO AI registers a native Android `VoiceInteractionService` and translucent floating overlay card (`EnoAssistActivity`), so you can summon ENO over your home screen or any open app just like Gemini:

1. Open Android **Settings → Apps → Default apps → Digital assistant app** (on Samsung: **Settings → Apps → Choose default apps → Digital assistant app**).
2. Tap **Default digital assistant app** and select **ENO AI**.
3. Now summon ENO from **any screen**:
   - **Long-press the Power button** (if Power button assistant trigger is enabled in Android Settings → System → Gestures), OR
   - **Swipe diagonally up from a bottom corner** (gesture navigation), OR
   - **Long-press the Home button** (3-button navigation).
4. A floating **ENO AI** card pops up over your current screen and starts listening automatically. Speak or type your question, hear/read the reply, tap **Open app** to jump into full chat, or tap outside the card to dismiss.

> **Note on always-on voice wake words ("Hey ENO"):** Android restricts always-on hardware DSP wake-word listening (`CAPTURE_AUDIO_HOTWORD`) to pre-installed OEM/system apps. Third-party assistants (including ENO AI) use Android's official Digital Assistant gestures (Power button / corner swipe / Home long-press) and the Home Screen widget below.

---

## 3. Add the "Ask ENO AI" Home Screen Widget

1. Long-press an empty space on your Android home screen and tap **Widgets**.
2. Scroll to **ENO AI** and drag the **Ask ENO AI** pill widget onto your home screen.
3. Tap the widget anytime to pop up the floating ENO AI assistant card immediately over your home screen.

---

## 4. Build the APK from source

**Prerequisites:** Flutter 3.38+ / Dart 3.10.7, Android SDK, and JDK 17+.

```sh
git clone https://github.com/abhinavkumars1ngh/ENO-AI.git
cd ENO-AI/apps/client_mobile
flutter pub get --enforce-lockfile
flutter analyze
flutter test
flutter build apk --release
```

Install onto a USB-connected Android phone with ADB:

```sh
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

## Optional: Signing your own release APK

To sign a release APK with your own PKCS12 keystore, use [`scripts/sign-android-beta.sh`](../scripts/sign-android-beta.sh):

```sh
ENO_KEYSTORE=/path/to/your.p12 \
ENO_PASSWORD_FILE=/path/to/password.txt \
APKSIGNER="$ANDROID_HOME/build-tools/<version>/apksigner" \
../../scripts/sign-android-beta.sh \
  build/app/outputs/flutter-apk/app-release.apk \
  ENO-AI.apk
```

Never commit keystores, password files, or compiled `.apk` binaries into Git.
