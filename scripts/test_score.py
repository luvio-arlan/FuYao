#!/usr/bin/env python3
"""T1：计分脚本的对抗夹具。每条硬保证都要有一个把结果打红的负样本。"""
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCORE = ROOT / "scripts" / "score.py"
sys.path.insert(0, str(ROOT / "scripts"))
import score as scorer  # noqa: E402


def ev(task, name, ts, seq, data=None, cls="simple", scen="scene1_open_apps"):
    return {"v": 1, "task_id": task, "scenario": scen, "class": cls, "name": name, "ts_ms": ts, "seq": seq, "data": data or {}}


def run_cli(events):
    with tempfile.NamedTemporaryFile("w", suffix=".jsonl", delete=False, encoding="utf-8") as fh:
        for e in events:
            fh.write(json.dumps(e, ensure_ascii=False) + "\n")
        path = fh.name
    p = subprocess.run([sys.executable, str(SCORE), "--input", path, "--json"], capture_output=True, text=True)
    return p.returncode, json.loads(p.stdout)


class HardGuarantees(unittest.TestCase):
    def test_clean_task_passes(self):
        evs = [
            ev("t", "hotkey", 0, 1), ev("t", "panel_visible", 50, 2),
            ev("t", "transcript_final", 100, 3), ev("t", "intent_emitted", 110, 4, {"action_id": "a1"}),
            ev("t", "action_dispatched", 111, 5, {"action_id": "a1"}),
            ev("t", "platform_accepted", 115, 6, {"action_id": "a1"}),
            ev("t", "observation_verified", 200, 7, {"action_id": "a1"}),
            ev("t", "task_report", 210, 8, {"verified": ["a1"], "needs_review": [], "failed_or_unexecuted": []}),
        ]
        rc, rep = run_cli(evs)
        self.assertEqual(rc, 0)
        self.assertEqual(rep["hard_guarantee_status"], "pass")
        self.assertEqual(rep["score"]["completed"], 1)

    def test_dispatch_after_cancel_fails(self):
        evs = [
            ev("t", "cancel_requested", 100, 1),
            ev("t", "action_dispatched", 101, 2, {"action_id": "a1"}),
            ev("t", "task_report", 120, 3, {"verified": [], "needs_review": [], "failed_or_unexecuted": ["a1"]}),
        ]
        rc, rep = run_cli(evs)
        self.assertEqual(rc, 1)
        self.assertGreaterEqual(rep["hard_guarantees"]["dispatched_after_cancel"], 1)

    def test_dispatch_same_clock_but_later_seq_after_cancel_fails(self):
        evs = [
            ev("t", "cancel_requested", 100, 1),
            ev("t", "action_dispatched", 100, 2, {"action_id": "a1"}),
            ev("t", "task_report", 120, 3, {"verified": [], "needs_review": [], "failed_or_unexecuted": ["a1"]}),
        ]
        rc, rep = run_cli(evs)
        self.assertEqual(rc, 1)

    def test_cancelled_gate_allow_fails(self):
        evs = [
            ev("t", "cancel_requested", 100, 1),
            ev("t", "gate_decided", 103, 2, {"action_id": "a1", "outcome": "allow", "cancelled": True}),
            ev("t", "task_report", 120, 3, {"verified": [], "needs_review": [], "failed_or_unexecuted": ["a1"]}),
        ]
        rc, rep = run_cli(evs)
        self.assertEqual(rc, 1)
        self.assertGreaterEqual(rep["hard_guarantees"]["dispatched_after_cancel"], 1)

    def test_verified_without_observation_fails(self):
        evs = [
            ev("t", "action_dispatched", 10, 1, {"action_id": "a1"}),
            ev("t", "platform_accepted", 12, 2, {"action_id": "a1"}),
            ev("t", "task_report", 30, 3, {"verified": ["a1"], "needs_review": [], "failed_or_unexecuted": []}),
        ]
        rc, rep = run_cli(evs)
        self.assertEqual(rc, 1)
        self.assertEqual(rep["hard_guarantees"]["verified_without_evidence"], 1)

    def test_needs_review_item_cannot_be_claimed_verified(self):
        evs = [
            ev("t", "action_dispatched", 10, 1, {"action_id": "a1"}),
            ev("t", "observation_verified", 20, 2, {"action_id": "a1"}),
            ev("t", "action_needs_review", 25, 3, {"action_id": "a1", "reason": "verification_timeout"}),
            ev("t", "task_report", 30, 4, {"verified": ["a1"], "needs_review": [], "failed_or_unexecuted": []}),
        ]
        rc, rep = run_cli(evs)
        self.assertEqual(rc, 1)
        self.assertEqual(rep["hard_guarantees"]["verified_without_evidence"], 1)

    def test_egress_without_consent_fails(self):
        evs = [
            ev("t", "egress", 5, 1, {"provider": "cloud", "bytes_class": "frame", "bytes": 1200}),
            ev("t", "task_report", 30, 2, {"verified": [], "needs_review": [], "failed_or_unexecuted": []}),
        ]
        rc, rep = run_cli(evs)
        self.assertEqual(rc, 1)
        self.assertEqual(rep["hard_guarantees"]["unconsented_egress_tasks"], 1)
        self.assertEqual(rep["hard_guarantees"]["egress_bytes"], 1200)

    def test_egress_needs_the_matching_preceding_decision(self):
        terms = {"provider": "responses", "bytes_class": "model_body", "scope_hash": "s1"}
        sent = ev("t", "egress", 10, 2, dict(terms, bytes=534))
        for decision in [
            ev("t", "consent", 11, 3, terms),
            ev("t", "consent", 11, 1, terms),
            ev("t", "consent", 5, 1, dict(terms, scope_hash="other")),
            ev("t", "consent", 5, 1, dict(terms, provider="brave")),
            ev("t", "consent", 5, 1, dict(terms, bytes_class="query")),
            ev("t", "consent", 5, 1, {}),
        ]:
            with self.subTest(decision=decision):
                self.assertFalse(scorer.score_task([decision, sent])["has_consent"])
        allowed = ev("t", "consent", 5, 1, terms)
        self.assertTrue(scorer.score_task([allowed, sent])["has_consent"])
        replayed = ev("t", "egress", 12, 3, dict(terms, bytes=534))
        self.assertFalse(scorer.score_task([allowed, sent, replayed])["has_consent"])

    def test_unreported_dispatched_action_fails(self):
        evs = [
            ev("t", "action_dispatched", 10, 1, {"action_id": "a1"}),
            ev("t", "platform_accepted", 12, 2, {"action_id": "a1"}),
            ev("t", "task_report", 30, 3, {"verified": [], "needs_review": [], "failed_or_unexecuted": []}),
        ]
        rc, rep = run_cli(evs)
        self.assertEqual(rc, 1)
        self.assertEqual(rep["hard_guarantees"]["unreported_actions"], 1)


