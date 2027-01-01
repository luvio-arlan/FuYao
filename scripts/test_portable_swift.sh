#!/usr/bin/env bash
# Foundation-only production code and its existing XCTest cases, without the Mac SDK.
set -euo pipefail
cd "$(dirname "$0")/.."
export CARGO_TARGET_DIR="$PWD/Core/target"
profile="${FUYAO_TEST_PROFILE:-debug}"
case "$profile" in
    debug) cargo_profile=dev ;;
    release) cargo_profile=release ;;
    *) echo 'FUYAO_TEST_PROFILE must be debug or release' >&2; exit 2 ;;
esac
cargo build --locked --offline --manifest-path Core/Cargo.toml -p fuyaffi --profile "$cargo_profile"
cd apps/macos
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/Sources/FuYaoKit" "$dir/Tests/FuYaoKitTests"
cat > "$dir/Package.swift" <<'EOF'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Portable", targets: [
    .target(name: "EditCore"),
    .testTarget(name: "EditCoreTests", dependencies: ["EditCore"]),
    .target(name: "CoreFFI", publicHeadersPath: "include"),
    .target(name: "FuYaoKit", dependencies: ["CoreFFI"], swiftSettings: [.define("FUYAO_PORTABLE")]),
    .testTarget(name: "FuYaoKitTests", dependencies: ["FuYaoKit"], swiftSettings: [.define("FUYAO_PORTABLE")])
])
EOF
cp -R Sources/CoreFFI Sources/EditCore "$dir/Sources/"
cp -R Tests/EditCoreTests "$dir/Tests/"
cp Sources/FuYaoKit/{BundledSample,Brain,MotionWindow,VisualEvidence,VisualWord,VisualTiles,ScreenGeometry,GuideLocation,GuidePlacement,GuidedSteps,ShortPlan,ClickEffect,Motion,TargetWait,UserTakeover,PlatformDelivery,ObservationFrame,SceneSample,CheckedEdits,CompletionGoal,FormPlan,FormTransaction,Language,Skills,Interaction,RustCore,Ledger,LedgerStorage}.swift "$dir/Sources/FuYaoKit/"
cp Tests/FuYaoKitTests/{BundledSampleTests,MotionWindowTests,VisualEvidenceTests,VisualWordTests,VisualTilesTests,VisualRegionTests,GuideGeometryTests,GuidedStepsTests,ShortPlanTests,ClickEffectTests,PointerMotionTests,TargetWaitTests,TakeoverTests,DeliveryTests,ControlBridgeTests,SceneSampleTests,CheckedEditsTests,CompletionGoalTests,FormTransactionTests,LedgerTests,FormPlanTests}.swift "$dir/Tests/FuYaoKitTests/"
# The portable target has no ApplicationServices. Provide only the error
# case used by CheckedEdits. Never substitute a working AX operation.
echo 'enum AX { enum Failure: Error { case changed } }' > "$dir/Sources/FuYaoKit/AXFailure.swift"
export FUYAO_TEST_CUT="$dir/cut.v2.jsonl"
export FUYAO_TEST_TRACE="$dir/activity.v2.jsonl"
swift test -c "$profile" --package-path "$dir" -Xlinker "$CARGO_TARGET_DIR/$profile/libfuyaffi.a" "$@"
if [[ -f "$FUYAO_TEST_TRACE" ]]; then
    python3 -B ../../scripts/score.py --input "$FUYAO_TEST_TRACE" --json > "$dir/replay.json"
    python3 -B - "$dir/replay.json" <<'PYCODE'
import json, sys
with open(sys.argv[1], encoding="utf8") as f:
    r = json.load(f)
if r["score"] != dict(tasks=1, completed=1, revisions=2, verified_revisions=1):
    raise SystemExit(f"unexpected v2 replay {r['score']}")
print("Swift → Python · v2 replay checked")
PYCODE
fi

if [[ -f "$FUYAO_TEST_CUT" ]]; then
    python3 -B ../../scripts/score.py --input "$FUYAO_TEST_CUT" --json > "$dir/cut.json"
    python3 -B - "$dir/cut.json" <<'PYCODE'
import json, sys
with open(sys.argv[1], encoding="utf8") as f:
    r = json.load(f)
rev = r["tasks"][0]["revisions"][0]
a = rev["actions"][0]
if (r["hard_guarantee_status"], rev["outcome"], a["submissions"], a["releases"]) != ("pass", "cancelled", 1, 1):
    raise SystemExit("wrong takeover sequence")
if (rev["stop_to_last_submit_ms"] is not None or rev["stop_to_last_release_ms"] is None
        or rev["physical_to_freeze_ms"] is None or a["claim_to_submit_max_ms"] is None):
    raise SystemExit("incomplete takeover clock")
print("Swift → Python · takeover checked")
PYCODE
fi
