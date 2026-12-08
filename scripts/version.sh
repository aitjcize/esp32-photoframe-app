#!/bin/sh
# The app's version lives in pubspec.yaml as X.Y.Z+CODE, written by a release
# commit, so F-Droid can read it from the tagged source. CODE is derived from
# X.Y.Z (X*10000 + Y*100 + Z) so every build of a tag gets the same one.
#
#   scripts/version.sh set X.Y.Z    write X.Y.Z+CODE into pubspec.yaml
#   scripts/version.sh check vX.Y.Z fail unless pubspec.yaml holds that version
set -eu

PUBSPEC="${PUBSPEC:-pubspec.yaml}"

usage() {
	echo "Usage: $0 set X.Y.Z | check vX.Y.Z" >&2
	exit 1
}

# Prints X.Y.Z+CODE for X.Y.Z, or fails. Y and Z must stay below 100 for the
# codes to keep increasing.
full_version() {
	if ! echo "$1" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)$'; then
		echo "Not a version (X.Y.Z, Y and Z below 100): $1" >&2
		exit 1
	fi
	echo "$1" | awk -F. '{ printf "%s+%d\n", $0, $1 * 10000 + $2 * 100 + $3 }'
}

[ $# -eq 2 ] || usage
case "$1" in
set)
	version="$(full_version "$2")"
	sed -E "s/^version: .*/version: $version/" "$PUBSPEC" >"$PUBSPEC.tmp"
	mv "$PUBSPEC.tmp" "$PUBSPEC"
	echo "$version"
	;;
check)
	version="$(full_version "${2#v}")"
	actual="$(sed -nE 's/^version: *//p' "$PUBSPEC")"
	if [ "$actual" != "$version" ]; then
		echo "pubspec.yaml has version $actual, but $2 needs $version." >&2
		echo "Run scripts/version.sh set ${2#v} in a release commit." >&2
		exit 1
	fi
	echo "$version"
	;;
*)
	usage
	;;
esac
