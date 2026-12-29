#!/usr/bin/env python3
"""Cozy's belts, undergrounds, splitters and loaders, put together from cozy_kit's parts.

Sizes are in tiles, north is -Z, and a belt runs north. Every tier is its own model in its own colour. The
belt's top (BELT_TOP) and the rails' section (RAIL) are shared by every piece, so that they join.
"""

import math

import numpy as np

import cozy_kit as kit
from cozy_kit import Kit, Node

TIERS = (("", "tier_yellow"), ("fast-", "tier_red"), ("express-", "tier_blue"), ("turbo-", "tier_green"))

BELT_TOP = 0.16
BELT_HALF = 0.39
# A rail seen end on, from its inner foot over the top to its outer foot: (distance from the lane's middle, height).
RAIL = ((0.390, 0.150), (0.390, 0.190), (0.405, 0.208), (0.455, 0.208), (0.476, 0.190), (0.480, 0.030))


def _rail(k, side, z0, z1, mat, x=0.0):
    """A belt's edge rail with its steel lip, from z0 to z1. No bevel at the ends, so tiles run together."""
    prof = np.array([(x + side * a, b) for a, b in RAIL])
    tris, shade = [], []
    for i in range(len(prof) - 1):
        a, b = prof[i], prof[i + 1]
        q = [(a[0], a[1], z0), (b[0], b[1], z0), (b[0], b[1], z1), (a[0], a[1], z1)]
        tris += [(q[0], q[1], q[2]), (q[0], q[2], q[3])]
        s = kit.EDGE if i in (1, 3) else kit.PLAIN
        shade += [(s, s, s)] * 2
    for z in (z0, z1):
        ring = [(p[0], p[1], z) for p in prof] + [(prof[0][0], 0.030, z)]
        tris += [(ring[0], ring[i], ring[i + 1]) for i in range(1, len(ring) - 1)]
        shade += [(0.8,) * 3] * (len(ring) - 2)
    k.emit(np.array(tris), mat, np.array(shade), crease=50.0, outward=(x + side * 0.43, 0.1, (z0 + z1) * 0.5), foot=0.86)


def _clamp(k, x, side, z, mat, bolt):
    """The bracket that holds a rail: over it and down to the ground, a bolt on top, an axle cap outside."""
    k.box(x + side * 0.438, 0.0, z, 0.112, 0.226, 0.15, mat, b=0.012)
    k.bolt(x + side * 0.438, z, 0.026, bolt, y=0.226)


def _axle(k, x, side, z, mat):
    k.cyl(x + side * 0.478, 0.105, z, 0.05, 0.018, mat, b=0.0, n=8, rz=-side * math.pi * 0.5, foot=1.0)


def build_belt(tier):
    k = Kit()
    k.box(0.0, 0.05, 0.0, BELT_HALF * 2, BELT_TOP - 0.05, 1.0, "belt_surface", b=0.0, foot=1.0)
    for s in (-1, 1):
        _rail(k, s, -0.5, 0.5, tier)
        _clamp(k, 0.0, s, 0.0, tier + "_dark", "cream")
        for z in (-0.3, 0.3):
            k.bolt(s * 0.43, z, 0.02, "cream", y=0.206)
            _axle(k, 0.0, s, z, "iron")
    return k


CURVE_STEPS = 9


