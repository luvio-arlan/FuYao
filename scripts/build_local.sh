#!/bin/zsh
# Optional text inference component, built from a pinned upstream source.
# Requires CMake, a C++17 toolchain and Git. Does not download model weights.
set -euo pipefail
ROOT="${0:A:h:h}"
TAG=v1.3.0
REV=f1abd29bce8675f9c57a8d970e8a520b37f87b2a
OUT="$ROOT/build/local"
SOURCE="${LLAMA_SOURCE:-$OUT/llama.cpp-$TAG}"
OBJECTS="${FUYAO_LOCAL_BUILD:-$OUT/objects}"
mkdir -p "$OUT"
if ! command -v cmake >/dev/null; then
  echo "This optional build needs CMake 3.24 or newer. See Docs/ENGINEERING.md." >&2
  exit 1
fi
if [[ ! -d "$SOURCE" && -z "${LLAMA_SOURCE:-}" ]]; then
  git clone --branch "$TAG" --depth 1 https://github.com/ggml-org/llama.cpp.git "$SOURCE"
fi
if [[ "$(git -C "$SOURCE" rev-parse HEAD)" != "$REV" ]] || ! git -C "$SOURCE" diff --quiet HEAD --; then
  echo "Expected an unmodified llama.cpp $TAG ($REV)." >&2
  exit 1
fi
METAL="${FUYAO_METAL:-auto}"
case "$METAL" in
  auto) if xcrun metal --version >/dev/null 2>&1; then METAL=1; else METAL=0; fi ;;
  0|1) ;;
  *) echo "Expected FUYAO_METAL=auto, 0 or 1." >&2; exit 2 ;;
esac
EXTRA=()
if [[ -z "${CMAKE_GENERATOR:-}" ]] && command -v ninja >/dev/null; then EXTRA+=(-G Ninja); fi
cmake -S "$ROOT/apps/local" -B "$OBJECTS" "${EXTRA[@]}" \
  -DLLAMA_SOURCE="$SOURCE" -DFUYAO_PRECOMPILE_METAL="$METAL" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0
cmake --build "$OBJECTS" --config Release -j "${FUYAO_JOBS:-6}" --target FuYaoLocal
STAGE="$(mktemp -d "$OUT/.stage.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
BIN="$OBJECTS/FuYaoLocal"
[[ -x "$BIN" ]] || BIN="$OBJECTS/Release/FuYaoLocal"
cp "$BIN" "$STAGE/FuYaoLocal"
strip -x "$STAGE/FuYaoLocal"
# Embed notices with the optional component. Weights have separate terms.
(
  cd "$SOURCE"
  echo "llama.cpp $TAG · https://github.com/ggml-org/llama.cpp/tree/$REV"
  for license in LICENSE licenses/LICENSE-jsonhpp vendor/{cpp-httplib,wuffs}/LICENSE \
      vendor/hash/rotate-bits/LICENSE.md vendor/hash/{sha256,xxhash}/LICENSE; do
    printf '\n===== %s =====\n' "$license"
    cat "$license"
  done
  printf '\n===== sha1 =====\n'
  sed -n '4,8p' vendor/hash/sha1/sha1.h
  printf '\n===== miniaudio =====\n'
  sed -n '/This software is available as a choice of the following licenses/,$p' vendor/miniaudio/miniaudio.h
  printf '\n===== sheredom =====\n'
  sed -n '1,31p' vendor/sheredom/subprocess.h
  printf '\n===== llamafile =====\n'
  sed -n '1,20p' ggml/src/ggml-cpu/llamafile/sgemm.cpp
) >"$STAGE/LocalRunner-LICENSES.txt"
# Keep kernels next to the standalone executable for offline probes.
# App packaging copies them into the signed Resources directory instead.
for lib in default.metallib ggml-tensor.metallib; do
  if (( METAL )); then
    cp "$OBJECTS/bin/$lib" "$STAGE/$lib"
    mv -f "$STAGE/$lib" "$OUT/"
  else
    rm -f "$OUT/$lib"
  fi
done
mv -f "$STAGE/LocalRunner-LICENSES.txt" "$OUT/"
mv -f "$STAGE/FuYaoLocal" "$OUT/"
echo "✓ $OUT/FuYaoLocal ($(du -sh "$OUT/FuYaoLocal" | cut -f1))"
