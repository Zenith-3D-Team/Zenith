"""belt_truth's --core-split (belt_truth_run.split_masks): the scratch server on the big cores, the client on the rest.
    python tools/test_belt_truth_cores.py
"""
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_truth_run as R  # noqa: E402

# This laptop's layout: logical 0-7 on 4 big cores (class 1), 8-23 on 8 small ones (class 0).
LAPTOP = {lp: (1 if lp < 8 else 0) for lp in range(24)}


class SplitMasks(unittest.TestCase):
    def test_auto_big_for_server_rest_for_client(self):
        self.assertEqual(R.split_masks(LAPTOP, "auto"), (0xFF, 0xFFFF00))

    def test_share_client_anywhere(self):
        self.assertEqual(R.split_masks(LAPTOP, "share"), (0xFF, 0xFFFFFF))

    def test_off_is_before(self):
        self.assertIsNone(R.split_masks(LAPTOP, "off"))

    def test_one_kind_of_core_changes_nothing(self):
        self.assertIsNone(R.split_masks({lp: 0 for lp in range(16)}, "auto"))
        self.assertIsNone(R.split_masks({}, "auto"))

    def test_highest_class_wins_with_three(self):
        cls = {0: 2, 1: 2, 2: 1, 3: 1, 4: 0, 5: 0}
        self.assertEqual(R.split_masks(cls, "auto"), (0b11, 0b111100))

    def test_default_is_share(self):
        a = R.parse(["--save", "x.zip", "--out", "o"])
        self.assertEqual(a.core_split, "share")


class HarnessLoad(unittest.TestCase):
    def test_defaults_poll_and_tail(self):
        a = R.parse(["--save", "x.zip", "--out", "o"])
        self.assertEqual((a.tick_poll_s, a.truth_done_check), (1.0, "tail"))
        a = R.parse(["--save", "x.zip", "--out", "o", "--tick-poll-s", "5", "--truth-done-check", "whole"])
        self.assertEqual((a.tick_poll_s, a.truth_done_check), (5.0, "whole"))

    def test_tail_reads_the_end_only_and_agrees_with_whole(self):
        import tempfile
        d = pathlib.Path(tempfile.mkdtemp())
        f = d / "t.jsonl"
        f.write_text('{"k": 1}\n' * 50000, encoding="utf-8")
        self.assertFalse(R.truth_done(f, "tail"))
        self.assertFalse(R.truth_done(f, "whole"))
        with open(f, "a", encoding="utf-8") as h:
            # (a done line as long as the lean recorder's: "done" thousands of bytes before the file's end)
            h.write('{"done": 5, "names": {%s}}\n' % ", ".join('"n%d": %d' % (i, i) for i in range(2000)))
        self.assertTrue(R.truth_done(f, "tail"))
        self.assertTrue(R.truth_done(f, "whole"))


if __name__ == "__main__":
    unittest.main()
