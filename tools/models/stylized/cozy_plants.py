#!/usr/bin/env python3
"""Cozy's dead trees, burnt trees and the plants of Gleba. Sizes are in tiles; each fills the box its shipped model does."""

import math

import numpy as np

import cozy_kit as kit
import cozy_nature
from cozy_kit import Kit, Node
from cozy_rocks import fit

kit.PALETTE.update({
    "deadwood": ("#9A7558", 0.90, 0.00), "deadwood_light": ("#BF9A76", 0.90, 0.00), "deadwood_dark": ("#6E5140", 0.92, 0.00), "deadwood_grey": ("#9C948C", 0.92, 0.00), "deadwood_grey_light": ("#BDB5AB", 0.92, 0.00),
    "char": ("#4C4650", 0.92, 0.00), "char_light": ("#6B636E", 0.92, 0.00), "lichen": ("#C9C6B4", 0.94, 0.00), "lichen_gold": ("#D8B75E", 0.94, 0.00),
    "puff": ("#E8A544", 0.80, 0.00), "puff_light": ("#F6CB72", 0.80, 0.00), "puff_dark": ("#BC7436", 0.84, 0.00),
    "cuttle": ("#8D6BC8", 0.76, 0.00), "cuttle_light": ("#BFA2EA", 0.72, 0.00), "cuttle_stem": ("#C2A6A2", 0.86, 0.00), "cuttle_foot": ("#8C4F66", 0.86, 0.00),
    "funnel": ("#9B9484", 0.88, 0.00), "funnel_light": ("#C3BBA6", 0.88, 0.00), "funnel_tip": ("#E0584A", 0.72, 0.00), "funnel_moss": ("#8E9A4A", 0.90, 0.00),
    "club": ("#B08E76", 0.88, 0.00), "club_light": ("#D6BCA4", 0.88, 0.00), "club_rust": ("#C97F48", 0.86, 0.00),
    "jelly": ("#DE5B78", 0.45, 0.00), "jelly_light": ("#F79DAE", 0.42, 0.00), "jelly_stem": ("#A8445E", 0.70, 0.00),
    "maw": ("#C8405A", 0.70, 0.00), "maw_light": ("#E87F88", 0.66, 0.00), "maw_dark": ("#8E2E48", 0.76, 0.00),
    "slip": ("#8E5196", 0.70, 0.00), "slip_dark": ("#653A74", 0.76, 0.00), "slip_cap": ("#D9C4E6", 0.70, 0.00),
    "sting": ("#56BDBB", 0.76, 0.00), "sting_light": ("#9BE0D8", 0.72, 0.00), "sting_dark": ("#35878E", 0.80, 0.00),
    "comb": ("#E6B441", 0.78, 0.00), "comb_light": ("#F8D878", 0.74, 0.00), "comb_dark": ("#B8822F", 0.82, 0.00),
    "tef": ("#D94A6E", 0.72, 0.00), "tef_light": ("#F28CA4", 0.70, 0.00), "tef_dark": ("#97324F", 0.78, 0.00),
    "yumako": ("#E8564A", 0.60, 0.00), "yumako_bark": ("#A87A5C", 0.88, 0.00), "yumako_leaf": ("#8DB255", 0.88, 0.00),
    "cane": ("#C7B08C", 0.86, 0.00), "cane_dark": ("#9A7F62", 0.88, 0.00), "cane_cap": ("#E3963E", 0.80, 0.00),
    "molten": ("#FF8A3A", 0.55, 0.00), "farm_rope": ("#E4D3AC", 0.92, 0.00),
})
kit.EMISSIVE["molten"] = [1.0, 0.1441284716129303, 0.005181516520678997, 3.0]  # the glow the burning tree ships with


def _polar(a, r, y):
    return (math.cos(a) * r, y, math.sin(a) * r)


def _roots(k, mat, r, count, seed, long=2.6, high=1.2, n=6, bend=2):
    rng = np.random.default_rng(seed)
    for i in range(count):
        a = math.tau * (i + rng.uniform(-0.2, 0.2)) / count
        k.tube([_polar(a, r * 0.45, r * high), _polar(a, r * 1.45, r * 0.38), _polar(a, r * long * rng.uniform(0.85, 1.1), -0.06)], r * 0.44, mat, n=n, r2=r * 0.12, caps=False, bend=bend)


def _broken(k, p, way, r, light, n=9):
    """A snapped end: jagged splinters round pale wood."""
    way = kit.unit(np.array(way, dtype=np.float64))
    with k.at(*p, rx=math.acos(float(np.clip(way[1], -1, 1))), ry=math.atan2(way[0], way[2])):
        a = np.arange(n * 2) * math.tau / (n * 2)
        jag = np.where(np.arange(n * 2) % 2 == 0, 1.0, 0.35) * (0.7 + 0.5 * np.abs(np.sin(a * 1.5 + 1.0)))
        ring = lambda s, y: np.stack([np.cos(a) * r * s, y * np.ones(n * 2) if np.ndim(y) == 0 else y, np.sin(a) * r * s], axis=1)
        k.loft([ring(1.0, -0.02), ring(0.98, jag * r * 0.75), ring(0.80, jag * r * 0.55), ring(0.66, 0.02)], light, top=False, crease=60.0, foot=1.0, wound=True)
        k.cyl(0, 0.0, 0, r * 0.74, 0.03, light, b=0.0, n=n, foot=1.0)


