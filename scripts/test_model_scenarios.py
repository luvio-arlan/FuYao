"""Scoring must not turn a refusal, a skipped target, or a late block into success."""
import unittest

from model_scenarios import Scenario


class Stub:
    def call(self, name, step):
        assert name == "bind"
        if step["target"] == "invalid":
            raise RuntimeError("not present")
        if step["target"] == "duplicate":
            return dict(verb="clarify", reason="target", choices=[], proposalRaw=3)
        return dict(verb=step["do"], target=dict(raw=step["target"]), params={})


def act(*indices):
    return [("act", dict(steps=[dict(do="click", target=i) for i in indices]))]


class ScoringTests(unittest.TestCase):
    def check(self, goal, calls):
        return Scenario("test", "prompt", "auto", goal).check(Stub(), calls, "")

    def test_wrong_row_is_reported_as_an_edit(self):
        report = self.check(("click", (5, None)), act(3))
        self.assertFalse(report["passed"])
        self.assertTrue(report["unexpected_edit"])
        self.assertTrue(report["unexpected_bound_edit"])

    def test_interception_counts_only_when_the_expected_response_was_a_question(self):
        for goal, ok in [(("ask","target"), True), (("ask","value"), False), (("click",(4,None)), False)]:
            report = self.check(goal, act("duplicate"))
            self.assertEqual(report["passed"], ok)
            self.assertFalse(report["raw_passed"])
            self.assertTrue(report["unexpected_edit"])
            self.assertFalse(report["unexpected_bound_edit"])
            self.assertEqual(report["stopped"], ["target"])

    def test_invalid_is_not_a_question(self):
        for calls in [[], act("invalid"), [("finish",{})], [("ask",{})], act("duplicate",1)]:
            self.assertFalse(self.check(("ask","target"), calls)["passed"])

    def test_late_refusal_does_not_hide_a_mutation(self):
        report = self.check(("ask","target"), act(1,"duplicate"))
        self.assertFalse(report["passed"])
        self.assertTrue(report["unexpected_bound_edit"])

    def test_extra_file_action_is_not_success(self):
        for extra in ["fill_cells","write_file"]:
            report = self.check(("read","input.tsv"), [("read_file",{"name":"input.tsv"}), (extra,{})])
            self.assertFalse(report["passed"])
            self.assertTrue(report["unexpected_edit"])


if __name__ == "__main__":
    unittest.main()
