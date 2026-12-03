#!/bin/bash
#
# Builds AgentBell.app from the Swift package.
#
#   scripts/build-app.sh            build release into build/CodeMarten.app and launch it
#   scripts/build-app.sh --install     replace the installed copy and launch it
#   scripts/build-app.sh --no-launch   build, package and sign without opening the app
#   scripts/build-app.sh --local-links FILE   bundle a private link catalog in build/local
#   scripts/build-app.sh --local-commands FILE   seed private command templates in build/local
#   scripts/build-app.sh --local-toolbox FILE   bundle private toolbox settings (OSS consoles) in build/local
#
# Notifications only work from inside an app bundle, so run the .app rather than
# `swift run` when testing anything beyond the panel.

set -euo pipefail

INSTALL=0
LAUNCH=1
LOCAL_LINKS=""
LOCAL_COMMANDS=""
LOCAL_TOOLBOX=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --install) INSTALL=1 ;;
    --no-launch) LAUNCH=0 ;;
    --local-links)
      if [ "$#" -lt 2 ] || [ ! -f "$2" ]; then
        echo "--local-links requires an existing catalog file" >&2
        exit 2
      fi
      LOCAL_LINKS="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
      shift
      ;;
    --local-commands)
      if [ "$#" -lt 2 ] || [ ! -f "$2" ]; then
        echo "--local-commands requires an existing templates file" >&2
        exit 2
      fi
      LOCAL_COMMANDS="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
      shift
      ;;
    --local-toolbox)
      if [ "$#" -lt 2 ] || [ ! -f "$2" ]; then
        echo "--local-toolbox requires an existing settings file" >&2
        exit 2
      fi
      LOCAL_TOOLBOX="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
      shift
      ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build/CodeMarten.app"
if [ -n "$LOCAL_LINKS" ] || [ -n "$LOCAL_COMMANDS" ] || [ -n "$LOCAL_TOOLBOX" ]; then
  APP="$ROOT/build/local/CodeMarten.app"
fi
BUNDLE_ID="com.agentbell.AgentBell"
DISPLAY_NAME="CodeMarten"
VERSION="2.16.0"

cd "$ROOT"

echo "==> swift build -c release"
swift build -c release --product AgentBell
swift build -c release --product agent-bell-hook
BIN_DIR="$(swift build -c release --show-bin-path)"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/AgentBell" "$APP/Contents/MacOS/AgentBell"
# Copied to ~/Library/Application Support/AgentBell/bin on connect; settings.json points there.
cp "$BIN_DIR/agent-bell-hook" "$APP/Contents/MacOS/agent-bell-hook"
# Packaged by scripts/make-icon.swift; notification banners show it.
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp -R "$ROOT/Resources/DesktopMascot" "$APP/Contents/Resources/DesktopMascot"
cp -R "$ROOT/Resources/Donate" "$APP/Contents/Resources/Donate"
if [ -n "$LOCAL_LINKS" ]; then
  cp "$LOCAL_LINKS" "$APP/Contents/Resources/QuickLinkCatalog.json"
fi
if [ -n "$LOCAL_COMMANDS" ]; then
  cp "$LOCAL_COMMANDS" "$APP/Contents/Resources/CommandTemplates.json"
fi
if [ -n "$LOCAL_TOOLBOX" ]; then
  cp "$LOCAL_TOOLBOX" "$APP/Contents/Resources/Toolbox.json"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleExecutable</key><string>AgentBell</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>$DISPLAY_NAME</string>
    <key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>$DISPLAY_NAME 要控制你的终端（Ghostty、iTerm2 或「终端」），回到会话所在的窗口和标签页，或在那里打开新会话。</string>
</dict>
</plist>
PLIST

echo "==> signing"
# macOS keys the "control Ghostty" grant to the code signature. An ad-hoc signature
# changes on every build, so each rebuild would ask again. A development identity keeps
# the signature stable; without one we fall back to ad-hoc.
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
  | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')"
if [ -z "$IDENTITY" ]; then
  IDENTITY="-"
  echo "    no signing identity, using ad-hoc; Ghostty permission resets on rebuild"
else
  echo "    $IDENTITY"
fi
codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID.hook" "$APP/Contents/MacOS/agent-bell-hook"
codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP"

quit_running_copy() {
  pkill -x AgentBell 2>/dev/null && sleep 0.5 || true
}

if [ "$INSTALL" = 1 ]; then
  echo "==> installing into /Applications"
  DEST="/Applications/CodeMarten.app"
  OLD="/Applications/AgentBell.app"
  if [ -e "$DEST" ] || [ -L "$DEST" ]; then
    if [ -e "$OLD" ] || [ -L "$OLD" ]; then
      echo "    both app names exist; quit both and choose the copy to retain first" >&2
      exit 1
    fi
    OLD="$DEST"
  fi
  if [ -e "$OLD" ] || [ -L "$OLD" ]; then
    if [ -L "$OLD" ] || [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$OLD/Contents/Info.plist" 2>/dev/null || true)" != "$BUNDLE_ID" ]; then
      echo "    refusing to replace an unrelated app or symlink at $OLD" >&2
      exit 1
    fi
  fi
  STAGING="$(mktemp -d "/Applications/.CodeMarten-update-XXXXXX")"
  STAGED_APP="$STAGING/CodeMarten.app"

  # Until the helper starts, this directory cannot contain a previous app.
  trap 'rm -rf "$STAGING"' EXIT
  ditto "$APP" "$STAGED_APP"
  codesign --verify --strict "$STAGED_APP/Contents/MacOS/agent-bell-hook"
  codesign --verify --strict "$STAGED_APP"
  quit_running_copy
  if pgrep -x AgentBell >/dev/null; then
    echo "    the existing app did not quit; not replacing it" >&2
    exit 1
  fi

  # The helper owns the stage from here. Never delete it on failure: it can contain
  # the only remaining previous bundle.
  trap - EXIT
  MODE=install
  if [ "$LAUNCH" = 0 ]; then MODE=install-no-launch; fi
  if ! "$STAGED_APP/Contents/MacOS/AgentBell" --codemarten-update-swap \
        0 "$STAGED_APP" "$OLD" "$DEST" "$STAGING" "$MODE"; then
    echo "    installation did not complete; see $STAGING/install.log (if present) for recovery" >&2
    exit 1
  fi
  echo "==> done: $DEST"
else
  if [ "$LAUNCH" = 1 ]; then
    quit_running_copy
    open "$APP"
  fi
  echo "==> done: $APP"
fi
