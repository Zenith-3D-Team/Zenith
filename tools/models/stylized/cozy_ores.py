#!/usr/bin/env python3
"""Cozy's ores: soft-edged gems. `<ore>-1` to `-3` lie by the dozen on every tile, so they stay under 100 triangles;
`<ore>`, `-rich` and `-sparse` are the heaps drawn once a tile when scattering is off."""

import math

import numpy as np

import cozy_kit as kit
from cozy_ground import blob, rising
from cozy_kit import Kit, Node
from cozy_rocks import Boulder, crystal, fit

kit.PALETTE.update({  # a gem, its lighter and its darker neighbours, the earth they lie in
    "ore_coal": ("#50525E", 0.70, 0.00), "ore_coal_light": ("#737687", 0.62, 0.00), "ore_coal_dark": ("#393A45", 0.78, 0.00), "soil_coal": ("#6F665F", 0.95, 0.00),
    "ore_orange": ("#DE7C48", 0.72, 0.00), "ore_orange_light": ("#F3A877", 0.66, 0.00), "ore_orange_dark": ("#B05636", 0.78, 0.00), "soil_orange": ("#A87A5C", 0.95, 0.00),
    "ore_blue": ("#7990A6", 0.76, 0.00), "ore_blue_light": ("#A6B9C9", 0.70, 0.00), "ore_blue_dark": ("#566C82", 0.82, 0.00), "soil_blue": ("#8E8A86", 0.95, 0.00),
    "ore_sand": ("#D6B377", 0.82, 0.00), "ore_sand_light": ("#EFD6A3", 0.78, 0.00), "ore_sand_dark": ("#AB8653", 0.86, 0.00), "soil_sand": ("#AD9473", 0.95, 0.00),
    "ore_green": ("#79C94C", 0.62, 0.00), "ore_green_light": ("#B1EA78", 0.56, 0.00), "ore_green_dark": ("#4B9238", 0.70, 0.00), "soil_green": ("#7F8A5C", 0.95, 0.00),
    "ore_violet": ("#7C62BE", 0.58, 0.02), "ore_violet_light": ("#AE98E2", 0.52, 0.02), "ore_violet_dark": ("#54408A", 0.66, 0.02), "soil_violet": ("#6F6478", 0.95, 0.00),
    "ore_chalk": ("#E4DCD2", 0.80, 0.00), "ore_chalk_light": ("#FBF6EC", 0.74, 0.00), "ore_chalk_dark": ("#BDB0A8", 0.86, 0.00), "soil_chalk": ("#B5A89C", 0.95, 0.00),
})


def _sides(seed, *rows):
    """Directions of a gem's flat sides: rows of (how many, how high they look, in degrees)."""
    rng, out = np.random.default_rng(seed), []
    for n, up in rows:
        turn = rng.uniform(0, math.tau)
        for i in range(n):
            a, h = turn + math.tau * (i + rng.uniform(-0.20, 0.20)) / n, math.radians(up + rng.uniform(-9, 9))
            out.append((math.cos(a) * math.cos(h), math.sin(h), math.sin(a) * math.cos(h)))
    return np.array(out)


def _gem(k, mat, x, z, r, tall, seed, bevel=0.13, y=0.0):
    """One lump, sunk a little into the ground: five sides round it, three above them and a top; a chip (no bevel) has six in all."""
    dirs = _sides(seed, (5, 8), (3, 48), (1, 86)) if bevel else _sides(seed, (5, 28), (1, 82))
    Boulder(seed, at=(x, y + r * tall * 0.30, z), size=(r, r * tall * 1.15, r * 0.92), rough=0.10, floor=y, dirs=dirs).build(k, mat, bevel=bevel, foot=0.78 if bevel else 0.9)


def _rock(low, high, seed, ore, tall):
    """A numbered one: a big gem with a small one against it."""
    k = Kit()
    _gem(k, ore, 0.0, 0.0, 0.17, tall, seed)
    a = seed * 2.4
    _gem(k, ore + ("_light", "_dark")[seed % 2], math.cos(a) * 0.15, math.sin(a) * 0.15, 0.080, tall, seed + 50, bevel=0.0)
    return fit(k, low, high)