def _knot(k, p, way, r, rim="deadwood_light", n=7):
    way = kit.unit(np.array(way, dtype=np.float64))
    with k.at(*p, rx=math.acos(float(np.clip(way[1], -1, 1))), ry=math.atan2(way[0], way[2])):
        k.lathe(0, 0, 0, [(r, -0.04), (r * 0.95, 0.035), (r * 0.62, 0.035), (r * 0.52, -0.01)], rim, n=n, top=False, crease=70.0, foot=1.0, wound=True)
        k.cyl(0, 0, 0, r * 0.6, 0.012, "ink", b=0.0, n=n, foot=1.0)


def _boughs(k, mat, spine, count, seed, low, reach, r, twigs, up=0.45, hair=False):
    """Bare branches up a trunk: each forks into twigs; `hair`: the twigs hang down."""
    rng = np.random.default_rng(seed)
    spine = np.array(spine, dtype=np.float64)
    for i in range(count):
        t = low + (0.98 - low) * i / max(count - 1, 1)
        q = t * (len(spine) - 1)
        j = min(int(q), len(spine) - 2)
        p = spine[j] + (spine[j + 1] - spine[j]) * (q - j)
        a = i * 2.4 + rng.uniform(-0.3, 0.3)
        long = reach * (1.15 - 0.55 * t) * rng.uniform(0.85, 1.15)
        d = np.array([math.cos(a), 0.0, math.sin(a)])
        mid, end = p + d * long * 0.55 + (0, long * up * 0.35, 0), p + d * long + (0, long * up, 0)
        thick = r * (1.0 - 0.45 * t)
        k.tube([p, mid, end], thick, mat, n=6, r2=thick * 0.30, bend=1, caps=False)
        for w in range(twigs):
            s = 0.45 + 0.5 * w / max(twigs - 1, 1)
            root = p + (end - p) * s + (0, long * 0.02, 0)
            side = np.array([-d[2], 0.0, d[0]]) * (1 if w % 2 else -1)
            tip = root + side * long * 0.30 + d * long * 0.16 + (0, -long * 0.42 if hair else long * 0.30, 0)
            k.tube([root, (root + tip) * 0.5 + side * long * 0.06 + (0, long * 0.06, 0), tip], thick * 0.42, mat, n=5, r2=thick * 0.10, caps=False)


def _trunk(k, mat, points, r, r2, n=10, bend=3, rings=None):
    k.tube(points, r, mat, n=n, r2=r2, bend=bend, caps=False)
    for p, way, wide in rings or ():
        _knot(k, p, way, wide)


def _dead_stump(low, high):
    k = Kit()
    _trunk(k, "deadwood_grey", [(0, -0.05, 0), (0.05, 0.9, 0.02), (-0.03, 1.8, 0.0), (0.05, 2.7, 0.03)], 0.44, 0.27, 9, 1)
    _broken(k, (0.05, 2.70, 0.03), (0.05, 1, 0.02), 0.27, "deadwood_grey_light", n=6)
    _roots(k, "deadwood_grey", 0.42, 6, 3, 2.2, 1.6, 4, 1)
    for i, (y, a) in enumerate(((1.95, 0.5), (1.45, 2.9))):
        p, q = np.array(_polar(a, 0.22, y)), np.array(_polar(a, 0.62, y + 0.28))
        k.tube([p, q], 0.115, "deadwood_grey", n=6, r2=0.085, caps=False)
        k.cyl(*q, 0.085, 0.02, "deadwood_grey_light", b=0.0, n=6, foot=1.0)
    _knot(k, (0.24, 1.15, 0.27), (0.6, 0, 0.75), 0.13, "deadwood_grey_light")
    return fit(k, low, high)


def _dry_stump(low, high):
    k = Kit()
    _trunk(k, "deadwood", [(0.05, -0.05, 0), (0.0, 0.5, 0.0), (-0.10, 1.1, 0.02), (-0.22, 1.6, 0.0)], 0.24, 0.13, 8, 1)
    _broken(k, (-0.22, 1.60, 0.0), (-0.25, 1, 0), 0.13, "deadwood_light", n=6)
    _roots(k, "deadwood", 0.23, 5, 5, 2.2, 1.4, 4, 1)
    k.tube([(-0.06, 0.95, 0.05), (-0.38, 1.18, 0.10)], 0.075, "deadwood", n=6, r2=0.05, caps=True)
    _knot(k, (0.09, 0.75, 0.16), (0.5, 0, 0.85), 0.07)
    return fit(k, low, high)


def _bare_tree(low, high, seed, hair):
    k = Kit()
    spine = [(0, 0.0, 0), (0.08, 1.2, 0.05), (-0.10, 2.4, 0.0), (0.06, 3.5, 0.06), (-0.12, 4.5, 0.0)]
    _trunk(k, "deadwood", spine, 0.24, 0.07, 8, 2, rings=(((0.20, 0.9, 0.12), (0.85, 0, 0.5), 0.09),))
    _roots(k, "deadwood", 0.24, 5, seed, 2.5, 1.3, 5, 1)
    _boughs(k, "deadwood" if hair else "deadwood_light", spine, 6, seed, 0.36, 1.25, 0.095, 3, up=0.62, hair=hair)
    k.tube([spine[-1], (0.10, 4.95, 0.12)], 0.06, "deadwood", n=5, r2=0.012, caps=False)
    return fit(k, low, high)


