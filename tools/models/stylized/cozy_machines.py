#!/usr/bin/env python3
"""Cozy's crafting machines and furnaces, put together from cozy_kit's parts.

A machine with a `working` clip keeps the clip, its nodes and their pivots from the model Zenith ships
(client/assets/models/packs/placeholders, GPL-3.0, through cozy_kit.redress); only the meshes are new.
"""

import math
import os

import numpy as np

import build_cozy_pack as pack
import cozy_kit as kit
import cozy_repaint
from cozy_kit import Kit, Node

kit.PALETTE.update({
    "blueprint": ("#5F98CC", 0.80, 0.02), "blueprint_dark": ("#406E9B", 0.82, 0.02),
    "leaf": ("#A9BE5A", 0.82, 0.00), "leaf_dark": ("#7C9040", 0.84, 0.00),
    "brick": ("#CDBFA8", 0.90, 0.00), "brick_warm": ("#D8B794", 0.90, 0.00), "brick_grey": ("#B4AB9D", 0.90, 0.00),
    "mortar": ("#7D7468", 0.94, 0.00), "soot": ("#4A454A", 0.94, 0.00),
})


def _source(name):
    return os.path.join(pack.PLACEHOLDERS_DIR, f"{name}.glb")


def _sloped_wall(k, face, half_low, half_high, y0, y1, build):
    """Runs `build` in the frame of a wall that leans in from `half_low` to `half_high` (distances from the middle)."""
    lean = math.atan2(half_low - half_high, y1 - y0)
    with k.side(face, 0.0, (y0 + y1) * 0.5, (half_low + half_high) * 0.5):
        with k.at(0, 0, 0, rx=-lean):
            build(k, (y1 - y0) / math.cos(lean))


