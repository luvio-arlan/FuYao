"""E11d. Public synthetic regression for a normal-looking but truncated undo."""
import tempfile
import unittest
from pathlib import Path

from edit_check import kdenlive

PROJECT = """<mlt>
<profile frame_rate_num="15" frame_rate_den="1" />
<chain id="asset"><property name="resource">海风.mp4</property></chain>
<playlist id="v1">
 <entry in="00:00:00.000" out="00:00:01.933" producer="asset"/>
 <entry in="00:00:05.933" out="00:00:07.867" producer="asset"/>
</playlist>
<tractor id="v" in="00:00:00.000" out="00:00:03.933"><track hide="audio" producer="v1"/></tractor>
<tractor id="s" in="00:00:00.000" out="00:00:03.933">
 <property name="kdenlive:maxduration">60</property>
 <track producer="v"/>
</tractor>
<tractor id="p" in="00:00:00.000" out="00:00:03.933">
 <property name="kdenlive:projectTractor">1</property>
 <track producer="s" in="00:00:00.000" out="00:00:03.933"/>
</tractor>
</mlt>"""


class EditorProofTests(unittest.TestCase):
    def check(self, xml):
        with tempfile.TemporaryDirectory() as root:
            target = Path(root) / "test.kdenlive"
            target.write_text(xml, encoding="utf-8")
            return kdenlive.verify(target, "海风.mp4", 15, [(0, 30), (89, 119)])

    def test_all_levels_agree(self):
        self.assertEqual(self.check(PROJECT), 60)

    def test_undo_truncated_only_the_outer_clock(self):
        before, after = PROJECT.split('id="p"')
        truncated = before + 'id="p"' + after.replace("03.933", "02.000")
        with self.assertRaisesRegex(ValueError, "duration"):
            self.check(truncated)

    def test_same_total_hides_swapped_substituted_and_split_frames(self):
        entries = PROJECT.split("<playlist")[1].split("</playlist>")[0].splitlines()[1:]
        split = (entries[0].replace("01.933", "01.867") + entries[1]
                 + entries[0].replace("00.000", "01.933"))
        for before, after in [
            ("\n".join(entries), entries[1]+entries[0]), ("\n".join(entries), split),
            ("05.933", "05.934"), ("海风.mp4", "替换.mp4"), ("15", "30"),
            ('hide="audio"', 'hide="video"'), ('producer="s"', 'producer="v"'),
            ('hide="audio"', 'hide="both"'), ('producer="v"', 'producer="v" out="00:00:02.000"'),
            ('producer="v"', 'producer="v" in="00:00:00.067"'),
            ("00:00:05.933", "-0:00:05.933"), ("<mlt>", '<!DOCTYPE mlt><mlt>'),
            ("60</property>", "59</property>"),
            ("<entry", '<blank length="00:00:00.067"/><entry'),
            ("</mlt>", '<playlist id="v1"/></mlt>'),
            ("</mlt>", '<playlist id="v2"><entry producer="asset"/></playlist></mlt>'),
        ]:
            with self.subTest(before=before), self.assertRaises(ValueError):
                self.check(PROJECT.replace(before, after))

    def test_hashes_must_match_every_selected_frame_in_order(self):
        self.assertEqual(kdenlive.compare(list("abcde"), list("abde"), [(0, 2), (3, 5)]), 4)
        for candidate in ["", "abd", "abed", "aade", "abdee"]:
            with self.subTest(candidate=candidate), self.assertRaises(ValueError):
                kdenlive.compare(list("abcde"), list(candidate), [(0, 2), (3, 5)])
        with self.assertRaises(ValueError):
            kdenlive.compare(list("abcde"), list("abde"), [(0, 2), (3, 9)])

    def test_pixel_match_does_not_prove_cadence(self):
        digest = "bc" * 32
        records = f"#tb 0: 1/15\n0, 0, 0, 1, 12, {digest}\n0, 1, 1, 1, 12, {digest}\n"
        self.assertEqual(kdenlive.read_hashes(records, 15), [digest, digest])
        for corruption in ["1/14", "0, 1, 2, 1", "0, 1, 1, 2", "0, 1, 1, -1"]:
            original = "1/15" if "/" in corruption else "0, 1, 1, 1"
            with self.subTest(corruption=corruption), self.assertRaises(ValueError):
                kdenlive.read_hashes(records.replace(original, corruption), 15)
