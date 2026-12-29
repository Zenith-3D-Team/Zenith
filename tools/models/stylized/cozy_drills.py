#!/usr/bin/env python3
"""Cozy's electric mining drill with its fluid pipes, and the small wooden pole. Sizes are in tiles, north is -Z."""

import math

import numpy as np

import cozy_kit as kit
import cozy_pipes
from cozy_kit import Kit, Node


def _legs(k):
    """Four splayed legs on round feet, joined by a low frame."""
    for s in (-1, 1):
        k.box(0, 0.05, s * 1.26, 2.40, 0.15, 0.20, "slate_dark", b=0.03, bot=True)
        k.box(s * 1.26, 0.05, 0, 0.20, 0.15, 2.40, "slate_dark", b=0.03, bot=True)
    for x in (-1, 1):
        for z in (-1, 1):
            k.slab(x * 1.22, 0.0, z * 1.22, 0.50, 0.24, 0.50, "iron", r=0.12, b=0.04, segs=2)
            k.bolts([(x * 1.22 + a * 0.16, z * 1.22 + b * 0.16) for a in (-1, 1) for b in (-1, 1)], 0.028, "brass", y=0.24, n=5)
            foot, top = np.array([x * 1.20, 0.20, z * 1.20]), np.array([x * 0.84, 1.30, z * 0.84])
            k.tube([foot, top], 0.135, "sky", n=10, r2=0.115, caps=False)
            at = lambda f: foot * (1 - f) + top * f
            for f in (0.12, 0.80):
                k.tube([at(f), at(f + 0.09)], 0.158, "cream", n=10)
            k.tube([at(0.30) + (-x * 0.16, 0.0, 0.0), at(0.72) + (-x * 0.13, 0.0, 0.0)], 0.035, "iron_light", n=6)


def _auger(k):
    """The drill: a steel shaft with a golden screw, its tip in a heap of earth."""
    k.dome(0, 0.0, 0, 0.62, 0.16, "earth", n=14, rows=3)
    for i, (r, a, s) in enumerate(((0.55, 0.5, 0.13), (0.60, 2.1, 0.10), (0.52, 3.4, 0.12), (0.58, 5.0, 0.09))):
        k.box(math.cos(a) * r, 0.03, math.sin(a) * r, s, s * 0.8, s * 0.9, "earth_light" if i % 2 else "earth", b=s * 0.25, ry=a * 3.0)
    k.cyl(0, 0.08, 0, 0.11, 1.20, "iron", b=0.0, n=10, top=False)
    turns, steps, low, high = 3.0, 30, 0.12, 1.16
    ang = np.linspace(0.0, math.tau * turns, steps + 1)
    y = np.linspace(low, high, steps + 1)
    wide = np.interp(y, [0.12, 0.45, 1.16], [0.16, 0.34, 0.37])
    rim = np.stack([np.cos(ang) * wide, y, np.sin(ang) * wide], axis=1)
    core = np.stack([np.cos(ang) * 0.10, y, np.sin(ang) * 0.10], axis=1)
    top, side = [], []
    drop = np.array([0.0, 0.055, 0.0])
    for i in range(steps):
        a, b, c, d = core[i], rim[i], rim[i + 1], core[i + 1]
        top += [(a, d, c), (a, c, b), (a - drop, b - drop, c - drop), (a - drop, c - drop, d - drop)]
        side += [(b, c, c - drop), (b, c - drop, b - drop)]
    k.flat(top, "gold", kit.PLAIN)
    k.flat(side, "gold", 1.0)
    k.cyl(0, 0.98, 0, 0.44, 0.26, "slate_dark", r2=0.52, b=0.0, n=14)


