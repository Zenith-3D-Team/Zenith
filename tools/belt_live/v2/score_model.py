#!/usr/bin/env python3
"""Score tools/belt_live/model.py against straight, curve, and underground corpus scenes.

Imports tools/belt_live/model.py and tools/belt_live/topo.py untouched.
Defines V2Topo (a subclass of topo.Topo) to stitch underground-belt input surface
lanes (#1/#2) to their hidden underground lanes (#3/#4) while ignoring unused
underground-belt output lanes (#3/#4), and also reports raw topo.Topo scores
so the underground stitching quirk in topo.py is explicitly documented.
"""
from __future__ import annotations

import argparse
import collections
import pathlib
import sys
from dataclasses import dataclass
from typing import Any

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[2]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(REPO / "tools" / "belt_live"))

import corpus  # noqa: E402
import model  # noqa: E402
import topo  # noqa: E402

SCORABLE_CATEGORIES = {"straight_packed", "stop_go", "curves", "undergrounds", "curve_ug_mix"}


class V2Topo(topo.Topo):
    """Topo subclass that properly joins underground-belt surface (#1/#2) to underground (#3/#4)."""

    @staticmethod
    def _joins(a: list[Any], b: list[Any]) -> bool:
        if a[2] == "underground-belt" and a[3] == "output" and a[5] in (3, 4):
            return False
        if b[2] == "underground-belt" and b[3] == "output" and b[5] in (3, 4):
            return False
        if a[0] == b[0]:
            return (
                a[2] == "underground-belt"
                and a[3] == "input"
                and b[2] == "underground-belt"
                and b[3] == "input"
                and (a[5] + 2 == b[5])
            )
        if a[2] == "splitter" and a[5] <= 4:
            return False
        if b[2] == "splitter" and b[5] > 4:
            return False
        return True


@dataclass
class ScoreResult:
    scene: str
    category: str
    tier: str
    ticks: int
    item_ticks: int
    right: int
    wrong: int
    first_wrong_tick: int | None
    sample_mismatches: list[str]
    topo_kind: str

    @property
    def exact_pct(self) -> float:
        total = self.right + self.wrong
        return 100.0 if total == 0 else 100.0 * self.right / total


def _wire_sinks(sc: corpus.CorpusScene, T: topo.Topo, M: model.Model) -> None:
    """Configure front sinks for loader-terminated lines (and end-taker inserters if any)."""
    end_units = set()
    for ent in sc.entities:
        if ent.get("type") == "inserter" and sc.category == "stop_go":
            # Stop-go inserter scene removes front item at the belt's end via inserter
            end_units.add(ent["unit_number"])

    for s in T.segs:
        f = sc.lanes[s.lanes[0] - 1]
        if f[2] in ("loader", "loader-1x1") and f[3] == "input":
            M.sink(s.id)
        elif sc.category == "stop_go" and end_units:
            # Check if an inserter picks from this front belt piece
            pt0, ptlen = f[7], f[9]
            cx = (pt0[0] + ptlen[0]) / 512.0
            cy = (pt0[1] + ptlen[1]) / 512.0
            for ent in sc.entities:
                if ent.get("type") == "inserter":
                    px, py = ent.get("inserter_pickup_position", [0, 0])
                    if abs(px - cx) < 0.75 and abs(py - cy) < 0.75:
                        M.sink(s.id)
                        break


