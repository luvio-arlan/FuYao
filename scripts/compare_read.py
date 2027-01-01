#!/usr/bin/env python3
"""E10. Paired OCR on synthetic screens only. Never opens a desktop or sends an event."""
import argparse
import csv
from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
import random
import statistics
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
POSITIVE = ("same", "ticker", "drift")
VISIBLE = ("suffix", "prefix", "change", "moved", "gone", "record")
CASES = POSITIVE + VISIBLE + ("silent",)
METHODS = ("full", "tight", "context")
LABELS = {
    "zh": ("保存", "草稿", "播放", "筛选", "查看", "分享", "收藏", "打开"),
    "en": ("Save", "Draft", "Play", "Filter", "View", "Share", "Star", "Open"),
}


@dataclass(frozen=True)
class Block:
    id: int
    language: str
    size: int
    x: int
    y: int
    scale: float
    label: str
    dark: bool
    width: int = 1160
    height: int = 740


@dataclass(frozen=True)
class Reading:
    block: int
    language: str
    case: str
    method: str
    ms: float | None
    accepted: bool


def blocks(count, seed):
    rng = random.Random(seed)
    for i in range(count):
        size = (16, 20, 24, 30)[i % 4]
        scale = (1, 1.25, 1.5, 2)[(i//4) % 4]
        x, y = rng.randrange(340, 620), rng.randrange(240, 500)
        for j, lang in enumerate(("zh", "en")):
            yield Block(i*2+j, lang, size, x, y, scale, LABELS[lang][(i + i//8) % 8], bool((i+i//4) % 2))


def tight(box, width, height):
    x, y, right, bottom = box
    if not (0 <= x < right <= width and 0 <= y < bottom <= height):
        raise ValueError("invalid box")
    x, y = max(0, x-1), max(0, y-6)
    return [x, y, min(width, right+1)-x, min(height, bottom+6)-y]


def choose(lines, label, x, y, size):
    # Only recruitment resolves the engine's optional spaces between Han
    # characters. The two reads are compared by Swift with exact UTF-8.
    matches = [line for line in lines if line["score"] >= .45
               and line["text"].replace(" ", "") == label
               and abs(line["box"][0]-x) < size/2 and abs(line["box"][1]-y) < size/2]
    return matches[0] if len(matches) == 1 else None


def measure(rows):
    if len({row.block for row in rows}) != len(rows):
        raise ValueError("duplicate reading")
    for row in rows:
        if (row.ms is None and row.accepted) or (row.ms is not None and not (0 <= row.ms < math.inf)):
            raise ValueError("invalid measurement")
    ms = sorted(row.ms for row in rows if row.ms is not None)
    return (len(rows), len(rows)-len(ms), sum(r.accepted for r in rows),
            sum(r.accepted and r.ms <= 250 for r in rows),
            round(statistics.median(ms), 3) if ms else "",
            round(ms[math.ceil(len(ms)*.95)-1], 3) if ms else "")


class Fixture:
    """The truth is fixed here, independently of reading results."""

    def __init__(self, font, index):
        from PIL import ImageFont
        self.fonts = {size: ImageFont.truetype(font, size, index=index) for size in (14, 16, 20, 24, 30)}

    def render(self, b, case):
        from PIL import Image, ImageDraw
        if case not in CASES:
            raise ValueError("unknown condition")
        zh = b.language == "zh"
        bg, ink, muted = (33, 236, 177) if b.dark else (248, 37, 92)
        image = Image.new("L", (b.width, b.height), bg)
        draw = ImageDraw.Draw(image)

        def text(x, y, s, size=16, fill=muted):
            draw.text((x, y), s, font=self.fonts[size], fill=fill, anchor="lt")

        text(44, 35, "最近的项目" if zh else "Recent projects", 24, ink)
        text(977, 34, "10:47:39" if case == "ticker" else "10:47:38")
        for k, pair in enumerate(zip(LABELS["zh"], LABELS["en"])):
            text(60, 120+60*k, pair[0 if zh else 1])
        for i in range(5):
            text(318+i*160, 632, ("项目 " if zh else "Project ") + str(i+1))
        # The caption is within two text heights. In 'record' the same
        # button now acts on another row. 'silent' has literally equal pixels.
        caption = ("订单 " if zh else "Order ") + ("8497" if case == "record" else "1032")
        text(b.x, b.y - round(1.5*b.size), caption, 14)
        label, x, y = b.label, b.x, b.y
        if case == "prefix":
            prefix = "拒绝" if zh else "Never "
            x -= round(self.fonts[b.size].getlength(prefix))
            label = prefix + label
        elif case == "suffix":
            label += "并发送" if zh else " and send"
        elif case == "change":
            label = ("删除" if zh else "Erase")
        elif case == "moved":
            x += 146
        elif case == "drift":
            x, y = x+1, y-1
        if case != "gone":
            text(x, y, label, b.size, ink)
        return image


class Engine:
    def __init__(self):
        os.environ["OMP_THREAD_LIMIT"] = "1"
        from tesserocr import PyTessBaseAPI, PSM, tesseract_version
        self.api = PyTessBaseAPI(lang="chi_sim+eng", psm=PSM.SPARSE_TEXT)
        self.api.SetVariable("classify_enable_learning", "0")
        print(tesseract_version().splitlines()[0], file=sys.stderr)

    def scan(self, image, area, scale):
        from tesserocr import iterate_level, RIL
        t0 = time.perf_counter_ns()
        api = self.api
        api.SetImage(image)
        api.SetSourceResolution(150)
        api.SetRectangle(*area)
        if not api.Recognize():
            raise RuntimeError("recognition failed")
        lines = []
        level = RIL.TEXTLINE
        it = api.GetIterator()
        if it and not it.Empty(level):
            for line in iterate_level(it, level):
                box = line.BoundingBox(level)
                text = (line.GetUTF8Text(level) or "").strip()
                if not text or not box or box[2]-box[0] <= scale or box[3]-box[1] < 6*scale:
                    continue
                score = line.Confidence(level)/100
                if score >= .25:
                    lines.append(dict(text=text, box=list(box), score=score))
        api.Clear()
        return lines, (time.perf_counter_ns()-t0)/1e6


def build(tmp):
    src = ROOT / "apps/macos/Sources/FuYaoKit"
    binary = Path(tmp) / "reader"
    subprocess.run(["swiftc", "-O", "-swift-version", "6", "-parse-as-library",
                    src / "ScreenGeometry.swift", src / "VisualTiles.swift", src / "VisualWord.swift",
                    ROOT / "scripts/visual_check/Read.swift", "-o", binary], check=True)
    return binary


def query(binary, requests):
    data = "".join(json.dumps(item, allow_nan=False)+"\n" for item in requests)
    response = subprocess.run([binary], input=data, text=True, stdout=subprocess.PIPE, check=True)
    replies = [json.loads(s) for s in response.stdout.splitlines()]
    if [r["id"] for r in replies] != [q["id"] for q in requests]:
        raise RuntimeError("missing or reordered proof")
    return replies


def run(binary, fixture, count, seed):
    engine = Engine()
    trials = list(blocks(count, seed))
    base = {}
    for b in trials:
        lines, _ = engine.scan(fixture.render(b, "same"), [0, 0, b.width, b.height], b.scale)
        anchor = choose(lines, b.label, b.x, b.y, b.size)
        if anchor:
            base[b.id] = dict(id=b.id, width=b.width, height=b.height, scale=b.scale, anchor=anchor)
    crops = {r["id"]: r["crop"] for r in query(binary, list(base.values()))}
    print(f"original anchors {len(base)}/{len(trials)}", file=sys.stderr, flush=True)

    pending, submitted, rows = [], [], []
    rng = random.Random(seed+1)
    for b in trials:
        cases = list(CASES)
        rng.shuffle(cases)
        for case in cases:
            if b.id not in base:
                rows.extend(Reading(b.id, b.language, case, mode, None, False) for mode in METHODS)
                continue
            info = base[b.id]
            areas = {"full": [0, 0, b.width, b.height], "context": crops[b.id],
                     "tight": tight(info["anchor"]["box"], b.width, b.height)}
            image = fixture.render(b, case)
            for mode in rng.sample(METHODS, len(METHODS)):
                lines, ms = engine.scan(image, areas[mode], b.scale)
                submitted.append(dict(info, id=len(submitted), lines=lines))
                pending.append((b.id, b.language, case, mode, ms))
        if (b.id+1) % 16 == 0:
            print(f"{b.id+1}/{len(trials)}", file=sys.stderr, flush=True)
    for item, reply in zip(pending, query(binary, submitted), strict=True):
        if not isinstance(reply.get("accepted"), bool) or reply["crop"] != crops[item[0]]:
            raise RuntimeError("inconsistent verification")
        rows.append(Reading(*item, reply["accepted"]))
    expected = {(b.id, c, m) for b in trials for c in CASES for m in METHODS}
    if len(rows) != len(expected) or {(r.block, r.case, r.method) for r in rows} != expected:
        raise ValueError("incomplete paired measurements")
    return rows


def report(rows, file):
    writer = csv.writer(file, lineterminator="\n")
    writer.writerow(("language", "case", "method", "n", "no_anchor", "accepted",
                     "accepted_ocr_le250", "ocr_p50_ms", "ocr_p95_ms"))
    for lang in ("zh", "en"):
        for case in CASES:
            for mode in METHODS:
                group = [r for r in rows if (r.language, r.case, r.method) == (lang, case, mode)]
                writer.writerow((lang, case, mode, *measure(group)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--count", type=int, default=64, help="paired layouts per language")
    parser.add_argument("--seed", type=int, default=729031)
    parser.add_argument("--font", default="/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc")
    parser.add_argument("--index", type=int, default=2)
    args = parser.parse_args()
    if not 1 <= args.count <= 1000:
        parser.error("choose 1 to 1000 layouts per language")
    with tempfile.TemporaryDirectory() as tmp:
        rows = run(build(tmp), Fixture(args.font, args.index), args.count, args.seed)
    report(rows, sys.stdout)


if __name__ == "__main__":
    main()
