#!/usr/bin/env python3
"""E6. Compare model trips per verified draft on the Mac development board."""
import argparse
from collections import defaultdict
import itertools
import json
from pathlib import Path
import random
import sys
import tempfile

import compare_wait
import probe_loop
import score
from summarize_loop import validate_common


ARMS = (("split", "model"), ("batch", "model"), ("batch", "local"))
# Control expectations: ordinary edits, exact title, saves, interrupted replies.
CONTROLS = {
    "false_finish": (0, False, 0, 0),
    "title_only": (1, True, 0, 0),
    "wrong_title": (0, False, 0, 0),
    "overlong": (0, False, 0, 1),
    "duplicate": (2, True, 1, 1),
}
CONDITIONS = tuple(itertools.product(("even", "fast"), (False, True)))


def schedule(repeat):
    """Adjacent matched runs. Rotate each block to balance warm starts."""
    rng = random.Random(810)
    groups = [(p, t, rng.sample(ARMS, 3)) for p, t in CONDITIONS]
    groups.extend(("fast", False, [(g, f) for f in rng.sample(("model", "local"), 2)])
                  for g in CONTROLS)
    for rep in range(1, repeat+1):
        rng.shuffle(groups)
        for pace, ticking, block in groups:
            k = rep % len(block)
            for grouping, finish in block[k:] + block[:k]:
                yield rep, (pace, ticking, grouping), finish


def evidence(row, events, meter):
    checked = compare_wait.evidence(row, events, experiment=row["finish"])
    policies, boards, requests = [], [], []
    closed = egress = interruptions = dispatched = reads = 0
    for event in events:
        name, data = event["name"], event["data"]
        if name == "finish_policy":
            policies.append(data["policy"])
        elif name == "draft_oracle":
            boards.append(data)
        elif name == "model_request":
            if data.get("local") is not True or type(data.get("bytes")) is not int or data["bytes"] <= 0:
                raise ValueError("缺回环请求大小或使用了外部服务")
            requests.append(data["bytes"])
        elif name == "local_finish":
            closed += 1
        elif name == "plan_interrupted":
            interruptions += 1
        elif name == "egress":
            egress += data["bytes"]
        elif name == "action_dispatched":
            dispatched += 1
        elif name == "screen_read":
            reads += 1
    if policies != [row["finish"]] or len(boards) != 1 or closed > 1:
        raise ValueError("缺独立终态或收尾策略不符")
    if (row["dispatched"], row["reads"]) != (dispatched, reads):
        raise ValueError("派发或读屏次数不符")
    if len(requests) != len(meter) or not meter:
        raise ValueError("模型服务收到的请求数与宿主不符")
    for i, (size, count) in enumerate(zip(requests, meter), 1):
        if (count != dict(index=i, request_bytes=size, think_ms=row["think_ms"])
                or any(type(x) is not int for x in count.values())):
            raise ValueError("服务端序号、请求体大小或模拟时延不符")
    oracle = boards[0]
    fields = ("title_matches", "title_empty", "other_unchanged")
    if (any(type(oracle.get(k)) is not bool for k in fields)
            or type(oracle.get("saves")) is not int or oracle["saves"] < 0):
        raise ValueError("独立窗口未记录保存次数和其他字段")
    return dict(audit=checked["audit"], egress=egress, request_bytes=sum(requests),
                interruptions=interruptions, closed=bool(closed), saves=oracle["saves"],
                **{k: oracle[k] for k in fields})


def passed(r):
    group = r["grouping"]
    normal = group not in CONTROLS
    actions, title, saves, interruptions = CONTROLS.get(group, (2, True, 1, 0))
    if not (r["audit"] == "pass" and r["egress"] == r["sent"] == 0 and not r["false_completion"]
            and r["verified"] == r["dispatched"] == actions and r["saves"] == saves
            and r["other_unchanged"] and r["title_matches"] == title and r["title_empty"] != title
            and r["saved"] == bool(saves) and r["claimed_done"] == normal
            and r["interruptions"] == interruptions):
        return False
    if r["closed"]:
        return normal and group == "batch" and r["finish"] == "local" and r["requests"] == 1
    # A local fallback costs the full batch plus a model finish. Keep it in
    # the denominator. An impossible request count cannot earn speed credit.
    return r["requests"] == len(probe_loop.model_plan(group, r["think_ms"]))


def validate(r, plan):
    validate_common(r)
    rep, case, finish = plan
    if ((r["repetition"], r["pace"], r["ticking"], r["grouping"], r["finish"]) != (rep, *case, finish)
            or r["policy"] != "target"):
        raise ValueError("顺序、重复数、等待策略或收尾策略与计划不符")
    if (r["audit"] not in ("pass", "FAIL") or not r["requests"]
            or any(type(r[k]) is not bool for k in ("closed", "title_matches", "title_empty", "other_unchanged"))
            or any(type(r[k]) is not int or r[k] < 0 for k in ("saves", "egress", "request_bytes", "interruptions"))
            or not r["request_bytes"]):
        raise ValueError("缺有效的证据或请求成本")


