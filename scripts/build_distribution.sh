#!/bin/zsh
# Build only. No installation, credentials, signing identity changes, or upload.
set -euo pipefail
if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
  print -u2 'Build on an arm64 Mac with the macOS 26 SDK.'
  exit 2
fi
ROOT="${0:A:h:h}"
cd "$ROOT"
OUT="$ROOT/build/distribution"
if [[ -e "$OUT" || -L "$OUT" ]]; then
  print -u2 "Move the previous build/distribution first. Nothing replaced."
  exit 2
fi
REVISION="$(git rev-parse --verify HEAD)"
if [[ "$REVISION" != "${GITHUB_SHA:-$REVISION}" || -n "$(git status --porcelain --untracked-files=normal)" ]]; then
  print -u2 "Build the distribution from a clean checkout of the requested commit."
  exit 2
fi
FUYAO_LOCAL=0 ./scripts/package_app.sh
APP="$ROOT/build/FuYao.app"
NAME="$(python3 -B scripts/inspect_distribution.py --bundle "$APP")"
verify_app() {
  local app="$1"
  codesign --verify --deep --strict --verbose=2 "$app"
  [[ "$(lipo -archs "$app/Contents/MacOS/FuYao")" == arm64 ]]
  [[ ! -e "$app/Contents/MacOS/FuYaoLocal" ]]
  for resource in LICENSE NOTICE Rust-LICENSES.txt AppIcon.icns; do
    [[ -s "$app/Contents/Resources/$resource" ]] || return 1
  done
  "$app/Contents/MacOS/FuYao" --diagnose |
    python3 -B scripts/inspect_distribution.py --bundle "$app" --launch-revision "$REVISION"
}
verify_app "$APP"
STAGE="$(mktemp -d "$ROOT/build/.fuyao-image.XXXXXXXX")"
MOUNT="$STAGE/mount"
MOUNTED=0
cleanup() {
  if (( MOUNTED )); then hdiutil detach "$MOUNT" || return 1; fi
  rm -rf -- "$STAGE"
}
trap cleanup EXIT
mkdir "$STAGE/content" "$MOUNT" "$STAGE/package"
ditto "$APP" "$STAGE/content/扶摇.app"
ln -s /Applications "$STAGE/content/Applications"
hdiutil create -fs HFS+ -volname "扶摇" -srcfolder "$STAGE/content" -format UDZO "$STAGE/package/$NAME"
hdiutil verify "$STAGE/package/$NAME"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$MOUNT" "$STAGE/package/$NAME"
MOUNTED=1
verify_app "$MOUNT/扶摇.app"
[[ "$(readlink "$MOUNT/Applications")" == /Applications ]]
cmp "$APP/Contents/MacOS/FuYao" "$MOUNT/扶摇.app/Contents/MacOS/FuYao"
hdiutil detach "$MOUNT"
MOUNTED=0
(cd "$STAGE/package" && shasum -a 256 "$NAME" > SHA256SUMS)
python3 -B scripts/inspect_distribution.py "$STAGE/package"
mv "$STAGE/package" "$OUT"
echo "$OUT/$NAME"
