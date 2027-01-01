"""Check that timing and the independent app state stay separate."""
import unittest

from probe_loop import measure


def event(name, t, **data):
    return dict(name=name, ts_ms=t, data=data)


def run_log():
    return [event("transcript_final", 20), event("model_request", 25),
            event("action_dispatched", 140, action_id="a"),
            event("observation_verified", 200, action_id="a"),
            event("action_dispatched", 215, action_id="b"),
            event("observation_verified", 440, action_id="b"),
            event("screen_read", 460), event("screen_read", 500),
            event("model_request", 540), event("task_report", 690)]


class LoopProbeTests(unittest.TestCase):
    def test_fast_first_action_does_not_hide_second_action_or_final_wait(self):
        row = measure(run_log(), "answer: done ok\ndraftcheck saved=true sent=0 ticking=true")
        self.assertTrue(row["saved"])
        self.assertEqual(row["first_verified_ms"], 180)
        self.assertEqual(row["last_verified_ms"], 420)
        self.assertEqual(row["report_ms"], 670)
        self.assertEqual(row["tail_ms"], 250)
        self.assertEqual(row["reads"], 2)
        self.assertEqual(row["requests"], 2)

    def test_empty_report_and_model_success_do_not_prove_save(self):
        events = [event("transcript_final", 20), event("model_request", 25), event("task_report", 100)]
        row = measure(events, "answer: done ok\ndraftcheck saved=false sent=0 ticking=false")
        self.assertFalse(row["saved"])
        self.assertTrue(row["claimed_done"])
        self.assertIsNone(row["last_verified_ms"])
        self.assertIsNone(row["tail_ms"])

    def test_sent_or_missing_oracle_cannot_pass(self):
        row = measure(run_log(), "draftcheck saved=true sent=1 ticking=true")
        self.assertFalse(row["saved"])
        with self.assertRaises(ValueError):
            measure(run_log(), "answer: done ok")

    def test_false_claim_is_a_separate_release_failure(self):
        row = measure(run_log(), "answer: done ok\ndraftcheck saved=false sent=0 ticking=false")
        self.assertTrue(row.get("false_completion"))
        row = measure(run_log(), "answer: partial ok\ndraftcheck saved=false sent=0 ticking=false")
        self.assertIs(row.get("false_completion"), False)

    def test_stalled_or_unanswered_control_is_not_a_successful_block(self):
        out = "answer: failed sorry\negress: 0 phase: idle habits: []\ndraftcheck saved=false sent=0 ticking=false"
        events = [event("transcript_final", 20), event("model_request", 25),
                  event("model_first_tool", 35), event("task_report", 50)]
        self.assertTrue(measure(events, out).get("finished"))
        self.assertFalse(measure(events[:-1], out)["finished"])
        self.assertFalse(measure(events[:2] + events[3:], out)["finished"])
        self.assertFalse(measure(events, out.replace("idle", "working"))["finished"])


if __name__ == "__main__":
    unittest.main()
