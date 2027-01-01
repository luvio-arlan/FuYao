#!/usr/bin/env python3
"""E9: a separate, offline Swift/Rust process sees only past screen measurements."""
import argparse
import csv
from dataclasses import dataclass, replace
import json
import math
import os
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile

from score import pct

ROOT = Path(__file__).resolve().parents[1]
WINDOWS = (2, 4, 8, 16, 32)
METHODS = ("latest", "velocity", "least_squares", "kalman", "secants")
REGULAR = ("glide", "curve", "changes", "turns")
GROUPS = REGULAR + ("seen_jump", "after_jump", "late")
MARGIN = 0.5


@dataclass(frozen=True)
class Arc:
    """Two constant-acceleration legs. Only the sensor and grader can see them."""
    p: float
    v: float
    middle: float
    middle_v: float
    final_v: float
    duration: float

    def position(self, elapsed):
        if not 0 <= elapsed <= self.duration:
            raise ValueError("observation beyond the simulation")
        half = self.duration / 2
        if elapsed <= half:
            return self.p + elapsed * (self.v + 0.5 * elapsed * (self.middle_v-self.v) / half)
        t = elapsed - half
        return self.middle + t * (self.middle_v + 0.5 * t * (self.final_v-self.middle_v) / half)


@dataclass(frozen=True)
class Trial:
    group: str
    history: list
    speed: float
    acceleration: float
    error: float
    early: float
    late: float
    width: float
    height: float
    grid: float
    truth: tuple
    arc: tuple = ()

    def payload(self, index):
        return dict(id=index, history=self.history, speed=self.speed, acceleration=self.acceleration,
                    error=self.error, early=self.early, late=self.late, width=self.width,
                    height=self.height, grid=self.grid)


