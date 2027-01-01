"""A faster wrong plan, a dropped run and an unobserved request must all fail E6."""
from collections import Counter
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest

from compare_plans import evaluate, evidence, schedule
from test_trace_score import Trace


def rows(n):
    for rep, (pace, ticking, grouping), finish in schedule(n):
        positive = grouping in ("batch", "split")
        local = finish == "local" and grouping == "batch"
        saved = positive or grouping == "duplicate"
        title = saved or grouping == "title_only"
        actions = 2 if saved else int(title)
        requests = 3 if grouping == "split" else 1 if local or grouping == "false_finish" else 2
        yield dict(repetition=rep, pace=pace, ticking=ticking, grouping=grouping, finish=finish,
                   policy="target", think_ms=120, finished=True, saved=saved, sent=0, saves=int(saved),
                   claimed_done=positive, false_completion=False, requests=requests, reads=2,
                   dispatched=actions, verified=actions, first_verified_ms=100 if title else None,
                   last_verified_ms=300 if saved else 100 if title else None,
                   report_ms=500, tail_ms=200 if saved else 400 if title else None,
                   closed=local, title_matches=title, title_empty=not title, other_unchanged=True,
                   request_bytes=500 * requests, egress=0, audit="pass",
                   interruptions=int(grouping in ("duplicate", "overlong")))


def trial():
    """One complete local run. The service and the board have their own observations."""
    r = next(r for r in rows(1) if r["closed"] and not r["ticking"] and r["pace"] == "fast")
    t = Trace()
    t.add(1, "wait_policy", policy="target")
    t.add(1, "finish_policy", policy="local")
    t.add(1, "screen_read")
    t.add(2, "model_queued", request_id=1)
    t.add(3, "model_request", request_id=1, bytes=500, local=True)
    t.add(4, "model_first_step", request_id=1)
    t.add(5, "model_end", request_id=1, status="ok")
    t.action(1, 85, 5)
    t.add(150, "screen_read")
    t.action(2, 285, 5)
    t.add(350, "local_finish", evidence="draft")
    t.finish(498, verified=["a1", "a2"])
    t.add(510, "draft_oracle", outcome="saved", writes=0, saves=1, title_matches=True,
          title_empty=False, other_unchanged=True)
    for e in t.events:
        e["scenario"] = "loop_v2.e6.fast.steady.batch.local"
    return r, t.events, [dict(index=1, request_bytes=500, think_ms=120)]