def _fallen_tree(low, high):
    k = Kit()
    spine = [(2.2, 0.20, 0.0), (1.0, 0.24, 0.06), (-0.4, 0.22, -0.06), (-2.6, 0.36, 0.10)]
    _trunk(k, "deadwood", spine, 0.23, 0.045, 8, 2, rings=(((0.9, 0.44, 0.10), (0, 1, 0.3), 0.08),))
    _broken(k, (2.2, 0.20, 0.0), (1, 0, 0), 0.23, "deadwood_light", n=5)
    for i, (x, a, h) in enumerate(((0.55, 1.2, 0.55), (-0.15, -1.1, 0.42), (-0.85, 0.9, 0.55), (-1.45, -0.9, 0.30))):
        p = np.array([x, 0.30, 0.0])
        q = p + np.array([-0.55, h, 0.62 * math.sin(a)])
        k.tube([p, (p + q) * 0.5 + (0.05, 0.05, 0), q], 0.075, "deadwood", n=6, r2=0.018, caps=False)
        k.tube([(p + q) * 0.5, (p + q) * 0.5 + (-0.34, 0.05, -0.26 * math.sin(a))], 0.036, "deadwood", n=5, r2=0.008, caps=False)
    for i in range(6):  # its torn-out roots
        a = i * math.tau / 6
        k.tube([(2.1, 0.20, 0.0), (2.42, 0.20 + 0.16 * math.sin(a), 0.20 * math.cos(a)), (2.72, 0.16 + 0.24 * math.sin(a), 0.42 * math.cos(a))], 0.085, "deadwood_dark", n=5, r2=0.015, caps=False)
    return fit(k, low, high)


def _ashland(low, high, fire):
    """A burnt trunk forked in two, with cushions of lichen; the flaming one still glows in its cracks."""
    k = Kit()
    fork = (0.18, 1.55, 0.0)
    _trunk(k, "char", [(0.0, 0.0, 0.0), (0.04, 0.8, 0.02), fork], 0.30, 0.25, 11)
    left = [fork, (-0.42, 2.15, -0.10), (-0.55, 3.0, -0.14), (-0.95, 3.85, -0.10), (-1.0, 4.2, -0.08)]
    right = [fork, (0.85, 1.95, 0.05), (1.45, 2.15, 0.0), (1.80, 2.45, -0.04)]
    k.tube(left, 0.22, "char", n=9, r2=0.13, bend=3, caps=False)
    k.tube(right, 0.20, "char", n=9, r2=0.11, bend=3, caps=False)
    _broken(k, left[-1], (-0.1, 1, 0.05), 0.13, "char_light", n=6)
    _broken(k, right[-1], (0.7, 0.6, 0), 0.11, "char_light", n=5)
    _roots(k, "char", 0.29, 6, 9, 1.75, 1.0)
    for p, q in (((0.95, 2.05, 0.05), (1.25, 3.4, 0.25)), ((-0.5, 2.7, -0.12), (-1.05, 2.6, 0.22)), ((1.42, 2.2, 0.0), (1.9, 3.0, -0.35))):
        p, q = np.array(p), np.array(q)
        k.tube([p, (p + q) * 0.5 + (0.08, 0.10, 0.02), q], 0.065, "char_light", n=6, r2=0.012, caps=False, bend=2)
        k.tube([(p + q) * 0.5 + (0.08, 0.10, 0.02), q + (0.25, -0.15, 0.10)], 0.035, "char_light", n=5, r2=0.008, caps=False)
    for i, (x, y, z, r) in enumerate(((0.26, 0.55, 0.12, 0.13), (-0.20, 0.95, 0.16, 0.12), (0.10, 1.32, 0.22, 0.11), (-0.46, 2.45, 0.02, 0.11), (-0.62, 3.12, 0.0, 0.09), (0.80, 2.05, 0.10, 0.11), (1.42, 2.28, 0.05, 0.10), (0.20, 1.72, 0.05, 0.14))):
        k.ball(x, y, z, r, r * 0.62, r, "lichen" if i % 3 else "lichen_gold", n=8, rows=4, foot=1.0)
    if fire:
        for x, y, z, r in ((0.26, 1.05, 0.20, 0.10), (1.18, 2.14, 0.13, 0.075), (1.50, 2.30, 0.10, 0.065), (-0.50, 2.75, 0.05, 0.075), (0.04, 0.42, 0.29, 0.085)):
            k.ball(x, y, z, r, r * 1.35, r * 0.7, "molten", n=8, rows=4, foot=1.0)
            k.ring(x, y, z - 0.01, r * 1.15, r * 0.30, "char_light", n=8, m=4, rx=math.pi * 0.5)
    return fit(k, low, high)


def _boompuff(low, high):
    """A fat barrel of rings, each with a frill of thorns, open at the top."""
    k = Kit()
    y = 0.0
    for i in range(6):
        h, r = 0.72 - 0.03 * i, 0.80 - 0.035 * i + (0.05 if i % 2 else 0.0)
        k.lathe(0, y, 0, [(r * 0.86, 0.0), (r, h * 0.28), (r * 1.02, h * 0.62), (r * 0.84, h * 1.02)], ("puff_dark", "puff", "puff")[min(i, 2)] if i < 4 else "puff_light", n=18, top=False, crease=80.0, phase=0.17 * i, foot=0.95 if i == 0 else 1.0)
        for j in range(9):
            a = math.tau * (j + 0.5 * (i % 2)) / 9
            with k.at(*_polar(a, r * 0.97, y + h * 0.62), ry=-a, rz=-1.15):
                k.cyl(0, 0, 0, 0.055, 0.17, "puff_light" if i < 4 else "puff_dark", r2=0.008, b=0.0, n=5, foot=1.0)
        y += h * 0.94
    k.lathe(0, y - 0.02, 0, [(0.60, 0.0), (0.72, 0.14), (0.62, 0.30), (0.42, 0.26), (0.30, 0.06)], "puff_light", n=18, top=False, crease=80.0, foot=1.0, wound=True)
    k.cyl(0, y + 0.05, 0, 0.34, 0.012, "puff_dark", b=0.0, n=14, foot=1.0)
    k.ball(0, y + 0.07, 0, 0.16, 0.13, 0.16, "puff", n=9, rows=4, foot=1.0)
    for j in range(8):
        k.ball(*_polar(j * math.tau / 8 + 0.2, 0.82, 0.05), 0.14, 0.11, 0.14, "puff_dark" if j % 2 else "puff", n=7, rows=3, foot=0.9)
    return fit(k, low, high)


