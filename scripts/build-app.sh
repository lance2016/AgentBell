#!/bin/bash
#
# Builds the branded app bundle from the Swift package.
#
#   scripts/build-app.sh            build the release app into build/ and launch it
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
source "$ROOT/scripts/app-brand.sh"
APP="$ROOT/build/$APP_BASENAME"
if [ -n "$LOCAL_LINKS" ] || [ -n "$LOCAL_COMMANDS" ] || [ -n "$LOCAL_TOOLBOX" ]; then
  APP="$ROOT/build/local/$APP_BASENAME"
fi
BUNDLE_ID="com.agentbell.AgentBell"
VERSION="2.19.0"

cd "$ROOT"

SWIFT_SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
RESOLVED_SDK_PATH="$(cd "$SWIFT_SDK_PATH" && pwd -P)"
SDK_PARENT="$(dirname "$RESOLVED_SDK_PATH")"
if [ "$(basename "$RESOLVED_SDK_PATH")" = "MacOSX27.0.sdk" ] \
  && [ -d "$SDK_PARENT/MacOSX26.5.sdk" ]; then
  SWIFT_SDK_PATH="$SDK_PARENT/MacOSX26.5.sdk"
  echo "==> using compatible SDK $(basename "$SWIFT_SDK_PATH")"
fi

SWIFT_CACHE_ROOT="${TMPDIR:-/tmp}/agentbell-swift-cache"
mkdir -p "$SWIFT_CACHE_ROOT/clang" "$SWIFT_CACHE_ROOT/swift"
export CLANG_MODULE_CACHE_PATH="$SWIFT_CACHE_ROOT/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$SWIFT_CACHE_ROOT/swift"

swift_build() {
  swift build --disable-sandbox --manifest-cache none --sdk "$SWIFT_SDK_PATH" \
    -debug-info-format none "$@"
}

echo "==> swift build -c release"
swift_build -c release --product AgentBell
swift_build -c release --product agent-bell-hook
BIN_DIR="$(swift_build -c release --show-bin-path)"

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
    <key>CFBundleName</key><string>Product</string>
    <key>CFBundleDisplayName</key><string>Product</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Product</string>
</dict>
</plist>
PLIST
PLIST_PATH="$APP/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleName -string "$DISPLAY_NAME" "$PLIST_PATH"
/usr/bin/plutil -replace CFBundleDisplayName -string "$DISPLAY_NAME" "$PLIST_PATH"
/usr/bin/plutil -replace NSAppleEventsUsageDescription -string "$DISPLAY_NAME 要控制你的终端（Ghostty、iTerm2 或「终端」），回到会话所在的窗口和标签页，或在那里打开新会话。" "$PLIST_PATH"
/usr/bin/plutil -insert AgentBellCanonicalAppBasename -string "$APP_BASENAME" "$PLIST_PATH"
/usr/bin/plutil -insert AgentBellPreviousAppBasenames -array "$PLIST_PATH"
i=0
for previous in "${PREVIOUS_APP_BASENAMES[@]}"; do
  /usr/bin/plutil -insert "AgentBellPreviousAppBasenames.$i" -string "$previous" "$PLIST_PATH"
  i=$((i+1))
done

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
  DEST="/Applications/$APP_BASENAME"
  OLD="$DEST"
  FOUND=0
  # Extra copies under other known names, parked until the new app starts.
  LEGACY_DUPLICATES=()
  if [ -e "$DEST" ] || [ -L "$DEST" ]; then FOUND=1; fi
  for previous in "${PREVIOUS_APP_BASENAMES[@]}"; do
    path="/Applications/$previous"
    [ "$path" != "$DEST" ] || continue
    [ -e "$path" ] || [ -L "$path" ] || continue
    if [ "$FOUND" = 1 ]; then
      if [ ! -L "$OLD" ] && [ ! -L "$path" ] && [[ "$OLD" -ef "$path" ]]; then
        # The alternate spelling can be the original on a case-insensitive volume.
        if [ "$OLD" = "$DEST" ]; then OLD="$path"; fi
        continue
      fi
      if [ -L "$OLD" ] || [ -L "$path" ] \
        || [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$OLD/Contents/Info.plist" 2>/dev/null || true)" != "$BUNDLE_ID" ] \
        || [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$path/Contents/Info.plist" 2>/dev/null || true)" != "$BUNDLE_ID" ]; then
        echo "    several known app names exist and one is not a recognized $DISPLAY_NAME bundle; refusing to replace any" >&2
        exit 1
      fi
      echo "    $previous also exists; preserving it until the new app starts"
      LEGACY_DUPLICATES+=("$path")
      continue
    fi
    OLD="$path"
    FOUND=1
  done
  if [ -e "$OLD" ] || [ -L "$OLD" ]; then
    if [ -L "$OLD" ] || [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$OLD/Contents/Info.plist" 2>/dev/null || true)" != "$BUNDLE_ID" ]; then
      echo "    refusing to replace an unrelated app or symlink at $OLD" >&2
      exit 1
    fi
  fi
  STAGING="$(mktemp -d "/Applications/.CodeMarten-update-XXXXXX")"
  STAGED_APP="$STAGING/$APP_BASENAME"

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

  # A prior manual install can leave several basenames behind. Park the recognized
  # legacy bundles inside the staging directory so the swap helper can remove them
  # only after the canonical bundle has launched successfully.
  if [ "${#LEGACY_DUPLICATES[@]}" -gt 0 ]; then
    for duplicate in "${LEGACY_DUPLICATES[@]}"; do
      mv "$duplicate" "$STAGING/legacy-$(basename "$duplicate")"
    done
  fi

  # The helper owns the stage from here. Never delete it on failure: it can contain
  # the only remaining previous bundle.
  trap - EXIT
  MODE=install
  if [ "$LAUNCH" = 0 ]; then MODE=install-no-launch; fi
  if ! "$STAGED_APP/Contents/MacOS/AgentBell" --codemarten-update-swap \
        0 "$STAGED_APP" "$OLD" "$DEST" "$STAGING" "$MODE"; then
    echo "    installation did not complete; see $STAGING/install.log (if present) for recovery" >&2
    if [ "${#LEGACY_DUPLICATES[@]}" -gt 0 ]; then
      for duplicate in "${LEGACY_DUPLICATES[@]}"; do
        echo "    the previous $(basename "$duplicate") is preserved at $STAGING/legacy-$(basename "$duplicate")" >&2
      done
    fi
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
