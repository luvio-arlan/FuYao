#!/bin/zsh
# All updates target a private temporary folder. No TCC calls or app launches.
set -euo pipefail
ROOT="${0:A:h:h}"
D="$(mktemp -d)"
trap 'rm -rf "$D"' EXIT
swiftc "$ROOT/scripts/install_bundle.swift" -o "$D/install"
SIGN="${FUYAO_TEST_SIGN_ID:--}"
fixture() {
  local top="$1/Contents"
  mkdir -p "$top/MacOS" "$top/Resources"
  cp "$ROOT/apps/macos/Info.plist" "$top/"
  plutil -replace CFBundleIdentifier -string "$2" "$top/Info.plist"
  cp /usr/bin/true "$top/MacOS/FuYao"
  echo "$3" > "$top/Resources/test"
  codesign --force --sign "${4:-$SIGN}" "$1"
}
reject() {
  if "$D/install" --install "$1" "$2" 2>"$D/msg"; then echo "Unexpected replacement $2"; exit 1; fi
  grep -q '✗' "$D/msg"
}
APP="$D/扶摇.app"
fixture "$D/old.app" app.fuyao.mac original
fixture "$D/new.app" app.fuyao.mac updated
fixture "$D/unrelated.app" local.mock.other unrelated
fixture "$D/broken.app" app.fuyao.mac unchanged
echo modified > "$D/broken.app/Contents/Resources/test"
"$D/install" --install "$D/old.app" "$APP"
[[ "$(<"$APP/Contents/Resources/test")" == original ]]
reject "$D/broken.app" "$APP"
reject "$D/unrelated.app" "$APP"
reject "$D/new.app" "$D/unrelated.app"
ln -s "$APP" "$D/link.app"
reject "$D/new.app" "$D/link.app"
[[ -L "$D/link.app" ]]
if [[ "$SIGN" != "-" ]]; then
  fixture "$D/changed.app" app.fuyao.mac adhoc -
  reject "$D/changed.app" "$APP"
  grep -q "signing identity changed" "$D/msg"
fi
[[ "$(<"$APP/Contents/Resources/test")" == original ]]
[[ "$(<"$D/unrelated.app/Contents/Resources/test")" == unrelated ]]
"$D/install" --install "$D/new.app" "$APP"
[[ "$(<"$APP/Contents/Resources/test")" == updated ]]
[[ -x "$D/new.app/Contents/MacOS/FuYao" ]]
codesign --verify --strict --deep "$APP"
staging=("$D"/.fuyao-*(N))
(( $#staging == 0 ))
echo "✓ First install, replacement, rollback protection, signature, identity and link checks"
