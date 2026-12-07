#!/usr/bin/env python3
"""Unit and corpus validation tests for tools/belt_live/v2/corpus.py and score_model.py.

Usage:
    python tools/belt_live/v2/test_corpus.py [--require-files]
"""
from __future__ import annotations

import json
import pathlib
import sys
import tempfile
import unittest

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[2]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(REPO / "tools" / "belt_live"))

import corpus  # noqa: E402
import scenes  # noqa: E402
import score_model  # noqa: E402

REQUIRE_FILES = False


class CorpusUnitTests(unittest.TestCase):
    def test_synthetic_load_validate_and_score(self) -> None:
        # Build a minimal valid 3-tick straight yellow belt recording (1 belt, 1 item moving 8/tick)
        lanes = [
            [1, "transport-belt", "transport-belt", "straight", 4, 1, 256, [256, 68], [128, 68], [1, 68], 8, 0, {}],
            [1, "transport-belt", "transport-belt", "straight", 4, 2, 256, [256, 188], [128, 188], [1, 188], 8, 0, {}],
        ]
        entities = [
            {
                "unit_number": 1,
                "name": "transport-belt",
                "type": "transport-belt",
                "position": [0.5, 0.5],
                "direction": 4,
                "tier": "yellow",
                "belt_speed_256": 8,
                "shape": "straight",
            }
        ]
        meta = {
            "kind": "meta",
            "format": corpus.FORMAT,
            "scene": "synthetic_straight",
            "category": "straight_packed",
            "tier": "yellow",
            "description": "synthetic test",
            "tick": 100,
            "factorio_version": "2.1.25",
            "mods": {"base": "2.1.25"},
            "entities": entities,
            "lanes": lanes,
            "starting_items": [[1, 42, 200, 1, "iron-plate"]],
        }
        rows = [
            [100, 1, 42, 200, 1, 1],
            [101, 1, 42, 192, 1, 1],
            [102, 1, 42, 184, 1, 1],
        ]
        end = {"kind": "end", "names": ["iron-plate"], "rows": 3, "marks": [], "events": [], "tick": 102}

        with tempfile.TemporaryDirectory() as td:
            p = pathlib.Path(td) / "synthetic.jsonl"
            lines = [json.dumps(meta)] + [json.dumps(r) for r in rows] + [json.dumps(end)]
            p.write_text("\n".join(lines) + "\n", encoding="utf-8")

            sc = corpus.load(p)
            self.assertEqual(corpus.validate_scene(sc), [])
            self.assertEqual(sc.ticks, [100, 101, 102])
            self.assertEqual(sc.unique_item_ids(), {42})

            res = score_model.score_scene(sc, use_v2_topo=True, mode="free")
            self.assertEqual(res.wrong, 0)
            self.assertEqual(res.right, 2)

    def test_index_covers_required_categories_and_tiers(self) -> None:
        self.assertTrue(corpus.INDEX_PATH.is_file(), f"missing {corpus.INDEX_PATH}")
        idx = corpus.load_index()
        self.assertEqual(idx.get("format"), corpus.FORMAT)
        entries = idx.get("scenes", [])
        self.assertGreaterEqual(len(entries), 30)

        by_cat: dict[str, set[str]] = {}
        for e in entries:
            by_cat.setdefault(e["category"], set()).add(e["tier"])
            self.assertGreaterEqual(e["ticks"], 600)
            self.assertLessEqual(e["ticks"], 1800)

        for cat in ("straight_packed", "stop_go", "curves", "undergrounds", "curve_ug_mix", "side_load", "splitter"):
            self.assertEqual(by_cat.get(cat), {"yellow", "fast", "express", "turbo"}, f"missing tiers in {cat}")
        self.assertIn("line_into_line", by_cat)
        self.assertIn("puts_takes", by_cat)

    def test_all_recorded_corpus_files(self) -> None:
        idx = corpus.load_index()
        cdir = corpus.default_corpus_dir()
        entries = idx.get("scenes", [])
        missing = [e["scene"] for e in entries if not corpus.resolve_scene_path(e, cdir).is_file()]
        if missing and not REQUIRE_FILES and not cdir.is_dir():
            self.skipTest(f"corpus directory not present in this checkout: {cdir}")
        self.assertEqual(missing, [], f"missing corpus files: {missing}")

        for e in entries:
            p = corpus.resolve_scene_path(e, cdir)
            with self.subTest(scene=e["scene"]):
                self.assertEqual(p.stat().st_size, e["bytes"])
                self.assertEqual(corpus.sha256_file(p), e["sha256"])
                sc = corpus.load(p)
                errs = corpus.validate_scene(sc)
                self.assertEqual(errs, [], f"{e['scene']}: {errs}")
                self.assertEqual(len(sc.ticks), e["ticks"])
                self.assertEqual(sc.scene, e["scene"])
                self.assertEqual(sc.category, e["category"])
                self.assertEqual(sc.tier, e["tier"])
                self.assertGreater(sc.item_ticks(), 0, f"{e['scene']} has 0 item-ticks")

                if sc.category in ("straight_packed", "curves", "undergrounds", "curve_ug_mix"):
                    res = score_model.score_scene(sc, use_v2_topo=True, mode="free")
                    self.assertEqual(
                        res.wrong,
                        0,
                        f"model.py mismatch on {sc.scene}: {res.wrong}/{res.item_ticks} {res.sample_mismatches}",
                    )


def main() -> None:
    global REQUIRE_FILES
    if "--require-files" in sys.argv:
        sys.argv.remove("--require-files")
        REQUIRE_FILES = True
    unittest.main(verbosity=2)


if __name__ == "__main__":
    main()
