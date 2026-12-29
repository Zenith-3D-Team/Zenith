#!/usr/bin/env python3
"""Cozy's things of the ground: the oil patch and the acid geyser. Sizes are in tiles."""

import math

import numpy as np

import cozy_kit as kit
from cozy_kit import Kit, Node

kit.PALETTE.update({
    "oil": ("#2C2F3A", 0.22, 0.00), "oil_sheen": ("#5C6FA8", 0.25, 0.00), "oil_sheen_warm": ("#A9789F", 0.25, 0.00),
    "sulfur": ("#E2BC58", 0.90, 0.00), "sulfur_light": ("#F0D680", 0.90, 0.00), "sulfur_dark": ("#C2964C", 0.92, 0.00),
    "acid": ("#D8DF6A", 0.35, 0.00),
})


def blob(n, rx, rz, rough, seed, phase=0.0):
    """A wavy outline round the middle: n points (x, z)."""
    rng = np.random.default_rng(seed)
    a = np.arange(n) * math.tau / n
    wave = 1.0 + sum(rough / w * np.sin(w * a + rng.uniform(0, math.tau)) for w in (2, 3, 5))
    return np.stack([np.cos(a) * rx * wave, np.sin(a) * rz * wave], axis=1)


def rising(outline, steps, at=(0.0, 0.0)):
    """Rings for Kit.loft: the outline scaled by each step's first number, at its second's height."""
    return [np.stack([at[0] + outline[:, 0] * s, np.full(len(outline), y), at[1] + outline[:, 1] * s], axis=1) for s, y in steps]


def pebble(k, x, y, z, r, mat, rng, sides=7):
    """A rounded stone of about 40 triangles."""
    o = blob(sides, r * rng.uniform(0.9, 1.15), r * rng.uniform(0.8, 1.0), 0.16, int(rng.integers(1 << 30)))
    h = r * rng.uniform(0.75, 1.05)
    with k.at(x, y, z, ry=rng.uniform(0, math.tau)):
        k.loft(rising(o, [(0.92, -0.25 * h), (1.0, 0.25 * h), (0.80, 0.72 * h), (0.42, 0.95 * h)]), mat, crease=42.0, edge_bands=(2,))


def _swirl(k, r, a0, a1, wide, mat, y=0.066, steps=9):
    """A crescent of colour on the oil, pointed at both ends."""
    a = np.linspace(a0, a1, steps + 1)
    half = wide * 0.5 * np.sin(np.linspace(0.0, math.pi, steps + 1))
    put = lambda i, s: (math.cos(a[i]) * (r + s * half[i]), y, math.sin(a[i]) * (r + s * half[i]) * 0.80)
    k.flat([t for i in range(steps) for t in ((put(i, -1), put(i + 1, 1), put(i, 1)), (put(i, -1), put(i + 1, -1), put(i + 1, 1)))], mat, kit.PLAIN)


def build_crude_oil():
    """A dark pool with a rainbow sheen and bubbles, in a soft rim of earth and stones."""
    k, rng = Kit(), np.random.default_rng(11)
    o = blob(26, 0.90, 0.73, 0.07, 5)
    k.loft(rising(o, [(1.05, 0.0), (0.99, 0.055), (0.90, 0.10), (0.82, 0.095), (0.72, 0.035)]), "earth", top=False, crease=70.0, edge_bands=(1,), wound=True)
    pool = rising(o, [(0.78, 0.055)])[0]
    k.flat([(pool[0], pool[j + 1], pool[j]) for j in range(1, len(pool) - 1)], "oil", kit.PLAIN)
    for (r, a0, a1, wide, mat) in ((0.50, 0.3, 2.3, 0.075, "oil_sheen"), (0.40, 0.7, 2.2, 0.06, "oil_sheen_warm"), (0.46, 3.6, 5.2, 0.08, "oil_sheen"), (0.35, 3.9, 5.0, 0.05, "oil_sheen_warm")):
        _swirl(k, r, a0, a1, wide, mat)
    for x, z, r in ((-0.34, -0.18, 0.085), (0.05, 0.02, 0.06), (0.40, 0.10, 0.07), (-0.06, -0.30, 0.045)):
        k.dome(x, 0.05, z, r, r * 0.9, "oil", n=10, rows=3, foot=1.0)
    for i, a in enumerate((0.2, 0.75, 1.9, 2.8, 3.5, 4.3, 5.4)):
        r = (0.115, 0.075, 0.10, 0.12, 0.07, 0.10, 0.09)[i]
        c = 0.93
        pebble(k, math.cos(a) * 0.90 * c, 0.05, math.sin(a) * 0.73 * c, r, ("stone", "earth_light", "stone_dark")[i % 3], rng)
    return k


