#!/bin/sh
# Builds PeerCore.xcframework, the C interface (crates/peer-ffi) the Swift messaging
# package links, and puts it where Packages/peer-message-kit/Package.swift expects it.
# Apple silicon always; Intel too when its Rust target is installed
# (rustup target add x86_64-apple-darwin).
# Usage: scripts/build-xcframework.sh [output folder]   (default: ../peer-message-kit)
set -eu
cd "$(dirname "$0")/.."
out="${1:-../peer-message-kit}"
# LUMO runs on macOS 14 and later.
export MACOSX_DEPLOYMENT_TARGET=14.0

targets="aarch64-apple-darwin"
if rustup target list --installed | grep -qx x86_64-apple-darwin; then
    targets="$targets x86_64-apple-darwin"
else
    echo "note: x86_64-apple-darwin is not installed; building for Apple silicon only" >&2
fi
libraries=""
for target in $targets; do
    cargo build --release --locked -p peer-ffi --target "$target"
    libraries="$libraries target/$target/release/libpeer_ffi.a"
done

mkdir -p target/xcframework "$out"
# shellcheck disable=SC2086
lipo -create $libraries -output target/xcframework/libpeer_core.a
rm -rf "$out/PeerCore.xcframework"
xcodebuild -create-xcframework \
    -library target/xcframework/libpeer_core.a \
    -headers crates/peer-ffi/include \
    -output "$out/PeerCore.xcframework" >/dev/null
echo "$out/PeerCore.xcframework"