def score_scene(
    sc: corpus.CorpusScene,
    *,
    use_v2_topo: bool = True,
    mode: str = "free",
    explain: int = 3,
) -> ScoreResult:
    """Score tools/belt_live/model.py against one CorpusScene."""
    rec = sc.to_det_rec()
    T = V2Topo(rec) if use_v2_topo else topo.Topo(rec)
    M = model.Model(T)
    _wire_sinks(sc, T, M)

    W = T.where()
    M.load(T.items(sc.rows[0]))

    right = 0
    wrong = 0
    first_wrong: int | None = None
    samples: list[str] = []

    for i in range(1, len(sc.rows)):
        now = sc.ticks[i]
        if mode == "step":
            M.load(T.items(sc.rows[i - 1]))
        gn = W[i]
        M.game_next = gn

        have: set[int] = set()
        for s in M.segs.values():
            M.step_seg(s, now, gn)
        for s in M.segs.values():
            s.items.sort()
            for it in s.items:
                have.add(it[1])

        # New items spawned at a line's back (output loaders / script feeds)
        prev = W[i - 1]
        for uid, (sg, pos) in gn.items():
            if uid not in prev and uid not in have:
                M.segs[sg].items.append([pos, uid, -1])
                M.segs[sg].items.sort()

        mine = {it[1]: (s.id, it[0]) for s in M.segs.values() for it in s.items}
        bad = [(uid, g, mine.get(uid)) for uid, g in gn.items() if mine.get(uid) != g]
        extra = [(uid, pos) for uid, pos in mine.items() if uid not in gn]

        right += len(gn) - len(bad)
        wrong += len(bad) + len(extra)
        if (bad or extra) and first_wrong is None:
            first_wrong = now
        if (bad or extra) and len(samples) < explain:
            parts = [f"u{u}:game=S{g[0]}@{g[1]} model={m}" for u, g, m in bad[:2]]
            if extra:
                parts.append(f"extra={len(extra)}")
            samples.append(f"t={now}({len(bad)} bad, {len(extra)} extra): " + ", ".join(parts))

    return ScoreResult(
        scene=sc.scene,
        category=sc.category,
        tier=sc.tier,
        ticks=len(sc.ticks),
        item_ticks=right + wrong,
        right=right,
        wrong=wrong,
        first_wrong_tick=first_wrong,
        sample_mismatches=samples,
        topo_kind="V2Topo" if use_v2_topo else "topo.Topo",
    )


def score_all(
    corpus_dir: pathlib.Path | None = None,
    *,
    categories: set[str] | None = None,
    use_v2_topo: bool = True,
    mode: str = "free",
) -> list[ScoreResult]:
    """Score all indexed scenes matching categories."""
    cats = categories or SCORABLE_CATEGORIES
    idx = corpus.load_index()
    cdir = corpus_dir or corpus.default_corpus_dir()
    results: list[ScoreResult] = []
    for entry in idx.get("scenes", []):
        if entry.get("category") not in cats:
            continue
        p = corpus.resolve_scene_path(entry, cdir)
        sc = corpus.load(p)
        results.append(score_scene(sc, use_v2_topo=use_v2_topo, mode=mode))
    return results


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--raw-topo", action="store_true", help="also score with raw topo.Topo (no underground stitch)")
    ap.add_argument("--mode", default="free", choices=["free", "step"])
    ap.add_argument("--only", default="", help="comma-separated scene names")
    a = ap.parse_args()

    only = {x.strip() for x in a.only.split(",") if x.strip()}
    idx = corpus.load_index()
    cdir = corpus.default_corpus_dir()

    print(f"{'scene':28s} {'tier':8s} {'ticks':6s} {'item-ticks':10s} {'wrong':8s} {'exact%':8s} {'first_bad'}")
    tot_r = tot_w = 0
    for entry in idx.get("scenes", []):
        if entry.get("category") not in SCORABLE_CATEGORIES:
            continue
        if only and entry["scene"] not in only:
            continue
        sc = corpus.load(corpus.resolve_scene_path(entry, cdir))
        res = score_scene(sc, use_v2_topo=True, mode=a.mode)
        tot_r += res.right
        tot_w += res.wrong
        print(
            f"{res.scene:28s} {res.tier:8s} {res.ticks:6d} {res.item_ticks:10d} "
            f"{res.wrong:8d} {res.exact_pct:7.3f}% {res.first_wrong_tick}"
        )
        for s in res.sample_mismatches:
            print(f"    {s}")
        if a.raw_topo and res.category in ("undergrounds", "curve_ug_mix"):
            raw = score_scene(sc, use_v2_topo=False, mode=a.mode, explain=1)
            print(f"    [raw topo.Topo] wrong={raw.wrong}/{raw.item_ticks} ({raw.exact_pct:.3f}%) first_bad={raw.first_wrong_tick}")

    print(f"TOTAL (V2Topo): right={tot_r} wrong={tot_w} exact={100.0 * tot_r / max(1, tot_r + tot_w):.4f}%")


if __name__ == "__main__":
    main()