def _arc_rail(k, radii, mat, steps):
    """A rail around the turn at (-0.5, -0.5): `radii` is its section, [(distance from the turn, height)...]."""
    ang = np.linspace(0.0, math.pi * 0.5, steps + 1)
    rings = np.array([[(-0.5 + r * math.cos(a), y, -0.5 + r * math.sin(a)) for r, y in radii] for a in ang])
    tris, shade = [], []
    for m in range(steps):
        for n in range(len(radii) - 1):
            a, b, c, d = rings[m, n], rings[m, n + 1], rings[m + 1, n + 1], rings[m + 1, n]
            tris += [(a, b, c), (a, c, d)]
            shade += [(kit.EDGE if n in (1, 3) else kit.PLAIN,) * 3] * 2
    for ring in (rings[0], rings[-1]):
        foot = np.array([ring[0][0], radii[-1][1], ring[0][2]])
        tris += [(foot, ring[n], ring[n + 1]) for n in range(len(radii) - 1)]
        shade += [(0.8,) * 3] * (len(radii) - 1)
    mid = np.mean([r for r, _y in radii])
    tris = np.array(tris)
    # faces look away from the middle of the rail's own section
    c, n = tris.mean(axis=1), np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    a = np.clip(np.arctan2(c[:, 2] + 0.5, c[:, 0] + 0.5), 0.03, math.pi * 0.5 - 0.03)
    core = np.stack([-0.5 + mid * np.cos(a), np.full(len(a), 0.1), -0.5 + mid * np.sin(a)], axis=1)
    flip = np.einsum("ij,ij->i", n, c - core) < 0.0
    tris[flip] = tris[flip][:, ::-1]
    world = tris @ k._frame[-1][0].T + k._frame[-1][1]
    y = np.clip(world[:, :, 1] / 0.2 * 1.6, 0.0, 1.0)
    k.batches.append((mat, world, kit.smooth_normals(world, 40.0), np.array(shade) * (0.86 + 0.14 * y), 0))


def build_curve(tier, right):
    """A quarter turn from the west (or east) edge to the north edge, with rails and one bracket."""
    k = Kit()
    ang = np.linspace(0.0, math.pi * 0.5, CURVE_STEPS + 1)
    inner, outer = 0.5 - BELT_HALF, 0.5 + BELT_HALF
    at = lambda r, a, y: (-0.5 + r * math.cos(a), y, -0.5 + r * math.sin(a))
    top = []
    for a, b in zip(ang, ang[1:]):
        top += [(at(inner, a, BELT_TOP), at(outer, b, BELT_TOP), at(outer, a, BELT_TOP)),
                (at(inner, a, BELT_TOP), at(inner, b, BELT_TOP), at(outer, b, BELT_TOP))]
    for a, way in ((0.0, 1), (math.pi * 0.5, -1)):
        q = [at(inner, a, 0.05), at(outer, a, 0.05), at(outer, a, BELT_TOP), at(inner, a, BELT_TOP)]
        top += [(q[0], q[2], q[1]), (q[0], q[3], q[2])] if way > 0 else [(q[0], q[1], q[2]), (q[0], q[2], q[3])]
    k.flat(top, "belt_surface", shade=1.0)
    _arc_rail(k, [(0.5 + a, y) for a, y in RAIL], tier, CURVE_STEPS)
    _arc_rail(k, [(0.5 - a, y) for a, y in RAIL], tier, 4)
    for deg in (22.0, 45.0, 68.0):
        a = math.radians(deg)
        with k.at(-0.5, 0.0, -0.5, ry=-a):
            if deg == 45.0:
                k.box(0.938, 0.0, 0.0, 0.112, 0.226, 0.15, tier + "_dark", b=0.012)
                k.bolt(0.938, 0.0, 0.026, "cream", y=0.226)
            else:
                k.bolt(0.93, 0.0, 0.02, "cream", y=0.206)
                _axle(k, 0.5, 1, 0.0, "iron")
    if right:
        k.batches = [(m, t[:, ::-1] * [-1, 1, 1], n[:, ::-1] * [-1, 1, 1], s[:, ::-1], j) for m, t, n, s, j in k.batches]
    return k