def build_geyser():
    """A golden mound of sulphur with a crater of acid, terraces round it and crusts on its foot."""
    k, rng = Kit(), np.random.default_rng(12)
    foot = blob(26, 0.88, 1.17, 0.09, 21)
    k.loft(rising(foot, [(1.03, -0.03), (1.0, 0.05), (0.93, 0.085)]), "sulfur_dark", crease=60.0, edge_bands=(1,))
    top = (0.02, -0.42)
    for (rx, rz, low, high, mat, seed) in ((0.72, 0.74, 0.07, 0.20, "sulfur", 31), (0.54, 0.54, 0.18, 0.34, "sulfur_light", 32)):
        k.loft(rising(blob(20, rx, rz, 0.07, seed), [(1.0, low), (0.95, high - 0.03), (0.87, high)], (top[0], top[1] + 0.22 * rx)), mat, crease=60.0, edge_bands=(1,))
    k.loft(rising(blob(18, 0.40, 0.40, 0.05, 33), [(1.0, 0.30), (0.82, 0.46), (0.64, 0.60), (0.55, 0.63), (0.47, 0.60), (0.42, 0.46)], top), "sulfur", top=False, crease=60.0, edge_bands=(2,), wound=True)
    k.cyl(top[0], 0.46, top[1], 0.19, 0.045, "acid", b=0.0, n=14, foot=1.0)
    for x, z, r in ((0.05, -0.38, 0.05), (-0.05, -0.47, 0.035)):
        k.dome(x, 0.49, z, r, r, "acid", n=8, rows=2, foot=1.0)
    # two small vents and a run of acid down the south side
    for x, z, r, h in ((-0.42, 0.42, 0.17, 0.16), (0.40, 0.58, 0.13, 0.12)):
        k.lathe(x, 0.06, z, [(r, 0.0), (r * 0.74, h * 0.75), (r * 0.56, h), (r * 0.42, h * 0.92), (r * 0.38, h * 0.6)], "sulfur_light", n=12, top=False, crease=60.0, edge_bands=(1,), wound=True)
        k.cyl(x, 0.06 + h * 0.55, z, r * 0.40, 0.01, "acid", b=0.0, n=10, foot=1.0)
    for x, z, rx, rz in ((0.10, 0.42, 0.20, 0.13), (-0.05, 0.76, 0.24, 0.15)):
        ring = rising(blob(14, rx, rz, 0.10, int(z * 100)), [(1.0, 0.094)], (x, z))[0]
        k.flat([(ring[0], ring[j + 1], ring[j]) for j in range(1, len(ring) - 1)], "acid", kit.PLAIN)
    for x, z, r in ((-0.68, 0.10, 0.11), (0.62, 0.20, 0.13), (-0.56, 0.86, 0.10), (0.30, 0.95, 0.09), (0.60, -0.70, 0.12), (-0.50, -0.84, 0.10)):
        pebble(k, x, 0.05, z, r, "sulfur_dark" if r > 0.105 else "sulfur_light", rng)
    return k


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    makers = {"crude-oil": build_crude_oil, "sulfuric-acid-geyser": build_geyser}
    return {name: lambda path, name=name, make=make: kit.save(path, [Node(name, make())]) for name, make in makers.items()}
