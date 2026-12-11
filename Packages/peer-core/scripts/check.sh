#!/bin/sh
# Format, lints and tests, then the other systems dazi ships on still build.
set -eu
cd "$(dirname "$0")/.."

cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace --quiet

for target in x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu x86_64-pc-windows-msvc aarch64-pc-windows-msvc; do
    if rustup target list --installed | grep -qx "$target"; then
        cargo clippy --workspace --target "$target" --quiet -- -D warnings
    else
        echo "note: $target is not installed; skipped" >&2
    fi
done
echo "all checks passed"
