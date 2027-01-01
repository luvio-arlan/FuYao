"""E11b. Pair the Swift readers on synthetic RGB frames with known cut positions."""
import argparse
import csv
import json
import math
import subprocess
import tempfile
from bisect import bisect_right
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SWIFT = ROOT / "apps/macos/Sources/FuYaoKit"
WIDTH, HEIGHT = 96, 54
SECONDS, SHOTS = 36, 9


def build_driver(output, name="ReadFilm", extra=()):
    sources = ("FrameOptics", "ShotReaders", "ShotAllocator", *extra)
    subprocess.run([
        "swiftc", "-O", "-whole-module-optimization", "-swift-version", "6", "-parse-as-library",
        *(SWIFT / f"{s}.swift" for s in sources),
        ROOT / f"scripts/edit_check/{name}.swift", "-o", output
    ], check=True)


def fixture(path, fps, kind):
    """Only the cut contrast or the presence of a flash changes between runs."""
    palette = [32, 154, 60, 220, 78, 193, 40, 148, 52]
    if kind in ("subtle", "bright"):
        palette = [105, 118, 103, 114, 107, 119, 108, 117, 107]
    elif kind in ("faint", "exposure"):
        palette = [105, 109, 106, 110, 106, 109, 106, 110, 107]
    elif kind == "local":
        palette = [105] * SHOTS
    with path.open("xb") as stream:
        for shot, gray in enumerate(palette):
            pixel = bytes([gray, gray, gray])
            row = pixel * WIDTH
            for tick in range(4 * fps):
                if tick - (fps + fps // 2) in range(flash_length(kind)):
                    stream.write(bytes([255]) * (WIDTH * HEIGHT * 3))
                    continue
                if kind in ("exposure", "bright"):
                    stream.write(row * HEIGHT)
                    continue
                x = (tick * (shot + 2) * 3 // fps) % (WIDTH - 16)
                y = (shot * 7) % (HEIGHT - 12)
                line = pixel * x + bytes([197, 53, 42]) * 16 + pixel * (WIDTH - x - 16)
                stream.write(row * y + line * 12 + row * (HEIGHT - y - 12))


def proxy(source, output, fps):
    """Decode our constant-rate 36 s fixture without interpolating or dropping frames."""
    subprocess.run([
        "ffmpeg", "-nostdin", "-n", "-xerror", "-loglevel", "error",
        "-protocol_whitelist", "file,pipe", "-f", "mov", "-i", source.resolve(),
        "-map", "0:v:0", "-vf", "scale=96:54:flags=area", "-fps_mode", "passthrough",
        "-frames:v", str(SECONDS * fps + 1), "-pix_fmt", "rgb24", "-f", "rawvideo", output,
    ], check=True)
    if output.stat().st_size != SECONDS * fps * WIDTH * HEIGHT * 3:
        raise ValueError("unexpected fixture length or frame rate")


def flash_length(kind):
    return {"flash": 1, "double": 2, "four": 4}.get(kind, 0)


def valid(starts, length, total, cuts, slots, blocked=()):
    if len(starts) != slots or any(x < 0 or x + length > total for x in starts):
        return False
    previous_end = 0
    previous_shot = -1
    for start in starts:
        shot = bisect_right(cuts, start)
        if start < previous_end or shot == previous_shot or shot != bisect_right(cuts, start + length - 1):
            return False
        if any(start <= frame < start + length for frame in blocked):
            return False
        previous_end, previous_shot = start + length, shot
    return True


def first_detector(deltas):
    """Reproduce the initial single-frame detector against the same deltas."""
    for i in range(1, len(deltas)):
        neighbors = sorted(deltas[j] for j in range(max(1, i-4), min(len(deltas), i+5)) if j != i)
        typical = neighbors[len(neighbors)//2] if neighbors else 0
        if deltas[i] >= max(1800, 3 * typical + 450):
            yield i


def check(report, fps, kind):
    n = SECONDS * fps
    if (report["frames"], report["fps"], report["length"]) != (n, fps, 2 * fps):
        raise ValueError("clock mismatch")
    seen = set()
    last_ns = 0
    for receipt in report["trace"]:
        start, end = receipt["start"], receipt["end"]
        if not 0 <= start < end <= n or not seen.isdisjoint(range(start, end)):
            raise ValueError("duplicate or foreign range")
        seen.update(range(start, end))
        if receipt["completed"] != len(seen) or receipt["ns"] < last_ns:
            raise ValueError("inconsistent progress")
        last_ns = receipt["ns"]
    if len(seen) != n:
        raise ValueError("partial progress")
    truth = [] if kind in ("local", "exposure", "bright") else list(range(4 * fps, n, 4 * fps))
    flashes = {shot * 4 * fps + fps + fps // 2 + i
               for shot in range(SHOTS) for i in range(flash_length(kind))}
    blocked = set(report["blocked"])
    first = set(first_detector(report["deltas"]))
    guesses = set(report["cuts"])
    hits = len(guesses.intersection(truth))
    independent = report["independent"]
    chosen = report.get("selection", {}).get("ids", [])
    args = report["length"], n, truth, len(report["roles"]), flashes
    return dict(frames=n, initial_hits=len(first.intersection(truth)), initial_false=len(first.difference(truth)),
                hits=hits, missed=len(truth)-hits, false=len(guesses)-hits, flashes=len(flashes),
                blocked=len(blocked.intersection(flashes)), blocked_false=len(blocked.difference(flashes)),
                independent_valid=int(valid(independent, *args)), proposals=report["candidates"],
                planned=int(bool(chosen)), plan_valid=int(valid(chosen, *args)))


def timing_rows(times):
    def quantile(values, p):
        return round(sorted(values)[math.ceil(p * len(values)) - 1] / 1e6, 3)

    for workers, chunk in sorted({(t["workers"], t["chunk"]) for t in times}):
        runs = [t for t in times if (t["workers"], t["chunk"]) == (workers, chunk)]
        rows = [t["readNS"] for t in runs]
        downstream = [t["proposeNS"] + t["chooseNS"] for t in runs]
        yield dict(workers=workers, chunk=chunk, trials=len(runs), p50_ms=quantile(rows, .5),
                   p95_ms=quantile(rows, .95), plan_p50_ms=quantile(downstream, .5))


def write_csv(path, rows):
    with path.open("x", newline="") as handle:
        out = csv.DictWriter(handle, fieldnames=list(rows[0]), lineterminator="\n")
        out.writeheader()
        out.writerows(rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="new local directory")
    parser.add_argument("--lighthouse", type=Path, help="optional locally rendered lighthouse MP4")
    parser.add_argument("--fps", type=int, choices=(15, 30, 60), default=60)
    parser.add_argument("--repeats", type=int, choices=range(1, 101), default=18, metavar="N")
    opts = parser.parse_args()
    opts.output.mkdir(mode=0o700)
    with tempfile.TemporaryDirectory() as tmp:
        driver = Path(tmp) / "read"
        build_driver(driver)
        results, timing = [], []
        kinds = ["hard", "subtle", "flash", "faint", "double", "four", "local", "exposure", "bright"]
        if opts.lighthouse:
            kinds.append("lighthouse")
        for kind in kinds:
            path = Path(tmp) / f"{kind}.rgb"
            if kind == "lighthouse":
                proxy(opts.lighthouse, path, opts.fps)
            else:
                fixture(path, opts.fps, kind)
            repeats = opts.repeats if kind in ("hard", "lighthouse") else 0
            data = subprocess.check_output([driver, path, str(opts.fps), str(2 * opts.fps), str(repeats)])
            report = json.loads(data)
            summary = dict(fixture=kind, **check(report, opts.fps, kind))
            results.append(summary)
            timing.extend(dict(fixture=kind, **row) for row in timing_rows(report["times"]))
            (opts.output / f"{kind}.json").write_bytes(data)
            print(summary)
        write_csv(opts.output / "cuts.csv", results)
        write_csv(opts.output / "timing.csv", timing)


if __name__ == "__main__":
    main()
