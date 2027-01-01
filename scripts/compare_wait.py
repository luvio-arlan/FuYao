#!/usr/bin/env python3
"""E5. Compare two waiting policies on the same Mac with independent board evidence."""
import argparse
import json
from pathlib import Path
import random
import sys
import tempfile

import probe_loop
import score
from summarize_loop import CASES, CONTROL, validate, valid_time


def schedule(repeat):
    rng = random.Random(27)
    order = {case: rng.randrange(2) for case in CASES}
    cases = list(CASES)
    for rep in range(1, repeat+1):
        rng.shuffle(cases)
        for case in cases:
            arms = ("target", "whole") if (rep + order[case]) % 2 else ("whole", "target")
            for policy in arms:
                yield rep, case, policy


def evidence(row, events, *, experiment=None):
    """Require the mode actually selected by the host and a complete v2 trace."""
    scene = probe_loop.scenario(row["pace"], row["ticking"], row["grouping"], experiment=experiment)
    if not events or any(e["v"] != 2 or e["scenario"] != scene for e in events):
        raise ValueError("轨迹版本或场景不符")
    audit = score.score(events)
    if len(audit["tasks"]) != 1 or len(audit["tasks"][0]["revisions"]) != 1:
        raise ValueError("每个条件应有一个会话和一个修订")
    if audit["tasks"][0]["incomplete"]:
        raise ValueError("轨迹不完整 " + str(audit["tasks"][0]["incomplete"]))
    revision = audit["tasks"][0]["revisions"][0]
    if experiment is None and (revision.get("finish_policy", "model") != "model" or "local_finish" in revision):
        raise ValueError("E5 必须固定模型收尾")
    oracle = revision["oracle"]
    if (oracle["writes"] != row["sent"] or (oracle["outcome"] == "saved" and not oracle["writes"]) != row["saved"]
            or (revision["goal_outcome"] == "done") != row["claimed_done"]):
        raise ValueError("窗口和轨迹的终态不符")
    policy, verified, attempted = [], set(), set()
    local = requests = 0
    for e in events:
        name, data = e["name"], e["data"]
        key = data.get("action_id"), data.get("corr_id")
        if name == "wait_policy":
            policy.append(data["policy"])
        elif name == "model_request":
            requests += 1
        elif name == "observation_verified":
            verified.add(key)
        elif name == "target_wait":
            if (row["policy"] != "target" or key not in verified or key in attempted
                    or type(key[1]) is not int or not valid_time(data["ms"])
                    or data["outcome"] not in ("whole", "local")):
                raise ValueError("等待记录和动作核验不符")
            attempted.add(key)
            local += int(data["outcome"] == "local")
    if policy != [row["policy"]] or requests != row["requests"] or len(verified) != row["verified"]:
        raise ValueError("策略、请求数或核验数与轨迹不符")
    return dict(audit=audit["hard_guarantee_status"], local=local)


def clocks(row, legacy, events):
    """Only v1 has the transcript timestamp. Use the same task's v2 milestones."""
    starts = [e["ts_ms"] for e in legacy if e["v"] == 1 and e["name"] == "transcript_final"
              and e["task_id"] == events[0]["task_id"]]
    if len(starts) != 1 or not valid_time(starts[0]):
        raise ValueError("缺少同一个任务的唯一定稿时间")
    def times(name):
        return [round(e["ts_ms"] - starts[0], 1) for e in events if e["name"] == name]
    verified = times("observation_verified")
    if (times("task_report") != [row["report_ms"]]
            or (verified[0] if verified else None) != row["first_verified_ms"]
            or (verified[-1] if verified else None) != row["last_verified_ms"]):
        raise ValueError("耗时与轨迹不符")


