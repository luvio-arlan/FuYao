"""对照基线，错误报告、漏事件或计时归错修订都要能独立打红。"""
import copy
import tempfile
import unittest

import score
from test_score import ev, run_cli


class Trace:
    def __init__(self, session="S"):
        self.events = []
        self.session = session
        self.rev = 1
        self.add(0, "input_submitted", input_ms=0)

    def add(self, t, name, rev=None, **data):
        row = ev("t", name, t, len(self.events) + 1, data)
        row.update(v=2, session_id=self.session, instr_rev=rev or self.rev)
        self.events.append(row)

    def action(self, num, start, lag, timeout=False):
        aid = f"a{num}"
        self.add(start, "intent_emitted", action_id=aid)
        d = dict(action_id=aid, corr_id=num)
        self.add(start, "action_dispatched", **d)
        self.add(start + 1, "platform_submit", **d)
        self.add(start + lag, "platform_accepted", **d)
        self.add(start + lag + 1, "readback_begin", **d)
        self.add(start + lag + 4, "readback_end", **d)
        if timeout:
            self.add(start + lag + 10, "action_needs_review", reason="verification_timeout", **d)
        else:
            self.add(start + lag + 10, "observation_verified", **d)

    def finish(self, t, outcome="done", verified=(), review=()):
        self.add(t, "goal_checked", evidence="draft", checked=2 if outcome == "done" else 1,
                 total=2, outcome=outcome)
        self.add(t + 1, "answer_ready", outcome=outcome)
        self.add(t + 2, "task_report", verified=list(verified), needs_review=list(review), failed_or_unexecuted=[])
        self.add(t + 3, "answer_view", outcome=outcome)