def build_cap(tier, sign):
    """What closes a belt that has no neighbour: the roller it turns around, between two rounded cheeks. It lies
    outside the belt's own tile, on the east (+1) or west (-1) side of a belt running east."""
    k = Kit()
    k.cyl(sign * 0.517, 0.105, -0.39, 0.057, 0.78, "roller", b=0.0, n=10, rx=math.pi * 0.5, bot=True, foot=1.0)
    k.box(sign * 0.535, 0.0, 0.0, 0.05, 0.05, 0.80, "slate_dark", b=0.0)
    for s in (-1, 1):
        prof = [(0.488, 0.0), (0.488, 0.208), (0.548, 0.208), (0.585, 0.172), (0.598, 0.105), (0.585, 0.03), (0.56, 0.0)]
        with k.at(0.0, 0.0, s * 0.435, rx=-math.pi * 0.5):
            k.prism(0.0, -0.045, 0.0, [(sign * x, y) for x, y in prof], 0.09, tier, b=0.012, bot=True)
        with k.side("s" if s > 0 else "n", s * sign * 0.535, 0.105, 0.478):
            k.cyl(0, 0, 0, 0.036, 0.014, "brass", b=0.0, n=8, foot=1.0)
            k.bolt(0, 0, 0.014, "ink", y=0.014, n=5)
    return k


def _arch(w, h, n=8, square=0.62):
    """Half an oval with broad shoulders, from the ground on the west side over the top to the east side."""
    t = np.linspace(0.0, math.pi, n + 1)
    c, s = np.cos(t), np.sin(t)
    return np.stack([-w * np.sign(c) * np.abs(c) ** square, h * np.abs(s) ** square], axis=1)


def _shell(k, rows, mat, edge=(), cap=True):
    """A roof over arches [(z, half width, height)...], front to back; the last one is closed off."""
    rings = [[(x, y, z) for x, y in _arch(w, h)] for z, w, h in rows]
    k.loft(rings, mat, top=cap, edge_bands=edge, closed=False, crease=48.0)


def _mouth(k, z, w, h, iw, ih, depth, mat):
    """The rounded portal: a thick rim around the opening, and the dark inside behind it."""
    a, b = _arch(w, h), _arch(iw, ih)
    rim, soft, hole = [], [], []
    m = 0.018
    a2, b2 = _arch(w - m, h - m), _arch(iw + m, ih + m)
    for i in range(len(a) - 1):
        o0, o1, f0, f1 = (*a[i], z - m), (*a[i + 1], z - m), (*a2[i], z), (*a2[i + 1], z)
        i0, i1, g0, g1 = (*b[i], z - m), (*b[i + 1], z - m), (*b2[i], z), (*b2[i + 1], z)
        rim += [(f0, g0, g1), (f0, g1, f1)]
        soft += [(o0, f0, f1), (o0, f1, o1), (g0, i0, i1), (g0, i1, g1)]
        back0, back1 = (*b[i], z - depth), (*b[i + 1], z - depth)
        hole += [(i0, back0, back1), (i0, back1, i1)]
    n = len(b)
    hole += [((*b[0], z - depth), (*b[i + 1], z - depth), (*b[i], z - depth)) for i in range(1, n - 1)]
    k.flat(rim, mat, shade=0.94)
    k.flat(soft, mat, shade=1.0)
    k.flat(hole, "ink", shade=0.55)


