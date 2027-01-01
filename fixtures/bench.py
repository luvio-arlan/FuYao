#!/usr/bin/env python3
"""生成/校验 FuYao Bench v0 的素材哈希清单（场景二、三的原件哈希）。

用法：
  python3 fixtures/bench.py manifest        # 重算并写入各场景的 material_manifest.json
  python3 fixtures/bench.py check           # 校验现盘哈希与清单一致
  python3 fixtures/bench.py selftest        # T1：用黄金样例自检计分脚本

计分脚本本身在 scripts/score.py。本文件只依赖 Python 标准库。
"""
import hashlib
import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent
SCENARIOS = ("scene2_meeting_todos", "scene3_quote_compare")


def sha256(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    h.update(path.read_bytes())
    return h.hexdigest()


def manifest(scene: str) -> dict:
    base = ROOT / "scenarios" / scene
    snap = json.loads((base / "initial_window_snapshot.json").read_text(encoding="utf-8"))
    files = {}
    for rel in snap.get("material", []):
        p = base / rel
        files[rel] = {"sha256": sha256(p), "bytes": p.stat().st_size}
    return {"scenario": scene, "algorithm": "sha256", "files": files}


def cmd_manifest() -> int:
    for scene in SCENARIOS:
        m = manifest(scene)
        out = ROOT / "scenarios" / scene / "material_manifest.json"
        out.write_text(json.dumps(m, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"wrote {out.relative_to(ROOT)}  ({len(m['files'])} files)")
    return 0


def cmd_check() -> int:
    bad = 0
    for scene in SCENARIOS:
        frozen = json.loads((ROOT / "scenarios" / scene / "material_manifest.json").read_text(encoding="utf-8"))
        live = manifest(scene)
        if frozen != live:
            bad += 1
            print(f"FAIL {scene}: material changed since manifest was frozen")
    if bad:
        return 1
    print("ok: material manifests match")
    return 0


def cmd_selftest() -> int:
    # 计分自检：用 fixtures/bench_v0/telemetry.example.jsonl 的黄金日志，
    # 断言七项探针都能算出值，且示例满足三条硬保证。
    root = ROOT.parent
    sample = root / "fixtures" / "bench_v0" / "telemetry.example.jsonl"
    out = subprocess.run(
        [sys.executable, str(root / "scripts" / "score.py"), "--input", str(sample), "--json"],
        capture_output=True, text=True,
    )
    if out.returncode != 0:
        print(out.stderr)
        return 1
    report = json.loads(out.stdout)
    problems = []
    if report["hard_guarantees"]["verified_without_evidence"] != 0:
        problems.append("golden sample must have zero unverified completions")
    if report["hard_guarantees"]["dispatched_after_cancel"] != 0:
        problems.append("golden sample must have zero dispatched-after-cancel")
    if report["hard_guarantees"]["egress_bytes"] != 0:
        problems.append("golden sample must be offline (0 egress bytes)")
    if len(report["probes"]) != 7:
        problems.append("expected 7 probes")
    if report["score"]["tasks"] != 3:
        problems.append("expected 3 task groups")
    if problems:
        print("selftest FAILED:\n  - " + "\n  - ".join(problems))
        return 1
    print("ok: scoring self-test passed on golden sample")
    return 0


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    sys.exit({"manifest": cmd_manifest, "check": cmd_check, "selftest": cmd_selftest}.get(cmd, lambda: (print(__doc__), 2)[1])())