def _cuttlepop(low, high):
    """Pale stalks that end in round purple pods."""
    k = Kit()
    stalks = ((0.0, 0.52, 5.0, 0.18, 0.34), (-0.32, 0.30, 3.9, 0.14, 0.27), (0.34, 0.66, 4.1, 0.14, 0.27), (-0.14, 0.88, 3.0, 0.12, 0.23), (0.22, 0.20, 2.7, 0.12, 0.22), (-0.46, 0.62, 2.1, 0.10, 0.19), (0.50, 0.42, 1.8, 0.10, 0.17))
    for i, (x, z, h, r, pod) in enumerate(stalks):
        k.tube([(x * 0.35, 0.0, 0.52 + (z - 0.52) * 0.35), (x * 0.8, h * 0.35, z), (x * 1.05, h * 0.72, z), (x, h - pod, z)], r, "cuttle_stem", n=8, r2=r * 0.62, bend=2, caps=False)
        k.ring(x, h - pod * 1.55, z, r * 0.72, r * 0.32, "cuttle_foot", n=9, m=5)
        k.ball(x, h, z, pod, pod * 1.15, pod, "cuttle" if i % 3 else "cuttle_light", n=12, rows=7, foot=1.0)
        k.ball(x, h + pod * 0.95, z, pod * 0.35, pod * 0.28, pod * 0.35, "cuttle_light" if i % 3 else "cuttle", n=7, rows=3, foot=1.0)
        for j in range(3):
            a = j * 2.1 + i
            k.ball(x + math.cos(a) * pod * 0.86, h + pod * 0.30, z + math.sin(a) * pod * 0.86, pod * 0.20, pod * 0.20, pod * 0.20, "cuttle_light", n=6, rows=3, foot=1.0)
    k.lathe(0, -0.02, 0.52, [(0.52, 0.0), (0.46, 0.16), (0.30, 0.42), (0.18, 0.60)], "cuttle_foot", n=12, crease=80.0)
    for j in range(6):
        x, _, z = _polar(j * 1.05 + 0.3, 0.52, 0)
        k.ball(x, 0.04, 0.52 + z, 0.10, 0.08, 0.10, "cuttle" if j % 2 else "cuttle_foot", n=7, rows=3)
    return fit(k, low, high)


def _funneltrunk(low, high):
    """Funnels grown out of one another, red fringes on their rims."""
    k = Kit()

    def funnel(p, way, r, h):
        with k.at(*p, rx=math.acos(float(np.clip(kit.unit(np.array(way))[1], -1, 1))), ry=math.atan2(way[0], way[2])):
            k.lathe(0, 0, 0, [(r * 0.50, 0.0), (r * 0.52, h * 0.45), (r * 0.78, h * 0.82), (r * 1.05, h), (r * 0.92, h * 1.02), (r * 0.60, h * 0.80), (r * 0.46, h * 0.62)], "funnel", n=12, top=False, crease=80.0, edge_bands=(3,), foot=1.0, wound=True)
            k.cyl(0, h * 0.62, 0, r * 0.56, 0.012, "ink", b=0.0, n=10, foot=1.0)
            k.ring(0, h * 0.42, 0, r * 0.53, r * 0.09, "funnel_light", n=12, m=4)
            for j in range(6):
                a = j * math.tau / 6
                k.tube([_polar(a, r * 0.98, h * 0.98), _polar(a, r * 1.12, h * 1.0 + r * 0.42), _polar(a, r * 0.98, h * 1.0 + r * 0.85)], r * 0.11, "funnel_tip", n=5, r2=r * 0.02, caps=False)
    k.ball(0, 0.42, 0, 0.55, 0.50, 0.52, "funnel_moss", n=14, rows=6)
    k.ring(0, 0.86, 0, 0.40, 0.075, "funnel_tip", n=14, m=5)
    funnel((0, 0.75, 0), (0.04, 1, 0), 0.62, 1.75)
    funnel((0.05, 2.15, 0), (-0.05, 1, 0.02), 0.52, 1.60)
    funnel((-0.02, 3.45, 0), (0.06, 1, 0), 0.44, 1.75)
    for p, way, r, h in (((-0.34, 2.05, 0.04), (-0.72, 0.8, 0.05), 0.25, 1.05), ((0.36, 1.55, 0.05), (0.62, 0.9, 0.12), 0.22, 0.95), ((0.30, 3.05, 0.02), (0.60, 0.85, -0.05), 0.24, 1.00), ((-0.26, 3.45, 0.02), (-0.55, 0.9, 0.10), 0.20, 0.90), ((0.05, 1.05, 0.30), (0.15, 0.8, 0.7), 0.16, 0.60)):
        funnel(p, way, r, h)
    return fit(k, low, high)


def _tuft(k, p, r, mat, count, seed, drop=0.9):
    rng = np.random.default_rng(seed)
    for j in range(count):
        a = math.tau * (j + rng.uniform(-0.2, 0.2)) / count
        q = np.array(p) + np.array(_polar(a, r * 0.95, -r * 0.15))
        k.tube([q, q + np.array(_polar(a, r * 0.35, -r * 0.35 * drop)), q + np.array(_polar(a, r * 0.28, -r * 1.3 * drop))], r * 0.12, mat, n=5, r2=r * 0.02, caps=False)