def evaluate(rows, repeat):
    plan = list(schedule(repeat))
    if len(rows) != len(plan):
        raise ValueError(f"计划 {len(plan)} 条，收到 {len(rows)} 条")
    delays, failures = set(), []
    groups = defaultdict(list)
    for i, (r, condition) in enumerate(zip(rows, plan), 1):
        validate(r, condition)
        delays.add(r["think_ms"])
        if not passed(r):
            failures.append(i)
        if r["grouping"] not in CONTROLS:
            groups[r["pace"], r["ticking"], r["grouping"], r["finish"]].append(r)
    if len(delays) != 1:
        raise ValueError("混用了不同的模型等待")
    print(f"{len(rows)} 次，模拟等待 {delays.pop()} ms，回环服务收费为零。请求字节不能换算实际模型费用。")
    print(f"终态、动作或安全失败 {len(failures)} 次，前 10 个编号 {failures[:10]}")
    print("节奏 时钟 操作 收尾 成功/总数 每次成功的请求数和请求字节 本机收尾 P50/P95(ms)")
    reject = bool(failures)
    for pace, ticking in CONDITIONS:
        costs = []
        for grouping, finish in ARMS:
            sample = groups[pace, ticking, grouping, finish]
            success = sum(passed(r) for r in sample)
            calls = sum(r["requests"] for r in sample)
            costs.append(calls)
            size = sum(r["request_bytes"] for r in sample)
            times = sorted(r["report_ms"] for r in sample)
            cost = f"{calls/success:.2f} {size/success:.0f}" if success else "— —"
            print(pace, "动态" if ticking else "静态", grouping, finish,
                  f"{success}/{len(sample)}", cost, sum(r["closed"] for r in sample),
                  f"{score.median(times):g}/{score.pct(times, .95):g}")
        split, batch, local = costs
        # Both shorter arms have to beat split by >=25%. Local closing must
        # actually remove a round trip in this condition.
        reject |= 4 * max(batch, local) > 3 * split or local >= batch
    if failures:
        return 1
    if repeat < 20:
        print("每组至少 20 次才判断本轮能否达标。")
        return 2
    print("E6 未达标" if reject else "E6 回环草稿场景达标")
    return int(reject)


def run(folder, repeat, think_ms):
    folder.mkdir(mode=0o700)
    plan = list(schedule(repeat))
    with (folder / "trials.jsonl").open("x", encoding="utf-8") as out:
        for number, (rep, case, finish) in enumerate(plan, 1):
            with tempfile.TemporaryDirectory(prefix="fuyao-e6-") as td:
                row = probe_loop.trial(Path(td), *case, think_ms, folder / f"{number:04d}.v2.jsonl",
                                       wait="target", finish=finish, legacy=folder / f"{number:04d}.v1.jsonl",
                                       meter=folder / f"{number:04d}.meter.jsonl")
            print(json.dumps(dict(repetition=rep, finish=finish, policy="target", **row)), file=out, flush=True)
            print(f"{number}/{len(plan)} {case} {finish} {row['report_ms']} ms", file=sys.stderr)


def load(folder):
    rows, sessions = [], set()
    with (folder / "trials.jsonl").open(encoding="utf-8") as source:
        for i, line in enumerate(source, 1):
            row = json.loads(line)
            if not isinstance(row, dict):
                raise ValueError(f"第 {i} 行记录缺字段")
            events = score.load(folder / f"{i:04d}.v2.jsonl")
            legacy = score.load(folder / f"{i:04d}.v1.jsonl")
            if any(e["scenario"] != events[0]["scenario"] or e["task_id"] != events[0]["task_id"] for e in legacy):
                raise ValueError(f"第 {i} 组混入其他任务的时钟")
            with (folder / f"{i:04d}.meter.jsonl").open(encoding="utf-8") as f:
                counted = [json.loads(s) for s in f]
            for k, value in evidence(row, events, counted).items():
                if k in row and (type(row[k]) is not type(value) or row[k] != value):
                    raise ValueError(f"第 {i} 组 {k} 与原始记录不符")
                row[k] = value
            compare_wait.clocks(row, legacy, events)
            session = events[0]["session_id"]
            if session in sessions:
                raise ValueError(f"第 {i} 组重复使用同一进程")
            sessions.add(session)
            rows.append(row)
    return rows


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="保存或重放 E6 轨迹与模型服务计数")
    parser.add_argument("--run", action="store_true", help="在 Mac 开发版运行，指定尚不存在的新目录")
    parser.add_argument("--repeat", type=int, default=20)
    parser.add_argument("--think-ms", type=int, default=120)
    args = parser.parse_args(argv)
    if not (1 <= args.repeat <= 50 and 0 <= args.think_ms <= 1500):
        parser.error("每组重复 1–50 次，模拟延迟 0–1500 ms")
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
