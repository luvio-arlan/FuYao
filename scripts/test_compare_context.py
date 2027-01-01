import unittest

import compare_context as cc


class ContextTests(unittest.TestCase):
    def test_guards_only_veto(self):
        for equal in (False, True):
            for change in ("stable", "inside", "changed", "unknown"):
                if equal and change in ("inside", "changed"):
                    continue
                self.assertEqual(cc.combine(False, equal, change), (False,)*4)
        self.assertEqual(cc.combine(True, False, "stable"), (True, False, True, True))
        self.assertEqual(cc.combine(True, False, "inside"), (True, False, False, True))
        self.assertEqual(cc.combine(True, False, "changed"), (True, False, False, False))
        self.assertEqual(cc.combine(True, False, "unknown"), (True, False, False, False))

    def test_cannot_prove_a_change_outside_the_local_area(self):
        self.assertIn("far_record", cc.CASES)
        self.assertIn("silent", cc.CASES)
        with self.assertRaises(ValueError):
            cc.combine(True, False, "unsupported")
        with self.assertRaises(ValueError):
            cc.combine(True, True, "changed")