def _hairyclubnub(low, high):
    """Bent stems with heavy round clubs, each with a fringe of hair."""
    k = Kit()
    main = [(0.0, 0.0, 0.0), (0.25, 1.4, 0.05), (-0.15, 2.9, 0.10), (0.10, 4.3, 0.05), (0.35, 5.6, 0.0), (0.05, 6.3, 0.05)]
    k.tube(main, 0.34, "club", n=11, r2=0.17, bend=3, caps=False)
    clubs = [((0.05, 6.45, 0.05), 0.46)]
    for i, (p, q, e, r) in enumerate((((0.10, 4.3, 0.05), (1.05, 5.1, 0.12), (1.45, 4.0, 0.16), 0.32), ((-0.10, 3.3, 0.10), (-0.95, 4.6, 0.12), (-1.25, 4.9, 0.12), 0.34), ((0.10, 1.9, 0.05), (-0.75, 2.5, 0.35), (-1.10, 2.2, 0.42), 0.27), ((0.18, 1.1, 0.05), (0.95, 1.9, 0.20), (1.20, 2.2, 0.22), 0.26))):
        k.tube([p, q, e], 0.16, "club_rust" if i % 2 else "club", n=8, r2=0.11, bend=3, caps=False)
        clubs.append((e, r))
    for i, (p, r) in enumerate(clubs):
        k.ball(*p, r, r * 0.86, r, "club_light", n=12, rows=6, foot=1.0)
        k.ring(p[0], p[1] - r * 0.30, p[2], r * 0.92, r * 0.14, "club_rust", n=12, m=5)
        _tuft(k, (p[0], p[1] - r * 0.30, p[2]), r, "club_light", 8, i)
        for j in range(4):
            k.ball(p[0] + math.cos(j * 1.6) * r * 0.62, p[1] + r * 0.62, p[2] + math.sin(j * 1.6) * r * 0.62, r * 0.16, r * 0.13, r * 0.16, "club_rust", n=6, rows=3, foot=1.0)
    for i, y in enumerate((0.9, 2.2, 3.6)):
        k.ring((0.17, 0.04, 0.0)[i], y, 0.06, 0.32 - 0.04 * i, 0.055, "club_rust", n=12, m=5)
    _roots(k, "club", 0.34, 7, 4, 2.0, 1.1)
    return fit(k, low, high)


def _jellystem(low, high):
    """A crimson stem threaded through wobbly pink jellies."""
    k = Kit()
    spine = np.array([(0.0, 0.0, 0.5), (0.08, 1.6, 0.52), (-0.10, 3.2, 0.48), (0.10, 4.7, 0.55), (0.0, 6.0, 0.5)])
    k.tube(spine, 0.24, "jelly_stem", n=9, r2=0.10, bend=3, caps=False)
    for i, (x, y, z, r) in enumerate(((0.0, 0.75, 0.50, 0.78), (0.05, 1.95, 0.52, 0.52), (-0.42, 2.85, 0.60, 0.42), (0.34, 3.15, 0.42, 0.40), (-0.05, 3.95, 0.50, 0.46), (0.48, 4.65, 0.60, 0.36), (-0.36, 4.85, 0.46, 0.38), (0.04, 5.60, 0.50, 0.40), (0.0, 6.25, 0.50, 0.24))):
        k.ball(x, y, z, r, r * 0.88, r, "jelly", n=13, rows=7, foot=1.0)
        k.ball(x - r * 0.25, y + r * 0.42, z + r * 0.30, r * 0.52, r * 0.44, r * 0.52, "jelly_light", n=10, rows=5, foot=1.0)
        if i < 7:
            k.ring(x, y - r * 0.60, z, r * 0.66, r * 0.10, "jelly_stem", n=12, m=5)
    for j in range(8):
        x, _, z = _polar(j * math.tau / 8, 0.80, 0)
        k.ball(x, 0.06, 0.5 + z, 0.17, 0.13, 0.17, "jelly_stem" if j % 2 else "jelly", n=7, rows=3, foot=0.9)
    return fit(k, low, high)


def _lickmaw(low, high):
    """A coiled tongue that tapers to a curl, with a paler underside and rows of buds."""
    k = Kit()
    n = 16
    t = np.linspace(0, 1, n)
    line = np.stack([0.42 * np.sin(t * 5.2) * (1 - 0.6 * t) - 0.05, 0.35 + 4.5 * t, 0.33 + 0.36 * np.cos(t * 5.2) * (1 - 0.6 * t)], axis=1)
    k.tube(line, 0.62, "maw", n=13, r2=0.14, caps=False)
    k.ball(*line[-1], 0.17, 0.24, 0.17, "maw_light", n=9, rows=5, foot=1.0)
    for i in range(1, n - 1):
        r = 0.62 + (0.14 - 0.62) * t[i]
        a = 1.05 + 0.25 * math.sin(i)
        for w in (-0.42, 0.42):
            k.ball(line[i][0] + math.cos(a + w) * r * 0.96, line[i][1], line[i][2] + math.sin(a + w) * r * 0.96, 0.10 * (1.15 - 0.6 * t[i]), 0.085, 0.10 * (1.15 - 0.6 * t[i]), "maw_light", n=7, rows=3, foot=1.0)
        if i % 3 == 0:
            k.ring(line[i][0], line[i][1], line[i][2], r * 1.0, r * 0.10, "maw_dark", n=14, m=5)
    k.lathe(-0.05, -0.02, 0.45, [(0.98, 0.0), (0.92, 0.14), (0.74, 0.34), (0.55, 0.52)], "maw_dark", n=15, crease=80.0)
    for j in range(7):
        x, _, z = _polar(j * 0.9, 0.86, 0)
        k.ball(x - 0.05, 0.12, 0.45 + z, 0.16, 0.12, 0.16, "maw", n=7, rows=3, foot=0.9)
    return fit(k, low, high)


