#!/bin/sh
# Tests scripts/version.sh against a scratch pubspec.yaml.
set -eu

script="$(cd "$(dirname "$0")" && pwd)/version.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
export PUBSPEC="$dir/pubspec.yaml"
failures=0

fail() {
	echo "FAIL: $1" >&2
	failures=$((failures + 1))
}

expect() { # expect <description> <expected output> <args...>
	desc="$1" want="$2"
	shift 2
	got="$(sh "$script" "$@" 2>/dev/null)" || fail "$desc: exited non-zero"
	[ "$got" = "$want" ] || fail "$desc: got '$got', want '$want'"
}

expect_error() { # expect_error <description> <args...>
	desc="$1"
	shift
	if sh "$script" "$@" >/dev/null 2>&1; then fail "$desc: succeeded"; fi
}

printf 'name: app\nversion: 0.0.0-dev+0\n\nenvironment:\n  sdk: ^3.11.4\n' >"$PUBSPEC"

expect "set writes the version and code" "1.10.0+11000" set 1.10.0
grep -qx 'version: 1.10.0+11000' "$PUBSPEC" || fail "set: pubspec.yaml not updated"
grep -qx 'name: app' "$PUBSPEC" || fail "set: other lines changed"
grep -qx '  sdk: ^3.11.4' "$PUBSPEC" || fail "set: other lines changed"

expect "check accepts the matching tag" "1.10.0+11000" check v1.10.0
expect_error "check rejects another tag" check v1.10.1
expect_error "check rejects a non-version tag" check vnext

sh "$script" set 2.3.4 >/dev/null
expect "codes come from the version" "2.3.4+20304" check v2.3.4
expect "set keeps codes increasing" "2.99.99+29999" set 2.99.99
printf 'version: 2.3.4+1\n' >"$PUBSPEC"
expect_error "check rejects a hand-picked code" check v2.3.4

expect_error "set rejects a minor of 100" set 1.100.0
expect_error "set rejects a patch of 100" set 1.0.100
expect_error "set rejects two parts" set 1.10
expect_error "set rejects a suffix" set 1.10.0-beta
expect_error "set rejects leading zeros" set 1.01.0
expect_error "no arguments" ""
expect_error "unknown command" bump 1.0.0

if [ "$failures" -ne 0 ]; then
	echo "$failures failure(s)" >&2
	exit 1
fi
echo "version.sh: all tests passed"
