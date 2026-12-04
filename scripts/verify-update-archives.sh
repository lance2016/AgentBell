#!/bin/bash
# Use the production packager, then mimic both updater generations' extraction.
# No production signing key, network requests, installer, or app launch required.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/app-brand.sh"
APP="${1:-$ROOT/build/$APP_BASENAME}"
VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ROOT/scripts/build-app.sh")"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/codemarten-archive-check.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'Update archive check failed: %s\n' "$*" >&2; exit 1; }
[[ -n "$VERSION" ]] || fail "could not read version"
bash "$ROOT/scripts/make-update-archives.sh" "$APP" "$TMP" "$VERSION"

check_zip() {
  local kind="$1" zip="$2" expected="$3"
  local expanded="$TMP/unpacked-$kind" unpacked
  [[ -f "$TMP/$zip" ]] || fail "missing $zip"
  mkdir "$expanded"
  /usr/bin/ditto -x -k "$TMP/$zip" "$expanded"
  unpacked="$expanded/$expected"
  [[ -d "$unpacked" ]] || fail "$zip did not contain $expected"
  [[ "$(find "$expanded" -mindepth 1 -maxdepth 1 -name '*.app' | wc -l | awk '{print $1}')" -eq 1 ]] \
    || fail "$zip should have just one top-level app bundle"
  cmp -s "$APP/Contents/Info.plist" "$unpacked/Contents/Info.plist" \
    || fail "$zip changed the bundle metadata"
  codesign --verify --strict "$unpacked/Contents/MacOS/agent-bell-hook"
  codesign --verify --strict "$unpacked"
}

check_zip legacy "AgentBell-$VERSION-macOS-AppleSilicon.zip" AgentBell.app
check_zip modern "CodeMarten-$VERSION-macOS-AppleSilicon-v2.zip" CodeMarten.app
printf 'Verified legacy and modern updater archives for %s.\n' "$VERSION"
