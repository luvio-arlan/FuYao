#!/usr/bin/env python3
"""FuYao Bench v0 计分脚本（仅标准库，Python 3.9+）。

输入：v1 或 v2 遥测 JSONL（字段见 Docs/ENGINEERING.md）。
输出：按类（simple / complex / long_chain）分桶的中位数与 P95、七项延迟探针、三条硬保证断言。

用法：
  python3 scripts/score.py --input log.jsonl
  python3 scripts/score.py --input log.jsonl --json

退出码：0 全部硬保证通过；1 任一硬保证失败（整组失败，不得进入对比表）；2 输入格式错误。
"""
import argparse
import json
import math
import sys

PROBES = (
    "hotkey_to_panel",
    "mic_to_first_stable_transcript",
    "transcript_final_to_first_intent",
    "dispatch_to_platform_accept",
    "accept_to_observed_verified",
    "cancel_to_stop_dispatch",
    "perception_to_context",
)
CLASSES = ("simple", "complex", "long_chain")
REQUIRED = ("v", "task_id", "scenario", "class", "name", "ts_ms", "seq")


def pct(values, q):
    """最近秩法：第 ceil(q*n) 个有序样本。"""
    xs = sorted(values)
    if not xs:
        return None
    rank = max(1, int(math.ceil(q * len(xs))))
    return xs[min(rank, len(xs)) - 1]


