#!/usr/bin/env python3
"""Pieces the client puts on buildings where they end or meet (building_joins.gd, wagon_arms.gd), built in forge.py:

  rail-ending                Factorio's buffer stop at a track's open end, its outside to the north; the origin is the
                             rail's end point (its pictures: rails/rail/rail-endings-*.png, measured there: brackets
                             0.7 to 1.0 tiles out, the last 0.56 tile of the track, stones 0.36 past it)
  elevated-rail-ending       the elevated track's (elevated-rail-ending.png): dark red with wings, at that track's height
  pump-wagon-arm-mast        a pump's arm to a fluid wagon (pump/connector/Part_1..3.png): the post on the pump's end,
  pump-wagon-arm-boom        the covered hose from it (one tile to the north, stretched to the wagon's valve)
  pump-wagon-arm-clamp       and the claw on the valve

  python tools/model_art/building_ends.py [out dir]    (the placeholders pack without one)
"""
from pathlib import Path
import random
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import forge  # noqa: E402
import rails_ground  # noqa: E402

PACK = HERE.parents[1] / "client" / "assets" / "models" / "packs" / "placeholders"
TRACK_Z = 4.45  # rails_elevated.py: an elevated track's ballast level

# The buffer stop's parts, x east, y north (outside), z up, from the rail's end point.
BRACKET_X = 0.86
INSIDE = -0.56  # how far the brackets reach along the track


def _stop(m, z, body, panel, wedge, steel, brackets=True):
    """Brackets over both rails, the block between them with its wedge, and two sprung buffers facing the track."""
    p = m.body
    mid = INSIDE / 2 + 0.02
    for s in (-1, 1):
        x = s * BRACKET_X
        if brackets:
            p.box(steel, (x, mid, z + 0.16), (0.30, 0.60, 0.08), 0.015)
            p.box(panel, (x, mid, z + 0.24), (0.17, 0.48, 0.12), 0.02)
            for side in (-1, 1):
                p.box(steel, (x + side * 0.115, mid, z + 0.25), (0.045, 0.60, 0.20), 0.012)
            for y in (mid - 0.17, mid + 0.17):
                p.cyl("chrome", (x, y, z + 0.29), (x, y, z + 0.33), 0.035, 8)
        p.beam("iron", (s * 0.42, -0.10, z + 0.20), (s * 0.74, -0.10, z + 0.20), 0.10, 0.10)
        # A buffer: its spring and head.
        p.cyl("iron", (s * 0.20, -0.20, z + 0.27), (s * 0.20, -0.44, z + 0.27), 0.032, 8)
        for i in range(4):
            y = -0.245 - i * 0.034
            p.cyl("brass", (s * 0.20, y, z + 0.27), (s * 0.20, y - 0.018, z + 0.27), 0.066, 10)
        p.cyl("ivory", (s * 0.20, -0.44, z + 0.27), (s * 0.20, -0.49, z + 0.27), 0.060, 10, 0.045)
    # The block, wider at its foot.
    profile = [(-0.50, 0.12), (0.50, 0.12), (0.46, 0.34), (0.34, 0.45), (-0.34, 0.45), (-0.46, 0.34)]
    p.prism(body, [(x, 0.03, z + h) for x, h in profile], (0, -0.24, 0))
    p.box("black", (0, -0.09, z + 0.12), (1.36, 0.20, 0.08), 0.01)
    p.prism(wedge, [(-0.07, -0.20, z + 0.45), (0.07, -0.20, z + 0.45), (0.055, 0.02, z + 0.45), (0, 0.09, z + 0.45),
                    (-0.055, 0.02, z + 0.45)], (0, 0, 0.075))
    p.box(panel, (0, -0.40, z + 0.27), (0.60, 0.055, 0.09), 0.012)
    p.cyl("black", (0, -0.22, z + 0.22), (0, INSIDE, z + 0.22), 0.04, 8)


def rail_ending():
    m = forge.Model("rail-ending")
    _stop(m, 0.0, "gunmetal", "red", "terracotta", "rustic_steel")
    p = m.body
    # The ballast runs out past the end.
    half, top = rails_ground.BED_HALF - 0.04, rails_ground.BED_Z
    for a, b in ((-half, 0.0), (0.0, half)):
        p.prism("rail_ballast", [(a, 0.0, 0.0), (a, 0.30, 0.0), (a, 0.0, top)], (b - a, 0, 0))
    rng = random.Random(0xB0FF)
    for _ in range(46):
        x, y = rng.uniform(-0.98, 0.98), rng.uniform(0.02, 0.36)
        rails_ground._add_stone_chip(p, x, y, max(0.0, top * (1 - y / 0.30)), rng.uniform(0.045, 0.085), rng)
    return m


