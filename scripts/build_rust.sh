#!/bin/zsh
# 同步静态库、头文件，只有 Rust 产物变化时才使 SwiftPM 的链接缓存失效。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/Core"
PROFILE="${1:-release}"
case "$PROFILE" in
  release) cargo build --locked --release -p fuyaffi ;;
  debug) cargo build --locked -p fuyaffi ;;
  *) echo "Usage: scripts/build_rust.sh [debug|release]" >&2; exit 2 ;;
esac
BRIDGE="$ROOT/apps/macos/Sources/CoreFFI"
HEADER=crates/ffi/include/fuyacore.h
if ! cmp -s "$HEADER" "$BRIDGE/include/fuyacore.h"; then cp "$HEADER" "$BRIDGE/include/"; fi

# SwiftPM 跟踪 C 源文件，无法单独发现替换过的外部 .a。更新 shim 触发重链。
# 静态库与 dylib 分开放，避免产物依赖本机构建目录。
SRC="target/$PROFILE/libfuyaffi.a"
DEST="target/static/libfuyaffi.a"
mkdir -p target/static
if ! cmp -s "$SRC" "$DEST"; then
  cp "$SRC" "$DEST.$$.tmp"
  mv -f "$DEST.$$.tmp" "$DEST"
  touch "$BRIDGE/shim.c"
fi
echo "built libfuyaffi ($PROFILE): $(du -h "$SRC" | cut -f1)"
