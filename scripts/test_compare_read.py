import unittest

import compare_read as cr


class ReadTests(unittest.TestCase):
    def test_cropping_must_use_the_original_box_alone(self):
        self.assertEqual(cr.tight([0, 2, 30, 22], 32, 25), [0, 0, 31, 25])
        self.assertEqual(cr.tight([50, 80, 120, 100], 600, 300), [49, 74, 72, 32])
        with self.assertRaises(ValueError):
            cr.tight([0, 0, 701, 100], 700, 300)

    def test_pairing_is_reproducible_and_balanced(self):
        blocks = list(cr.blocks(48, 8192))
        self.assertEqual(len(blocks), 96)
        self.assertEqual(blocks, list(cr.blocks(48, 8192)))
        for a, b in zip(blocks[::2], blocks[1::2]):
            self.assertEqual((a.language, b.language), ("zh", "en"))
            self.assertEqual((a.size, a.x, a.y, a.scale), (b.size, b.x, b.y, b.scale))

    def test_failures_and_slow_calls_remain_in_denominator(self):
        rows = [cr.Reading(1, "zh", "same", "full", 262, True),
                cr.Reading(2, "zh", "same", "full", None, False),
                cr.Reading(3, "zh", "same", "full", 48, True),
                cr.Reading(4, "zh", "same", "full", 52, False)]
        self.assertEqual(cr.measure(rows), (4, 1, 2, 1, 52, 262))
        with self.assertRaises(ValueError):
            cr.measure(rows + [rows[0]])
        with self.assertRaises(ValueError):
            cr.measure([cr.Reading(1, "zh", "same", "full", None, True)])

    def test_the_original_word_is_not_selected_by_substring(self):
        exact = {"text": "保存 草稿", "box": [130, 132, 200, 160], "score": .8}
        self.assertEqual(cr.choose([exact], "保存草稿", 130, 130, 24), exact)
        self.assertIsNone(cr.choose([exact], "保存", 130, 130, 24))
        self.assertIsNone(cr.choose([exact, exact], "保存草稿", 130, 130, 24))
        self.assertIsNone(cr.choose([exact], "保存草稿", 40, 50, 24))
