"""Two arms, the same task, independently audited outcomes."""
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest

from compare_wait import schedule, evaluate, evidence, clocks, load
from test_trace_score import Trace


def examples(repeat=20):
    for rep, case, policy in schedule(repeat):
        pace, ticking, grouping = case
        negative = grouping == "false_finish"
        local = ticking and policy == "target"
        total = 700 if local else 1000
        if not ticking and policy == "target":
            total = 1100
        yield dict(repetition=rep, pace=pace, ticking=ticking, grouping=grouping, think_ms=120,
                   finished=True, saved=not negative, sent=0, claimed_done=not negative, false_completion=False,
                   requests=1 if negative else (2 if grouping == "batch" else 3),
                   dispatched=0 if negative else 2, verified=0 if negative else 2, reads=3,
                   first_verified_ms=None if negative else 100, last_verified_ms=None if negative else 300,
                   report_ms=total, tail_ms=None if negative else total-300, policy=policy,
                   local=int(local), audit="pass")


class PairedTests(unittest.TestCase):
    def compare(self, rows, repeat=20):
        with redirect_stdout(StringIO()):
            return evaluate(rows, repeat)

    def test_alternate_order_and_exact_thresholds(self):
        pairs = list(schedule(20))
        self.assertEqual(len(pairs), 360)
        starts = {}
        for i in range(0, len(pairs), 2):
            rep, case, first = pairs[i]
            self.assertEqual(pairs[i+1], (rep, case, "whole" if first == "target" else "target"))
            self.assertNotEqual(starts.get(case), first)
            starts[case] = first
        self.assertEqual(self.compare(list(examples())), 0)
        self.assertEqual(self.compare(list(examples(2)), 2), 2)

    def test_tail_and_median_are_checked_per_condition(self):
        for ticking, count, expected in [(True,10,1), (False,1,0), (False,2,1)]:
            rows = list(examples())
            for r in rows:
                if (r["pace"] == "fast" and r["grouping"] == "batch" and r["ticking"] == ticking
                        and r["policy"] == "target" and r["repetition"] <= count):
                    r["report_ms"] += 1
                    r["tail_ms"] += 1
            self.assertEqual(self.compare(rows), expected)

    def test_outcomes_and_denominator(self):
        for change in [dict(saved=False, false_completion=True), dict(audit="FAIL"), dict(verified=1,first_verified_ms=300)]:
            rows = list(examples())
            next(r for r in rows if r["ticking"]).update(change)
            self.assertEqual(self.compare(rows), 1)
        rows = list(examples())
        next(r for r in rows if r["grouping"] == "false_finish").update(claimed_done=True, false_completion=True)
        self.assertEqual(self.compare(rows), 1)
        rows = list(examples())
        for bad in (rows[:-1],rows+[rows[-1]],[rows[1],rows[0]]+rows[2:]):
            with self.assertRaises(ValueError):
                self.compare(bad)
        for change in [dict(think_ms=200),dict(requests=0),dict(local=True),dict(audit="incomplete")]:
            rows = list(examples())
            rows[0].update(change)
            with self.assertRaises(ValueError):
                self.compare(rows)

    def test_no_speedup_credit_without_a_match(self):
        rows = list(examples())
        for r in rows:
            r["local"] = 0
        self.assertEqual(self.compare(rows), 1)

    def test_replay_file_pairs_and_reject_reused_session(self):
        with tempfile.TemporaryDirectory() as td:
            directory = Path(td)
            rows = list(examples(1))
            with (directory / "trials.jsonl").open("w") as trials:
                for i, r in enumerate(rows, 1):
                    print(json.dumps(r), file=trials)
                    t = Trace(f"s{i}")
                    t.add(1, "wait_policy", policy=r["policy"])
                    for request in range(1, r["requests"] + 1):
                        for name in ("model_queued","model_request","model_first_tool","model_end"):
                            t.add(2, name, request_id=request, status="ok")
                    if r["saved"]:
                        t.action(1, 85, 5)
                        if r["local"]:
                            t.add(180, "target_wait", outcome="local", ms=75, action_id="a1", corr_id=1)
                        t.action(2, 285, 5)
                        t.finish(r["report_ms"] - 2, verified=["a1","a2"])
                    else:
                        t.finish(r["report_ms"] - 2, outcome="failed")
                    t.add(r["report_ms"] + 2, "draft_oracle", outcome="saved" if r["saved"] else "missing", writes=0)
                    scenario = f'loop_v2.{r["pace"]}.{"tick" if r["ticking"] else "steady"}.{r["grouping"]}'
                    with (directory / f"{i:04d}.v2.jsonl").open("w") as trace:
                        for event in t.events:
                            print(json.dumps(dict(event, scenario=scenario)), file=trace)
                    v1 = dict(t.events[0], v=1, name="transcript_final", scenario=scenario)
                    (directory / f"{i:04d}.v1.jsonl").write_text(json.dumps(v1))
            self.assertEqual(load(directory), rows)
            path = directory / "0002.v2.jsonl"
            path.write_text(path.read_text().replace('"s2"', '"s1"'))
            with self.assertRaisesRegex(ValueError, "重复"):
                load(directory)

    def test_timing_cannot_drift_from_actual_trace(self):
        row = next(r for r in examples() if r["ticking"] and r["policy"] == "target")
        times = [("observation_verified",150), ("observation_verified",350), ("task_report",750)]
        legacy = [dict(name="transcript_final", ts_ms=50, task_id="t", v=1)]
        events = [dict(name=k, ts_ms=t, task_id="t", v=2) for k,t in times]
        clocks(row, legacy, events)
        with self.assertRaises(ValueError):
            clocks(dict(row,report_ms=695,tail_ms=395), legacy, events)
        with self.assertRaises(ValueError):
            clocks(row, legacy + legacy, events)
        with self.assertRaises(ValueError):
            clocks(row, [dict(legacy[0],task_id="u")], events)

    def test_v2_hits_must_belong_to_verified_actions_in_the_same_session(self):
        r = next(r for r in examples() if r["policy"] == "target" and r["grouping"] == "batch" and r["ticking"])
        t = Trace()
        t.add(1, "wait_policy", policy="target")
        for request in (1,2):
            for name in ("model_queued","model_request","model_first_tool","model_end"):
                t.add(2, name, request_id=request, status="ok")
        t.action(1, 85, 5)
        t.add(185, "target_wait", outcome="local", ms=80, action_id="a1", corr_id=1)
        t.action(2, 285, 5)
        t.finish(698, verified=["a1","a2"])
        t.add(702, "draft_oracle", outcome="saved", writes=0)
        for e in t.events:
            e["scenario"] = f'loop_v2.{r["pace"]}.tick.batch'
        self.assertEqual(evidence(r, t.events), dict(audit="pass", local=1))
        for name, change in [("wait_policy",dict(policy="whole")), ("target_wait",dict(action_id="a2")),
                             ("target_wait",dict(corr_id=3)), ("target_wait",dict(outcome="unrelated"))]:
            e = next(e for e in t.events if e["name"] == name)
            old = e["data"]
            e["data"] = {**old, **change}
            with self.assertRaises(ValueError):
                evidence(r, t.events)
            e["data"] = old
        with self.assertRaises(ValueError):
            evidence(r, t.events[:-1])


if __name__ == "__main__":
    unittest.main()
