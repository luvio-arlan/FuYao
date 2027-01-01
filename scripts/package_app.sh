#!/bin/zsh
# Usage: scripts/package_app.sh [--install|--dev]
# FUYAO_LOCAL=auto bundles a previously built runner. Set 0 for a slim build,
# or 1 to require the runner. Neither option downloads any weights.
set -euo pipefail
ROOT="${0:A:h:h}"
FLAGS=(-c release)
OUT="$ROOT/build/FuYao.app"
DEV=0
case "${1:-}" in
  --dev)
    [[ "${FUYAO_DEV_FAST:-0}" == "1" ]] && FLAGS=(-c debug)
    FLAGS+=(-Xswiftc -DFUYAO_DEV --scratch-path "$ROOT/apps/macos/.build/dev")
    OUT="$ROOT/build/dev/扶摇开发版.app"
    DEV=1 ;;
  ""|--install) ;;
  *) echo "Usage: scripts/package_app.sh [--install|--dev]" >&2; exit 2 ;;
esac
LOCAL="$ROOT/build/local"
WITH_LOCAL="${FUYAO_LOCAL:-auto}"
case "$WITH_LOCAL" in
  auto) if [[ -x "$LOCAL/FuYaoLocal" ]]; then WITH_LOCAL=1; else WITH_LOCAL=0; fi ;;
  1) [[ -x "$LOCAL/FuYaoLocal" ]] || "$ROOT/scripts/build_local.sh" ;;
  0) ;;
  *) echo "Expected FUYAO_LOCAL=auto, 0 or 1." >&2; exit 2 ;;
esac

"$ROOT/scripts/build_rust.sh" release
cd "$ROOT/apps/macos"
swift build "${FLAGS[@]}" --product FuYao
BIN="$(swift build "${FLAGS[@]}" --show-bin-path)/FuYao"

mkdir -p "${OUT:h}"
STAGE="$(mktemp -d "${OUT:h}/.fuyao-build.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
BUNDLE="$STAGE/${OUT:t}"
CONTENTS="$BUNDLE/Contents"
RES="$CONTENTS/Resources"
MAC="$CONTENTS/MacOS"
mkdir -p "$MAC" "$RES/Samples/quotes" "$RES/Samples/todos" "$RES/Vendors"
cp "$BIN" "$MAC/FuYao"
strip -x "$MAC/FuYao"
cp Info.plist "$CONTENTS/"
# 只给无本地改动的 Git 构建标记提交，避免把试验副本当作已发布源码。
if [[ -e "$ROOT/.git" ]] && revision="$(git -C "$ROOT" rev-parse --verify HEAD)" &&
   changes="$(git -C "$ROOT" status --porcelain --untracked-files=normal)" && [[ -z "$changes" ]]; then
  plutil -insert FuYaoGitRevision -string "$revision" "$CONTENTS/Info.plist"