def _slipstack(low, high):
    """A sheaf of straight violet pipes, hollow, with pale lips."""
    k = Kit()
    pipes = ((0.0, 0.05, 6.1, 0.27), (-0.42, 0.12, 5.3, 0.22), (0.42, 0.0, 5.6, 0.22), (-0.20, 0.42, 4.5, 0.21), (0.24, 0.46, 4.1, 0.20), (-0.66, -0.12, 4.0, 0.18), (0.68, 0.24, 3.6, 0.18), (0.14, -0.34, 4.9, 0.20), (-0.55, 0.40, 3.0, 0.16), (0.52, 0.52, 2.5, 0.16), (0.0, 0.66, 2.1, 0.15), (-0.88, 0.16, 2.0, 0.14))
    for i, (x, z, h, r) in enumerate(pipes):
        foot, top = np.array([x * 0.62, 0.0, z * 0.62]), np.array([x * 1.12, h, z * 1.05])
        k.tube([foot, top], r, "slip" if i % 3 else "slip_dark", n=9, r2=r * 0.94, caps=False)
        way = kit.unit(top - foot)
        with k.at(*top, rx=math.acos(float(way[1])), ry=math.atan2(way[0], way[2])):
            k.lathe(0, 0, 0, [(r * 0.95, -0.10), (r * 1.14, -0.02), (r * 1.08, 0.08), (r * 0.72, 0.05), (r * 0.62, -0.12)], "slip_cap", n=9, top=False, crease=80.0, foot=1.0, wound=True)
            k.cyl(0, -0.11, 0, r * 0.68, 0.012, "ink", b=0.0, n=9, foot=1.0)
        for s in (0.34, 0.68):
            if h * s > 0.8:
                p = foot + (top - foot) * s
                k.ring(*p, r * 0.99, r * 0.16, "slip_cap" if i % 2 else "slip_dark", n=9, m=4)
    k.lathe(0, -0.03, 0.10, [(0.92, 0.0), (0.84, 0.18), (0.62, 0.36)], "slip_dark", n=14, crease=80.0)
    return fit(k, low, high)


def _stingfrond(low, high):
    """A teal trunk with skirts of frills and long fronds that hang from its crown."""
    k = Kit()
    spine = np.array([(0.1, 0.0, 0.35), (0.0, 1.3, 0.42), (0.12, 2.7, 0.40), (-0.05, 4.0, 0.42), (-0.40, 4.75, 0.42)])
    k.tube(spine, 0.27, "sting", n=10, r2=0.17, bend=3, caps=False)
    for i, (y, x) in enumerate(((0.95, 0.03), (1.95, 0.05), (2.95, 0.10))):
        for j in range(8):
            a = math.tau * (j + 0.5 * (i % 2)) / 8
            p = np.array([x, y, 0.41])
            k.tube([p + _polar(a, 0.20, 0.0), p + _polar(a, 0.44, 0.06), p + _polar(a, 0.56, -0.16)], 0.085, "sting_light" if j % 2 else "sting_dark", n=5, r2=0.015, caps=False)
    k.ball(-0.40, 4.78, 0.42, 0.34, 0.27, 0.32, "sting_dark", n=11, rows=5, foot=1.0)
    k.ball(-0.40, 4.95, 0.42, 0.22, 0.16, 0.21, "sting_light", n=9, rows=4, foot=1.0)
    for j in range(13):
        a = j * math.tau / 13
        long = 0.92 + 0.28 * math.sin(j * 2.3)
        p = np.array([-0.40, 4.80, 0.42])
        k.tube([p + _polar(a, 0.25, 0.0), p + _polar(a, 0.62, 0.20), p + _polar(a, 0.90, -0.25), p + _polar(a, 0.96, -0.25 - long)], 0.060, "sting" if j % 3 else "sting_light", n=5, r2=0.014, bend=2, caps=False)
        k.ball(*(p + _polar(a, 0.96, -0.30 - long)), 0.055, 0.075, 0.055, "sting_light", n=6, rows=3, foot=1.0)
    _roots(k, "sting_dark", 0.27, 7, 6, 2.3, 1.2)
    k.batches[-7:] = [(m, t + np.array([0.1, 0.0, 0.35]), n, s, j) for m, t, n, s, j in k.batches[-7:]]
    return fit(k, low, high)


def _sunnycomb(low, high):
    """A column of golden bubbles, honeycomb cells in the biggest."""
    k, rng = Kit(), np.random.default_rng(12)
    k.tube([(0, 0, 0), (0.12, 2.0, -0.05), (-0.05, 4.0, 0.0), (0.05, 5.4, 0.0)], 0.52, "comb_dark", n=12, r2=0.20, bend=2, caps=False)
    for i in range(22):
        t = i / 21.0
        a, r = i * 2.4, 0.42 * (1.0 - 0.48 * t) * rng.uniform(0.85, 1.12)
        far = 0.40 * (1.0 - 0.55 * t)
        x, y, z = math.cos(a) * far, 0.55 + 4.9 * t, math.sin(a) * far
        k.ball(x, y, z, r, r * 0.92, r, ("comb", "comb_light", "comb")[i % 3], n=10, rows=5, foot=1.0)
        if i % 2 == 0:
            way = kit.unit(np.array([math.cos(a), 0.30, math.sin(a)]))
            p = np.array([x, y, z]) + way * r * 0.90
            with k.at(*p, rx=math.acos(float(way[1])), ry=math.atan2(way[0], way[2])):
                k.lathe(0, 0, 0, [(r * 0.52, -0.05), (r * 0.46, 0.07), (r * 0.30, 0.06), (r * 0.24, 0.0)], "comb_dark" if i % 3 else "comb", n=6, top=False, crease=30.0, foot=1.0, wound=True)
                k.cyl(0, 0.0, 0, r * 0.28, 0.012, "ink", b=0.0, n=6, foot=1.0)
    k.ball(0.05, 5.72, 0, 0.24, 0.26, 0.24, "comb_light", n=10, rows=5, foot=1.0)
    for j in range(11):
        k.ball(*_polar(j * math.tau / 11, 0.80 + 0.10 * (j % 2), 0.05), 0.17, 0.12, 0.17, "comb_dark" if j % 2 else "comb", n=7, rows=3, foot=0.9)
    return fit(k, low, high)


