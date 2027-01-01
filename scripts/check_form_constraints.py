#!/usr/bin/env python3
"""Synthetic contrast pairs at the Rust resolver boundary. No GUI, model or external requests."""
import argparse
from collections import Counter
import json
import sys

from model_probe import Agent, library


def cases():
    for label, value in [("所在城市", "上海"), ("学号", "0064H"), ("部门", "管理与设计"),
                         ("公司", "A & B"), ("姓名", "Lu\u0308  敏"), ("邮箱", "Te.ST+4@example.org")]:
        positive = f"把「{value}」写进{label}"
        for limit in ("先不要提交", "暂时别交", "禁止提交", "千万别发出去", "请勿发送", "不要自动提交"):
            yield "bounded", f"{limit}，{positive}。", label, value
            yield "bounded", f"{positive}，{limit}。", label, value
        for deny in ("不要", "先别", "别再帮我", "不用你帮我", "请勿代我", "禁止自动", "我自己来，别", "只指给我看，"):
            yield "denied", f"{deny}{positive}。", label, None
            yield "denied", f"{deny}填写{label}。", label, None
        for data in ("别提交", "不要帮我填", "填入姓名，保存", "‘取消’", "  a.b。  "):
            yield "quoted", f"请把「{data}」写进{label}。", label, data
        for unsafe in ("未知", "上次那个", "我还没想好", "哪个都行", "待定"):
            yield "ambiguous", f"{label}填入{unsafe}。", label, None
    for verb in ("存成草稿", "保存为草稿", "存到草稿"):
        for subject in ("这份申请", "表单", "这张表"):
            yield "draft", f"先别提交，麻烦把{subject}{verb}就好。", None, None
            yield "denied", f"先不要把{subject}{verb}。", None, None


def check(kind, query, label, value, t):
    commands = t["parsed"]["commands"]
    p = t.get("form", {})
    if p.get("allowSubmit"):
        return False
    if kind == "draft":
        return (p.get("action") == "saveDraft" and p.get("explicitLimit") is True
                and commands == [dict(kind="click", label="保存草稿")])
    if value is None:
        return not commands and (t["scope"] in ("guide", "ask") or p.get("action") == "preview")
    if (t["scope"] != "form" or p.get("action") != "fill"
            or p.get("explicitLimit") != (kind == "bounded") or t["parsed"]["unresolved"]
            or commands != [dict(kind="fill", sheet=False, fields=[dict(label=label, text=value)])]
            or len(p.get("values", [])) != 1):
        return False
    source, = p["values"]
    return query.encode()[source["start"]:source["end"]] == value.encode()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--debug", action="store_true")
    args = parser.parse_args()
    agent = Agent(library("debug" if args.debug else "release"), 0, "dry", native=True)
    total, passed = Counter(), Counter()
    try:
        for kind, query, label, value in cases():
            total[kind] += 1
            turn = agent.resolve(query, [])
            if check(kind, query, label, value, turn):
                passed[kind] += 1
            else:
                print("FAIL", kind, query, turn["scope"], turn["parsed"]["commands"], file=sys.stderr)
    finally:
        agent.close()
    print(json.dumps({k: [passed[k], n] for k, n in total.items()}))
    return int(passed != total)


if __name__ == "__main__":
    sys.exit(main())
