#!/usr/bin/env python3
"""Cozy's turrets, put together from cozy_kit's parts.

A turret keeps the skeleton, pivots and clip of the model Zenith ships (placeholders, GPL-3.0, through
cozy_kit.redress): each part below is built where it stands at rest and given to the joint that moves it.
"""

import math
import os

import build_cozy_pack as pack
import cozy_kit as kit
from cozy_kit import Kit

kit.PALETTE.update({
    "guard": ("#E2B04E", 0.80, 0.00), "guard_dark": ("#B07F33", 0.82, 0.00),
    "gunmetal": ("#5D6775", 0.66, 0.10), "gunmetal_light": ("#97A3B0", 0.62, 0.12),
})


def build_gun_turret(path):
    """Joints: 0 the base, 1 the turning plate and column, 2 the gun (it tips about y 1.87), 3 the flash (empty)."""
    k = Kit()
    # the base: a drum on four rounded feet
    k.cyl(0, 0.0, 0, 0.74, 0.12, "slate_dark", b=0.03, n=18)
    k.cyl(0, 0.10, 0, 0.66, 0.56, "guard_dark", r2=0.61, b=0.0, n=12, top=False)
    for i in range(12):
        a = math.tau * (i + 0.5) / 12
        with k.at(math.cos(a) * 0.63, 0.15, math.sin(a) * 0.63, ry=-a + math.pi * 0.5):
            k.box(0, 0, 0, 0.235, 0.45, 0.07, "guard", b=0.022, rx=-0.09)
    k.lathe(0, 0.62, 0, [(0.62, 0.0), (0.70, 0.015), (0.70, 0.10), (0.675, 0.125), (0.56, 0.125), (0.55, 0.06)], "cream", n=20, top=False, edge_bands=(2,), foot=1.0)
    k.cyl(0, 0.62, 0, 0.56, 0.06, "ink", b=0.0, n=18, foot=1.0)
    for i in range(8):
        a = math.tau * (i + 0.5) / 8
        k.bolt(math.cos(a) * 0.62, math.sin(a) * 0.62, 0.032, "brass", y=0.745)
    for x in (-1, 1):
        for z in (-1, 1):
            turn = math.atan2(x, z)
            with k.at(x * 0.60, 0, z * 0.47, ry=turn):
                k.box(0, 0.0, 0.10, 0.30, 0.10, 0.42, "slate_dark", b=0.03)
                k.box(0, 0.08, 0.02, 0.17, 0.44, 0.26, "guard", b=0.03, taper=(0.9, 0.45), rx=-0.18)
                k.bolt(0, 0.23, 0.045, "brass", y=0.10)
    with k.joint(1):
        k.gear(0, 0.70, 0, 0.545, 0.09, "gunmetal_light", teeth=22, hub=None, depth=0.10, b=0.012)
        k.cyl(0, 0.79, 0, 0.42, 0.07, "cream", b=0.025, n=16, foot=1.0)
        k.slab(0, 0.85, 0.02, 0.50, 0.66, 0.54, "gunmetal", r=0.12, b=0.02, segs=2, taper=(0.80, 0.80))
        for s in (-1, 1):
            k.box(s * 0.235, 0.86, 0.02, 0.05, 0.60, 0.26, "guard", b=0.016, rz=s * 0.075)
        with k.side("s", 0, 1.12, 0.265):
            k.panel(0, 0, 0.30, 0.30, "cream", h=0.03, r=0.05, bolts="brass")
        # the belt of rounds, from the drum below up to the box on the right
        pts = [(0.45, 0.88, 0.16), (0.60, 0.92, 0.17), (0.70, 1.04, 0.17), (0.74, 1.20, 0.17), (0.72, 1.36, 0.17), (0.66, 1.50, 0.17)]
        for i, (x, y, z) in enumerate(pts):
            lean = (1.35, 1.05, 0.45, 0.10, -0.12, -0.35)[i]
            k.box(x, y - 0.045, z, 0.05, 0.10, 0.18, "gunmetal", b=0.0, rz=-lean, bot=True, foot=1.0)
            k.cyl(x, y, z + 0.02, 0.032, 0.17, "gold", r2=0.018, b=0.0, n=6, rx=-math.pi * 0.5, foot=1.0)
    with k.joint(2):
        # housing: a rounded block with a cream brow, a stripe down its back and a hatch
        k.slab(0, 1.53, 0.05, 0.50, 0.44, 0.74, "guard", r=0.13, b=0.06, segs=3, taper=(0.86, 0.92), bot=True)
        k.box(0, 1.945, 0.06, 0.17, 0.035, 0.62, "tomato", b=0.012, foot=1.0)
        k.slab(0, 1.57, -0.33, 0.56, 0.36, 0.13, "cream", r=0.05, b=0.03, segs=2, bot=True, foot=1.0)
        k.bolts([(-0.17, 0.22), (0.17, 0.22), (-0.17, -0.10), (0.17, -0.10)], 0.026, "brass", y=1.965)
        with k.side("s", 0, 1.76, 0.405):
            k.vent(0, 0.0, 0.26, 0.20, frame="cream", slats=3, h=0.035)
        k.cyl(0, 1.965, 0.20, 0.05, 0.05, "slate_dark", b=0.0, n=8, foot=1.0)
        k.dome(0, 2.015, 0.20, 0.045, 0.05, "tomato_dark", n=8, rows=2, foot=1.0)
        # the rotary barrels
        y = 1.79
        k.cyl(0, y, -0.36, 0.155, 0.14, "gunmetal", b=0.02, n=14, rx=-math.pi * 0.5, foot=1.0)
        for i in range(6):
            a = math.tau * i / 6
            x, h = math.cos(a) * 0.092, math.sin(a) * 0.092
            k.cyl(x, y + h, -0.48, 0.036, 0.47, "gunmetal_light", b=0.0, n=7, rx=-math.pi * 0.5, top=False, foot=1.0)
            k.cyl(x, y + h, -0.945, 0.030, 0.004, "ink", b=0.0, n=7, rx=-math.pi * 0.5, foot=1.0)
        k.cyl(0, y, -0.48, 0.045, 0.44, "gunmetal", b=0.0, n=6, rx=-math.pi * 0.5, foot=1.0)
        for z, r in ((-0.64, 0.145), (-0.86, 0.15)):
            k.cyl(0, y, z, r, 0.055, "brass", b=0.014, n=14, rx=-math.pi * 0.5, bot=True, foot=1.0)
        # ammunition: an open box of rounds on the right, a closed one on the left
        for s in (-1, 1):
            k.cyl(s * 0.23, 1.74, 0.06, 0.07, 0.12, "gunmetal", b=0.0, n=8, rz=-s * math.pi * 0.5, foot=1.0)
        k.slab(0.52, 1.50, 0.14, 0.34, 0.36, 0.50, "slate_dark", r=0.05, b=0.02, segs=2, bot=True)
        k.box(0.52, 1.83, 0.14, 0.38, 0.045, 0.54, "cream", b=0.014, foot=1.0)
        for i in range(2):
            for j in range(4):
                k.cyl(0.45 + i * 0.14, 1.87, -0.025 + j * 0.11, 0.04, 0.09, "gold", b=0.0, n=7, top=False, foot=1.0)
                k.dome(0.45 + i * 0.14, 1.96, -0.025 + j * 0.11, 0.04, 0.07, "ember", n=7, rows=2, foot=1.0)
        k.slab(-0.50, 1.52, 0.10, 0.32, 0.34, 0.44, "guard_dark", r=0.05, b=0.02, segs=2, bot=True)
        k.box(-0.50, 1.84, 0.10, 0.35, 0.04, 0.47, "cream", b=0.014, foot=1.0)
        with k.side("w", 0.10, 1.69, 0.66):
            k.panel(0, 0, 0.30, 0.18, "guard", h=0.02, r=0.04, bolts="brass", bolt_r=0.018)
        with k.at(-0.50, 1.88, 0.10):
            k.handle(0, 0, 0.20, "gunmetal", out=0.05, turn=math.pi * 0.5)
    return kit.redress(os.path.join(pack.PLACEHOLDERS_DIR, "gun-turret.glb"), path, {"Mesh": k})


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    return {"gun-turret": build_gun_turret}
