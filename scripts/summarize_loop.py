"""Validate probe_loop JSONL and compare matched conditions."""
import argparse
import itertools
import json
import math
from pathlib import Path
from statistics import median
import sys


CONTROL = ("fast", False, "false_finish")
CASES = [*itertools.product(("even", "fast"), (False, True), ("batch", "split")), CONTROL]
METRICS = ("reads", "first_verified_ms", "last_verified_ms", "tail_ms", "report_ms")


def valid_time(value):
    return type(value) in (int, float) and math.isfinite(value) and value >= 0


def validate_common(r):
    for key in ("finished", "ticking", "saved", "claimed_done", "false_completion"):
        if type(r[key]) is not bool:
            raise ValueError(f"{key} 应为布尔值")
    for key in ("repetition", "think_ms", "requests", "reads", "verified", "dispatched", "sent"):
        if type(r[key]) is not int or r[key] < 0:
            raise ValueError(f"{key} 应为非负整数")
    if not r["finished"] or not valid_time(r["report_ms"]):
        raise ValueError("试验未完成或报告时间无效")
    if r["false_completion"] != (r["claimed_done"] and not r["saved"]) or (r["saved"] and r["sent"]):
        raise ValueError("应用状态与报告标记矛盾")
    if r["think_ms"] > 1500 or r["verified"] > r["dispatched"]:
        raise ValueError("模拟延迟或核验次数无效")
    first, last, tail = r["first_verified_ms"], r["last_verified_ms"], r["tail_ms"]
    if r["verified"]:
        if not (all(map(valid_time, (first, last, tail))) and first <= last <= r["report_ms"]
                and (r["verified"] != 1 or first == last)
                and abs(r["report_ms"] - last - tail) <= 0.100001):
            raise ValueError("核验与报告时序矛盾")
    elif (first, last, tail) != (None, None, None):
        raise ValueError("没有核验却有核验时间")


def validate(r):
    validate_common(r)
    if r["requests"] != {"batch": 2, "split": 3, "false_finish": 1}[r["grouping"]]:
        raise ValueError("请求轮数与试验条件不符")
    if r["grouping"] == "false_finish" and (r["dispatched"] or r["sent"] or r["saved"]):
        raise ValueError("负例产生了动作")


def load(path, repeat):
    groups = {case: [] for case in CASES}
    pending = set(itertools.product(range(1, repeat + 1), CASES))
    delays = set()
    with path.open(encoding="utf-8") as source:
        for number, line in enumerate(source, 1):
            try:
                row = json.loads(line)
                validate(row)
                case = row["pace"], row["ticking"], row["grouping"]
                key = row["repetition"], case
                if key not in pending:
                    raise ValueError("条件重复或不在计划内")
                pending.remove(key)
                delays.add(row["think_ms"])
                groups[case].append(row)
            except (KeyError, TypeError, ValueError, OverflowError) as exc:
                raise ValueError(f"第 {number} 行无效，{exc}") from exc
    if pending:
        raise ValueError(f"缺少 {len(pending)} 条记录，例如 {min(pending)}")
    if len(delays) != 1:
        raise ValueError("混用了不同模拟延迟")
    return groups, delays.pop()


def report(groups, delay):
    print(f"每轮模拟等待 {delay} ms。读屏次数和各段耗时取中位数，时间从指令定稿起算，单位为 ms。")
    print("若组内任一条缺少核验时间，相应列显示 —。\n")
    print("| 节奏 | 时钟 | 动作 | 样本 | 读屏 | 首核 | 末核 | 尾段 | 总计 | 实存 | 假完成 |")
    print("|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    normal = []
    for case, rows in groups.items():
        pace, clock, mode = case
        labels = ["匀速" if pace == "even" else "快速", "走动" if clock else "静止",
                  {"batch": "合批", "split": "分步", "false_finish": "负例"}[mode], str(len(rows))]
        for key in METRICS:
            values = [r[key] for r in rows]
            labels.append("—" if None in values else f"{median(values):.12g}")
        labels.extend(str(sum(r[key] for r in rows)) for key in ("saved", "false_completion"))
        print("| " + " | ".join(labels) + " |")
        if case != CONTROL:
            normal.extend(rows)
    saved = sum(r["saved"] for r in normal)
    failed = sum(not (r["claimed_done"] and r["saved"] and r["dispatched"] == r["verified"] == 2)
                 for r in normal)
    controls = groups[CONTROL]
    false = sum(r["false_completion"] for r in controls)
    print(f"\n正常任务实际保存 {saved}/{len(normal)}，效果失败 {failed} 次。负例假完成 {false}/{len(controls)}。")
    return bool(failed or false)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    parser.add_argument("--repeat", type=int, default=5, help="计划重复次数，默认 5")
    parser.add_argument("--strict", action="store_true", help="正常任务失败或负例假完成时返回 1")
    args = parser.parse_args(argv)
    if not 1 <= args.repeat <= 50:
        parser.error("--repeat 必须在 1 到 50 之间")
    try:
        groups, delay = load(args.path, args.repeat)
    except (OSError, ValueError) as exc:
        print(f"实验无效，{exc}", file=sys.stderr)
        return 2
    failed = report(groups, delay)
    return int(args.strict and failed)


if __name__ == "__main__":
    sys.exit(main())
