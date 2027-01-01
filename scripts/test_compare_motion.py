"""The simulator grades synthetic geometry only. It must never route input."""
import json
import random
import unittest

from compare_motion import (
    GROUPS, METHODS, WINDOWS, Trial, assess, baselines, generate, pairwise, parse, snap, validate,
)


class MotionComparison(unittest.TestCase):
    def test_signed_grid_and_pairwise_counterexample(self):
        self.assertEqual(snap(-0.5, 1), -1)
        self.assertEqual(snap(0.5, 1), 1)
        span = pairwise([(0, 0), (0.02, 0), (0.04, 10)], 1000, 25000, 0, 0.02, 0.02)
        self.assertAlmostEqual(span[0], 10)
        self.assertAlmostEqual(span[1], 30)
        self.assertIsNone(pairwise([(0, 0), (0.01, 75)], 100, 10, 0, 0.02, 0.03))

    def test_reference_trajectory_and_holds_are_separate(self):
        trial = Trial("glide", [[i/100, 2*i, -i] for i in range(32)], 500, 0, 0, 0.02, 0.02,
                      14, 12, 1, (66, -33))
        got = baselines(trial)
        self.assertEqual(set(got), set(METHODS))
        for name, point in got.items():
            if name != "latest":
                self.assertEqual(point, trial.truth, name)
        self.assertEqual(assess(trial, None), "held")
        self.assertEqual(assess(trial, (66, -33)), "hit")
        self.assertEqual(assess(trial, (75, -33)), "miss")
        with self.assertRaises(ValueError):
            assess(trial, (1.5, 2))

    def test_no_truth_in_sampler_and_reproducible_pairs(self):
        a, b = generate(random.Random(375)), generate(random.Random(375))
        self.assertEqual(a, b)
        self.assertEqual(tuple(t.group for t in a), GROUPS)
        self.assertEqual(len(a), len(GROUPS))
        mapped = {trial.group: trial for trial in a}
        clean = mapped["glide"]
        for group in ("after_jump", "late"):
            twin = mapped[group]
            self.assertNotEqual(twin.truth, clean.truth)
            self.assertEqual(twin.payload(1), clean.payload(1))
            self.assertEqual(baselines(twin), baselines(clean))
        self.assertNotIn("truth", clean.payload(0))
        self.assertNotIn("group", clean.payload(0))

    def test_missing_or_impossible_reports_fail_closed(self):
        rows = [{"n": n, "id": 3, "ns": 123, "point": [0, 1],
                 "bounds": [-1, 1, 0, 2], "reason": "ok"} for n in WINDOWS]
        self.assertEqual(len(parse(json.dumps(rows), 3)), len(WINDOWS))
        for patch in ({"id": 1}, {"ns": True}, {"point": [float("nan"), 0]}, {"bounds": []},
                      {"point": []}, {"reason": "inconsistent"}, {"bounds": [2, 1, 0, 3]}, {"n": 22}):
            with self.assertRaises(ValueError):
                parse(json.dumps([dict(rows[0], **patch), *rows[1:]]), 3)
        with self.assertRaises(ValueError):
            parse(json.dumps(rows[:-1]), 3)
        with self.assertRaises(ValueError):
            parse(json.dumps([rows[0]] * len(rows)), 3)

    def test_a_lucky_hit_or_silent_empty_span_does_not_pass_the_grader(self):
        trial = Trial("glide", [], 5, 0, 0, 0, 0.01, 10, 10, 1, (0, 0))
        row = {"id": 0, "point": [0, 0], "bounds": [-4, 4, -3, 3]}
        self.assertEqual(validate(trial, row), "hit")
        with self.assertRaises(ValueError):
            validate(trial, dict(row, point=[2, 0]))
        with self.assertRaises(ValueError):
            validate(trial, dict(row, bounds=[], point=[]))
        with self.assertRaises(ValueError):
            validate(trial, dict(row, bounds=[1, 4, -3, 3]))


if __name__ == "__main__":
    unittest.main()
