# ENO

The iOS and Android foreground client opens the ModelUXAI conversation screen. It uses personal credentials entered on the phone. Setup, privacy boundaries, architecture, device checks and follow-up work are in [the mobile handoff](../../docs/phase-2a/MOBILE-HANDOFF.md).

From this directory use `flutter analyze` and `flutter test`. Build a phone APK with `flutter build apk --debug`. For iPhone select the physical device and your signing team in Xcode. Keep team-specific values outside the committed project. A personal-team installation requires periodic reprovisioning; TestFlight and App Store distribution require program membership.
