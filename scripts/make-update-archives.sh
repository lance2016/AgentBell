#!/bin/bash
# Produces both unsigned payloads. release.sh signs and publishes each separately.
set -euo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: make-update-archives.sh path/to/product.app output-directory version" >&2
  exit 64
fi
APP="$1"
OUT="$2"
VERSION="$3"
CANONICAL="$(/usr/bin/plutil -extract AgentBellCanonicalAppBasename raw -expect string "$APP/Contents/Info.plist")"
if [ "$(basename "$APP")" != "$CANONICAL" ]; then
  echo "unexpected bundle basename: $APP (expected $CANONICAL)" >&2
  exit 64
fi
case "$VERSION" in
  ""|*[!0-9.]*) echo "invalid dotted version: $VERSION" >&2; exit 64 ;;
esac
mkdir -p "$OUT"
TEMP="$(mktemp -d "$OUT/.update-archives.XXXXXX")"
trap 'rm -rf "$TEMP"' EXIT

# 2.14 chooses a strict suffix and then opens the installed basename inside the ZIP.
# Never give the canonical archive a name that can satisfy the old suffix.
LEGACY="AgentBell-$VERSION-macOS-AppleSilicon.zip"
MODERN="CodeMarten-$VERSION-macOS-AppleSilicon-v2.zip"
/usr/bin/ditto "$APP" "$TEMP/AgentBell.app"
/usr/bin/ditto -c -k --keepParent "$TEMP/AgentBell.app" "$TEMP/$LEGACY"
# 2.15–2.18 look only for these wrapper names. The signed Info.plist inside
# declares the real product filename, so neither wrapper needs to change.
/usr/bin/ditto "$APP" "$TEMP/CodeMarten.app"
/usr/bin/ditto -c -k --keepParent "$TEMP/CodeMarten.app" "$TEMP/$MODERN"
/bin/mv -f "$TEMP/$LEGACY" "$TEMP/$MODERN" "$OUT/"
