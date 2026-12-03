#!/bin/bash
# Inspect the actual product bundle without launching it or touching an installation.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${1:-$ROOT/build/CodeMarten.app}"
PLIST="$APP/Contents/Info.plist"
VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ROOT/scripts/build-app.sh")"

fail() { printf 'Package check failed: %s\n' "$*" >&2; exit 1; }
assert_value() {
  local key="$1" expected="$2" actual
  actual="$(/usr/libexec/PlistBuddy -c "Print :$key" "$PLIST")" || fail "missing $key"
  [[ "$actual" = "$expected" ]] || fail "$key is '$actual', expected '$expected'"
}

[[ "$(basename "$APP")" = CodeMarten.app ]] || fail "Finder app should be CodeMarten.app"
[[ -n "$VERSION" ]] || fail "could not read expected version from build-app.sh"
plutil -lint "$PLIST"
assert_value CFBundleName CodeMarten
assert_value CFBundleDisplayName CodeMarten
assert_value CFBundleIconFile AppIcon
assert_value CFBundleIdentifier com.agentbell.AgentBell
assert_value CFBundleExecutable AgentBell
assert_value CFBundleShortVersionString "$VERSION"
[[ -x "$APP/Contents/MacOS/AgentBell" ]] || fail "app executable missing"
[[ -x "$APP/Contents/MacOS/agent-bell-hook" ]] || fail "existing hook executable missing"
[[ -s "$APP/Contents/Resources/AppIcon.icns" ]] || fail "app icon missing"
cmp -s "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns" || fail "app icon differs from source artwork"
codesign --verify --strict "$APP/Contents/MacOS/agent-bell-hook"
codesign --verify --strict "$APP"
printf 'Verified CodeMarten %s package and preserved app/hook identity.\n' "$VERSION"
