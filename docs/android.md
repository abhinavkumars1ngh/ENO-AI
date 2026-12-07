# Android Setup & APK Installation

The Android app lives inside the shared Flutter mobile project at [`apps/client_mobile/`](../apps/client_mobile) (specifically [`apps/client_mobile/android/`](../apps/client_mobile/android)).

## Option 1: Install the prebuilt APK directly on your Android phone

1. Download the signed APK directly from GitHub Releases:
   - **[Download `ENO-Android.apk`](https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-Android.apk)**
   - SHA-256 checksum: [`ENO-Android.apk.sha256`](https://github.com/abhinavkumars1ngh/ENO-AI/releases/latest/download/ENO-Android.apk.sha256)
2. Open the downloaded file on your Android phone.
3. If Android displays a security prompt, tap **Settings** → enable **Install unknown apps** for your browser or Files app, then tap **Install**.
4. Open **ENO** and configure either:
   - **Cloud Mode**: Enter your own API key (Google Gemini, Groq, Anthropic Claude, OpenRouter, or ModelUXAI). Keys are stored in Android Keystore via `flutter_secure_storage`.
   - **Local Mode**: Scan the QR invitation from **Eno Server** on your Mac over LAN Wi-Fi or your private [Tailscale tailnet](tailscale.md).

## Option 2: Build the APK from source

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
  ENO-Android.apk
```

Never commit keystores, password files, or compiled `.apk` binaries into Git.