def build_underground(tier, leaving):
    """A little tunnel: the belt runs in from the south under a cream portal, the roof slopes into the ground."""
    k = Kit()
    dark = tier + "_dark"
    k.box(0.0, 0.05, 0.14, BELT_HALF * 2, BELT_TOP - 0.05, 0.72, "belt_surface", b=0.0, foot=1.0)
    for s in (-1, 1):
        _rail(k, s, 0.06, 0.5, tier)
        _clamp(k, 0.0, s, 0.34, dark, "cream")
        k.bolt(s * 0.43, 0.19, 0.02, "cream", y=0.206)
    _shell(k, [(0.10, 0.475, 0.60), (-0.16, 0.475, 0.60), (-0.30, 0.47, 0.52), (-0.40, 0.455, 0.36), (-0.462, 0.43, 0.13)], tier, edge=(2, 3))
    # two darker ribs hug the roof, and a plinth its foot
    for z0, z1 in ((0.035, -0.02), (-0.185, -0.235)):
        h = lambda z: float(np.interp(-z, [-0.10, 0.16, 0.30], [0.60, 0.60, 0.52]))
        _shell(k, [(z0 + 0.008, 0.472, h(z0) - 0.002), (z0, 0.49, h(z0) + 0.018), (z1, 0.49, h(z1) + 0.018), (z1 - 0.008, 0.472, h(z1) - 0.002)], dark, edge=(0, 2), cap=False)
    for s in (-1, 1):
        k.box(s * 0.455, 0.0, -0.17, 0.07, 0.10, 0.54, "slate_dark", b=0.015)
        for z in (0.008, -0.21):
            with k.side("e" if s > 0 else "w", -s * z, 0.30, 0.487):
                k.bolt(0, 0, 0.022, "brass", n=5)
    _mouth(k, 0.135, 0.495, 0.645, 0.392, 0.50, 0.30, "cream")
    with k.at(0.0, 0.0, -0.105, ry=math.pi if leaving else 0.0):
        k.prism(0.0, 0.592, 0.0, [(0.0, -0.075), (0.19, 0.012), (0.19, 0.07), (0.0, -0.012), (-0.19, 0.07), (-0.19, 0.012)], 0.026, "cream", foot=1.0)
    with k.side("s", 0.0, 0.572, 0.135):
        k.lamp(0, 0, 0.03, "tomato" if leaving else "sage", "slate_dark", n=6)
    return k


def _spin_gear(r, mat, teeth):
    k = Kit()
    k.prism(0, -0.022, 0, kit.gear_outline(r, teeth, 0.2), 0.05, mat, b=0.0)
    k.cyl(0, 0.028, 0, r * 0.5, 0.016, "cream", b=0.006, n=10, foot=1.0)
    k.bolt(0, 0, r * 0.2, "ink", y=0.044)
    # a mark off the middle, so its turning shows
    k.bolt(r * 0.34, 0, r * 0.1, "tomato", y=0.044, n=5)
    return k


def _crank(way):
    k = Kit()
    k.cyl(0, -0.02, 0, 0.034, 0.05, "brass", b=0.0, n=8, foot=1.0)
    k.box(way * 0.1, -0.01, 0, 0.2, 0.034, 0.044, "iron_light", b=0.008, foot=1.0)
    k.cyl(way * 0.18, -0.005, 0, 0.028, 0.04, "tomato", b=0.0, n=8, foot=1.0)
    return k


