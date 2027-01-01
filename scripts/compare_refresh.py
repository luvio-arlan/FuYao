#!/usr/bin/env python3
"""E9b: replace the last of eight observations without changing the display deadline.

The sensor is idealized. Frame delivery, occlusion, identification and Mac API latency
are not measured here. A late observation cannot see a jump that has not happened yet.
"""
import argparse
import csv
from dataclasses import replace
import json
import math
from pathlib import Path
import random
import subprocess
import sys
import tempfile

from compare_motion import GROUPS, REGULAR, assess, baselines, build, generate, parse, validate

SCHEDULES = {"original": None, "27ms": 0.027, "60hz": 1/60, "120hz": 1/120, "4ms": 0.004}
METHODS = ("latest", "kalman", "secants", "prefix-8")


def late_sample(trial, lag, jump):
    """Same noise draw. Interpolate the actual continuous trajectory at exposure."""
    if not math.isfinite(lag) or lag <= 0 or not 0 < jump <= 1:
        raise ValueError("invalid exposure or jump time")
    elapsed = max(0., trial.early - lag)
    if not elapsed:
        return trial.history[-1]
    at, _, _ = trial.history[-1]
    # The recorded x of a seen jump is already offset in the last measurement.
    offset = 90 if trial.group == "after_jump" and elapsed >= jump * trial.arc[0].duration else 0
    x, y = [arc.position(elapsed) + (trial.history[-1][k] - arc.p) for k, arc in enumerate(trial.arc, 1)]
    return [at+elapsed, x+offset, y]


def shift(trial, lag, jump):
    if lag is None or lag >= trial.early:
        return trial
    sample = late_sample(trial, lag, jump)
    return replace(trial, history=trial.history[:-1] + [sample], early=lag, late=lag+(trial.late-trial.early))


def verdicts(binary, blocks):
    trials = [trial for block in blocks for trial in block]
    text = "".join(json.dumps(t.payload(i)) + "\n" for i, t in enumerate(trials))
    out = subprocess.run([binary], input=text, text=True, capture_output=True,
                         check=True, timeout=60).stdout.splitlines()
    if len(out) != len(trials):
        raise ValueError("missing observation")
    points = []
    for index, (trial, line) in enumerate(zip(trials, out)):
        forecasts = baselines(trial)
        row = parse(line, index)[8]
        statuses = {m: assess(trial, forecasts[m]) for m in METHODS if m in forecasts}
        statuses["prefix-8"] = validate(trial, row)
        points.append(statuses)
    return [points[i:i+len(GROUPS)] for i in range(0, len(points), len(GROUPS))]


def run(binary, blocks, seed):
    rng = random.Random(seed)
    shocks = random.Random(seed ^ 0xAD4C)
    results = {s: [] for s in SCHEDULES}
    for start in range(0, blocks, 50):
        batch = [(generate(rng), 1 - shocks.random()) for _ in range(start, min(start+50, blocks))]
        for name, lag in SCHEDULES.items():
            timed = [[shift(t, lag, jump) for t in block] for block, jump in batch]
            results[name].extend(verdicts(binary, timed))
    return results


def report(results, seed, count):
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(("seed", "group", "schedule", "method", "n", "hit", "miss", "held",
                     "delta_pp", "ci_low_pp", "ci_high_pp"))
    failures = 0
    for group in (*GROUPS, "within_limits"):
        groups = REGULAR if group == "within_limits" else [group]
        indices = [GROUPS.index(g) for g in groups]
        for method in METHODS:
            for name, verdict in results.items():
                statuses = [block[i][method] for block in verdict for i in indices]
                if len(statuses) != count*len(groups):
                    raise ValueError("missing cases")
                totals = [statuses.count(q) for q in ("hit", "miss", "held")]
                if group == "within_limits" and method in ("secants", "prefix-8"):
                    failures += totals[1]
                paired = [sum(int(after[i][method] == "hit") - int(before[i][method] == "hit")
                              for i in indices) / len(indices) for before, after in zip(results["original"], verdict)]
                avg = sum(paired)/count
                se = math.sqrt(sum((v-avg)**2 for v in paired) / (count*(count-1)))
                ci = [f"{100*v:.3f}" for v in (avg, avg-1.96*se, avg+1.96*se)]
                writer.writerow((seed, group, name, method, len(statuses), *totals, *ci))
    return int(failures > 0)


def main():
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--seed", type=int, default=720814)
    args.add_argument("--blocks", type=int, default=2000)
    config = args.parse_args()
    if config.blocks < 2:
        args.error("at least two blocks")
    with tempfile.TemporaryDirectory() as directory:
        results = run(build(Path(directory)), config.blocks, config.seed)
    return report(results, config.seed, config.blocks)


if __name__ == "__main__":
    raise SystemExit(main())