def build_assembler_1(path):
    """Warm clay shell with cream corners; the gear train turns in an open tray, between a motor and a console."""
    body, dark, trim = "clay", "clay_dark", "cream"
    k = Kit()
    k.slab(0, 0.0, 0, 2.92, 0.16, 2.92, "slate_dark", r=0.42, b=0.04)
    low, high, y0, y1 = 1.40, 1.20, 0.14, 0.98
    k.slab(0, y0, 0, low * 2, y1 - y0, low * 2, dark, r=0.40, b=0.0, taper=high / low)
    # each wall: two panels, and something to look at in the middle
    def wall(what):
        def build(q, h):
            for s in (-1, 1):
                q.panel(s * 0.62, 0.0, 0.56, h * 0.80, body, h=0.045, r=0.07, bolts="brass", bolt_r=0.026)
            q.box(0, 0, 0, 0.62, 0.02, h * 0.86, "slate_dark", b=0.0, foot=1.0)
            what(q, h)
        return build

    def door(q, h):
        q.panel(0, 0.02, 0.50, h * 0.80, trim, h=0.06, r=0.08, y=0.0)
        q.panel(0, -0.10, 0.32, 0.24, "slate_dark", h=0.02, r=0.05, y=0.058)
        q.panel(0, -0.10, 0.25, 0.17, "ember", h=0.012, r=0.035, y=0.074, segs=2)
        q.handle(0.0, 0.17, 0.20, "brass", r=0.02, out=0.05, y=0.058)

    def vents(q, h):
        q.vent(0, 0, 0.50, h * 0.78, slats=5, frame=trim, slat="iron_light", h=0.06)

    def pipes(q, h):
        for i, c in enumerate(("brass", "sky", "brass")):
            x = (i - 1) * 0.16
            q.tube([(x, 0.05, h * 0.42), (x, 0.075, 0.1), (x, 0.075, -0.1), (x, 0.05, -h * 0.42)], 0.045, c, n=8)
        for z in (-0.16, 0.18):
            q.box(0, 0.02, z, 0.52, 0.12, 0.06, "slate_dark", b=0.012, foot=1.0)

    for face, what in (("s", door), ("e", vents), ("n", pipes), ("w", vents)):
        _sloped_wall(k, face, low, high, y0, y1, wall(what))
    # corner posts lean with the walls, with a foot and a cap
    for x in (-1, 1):
        for z in (-1, 1):
            a, b = low - 0.13, high - 0.11
            k.tube([(x * a, 0.10, z * a), (x * b, 1.02, z * b)], 0.15, trim, n=10, r2=0.13, caps=False)
            k.cyl(x * (a + 0.01), 0.06, z * (a + 0.01), 0.20, 0.12, "slate_dark", b=0.03, n=10)
            k.dome(x * b, 1.0, z * b, 0.165, 0.13, "brass", n=10, rows=3, foot=1.0)
    # the top: a cream rim round the tray
    for s in (-1, 1):
        k.box(0, 0.95, s * 1.115, 2.02, 0.15, 0.17, trim, b=0.035)
        k.box(s * 1.115, 0.95, 0, 0.17, 0.15, 2.02, trim, b=0.035)
    k.box(0, 0.965, 0, 2.10, 0.025, 2.10, "slate_dark", b=0.0, foot=1.0)
    for x in (-0.6, 0.0, 0.6):
        k.bolts([(x, -1.115), (x, 1.115), (-1.115, x), (1.115, x)], 0.03, "brass", y=1.10)
    # bearings under the moving wheels, and the rails the slide runs on
    for x, r in ((-0.696, 0.10), (-0.12, 0.14)):
        k.cyl(x, 0.95, -0.04, r, 0.05, "iron", b=0.01, n=12, foot=1.0)
    for z in (-0.165, 0.085):
        k.box(0.56, 0.955, z, 0.72, 0.05, 0.05, "iron_light", b=0.012, foot=1.0)
    k.box(0.98, 0.955, -0.04, 0.12, 0.24, 0.34, dark, b=0.03)
    # motor behind, with cooling fins and a belt of light
    k.cyl(-0.92, 1.12, -0.70, 0.20, 0.80, body, b=0.05, n=14, rz=-math.pi * 0.5, bot=True)
    for i in range(5):
        k.lathe(-0.80 + i * 0.13, 1.12, -0.70, [(0.19, 0.0), (0.225, 0.008), (0.225, 0.042), (0.19, 0.05)], "slate_dark", n=14, top=False, rz=-math.pi * 0.5, foot=1.0, edge_bands=(1,))
    k.box(-0.52, 0.95, -0.70, 0.62, 0.08, 0.34, "slate_dark", b=0.02)
    k.tube([(-0.12, 1.12, -0.78), (0.10, 1.13, -0.80), (0.20, 1.02, -0.80), (0.36, 1.02, -0.78)], 0.045, "brass", n=8, bend=3)
    k.tube([(-0.12, 1.12, -0.62), (0.12, 1.12, -0.62), (0.22, 1.02, -0.62), (0.36, 1.02, -0.62)], 0.045, "sky", n=8, bend=3)
    # the lamp's box, where the shipped model has its lamp
    k.slab(0.66, 0.95, -0.70, 0.56, 0.26, 0.44, trim, r=0.08, b=0.035)
    k.panel(0.66, -0.70, 0.30, 0.30, "slate_dark", h=0.02, r=0.05, y=1.205)
    k.lamp(0.66, -0.70, 0.075, "lime", "iron", y=1.22, n=12)
    # a fan in front on the left
    k.slab(-0.60, 0.95, 0.68, 0.62, 0.15, 0.56, body, r=0.10, b=0.035)
    k.lathe(-0.60, 1.09, 0.68, [(0.225, 0.0), (0.225, 0.035), (0.205, 0.05), (0.175, 0.05), (0.17, 0.0)], trim, n=16, top=False, foot=1.0, edge_bands=(1,))
    k.cyl(-0.60, 1.09, 0.68, 0.18, 0.008, "ink", b=0.0, n=16, foot=1.0)
    for i in range(4):
        with k.at(-0.60, 1.10, 0.68, ry=i * math.pi / 2 + 0.3):
            k.box(0.09, 0.0, 0.0, 0.13, 0.014, 0.085, "iron_light", b=0.0, rx=0.45, foot=1.0)
    k.bolt(-0.60, 0.68, 0.045, "brass", y=1.10, n=8)
    # the console in front on the right: a dial, two lamps, a warning strip
    k.slab(0.36, 0.95, 0.68, 0.92, 0.20, 0.50, trim, r=0.08, b=0.035)
    k.panel(0.36, 0.68, 0.78, 0.36, "slate_dark", h=0.018, r=0.05, y=1.147)
    k.gauge(0.12, 0.64, 0.11, y=1.163)
    k.gauge(0.38, 0.64, 0.085, y=1.163, angle=2.2, n=10)
    for i, c in enumerate(("gold", "sky_light")):
        k.lamp(0.58 + i * 0.11, 0.62, 0.028, c, "iron", y=1.163, n=6)
    k.hazard(0.50, 0.795, 0.42, 0.07, y=1.163)

    # moving parts, each in its own node's space
    pinion = Kit()
    with pinion.at(ry=-math.radians(15.0)):
        pinion.prism(0, -0.04, 0, kit.gear_outline(0.224, 12, 0.30), 0.09, "gold", b=0.012)
    pinion.cyl(0, 0.05, 0, 0.09, 0.05, trim, b=0.012, n=10, foot=1.0)
    pinion.bolt(0, 0, 0.04, "ink", y=0.10)
    pinion.bolt(0.105, 0, 0.018, "tomato", y=0.05, n=5)
    crank = Kit()
    crank.gear(0, -0.04, 0, 0.416, 0.085, "iron_light", teeth=24, hub="brass", depth=0.17, b=0.01, spokes=5, dark="slate_dark")
    crank.cyl(0.14, 0.02, 0, 0.055, 0.12, "brass", b=0.01, n=10, foot=1.0)
    crank.cyl(0.14, 0.12, 0, 0.032, 0.115, "iron", b=0.008, n=8, foot=1.0)
    crank.bolt(0.14, 0, 0.045, "tomato", y=0.222, h=0.026)
    slide = Kit()
    slide.box(0.045, -0.045, 0, 0.23, 0.12, 0.20, "tomato", b=0.022, bot=True)
    slide.cyl(0, 0.07, 0, 0.04, 0.14, "iron", b=0.0, n=8, foot=1.0)
    slide.bolt(0, 0, 0.048, "brass", y=0.21, h=0.028)
    rod = Kit()
    rod.box(0.33, -0.025, 0, 0.56, 0.05, 0.075, trim, b=0.016, bot=True)
    for x in (0.0, 0.66):
        rod.cyl(x, -0.036, 0, 0.075, 0.072, trim, b=0.014, n=12, bot=True, foot=1.0)
    return kit.redress(_source("assembling-machine-1"), path, {"body": k, "pinion_12": pinion, "crank_wheel_24": crank, "crosshead": slide, "connecting_rod": rod})