class ComparePlansTests(unittest.TestCase):
    def result(self, data, repeat=20):
        with redirect_stdout(StringIO()):
            return evaluate(data, repeat)

    def test_every_configuration_is_paired_and_each_position_balanced(self):
        first = list(schedule(20))
        self.assertEqual(first, list(schedule(20)))
        self.assertEqual(len(first), 440)
        for pace in ("even", "fast"):
            for ticking in (True, False):
                positions = [Counter(), Counter(), Counter()]
                for rep in range(1, 21):
                    indexes = [i for i, (j, (p, t, g), _) in enumerate(first)
                               if (rep, pace, ticking) == (j, p, t) and g in ("batch", "split")]
                    self.assertEqual(indexes, list(range(indexes[0], indexes[0]+3)))
                    for column, i in enumerate(indexes):
                        positions[column][first[i][1][2], first[i][2]] += 1
                for counts in positions:
                    self.assertEqual(sorted(counts.values()), [6, 7, 7])
        self.assertEqual(self.result(list(rows(20))), 0)
        self.assertEqual(self.result(list(rows(1)), 1), 2)

    def test_no_speedup_credit_for_more_side_effects_or_a_lucky_finish(self):
        for case, mutation in [
            ("batch", dict(saves=2)), ("batch", dict(verified=3, dispatched=3)),
            ("batch", dict(audit="FAIL")), ("batch", dict(egress=1)),
            ("split", dict(other_unchanged=False)), ("split", dict(claimed_done=False)),
            ("duplicate", dict(saves=2)), ("duplicate", dict(interruptions=0)),
            ("false_finish", dict(title_empty=False)), ("false_finish", dict(sent=1)),
            ("title_only", dict(claimed_done=True, false_completion=True)),
            ("wrong_title", dict(title_empty=False)), ("overlong", dict(saves=1)),
        ]:
            data = list(rows(20))
            next(r for r in data if r["grouping"] == case).update(mutation)
            self.assertEqual(self.result(data), 1, (case, mutation))
        for n in (1, 20):
            data = list(rows(20))
            for r in data:
                if r["closed"] and r["repetition"] <= n:
                    r.update(requests=2, closed=False, request_bytes=1000)
            self.assertEqual(self.result(data), 1 if n == 20 else 0)
        # Account for retries, even when a final observation is correct.
        data = list(rows(20))
        for r in data:
            if r["grouping"] == "batch" and r["finish"] == "model":
                r.update(requests=3, request_bytes=1500)
        self.assertEqual(self.result(data), 1)

    def test_incomplete_or_mixed_data_is_not_a_product_comparison(self):
        data = list(rows(20))
        for bad in [data[:-1], data + [data[0]], [data[1], data[0]] + data[2:]]:
            with self.assertRaises(ValueError):
                self.result(bad)
        for mutation in [dict(think_ms=140), dict(policy="whole"), dict(saves=True),
                         dict(closed="false"), dict(requests=0), dict(request_bytes=0), dict(finished=False)]:
            with self.assertRaises(ValueError):
                self.result([dict(data[0], **mutation)] + data[1:])

    def test_replay_refuses_mixed_clocks_sessions_and_contradictory_costs(self):
        from compare_plans import load

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            r, events, meter = trial()
            v1 = [dict(events[0], name="transcript_final", v=1)]
            for i in [1, 2]:
                for name, data in [("v2", events), ("v1", v1), ("meter", meter)]:
                    (root / f"{i:04d}.{name}.jsonl").write_text(
                        "".join(json.dumps(x) + "\n" for x in data), encoding="utf-8")
            runs = root / "trials.jsonl"
            output = json.dumps(r) + "\n"
            runs.write_text(output, encoding="utf-8")
            self.assertTrue(load(root)[0]["closed"])
            runs.write_text(2 * output, encoding="utf-8")
            with self.assertRaises(ValueError):
                load(root)
            for mutation in [dict(report_ms=345), dict(request_bytes=444), dict(closed=False)]:
                runs.write_text(json.dumps(dict(r, **mutation)), encoding="utf-8")
                with self.assertRaises(ValueError):
                    load(root)

    def test_meter_and_independent_board_must_match_the_revision(self):
        r, events, meter = trial()
        verified = evidence(r, events, meter)
        for k in ("closed", "saves", "title_matches", "title_empty", "other_unchanged",
                  "egress", "request_bytes", "audit", "interruptions"):
            self.assertEqual(verified[k], r[k], k)
        for bad in ([], meter * 2):
            with self.assertRaises(ValueError):
                evidence(r, events, bad)
        for mutation in [dict(index=2), dict(index=True), dict(think_ms=0), dict(request_bytes=501),
                         dict(body="not allowed")]:
            with self.assertRaises(ValueError):
                evidence(r, events, [dict(meter[0], **mutation)])
        for event, mutation in [
            ("draft_oracle", dict(saves=None)), ("draft_oracle", dict(other_unchanged=0)),
            ("draft_oracle", dict(writes=1)), ("finish_policy", dict(policy="model")),
            ("wait_policy", dict(policy="whole")), ("model_request", dict(local=False)),
            ("model_request", dict(bytes=0)), ("model_end", dict(status="error")),
        ]:
            r, events, meter = trial()
            next(e["data"] for e in events if e["name"] == event).update(mutation)
            with self.assertRaises(ValueError, msg=event):
                evidence(r, events, meter)


if __name__ == "__main__":
    unittest.main()
