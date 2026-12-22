#!/bin/sh

# ci_post_clone.sh
# Xcode Cloud post-clone script for Flutter iOS builds

set -e

cd "$CI_PRIMARY_REPOSITORY_PATH"
# Use the same exact SDK as GitHub Actions and F-Droid. A newer stable
# patch can fail pub resolution before Flutter generates the Swift package.
FLUTTER_VERSION=$(ruby -ryaml -e '
  version = YAML.safe_load(File.read("pubspec.yaml")).dig("environment", "flutter")
  abort "Expected an exact environment.flutter version in pubspec.yaml" unless
    /\A\d+\.\d+\.\d+\z/.match?(version.to_s)
  puts version
')

echo "=== Installing Flutter SDK ==="
git clone https://github.com/flutter/flutter.git --depth 1 -b "$FLUTTER_VERSION" "$HOME/flutter"
export PATH="$HOME/flutter/bin:$PATH"

echo "=== Flutter Version ==="
flutter --version

echo "=== Precache iOS Artifacts ==="
flutter precache --ios

echo "=== Patching pubspec.yaml version from Xcode Cloud env ==="
# The version comes from the git tag that triggered this build, with Xcode
# Cloud's monotonic CI_BUILD_NUMBER as the build number.
if [ -n "$CI_TAG" ] && [ -n "$CI_BUILD_NUMBER" ]; then
  BUILD_NAME="${CI_TAG#v}"
  echo "Setting version to ${BUILD_NAME}+${CI_BUILD_NUMBER}"
  /usr/bin/sed -i '' -E "s/^version: .*/version: ${BUILD_NAME}+${CI_BUILD_NUMBER}/" pubspec.yaml
  grep '^version:' pubspec.yaml
else
  echo "No CI_TAG or CI_BUILD_NUMBER set — keeping the committed version."
fi

echo "=== Installing Dependencies ==="
flutter pub get

echo "=== Generating Flutter Build Files ==="
flutter build ios --config-only --release --no-codesign

echo "=== Installing CocoaPods ==="
cd "$CI_PRIMARY_REPOSITORY_PATH/ios"
pod install

echo "=== Preparation Complete ==="