fi
cp -R Resources/*.lproj "$RES/"
plutil -convert binary1 "$RES"/*.lproj/InfoPlist.strings
if (( DEV )); then
  plutil -replace CFBundleIdentifier -string app.fuyao.mac.dev "$CONTENTS/Info.plist"
  for key in CFBundleName CFBundleDisplayName; do
    plutil -replace "$key" -string "扶摇开发版" "$CONTENTS/Info.plist"
    plutil -replace "$key" -string "扶摇开发版" "$RES/zh-Hans.lproj/InfoPlist.strings"
    plutil -replace "$key" -string "FuYao Dev" "$RES/en.lproj/InfoPlist.strings"
  done
fi
plutil -lint "$CONTENTS/Info.plist" "$RES"/*.lproj/InfoPlist.strings
cp "$ROOT"/fixtures/scenarios/scene3_quote_compare/material/*.txt "$RES/Samples/quotes/"
cp "$ROOT"/fixtures/scenarios/scene2_meeting_todos/material/*.md "$RES/Samples/todos/"
mkdir -p "$RES/Samples/en/quotes" "$RES/Samples/en/todos"
cp "$ROOT"/fixtures/english/quotes/*.txt "$RES/Samples/en/quotes/"
cp "$ROOT"/fixtures/english/todos/*.md "$RES/Samples/en/todos/"
cp "$ROOT/LICENSE" "$ROOT/NOTICE" "$RES/"
python3 "$ROOT/scripts/third_party.py" --output "$RES/Rust-LICENSES.txt"
cp Resources/Vendors/* "$RES/Vendors/"
if [[ -f AppIcon.icns ]]; then cp AppIcon.icns "$RES/"; fi

SIGN="${FUYAO_SIGN_ID:-$(security find-certificate -c "FuYao Local Signing" -Z 2>/dev/null | awk '/SHA-1/{print $3; exit}' || true)}"
[[ -n "$SIGN" ]] || echo "仅临时签名。更新时系统可能再次询问权限。可用 scripts/make_cert.sh 创建稳定的本机签名。"
if (( WITH_LOCAL )); then
  cp "$LOCAL/FuYaoLocal" "$MAC/"
  cp "$LOCAL/LocalRunner-LICENSES.txt" "$RES/"
  if [[ -f "$LOCAL/default.metallib" ]]; then cp "$LOCAL"/{default,ggml-tensor}.metallib "$RES/"; fi
  codesign --force --sign "${SIGN:--}" --options runtime "$MAC/FuYaoLocal"
fi
# 替扶摇存取钥匙串的小帮手。钥匙串认的是它的指纹，指纹变一次，用户就被多问一次密码。
# 所以源码没变、证书没变时，直接沿用已经装着的那一份，连编译器升级都不影响。
KEYS="$CONTENTS/XPCServices/FuYaoKeys.xpc"
if [[ -n "$SIGN" ]] && (( ! DEV )); then
  SRC=(Sources/FuYaoKeys/main.swift Sources/FuYaoKeys/Info.plist Sources/KeyLink/KeyLink.swift)
  STAMP="$(cat "${SRC[@]}" | shasum -a 256 | cut -c1-16)"
  mkdir -p "${KEYS:h}"
  for old in "/Applications/扶摇.app" "$OUT"; do
    old="$old/Contents/XPCServices/FuYaoKeys.xpc"
    [[ -d "$old" && "$(plutil -extract FuYaoSource raw "$old/Contents/Info.plist" 2>/dev/null)" == "$STAMP" ]] || continue
    codesign --verify --strict -R="certificate leaf = H\"$SIGN\"" "$old" 2>/dev/null || continue
    ditto "$old" "$KEYS"
    break
  done
  if [[ ! -d "$KEYS" ]]; then
    swift build "${FLAGS[@]}" --product FuYaoKeys
    mkdir -p "$KEYS/Contents/MacOS"
    cp "${BIN:h}/FuYaoKeys" "$KEYS/Contents/MacOS/"
    strip -x "$KEYS/Contents/MacOS/FuYaoKeys"
    cp Sources/FuYaoKeys/Info.plist "$KEYS/Contents/"
    plutil -insert FuYaoSource -string "$STAMP" "$KEYS/Contents/Info.plist"
    codesign --force --sign "$SIGN" --options runtime "$KEYS"
  fi
fi
for executable in "$MAC"/* "$KEYS"/Contents/MacOS/*(N); do
  if otool -L "$executable" | tail -n +2 | grep -F "$ROOT" >/dev/null; then
    echo "✗ 可执行文件依赖本机构建目录" >&2
    exit 1
  fi
done
codesign --force --sign "${SIGN:--}" --options runtime --entitlements FuYao.entitlements "$BUNDLE"
swiftc "$ROOT/scripts/install_bundle.swift" -o "$STAGE/install_bundle"
"$STAGE/install_bundle" --build "$BUNDLE" "$OUT"
echo "✓ $OUT  $(du -sh "$OUT" | cut -f1)"
if [[ "${1:-}" == "--install" ]]; then
  APP="/Applications/扶摇.app"
  "$STAGE/install_bundle" --install "$OUT" "$APP"
  echo "✓ $APP"
fi