def build_tub(body, dark, trim, post, face, rivets=True):
    """The open shell of assembling machines 2 and 3: machine 1's leaning walls and corner posts around a sunken
    tray, where the works of the shipped model turn. `face(q, h, side)` fills the middle of a wall.
    `rivets=False` leaves out what a machine with fuller works has no triangles for."""
    k = Kit()
    k.slab(0, 0.0, 0, 2.92, 0.16, 2.92, "slate_dark", r=0.42, b=0.04)
    low, high, y0, y1 = 1.40, 1.23, 0.14, 1.10
    k.box(0, 0.30, 0, 2.30, 0.06, 2.30, "ink", b=0.0, foot=1.0)
    lean = math.atan2(low - high, y1 - y0)
    for i, side in enumerate("senw"):
        with k.side(side, 0.0, (y0 + y1) * 0.5, (low + high) * 0.5 - 0.075), k.at(rx=-lean):
            h = (y1 - y0) / math.cos(lean)
            k.box(0, -0.075, 0, 2.34, 0.15, h, dark, b=0.0, foot=1.0, bot=True)
            with k.at(0, 0.075, 0):
                for s in (-1, 1):
                    k.panel(s * 0.66, 0.0, 0.60, h * 0.80, body, h=0.045, r=0.07, bolts="brass" if rivets else None, bolt_r=0.026, segs=2 if rivets else 1)
                k.box(0, 0, 0, 0.66, 0.02, h * 0.86, "slate_dark", b=0.0, foot=1.0)
                face(k, h, side)
    for x in (-1, 1):
        for z in (-1, 1):
            a, b = low - 0.13, high - 0.11
            k.tube([(x * a, 0.10, z * a), (x * b, 1.16, z * b)], 0.15, post, n=10, r2=0.13, caps=False)
            k.cyl(x * (a + 0.01), 0.06, z * (a + 0.01), 0.20, 0.12, "slate_dark", b=0.03, n=10)
            k.dome(x * b, 1.14, z * b, 0.165, 0.13, "brass", n=10, rows=3 if rivets else 2, foot=1.0)
    for s in (-1, 1):
        k.box(0, 1.05, s * 1.145, 2.04, 0.13, 0.17, trim, b=0.035, bot=True)
        k.box(s * 1.145, 1.05, 0, 0.17, 0.13, 2.04, trim, b=0.035, bot=True)
    for x in (-0.7, 0.0, 0.7) if rivets else ():
        k.bolts([(x, -1.145), (x, 1.145), (-1.145, x), (1.145, x)], 0.03, "brass", y=1.18)
    return k


