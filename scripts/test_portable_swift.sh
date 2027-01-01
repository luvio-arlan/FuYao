#!/usr/bin/env bash
# Foundation-only production code and its existing XCTest cases, without the Mac SDK.
set -euo pipefail
cd "$(dirname "$0")/.."
export CARGO_TARGET_DIR="$PWD/Core/target"
cargo build --locked --offline --manifest-path Core/Cargo.toml -p fuyaffi
cd apps/macos
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/Sources/FuYaoKit" "$dir/Tests/FuYaoKitTests"
cat > "$dir/Package.swift" <<'EOF'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Portable", targets: [
    .target(name: "CoreFFI", publicHeadersPath: "include"),
    .target(name: "FuYaoKit", dependencies: ["CoreFFI"], swiftSettings: [.define("FUYAO_PORTABLE")]),
    .testTarget(name: "FuYaoKitTests", dependencies: ["FuYaoKit"])
])
EOF
cp -R Sources/CoreFFI "$dir/Sources/"
cp Sources/FuYaoKit/{CompletionGoal,Language,Skills,Interaction,RustCore}.swift "$dir/Sources/FuYaoKit/"
cp Tests/FuYaoKitTests/CompletionGoalTests.swift "$dir/Tests/FuYaoKitTests/"
swift test --package-path "$dir" -Xlinker "$CARGO_TARGET_DIR/debug/libfuyaffi.a" "$@"
