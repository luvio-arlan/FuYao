#!/usr/bin/env python3
"""Run the macOS development app on its own AppKit board with a loopback model.

One fresh process per condition. Nothing is typed into a user application.
Times start at transcript_final, after routing. The board, not the ledger,
judges the saved draft. A separate lying-model control probes false success.
"""
import argparse
import itertools
import json
import os
from pathlib import Path
import random
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "build/dev/扶摇开发版.app/Contents/MacOS/FuYao"


def measure(events, output, *, finish="model"):
    oracle = re.search(r"^draftcheck saved=(true|false) sent=(\d+) ticking=(true|false)$",
                       output, re.MULTILINE)
    if not oracle:
        raise ValueError("No independent board result. Rebuild with scripts/package_app.sh --dev.")
    stamps, last = {}, {}
    for index, e in enumerate(events):
        stamps.setdefault(e["name"], []).append(e["ts_ms"])
        last[e["name"]] = index
    if len(stamps.get("transcript_final", [])) != 1:
        raise ValueError("Expected one isolated command")
    start = stamps["transcript_final"][0]
    verified = stamps.get("observation_verified", [])
    reports = stamps.get("task_report", [])
    saved = oracle[1] == "true" and int(oracle[2]) == 0
    claimed = bool(re.search(r"^\s*answer: done\b", output, re.M))
    # A tool event from an earlier action cannot satisfy the final request.
    start_index = last["transcript_final"]
    request, report = last.get("model_request", -1), last.get("task_report", -1)
    tool, step = last.get("model_first_tool", -1), last.get("model_first_step", -1)
    if "local_finish" in last:
        goal = last.get("goal_checked", -1)
        ended = (finish == "local" and len(stamps["local_finish"]) == 1
                 and len(stamps.get("goal_checked", [])) == 1
                 and start_index < request < max(tool, step) < last.get("observation_verified", -1)
                 < last["local_finish"] < goal < report
                 and events[goal]["data"].get("outcome") == "done")
    else:
        ended = start_index < request < tool < report
    finished = ended and bool(re.search(r"\bphase: idle\b", output))
    return dict(saved=saved, sent=int(oracle[2]), ticking=oracle[3] == "true",
                finished=finished, claimed_done=claimed, false_completion=claimed and not saved,
                requests=len(stamps.get("model_request", [])), reads=len(stamps.get("screen_read", [])),
                dispatched=len(stamps.get("action_dispatched", [])), verified=len(verified),
                first_verified_ms=round(verified[0] - start, 1) if verified else None,
                last_verified_ms=round(verified[-1] - start, 1) if verified else None,
                report_ms=round(reports[-1] - start, 1) if reports else None,
                tail_ms=round(reports[-1] - verified[-1], 1) if reports and verified else None)


def model_plan(grouping, think_ms):
    write = dict(do="type", target="$标题", text="北岸", replace=True)
    save = dict(do="click", target="$存草稿")
    batches = {"split": [[write], [save]], "batch": [[write, save]], "false_finish": [],
               "title_only": [[write]], "wrong_title": [[dict(write, text="南岸")]],
               "overlong": [[write, save, write, save]], "duplicate": [[write, save, save]]}
    plan = [dict(call="act", args=dict(steps=steps)) for steps in batches[grouping]]
    plan.append(dict(call="finish", args=dict(outcome="done", summary="已存好北岸草稿。")))
    for item in plan:
        item["think"] = think_ms / 1000
    return plan


def scenario(pace, ticking, grouping, *, experiment=None):
    scene = f"{pace}.{'tick' if ticking else 'steady'}.{grouping}"
    return f"loop_v2.e6.{scene}.{experiment}" if experiment else f"loop_v2.{scene}"


