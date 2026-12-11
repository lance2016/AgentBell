#!/bin/bash
# Produces the unsigned update archive. release.sh signs and publishes it.
set -euo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: make-update-archives.sh path/to/product.app output-directory version" >&2
  exit 64
fi
APP="$1"
OUT="$2"
VERSION="$3"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/app-brand.sh"
if [ "$(basename "$APP")" != "$APP_BASENAME" ]; then
  echo "unexpected bundle basename: $APP (expected $APP_BASENAME)" >&2
  exit 64
fi
case "$VERSION" in
  ""|*[!0-9.]*) echo "invalid dotted version: $VERSION" >&2; exit 64 ;;
esac
mkdir -p "$OUT"
# The suffix is ReleaseCheck.archiveSuffix; the app inside is the only one in the ZIP.
/usr/bin/ditto -c -k --keepParent "$APP" "$OUT/$DOWNLOAD_NAME-$VERSION-update.zip"
