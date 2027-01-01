"""Measure the actual AppKit panel. No desktop capture, mic, models or posted events.

Run ./scripts/package_app.sh --dev first. Needs a Mac GUI session.
"""
import os
import subprocess
import tempfile
from pathlib import Path

from check_office import check_sample

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "build/dev/扶摇开发版.app/Contents/MacOS/FuYao"
STEPS = """home
center on
lang chinese
live
wait 550
voicepose 0.05
wait 450
surface centered-listening
phrase 帮我
wait 450
surface centered-partial
phrase 帮我把今天的工作总结放进昨天的登记表中
wait 450
surface centered-long
voicepose off
wait 450
center off
lang chinese
theme light
live
wait 550
surface initial
tapcheck
wait 360
surface tapped
avoidcheck
drag 184 58 56 48
wait 380
surface moved
avoidcheck
compact on
wait 430
surface folded
drag 62 52 -48 31
wait 420
surface shifted
avoidcheck
home
wait 400
surface returned
avoidcheck
compact off
wait 410
surface restored
voicepose 0.05
wait 400
surface listening
phrase 帮我
wait 390
surface zh-short
phrase 帮我把今天的工作总结
wait 170
surface zh-mid
phrase 帮我把今天的工作总结放进昨天的登记表中
wait 390
surface zh-long
voicepose off
lang english
theme dark
live
taskmode ask
tell done|A winding river opens into the sea. The answer fits in two lines.
wait 440
surface reply
voicepose 0.1
wait 450
surface speaking
phrase Open
wait 420
surface en-short
phrase Open the first two invoices and check
wait 140
surface en-mid
phrase Open the first two invoices and check the order number.
wait 410
surface en-long
voicepose off
tell clear
wait 380
surface final
reset
taskmode auto
lang chinese
settings access
wait 450
draft 保留草稿
tryquotes
input
draft
tryquotes
settle 8
samplebook
say 等等，按含税到手价比，运费没写的标出来
settle 8
samplebook
quit
"""


def check(output):
    frames = {}
    for line in output.splitlines():
        if line.startswith("surface "):
            _, name, *rect = line.split()
            frames[name] = tuple(map(float, rect))

    def anchor(name):
        x, y, width, height = frames[name]
        return x + width / 2, y + height

    def translated(before, after, dx, dy):
        x1, y1 = anchor(before)
        x2, y2 = anchor(after)
        return abs(x2 - x1 - dx) <= 1 and abs(y2 - y1 - dy) <= 1

    def require(label, passed):
        if not passed:
            raise ValueError(label)
        print("PASS ", label)

    # Center captions render in a separate window. Only measure top-bar geometry here.
    require("center captions leave the listening control stationary",
            frames["centered-listening"] == frames["centered-partial"] == frames["centered-long"])
    require("temporary avoidance returns after a tap", "tapcheck panel avoidance pass" in output
            and frames["initial"] == frames["tapped"])
    require("guide is reachable at each position", output.count("avoidcheck panel avoidance pass") == 4)
    require("full displacement from initial press", translated("initial", "moved", 56, -48))
    require("collapse preserves anchor", translated("moved", "folded", 0, 0))
    require("drag compact control", translated("folded", "shifted", -48, -31))
    require("recenter before a subsequent layout", translated("initial", "returned", 0, 0))
    require("restore the original frame", frames["initial"] == frames["restored"] == frames["final"])
    width = frames["initial"][2]
    require("short keyboard and spoken replies fit the bar", all(
        frames[key][2] <= width and translated("initial", key, 0, 0) for key in ("reply", "speaking")))
    for language in ("en", "zh"):
        row = [frames[f"{language}-{k}"] for k in ("short", "mid", "long")]
        require(f"stationary partials during {language} speech", row[0] == row[1] == row[2]
                and frames["listening"][2] < row[0][2] <= width)
    require("interrupting the reply reveals dictation", frames["en-short"] == frames["zh-short"]
            and frames["en-short"] != frames["speaking"])
    require("first-run example preserves drafts", "tryquotes: false" in output and "保留草稿" in output)
    require("first-run example starts once", output.count("tryquotes: true") == 1)


def main():
    if not APP.is_file():
        raise SystemExit("Run ./scripts/package_app.sh --dev first.")
    with tempfile.TemporaryDirectory(prefix="fuyao-panel-") as temp:
        script = Path(temp) / "steps.txt"
        script.write_text(STEPS, encoding="utf-8")
        env = dict(os.environ, FUYAO_SCRIPT=str(script), FUYAO_QUIET_UI="1", FUYAO_PANEL_CHECK="1",
                   FUYAO_SUPPORT_DIR=temp)
        result = subprocess.run([str(APP)], cwd=ROOT, env=env, stdout=subprocess.PIPE,
                                text=True, timeout=65, check=True)
        for sort in ("unit_price", "landed"):
            path = Path(temp) / (sort + ".xlsx")
            if not path.is_file():
                raise SystemExit(f"Panel regression: missing verified example {sort}")
            check_sample(path.read_bytes(), sort)
            print(f"PASS  first-run sample workbook {sort}")
    try:
        check(result.stdout)
    except (KeyError, ValueError) as error:
        print(result.stdout)
        raise SystemExit(f"Panel regression: {error}") from error


if __name__ == "__main__":
    main()