def _deck(k):
    """The platform with the motor, a drum at each side and the console to the south."""
    k.slab(0, 1.18, 0, 2.10, 0.10, 2.10, "slate_dark", r=0.26, b=0.0, segs=2, bot=True)
    k.slab(0, 1.26, 0, 2.16, 0.22, 2.16, "sky", r=0.28, b=0.05, segs=3)
    k.panel(0, 0, 1.76, 1.76, "steel_soft", h=0.02, r=0.20, y=1.478)
    k.bolts([(x * 0.94, z * 0.94) for x in (-1, 1) for z in (-1, 1)], 0.045, "brass", y=1.48)
    for face in "ew":
        with k.side(face, 0, 1.37, 1.08):
            k.hazard(0, 0, 1.20, 0.10)
    # motor: a cream drum with vents all round, a steel ring and the light it had
    k.lathe(0, 1.48, 0, [(0.60, 0.0), (0.60, 0.07), (0.56, 0.10)], "slate_dark", n=16, foot=1.0, edge_bands=(1,))
    k.cyl(0, 1.56, 0, 0.53, 0.34, "cream", r2=0.48, b=0.05, n=16)
    for i in range(8):
        a = math.tau * (i + 0.5) / 8
        with k.at(math.cos(a) * 0.512, 1.71, math.sin(a) * 0.512, ry=-a), k.at(rz=-math.pi * 0.5 + 0.14):
            k.panel(0, 0, 0.17, 0.15, "slate_dark", h=0.014, r=0.03, segs=1)
    k.lathe(0, 1.88, 0, [(0.40, 0.0), (0.40, 0.05), (0.37, 0.075), (0.30, 0.075), (0.29, 0.03)], "brass", n=16, top=False, foot=1.0, edge_bands=(1,))
    k.cyl(0, 1.885, 0, 0.30, 0.03, "ink", b=0.0, n=16, foot=1.0)
    k.dome(0, 1.90, 0, 0.275, 0.17, "sky_glow", n=12, rows=3, foot=1.0)
    for s in (-1, 1):
        k.cyl(s * 0.80, 1.66, -0.42, 0.17, 0.84, "sage", b=0.045, n=12, rx=math.pi * 0.5, bot=True)
        for z in (-0.26, 0.20):
            k.cyl(s * 0.80, 1.66, z - 0.03, 0.182, 0.06, "cream", b=0.0, n=12, rx=math.pi * 0.5, bot=True)
        k.box(s * 0.80, 1.48, 0.0, 0.22, 0.10, 0.70, "slate_dark", b=0.0)
        k.tube([(s * 0.80, 1.78, 0.28), (s * 0.74, 1.93, 0.36), (s * 0.52, 1.90, 0.30), (s * 0.42, 1.80, 0.24)], 0.04, "ink", n=7, bend=2, caps=False)
    k.slab(0, 1.47, 0.80, 0.80, 0.18, 0.36, "cream", r=0.07, b=0.03, segs=2)
    k.panel(0, 0.80, 0.66, 0.24, "slate_dark", h=0.016, r=0.04, y=1.648)
    k.gauge(-0.17, 0.80, 0.085, y=1.662, n=10)
    k.lamp(0.05, 0.80, 0.035, "tomato", "iron", y=1.662, n=6)
    k.lamp(0.18, 0.80, 0.035, "mint_bright", "iron", y=1.662, n=6)


def _chute(k):
    """Where the ore comes out, to the north: a golden trough on two struts."""
    slope = -0.30
    with k.at(0, 0.93, -1.10, rx=slope):
        k.box(0, 0.0, 0, 0.62, 0.05, 1.00, "gold", b=0.012, bot=True)
        k.box(0, 0.05, 0, 0.50, 0.012, 1.00, "ink", b=0.0, foot=1.0)
        for s in (-1, 1):
            k.box(s * 0.30, 0.0, 0, 0.07, 0.24, 1.00, "gold", b=0.018, bot=True)
            for z in (-0.35, 0.05):
                with k.side("e" if s > 0 else "w", -s * z, 0.12, 0.335):
                    k.bolt(0, 0, 0.028, "cream", n=5)
        k.box(0, 0.20, 0.28, 0.67, 0.07, 0.34, "sky", b=0.02, bot=True)
    for s in (-1, 1):
        k.tube([(s * 0.24, 0.16, -1.26), (s * 0.24, 0.78, -1.32)], 0.04, "slate_dark", n=6)


def build_electric_drill():
    k = Kit()
    _legs(k)
    _auger(k)
    _deck(k)
    _chute(k)
    return k