def _face_assembler_2(q, h, side):
    if side == "s":
        q.panel(0, 0.02, 0.52, h * 0.80, "cream", h=0.06, r=0.08)
        q.panel(0, -0.13, 0.36, 0.22, "slate_dark", h=0.02, r=0.05, y=0.058)
        q.gauge(-0.075, -0.13, 0.065, y=0.076)
        q.lamp(0.09, -0.13, 0.035, "mint_bright", "iron", y=0.076, n=6)
        q.vent(0, 0.17, 0.34, 0.22, slats=3, frame="iron_light", slat="iron", h=0.03, y=0.058)
    elif side == "n":
        for i, c in enumerate(("brass", "cream", "brass")):
            x = (i - 1) * 0.16
            q.tube([(x, 0.05, h * 0.42), (x, 0.085, 0.1), (x, 0.085, -0.1), (x, 0.05, -h * 0.42)], 0.05, c, n=8)
        for z in (-0.16, 0.18):
            q.box(0, 0.02, z, 0.54, 0.13, 0.06, "slate_dark", b=0.012, foot=1.0)
    else:
        q.vent(0, 0, 0.52, h * 0.78, slats=5, frame="cream", slat="iron_light", h=0.06)


def _face_assembler_3(q, h, side):
    if side == "s":
        q.panel(0, 0.0, 0.54, h * 0.84, "iron_light", h=0.06, r=0.08, segs=1)
        q.panel(0, -0.12, 0.42, 0.26, "screen", h=0.02, r=0.05, y=0.058, segs=1)
        for i, w in enumerate((0.26, 0.18, 0.30)):
            q.box(-0.17 + w * 0.5, 0.076, -0.185 + i * 0.065, w, 0.008, 0.026, ("mint_bright", "gold", "sky_light")[i], b=0.0, foot=1.0)
        for i, c in enumerate(("tomato", "gold", "mint_bright")):
            q.lamp(-0.13 + i * 0.13, 0.13, 0.036, c, "iron", y=0.058, n=6)
        q.hazard(0, 0.27, 0.44, 0.07, y=0.058)
    elif side == "n":
        for x in (-0.15, 0.15):
            q.cyl(x, 0.02, h * 0.36, 0.115, h * 0.72, "iron_light", b=0.04, n=10, rx=-math.pi * 0.5, bot=True)
            for z in (-0.2, 0.2):
                q.cyl(x, 0.02, z + 0.03, 0.128, 0.06, "gold", b=0.0, n=10, rx=-math.pi * 0.5, bot=True)
    else:
        for z in (-0.19, 0.19):
            q.panel(0, z, 0.52, 0.34, "iron_light", h=0.05, r=0.07, segs=1)
            q.lathe(0, 0.05, z, [(0.145, 0.0), (0.145, 0.025), (0.12, 0.035), (0.115, 0.0)], "slate_dark", n=10, top=False, foot=1.0)
            q.cyl(0, 0.04, z, 0.115, 0.012, "ink", b=0.0, n=10, foot=1.0)
            for a in (0.4, 0.4 + math.pi / 2):
                q.box(0, 0.055, z, 0.21, 0.012, 0.055, "iron", b=0.0, ry=a, foot=1.0)