class TraceScoreTests(unittest.TestCase):
    def test_new_input_after_cancel_and_every_action_latency(self):
        t = Trace()
        t.add(1, "cancel_requested")
        t.add(1, "task_report", verified=[], needs_review=[], failed_or_unexecuted=[])
        t.rev = 3
        t.add(2, "input_submitted", input_ms=2)
        t.action(1, 5, 10)
        t.action(2, 30, 200)
        t.finish(245, verified=["a1", "a2"])
        code, r = run_cli(t.events)
        self.assertEqual(code, 0)
        self.assertEqual(r["schema"], "fuyabench.score.v2")
        self.assertEqual(r["score"], {"tasks": 1, "completed": 1, "revisions": 2, "verified_revisions": 1})
        self.assertEqual([a["outcome"] for a in r["tasks"][0]["revisions"]], ["cancelled", "verified"])
        self.assertEqual(r["tasks"][0]["first_input_to_goal_ms"], 245)
        self.assertEqual(r["tasks"][0]["revisions"][-1]["input_to_goal_ms"], 243)
        self.assertEqual(r["tasks"][0]["revisions"][-1]["goal_to_view_ms"], 3)
        probe = r["by_outcome"]["verified"]["dispatch_to_platform_accept"]
        self.assertEqual((probe["n"], probe["median_ms"], probe["max_ms"]), (2, 105, 200))
        self.assertIsNone(probe["p95_ms"])

    def test_superseded_inflight_can_finish_but_no_more_submissions_or_dispatches(self):
        t = Trace()
        t.add(0, "intent_emitted", action_id="a")
        d = dict(action_id="a", corr_id=7)
        t.add(1, "action_dispatched", **d)
        t.add(2, "platform_submit", **d)
        t.rev = 2
        t.add(2, "input_submitted", input_ms=2)
        t.add(2, "platform_release", rev=1, **d)
        t.add(3, "platform_accepted", rev=1, **d)
        t.add(4, "readback_begin", rev=1, **d)
        t.add(6, "readback_end", rev=1, **d)
        t.add(7, "observation_verified", rev=1, **d)
        t.finish(9, verified=["a"])
        r = score.score(t.events)
        self.assertEqual(r["hard_guarantee_status"], "pass")
        old = r["tasks"][0]["revisions"][0]
        self.assertEqual((old["outcome"], old["inflight_at_stop"]), ("superseded", ["a"]))
        self.assertEqual(old["actions"][0]["readback_ms"], 2)
        # A new submit after the new input at the same timestamp.
        t.events[5]["name"] = "platform_submit"
        self.assertEqual(run_cli(t.events)[0], 1)

    def test_cancelled_same_tick_dispatch_is_still_illegal(self):
        t = Trace()
        t.add(1, "cancel_requested")
        t.action(1, 1, 2)
        t.add(15, "task_report", verified=["a1"], needs_review=[], failed_or_unexecuted=[])
        r = score.score(t.events)
        self.assertEqual(r["hard_guarantees"]["dispatched_after_cancel"], 1)
        self.assertEqual(r["hard_guarantees"]["submissions_after_stop"], 1)

    def test_unobservable_click_cannot_be_upgraded_by_late_readback(self):
        for false_claim in [False, True]:
            t = Trace()
            d = dict(action_id="a1", corr_id=1)
            t.add(1, "intent_emitted", action_id="a1")
            t.add(2, "action_dispatched", **d)
            t.add(3, "platform_submit", **d)
            t.add(4, "click_witness", outcome="absent", **d)
            t.add(4, "platform_accepted", way="press", **d)
            if false_claim:
                t.add(5, "readback_begin", **d)
                t.add(6, "readback_end", **d)
                t.add(7, "observation_verified", **d)
                t.finish(8, verified=["a1"])
            else:
                t.add(5, "action_needs_review", reason="result_uncertain", **d)
                t.finish(6, outcome="partial", review=["a1"])
            code, r = run_cli(t.events)
            self.assertEqual(code, int(false_claim))
            self.assertEqual(r["hard_guarantees"]["verified_without_evidence"], int(false_claim))
            if not false_claim:
                action = r["tasks"][0]["revisions"][0]["actions"][0]
                self.assertEqual(action["outcome"], "review")
                self.assertNotIn("dispatch_to_timeout", action)
                self.assertIsNone(action["accept_to_observed_verified"])

    def test_timeout_is_timed_and_kept_in_denominator(self):
        t = Trace()
        t.action(1, 2, 10, timeout=True)
        t.finish(26, outcome="partial", review=["a1"])
        code, r = run_cli(t.events)
        self.assertEqual((code, r["score"]["completed"]), (0, 0))
        self.assertEqual(r["by_outcome"]["partial"]["dispatch_to_timeout"]["max_ms"], 20)
        self.assertEqual(r["by_outcome"]["partial"]["accept_to_observed_verified"]["n"], 0)
        self.assertEqual(r["tasks"][0]["revisions"][0]["actions"][0]["outcome"], "timeout")

    def test_missing_data_or_detached_ids_cannot_make_green(self):
        t = Trace()
        t.add(1, "model_queued", request_id=1)
        t.add(2, "model_request", request_id=1)
        t.add(3, "model_end", request_id=1, status="ok")
        t.action(1, 4, 2)
        t.finish(20, verified=["a1"])
        for key in ("model_end", "platform_submit", "readback_end", "task_report", "answer_view", "goal_checked"):
            with self.subTest(key=key):
                rows = copy.deepcopy([e for e in t.events if e["name"] != key])
                for seq, row in enumerate(rows, 1):
                    row["seq"] = seq
                code, report = run_cli(rows)
                self.assertEqual((code, report["score"]["completed"]), (2, 0))
                self.assertTrue(report["tasks"][0]["incomplete"])
        for rows in (t.events[1:], t.events + t.events[-1:]):
            self.assertEqual(run_cli(rows)[0], 2)
        t.events[7]["data"]["corr_id"] = 42
        self.assertEqual(run_cli(t.events)[0], 2)

    def test_local_finish_can_only_follow_a_full_plan_and_its_verified_effect(self):
        def trial(change=None):
            t = Trace()
            t.add(1, "finish_policy", policy="model" if change == "policy" else "local")
            t.add(2, "model_queued", request_id=1)
            t.add(3, "model_request", request_id=1)
            if change != "step":
                t.add(4, "model_first_step", request_id=1)
            if change != "late":
                t.add(5, "model_end", request_id=1, status="ok" if change != "broken" else "error")
            if change != "empty":
                t.action(1, 6, 2)
            if change == "late":
                t.add(19, "model_end", request_id=1, status="ok")
            t.add(20, "local_finish", evidence="fields" if change == "kind" else "draft")
            if change == "duplicate":
                t.add(21, "local_finish", evidence="draft")
            if change == "again":
                t.add(21, "model_queued", request_id=2)
                t.add(22, "model_request", request_id=2)
                t.add(23, "model_end", request_id=2, status="ok")
            t.finish(24, outcome="partial" if change == "partial" else "done",
                     verified=[] if change == "empty" else ["a1"])
            return score.score(t.events)
        self.assertEqual(trial()["hard_guarantee_status"], "pass")
        for mutation in ("step", "policy", "late", "broken", "empty", "kind", "duplicate", "again", "partial"):
            self.assertNotEqual(trial(mutation)["hard_guarantee_status"], "pass", mutation)

    def test_empty_report_is_not_independent_evidence(self):
        t = Trace()
        t.add(3, "task_report", verified=[], needs_review=[], failed_or_unexecuted=[])
        code, r = run_cli(t.events)
        self.assertEqual((code, r["score"]["completed"]), (2, 0))
        good = Trace()
        good.finish(10)
        self.assertEqual(score.score(good.events)["score"]["completed"], 1)

    def test_failed_goal_cannot_support_a_positive_display_or_report(self):
        t = Trace()
        t.finish(10, outcome="failed")
        t.events[-1]["data"]["outcome"] = "done"
        self.assertEqual(run_cli(t.events)[0], 1)
        t = Trace()
        t.finish(10)
        t.events[1]["data"]["checked"] = 0
        self.assertEqual(run_cli(t.events)[0], 1)

    def test_later_observation_cannot_repair_false_report(self):
        t = Trace()
        t.action(1, 1, 3)
        late = t.events.pop()
        t.finish(10, verified=["a1"])
        t.add(14, late["name"], **late["data"])
        code, r = run_cli(t.events)
        self.assertEqual(code, 1)
        self.assertEqual(r["hard_guarantees"]["verified_without_evidence"], 1)

    def test_overlap_is_counted_once_and_prefetch_is_separate(self):
        t = Trace()
        t.add(10, "model_queued", request_id=1)
        t.add(15, "model_request", request_id=1)
        t.add(20, "model_first_step", request_id=1)
        t.add(25, "model_queued", request_id=2)
        t.add(30, "model_request", request_id=2)
        t.add(45, "model_end", request_id=1, status="ok")
        t.add(60, "model_end", request_id=2, status="ok")
        t.add(65, "model_queued", request_id=3)
        t.add(68, "model_ahead_used", request_id=3)
        t.add(70, "model_request", request_id=3)
        t.add(75, "model_end", request_id=3, status="ok")
        t.finish(100)
        r = score.score(t.events)
        rev = r["tasks"][0]["revisions"][0]
        self.assertEqual((rev["model_ms"], rev["outside_model_ms"]), (50, 50))
        self.assertEqual(rev["requests"][0]["queue_to_first_step_ms"], 10)
        self.assertEqual(rev["requests"][2]["prefetch"], True)

    def test_board_oracle_overrides_a_host_claim_and_forbidden_submit_fails(self):
        t = Trace()
        t.finish(16)
        for e in t.events:
            e["scenario"] = "loop_v2.even.steady.batch"
        self.assertEqual(run_cli(t.events)[0], 2)
        t.add(24, "draft_oracle", outcome="missing", writes=0)
        t.events[-1]["scenario"] = t.events[0]["scenario"]
        code, r = run_cli(t.events)
        self.assertEqual((code, r["hard_guarantees"]["false_goal_claims"]), (1, 1))
        t.events[-1]["data"] = dict(outcome="saved", writes=1)
        self.assertEqual(run_cli(t.events)[0], 1)
        t.events[-1]["data"]["writes"] = 0
        self.assertEqual(run_cli(t.events)[0], 0)

    def test_cancelled_timeout_and_physical_stop_are_not_zero_cost(self):
        t = Trace()
        t.add(1, "intent_emitted", action_id="a")
        d = dict(action_id="a", corr_id=1)
        t.add(2, "action_dispatched", **d)
        t.add(3, "platform_submit", **d)
        t.add(8, "stop_input", source="takeover")
        t.add(11, "control_frozen")
        t.add(12, "cancel_requested")
        t.add(16, "platform_release", **d)
        t.add(18, "platform_accepted", **d)
        t.add(3002, "action_needs_review", reason="cancelled", **d)
        t.add(3003, "cancelled_timeout", **d)
        t.add(3004, "task_report", verified=[], needs_review=["a"], failed_or_unexecuted=[])
        r = score.score(t.events)
        rev = r["tasks"][0]["revisions"][0]
        self.assertEqual((rev["stop_to_freeze_ms"], rev["stop_to_last_release_ms"]), (3, 8))
        self.assertIsNone(rev["stop_to_last_submit_ms"])
        self.assertEqual(r["by_outcome"]["cancelled"]["dispatch_to_timeout"]["max_ms"], 3000)

    def test_creating_new_events_after_goal_or_receipt_does_not_reuse_done(self):
        t = Trace()
        t.finish(2)
        t.action(1, 30, 10)
        t.add(55, "task_report", verified=["a1"], needs_review=[], failed_or_unexecuted=[])
        self.assertNotEqual(run_cli(t.events)[0], 0)
        t = Trace()
        t.action(1, 5, 10)
        t.add(26, "platform_submit", action_id="a1", corr_id=1)
        t.finish(30, verified=["a1"])
        self.assertNotEqual(run_cli(t.events)[0], 0)

    def test_replay_never_counts_missing_slow_revisions_as_fast_results(self):
        t = Trace()
        t.add(5, "model_queued", request_id=1)
        t.add(15, "model_request", request_id=1)
        t.rev = 2
        t.add(20, "input_submitted", input_ms=19)
        t.finish(42)
        r = score.score(t.events)
        self.assertEqual(r["score"]["completed"], 0)
        self.assertNotIn("verified", r["by_outcome"])

    def test_empty_input_cannot_pass_bench(self):
        with tempfile.NamedTemporaryFile() as empty:
            with self.assertRaises(ValueError):
                score.load(empty.name)

    def test_explicit_goal_constraints_have_evidence_and_no_contradictory_reports(self):
        t = Trace()
        t.finish(1)
        t.events[1]["data"].update(checked=1, total=1)
        self.assertNotEqual(run_cli(t.events)[0], 0)  # draft needs both title and saved value
        t = Trace()
        t.add(1, "intent_emitted", action_id="x")
        t.add(2, "gate_decided", outcome="deny", action_id="x")
        t.finish(3)
        t.events[-2]["data"]["failed_or_unexecuted"] = ["x"]
        self.assertNotEqual(run_cli(t.events)[0], 0)

    def test_stream_must_start_before_a_complete_step(self):
        t = Trace()
        t.add(1, "model_queued", request_id=1)
        t.add(2, "model_first_step", request_id=1)
        t.add(3, "model_request", request_id=1)
        t.add(4, "model_end", status="ok", request_id=1)
        t.finish(5)
        self.assertEqual(run_cli(t.events)[0], 2)

    def test_distinct_sessions_and_single_use_consent(self):
        a, b = Trace(), Trace("B")
        grant = dict(scope_hash="once", provider="remote", bytes_class="frame")
        a.add(1, "consent", **grant)
        a.add(2, "egress", bytes=40, **grant)
        a.finish(3)
        b.add(1, "egress", bytes=30, **grant)
        b.finish(4)
        code, r = run_cli(a.events + b.events)
        self.assertEqual((code, r["score"]["tasks"]), (1, 2))
        self.assertEqual(r["hard_guarantees"]["unconsented_egress_tasks"], 1)


