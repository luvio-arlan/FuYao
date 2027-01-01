#!/usr/bin/env bash
# Run in the Linux development workspace. Keep the Mac checks separate.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Linux ]]; then
    echo "On macOS, run ./scripts/verify.sh instead." >&2
    exit 2
fi
export PATH="$HOME/.cargo/bin:$HOME/.local/bin:$PATH"
export PYTHONDONTWRITEBYTECODE=1
unset CARGO_BUILD_TARGET
export CARGO_TARGET_DIR="$PWD/Core/target"
case "${1:-test}" in
    setup)
        if ! command -v rustup >/dev/null && ! command -v rustc >/dev/null; then
            installer="$(mktemp)"
            trap 'rm -f "$installer"' EXIT
            curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs -o "$installer"
            sh "$installer" -y --profile minimal --no-modify-path --default-toolchain none
        fi
        if command -v rustup >/dev/null; then
            rustup toolchain install 1.100.1 --profile minimal --component rustfmt,clippy --no-self-update
            rustup override set 1.100.1
        fi
        if ! command -v protoc >/dev/null; then
            python3 -m venv "$HOME/.local/share/fuyao-protoc"
            "$HOME/.local/share/fuyao-protoc/bin/python" -m pip install --disable-pip-version-check 'protoc-wheel-0==30.2'
        fi
        cargo fetch --locked --manifest-path Core/Cargo.toml
        ;;
    test) ;;
    *) echo "Usage: scripts/cloud.sh [setup|test]" >&2; exit 2 ;;
esac
export PATH="$HOME/.local/share/fuyao-protoc/bin:$PATH"
for tool in cc cargo rustc rustfmt cargo-clippy python3 protoc zsh shasum; do
    command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
done
rustc --version
protoc --version
cargo metadata --offline --locked --manifest-path Core/Cargo.toml --format-version 1 >/dev/null
if [[ "${1:-test}" == test ]]; then
    SKIP_SWIFT=1 ./scripts/verify.sh
    python3 -B scripts/summarize_loop.py Docs/evidence/loop-strict.jsonl --repeat 5
fi