# What the works inside are painted with, by the hue the shipped model gives them.
_WORKS = cozy_repaint.Roles("iron_light", trim="cream", second="iron_light")


def _works(tint, least=0.0):
    """Drops the shipped shell (whatever reaches the outer walls) and paints the works that stay, those over `least` tiles."""
    def paint(part):
        reach = max(np.abs(part["low"][[0, 2]]).max(), np.abs(part["high"][[0, 2]]).max())
        if part["node"] == "body" and (reach > 1.13 or part["high"][1] < 0.45 or part["share"] > 0.03):
            return "drop"
        if part["node"] == "body" and (part["high"] - part["low"]).max() < least:
            return "drop"
        r, g, b = part["rgb"]
        if b > r * 1.25 or g > r * 1.15 > b:
            return tint
        return None
    return paint


def build_assembler_2(path):
    """Tier 2 in blueprint blue: the works of the shipped model in machine 1's shell, open at the top."""
    shell = build_tub("blueprint", "blueprint_dark", "cream", "cream", _face_assembler_2)
    return cozy_repaint.repaint(_source("assembling-machine-2"), path, _WORKS, _works("blueprint"), {"body": shell}, budget=11500, width=0.022)


def build_assembler_3(path):
    """Tier 3 in leaf green with steel posts, fans and a screen."""
    shell = build_tub("leaf", "leaf_dark", "iron_light", "iron_light", _face_assembler_3, rivets=False)
    return cozy_repaint.repaint(_source("assembling-machine-3"), path, _WORKS, _works("leaf", least=0.12), {"body": shell}, budget=12000, width=0.022)


