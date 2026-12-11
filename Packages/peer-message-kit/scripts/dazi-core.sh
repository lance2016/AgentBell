#!/bin/sh
# Builds DaziCore.xcframework, the Rust messaging core, from a dazi checkout and puts it
# beside Package.swift, where the DaziCore binary target expects it. Not kept in git.
# Usage: DAZI_DIR=/path/to/dazi scripts/dazi-core.sh
set -eu
kit="$(cd "$(dirname "$0")/.." && pwd)"
dazi="${DAZI_DIR:?set DAZI_DIR to the dazi checkout}"
"$dazi/scripts/build-xcframework.sh" "$kit"
