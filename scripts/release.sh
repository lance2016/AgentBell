#!/bin/bash
#
# Builds, packages and publishes the version set in scripts/build-app.sh.
#
#   scripts/release.sh             build, sign the update archive and create the GitHub release
#   scripts/release.sh --dry-run   build and sign into build/release without publishing
#
# Uploads a dmg for manual installs and a zip with its Ed25519 signature for the app's
# in-place updates (UpdateInstaller). The signing key lives outside the repository, at
# $LUMO_UPDATE_KEY or ~/.lumo/updater.key; see scripts/update-key.swift.

set -euo pipefail

DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/app-brand.sh"

fail() { echo "error: $*" >&2; exit 1; }

VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' scripts/build-app.sh)"
[ -n "$VERSION" ] || fail "no VERSION in scripts/build-app.sh"
TAG="v$VERSION"
KEY="${LUMO_UPDATE_KEY:-$HOME/.lumo/updater.key}"
OUT="$ROOT/build/release"
NAME="$DOWNLOAD_NAME-$VERSION-macOS-AppleSilicon"
UPDATE="$DOWNLOAD_NAME-$VERSION-update"

[ -f "$KEY" ] || fail "update signing key not found at $KEY"
EMBEDDED="$(sed -n 's/.*publicKey = "\(.*\)"$/\1/p' Sources/BellCore/Updates/UpdateSignature.swift)"
[ "$(swift scripts/update-key.swift public "$KEY")" = "$EMBEDDED" ] \
  || fail "$KEY does not match UpdateSignature.publicKey; installed apps would reject this release"
grep -q "^## $VERSION " CHANGELOG.md || fail "CHANGELOG.md has no section for $VERSION"

# The app's "这一版的新变化" sheet shows ReleaseNotes.items. A new minor or major version
# must bring its own items; a patch release may keep the last ones.
NOTES_FILE="Sources/Lumo/Settings/WhatsNewView.swift"
LAST_TAG="$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true)"
LAST_VERSION="${LAST_TAG#v}"
if [ -n "$LAST_TAG" ] && [ "${VERSION%.*}" != "${LAST_VERSION%.*}" ]; then
  release_items() { sed -n '/static let items = \[/,/^    \]/p'; }
  [ "$(git show "$LAST_TAG:$NOTES_FILE" 2>/dev/null | release_items)" != "$(release_items < "$NOTES_FILE")" ] \
    || fail "ReleaseNotes.items in $NOTES_FILE is unchanged since $LAST_TAG; write the items for $VERSION"
fi

if [ "$DRY_RUN" = 0 ]; then
  [ -z "$(git status --porcelain)" ] || fail "working tree is not clean"
  git fetch --quiet origin
  git merge-base --is-ancestor HEAD origin/main || fail "HEAD is not on origin/main; push first"
  ! gh release view "$TAG" >/dev/null 2>&1 || fail "release $TAG already exists"
fi

# Pages kept on this machine only (LocalExtensions/, see Package.swift) stay out of what is uploaded.
export LUMO_PUBLIC_BUILD=1
scripts/build-app.sh --no-launch
APP="$ROOT/build/$APP_BASENAME"
/bin/bash scripts/verify-release-package.sh "$APP"
/bin/bash scripts/verify-update-archives.sh "$APP"
swift test --filter 'UpdateSwapTests|InstallPlanTests|ReleaseCheckTests|WorkspaceNavigationTests|MergeRequestPublisherTests'
# An ad-hoc signature differs on every build, so users would have to grant terminal
# control and accessibility again after each update.
SIGNATURE_INFO="$(codesign -dv "$APP" 2>&1)"
[[ "$SIGNATURE_INFO" != *"Signature=adhoc"* ]] || fail "app is signed ad hoc; install a signing certificate"

echo "==> packaging into $OUT"
rm -rf "$OUT"
mkdir -p "$OUT/dmg"
ditto "$APP" "$OUT/dmg/$APP_BASENAME"
ln -s /Applications "$OUT/dmg/Applications"
hdiutil create -quiet -volname "$DISPLAY_NAME" -srcfolder "$OUT/dmg" -format UDZO "$OUT/$NAME.dmg"
rm -rf "$OUT/dmg"
/bin/bash scripts/make-update-archives.sh "$APP" "$OUT" "$VERSION"
swift scripts/update-key.swift sign "$KEY" "$OUT/$UPDATE.zip" > "$OUT/$UPDATE.zip.sig"

{
  awk -v heading="## $VERSION " '
    index($0, heading) == 1 { found = 1; next }
    found && /^## / { exit }
    found { print }
  ' CHANGELOG.md | sed '/./,$!d'
  cat <<NOTES

## 下载

| 文件 | 适用于 |
| --- | --- |
| \`$NAME.dmg\` | Apple 芯片（M1 及更新）的 Mac，macOS 14 或更新 |

暂不支持 Intel 芯片的 Mac。zip 和 \`.sig\` 供应用内更新使用，不用手动下载。

## 安装

- 已经装了 ${DISPLAY_NAME}：在「设置 › 关于」里更新。
- 新装：打开 dmg，把 ${DISPLAY_NAME} 拖进「应用程序」。这个版本没有经过 Apple 公证，第一次打开如果被拦，到「系统设置 › 隐私与安全性」里点「仍要打开」。
NOTES
} > "$OUT/notes.md"

ls -l "$OUT"

if [ "$DRY_RUN" = 1 ]; then
  echo "==> dry run: not publishing $TAG"
  exit 0
fi

echo "==> publishing $TAG"
gh release create "$TAG" --target "$(git rev-parse HEAD)" --title "$DISPLAY_NAME $VERSION" --notes-file "$OUT/notes.md" \
  "$OUT/$NAME.dmg" "$OUT/$UPDATE.zip" "$OUT/$UPDATE.zip.sig"
echo "==> done"