def build_stone_furnace(path):
    """A kiln of rounded stones: a ring of blocks to each course, an arched fire door, a glowing flue."""
    k = Kit()
    rng = np.random.default_rng(41)
    k.slab(0, 0.0, 0, 1.86, 0.14, 1.86, "brick_grey", r=0.34, b=0.05)
    k.cyl(0, 0.10, 0, 0.77, 1.05, "mortar", r2=0.53, b=0.0, n=16)
    tones = ("brick", "brick_warm", "brick", "brick_grey")
    # a door leaves the south side of the two lowest courses open
    for c, (y, h, r, n) in enumerate(((0.13, 0.27, 0.775, 13), (0.405, 0.25, 0.715, 12), (0.66, 0.23, 0.645, 11), (0.895, 0.20, 0.575, 10))):
        for i in range(n):
            a = math.tau * (i + 0.5 * (c % 2)) / n
            facing = math.cos(a - math.pi * 0.5)
            if c < 2 and facing > 0.86:
                continue
            wide = 2.0 * r * math.tan(math.pi / n) * 0.965
            with k.at(math.cos(a) * r, y, math.sin(a) * r, ry=-a + math.pi * 0.5):
                k.box(0, 0, 0, wide, h * 0.965, 0.20 + rng.uniform(-0.012, 0.012), tones[int(rng.integers(4))], b=0.045,
                      rx=-0.215 + rng.uniform(-0.02, 0.02), rz=rng.uniform(-0.02, 0.02), taper=0.95)
    # the crown: a ring of capstones round the flue
    k.cyl(0, 1.06, 0, 0.56, 0.05, "mortar", b=0.0, n=16)
    for i in range(10):
        a = math.tau * (i + 0.25) / 10
        with k.at(math.cos(a) * 0.475, 1.08, math.sin(a) * 0.475, ry=-a + math.pi * 0.5):
            k.box(0, 0, 0, 0.30, 0.17 + 0.012 * (i % 3), 0.23, ("brick_grey", "brick")[i % 2], b=0.05)
    k.cyl(0, 1.09, 0, 0.38, 0.03, "soot", b=0.0, n=14, foot=1.0)
    k.cyl(0, 1.115, 0, 0.27, 0.025, "ember", b=0.0, n=12, foot=1.0)
    for x, z, s in ((0.05, 0.06, 0.12), (-0.12, 0.02, 0.09), (0.02, -0.12, 0.10), (0.15, -0.07, 0.08)):
        k.box(x, 1.12, z, s, s * 0.7, s, "hearth_glow" if s > 0.095 else "soot", b=s * 0.25, ry=x * 9.0, foot=1.0)
    # the fire door: jambs, an arch of wedge stones, a grate with the fire behind it, a sill
    with k.side("s", 0, 0.14, 0.80):
        k.box(0, -0.10, -0.24, 0.44, 0.13, 0.50, "soot", b=0.0, foot=1.0)
        k.flat(kit._quad(0, 0.035, -0.22, 0.40, 0.42), "hearth_glow", 1.0)
        for x in (-1, 1):
            k.box(x * 0.285, -0.12, -0.15, 0.16, 0.25, 0.32, "brick_warm", b=0.04, foot=1.0)
        for i in range(5):
            a = math.pi * (i + 0.5) / 5
            with k.at(math.cos(a) * 0.285, -0.12, -0.30 - math.sin(a) * 0.255, ry=a - math.pi * 0.5):
                k.box(0, 0, 0, 0.20, 0.27 if i == 2 else 0.25, 0.17, "brick_grey" if i == 2 else ("brick", "brick_warm")[i % 2], b=0.035, foot=1.0)
        for i in range(4):
            k.box(-0.135 + i * 0.09, 0.05, -0.20, 0.026, 0.03, 0.44, "ink", b=0.0, foot=1.0)
        for z in (-0.32, -0.08):
            k.box(0, 0.06, z, 0.42, 0.03, 0.028, "ink", b=0.0, foot=1.0)
    k.slab(0, 0.10, 0.82, 0.66, 0.08, 0.22, "brick_grey", r=0.05, b=0.025, segs=2)
    # coal by the step and moss on the plinth, so it sits in its place
    for x, z, s in ((0.62, 0.74, 0.13), (0.74, 0.66, 0.10), (0.70, 0.80, 0.08)):
        k.box(x, 0.13, z, s, s * 0.8, s * 0.9, "soot", b=s * 0.28, ry=x * 7.0, foot=1.0)
    for x, z, r in ((-0.70, 0.70, 0.13), (-0.60, 0.80, 0.09), (0.78, -0.66, 0.11)):
        k.dome(x, 0.12, z, r, r * 0.45, "moss_green", n=8, rows=2)
    return kit.save(path, [Node("stone-furnace", k)])


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    return {"assembling-machine-1": build_assembler_1, "assembling-machine-2": build_assembler_2,
            "assembling-machine-3": build_assembler_3, "stone-furnace": build_stone_furnace}
