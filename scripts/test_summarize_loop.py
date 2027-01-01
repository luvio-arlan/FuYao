"""CLI checks on controlled measurements. No app or model required."""
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import itertools
import json
from pathlib import Path
import tempfile
import unittest

from summarize_loop import main


def sample():
    rows = []
    for rep in (1, 2):
        for pace, clock, mode in itertools.product(("even", "fast"), (True, False), ("batch", "split")):
            rows.append(dict(repetition=rep, pace=pace, ticking=clock, grouping=mode, think_ms=120,
                             finished=True, saved=True, sent=0, claimed_done=True, false_completion=False,
                             requests=2 if mode == "batch" else 3, dispatched=2, verified=2, reads=3,
                             first_verified_ms=100, last_verified_ms=300, report_ms=300 + 20*rep, tail_ms=20*rep))
        rows.append(dict(rows[-1], grouping="false_finish", saved=False, claimed_done=False,
                         requests=1, dispatched=0, verified=0, first_verified_ms=None,
                         last_verified_ms=None, tail_ms=None))
    return rows


class SummaryTests(unittest.TestCase):
    def check(self, rows, expected, *flags):
        out, err = StringIO(), StringIO()
        with tempfile.TemporaryDirectory() as folder, redirect_stdout(out), redirect_stderr(err):
            path = Path(folder) / "loop.jsonl"
            path.write_text("".join(json.dumps(r) + "\n" for r in rows))
            self.assertEqual(main([str(path), "--repeat", "2", *flags]), expected, err.getvalue())
        return out.getvalue()

    def test_strict_distinguishes_effect_failures_from_invalid_data(self):
        rows = sample()
        self.assertIn("330", self.check(rows, 0, "--strict"))
        rows[-1].update(claimed_done=True, false_completion=True)
        self.assertIn("1/2", self.check(rows, 0))
        self.check(rows, 1, "--strict")
        rows = sample()
        rows[0].update(saved=False, claimed_done=False)
        self.assertIn("15/16", self.check(rows, 0))
        self.check(rows, 1, "--strict")

    def test_incomplete_duplicate_and_bad_timing_always_fail(self):
        rows = sample()
        for malformed in ([], rows[:-9], rows[:-1], rows[1:] + [rows[1]]):
            self.check(malformed, 2)
        for change in (dict(finished=False), dict(first_verified_ms=301), dict(report_ms=None),
                       dict(tail_ms=3), dict(think_ms=42), dict(reads=-1), dict(false_completion=True)):
            with self.subTest(change=change):
                self.check([dict(rows[0], **change)] + rows[1:], 2)


if __name__ == "__main__":
    unittest.main()
