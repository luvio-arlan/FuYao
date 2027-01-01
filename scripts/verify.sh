#!/bin/zsh
# 全部门禁：Rust 与 Swift 的测试、lint、素材与计分自检、品牌图形是否与源头一致。
# 互不依赖的几组同时跑，任何一组失败都算失败。SKIP_SWIFT=1 可跳过 Swift。
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG="$(mktemp -d "${TMPDIR:-/tmp}/fuyao-verify.XXXXXXXX")"
typeset -A JOBS

run() { local n="$1"; shift; ( set -euo pipefail; "$@" ) >"$LOG/$n" 2>&1 & local p="$!"; JOBS[$n]="$p"; }

rust() {
  cd "$ROOT/Core"
  cargo fmt --all --check
  cargo clippy --offline --workspace --all-targets -- -D warnings
  cargo test --offline --workspace --quiet
  cargo test --offline -p fuyaprotocol --features test-support --quiet
  cargo build --offline --locked -p fuyaffi
  python3 "$ROOT/scripts/check_local_routes.py" --debug
  python3 "$ROOT/scripts/check_form_constraints.py" --debug
  python3 "$ROOT/scripts/check_office.py" --debug
  # The episode suite loads the debug FFI. Discover every suite after the library is ready.
  cd "$ROOT"
  FUYAO_TEST_PROFILE=debug python3 -m unittest discover -s scripts -p 'test_*.py'
}
bench() {
  cd "$ROOT"
  python3 fixtures/bench.py check
  python3 scripts/third_party.py
  python3 fixtures/bench.py selftest
}
brand() { cd "$ROOT"; local a b; a="$(cat Brand/FuYao-*.svg apps/macos/Sources/FuYao/Petal.swift | shasum)"; python3 scripts/brand.py; b="$(cat Brand/FuYao-*.svg apps/macos/Sources/FuYao/Petal.swift | shasum)"; [[ "$a" == "$b" ]]; }
mac() { "$ROOT/scripts/build_rust.sh" release; cd "$ROOT/apps/macos"; swift test; }

run rust rust
run bench bench
run brand brand
[[ "${SKIP_SWIFT:-0}" == "1" ]] || run mac mac

bad=0
for n in ${(k)JOBS}; do
  if wait ${JOBS[$n]}; then
    echo "✓ $n"
  else
    echo "✗ $n"
    # An early failed assertion can be thousands of lines away from the
    # final summary. Show a bounded excerpt even for non-UTF8 byte dumps.
    LC_ALL=C awk '
      /Test Case .* started/ { active = $0 }
      /Test Case .* (passed|failed|skipped)/ { active = "" }
      /: error: |^error: |[Ff]atal error:|panicked at|^FAIL:|^ERROR:|Error: |[Ss]ignal [0-9]|[Aa]ssertion failed/ && !seen[$0]++ && count++ < 15 { print substr($0,1,360) }
      END { if (active) print "error: last test without a result: " substr(active,1,240) }
    ' "$LOG/$n"
    LC_ALL=C tail -25 "$LOG/$n" | LC_ALL=C cut -c1-300
    bad=1
  fi
done
if [[ -f "$LOG/rust" ]]; then
  LC_ALL=C awk '/^test result:/ { pass += $4; fail += $6; ignore += $8; runs++ }
    END { if (runs) printf "Rust: %d passed, %d failed, %d ignored (includes test-support)\n", pass, fail, ignore }' "$LOG/rust"
  LC_ALL=C awk '/^Ran [0-9]+ tests? in / { print "Python: " $0 }' "$LOG/rust"
fi
if [[ -f "$LOG/mac" ]]; then
  # SwiftPM can run several test bundles. Report each outer suite once.
  LC_ALL=C awk '/^Test Suite .All tests. (passed|failed)/ { outer = 1; next }
    outer && /^[[:space:]]*Executed [0-9]+ tests?,/ {
      sub(/^[[:space:]]+/, ""); print "Swift: " $0; outer = 0
    }' "$LOG/mac"
else
  echo "Swift: skipped (SKIP_SWIFT=1)"
fi
if (( bad )) || [[ "${FUYAO_KEEP_LOGS:-0}" == 1 ]]; then
  echo "Logs: $LOG"
else
  rm -rf -- "$LOG"
fi
exit $bad
