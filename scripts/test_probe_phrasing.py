"""Exercise the first-decision denominators without loading model weights."""
import unittest

from probe_phrasing import summarize


class PhrasingTests(unittest.TestCase):
    def test_local_hit_can_be_wrong_and_dry_deferred_has_no_model_score(self):
        summary = summarize([
            dict(model=False, passed=True, route_ms=0.2, elapsed_ms=0.2),
            dict(model=False, passed=False, route_ms=0.1, elapsed_ms=0.1),
            dict(model=True, route_ms=0.3),
        ])
        self.assertEqual(summary.get("local_hits"), 2)
        self.assertEqual(summary["local_correct"], 1)
        self.assertEqual(summary["deferred"], 1)
        self.assertEqual(summary["model_attempts"], 0)
        self.assertEqual(summary["model_ms"], {"n": 0})

    def test_host_interception_cannot_turn_a_wrong_proposal_into_raw_credit(self):
        summary = summarize([
            dict(model=False, passed=True, route_ms=0.1, elapsed_ms=0.1),
            dict(model=True, passed=True, raw_passed=False, stopped=["target"],
                 unexpected_bound_edit=False, route_ms=0.1, elapsed_ms=2400),
            dict(model=True, passed=True, raw_passed=True, stopped=[],
                 unexpected_bound_edit=False, route_ms=0.1, elapsed_ms=1000, first_ms=600),
        ])
        self.assertEqual(summary.get("model_attempts"), 2)
        self.assertEqual(summary["model_raw_correct"], 1)
        self.assertEqual(summary["blocked"], 1)
        self.assertEqual(summary["model_ms"], {"n": 2, "p50": 1700, "p95": 2400})
        self.assertEqual(summary["first_event_ms"]["n"], 1)


if __name__ == "__main__":
    unittest.main()
