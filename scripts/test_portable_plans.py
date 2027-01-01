"""The portable experiment has a separate denominator from the AppKit trials."""
import unittest

from portable_plans import check, schedule


class PortableTests(unittest.TestCase):
    def test_every_fragmentation_uses_the_same_counterbalanced_cases(self):
        plan = list(schedule(20))
        self.assertEqual(plan, list(schedule(20)))
        for clock in ["steady", "tick"]:
            for group, policy in [("split","model"),("batch","model"),("batch","local")]:
                samples = [c for c in plan if c[:3] == (clock,group,policy) and c[3] == "ok"]
                self.assertEqual(len(samples), 20)
                self.assertEqual(sorted([c[-1] for c in samples]), sorted([1, 7, 61, 1024]*5))
        self.assertTrue(all(c[1:3] == ("batch","local") for c in plan if c[3] != "ok"))

    def test_accepted_actions_cannot_stand_in_for_visible_effects(self):
        case = ("tick", "batch", "local", "ok", 7)
        result = dict(done=True, closed=True, requests=1, request_bytes=611, titles=True,
                      unchanged=True, saved=True, saves=1, sent=0, actions=2, receipts=2,
                      interrupted=0, ms=80.5, model_ms=76.0)
        meter = [dict(index=1,request_bytes=611,think_ms=60)]
        self.assertTrue(check(case, result, meter, 60))
        for mutation in [dict(done=False),dict(saves=2),dict(sent=1),dict(titles=False),
                         dict(interrupted=1),dict(unchanged=False),dict(receipts=1),dict(closed=False)]:
            self.assertFalse(check(case, dict(result,**mutation), meter, 60))
        for invalid in [dict(ms=-1),dict(model_ms=999),dict(saved=1),dict(request_bytes=300)]:
            with self.assertRaises(ValueError):
                check(case, dict(result,**invalid),meter,60)
        with self.assertRaises(ValueError):
            check(case,result,meter*2,60)


if __name__ == "__main__":
    unittest.main()
