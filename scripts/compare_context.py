#!/usr/bin/env python3
"""E10b. Does a veto around the label catch a recycled control? No GUI or input."""
import argparse
import csv
from dataclasses import dataclass
import json
import math
from pathlib import Path
import random
import subprocess
import sys
import tempfile

import compare_read as read


CASES = read.CASES + ("far_record", "near_ticker")
METHODS = ("ocr", "whole", "region", "ring")


@dataclass(frozen=True)
class Result:
    block: int
    language: str
    case: str
    ns: int | None
    allowed: tuple[bool, ...]


def combine(accepted, equal, change):
    if change not in ("unknown", "stable", "inside", "changed") or equal and change in ("changed", "inside"):
        raise ValueError("inconsistent classifier")
    return (accepted, accepted and equal, accepted and change == "stable",
            accepted and change in ("stable", "inside"))


def frame(fixture, b, case):
    from PIL import ImageDraw
    if case in read.CASES:
        return fixture.render(b, case)
    image = fixture.render(b, "same")
    draw = ImageDraw.Draw(image)
    ink = 236 if b.dark else 37
    if case == "far_record":
        # A different active project above the same list of orders.
        draw.rectangle((26, 12, 290, 72), fill=33 if b.dark else 248)
        draw.text((44, 35), "其他项目" if b.language == "zh" else "Other projects",
                  font=fixture.fonts[24], fill=ink, anchor="lt")
    elif case == "near_ticker":
        # The status indicator changes without changing the target.
        draw.ellipse((b.x-48, b.y+3, b.x-39, b.y+12), fill=ink)
    else:
        raise ValueError(case)
    return image


def build(tmp):
    kit = read.ROOT / "apps/macos/Sources/FuYaoKit"
    probe = Path(tmp) / "surroundings"
    subprocess.run(["swiftc", "-O", "-swift-version", "6", "-parse-as-library",
                    kit / "ScreenGeometry.swift", kit / "VisualTiles.swift",
                    read.ROOT / "scripts/visual_check/Neighborhood.swift", "-o", probe], check=True)
    return probe


def run(tmp, fixture, count, seed):
    binary, probe, engine = read.build(tmp), build(tmp), read.Engine()
    rows = []
    rng = random.Random(seed+3)
    for b in read.blocks(count, seed):
        original = frame(fixture, b, "same")
        area = (0, 0, b.width, b.height)
        lines, _ = engine.scan(original, area, b.scale)
        anchor = read.choose(lines, b.label, b.x, b.y, b.size)
        if not anchor:
            rows.extend(Result(b.id, b.language, c, None, (False,)*4) for c in CASES)
            continue
        info = dict(width=b.width, height=b.height, scale=b.scale)
        cases = rng.sample(CASES, len(CASES))
        images = [frame(fixture, b, c) for c in cases]
        data = b"".join(im.tobytes() for im in [original]+images)
        header = dict(info, count=len(images)+1, box=anchor["box"])
        result = subprocess.run([probe, json.dumps(header)], input=data, check=True, stdout=subprocess.PIPE)
        tiles = [json.loads(line) for line in result.stdout.splitlines()]
        requests = [dict(info, id=i, anchor=anchor, lines=engine.scan(im, area, b.scale)[0])
                    for i, im in enumerate(images)]
        reads = read.query(binary, requests)
        for i, (case, change, ocr) in enumerate(zip(cases, tiles, reads, strict=True)):
            if change["index"] != i+1 or change["ns"] <= 0 or type(ocr.get("accepted")) is not bool:
                raise ValueError("bad observation")
            row = combine(ocr["accepted"], change["same"], change["change"])
            rows.append(Result(b.id, b.language, case, change["ns"], row))
        if (b.id+1) % 16 == 0:
            print(f"{b.id+1}/{2*count}", file=sys.stderr, flush=True)
    if len({(r.block, r.case) for r in rows}) != 2*count*len(CASES):
        raise RuntimeError("missing pairs")
    return rows


def report(rows, file):
    writer = csv.writer(file, lineterminator="\n")
    writer.writerow(("language", "case", "n", "no_anchor", *METHODS, "grid_p95_ms"))
    for lang in ("zh", "en"):
        for case in CASES:
            group = [r for r in rows if r.language == lang and r.case == case]
            ms = sorted(r.ns/1e6 for r in group if r.ns is not None)
            writer.writerow((lang, case, len(group), len(group)-len(ms),
                             *(sum(r.allowed[i] for r in group) for i in range(4)),
                             round(ms[math.ceil(len(ms)*.95)-1], 3) if ms else ""))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--count", type=int, default=64)
    parser.add_argument("--seed", type=int, default=729031)
    parser.add_argument("--font", default="/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc")
    args = parser.parse_args()
    if not 1 <= args.count <= 1000:
        parser.error("choose 1 to 1000 layouts per language")
    with tempfile.TemporaryDirectory() as directory:
        report(run(directory, read.Fixture(args.font, 2), args.count, args.seed), sys.stdout)
