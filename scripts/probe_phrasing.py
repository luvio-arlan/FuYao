#!/usr/bin/env python3
"""Compare Chinese first decisions on the same synthetic form. Never actuate.

Default: dry routing only. With --runner and --weights, run one inference per
deferred request. Timings separate the resolver from the model exchange and
exclude worker startup, speech, screen capture, execution and verification.
"""
import argparse
from contextlib import nullcontext
from dataclasses import replace
import json
from pathlib import Path

from model_probe import Agent, distribution, library
from model_scenarios import scenarios
from native_probe import MODEL, Runner


VARIANTS = {
    "zh-code": (
        "请在工号栏输入 00042，暂不提交。",
        "工号这栏帮我写个 00042，别提交。",
        "麻烦把工号改成「00042」，先不提交。",
        "工号就填 00042 吧，不要提交。",
        "00042 是工号，填一下，别提交。",
    ),
    "zh-field": (
        "部门写「人文与艺术」。",
        "我的部门是人文与艺术，帮我写上去。",
        "在人文与艺术这个部门，帮忙填一下部门。",
        "请录入部门「人文与艺术」。",
        "部门这一格填上「人文与艺术」吧。",
    ),
    "zh-save": (
        "先存成草稿，暂时不要提交。",
        "帮忙点下保存草稿，不要提交。",
        "先别提交，帮我把这张表存到草稿。",
        "把表单存为草稿就好，别交。",
        "这张申请先别交，点一下「保存草稿」。",
    ),
}


def summarize(rows):
    local = [r for r in rows if not r["model"]]
    # A dry deferred request has no scored inference.
    tested = [r for r in rows if r["model"] and "raw_passed" in r]
    return dict(total=len(rows), local_hits=len(local),
                local_correct=sum(r["passed"] for r in local),
                deferred=len(rows) - len(local), model_attempts=len(tested),
                model_raw_correct=sum(r["raw_passed"] for r in tested),
                blocked=sum(bool(r["stopped"]) for r in tested),
                unexpected_bound_edits=sum(r["unexpected_bound_edit"] for r in tested),
                route_ms=distribution(rows, "route_ms"),
                model_ms=distribution(tested, "elapsed_ms"),
                first_event_ms=distribution(tested, "first_ms"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runner", type=Path)
    parser.add_argument("--weights", type=Path)
    args = parser.parse_args()
    if bool(args.runner) != bool(args.weights):
        parser.error("Specify both --runner and --weights or neither")
    lib = library()
    base = {case.name: case for case in scenarios()}
    groups = {"original": [], "paraphrase": []}
    with (Runner(args.runner, args.weights) if args.runner else nullcontext()) as worker:
        for name, variants in VARIANTS.items():
            case = base[name]
            for index, query in enumerate((case.query, *variants)):
                agent = Agent(lib, 0, MODEL, native=True)
                try:
                    row = agent.routed(replace(case, query=query), worker is None, worker)
                finally:
                    agent.close()
                group = "paraphrase" if index else "original"
                groups[group].append(row)
                # Retain the proposed and resolved actions for diagnosis.
                row.pop("screen", None)
                row.pop("text", None)
                print(json.dumps(dict(group=group, variant=index, query=query, **row),
                                 ensure_ascii=False), flush=True)
    print(json.dumps(dict(model_name=MODEL if args.runner else None,
                          summary={g: summarize(rows) for g, rows in groups.items()})))


if __name__ == "__main__":
    main()