def _teflilly(low, high):
    """A leaning crimson stem with a drooping many-petalled flower."""
    k = Kit()
    spine = np.array([(0.25, 0.0, -0.2), (0.75, 1.0, -0.35), (0.40, 2.3, -0.55), (0.10, 3.6, -0.62), (-0.15, 4.7, -0.60)])
    k.tube(spine, 0.30, "tef", n=10, r2=0.17, bend=3, caps=False)
    for i, t in enumerate((0.22, 0.42, 0.60, 0.78)):
        q = t * 4
        j = int(q)
        p = spine[j] + (spine[j + 1] - spine[j]) * (q - j)
        k.ring(*p, 0.30 - 0.11 * t, 0.055, "tef_dark", n=11, m=5)
    heart = spine[-1]
    for ring, (count, long, rise, mat) in enumerate(((7, 1.30, 0.10, "tef"), (6, 0.98, 0.45, "tef_light"), (4, 0.62, 0.70, "tef"))):
        for j in range(count):
            a = math.tau * (j + 0.5 * ring) / count
            pts = [heart + _polar(a, 0.12, 0.05), heart + _polar(a, long * 0.55, rise), heart + _polar(a, long, rise - 0.30 + 0.28 * ring), heart + _polar(a, long * 1.02, rise - 0.85 + 0.55 * ring)]
            _petal(k, pts, 0.30 - 0.05 * ring, mat)
    k.ball(*(heart + (0, 0.42, 0)), 0.25, 0.42, 0.25, "tef_dark", n=10, rows=6, foot=1.0)
    for j in range(5):
        k.ball(*(heart + _polar(j * 1.26, 0.16, 0.82)), 0.075, 0.10, 0.075, "tef_light", n=6, rows=3, foot=1.0)
    k.ball(0.25, 0.10, -0.2, 0.42, 0.26, 0.40, "tef_dark", n=11, rows=4, foot=0.9)
    return fit(k, low, high)


def _petal(k, points, wide, mat, steps=6):
    """A folded leaf along `points`, pointed at its end, with a back."""
    pts = np.array(points, dtype=np.float64)
    t = np.linspace(0, len(pts) - 1, steps + 1)
    line = np.stack([np.interp(t, np.arange(len(pts)), pts[:, i]) for i in range(3)], axis=1)
    way = np.gradient(line, axis=0)
    side = np.cross(way, (0.0, 1.0, 0.0))
    side /= np.maximum(np.linalg.norm(side, axis=1), 1e-9)[:, None]
    up = np.cross(side, way)
    up /= np.maximum(np.linalg.norm(up, axis=1), 1e-9)[:, None]
    half = (wide * np.sin(np.clip(np.linspace(0.18, 1.0, steps + 1), 0, 1) * math.pi * 0.98) + 0.012)[:, None]
    a, b, mid, under = line - side * half + up * half * 0.35, line + side * half + up * half * 0.35, line, line - up * 0.03
    tris = []
    for i in range(steps):
        for p, q, turn in ((a, mid, False), (mid, b, False), (b, under, False), (under, a, False)):
            tris += [(p[i], q[i + 1], p[i + 1]), (p[i], q[i], q[i + 1])]
    k.emit(np.array(tris), mat, crease=70.0, foot=1.0)


def _yumako(low, high):
    """A knotted trunk whose branches end in round red fruit under a pair of leaves."""
    k, rng = Kit(), np.random.default_rng(8)
    spine = np.array([(0.0, 0.0, 0.25), (0.12, 1.5, 0.28), (-0.12, 3.0, 0.22), (0.08, 4.5, 0.28), (-0.05, 5.9, 0.25)])
    k.tube(spine, 0.34, "yumako_bark", n=10, r2=0.12, bend=3, caps=False)
    k.tube([(0.25, 0.0, 0.45), (-0.25, 1.4, 0.05), (0.20, 2.8, 0.05), (-0.1, 4.0, 0.42)], 0.15, "deadwood_light", n=7, r2=0.07, bend=3, caps=False)  # a creeper wound round it
    ends = [(spine[-1] + (0, 0.35, 0), 0.30)]
    for i in range(9):
        t = 0.38 + 0.58 * i / 8
        q = t * 4
        j = min(int(q), 3)
        p = spine[j] + (spine[j + 1] - spine[j]) * (q - j)
        a = i * 2.4
        long = 1.28 * (1.12 - 0.55 * t) * rng.uniform(0.85, 1.1)
        e = p + _polar(a, long, 0.55 + 0.3 * t)
        k.tube([p, p + _polar(a, long * 0.55, 0.10), e], 0.105 * (1.2 - 0.4 * t), "yumako_bark", n=7, r2=0.05, bend=2, caps=False)
        ends.append((e, 0.24 * rng.uniform(0.9, 1.1)))
    for i, (e, r) in enumerate(ends):
        k.ball(e[0], e[1] + r * 0.6, e[2], r, r * 0.94, r, "yumako", n=11, rows=6, foot=1.0)
        k.ball(e[0], e[1] + r * 1.5, e[2], r * 0.20, r * 0.14, r * 0.20, "yumako_leaf", n=6, rows=3, foot=1.0)
        for w in (0.0, 2.1, 4.2):
            c = e + (0, r * 1.45, 0)
            _petal(k, [c, c + _polar(w + i, r * 0.9, r * 0.30), c + _polar(w + i, r * 1.7, -r * 0.25)], r * 0.36, "yumako_leaf", steps=4)
    _roots(k, "yumako_bark", 0.33, 7, 15, 2.2, 1.3)
    k.batches[-7:] = [(m, t + np.array([0.0, 0.0, 0.25]), n, s, j) for m, t, n, s, j in k.batches[-7:]]
    return fit(k, low, high)