def build_wet_pipes():
    """The pipes a drill shows while it takes fluid: openings in the middle of its west, east and south sides."""
    k = Kit()
    y, r = cozy_pipes.PIPE_Y, 0.17
    around = [(math.cos(a) * 1.06, y, math.sin(a) * 1.06) for a in np.linspace(0.0, math.pi, 17)]
    ends = [(1.06, y, -0.42), (1.04, 0.36, -0.60), (1.04, 0.0, -0.64)]  # north of the bend it goes into the ground
    k.tube([(-x, h, z) for x, h, z in ends[::-1]] + around[::-1] + ends, r, "steel_soft", n=10, caps=False)
    for face in "wes":
        with k.side(face, 0.0, y, 1.0):
            k.lathe(0, 0, 0, [(r, 0.0), (r, 0.25), (0.28, 0.32), (0.28, 0.40)], "steel_soft", n=14, top=False, foot=1.0)
            f = cozy_pipes.FLANGE_R
            k.lathe(0, 0, 0, [(0.28, 0.40), (f, 0.415), (f, 0.485), (f - 0.015, 0.5), (0.26, 0.5)], "sky", n=14, top=False, foot=1.0, edge_bands=(2,))
            k.flat([[(0, 0.497, 0), *q] for q in kit._fan(0, 0.497, 0, 0.27, 14)], "ink", 0.6)
            for i in range(6):
                a = math.tau * (i + 0.5) / 6
                with k.at(math.cos(a) * 0.34, 0.409, math.sin(a) * 0.34, rx=math.pi):
                    k.bolt(0, 0, 0.028, "brass", h=0.024, n=5)
    for a in (0.45, 1.12, 2.02, 2.69):
        x, z = math.cos(a) * 1.06, math.sin(a) * 1.06
        with k.at(x, y, z, ry=-a), k.at(rx=math.pi * 0.5):
            k.lathe(0, 0, 0, [(r, -0.055), (r * 1.18, -0.035), (r * 1.18, 0.035), (r, 0.055)], "brass", n=10, top=False, foot=1.0, edge_bands=(0, 2))
        k.box(x, 0.0, z, 0.13, y - 0.12, 0.13, "slate_dark", b=0.0, taper=0.8)
    return k


def build_small_pole():
    """A slightly crooked wooden post with a crossarm, three glass insulators and a stone collar at its foot."""
    k = Kit()
    k.lathe(0, 0, 0, [(0.20, 0.0), (0.19, 0.10), (0.14, 0.19)], "stone", n=8, foot=0.85, edge_bands=(1,))
    k.tube([(0.0, 0.05, 0.0), (0.018, 1.3, 0.008), (-0.010, 2.6, -0.006), (0.0, 3.88, 0.0)], 0.115, "plank", n=9, r2=0.085, caps=True)
    k.cyl(0, 3.86, 0, 0.10, 0.06, "plank_dark", b=0.02, n=9)
    for y, r in ((0.62, 0.122), (3.74, 0.101)):
        k.cyl(0, y, 0, r, 0.06, "slate_dark", b=0.0, n=9, foot=1.0)
    # the wires hang from the tops of these insulators (client/scripts/world/wires.gd, POLE_POINTS)
    k.box(0.04, 3.69, -0.15, 0.98, 0.115, 0.11, "wood", b=0.022, bot=True)
    for s in (-1, 1):
        k.tube([(s * 0.05, 3.18, -0.085), (0.04 + s * 0.36, 3.71, -0.15)], 0.028, "plank_dark", n=5, caps=False)
    for x in (-0.38, 0.02, 0.46):
        k.lathe(x, 3.80, -0.17, [(0.045, 0.0), (0.075, 0.03), (0.05, 0.065), (0.075, 0.10), (0.05, 0.14), (0.025, 0.17)], "sky_light", n=8, foot=1.0)
    with k.side("s", 0.0, 1.62, 0.10):
        k.panel(0, 0, 0.15, 0.19, "gold", h=0.016, r=0.025, segs=1)
        k.box(0.004, 0.016, -0.03, 0.03, 0.008, 0.08, "ink", b=0.0, ry=0.45, foot=1.0)
        k.box(-0.004, 0.016, 0.03, 0.03, 0.008, 0.08, "ink", b=0.0, ry=0.45, foot=1.0)
    return k


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    makers = {"electric-mining-drill": build_electric_drill, "electric-mining-drill-wet": build_wet_pipes, "small-electric-pole": build_small_pole}
    return {name: lambda path, name=name, make=make: kit.save(path, [Node(name, make())]) for name, make in makers.items()}