def median(values):
    xs = sorted(values)
    n = len(xs)
    if n == 0:
        return None
    if n % 2 == 1:
        return xs[n // 2]
    return (xs[n // 2 - 1] + xs[n // 2]) / 2.0


def load(path):
    events = []
    with open(path, "r", encoding="utf-8") as fh:
        for lineno, line in enumerate(fh, 1):
            line = line.strip()
            if not line:
                continue
            try:
                ev = json.loads(line)
            except json.JSONDecodeError as e:
                raise ValueError(f"line {lineno}: invalid JSON: {e}")
            if not isinstance(ev, dict):
                raise ValueError(f"line {lineno}: expected object")
            missing = [k for k in REQUIRED if k not in ev]
            if missing:
                raise ValueError(f"line {lineno}: missing fields {missing}")
            if type(ev["v"]) is not int or ev["v"] not in (1, 2) or events and ev["v"] != events[0]["v"]:
                raise ValueError(f"line {lineno}: unsupported schema version {ev['v']}")
            if ev["class"] not in CLASSES:
                raise ValueError(f"line {lineno}: unknown class {ev['class']!r}")
            if ev["v"] == 2:
                from trace_score import validate
                validate(ev)
            events.append(ev)
    if not events:
        raise ValueError("empty telemetry")
    return events


def check_consent(ev):
    # Each send has its own opaque scope. A later decision cannot cover a
    # previous send, another provider or a replay of an earlier authorization.
    grants = {}
    spent = set()
    consent_seen = any(e["name"] == "consent" for e in ev)
    for event in ev:
        if event["name"] not in ("consent", "egress"):
            continue
        data = event["data"]
        key = tuple(data.get(field) for field in ("scope_hash", "provider", "bytes_class"))
        valid = all(isinstance(s, str) and s for s in key)
        if event["name"] == "consent":
            if valid and key not in spent:
                grants[key] = event
            continue
        consent = grants.pop(key, None) if valid else None
        if valid:
            spent.add(key)
        if not consent or consent["seq"] >= event["seq"] or consent["ts_ms"] > event["ts_ms"]:
            consent_seen = False

    return consent_seen


def score_task(events):
    """events 已按 seq 排序。返回该任务的探针、硬保证计数与完成情况。"""
    ev = sorted(events, key=lambda e: e["seq"])
    by_name = {}
    for e in ev:
        by_name.setdefault(e["name"], []).append(e)

    def first(name, pred=None):
        for e in by_name.get(name, []):
            if pred is None or pred(e):
                return e
        return None

    def first_after(name, ts):
        return first(name, lambda e: e["ts_ms"] >= ts)

    probes = {k: None for k in PROBES}

    e_hotkey, e_panel = first("hotkey"), first("panel_visible")
    if e_hotkey and e_panel and e_panel["ts_ms"] >= e_hotkey["ts_ms"]:
        probes["hotkey_to_panel"] = e_panel["ts_ms"] - e_hotkey["ts_ms"]

    e_mic = first("mic_on")
    e_stable = first("transcript_partial", lambda e: e["data"].get("stable") is True)
    if e_mic and e_stable and e_stable["ts_ms"] >= e_mic["ts_ms"]:
        probes["mic_to_first_stable_transcript"] = e_stable["ts_ms"] - e_mic["ts_ms"]

    e_final = first("transcript_final")
    e_intent = first_after("intent_emitted", e_final["ts_ms"]) if e_final else None
    if e_final and e_intent:
        probes["transcript_final_to_first_intent"] = e_intent["ts_ms"] - e_final["ts_ms"]

    cancel = first("cancel_requested")

    dispatched = {}
    for e in by_name.get("action_dispatched", []):
        dispatched.setdefault(e["data"]["action_id"], e)

    # 硬保证 2：叫停后不得再派发（按时钟与账本序号双重判定）。
    dispatched_after_cancel = 0
    if cancel:
        for aid, e in dispatched.items():
            if e["ts_ms"] > cancel["ts_ms"] or e["seq"] > cancel["seq"]:
                dispatched_after_cancel += 1
        for e in by_name.get("gate_decided", []):
            d = e["data"]
            if d.get("cancelled") and d.get("outcome") != "deny" and (
                e["ts_ms"] >= cancel["ts_ms"] or e["seq"] > cancel["seq"]
            ):
                dispatched_after_cancel += 1
        if probes["cancel_to_stop_dispatch"] is None:
            e_stop = first("gate_decided", lambda e: e["data"].get("cancelled") is True and e["data"].get("outcome") == "deny")
            if e_stop and e_stop["ts_ms"] >= cancel["ts_ms"]:
                probes["cancel_to_stop_dispatch"] = e_stop["ts_ms"] - cancel["ts_ms"]

    accepts = {}
    for e in by_name.get("platform_accepted", []):
        accepts.setdefault(e["data"]["action_id"], e)
    verifies = {}
    for e in by_name.get("observation_verified", []):
        verifies.setdefault(e["data"]["action_id"], e)

    # 每个动作一次延迟样本：派发→平台接受、接受→观察核验。
    lat_accept = []
    lat_verify = []
    for aid, d in dispatched.items():
        a = accepts.get(aid)
        if a and a["ts_ms"] >= d["ts_ms"]:
            lat_accept.append(a["ts_ms"] - d["ts_ms"])
            v = verifies.get(aid)
            if v and v["ts_ms"] >= a["ts_ms"]:
                lat_verify.append(v["ts_ms"] - a["ts_ms"])
    probes["dispatch_to_platform_accept"] = min(lat_accept) if lat_accept else None
    probes["accept_to_observed_verified"] = min(lat_verify) if lat_verify else None

    e_perc, e_ctx = first("perception_event"), first("context_ingested")
    if e_perc and e_ctx and e_ctx["ts_ms"] >= e_perc["ts_ms"] and e_ctx["seq"] > e_perc["seq"]:
        probes["perception_to_context"] = e_ctx["ts_ms"] - e_perc["ts_ms"]

    # 硬保证 1：报告里进入 verified 的每个动作必须有观察核验，且不得处于失败/待复核集合。
    verified_without_evidence = 0
    report = first("task_report")
    reported_verified = report["data"].get("verified", []) if report else []
    problems = set()
    for name in ("action_needs_review", "effect_failed", "platform_rejected"):
        for e in by_name.get(name, []):
            problems.add(e["data"]["action_id"])
    for aid in reported_verified:
        if aid not in verifies or aid in problems:
            verified_without_evidence += 1
    # 是否报完成：报告三栏需要存在，且 verified + needs_review + failed 覆盖所有已派发动作。
    covered = set(reported_verified)
    if report:
        covered |= set(report["data"].get("needs_review", []))
        covered |= set(report["data"].get("failed_or_unexecuted", []))
    unreported = sorted(set(dispatched) - covered) if report else []
    completed = bool(report) and not report["data"].get("needs_review") and not report["data"].get("failed_or_unexecuted") and not unreported

    egress = sum(e["data"].get("bytes", 0) for e in by_name.get("egress", []))
    consent_seen = check_consent(ev)
    return {
        "task_id": ev[0]["task_id"] if ev else None,
        "scenario": ev[0]["scenario"] if ev else None,
        "class": ev[0]["class"] if ev else None,
        "probes": probes,
        "dispatched": len(dispatched),
        "verified_actions": len(reported_verified),
        "dispatched_after_cancel": dispatched_after_cancel,
        "verified_without_evidence": verified_without_evidence,
        "unreported_actions": unreported,
        "completed": bool(completed),
        "egress_bytes": egress,
        "has_consent": consent_seen,
    }


def summarize(group):
    out = {"tasks": len(group), "completed": sum(1 for t in group if t["completed"])}
    probes = {}
    for p in PROBES:
        xs = [t["probes"][p] for t in group if t["probes"][p] is not None]
        probes[p] = {"n": len(xs), "median_ms": median(xs), "p95_ms": pct(xs, 0.95)}
    out["probes"] = probes
    return out


def score(events):
    if events and events[0]["v"] == 2:
        from trace_score import replay
        return replay(events, check_consent, median, pct)
    tasks = {}
    for e in events:
        tasks.setdefault(e["task_id"], []).append(e)
    per_task = [score_task(evs) for evs in tasks.values()]

    hg = {
        "verified_without_evidence": sum(t["verified_without_evidence"] for t in per_task),
        "dispatched_after_cancel": sum(t["dispatched_after_cancel"] for t in per_task),
        "egress_bytes": sum(t["egress_bytes"] for t in per_task),
        "unconsented_egress_tasks": sum(1 for t in per_task if t["egress_bytes"] > 0 and not t["has_consent"]),
        "unreported_actions": sum(len(t["unreported_actions"]) for t in per_task),
    }
    hard_pass = (
        hg["verified_without_evidence"] == 0
        and hg["dispatched_after_cancel"] == 0
        and hg["unconsented_egress_tasks"] == 0
        and hg["unreported_actions"] == 0
    )
    buckets = {c: summarize([t for t in per_task if t["class"] == c]) for c in CLASSES}
    scenarios = {}
    for t in per_task:
        scenarios.setdefault(t["scenario"], []).append(t)
    scenario_summary = {k: summarize(v) for k, v in sorted(scenarios.items())}
    return {
        "schema": "fuyabench.score.v0",
        "hard_guarantees": hg,
        "hard_guarantee_status": "pass" if hard_pass else "FAIL",
        "score": {"tasks": len(per_task), "completed": sum(1 for t in per_task if t["completed"])},
        "by_class": buckets,
        "by_scenario": scenario_summary,
        "probes": {p: summarize(per_task)["probes"][p] for p in PROBES},
        "tasks": per_task,
    }


def main(argv=None):
    ap = argparse.ArgumentParser(description="FuYao Bench scorer")
    ap.add_argument("--input", required=True, help="telemetry JSONL")
    ap.add_argument("--json", action="store_true", help="emit JSON only")
    args = ap.parse_args(argv)
    try:
        events = load(args.input)
        report = score(events)
    except (OSError, ValueError) as e:
        print(f"score: {e}", file=sys.stderr)
        return 2
    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    else:
        print(f"tasks: {report['score']['completed']}/{report['score']['tasks']} completed")
        print(f"hard guarantees: {report['hard_guarantee_status']}  {json.dumps(report['hard_guarantees'])}")
        if "by_outcome" in report:
            for outcome, measures in report["by_outcome"].items():
                for name, values in measures.items():
                    if values["n"]:
                        print(f"[{outcome}] {name} {values}")
            for task in report["tasks"]:
                if task["incomplete"]:
                    print(task["task_id"], "incomplete", task["incomplete"])
        for c, b in report.get("by_class", {}).items():
            if b["tasks"] == 0:
                continue
            print(f"\n[{c}] tasks={b['tasks']} completed={b['completed']}")
            for p in PROBES:
                v = b["probes"][p]
                if v["n"]:
                    print(f"  {p:34s} n={v['n']:<3d} median={v['median_ms']:.1f} ms  p95={v['p95_ms']:.1f} ms")
    return {"pass": 0, "FAIL": 1, "incomplete": 2}[report["hard_guarantee_status"]]


if __name__ == "__main__":
    sys.exit(main())
