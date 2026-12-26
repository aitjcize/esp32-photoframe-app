# ESP Frame

Companion app for the [esp32-photoframe](https://github.com/aitjcize/esp32-photoframe) project.

![Feature Graphic](docs/feature_graphic.png)

## Features

- **Device discovery** -- auto-detect photo frames on your network via mDNS
- **Gallery management** -- browse albums, upload photos, move or delete several at once
- **[PhotoFrame server](https://github.com/aitjcize/esp32-photoframe-server) (optional)** -- browse its photos, choose what each frame shows, set up its sources, and change the settings of sleeping frames; needs server v2.0.0. When only the server can be reached, for example over a VPN, the app reaches the frames through it (needs a server newer than v2.0.0)
- **Image processing** -- Floyd-Steinberg dithering, tone mapping, exposure/saturation adjustments with live preview
- **AI image generation** -- generate images with OpenAI or Google Gemini
- **Device settings** -- WiFi, orientation, auto-rotate, sleep schedule, OTA updates with Stable and Dev channels on supported frames
- **WiFi provisioning** -- set up new devices directly from the app

## Set up a frame

Tap **+** in Devices and allow Bluetooth access. Pick your frame and scan
its **Scan to connect WiFi** code inside ESP Frame. On supported firmware
the app uses Bluetooth during setup, so the phone can stay on its network.
A frame found by both scans appears once. Choose your home WiFi or keep
the frame in standalone hotspot mode.

For older frames or phones without Bluetooth access, use the setup
hotspot. Android lists nearby hotspots. On iOS, scan the code with Camera,
join the network and return to ESP Frame. **Use WiFi hotspot instead**
also lets you switch manually if Bluetooth fails.

## Wake a sleeping frame over Bluetooth

A sleeping frame with a Bluetooth radio shows a Bluetooth icon and **Tap to
wake** in **Devices**. Tap it: the app wakes the frame, waits for its WiFi
and opens it. The phone must be near the frame and on its network.

If an open frame has fallen asleep, displaying, uploading, saving a setting or
anything else you ask of it wakes it first. Cancelling the wake sends nothing
and keeps an edited image open. The app's own refreshes let the frame sleep.

Android finds the radio by its address. iOS hides addresses: the app finds a
built-in radio by the name the frame reports. For a module you wired, tap
**Scan nearby** the first time and pick it. The phone remembers a radio once
it has taken a wake signal. If the wrong frame woke, scan again.

A Bloomin8 Canvas 13.3" Gen 2 has the radio built in and needs no setup:
connect to it once while it is awake. Other supported boards need a Newbit
module, which must stay powered while the frame sleeps.

- **XY-MBO26A (pulse)** — The app writes 01 then 00 to IO1 (service F000,
  characteristic F001) about 100 ms apart and retries a failed release.
- **XY-MBO6BA (LINK)** — The app connects for about 200 ms and disconnects
  without writing any data. Any connection can trigger wake. Verify that
  LINK is low when idle and high when connected on your module revision.

1. Check your wiring. A dedicated GPIO uses active high. Sharing the Wake
   button requires **hardware inversion and a pulse limiter**. A five-second
   hold can reset WiFi. Software alone cannot guarantee release.
2. While the frame is awake, connect over WiFi and open **Settings → Power →
   Bluetooth Wake**. This appears only when the firmware reports supported
   pins. Choose the module (older firmware supports only the XY-MBO26A),
   select the connected pin and enable wake. Changing the module type
   clears the previous address and phone selection. Optionally enter the
   module MAC address, such as `AA:BB:CC:DD:EE:FF`, then save.
3. Tap the frame in **Devices** once it sleeps. Without a configured MAC
   address, pick the module from a scan as on iOS. If several look alike,
   power off the others first. Reconnect while awake to pick up settings
   changed elsewhere. Remove the saved frame to clear the phone's choice.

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

## Screenshots

`scripts/screenshots.py DEVICE` takes them from the real app, with made-up
frames, photos and server, on an iOS simulator (into `img/`) or an Android
emulator (into `fastlane/`, for Google Play and F-Droid). It clears the app's
data there. `scripts/gen_feature_graphic.py` makes the banner from those in
`img/`, and Google Play's from the others:

```bash
S=fastlane/metadata/android/en-US/images
scripts/gen_feature_graphic.py --screenshots $S/phoneScreenshots \
  --files 1_frames.png 2_photos.png 4_edit.png --output $S/featureGraphic.png
```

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
