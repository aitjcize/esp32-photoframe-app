# Contributing

Issues and pull requests are welcome. For a bigger change, please open an issue first.

## Building

Requires the Flutter version named in `pubspec.yaml`, and JDK 17 for Android.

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
