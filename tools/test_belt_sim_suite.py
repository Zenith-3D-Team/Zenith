#!/usr/bin/env python3
"""Fast offline unit tests for tools/belt_sim_suite.py and tools/belt_sim_spots.json."""
from __future__ import annotations

import json
import pathlib
import struct
import sys
import tempfile

import numpy as np

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_sim_suite as bss  # noqa: E402
import belt_view_check as bvc  # noqa: E402

failures: list[str] = []


def verify(cond: bool, what: str) -> None:
    if cond:
        print(f"ok   {what}")
    else:
        failures.append(what)
        print(f"FAIL {what}")


def _write_synthetic_draw_bin(path: pathlib.Path, frames: list[tuple[dict, list[tuple[list[int], list[float]]]]]) -> None:
    """Write binary draw.bin frames matching dump_frames() layout."""
    with open(path, "wb") as f:
        for hdr, items in frames:
            h = dict(hdr)
            h["ni"] = len(items)
            h["ng"] = 0
            h["paths"] = 0
            h.setdefault("base", 0.0)
            f.write((json.dumps(h) + "\n").encode("utf-8"))
            if items:
                ids = np.array([it[0] for it in items], dtype=np.int64)
                recs = np.array([it[1] for it in items], dtype=np.float32)
                f.write(ids.tobytes())
                f.write(recs.tobytes())


def test_spots_catalog() -> None:
    p = ROOT / "tools" / "belt_sim_spots.json"
    spots = bss.load_spots(p, "all")
    ids = [s["id"] for s in spots]
    verify(len(spots) >= 6, f"belt_sim_spots.json lists {len(spots)} spots (>= 6)")
    verify(len(ids) == len(set(ids)), "all spot IDs are unique")
    raw = p.read_text(encoding="utf-8")
    verify(":\\" not in raw and "/Users/" not in raw, "no local Windows/user paths in belt_sim_spots.json")
    for s in spots:
        verify(len(s["at"]) == 2 and all(isinstance(v, (int, float)) for v in s["at"]), f"spot {s['id']} has valid at")
        verify(all(a in bss.VALID_ASPECTS for a in s["aspects"]), f"spot {s['id']} has valid aspects")


def test_vacuums_detector() -> None:
    # Lane 10 -> Lane 18 (mid-belt straight), plus Splitter 25 -> Lane 34 (splitter-adjacent)
    truth = {
        "names": ["advanced-circuit"],
        "lanes": [
            [1, "transport-belt", "transport-belt", "straight", 4, 2, 256, [256, 256], [128, 256], [0, 256], 8, 0, []],
            [2, "transport-belt", "transport-belt", "straight", 4, 2, 256, [512, 256], [384, 256], [256, 256], 8, 0, []],
            [3, "splitter", "splitter", "straight", 4, 1, 128, [128, 512], [64, 512], [0, 512], 8, 0, []],
            [4, "transport-belt", "transport-belt", "straight", 4, 2, 256, [384, 512], [256, 512], [128, 512], 8, 0, []],
        ],
    }
    k_mid = 1 * 8 + 2
    k_sp_adj = 4 * 8 + 2
    full_g = {str(100 + i): [k_mid, i * 64, 1] for i in range(4)}
    full_g.update({str(200 + i): [k_sp_adj, i * 64, 1] for i in range(4)})

    views = [
        {"tick": 100, "lanes": [k_mid, k_sp_adj], "game": full_g,
         "sim": {str(i): [k_mid, i * 64, 1] for i in range(4)}},  # k_sp_adj empty -> splitter vacuum
        {"tick": 106, "lanes": [k_mid, k_sp_adj], "game": full_g,
         "sim": {str(200 + i): [k_sp_adj, i * 64, 1] for i in range(4)}},  # k_mid vacuum #1
        {"tick": 112, "lanes": [k_mid, k_sp_adj], "game": full_g,
         "sim": full_g},  # k_mid recovered
        {"tick": 118, "lanes": [k_mid, k_sp_adj], "game": full_g,
         "sim": {str(200 + i): [k_sp_adj, i * 64, 1] for i in range(4)}},  # k_mid vacuum #2 (wipe loop!)
    ]
    res = bss.score_vacuums(truth, views)
    verify(res["mid_belt_vacuums"] == 2, f"vacuums detects 2 mid-belt vacuums (got {res['mid_belt_vacuums']})")
    verify(res["splitter_vacuums"] == 1, f"vacuums separates 1 splitter vacuum (got {res['splitter_vacuums']})")
    verify(res["wipe_loops"] == 1 and not res["pass"], f"vacuums flags 1 wipe loop and FAILS ({res})")


