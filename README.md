# ESP Frame

Companion app for the [esp32-photoframe](https://github.com/aitjcize/esp32-photoframe) project.

![Feature Graphic](docs/feature_graphic.png)

## Features

- **Device discovery** -- auto-detect photo frames on your network via mDNS
- **Gallery management** -- browse albums, upload photos, batch delete
- **Image processing** -- Floyd-Steinberg dithering, tone mapping, exposure/saturation adjustments with live preview
- **AI image generation** -- generate images with OpenAI or Google Gemini
- **Device settings** -- WiFi, orientation, auto-rotate, sleep schedule, OTA updates with Stable and Dev channels on supported frames
- **WiFi provisioning** -- set up new devices directly from the app

## Download

**Android:**
1. Join the [Google Group](https://groups.google.com/g/esp32-photoframe-app-testers)
2. Install via [Google Play](https://play.google.com/store/apps/details?id=com.aitjcize.espframe)

**iOS:**
- [App Store](https://apps.apple.com/tw/app/esp-frame/id6762510995?l=en-GB) (USD 2.99)

> The iOS version is paid because the Apple Developer Program costs USD 99/year. The price is set to help offset that recurring cost — the Android version remains free.

## Building

Requires Flutter SDK 3.11+ and JDK 17 (Android).

```bash
flutter build apk --release
```

## Testing

```bash
make test        # unit, widget and headless end-to-end tests
make coverage    # the same, with coverage/lcov.info and a summary
```

The end-to-end flows (`integration_test/flows.dart`) drive the whole app
against a fake frame served on a loopback socket. `make test` runs them
headless; to run them on a phone or simulator instead:

```bash
make integration-test DEVICE=<id> CLEAR_APP_DATA=1   # ids from `flutter devices`
```

They clear the app's saved frames and passwords on that device first, so
without `CLEAR_APP_DATA=1` (or `--dart-define=E2E_CLEAR_APP_DATA=true` when
calling `flutter test integration_test` directly) they are skipped.

## Releasing

The version is committed in `pubspec.yaml`, so F-Droid can read it from the
tag. For version X.Y.Z:

```bash
scripts/version.sh set X.Y.Z   # writes version: X.Y.Z+CODE, CODE = X*10000 + Y*100 + Z
# add fastlane/metadata/android/en-US/changelogs/CODE.txt (shown on F-Droid)
git commit -am "release: vX.Y.Z" && git tag vX.Y.Z
git push origin main vX.Y.Z    # the release workflow checks the tag matches
```

## Privacy Policy

<https://aitjcize.github.io/esp32-photoframe-app/privacy-policy.html>

## License

MIT. See [LICENSE](LICENSE).
