#!/usr/bin/env python3
"""Verify the one-axis release ABI with an independent continuous-time SOCP.

No input events. Optional research dependencies only for the oracle path.
Run scripts/build_rust.sh release first. See Docs/ENGINEERING.md.
"""
import argparse
import ctypes as c
import math
import random
from collections import Counter
from model_probe import library


class Sample(c.Structure):
    _fields_ = [(key, c.c_double) for key in ("at", "low", "high")]


class Span(c.Structure):
    _fields_ = [("low", c.c_double), ("high", c.c_double), ("status", c.c_int32)]


def bind(profile="release"):
    forecast = library(profile).fuya_motion_range
    forecast.argtypes = [c.POINTER(Sample), c.c_size_t] + [c.c_double] * 4
    forecast.restype = Span
    return forecast


def predict(forecast, samples, speed, accel, early, late):
    array = (Sample * len(samples))(*(Sample(*s) for s in samples))
    span = forecast(array, len(array), speed, accel, early, late)
    if span.status == -2 and span.low > span.high:
        return None
    if span.status or not (math.isfinite(span.low) and math.isfinite(span.high) and span.low <= span.high):
        raise ValueError(f"Unusable ABI reply {span.status}, {span.low}, {span.high}")
    return span.low, span.high


def reference(samples, speed, accel, early, late):
    """Optimize all positions and velocities at once, including the final unobserved one.

    For adjacent instants at distance d, let s = dx - d*(v+v')/2.
    Accelerating then braking, and the opposite, are the extremal arcs.
    For every feasible arc, dv^2 + 4*A*abs(s) <= (A*d)^2.
    Conversely intermediate displacements are attainable by convexity.
    Encode both signs of dv^2 <= q as ||(2*dv, q-1)||_2 <= q+1.
    """
    import clarabel
    import numpy as np
    from scipy.sparse import csc_matrix

    settings = clarabel.DefaultSettings()
    settings.verbose = False
    settings.tol_gap_rel = settings.tol_gap_abs = settings.tol_feas = 1e-10
    n = len(samples)
    variables = 2 * (n + 1)
    basis = np.eye(variables)
    zero = csc_matrix((variables, variables))
    envelopes = []
    for h in sorted({early, late}):
        matrix, bounds = [], []
        cones = [clarabel.NonnegativeConeT(4 * n)]
        times = [s[0] for s in samples]
        times.append(times[-1] + h)
        for i, (_, low, high) in enumerate(samples):
            pos, vel = basis[2*i:2*i+2]
            matrix.extend([pos, -pos, vel, -vel])
            bounds.extend([high, -low, speed, speed])
        for i in range(n):
            dt = times[i+1] - times[i]
            p, v, p2, v2 = basis[2*i:2*i+4]
            for sign in (-1, 1):
                slope = sign * 4 * accel * (p2 - p - dt * (v + v2) / 2)
                term = (accel * dt)**2
                cones.append(clarabel.SecondOrderConeT(3))
                matrix.extend([slope, 2 * (v - v2), slope])
                bounds.extend([term + 1, 0, term - 1])
        a, b = csc_matrix(np.asarray(matrix)), np.asarray(bounds, dtype=float)
        pair = []
        for sign in (1, -1):
            result = clarabel.DefaultSolver(zero, sign * basis[-2], a, b, cones, settings).solve()
            if result.status == clarabel.SolverStatus.PrimalInfeasible:
                if envelopes or pair:
                    raise ArithmeticError("conflicting convergence")
                return None
            if result.status not in (clarabel.SolverStatus.Solved, clarabel.SolverStatus.AlmostSolved):
                raise ArithmeticError(str(result.status))
            if not math.isfinite(result.obj_val):
                raise ArithmeticError("nonfinite objective")
            pair.append(sign * result.obj_val)
        envelopes.append(pair)
    return min(x[0] for x in envelopes), max(x[1] for x in envelopes)


def cases(seed, count):
    """Irregular clocks, asymmetric errors, turns within steps and injected jumps."""
    rng = random.Random(seed)
    for index in range(count):
        n = rng.randint(2, 12)
        a = rng.uniform(0.03, 2)
        cap = rng.uniform(0.1, 10)
        p, v, t = rng.uniform(-2, 2), 0., 0.
        obs = []
        for _ in range(n):
            dt = rng.uniform(0.15, 1.5)
            next_v = rng.uniform(max(-cap, v-a*dt), min(cap, v+a*dt))
            p += dt * (v + next_v) / 2 + rng.uniform(-1, 1) * ((a*dt)**2 - (next_v-v)**2) / (4*a)
            v, t = next_v, t + dt
            x = p + (rng.uniform(-2, 2) if index % 5 == 1 and rng.random() < 0.5 else 0)
            error = rng.choice([0, rng.random(), rng.random() * 0.1])
            obs.append((t, x - error * rng.random(), x + error * rng.random()))
        early = rng.uniform(0.1, 2)
        yield obs, cap, a, early, early + rng.uniform(0., 0.5)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=75481097)
    parser.add_argument("--count", type=int, default=1200)
    args = parser.parse_args()
    if args.count < 1:
        parser.error("count must be positive")
    forecast = bind()
    totals = Counter()
    worst = 0.
    for i, params in enumerate(cases(args.seed, args.count)):
        samples, speed, accel, early, late = params
        # Well-scaled independent solve. Production units are points and seconds.
        measured = [(t * 0.02, a * 8, b * 8) for t, a, b in samples]
        found = predict(forecast, measured, speed * 400, accel * 20000, early * 0.02, late * 0.02)
        try:
            exact = reference(*params)
        except ArithmeticError as exc:
            totals["inconclusive"] += 1
            print(f"case {i} solver failed: {exc}")
            continue
        if exact is None and found is None:
            totals["inconsistent"] += 1
            continue
        if found is not None and exact is not None:
            gap = max(abs(a - 8 * b) for a, b in zip(found, exact))
            worst = max(worst, gap)
            if gap <= 1e-5:
                totals["bounded"] += 1
                continue
        totals["mismatch"] += 1
        print(f"case {i} abi={found} oracle (units of 8 pt)={exact}")
    print(f"seed={args.seed} n={args.count} {dict(totals)} max_gap_pt={worst:.10g}")
    return int(bool(totals["mismatch"] or totals["inconclusive"]))


if __name__ == "__main__":
    raise SystemExit(main())
