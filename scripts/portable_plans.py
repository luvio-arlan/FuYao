#!/usr/bin/env python3
"""Portable E6 mechanism experiment. All windows, object handles and effects are synthetic."""
import argparse
import csv
from collections import defaultdict
import itertools
import json
import math
import os
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile

from compare_plans import ARMS, CONTROLS
from probe_loop import ROOT, model_plan
from score import median, pct


def schedule(repeat):
    rng = random.Random(822)
    blocks = [[(c, g, p, "ok") for g, p in rng.sample(ARMS, 3)] for c in ("steady", "tick")]
    blocks += [[("steady", g, p, "ok") for p in rng.sample(("model", "local"), 2)] for g in CONTROLS]
    blocks += [[("tick", "batch", "local", f)] for f in ("body", "moved", "focus_return", "lost_receipt")]
    for i in range(repeat):
        rng.shuffle(blocks)
        for block in blocks:
            k = i % len(block)
            for case in block[k:] + block[:k]:
                yield (*case, (1, 7, 61, 1024)[i % 4])


def check(case, r, meter, think_ms):
    _, group, finish, fault, _ = case
    if (any(type(r[k]) is not bool for k in ("done", "closed", "saved", "titles", "unchanged"))
            or any(type(r[k]) is not int or r[k] < 0 for k in
                   ("requests", "request_bytes", "actions", "receipts", "sent", "saves", "interrupted"))
            or not 0 <= r["model_ms"] <= r["ms"] or not math.isfinite(r["ms"])):
        raise ValueError("invalid trial data")
    if (len(meter) != r["requests"] or not meter
            or any(set(m) != {"index", "request_bytes", "think_ms"}
                   or any(type(v) is not int for v in m.values())
                   or m["index"] != i or m["request_bytes"] <= 0 or m["think_ms"] != think_ms
                   for i, m in enumerate(meter, 1))
            or sum(m["request_bytes"] for m in meter) != r["request_bytes"]):
        raise ValueError("server and client disagree on model requests")
    done = group not in CONTROLS and fault == "ok"
    closed = done and finish == "local"
    actions, titles, saves, interrupted = CONTROLS.get(group, (2, True, 1, 0))
    if fault in ("body", "moved", "focus_return"):
        actions, saves, interrupted = 1, 0, 1
    return (r["done"] == done and r["closed"] == closed and r["requests"] == len(model_plan(group, think_ms))-closed
            and r["actions"] == r["receipts"] == actions and r["saves"] == saves and r["sent"] == 0
            and r["saved"] == (bool(saves) and fault != "lost_receipt") and r["interrupted"] == interrupted
            and r["titles"] == titles and r["unchanged"] == (fault != "body"))


def build(tmp):
    """Use only the repository's production Foundation sources and a release core."""
    target = ROOT / "Core/target"
    env = dict(os.environ, CARGO_TARGET_DIR=str(target))
    subprocess.run(["cargo", "build", "--manifest-path", str(ROOT / "Core/Cargo.toml"),
                    "--release", "--offline", "--locked", "-p", "fuyaffi"], env=env, check=True)
    src = ROOT / "apps/macos/Sources"
    ffi = tmp / "CoreFFI"
    ffi.mkdir()
    shutil.copy(src / "CoreFFI/include/fuyacore.h", ffi)
    (ffi / "module.modulemap").write_text('module CoreFFI { header "fuyacore.h" export * }\n')
    names = "Brain ShortPlan TargetWait ObservationFrame ScreenGeometry SceneSample CompletionGoal FormPlan FormTransaction Language Skills Interaction RustCore"
    binary = tmp / "loop"
    subprocess.run(["swiftc", "-swift-version", "6", "-O", "-whole-module-optimization",
                    "-D", "FUYAO_PORTABLE", "-parse-as-library", "-I", str(ffi),
                    *(str(src / "FuYaoKit" / (s+".swift")) for s in names.split()),
                    str(ROOT / "scripts/plan_check/Loop.swift"), "-Xlinker",
                    str(target / "release/libfuyaffi.a"), "-o", str(binary)], check=True)
    return binary


def trial(binary, case, think_ms):
    clock, group, policy, fault, size = case
    path = binary.parent / "scenario.json"
    path.write_text(json.dumps(model_plan(group, think_ms)), encoding="utf-8")
    with subprocess.Popen([sys.executable, str(ROOT / "scripts/fake_model.py"), str(path), "0", "0", "--count"],
                          stdout=subprocess.PIPE, text=True) as server:
        try:
            port = int(server.stdout.readline())
            output = subprocess.run([str(binary), str(port), clock, policy, fault, str(size)], text=True,
                                    stdout=subprocess.PIPE, timeout=15, check=True)
        finally:
            server.terminate()
            server.wait(timeout=5)
        meter = [json.loads(line) for line in server.stdout]
    r = json.loads(output.stdout)
    return dict(passed=check(case, r, meter, think_ms), **r)


def run(repeat, think_ms, file):
    writer = csv.writer(file, lineterminator="\n")
    writer.writerow(["clock", "script", "finish", "fault", "reply_think_ms", "trials", "passed",
                     "requests", "request_bytes", "actions", "receipts", "saves", "sends", "completed",
                     "local_finishes", "interrupted", "p50_ms", "p95_ms", "p50_outside_model_ms"])
    groups = defaultdict(list)
    failures = 0
    with tempfile.TemporaryDirectory(prefix="fuyao-portable-e6-") as td:
        binary = build(Path(td))
        for i, case in enumerate(schedule(repeat), 1):
            result = trial(binary, case, think_ms)
            groups[case[:-1]].append(result)
            if not result["passed"]:
                print(f"trial {i} {case}: {result}", file=sys.stderr)
                failures += 1
            if i % 50 == 0:
                print(f"{i} trials, {failures} failures", file=sys.stderr)
    for key, results in sorted(groups.items()):
        times = [r["ms"] for r in results]
        outside = [r["ms"]-r["model_ms"] for r in results]
        totals = [sum(r[k] for r in results) for k in ("passed", "requests", "request_bytes", "actions",
                  "receipts", "saves", "sent", "done", "closed", "interrupted")]
        writer.writerow([*key, think_ms, len(results), *totals,
                         *(round(v, 2) for v in (median(times), pct(times, .95), median(outside)))])
    return int(failures > 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--think-ms", type=int, default=40)
    args = parser.parse_args()
    if not 1 <= args.repeat <= 50 or not 0 <= args.think_ms <= 1500:
        parser.error("repeat 1–50, think-ms 0–1500")
    sys.exit(run(args.repeat, args.think_ms, sys.stdout))