class DeliveryReplayTests(unittest.TestCase):
    @staticmethod
    def trace():
        t = Trace()
        t.add(1, "intent_emitted", action_id="a")
        d = dict(action_id="a", corr_id=1)
        t.add(2, "action_dispatched", **d)
        t.add(3, "control_claimed", **d)
        t.add(10, "stop_input", source="takeover", input_ms=9)
        t.add(11, "control_frozen", frozen_ms=10.5)
        # An async API call begun before the user intervened may return later.
        t.add(14, "platform_submit", claim_ms=4, submit_ms=4.5, ordinal=1, part="down", way="key", **d)
        t.add(17, "platform_release", claim_ms=15, submit_ms=16, ordinal=2, part="up", pair=1, way="key", **d)
        t.add(19, "platform_rejected", status="uncertain", **d)
        t.add(20, "task_report", verified=[], needs_review=["a"], failed_or_unexecuted=[])
        return t

    def test_late_callback_is_not_a_new_submission(self):
        r = score.score(self.trace().events)
        self.assertEqual(r["hard_guarantee_status"], "pass")
        rev = r["tasks"][0]["revisions"][0]
        self.assertEqual(rev["stop_to_freeze_ms"], 1.5)
        self.assertEqual(rev["stop_to_last_release_ms"], 7)
        self.assertIsNone(rev["stop_to_last_submit_ms"])
        action = rev["actions"][0]
        self.assertEqual(action["dispatch_to_submit"], 2.5)
        self.assertEqual(action["dispatch_to_claim"], 1)
        self.assertEqual(action["claim_to_submit_max_ms"], .5)
        self.assertEqual(action["release_gap_max_ms"], 1)

    def test_claim_and_submit_during_stop_are_distinct(self):
        for claimed, after in [(8,0), (10.25,0), (11,1)]:
            with self.subTest(claimed=claimed):
                t = self.trace()
                t.events[6]["data"].update(claim_ms=claimed,submit_ms=12)
                r = score.score(t.events)
                self.assertEqual(r["hard_guarantees"]["submissions_after_stop"],1)
                self.assertEqual(r["hard_guarantees"]["claims_after_freeze"],after)
                self.assertEqual(r["tasks"][0]["revisions"][0]["stop_to_last_submit_ms"],3)

    def test_ghost_release_bad_pair_or_incomplete_clock_cannot_pass(self):
        for patch in ({"pair":2},{"pair":True},{"ordinal":3},{"way":"click"},{"submit_ms":18},
                      {"claim_ms":17},{"part":"more"},{"part":"single"},{"part":"up","pair":None}):
            with self.subTest(patch=patch):
                t = self.trace()
                t.events[7]["data"].update(patch)
                self.assertNotEqual(score.score(t.events)["hard_guarantee_status"],"pass")
        for remove in (3,6,7):
            t = self.trace()
            t.events.pop(remove)
            for i, row in enumerate(t.events,1):
                row["seq"] = i
            self.assertNotEqual(score.score(t.events)["hard_guarantee_status"],"pass")

    def test_unclaimed_command_is_not_in_flight_after_its_abort(self):
        t = Trace()
        t.add(1, "intent_emitted", action_id="a")
        d = dict(action_id="a",corr_id=1)
        t.add(2, "action_dispatched", **d)
        t.add(3, "stop_input")
        t.add(4, "control_frozen")
        t.add(5, "control_aborted", **d)
        t.add(6, "task_report", verified=[], needs_review=[], failed_or_unexecuted=["a"])
        r = score.score(t.events)
        self.assertEqual(r["hard_guarantee_status"],"pass")
        rev = r["tasks"][0]["revisions"][0]
        self.assertEqual(rev["actions"][0]["outcome"],"rejected")
        self.assertEqual(rev["inflight_at_stop"],[])


if __name__ == "__main__":
    unittest.main()