def generate(rng):
    """One paired block. All normal groups use identical sensor noise and budgets."""
    speed = 1800
    acceleration = rng.choice((1200, 3200, 6400, 9600))
    error = rng.choice((0.125, 0.375, 0.75, 1.25))
    width = rng.choice((12, 16, 24, 32, 44))
    height = rng.choice((12, 16, 24, 32, 44))
    grid = rng.choice((0.5, 1))
    early = rng.choice((0.012, 0.027, 0.040, 0.055))
    late = early + rng.choice((0., 0.002, 0.005, 0.008))
    actual = rng.choice((early, late, *[rng.uniform(early, late) for _ in range(4)]))
    hz = rng.choice((60, 90, 120))
    steps = [rng.uniform(0.82, 1.18) * (2 if rng.random() < 0.08 else 1) / hz for _ in range(31)]
    noise = [[rng.uniform(-error, error) for _ in range(32)] for _ in range(2)]
    at = [0.]
    for dt in steps:
        at.append(at[-1] + dt)
    initial = [(rng.uniform(-200, 200), rng.choice((-1, 1)) * rng.uniform(120, 900)) for _ in range(2)]
    phases = [rng.uniform(0, 2*math.pi) for _ in range(2)]
    periods = [rng.uniform(0.06, 0.3) for _ in range(2)]
    signs = [rng.choice((-1, 1)) for _ in range(2)]
    spans = [rng.randint(2, 5) for _ in range(2)]

    def axis(k, group):
        p, v = initial[k]
        measured = [p + noise[k][0]]
        knots = []
        for j, dt in enumerate([*steps, actual]):
            # Two independently integrated substeps per sensor interval.
            for half in range(2):
                if j == 31:
                    knots.extend((p, v))
                if group == "glide":
                    a = 0
                elif group == "curve":
                    t = at[j] + (half + 0.5) * dt / 2
                    a = acceleration * 0.9 * math.sin(phases[k] + 2*math.pi*t/periods[k])
                elif group == "changes":
                    a = acceleration * rng.uniform(-1, 1)
                else:
                    a = acceleration * signs[k] * (-1 if j // spans[k] % 2 else 1)
                duration = dt / 2
                next_v = max(-speed, min(speed, v + a * duration))
                p += (v + next_v) * duration / 2
                v = next_v
            if j < 31:
                measured.append(p + noise[k][j + 1])
        return measured, p, v, Arc(*knots, v, actual)

    trials = []
    for group in REGULAR:
        x, tx, vx, ax = axis(0, group)
        y, ty, vy, ay = axis(1, group)
        history = [list(row) for row in zip(at, x, y)]
        trials.append(Trial(group, history, speed, acceleration, error, early, late, width,
                            height, grid, (tx, ty), (ax, ay)))
        if group == "glide":
            late_truth = (tx + vx*0.045, ty + vy*0.045)
    glide = trials[0]
    jumped = (glide.truth[0] + 90, glide.truth[1])
    t, x, y = glide.history[-1]
    changed = glide.history[:-1] + [[t, x + 90, y]]
    return [*trials, replace(glide, group="seen_jump", history=changed, truth=jumped),
            replace(glide, group="after_jump", truth=jumped), replace(glide, group="late", truth=late_truth)]


def snap(value, grid):
    return math.copysign(math.floor(abs(value)/grid + 0.5)*grid, value)


def assess(trial, point):
    if point is None:
        return "held"
    if len(point) != 2 or any(not math.isfinite(v) or snap(v, trial.grid) != v for v in point):
        raise ValueError("invalid marker")
    if all(abs(v - actual) <= size/2 - MARGIN
           for v, actual, size in zip(point, trial.truth, (trial.width, trial.height))):
        return "hit"
    return "miss"


def pairwise(z, speed, acceleration, error, early, late):
    """All secants constrain velocity and direct extrapolation to each endpoint."""
    t, p = z[-1]
    vlow, vhigh = -speed, speed
    ends = [[-math.inf, math.inf] for _ in range(2)]
    for j, (tj, y) in enumerate(z):
        for ti, x in z[:j]:
            d = tj - ti
            if abs(y-x) > speed*d + acceleration*d*d/4 + 2*error + 1e-9:
                return None
            v = (y-x)/d
            dv = 2*error/d + acceleration*(d/2 + t-tj)
            vlow, vhigh = max(vlow, v-dv), min(vhigh, v+dv)
            for span, h in zip(ends, (early, late)):
                u = t-tj+h
                projected = y + u*v
                radius = error*(1+2*u/d) + acceleration*u*(u+d)/2
                span[0] = max(span[0], projected-radius)
                span[1] = min(span[1], projected+radius)
    if vlow > vhigh + 1e-9:
        return None
    for span, h in zip(ends, (early, late)):
        radius = error + acceleration*h*h/2
        span[0] = max(span[0], p + h*vlow - radius)
        span[1] = min(span[1], p + h*vhigh + radius)
        if span[0] > span[1] + 1e-9:
            return None
    return min(pair[0] for pair in ends), max(pair[1] for pair in ends)


def kalman(z, speed, acceleration, error, h):
    """Constant velocity, independent uniform acceleration over each sample interval."""
    time, p = z[0]
    v = pv = 0.
    vv = speed**2 / 3
    pp = measurement = error**2 / 3
    q = acceleration**2 / 3
    for now, x in z[1:]:
        dt = now-time
        p += v*dt
        pp, pv, vv = (pp + 2*dt*pv + dt**2*vv + dt**4*q/4,
                      pv + dt*vv + dt**3*q/2, vv + dt**2*q)
        s = pp + measurement
        if s > 0:
            residual = x-p
            p, v = p + pp/s*residual, v + pv/s*residual
            pp, pv, vv = pp*measurement/s, pv*measurement/s, max(0., vv-pv**2/s)
        time = now
    return p+h*v


def baselines(trial):
    def axis(k, size):
        z = [(row[0], row[k]) for row in trial.history[-8:]]
        t, p = z[-1]
        h = (trial.early + trial.late)/2
        v = (p-z[-2][1]) / (t-z[-2][0])
        mt, mx = sum(r[0] for r in z)/len(z), sum(r[1] for r in z)/len(z)
        slope = sum((s-mt)*(x-mx) for s, x in z) / sum((s-mt)**2 for s, _ in z)
        limits = (trial.speed, trial.acceleration, trial.error)
        points = [p, p+h*v, mx+(t+h-mt)*slope, kalman(z, *limits, h)]
        values = [snap(x, trial.grid) for x in points]
        bounds = pairwise(z, *limits, trial.early, trial.late)
        robust = None
        if bounds is not None:
            low, high = bounds
            candidate = snap((low+high)/2, trial.grid)
            if high-size/2+MARGIN <= candidate <= low+size/2-MARGIN:
                robust = candidate
        return [*values, robust]
    return {method: None if x is None or y is None else (x, y)
            for method, x, y in zip(METHODS, axis(1, trial.width), axis(2, trial.height))}


def parse(line, index):
    rows = json.loads(line)
    if type(rows) is not list or len(rows) != len(WINDOWS):
        raise ValueError("incomplete forecast")
    found = {}
    for row in rows:
        n, ns, reason = row["n"], row["ns"], row["reason"]
        if (type(n) is not int or n not in WINDOWS or n in found or type(row["id"]) is not int
                or row["id"] != index or type(ns) is not int or ns < 0
                or reason not in ("inconsistent", "ambiguous", "grid", "ok")):
            raise ValueError("bad forecast identity or status")
        point, b = row["point"], row["bounds"]
        if (type(point) is not list or type(b) is not list or len(point) != (2 if reason == "ok" else 0)
                or len(b) != (0 if reason == "inconsistent" else 4)
                or any(type(q) not in (int, float) or not math.isfinite(q) for q in point+b)
                or b and (b[0] > b[1] or b[2] > b[3])):
            raise ValueError("malformed forecast")
        found[n] = row
    return found


def validate(trial, row):
    """The independent grader knows the target's eventual position."""
    status = assess(trial, row["point"] or None)
    b = row["bounds"]
    if trial.group in REGULAR:
        x, y = trial.truth
        if not b or not (b[0]-1e-8 <= x <= b[1]+1e-8 and b[2]-1e-8 <= y <= b[3]+1e-8):
            raise ValueError(f"case {row['id']}: true center outside {row}")
    if row["point"]:
        x, y = row["point"]
        if not (b[1]-trial.width/2+MARGIN-1e-8 <= x <= b[0]+trial.width/2-MARGIN+1e-8
                and b[3]-trial.height/2+MARGIN-1e-8 <= y <= b[2]+trial.height/2-MARGIN+1e-8):
            raise ValueError(f"case {row['id']}: point outside common region")
    return status


def build(tmp):
    target = ROOT / "Core/target"
    subprocess.run(["cargo", "build", "--manifest-path", str(ROOT / "Core/Cargo.toml"),
                    "--release", "--offline", "--locked", "-p", "fuyaffi"], check=True,
                   env=dict(os.environ, CARGO_TARGET_DIR=str(target)))
    src = ROOT / "apps/macos/Sources"
    ffi = tmp / "CoreFFI"
    ffi.mkdir()
    shutil.copy(src / "CoreFFI/include/fuyacore.h", ffi)
    (ffi / "module.modulemap").write_text('module CoreFFI { header "fuyacore.h" export * }\n')
    binary = tmp / "estimates"
    subprocess.run(["swiftc", "-swift-version", "6", "-O", "-whole-module-optimization",
                    "-D", "FUYAO_PORTABLE", "-parse-as-library", "-I", str(ffi),
                    str(src / "FuYaoKit/MotionWindow.swift"), str(ROOT / "scripts/motion_check/Estimates.swift"),
                    "-Xlinker", str(target / "release/libfuyaffi.a"), "-o", str(binary)], check=True)
    return binary


def run(binary, blocks, seed):
    rng = random.Random(seed)
    methods = METHODS + tuple(f"prefix-{n}" for n in WINDOWS)
    results = {(g, m): [] for g in GROUPS for m in methods}
    savings = []
    for start in range(0, blocks, 100):
        batch = [generate(rng) for _ in range(start, min(start+100, blocks))]
        trials = [t for block in batch for t in block]
        rng.shuffle(trials)
        lines = (json.dumps(trial.payload(i)) + "\n" for i, trial in enumerate(trials))
        output = subprocess.run([binary], text=True, input="".join(lines),
                                capture_output=True, check=True, timeout=60).stdout.splitlines()
        if len(output) != len(trials):
            raise ValueError("Swift did not return one result per request")
        pairs = {}
        for i, (trial, line) in enumerate(zip(trials, output)):
            refs = baselines(trial)
            for method, point in refs.items():
                results[trial.group, method].append((assess(trial, point), None, ""))
            for count, row in parse(line, i).items():
                status = validate(trial, row)
                results[trial.group, f"prefix-{count}"].append((status, row["ns"], row["reason"]))
                if count == 8 and trial.group in REGULAR:
                    pairs[id(trial)] = int(status == "hit") - int(assess(trial, refs["secants"]) == "hit")
        savings.extend(sum(pairs[id(t)] for t in block if t.group in REGULAR) / len(REGULAR) for block in batch)
    return results, methods, savings


def report(results, methods, savings, seed, dest):
    writer = csv.writer(dest, lineterminator="\n")
    writer.writerow(("seed", "group", "method", "n", "hit", "miss", "held", "inconsistent",
                     "ambiguous", "grid", "p50_ns", "p95_ns", "p99_ns"))
    errors = 0
    for group in (*GROUPS, "within_limits"):
        for method in methods:
            groups = REGULAR if group == "within_limits" else [group]
            data = [entry for g in groups for entry in results[g, method]]
            if len(data) != len(savings)*len(groups):
                raise ValueError("missing trial")
            statuses, times, reasons = zip(*data)
            total = [statuses.count(s) for s in ("hit", "miss", "held")]
            detail, cost = [""]*3, [""]*3
            if method.startswith("prefix-"):
                detail = [reasons.count(s) for s in ("inconsistent", "ambiguous", "grid")]
                cost = [pct(times, q) for q in (0.5, 0.95, 0.99)]
                if sum(detail) != total[2]:
                    raise ValueError("missing hold reason")
            writer.writerow((seed, group, method, len(data), *total, *detail, *cost))
            if group == "within_limits" and (method.startswith("prefix-") or method == "secants"):
                errors += total[1]
    avg = sum(savings)/len(savings)
    se = math.sqrt(sum((v-avg)**2 for v in savings) / (len(savings)*(len(savings)-1)))
    print(f"Paired block difference, prefix-8 minus secants: {100*avg:.3f} pp "
          f"(normal approximation 95% CI {100*(avg-1.96*se):.3f} to {100*(avg+1.96*se):.3f})",
          file=sys.stderr)
    return int(errors > 0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--blocks", type=int, default=2000)
    parser.add_argument("--seed", type=int, default=936210)
    args = parser.parse_args()
    if args.blocks < 2:
        parser.error("at least two blocks")
    with tempfile.TemporaryDirectory() as temp:
        result = run(build(Path(temp)), args.blocks, args.seed)
    return report(*result, args.seed, sys.stdout)


if __name__ == "__main__":
    raise SystemExit(main())
