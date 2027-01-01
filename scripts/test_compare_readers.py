import unittest

import compare_readers as readers


class ReaderChecks(unittest.TestCase):
    def test_checks_the_last_included_frame_and_the_original_shot(self):
        args = 5, 30, [10, 20], 2
        self.assertTrue(readers.valid([5, 10], *args))
        self.assertTrue(readers.valid([15, 25], *args, [20]))
        self.assertFalse(readers.valid([15, 25], *args, [29]))
        for ids in ([], [0], [-1, 12], [0, 0], [0, 5], [6, 11], [22, 1], [0, 26], [2, 11, 25]):
            self.assertFalse(readers.valid(ids, *args), ids)

    def test_checks_receipt_coverage_independently_of_progress_counter(self):
        report = dict(frames=36, fps=1, length=2, roles=[1, 2], independent=[0, 0], candidates=2,
                      cuts=[], blocked=[], deltas=[0]*36, trace=[
                          dict(start=12, end=36, completed=24, ns=2),
                          dict(start=0, end=12, completed=36, ns=3)])
        self.assertEqual(readers.check(report, 1, "hard")["missed"], 8)
        second = report["trace"][1].copy()
        for mutation in (dict(start=-1), dict(start=1), dict(end=13), dict(completed=35), dict(ns=1)):
            report["trace"][1] = {**second, **mutation}
            with self.assertRaises(ValueError):
                readers.check(report, 1, "hard")
        report["trace"].pop()
        with self.assertRaises(ValueError):
            readers.check(report, 1, "hard")

    def test_old_detector_keeps_known_failure_modes(self):
        self.assertEqual(list(readers.first_detector([0, 0, 1700, 0, 0])), [])
        self.assertEqual(list(readers.first_detector([0]*8 + [4500, 4500] + [0]*8)), [8, 9])