def elevated_rail_ending():
    m = forge.Model("elevated-rail-ending")
    _stop(m, TRACK_Z, "rustic_red", "rustic_red", "rustic_steel", "gunmetal", brackets=False)
    p = m.body
    # Wings folded down over both edges of the deck, a roll at their lower end.
    for s in (-1, 1):
        plate = [(s * 0.44, 0.02, TRACK_Z + 0.36), (s * 0.44, -0.22, TRACK_Z + 0.36),
                 (s * 1.02, -0.56, TRACK_Z + 0.22), (s * 1.02, -0.10, TRACK_Z + 0.22)]
        p.prism("rustic_red", plate, (0, 0, 0.05))
        p.cyl("rustic_steel", (s * 1.01, -0.60, TRACK_Z + 0.25), (s * 1.01, -0.08, TRACK_Z + 0.25), 0.065, 10)
        for x, y, h in ((0.66, -0.12, 0.32), (0.82, -0.20, 0.28), (0.82, -0.34, 0.28)):
            p.cyl("iron", (s * x, y, TRACK_Z + h), (s * x, y, TRACK_Z + h + 0.06), 0.035, 8)
    return m


def _hose(p, a, b, r, step):
    """A ribbed copper hose between two points."""
    p.cyl("hose_brown", a, b, r * 0.82, 10)
    d = forge.sub(b, a)
    length = forge.dot(d, d) ** 0.5
    way = forge.mul(d, 1 / length)
    n = max(1, int(length / step))
    for i in range(n):
        at = forge.add(a, forge.mul(way, (i + 0.25) * length / n))
        p.cyl("rustic_copper", at, forge.add(at, forge.mul(way, 0.5 * length / n)), r, 10)


def arm_mast():
    """From the pump's end (z 0.70) up to the boom's hinge at z 2.80, the hose in its middle."""
    m = forge.Model("pump-wagon-arm-mast")
    p = m.body
    p.cyl("rustic_steel", (0, 0, 0.62), (0, 0, 0.80), 0.27, 14)
    for s in (-1, 1):
        p.box("jacket", (s * 0.17, 0, 1.75), (0.07, 0.22, 2.02), 0.015)
        p.cyl("chrome", (s * 0.15, 0, 2.80), (s * 0.25, 0, 2.80), 0.055, 10)
    p.box("jacket", (0, -0.12, 1.55), (0.30, 0.04, 1.55), 0.01)
    _hose(p, (0, 0, 0.80), (0, 0, 2.72), 0.115, 0.09)
    p.cyl("brass", (-0.13, 0, 2.80), (0.13, 0, 2.80), 0.13, 12)
    return m


def arm_boom():
    """One tile to the north from the hinge (the origin), a trough with the hose in it."""
    m = forge.Model("pump-wagon-arm-boom")
    p = m.body
    for s in (-1, 1):
        p.box("jacket", (s * 0.155, 0.5, 0.0), (0.05, 1.0, 0.17), 0.012)
    p.box("jacket", (0, 0.5, -0.085), (0.30, 1.0, 0.03))
    _hose(p, (0, 0, 0.01), (0, 1.0, 0.01), 0.105, 0.09)
    return m


def arm_clamp():
    """On the boom's end (the origin): the elbow, the pipe down to the valve 0.36 below and its claws."""
    m = forge.Model("pump-wagon-arm-clamp")
    p = m.body
    p.cyl("brass", (-0.17, 0, 0), (0.17, 0, 0), 0.14, 12)
    p.cyl("black", (0, 0, 0), (0, 0, -0.26), 0.085, 12)
    p.cyl("rustic_steel", (0, 0, -0.24), (0, 0, -0.30), 0.15, 12)
    for x, y in ((1, 0), (-1, 0), (0, 1), (0, -1)):
        p.beam("rustic_steel", (x * 0.14, y * 0.14, -0.26), (x * 0.20, y * 0.20, -0.36), 0.05, 0.05, (y, x, 0.0))
    return m


MODELS = {"rail-ending": rail_ending, "elevated-rail-ending": elevated_rail_ending, "pump-wagon-arm-mast": arm_mast,
          "pump-wagon-arm-boom": arm_boom, "pump-wagon-arm-clamp": arm_clamp}


def validate():
    """Bounds and triangles by model name; the parts stay where the client puts them."""
    out = {}
    for name, make in MODELS.items():
        m = make()
        pts = [v[0] for part in m.parts for verts, _ in part.groups.values() for v in verts]
        lo, hi = [min(q[i] for q in pts) for i in range(3)], [max(q[i] for q in pts) for i in range(3)]
        tris = sum(len(idx) // 3 for part in m.parts for _, idx in part.groups.values())
        assert len(m.parts) == 1 and m.parts[0].name == "body", name
        assert tris < 6000, (name, tris)
        if name.endswith("rail-ending"):
            assert -1.12 < lo[0] and hi[0] < 1.12 and -0.45 < lo[2] and hi[2] < 0.66, (name, lo, hi)
        out[name] = (tris, [round(v, 3) for v in lo], [round(v, 3) for v in hi])
    return out


if __name__ == "__main__":
    out_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else PACK
    for model_name, facts in validate().items():
        MODELS[model_name]().save(out_dir / f"{model_name}.glb")
        print(model_name, *facts)