def _heap(low, high, seed, ore, tall, big, small, wide):
    """Gems in a patch of bare earth: `big` soft-edged ones, `small` plain chips round them."""
    k, rng = Kit(), np.random.default_rng(seed)
    if wide:
        k.loft(rising(blob(11, wide, wide * 0.9, 0.14, seed), [(1.0, -0.03), (0.88, 0.012)]), "soil" + ore[3:], crease=80.0, foot=0.9)
    tone = lambda i: ore + ("", "_light", "", "_dark")[i % 4]
    for i in range(big):
        a, far = i * 2.4 + rng.uniform(0, 0.5), 0.52 * math.sqrt((i + 0.3) / big)
        _gem(k, tone(i), math.cos(a) * far, math.sin(a) * far, rng.uniform(0.15, 0.20), tall, seed + i)
    for i in range(small):
        a, far = i * 2.4 + 1.1, 0.26 + 0.46 * math.sqrt((i + 0.5) / small)
        _gem(k, tone(i + 1), math.cos(a) * far, math.sin(a) * far, rng.uniform(0.06, 0.10), tall, seed + 30 + i, bevel=0.0)
    return fit(k, low, high)


def _spar(low, high, seed, ore, tall):
    """Calcite and tungsten: blocks with short crystals growing between them."""
    k, rng = Kit(), np.random.default_rng(seed)
    k.loft(rising(blob(16, 0.72, 0.66, 0.16, seed), [(1.0, -0.03), (0.92, 0.012), (0.80, 0.022)]), "soil" + ore[3:], crease=80.0, foot=0.9)
    for i in range(7):
        a, far = i * 2.4, 0.56 * math.sqrt((i + 0.2) / 7)
        _gem(k, ore + ("", "_dark", "")[i % 3], math.cos(a) * far, math.sin(a) * far, rng.uniform(0.15, 0.21), tall, seed + i)
    for i in range(9):
        a, far = i * 2.4 + 1.2, 0.16 + 0.50 * math.sqrt((i + 0.5) / 9)
        lean = rng.uniform(0.2, 0.6)
        crystal(k, (math.cos(a) * far, -0.02, math.sin(a) * far), (math.cos(a) * lean, 1.0, math.sin(a) * lean), rng.uniform(0.045, 0.07), rng.uniform(0.17, 0.26), ore + "_light", tip=ore + "_light", n=6, point=0.35, spin=i, flat=0.88)
    for i in range(10):
        a, far = i * 2.4 + 0.6, 0.62 + 0.16 * (i % 3) / 2
        _gem(k, ore + ("_dark", "", "_light")[i % 3], math.cos(a) * far, math.sin(a) * far, rng.uniform(0.045, 0.075), tall, seed + 40 + i, bevel=0.0)
    return fit(k, low, high)


def _scrap(low, high):
    """Bits of machines half sunk in rust-red dust: a crate lid, a gear, a coil, a pipe, plates and a can."""
    k = Kit()
    k.loft(rising(blob(14, 0.70, 0.62, 0.15, 5), [(1.0, -0.03), (0.90, 0.012)]), "soil_orange", crease=80.0, foot=0.9)
    with k.at(-0.34, 0.06, -0.30, ry=0.5, rx=0.22):
        k.box(0, 0, 0, 0.44, 0.07, 0.32, "clay", b=0.018)
        k.box(0, 0.07, 0, 0.46, 0.018, 0.06, "iron_light", b=0.0)
        k.box(0.10, 0.07, 0.0, 0.05, 0.022, 0.33, "iron_light", b=0.0)
    with k.at(0.32, 0.05, -0.26, rx=0.35, rz=-0.25):
        k.prism(0, 0, 0, kit.gear_outline(0.20, 8, 0.24, land=0.36), 0.06, "gold", b=0.0, hole=0.08)
    k.tube([(-0.62, 0.07, 0.22), (-0.38, 0.09, 0.38), (-0.12, 0.08, 0.36)], 0.055, "steel_soft", n=7, caps=True)
    k.ring(-0.62, 0.07, 0.22, 0.056, 0.020, "iron_light", n=7, m=3, rx=math.pi * 0.5, rz=0.8)
    with k.at(0.06, 0.09, 0.06, rz=1.35, ry=0.6):
        for i in range(4):
            k.ring(0, i * 0.055 - 0.08, 0, 0.085, 0.022, "copper_soft", n=9, m=3)
        k.cyl(0, -0.12, 0, 0.055, 0.25, "slate_dark", b=0.0, n=8)
    with k.at(0.40, 0.03, 0.26, ry=-0.5, rx=-0.18):
        k.box(0, 0, 0, 0.36, 0.045, 0.26, "sky", b=0.014)
        for x, z in ((-0.13, -0.08), (0.13, -0.08), (-0.13, 0.08), (0.13, 0.08)):
            k.bolt(x, z, 0.018, "iron_light", y=0.045, n=5)
    with k.at(0.02, 0.09, -0.50, rz=1.5, ry=0.3):
        k.lathe(0, -0.09, 0, [(0.080, 0.0), (0.086, 0.012), (0.080, 0.024), (0.080, 0.15), (0.086, 0.162), (0.080, 0.174)], "tomato", n=10, crease=60.0)
    for i, (x, z, r) in enumerate(((-0.10, 0.60, 0.07), (0.66, 0.02, 0.06), (-0.66, -0.04, 0.06), (0.10, 0.30, 0.05), (0.58, -0.52, 0.05), (-0.24, 0.10, 0.06))):
        _gem(k, ("steel_soft", "clay", "slate_dark")[i % 3], x, z, r, 0.8, 70 + i, bevel=0.0)
    return fit(k, low, high)


