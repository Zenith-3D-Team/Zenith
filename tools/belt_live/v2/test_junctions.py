#!/usr/bin/env python3
"""Tests for score_junctions.py and tier_join_check.py (belt v2 stage 2, step 0). Corpus/fixture parts SKIP without
the git-ignored files.

    python tools/belt_live/v2/test_junctions.py
"""
from __future__ import annotations

import pathlib
import sys
import unittest

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

import corpus  # noqa: E402
import score_junctions  # noqa: E402
import tier_join_check  # noqa: E402


class TierJoinRule(unittest.TestCase):
    def test_rule_matches_lines_v2_cpp(self) -> None:
        f = tier_join_check.tier_join_overflow
        self.assertEqual(f(-8, 16, 32), -16)   # carried over at the new speed
        self.assertEqual(f(-3, 32, 16), -1)    # floored
        self.assertEqual(f(-1, 32, 16), -16)   # floors to 0 -> the new belt's whole speed
        self.assertEqual(f(-8, 16, 16), -8)    # same speed: untouched
        self.assertEqual(f(5, 16, 32), 5)      # not leaving


class CorpusScore(unittest.TestCase):
    def test_plain_splitter_exact(self) -> None:
        path = corpus.default_corpus_dir() / "splitter_plain_yellow.jsonl"
        if not path.is_file():
            self.skipTest("G2 corpus not present")
        r = score_junctions.run_predict(path, "free")
        self.assertEqual(r["wrong"], 0)
        self.assertEqual(r["crossings_exact"], r["crossings"])
        self.assertGreater(r["crossings"], 100)


if __name__ == "__main__":
    unittest.main()
