# Together

Together is a responsive relationship day-counter app built with Capacitor for Android and iOS.

## Platforms

- Android: GitHub Actions builds a debug APK named `together.apk`.
- iOS: GitHub Actions builds an iOS Simulator app artifact on macOS.
- The web interface is responsive and uses safe-area insets for modern phones.

## Build

Install dependencies with `npm install`.

- Web assets: `npm run build`
- Android sync: `npm run android:sync`
- iOS sync (on macOS): `npm run ios:sync`

Pushes to `main` run the Android and iOS Simulator workflows. Download their outputs from the repository's Actions run artifacts.

## iPhone installation

The iOS Simulator artifact is for simulator testing, not direct installation on a physical iPhone. Installing on iPhones and distributing through TestFlight or the App Store requires an Apple signing identity, provisioning profile, and the appropriate Apple developer account setup. Those credentials are not stored in this repository.

## Notifications

The app uses Capacitor Local Notifications. Notification permission must be granted on the device. Notifications are native-app functionality and are not available in an ordinary browser preview.