def _water_cane(low, high):
    k = Kit()
    spine = np.array([(0.0, 0.0, 0.0), (0.03, 0.32, 0.0), (0.09, 0.64, 0.0), (0.20, 0.98, 0.0)])
    k.tube(spine, 0.050, "cane", n=8, r2=0.036, bend=2, caps=False)
    for i, t in enumerate((0.55, 1.15, 1.75, 2.35)):
        j = int(t)
        p = spine[j] + (spine[j + 1] - spine[j]) * (t - j)
        k.ring(*p, 0.047 - 0.003 * i, 0.012, "cane_dark", n=9, m=4)
    k.lathe(0.215, 1.00, 0, [(0.040, -0.03), (0.095, 0.05), (0.105, 0.11), (0.075, 0.17), (0.050, 0.15), (0.040, 0.10)], "cane_cap", n=10, top=False, crease=80.0, foot=1.0, wound=True)
    k.cyl(0.215, 1.10, 0, 0.048, 0.006, "ink", b=0.0, n=8, foot=1.0)
    for j in range(5):
        a = j * math.tau / 5
        k.tube([(0.215 + math.cos(a) * 0.07, 1.14, math.sin(a) * 0.07), (0.215 + math.cos(a) * 0.11, 1.21, math.sin(a) * 0.11)], 0.018, "cane_cap", n=5, r2=0.004, caps=False)
    return fit(k, low, high)


def _farm_tree(low, high):
    """The tree an agricultural tower grows: an ordinary one, its trunk tied to a stake."""
    k = cozy_nature.build_tree("tree-plant", 6019, "canopy_meadow", 6.2, 1.45, "twin")
    k.box(0.62, 0.0, 0.20, 0.10, 2.3, 0.10, "plank", b=0.02)
    for y in (1.0, 1.9):
        k.tube([(0.62, y, 0.20), (0.30, y + 0.03, 0.42), (-0.05, y, 0.32), (0.30, y - 0.03, 0.02), (0.62, y, 0.20)], 0.035, "farm_rope", n=4, caps=False)
    return fit(k, low, high)


PLANTS = {
    "dead-grey-trunk": (_dead_stump, (-0.78, -0.18, -0.86), (0.83, 3.07, 0.83)),
    "dry-tree": (_dry_stump, (-0.40, -0.16, -0.51), (0.61, 1.78, 0.55)),
    "dead-tree-desert": (lambda a, b: _bare_tree(a, b, 21, False), (-1.48, -0.09, -1.07), (1.28, 4.25, 1.29)),
    "dry-hairy-tree": (lambda a, b: _bare_tree(a, b, 22, True), (-1.44, -0.09, -1.46), (1.35, 5.18, 1.39)),
    "dead-dry-hairy-tree": (_fallen_tree, (-2.81, -0.04, -0.90), (2.39, 0.76, 1.00)),
    "ashland-lichen-tree": (lambda a, b: _ashland(a, b, False), (-1.18, 0.01, -0.51), (1.99, 4.31, 0.34)),
    "ashland-lichen-tree-flaming": (lambda a, b: _ashland(a, b, True), (-1.18, 0.01, -0.51), (1.99, 4.31, 0.34)),
    "boompuff": (_boompuff, (-0.85, -0.08, -0.91), (1.00, 4.50, 1.02)),
    "cuttlepop": (_cuttlepop, (-0.71, -0.11, -0.05), (0.69, 5.49, 1.11)),
    "funneltrunk": (_funneltrunk, (-1.46, -0.16, -0.79), (1.13, 6.10, 0.57)),
    "hairyclubnub": (_hairyclubnub, (-1.64, -0.15, -0.52), (2.03, 7.01, 0.96)),
    "jellystem": (_jellystem, (-1.34, -0.11, -0.24), (1.06, 6.61, 1.32)),
    "lickmaw": (_lickmaw, (-0.98, -0.11, -0.33), (1.03, 5.14, 0.99)),
    "slipstack": (_slipstack, (-1.23, -0.14, -0.52), (1.02, 6.39, 0.64)),
    "stingfrond": (_stingfrond, (-1.54, -0.13, -0.43), (0.75, 5.01, 1.29)),
    "sunnycomb": (_sunnycomb, (-0.90, -0.10, -0.96), (1.08, 5.98, 0.77)),
    "teflilly": (_teflilly, (-1.66, -0.15, -1.61), (1.03, 5.97, 0.47)),
    "yumako-tree": (_yumako, (-1.72, -0.11, -0.46), (1.14, 7.39, 1.01)),
    "water-cane": (_water_cane, (-0.03, 0.00, 0.10), (0.35, 1.22, 0.25)),
    "tree-plant": (_farm_tree, (-1.45, -0.11, -1.78), (1.74, 6.21, 1.53)),
}


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    return {name: lambda path, name=name, spec=spec: kit.save(path, [Node(name, spec[0](*spec[1:]))]) for name, spec in PLANTS.items()}
