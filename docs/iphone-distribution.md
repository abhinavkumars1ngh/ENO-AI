# Running ENO on your iPhone at no charge

On a Mac with Flutter, CocoaPods and Xcode, sign into Xcode Settings → Accounts
with your Apple ID. Connect your iPhone, unlock it, trust the Mac and enable
Developer Mode. Find its identifier with `xcrun devicectl list devices` and the
team ID in your Apple signing profile. From the mobile source checkout run

```sh
APPLE_TEAM_ID=YOUR_TEAM_ID IPHONE_ID=YOUR_DEVICE_ID ./scripts/install-iphone.sh
```

Run the same command to renew the personal development installation when its
profile expires (normally seven days). Use the same signing team and bundle ID
to update in place. This installs the release build directly on your device.
Review the signing error in Xcode if a different team lacks a required capability
or cannot register the bundle identifier.

## Optional TestFlight pipeline

This path requires an enrolled team with distribution rights, an App Store
Connect app record matching the Runner bundle ID, a Mac signed into Xcode
with permission to upload, and an unused build number. From the same checkout run

```sh
APPLE_TEAM_ID=ENROLLED_TEAM_ID BUILD_NUMBER=123 ./scripts/upload-testflight.sh
```

The script archives the app and requests an App Store Connect upload. After
Apple processes the build, assign a TestFlight tester group in App Store Connect.
External testing may require beta review. The personal install path runs
entirely on your Mac and uses no hosted CI minutes.

Both scripts obfuscate Dart symbol names and keep the matching symbol maps in
the ignored app build folder. Back up those maps privately for crash diagnosis.
Native code, embedded strings and artwork remain inspectable in a distributed
app. Keeping unpublished source in a private repository controls source access.
Someone with access to public source can copy it.

[Apple account options](https://developer.apple.com/support/compare-memberships/)
· [Flutter obfuscation](https://docs.flutter.dev/deployment/obfuscate)