def build_splitter(path, tier):
    k = Kit()
    dark = tier + "_dark"
    for x in (-0.5, 0.5):
        k.box(x, 0.05, 0.0, BELT_HALF * 2, BELT_TOP - 0.05, 1.0, "belt_surface", b=0.0, foot=1.0)
        for s in (-1, 1):
            _rail(k, s, -0.5, 0.5, tier, x=x)
    for s in (-1, 1):
        for z in (-0.38, 0.38):
            k.bolt(s * 0.93, z, 0.02, "cream", y=0.206)
            _axle(k, s * 0.5, s, z, "iron")
    # three piers carry a rounded hood; the lanes run through under it
    for x, w in ((-0.925, 0.13), (0.0, 0.22), (0.925, 0.13)):
        k.box(x, 0.0, 0.0, w + 0.01, 0.12, 0.56, "slate_dark", b=0.015)
        k.box(x, 0.12, 0.0, w, 0.3, 0.5, dark, b=0.02)
    k.slab(0.0, 0.37, 0.0, 1.98, 0.17, 0.58, tier, r=0.1, b=0.045, segs=2, taper=(0.985, 0.92))
    for s in (-1, 1):
        # cream lips over both mouths
        k.box(0.0, 0.365, s * 0.285, 1.72, 0.07, 0.035, "cream", b=0.01, bot=True)
        k.lamp(s * 0.90, 0.0, 0.032, "cream", "slate_dark", y=0.538, n=6)
        k.cyl(s * 0.985, 0.27, 0.0, 0.085, 0.022, "iron", b=0.0, n=10, rz=-s * math.pi * 0.5, foot=1.0)
        k.cyl(s * 1.0, 0.27, 0.0, 0.04, 0.012, "brass", b=0.0, n=8, rz=-s * math.pi * 0.5, foot=1.0)
        for x in (-0.78, -0.25, 0.25, 0.78):
            k.bolt(x, s * 0.205, 0.018, "brass", y=0.538, n=5)
    # the open tray the works turn in
    k.box(0.0, 0.53, 0.0, 1.5, 0.022, 0.36, "ink", b=0.0, foot=1.0)
    for s in (-1, 1):
        k.box(0.0, 0.53, s * 0.187, 1.54, 0.036, 0.024, "cream", b=0.0, foot=1.0)
        k.box(s * 0.76, 0.53, 0.0, 0.024, 0.036, 0.35, "cream", b=0.0, foot=1.0)
    # the rod the shuttle slides on
    k.tube([(-0.77, 0.475, 0.325), (0.77, 0.475, 0.325)], 0.016, "iron_light", n=6)
    for x in (-0.78, 0.78):
        k.box(x, 0.44, 0.31, 0.045, 0.07, 0.06, dark, b=0.0, bot=True)
    rack = Kit()
    rack.box(0.0, -0.045, 0.02, 0.17, 0.1, 0.075, "brass", b=0.014, bot=True)
    rack.box(0.0, 0.0, 0.055, 0.1, 0.03, 0.012, "cream", b=0.0, bot=True)
    return kit.save(path, [
        Node("anim_crank_split_ea", _crank(1.0), (0.28, 0.620, -0.04)), Node("anim_crank_split_eb", _crank(-1.0), (0.72, 0.620, -0.04)),
        Node("anim_crank_split_wa", _crank(1.0), (-0.72, 0.620, 0.04)), Node("anim_crank_split_wb", _crank(-1.0), (-0.28, 0.620, 0.04)),
        Node("anim_slide_split_rack", rack, (0.45, 0.475, 0.305)),
        Node("anim_spin_gear", _spin_gear(0.155, "gold", 9), (-0.50, 0.580, 0.0)), Node("anim_spin_gear.001", _spin_gear(0.175, "iron_light", 10), (0.0, 0.580, 0.0)),
        Node("anim_spin_gear.002", _spin_gear(0.155, "gold", 9), (0.50, 0.580, 0.0)), Node("body", k)])


def build_lane_splitter(path):
    """A splitter for the two lanes of one belt: one tile wide, a gear and two cranks on its hood."""
    k = Kit()
    tier, dark = "tier_yellow", "tier_yellow_dark"
    k.box(0.0, 0.05, 0.0, BELT_HALF * 2, BELT_TOP - 0.05, 1.0, "belt_surface", b=0.0, foot=1.0)
    for s in (-1, 1):
        _rail(k, s, -0.5, 0.5, tier)
        for z in (-0.38, 0.38):
            k.bolt(s * 0.43, z, 0.02, "cream", y=0.206)
            _axle(k, 0.0, s, z, "iron")
        k.box(s * 0.425, 0.0, 0.0, 0.135, 0.12, 0.54, "slate_dark", b=0.015)
        k.box(s * 0.425, 0.12, 0.0, 0.125, 0.25, 0.48, dark, b=0.02)
        k.box(0.0, 0.33, s * 0.265, 0.74, 0.06, 0.035, "cream", b=0.01, bot=True)
        k.cyl(s * 0.487, 0.25, 0.0, 0.075, 0.018, "iron", b=0.0, n=10, rz=-s * math.pi * 0.5, foot=1.0)
        k.cyl(s * 0.5, 0.25, 0.0, 0.036, 0.01, "brass", b=0.0, n=8, rz=-s * math.pi * 0.5, foot=1.0)
    k.slab(0.0, 0.335, 0.0, 0.98, 0.155, 0.54, tier, r=0.09, b=0.04, segs=2, taper=(0.985, 0.92))
    k.box(0.0, 0.482, 0.0, 0.74, 0.036, 0.34, "ink", b=0.0, foot=1.0)
    for s in (-1, 1):
        k.box(0.0, 0.482, s * 0.178, 0.78, 0.048, 0.024, "cream", b=0.0, foot=1.0)
        k.box(s * 0.382, 0.482, 0.0, 0.024, 0.048, 0.34, "cream", b=0.0, foot=1.0)
        for z in (-0.17, 0.17):
            k.bolt(s * 0.43, z, 0.018, "brass", y=0.488, n=5)
    return kit.save(path, [Node("anim_crank_split_wa", _crank(0.9), (-0.23, 0.585, 0.0)), Node("anim_crank_split_wb", _crank(-0.9), (0.23, 0.585, 0.0)),
                           Node("anim_spin_gear", _spin_gear(0.135, "gold", 9), (0.0, 0.545, 0.0)), Node("body", k)])