def test_unison_pockets_and_motion() -> None:
    k1 = 1 * 8 + 1
    k2 = 2 * 8 + 1
    truth = {
        "names": ["advanced-circuit", "automation-science-pack"],
        "lanes": [
            [1, "transport-belt", "transport-belt", "straight", 4, 1, 256, [256, 256], [128, 256], [0, 256], 8, 0, []],
            [2, "transport-belt", "transport-belt", "straight", 4, 1, 256, [512, 256], [384, 256], [256, 256], 8, 0, []],
        ],
        "ticks": [
            [10, 1, 1, 0, 1, 1, 1, 2, 64, 1, 1, 1, 3, 128, 1, 1,
             2, 4, 0, 1, 1, 2, 5, 64, 1, 1, 2, 6, 128, 1, 1],
        ],
    }
    with tempfile.TemporaryDirectory() as td:
        dp = pathlib.Path(td) / "draw.bin"
        # Frame 0 (tick 10): lane k1 moving lattice (r[13]=0, r[14]=1, r[15]=8.0), lane k2 standing lattice (r[15]=0.0) -> pocket mismatch!
        # Non-lattice science pack uid=999 moves from x=10.0 to x=10.0 at t=10->12 (frozen past t1=10.5!), then jumps backwards -0.2 tiles at t=13!
        lat_k1 = ([9001, 1, 1, k1, 0, 10, 8, 64], [0.5, 0.2, 1.0, 10.0, 0.25, 0.0, 0.0, 10.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 8.0])
        lat_k2 = ([9002, 1, 1, k2, 0, 10, 0, 64], [1.5, 0.2, 1.0, 10.0, 0.0, 0.0, 0.0, 10.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0])
        sci0 = ([999, 2, 1, k1, 0, 8, 8, 256], [10.0, 0.2, 2.0, 8.0, 0.25, 0.0, 0.0, 10.5, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
        sci1 = ([999, 2, 1, k1, 0, 8, 8, 256], [10.0, 0.2, 2.0, 8.0, 0.25, 0.0, 0.0, 10.5, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
        sci_back = ([999, 2, 1, k1, 0, 8, 8, 256], [9.95, 0.2, 2.0, 13.0, 0.25, 0.0, 0.0, 21.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
        _write_synthetic_draw_bin(dp, [
            ({"n": 0, "fold": 10.0}, [lat_k1, lat_k2, sci0]),
            ({"n": 1, "fold": 12.0}, [lat_k1, lat_k2, sci1]),
            ({"n": 2, "fold": 13.0}, [lat_k1, lat_k2, sci_back]),
        ])
        pkt = bss.score_unison_pockets(truth, dp)
        verify(pkt["adjacent_full_pairs"] == 1 and pkt["pocket_mismatches"] == 1,
               f"unison pocket detector catches 1/1 pocket mismatch ({pkt})")
        mot = bss.score_motion(truth, dp)
        verify(mot["frozen_t1"] == 1 and mot["bwd_jumps"] >= 1 and mot["big_jumps"] >= 1 and not mot["pass"],
               f"motion detector catches frozen_t1 + backward jump ({mot})")


def test_load_bucketer() -> None:
    truth = {
        "names": ["iron-plate"],
        "lanes": [[1, "transport-belt", "transport-belt", "straight", 4, 1, 256, [256, 256], [128, 256], [0, 256], 8, 0, []]],
    }
    k = 1 * 8 + 1
    g = {str(i): [k, i * 64, 1] for i in range(4)}
    views = [
        {"tick": 100, "lanes": [k], "game": g, "sim": {"0": [k, 0, 1]}},      # during ld: 1/4
        {"tick": 200, "lanes": [k], "game": g, "sim": g},                     # post_ld_0_3s: 4/4
        {"tick": 400, "lanes": [k], "game": g, "sim": g},                     # post_ld_3_6s: 4/4
    ]
    with tempfile.TemporaryDirectory() as td:
        sp = pathlib.Path(td) / "stream.jsonl"
        sp.write_text('{"t":"bs","k":100,"p":6,"ld":1}\n{"t":"bs","k":120,"p":6}\n', encoding="utf-8")
        res = bss.score_load(truth, views, sp)
        verify(res["applicable"] and res["ld_end_tick"] == 100, f"load finds ld_end_tick=100 ({res})")
        verify(res["phases"]["during_ld"]["visible_pct"] == 25.0, "during_ld bucket 25%")
        verify(res["phases"]["post_ld_0_3s"]["visible_pct"] == 100.0, "post_ld_0_3s bucket 100%")
        verify(res["phases"]["post_ld_3_6s"]["visible_pct"] == 100.0 and res["pass"], "post_ld_3_6s passes cleanly")


def test_walk_delegation_reader() -> None:
    with tempfile.TemporaryDirectory() as td:
        sd = pathlib.Path(td)
        (sd / "walk.json").write_text(json.dumps({"pass": True, "buckets": {"10 s and more": {"visible_pct": 99.1}}}), encoding="utf-8")
        res = bss.evaluate_spot("", ROOT, {"id": "w", "at": [0, 0]}, sd, ("walk",), [])
        verify(res["pass"] and res["aspects"]["walk"]["buckets"]["10 s and more"]["visible_pct"] == 99.1,
               "evaluate_spot reads walk.json cleanly")


def test_verify_stream_focus() -> None:
    with tempfile.TemporaryDirectory() as td:
        tdp = pathlib.Path(td)
        # 1) Clean single-focus stream passes.
        good = tdp / "good.jsonl"
        good.write_text(
            '{"t":"bs","k":10,"fx":-15872,"fy":-6656,"fr":45}\n'
            '{"t":"bs","k":16,"fx":-15872,"fy":-6656,"fr":160}\n',
            encoding="utf-8",
        )
        bss._verify_stream_focus(good, (-62.0, -26.0), "good_spot")
        verify(True, "_verify_stream_focus passes clean single-focus stream")

        # 2) Dual-client same-tick interleaving raises SystemExit.
        dual = tdp / "dual.jsonl"
        dual.write_text(
            '{"t":"bs","k":10,"fx":-15872,"fy":-6656,"fr":45}\n'
            '{"t":"bs","k":10,"fx":0,"fy":0,"fr":22}\n',
            encoding="utf-8",
        )
        raised_dual = False
        try:
            bss._verify_stream_focus(dual, (-62.0, -26.0), "dual_spot")
        except SystemExit:
            raised_dual = True
        verify(raised_dual, "_verify_stream_focus catches dual-focus same-tick interleaving")

        # 3) Wrong-focus coordinates raises SystemExit.
        wrong = tdp / "wrong.jsonl"
        wrong.write_text(
            '{"t":"bs","k":10,"fx":-45056,"fy":-20480,"fr":160}\n'
            '{"t":"bs","k":16,"fx":-45056,"fy":-20480,"fr":160}\n',
            encoding="utf-8",
        )
        raised_wrong = False
        try:
            bss._verify_stream_focus(wrong, (-80.0, 176.0), "wrong_spot")
        except SystemExit:
            raised_wrong = True
        verify(raised_wrong, "_verify_stream_focus catches wrong-focus coordinates")


def main() -> int:
    test_spots_catalog()
    test_vacuums_detector()
    test_unison_pockets_and_motion()
    test_load_bucketer()
    test_walk_delegation_reader()
    test_verify_stream_focus()
    if failures:
        print(f"belt_sim_suite tests: {len(failures)} FAILED")
        return 1
    print("all belt_sim_suite tests passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