ORES = {"coal": ("ore_coal", 0.75), "copper-ore": ("ore_orange", 0.75), "iron-ore": ("ore_blue", 0.75), "stone": ("ore_sand", 0.70), "uranium-ore": ("ore_green", 0.95)}
BOXES = {  # the space each one fills, as shipped before: half width, height, half depth
    "coal-1": (0.19, 0.11, 0.17), "coal-2": (0.19, 0.10, 0.17), "coal-3": (0.16, 0.12, 0.19), "copper-ore-1": (0.19, 0.13, 0.17), "copper-ore-2": (0.17, 0.13, 0.18), "copper-ore-3": (0.17, 0.11, 0.16),
    "iron-ore-1": (0.21, 0.11, 0.17), "iron-ore-2": (0.16, 0.11, 0.17), "iron-ore-3": (0.16, 0.12, 0.17), "stone-1": (0.19, 0.12, 0.17), "stone-2": (0.14, 0.14, 0.18), "stone-3": (0.19, 0.09, 0.21),
    "uranium-ore-1": (0.19, 0.16, 0.17), "uranium-ore-2": (0.17, 0.17, 0.18), "uranium-ore-3": (0.16, 0.15, 0.16),
    "coal": (0.74, 0.15, 0.77), "coal-rich": (0.70, 0.20, 0.80), "coal-sparse": (0.63, 0.13, 0.60), "copper-ore": (0.75, 0.14, 0.74), "copper-ore-rich": (0.82, 0.19, 0.76), "copper-ore-sparse": (0.53, 0.11, 0.58),
    "iron-ore": (0.70, 0.17, 0.76), "iron-ore-rich": (0.75, 0.17, 0.76), "iron-ore-sparse": (0.68, 0.12, 0.57), "stone": (0.71, 0.17, 0.69), "stone-rich": (0.76, 0.20, 0.75), "stone-sparse": (0.58, 0.10, 0.62),
    "uranium-ore": (0.69, 0.26, 0.76), "uranium-ore-rich": (0.80, 0.22, 0.77), "uranium-ore-sparse": (0.61, 0.17, 0.65),
}


def _build(name):
    if name == "scrap":
        return _scrap((-0.80, -0.03, -0.80), (0.75, 0.31, 0.70))
    if name in ("calcite", "tungsten-ore"):
        return _spar((-0.83, -0.03, -0.81), (0.83, 0.23, 0.85), 301 if name == "calcite" else 302, "ore_chalk" if name == "calcite" else "ore_violet", 0.75)
    ore = max((o for o in ORES if name.startswith(o)), key=len)
    x, y, z = BOXES[name]
    mat, tall = ORES[ore]
    seed, kind = sorted(ORES).index(ore) * 40 + 100, name[len(ore) + 1:]
    if kind.isdigit():
        return _rock((-x, 0.0, -z), (x, y, z), seed + int(kind), mat, tall)
    big, small, wide = {"": (3, 11, 0.68), "rich": (5, 15, 0.70), "sparse": (2, 3, 0.0)}[kind]
    return _heap((-x, -0.03 if wide else 0.0, -z), (x, y, z), seed, mat, tall, big, small, wide)


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    return {name: lambda path, name=name: kit.save(path, [Node(name, _build(name))]) for name in (*BOXES, "calcite", "tungsten-ore", "scrap")}