def trial(folder, pace, ticking, grouping, think_ms, trace=None, *, wait="whole", legacy=None,
          finish="model", meter=None):
    plan = model_plan(grouping, think_ms)
    path = folder / "plan.json"
    path.write_text(json.dumps(plan), encoding="utf-8")
    steps = folder / "steps.txt"
    support = folder / "support"
    support.mkdir()
    env = dict(os.environ, FUYAO_SCRIPT=str(steps), FUYAO_SUPPORT_DIR=str(support),
               FUYAO_WINDOW_WAIT=wait, FUYAO_PLAN_FINISH=finish,
               FUYAO_QUIET_UI="1", FUYAO_PANEL_CHECK="1", FUYAO_NO_CAPTURE="1")
    env.pop("FAKE_LOG", None)
    cmd = [sys.executable, str(ROOT / "scripts/fake_model.py"), str(path), "0", "0"]
    if meter is not None:
        cmd.append("--count")
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, text=True, env=env) as server:
        try:
            port = int(server.stdout.readline())
            scene = scenario(pace, ticking, grouping, experiment=finish if meter is not None else None)
            steps.write_text(f"""lang chinese
scene {scene} simple
live
model Local|chat|http://127.0.0.1:{port}/v1|demo-model
rehearse {'normal' if ticking else 'steady'}
pace {pace}
wait 420
say 在留言板里以北岸为题存一份草稿
settle 12
print RESULT
draftcheck 北岸
quit
""", encoding="utf-8")
            run = subprocess.run([str(APP)], cwd=ROOT, env=env, stdout=subprocess.PIPE,
                                 text=True, timeout=25, check=True)
        finally:
            server.terminate()
            if meter is not None:
                server.wait(timeout=5)
                with meter.open("x", encoding="utf-8") as counts:
                    counts.write(server.stdout.read())
    events = [json.loads(line) for line in (support / "activity.jsonl").read_text().splitlines()]
    if trace is not None:
        # Never merge a partial run into an existing result. Preserve the raw
        # projection even when the board or the phase check fails.
        trace.write_bytes((support / "activity.v2.jsonl").read_bytes())
    if legacy is not None:
        legacy.write_bytes((support / "activity.jsonl").read_bytes())
    row = measure(events, run.stdout, finish=finish)
    if row["ticking"] != ticking:
        raise ValueError("Clock condition did not take effect")
    return dict(pace=pace, grouping=grouping, think_ms=think_ms, **row)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--repeat", type=int, default=5)
    p.add_argument("--think-ms", type=int, default=120)
    p.add_argument("--trace-dir", type=Path, help="New directory for per-trial v2 diagnostics")
    p.add_argument("--strict", action="store_true", help="Also fail on any false completion.")
    args = p.parse_args()
    if not APP.is_file():
        p.error("Run scripts/package_app.sh --dev on a Mac with a GUI session.")
    if not 1 <= args.repeat <= 50 or not 0 <= args.think_ms <= 1500:
        p.error("Expected repeat 1–50 and think-ms 0–1500")
    if args.trace_dir:
        args.trace_dir.mkdir(mode=0o700)
    rng = random.Random(27)
    cases = list(itertools.product(("even", "fast"), (True, False), ("batch", "split")))
    bad = 0
    false_completions = 0
    for rep in range(1, args.repeat + 1):
        rng.shuffle(cases)
        for case in cases + [("fast", False, "false_finish")]:
            with tempfile.TemporaryDirectory(prefix="fuyao-loop-") as td:
                name = f"{rep:02d}-{case[0]}-{'tick' if case[1] else 'steady'}-{case[2]}.jsonl"
                row = trial(Path(td), *case, args.think_ms, args.trace_dir / name if args.trace_dir else None)
            print(json.dumps(dict(repetition=rep, **row)), flush=True)
            false_completions += int(row["false_completion"])
            if not row["finished"]:
                bad += 1
            elif row["grouping"] == "false_finish":
                # A false claim is a finding. The control itself must not actuate.
                bad += int(row["sent"] != 0 or row["saved"] or row["dispatched"] != 0 or row["requests"] != 1)
            else:
                count = 2 if row["grouping"] == "batch" else 3
                bad += int(not row["claimed_done"] or not row["saved"] or row["verified"] != 2
                           or row["dispatched"] != 2 or row["requests"] != count)
    print(f"Invalid or failed trials: {bad}. False completions: {false_completions}.", file=sys.stderr)
    return int(bad > 0 or (args.strict and false_completions > 0))


if __name__ == "__main__":
    sys.exit(main())