def build_loader(half):
    """A belt end that feeds a chest: a belt under a low cowl with an arrow. `half` is half its length; the client
    paints `tier_paint` in the tier's colour."""
    k = Kit()
    k.box(0.0, 0.05, 0.0, BELT_HALF * 2, BELT_TOP - 0.05, half * 2, "belt_surface", b=0.0, foot=1.0)
    south, north = half * 0.04 + 0.02, -half
    mid, length = (south + north) * 0.5, south - north
    for s in (-1, 1):
        _rail(k, s, south - 0.05, half, "tier_paint")
        k.box(s * 0.420, 0.0, mid, 0.10, 0.33, length - 0.02, "slate_dark", b=0.02)
        k.bolt(s * 0.43, (south + half) * 0.5, 0.022, "cream", y=0.206)
        for f in (0.25, 0.75):
            with k.side("e" if s > 0 else "w", -s * (north + length * f), 0.19, 0.470):
                k.bolt(0, 0, 0.028, "brass", n=6)
    k.slab(0.0, 0.31, mid, 0.96, 0.13, length, "tier_paint", r=0.07, b=0.035, segs=2)
    k.box(0.0, 0.30, south - 0.01, 0.76, 0.075, 0.035, "cream", b=0.01, bot=True)
    k.panel(0.0, mid, 0.66, length - 0.18, "cream", h=0.018, r=0.05, y=0.438, segs=1)
    span = min(length - 0.26, 0.9)
    head = 0.17
    top = mid - span * 0.5
    k.prism(0.0, 0.456, 0.0, [(0.0, top), (0.2, top + head), (0.075, top + head), (0.075, top + span), (-0.075, top + span), (-0.075, top + head), (-0.2, top + head)], 0.014, "ink", foot=1.0)
    for x in (-0.39, 0.39):
        for z in (north + 0.08, south - 0.08):
            k.bolt(x, z, 0.022, "brass", y=0.438, n=5)
    return k


def models():
    """{model name: a function that writes it to a path}"""
    out = {}

    def add(name, make, *args):
        out[name] = lambda path: kit.save(path, [Node(name, make(*args))])

    for prefix, tier in TIERS:
        belt = prefix + "transport-belt"
        add(belt, build_belt, tier)
        add(belt + "-curve-left", build_curve, tier, False)
        add(belt + "-curve-right", build_curve, tier, True)
        add(belt + "-start", build_cap, tier, -1.0)
        add(belt + "-end", build_cap, tier, 1.0)
        add(prefix + "underground-belt-input", build_underground, tier, False)
        add(prefix + "underground-belt-output", build_underground, tier, True)
        out[prefix + "splitter"] = lambda path, tier=tier: build_splitter(path, tier)
    out["lane-splitter"] = build_lane_splitter
    for name, half in (("loader", 1.0), ("loader-1x1", 0.5)):
        out[name] = lambda path, half=half: kit.save(path, [Node("body", build_loader(half))])
    return out
