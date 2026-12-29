#!/usr/bin/env python3
"""The dead biters and burst spitters of creature_corpses.py, without Factorio: a cut body is closed again, both packs have
every fall's numbers and the models made from them, a corpse is no longer than Factorio's, and the living model falls into
the pose its corpse lies in.

    python tools/models/test_creature_corpses.py
"""
import json
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import creature_corpses as cc  # noqa: E402
import spitter  # noqa: E402

LONGEST = 4.4   # tiles; Factorio's outlines are 2.5 to 4.2 across, the whole body on its belly was as long upright as 4.3
SHORTEST = 1.8
BUDGET = 10500  # specs.py
failures = []


def expect(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failures.append(what)


def open_edges(f):
    edges = np.sort(np.vstack((f[:, [0, 1]], f[:, [1, 2]], f[:, [2, 0]])), axis=1)
    return int((np.unique(edges, axis=0, return_counts=True)[1] == 1).sum())


def main():
    # A box cut across: what is kept has one hole, its rim in order, the cap turned to the missing half.
    corners = np.array([(x, y, z) for x in (-1., 1.) for y in (-1., 1.) for z in (-1., 1.)])
    sides = np.array([(0, 1, 3), (0, 3, 2), (4, 6, 7), (4, 7, 5), (0, 4, 5), (0, 5, 1), (2, 3, 7), (2, 7, 6), (0, 2, 6), (0, 6, 4), (1, 5, 7), (1, 7, 3)])
    box = "flesh_spitter", corners, sides, np.zeros((8, 2)), np.ones((8, 3))
    for front in (False, True):
        half, rims = cc.cut(box, 0.25, front)
        z = half[1][:, 2]
        expect(np.isclose(z.max() if front else z.min(), 0.25) and np.isclose(z.min() if front else z.max(), -1.0 if front else 1.0),
               "a box's %s half ends at the cut (%.2f to %.2f)" % ("front" if front else "rear", z.min(), z.max()))
        expect(len(rims) == 1 and len(rims[0]) >= 4 and np.allclose(rims[0][:, 2], 0.25), "with one hole there")
        lumps = cc.torn(rims, "flesh_spitter", 1 if front else -1, np.random.default_rng(1))
        expect(len(lumps) == 1 and open_edges(lumps[0][2]) == 0 and spitter.signed_volume(lumps[0][1], lumps[0][2]) > 0, "closed by a lump of flesh")
        beyond = lumps[0][1][:, 2].max() - 0.25 if front else 0.25 - lumps[0][1][:, 2].min()
        expect(beyond > 0.3, "that hangs out of it (%.2f tiles)" % beyond)
    # A leg stays whole on the side of its hip.
    leg = "flesh_leg", corners, sides, np.column_stack((np.full(8, 3.0), (corners[:, 2] + 1) / 2)), np.ones((8, 3))
    kept, gone = cc.cut(leg, 0.25, True)[0], cc.cut(leg, 0.25, False)[0]
    expect(kept is not None and len(kept[2]) == 12 and gone is None, "a leg goes whole with its hip")

    with open(cc.FITS, encoding="utf-8") as f:
        fits = json.load(f)
    with open(cc.FALLS, encoding="utf-8") as f:
        falls = json.load(f)
    for pack in ("placeholders", "wube3dp"):
        for family in ("spitter", "biter"):
            corpse = cc.Corpse(family, cc.rig_of(family), cc.pieces(family, pack))
            expect(len(corpse.parts) == (2 + cc.SHREDS if family == "spitter" else 1), "%s %s: in %d pieces" % (pack, family, len(corpse.parts)))
            for v in range(4):
                name = "big-%s-corpse%s" % (family, "-%d" % v if v else "")
                kept = fits.get(pack, {}).get(name)
                expect(kept is not None and set(kept) <= set(corpse.names), "%s %s: its numbers are kept" % (pack, name))
                if kept is None:
                    continue
                x = dict({n: 0.0 for n in corpse.names}, **kept)
                groups = corpse.groups(x)
                points = np.concatenate([g[1] for g in groups])
                long = float(np.ptp(points[:, [0, 2]], axis=0).max())
                expect(SHORTEST < long < LONGEST and abs(points[:, 1].min()) < 1e-6 and np.isfinite(points).all(),
                       "%s %s: %.1f tiles long, on the ground" % (pack, name, long))
                expect(sum(len(g[2]) for g in groups) <= BUDGET, "%s %s: %d triangles" % (pack, name, sum(len(g[2]) for g in groups)))
                raw = open(os.path.join(cc.PACKS, pack, name + ".glb"), "rb").read(4000)
                expect(b"creature_corpses.py" in raw or b"creature_corpses.py" in open(os.path.join(cc.PACKS, pack, name + ".glb"), "rb").read(),
                       "%s %s: the model is this tool's" % (pack, name))
                if pack == "placeholders":
                    legs = [[round(x["%s.%s" % (l["name"], k)], 4) for k in ("swing", "lift", "knee")] for l in corpse.limbs]
                    expect(falls[name]["legs"] == legs and falls[name]["scale"] == round(x["scale"], 4), "%s: the living one falls into it" % name)
    for name in fits["placeholders"]:  # the living model of either pack falls by one table
        ours, prints = (fits[p][name] for p in ("placeholders", "wube3dp"))
        expect(abs(ours.get("roll", 0.0) - prints.get("roll", 0.0)) < 0.4 and abs(ours.get("yaw", 0.0) - prints.get("yaw", 0.0)) < 0.3,
               "%s: both packs' lie on the same side" % name)
    # The dead worm (worm.py) lies flat, head to the south-east as in worm-die-burrowed-01; pointing up at the camera it
    # had Factorio's outline and looked alive.
    x, y, z, w = falls["big-worm-turret-corpse"]["turn"]
    head = np.array([2 * (x * y - z * w), 1 - 2 * (x * x + z * z), 2 * (y * z + x * w)])  # where its up points
    expect(abs(head[1]) < 0.15 and head[0] > 0.3 and head[2] > 0.3, "the dead worm lies flat: its head points to %s" % np.round(head, 2))
    print("%d failures" % len(failures))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