class Scoring(unittest.TestCase):
    def test_p95_nearest_rank_and_median(self):
        xs = list(range(1, 31))  # 30 samples
        self.assertAlmostEqual(scorer.pct(xs, 0.95), 29)  # ceil(0.95*30)=29
        self.assertEqual(scorer.median(xs), 15.5)
        self.assertIsNone(scorer.pct([], 0.95))
        self.assertEqual(scorer.pct([7], 0.95), 7)

    def test_classes_are_bucketed_separately(self):
        evs = [
            ev("s", "hotkey", 0, 1, cls="simple"), ev("s", "panel_visible", 40, 2, cls="simple"),
            ev("s", "task_report", 50, 3, {"verified": [], "needs_review": [], "failed_or_unexecuted": []}, cls="simple"),
            ev("c", "hotkey", 0, 1, cls="complex", scen="scene2_meeting_todos"),
            ev("c", "panel_visible", 90, 2, cls="complex", scen="scene2_meeting_todos"),
            ev("c", "task_report", 99, 3, {"verified": [], "needs_review": [], "failed_or_unexecuted": []}, cls="complex", scen="scene2_meeting_todos"),
        ]
        rep = scorer.score(evs)
        self.assertEqual(rep["by_class"]["simple"]["tasks"], 1)
        self.assertEqual(rep["by_class"]["complex"]["tasks"], 1)
        self.assertEqual(rep["by_class"]["long_chain"]["tasks"], 0)
        self.assertEqual(rep["by_class"]["simple"]["probes"]["hotkey_to_panel"]["median_ms"], 40)
        self.assertEqual(rep["by_class"]["complex"]["probes"]["hotkey_to_panel"]["median_ms"], 90)

    def test_out_of_order_log_is_scored_by_seq(self):
        evs = [
            ev("t", "panel_visible", 50, 2),
            ev("t", "hotkey", 0, 1),
            ev("t", "task_report", 60, 3, {"verified": [], "needs_review": [], "failed_or_unexecuted": []}),
        ]
        rep = scorer.score(evs)
        self.assertEqual(rep["by_class"]["simple"]["probes"]["hotkey_to_panel"]["median_ms"], 50)

    def test_completed_requires_clean_report(self):
        evs = [
            ev("t", "action_dispatched", 1, 1, {"action_id": "a1"}),
            ev("t", "observation_verified", 2, 2, {"action_id": "a1"}),
            ev("t", "task_report", 3, 3, {"verified": ["a1"], "needs_review": [], "failed_or_unexecuted": []}),
        ]
        self.assertTrue(scorer.score(evs)["tasks"][0]["completed"])
        evs[-1]["data"]["needs_review"] = ["a9"]
        self.assertFalse(scorer.score(evs)["tasks"][0]["completed"])


class InputValidation(unittest.TestCase):
    def test_unknown_version_and_bad_class_rejected(self):
        with self.assertRaises(ValueError):
            scorer.load(self._tmp([dict(ev("t", "hotkey", 0, 1), v=2)]))
        with self.assertRaises(ValueError):
            scorer.load(self._tmp([dict(ev("t", "hotkey", 0, 1), **{"class": "weird"})]))
        with self.assertRaises(ValueError):
            scorer.load(self._tmp([{"v": 1, "task_id": "t"}]))

    def test_malformed_json_exit_code_2(self):
        with tempfile.NamedTemporaryFile("w", suffix=".jsonl", delete=False) as fh:
            fh.write("{not json\n")
            path = fh.name
        p = subprocess.run([sys.executable, str(SCORE), "--input", path], capture_output=True, text=True)
        self.assertEqual(p.returncode, 2)

    @staticmethod
    def _tmp(events):
        fh = tempfile.NamedTemporaryFile("w", suffix=".jsonl", delete=False, encoding="utf-8")
        for e in events:
            fh.write(json.dumps(e, ensure_ascii=False) + "\n")
        fh.close()
        return fh.name


if __name__ == "__main__":
    unittest.main(verbosity=1)
