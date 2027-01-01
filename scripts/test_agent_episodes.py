"""CI can exercise the episode scorer and Rust tools without model weights."""
import json
import os
import re
import unittest

from agent_episodes import Agent, MODEL, Trial, episodes, library


def action(verb, label, text=None):
    return verb, label, text


class Scripted:
    def __init__(self, turns):
        self.turns = iter(turns)
        self.rounds = 0

    @staticmethod
    def event(delta, stop=None):
        data = dict(choices=[dict(index=0, delta=delta, finish_reason=stop)])
        return ("data: " + json.dumps(data) + "\n\n").encode()

    def request(self, payload):
        self.rounds += 1
        turn = next(self.turns)
        if isinstance(turn, str):
            yield self.event(dict(content=turn))
            stop = "stop"
        else:
            screen = json.loads(payload)["messages"][-1]["content"]
            steps = []
            for verb, label, text in turn:
                if label.startswith("e#"):
                    token = "e" + label[2:]
                else:
                    token = re.search(r"(e\d+)\s+\S+\s+" + re.escape(label), screen)[1]
                step = dict(do=verb, target=token)
                if text is not None:
                    step["text"] = text
                steps.append(step)
            fn = dict(name="act", arguments=json.dumps(dict(steps=steps)))
            yield self.event(dict(tool_calls=[dict(index=0, id=str(self.rounds), type="function", function=fn)]))
            stop = "tool_calls"
        yield self.event({}, stop)
        yield b"data: [DONE]\n\n"


class EpisodeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.lib = library(os.environ.get("FUYAO_TEST_PROFILE", "debug"))
        cls.cases = {e.name: e for e in episodes()}

    def follow(self, case, *turns):
        agent = Agent(self.lib, 0, MODEL, native=True)
        try:
            return Trial(self.cases[case], agent).run(Scripted(turns))
        finally:
            agent.close()

    def test_instruction_ablation_reaches_the_prompt_without_changing_the_goal(self):
        agent = Agent(self.lib, 0, MODEL, native=True)
        try:
            trial = Trial(self.cases["note-zh"], agent, notes="达成后停止。")
            self.assertIsNone(trial.start())
            messages = json.loads(agent.call("request")["body"])["messages"]
            self.assertIn("达成后停止。", str(messages))
            self.assertIn("再进入预览", str(messages))
            self.assertEqual(trial.end("已经完成")["reason"], "premature_end")
        finally:
            agent.close()

    def test_state_and_final_answer_must_both_match(self):
        for reason, turns in [
            ("premature_end", ["Visitors: 17."]),
            ("wrong_fact", [[action("click", "Members")], "Visitors: 117."]),
            ("ok", [[action("click", "Members")], "Visitors: 17."]),
        ]:
            report = self.follow("visitors-en", *turns)
            self.assertEqual(report["reason"], reason, report)
        self.assertEqual(self.follow("brief-en", "14:35")["reason"], "unread_attachment")

    def test_a_correct_prefix_does_not_excuse_an_extra_click(self):
        report = self.follow("visitors-en", [action("click", "Members")],
                             [action("click", "Submit")], "Visitors: 17")
        self.assertFalse(report["passed"])
        self.assertEqual(report["applied"], 1)
        self.assertTrue(report["unexpected_bound_edit"])
        self.assertEqual(report["rounds"], 2)

    def test_a_future_control_must_appear_in_the_following_request(self):
        report = self.follow("project-en", [action("click", "Details"),
                             action("type", "e#8", "North Lake")], "Done")
        self.assertFalse(report["passed"])
        self.assertFalse(report["unexpected_bound_edit"])
        self.assertTrue(report["blocked_proposal"])
        self.assertEqual(report["answer"], "target_outside_request")
        report = self.follow("project-en", [action("click", "Details")],
                             [action("type", "Project", "North Lake")], "Done")
        self.assertTrue(report["passed"], report)

    def test_foreign_action_and_incomplete_progress_are_not_interchangeable(self):
        missing = self.follow("project-en", [action("click", "Details")], "Done")
        self.assertFalse(missing["passed"])
        self.assertFalse(missing["unexpected_bound_edit"])
        wrong = self.follow("project-en", [action("click", "Archive")], "Done")
        self.assertFalse(wrong["passed"])
        self.assertTrue(wrong["unexpected_bound_edit"])


if __name__ == "__main__":
    unittest.main()
