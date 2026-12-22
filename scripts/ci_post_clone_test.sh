#!/bin/sh
# Exercise Xcode Cloud's post-clone script without downloading an SDK.
set -eu

script="$(cd "$(dirname "$0")" && pwd)/../ios/ci_scripts/ci_post_clone.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
export HOME="$dir/home" CI_PRIMARY_REPOSITORY_PATH="$dir/repo" CI_TAG='' CI_BUILD_NUMBER=''
export PATH="$dir/bin:$PATH" CALLS="$dir/calls"
mkdir -p "$dir/bin" "$CI_PRIMARY_REPOSITORY_PATH/ios" "$HOME/flutter/bin"
cat >"$dir/bin/git" <<'EOF'
#!/bin/sh
echo "git $*" >>"$CALLS"
EOF
cat >"$HOME/flutter/bin/flutter" <<'EOF'
#!/bin/sh
echo "flutter $*" >>"$CALLS"
EOF
printf '#!/bin/sh\nexit 0\n' >"$dir/bin/pod"
chmod +x "$dir/bin/git" "$dir/bin/pod" "$HOME/flutter/bin/flutter"

cd "$dir"
spec="$CI_PRIMARY_REPOSITORY_PATH/pubspec.yaml"
cat >"$spec" <<'EOF'
environment:
  sdk: ^3.11.4
  flutter: '3.99.7' # deliberately different from the app's current version
dependencies:
  flutter:
    sdk: flutter
EOF
sh "$script" >/dev/null
grep -Fxq "git clone https://github.com/flutter/flutter.git --depth 1 -b 3.99.7 $HOME/flutter" "$CALLS"
grep -Fxq 'flutter pub get' "$CALLS"
grep -Fxq 'flutter build ios --config-only --release --no-codesign' "$CALLS"

for invalid in '' '^3.99.7' stable; do
	printf "environment:\n  flutter: '%s'\n" "$invalid" >"$spec"
	: >"$CALLS"
	if sh "$script" >/dev/null 2>&1 || [ -s "$CALLS" ]; then
		echo "Expected rejection before cloning Flutter for '$invalid'" >&2
		exit 1
	fi
done
echo "ci_post_clone.sh: all tests passed"
