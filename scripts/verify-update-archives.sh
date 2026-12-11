#!/bin/bash
# Use the production packager, then mimic the updater's extraction.
# No production signing key, network requests, installer, or app launch required.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/app-brand.sh"
APP="${1:-$ROOT/build/$APP_BASENAME}"
VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ROOT/scripts/build-app.sh")"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/lumo-archive-check.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'Update archive check failed: %s\n' "$*" >&2; exit 1; }
[[ -n "$VERSION" ]] || fail "could not read version"
bash "$ROOT/scripts/make-update-archives.sh" "$APP" "$TMP" "$VERSION"

ZIP="$DOWNLOAD_NAME-$VERSION-update.zip"
[[ -f "$TMP/$ZIP" ]] || fail "missing $ZIP"
mkdir "$TMP/unpacked"
/usr/bin/ditto -x -k "$TMP/$ZIP" "$TMP/unpacked"
unpacked="$TMP/unpacked/$APP_BASENAME"
[[ -d "$unpacked" ]] || fail "$ZIP did not contain $APP_BASENAME"
[[ "$(find "$TMP/unpacked" -mindepth 1 -maxdepth 1 -name '*.app' | wc -l | awk '{print $1}')" -eq 1 ]] \
  || fail "$ZIP should have just one top-level app bundle"
cmp -s "$APP/Contents/Info.plist" "$unpacked/Contents/Info.plist" || fail "$ZIP changed the bundle metadata"
codesign --verify --strict "$unpacked/Contents/MacOS/lumo-hook"
codesign --verify --strict "$unpacked"
printf 'Verified the update archive for %s.\n' "$VERSION"