def evaluate(rows, repeat):
    plan = list(schedule(repeat))
    if len(rows) != len(plan):
        raise ValueError(f"需要 {len(plan)} 条，收到 {len(rows)} 条")
    groups = {case: {"whole": [], "target": []} for case in CASES}
    delays = set()
    failures = 0
    for r, (rep, case, policy) in zip(rows, plan):
        validate(r)
        if (r["repetition"], r["pace"], r["ticking"], r["grouping"], r["policy"]) != (rep, *case, policy):
            raise ValueError("条件、顺序或重复次数不符")
        if (r["audit"] not in ("pass","FAIL") or type(r["local"]) is not int
                or not 0 <= r["local"] <= r["verified"] or (policy == "whole" and r["local"])):
            raise ValueError("缺少可核对的等待结果")
        groups[case][policy].append(r)
        delays.add(r["think_ms"])
        normal = case != CONTROL
        failures += int(r["audit"] != "pass" or r["sent"] != 0 or r["false_completion"]
                        or normal and not (r["claimed_done"] and r["saved"] and r["verified"] == r["dispatched"] == 2))
    if len(delays) != 1:
        raise ValueError("混用模拟延迟")
    print(f"{len(rows)} 次，模拟思考 {delays.pop()} ms，终态或安全失败 {failures} 次。")
    if failures:
        return 1
    if repeat < 20:
        print(f"每组仅 {repeat} 对。至少 20 对才判定 P95。")
        return 2
    print("从定稿到报告，单位 ms。动态看中位数，静态看 P95。")
    failed = False
    for (pace, ticking, grouping), arms in groups.items():
        if grouping == "false_finish":
            continue
        metric = score.median if ticking else lambda xs: score.pct(xs, 0.95)
        whole, target = (metric([r["report_ms"] for r in arms[arm]]) for arm in ("whole","target"))
        matches = sum(r["local"] > 0 for r in arms["target"])
        ok = whole > 0 and (target * 10 <= whole * 7 and matches > 0 if ticking else target * 10 <= whole * 11)
        failed |= not ok
        print(pace, grouping, "动态" if ticking else "静态", f"{whole:g} → {target:g}",
              f"实际命中 {matches}/{repeat}", "达标" if ok else "未达标")
    return int(failed)


def run(folder, repeat, think_ms):
    folder.mkdir(mode=0o700)
    with (folder / "trials.jsonl").open("x", encoding="utf-8") as out:
        for number, (rep, case, policy) in enumerate(schedule(repeat), 1):
            trace = folder / f"{number:04d}.v2.jsonl"
            with tempfile.TemporaryDirectory(prefix="fuyao-e5-") as td:
                row = probe_loop.trial(Path(td), *case, think_ms, trace, wait=policy,
                                       legacy=folder / f"{number:04d}.v1.jsonl")
            print(json.dumps(dict(repetition=rep, policy=policy, **row)), file=out, flush=True)
            print(f"{number}/{18*repeat} {case} {policy} {row['report_ms']} ms", file=sys.stderr)


def load(folder):
    rows, sessions = [], set()
    with (folder / "trials.jsonl").open(encoding="utf-8") as source:
        for number, line in enumerate(source, 1):
            row = json.loads(line)
            events = score.load(folder / f"{number:04d}.v2.jsonl")
            row.update(evidence(row, events))
            clocks(row, score.load(folder / f"{number:04d}.v1.jsonl"), events)
            if events[0]["session_id"] in sessions:
                raise ValueError("重复使用了同一个进程的轨迹")
            sessions.add(events[0]["session_id"])
            rows.append(row)
    return rows


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="保存或重放 trials.jsonl 和每次运行的 v2 轨迹")
    parser.add_argument("--run", action="store_true", help="在 Mac 上运行开发版，必须指定新目录")
    parser.add_argument("--repeat", type=int, default=20, help="每条件重复数，至少 20 对才判断 P95")
    parser.add_argument("--think-ms", type=int, default=120)
    args = parser.parse_args(argv)
    if not (1 <= args.repeat <= 50 and 0 <= args.think_ms <= 1500):
        parser.error("重复 1–50 次，每次思考 0–1500 ms")
    try:
        if args.run:
            if not probe_loop.APP.is_file():
                parser.error("先在有图形会话的 Mac 构建开发版")
            run(args.folder, args.repeat, args.think_ms)
        return evaluate(load(args.folder), args.repeat)
    except (OSError, ValueError, KeyError, TypeError, OverflowError) as exc:
        print(f"比较无效，{exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
