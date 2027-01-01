"""Paired sensing schedules must keep exposure, noise and deadlines fixed."""
import hashlib
import json
import random
import unittest

from compare_motion import generate
from compare_refresh import shift, late_sample


class RefreshComparison(unittest.TestCase):
    def test_old_benchmark_stays_frozen(self):
        rng = random.Random(936210)
        payloads = [(t.payload(3), t.truth) for _ in range(100) for t in generate(rng)]
        self.assertEqual(hashlib.sha256(json.dumps(payloads).encode()).hexdigest(),
                         "9f3b52434735b2af95d8b938f76038e824b342432a7bb4b3a7588b0553efb2ee")

    def test_interpolate_both_arcs_and_keep_the_actual_deadline(self):
        rng = random.Random(122)
        for _ in range(20):
            for trial in generate(rng)[:4]:
                for k, arc in enumerate(trial.arc):
                    self.assertAlmostEqual(arc.position(0), arc.p)
                    self.assertAlmostEqual(arc.position(arc.duration / 2), arc.middle)
                    self.assertAlmostEqual(arc.position(arc.duration), trial.truth[k])
                    with self.assertRaises(ValueError):
                        arc.position(arc.duration * 1.01)
                for lag in [0.004, 1/120, 1/60, 0.027]:
                    after = shift(trial, lag, 0.5)
                    self.assertEqual(after.history[:-1], trial.history[:-1])
                    self.assertEqual(after.truth, trial.truth)
                    old, new = trial.history[-1], after.history[-1]
                    self.assertAlmostEqual(old[0] + trial.early, new[0] + after.early)
                    self.assertAlmostEqual(old[0] + trial.late, new[0] + after.late)
                    self.assertAlmostEqual(after.early, min(lag, trial.early))
                    for k, arc in enumerate(trial.arc, 1):
                        self.assertAlmostEqual(old[k] - arc.p, new[k] - arc.position(new[0] - old[0]))

    def test_after_jump_indistinguishable_until_jump_happens(self):
        block = generate(random.Random(123))
        glide, jumping = block[0], block[-2]
        self.assertEqual(glide.payload(0), jumping.payload(0))
        self.assertEqual(late_sample(glide, 0.004, 0.99), late_sample(jumping, 0.004, 0.99))
        self.assertNotEqual(late_sample(glide, 0.004, 0.01), late_sample(jumping, 0.004, 0.01))
        self.assertEqual(shift(glide, 0.1, 0.5), glide)


if __name__ == "__main__":
    unittest.main()
