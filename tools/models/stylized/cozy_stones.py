#!/usr/bin/env python3
"""Cozy's rocks: field stones with moss, basalt with lava in its joints, chimneys, ice, fulgurites, stromatolites."""

import math

import numpy as np

import cozy_kit as kit
from cozy_kit import Kit, Node
from cozy_ground import blob, rising
from cozy_rocks import Boulder, crystal, fit

kit.PALETTE.update({
    "stone_field": ("#A8A39C", 0.92, 0.00), "stone_field_light": ("#C4BFB6", 0.92, 0.00), "stone_field_dark": ("#7F7A78", 0.94, 0.00),
    "stone_sand": ("#D6B98C", 0.92, 0.00), "stone_sand_light": ("#EAD5AC", 0.92, 0.00), "stone_sand_dark": ("#AE8F68", 0.94, 0.00),
    "moss_soft": ("#7FA552", 0.94, 0.00), "moss_light": ("#A3C468", 0.94, 0.00), "moss_dry": ("#B4AE5E", 0.94, 0.00),
    "basalt_soft": ("#6A5F63", 0.90, 0.00), "basalt_light": ("#85787A", 0.90, 0.00), "basalt_dark": ("#4B4347", 0.92, 0.00), "ash": ("#A3958F", 0.95, 0.00), "sulfur_crust": ("#DDB453", 0.92, 0.00),
    "lava_glow": ("#FF7A2E", 0.60, 0.00),
    "glacier": ("#8DBFD8", 0.55, 0.00), "glacier_light": ("#DDF1F5", 0.50, 0.00), "glacier_dark": ("#5E97BA", 0.60, 0.00),
    "fulgurite": ("#A1605F", 0.55, 0.02), "fulgurite_light": ("#CC8D7F", 0.50, 0.02), "fulgurite_dark": ("#6A3B47", 0.70, 0.00),
    "stroma_copper": ("#D98B4F", 0.88, 0.00), "stroma_copper_light": ("#EDB376", 0.88, 0.00), "stroma_teal": ("#5E9C93", 0.88, 0.00),
    "stroma_iron": ("#8E98A6", 0.88, 0.00), "stroma_iron_light": ("#B8C1CB", 0.88, 0.00), "stroma_blue": ("#5C7EA6", 0.88, 0.00),
})
kit.EMISSIVE["lava_glow"] = [0.88, 0.17, 0.022]


def _pebbles(k, mats, places, seed):
    rng = np.random.default_rng(seed)
    for i, (x, z, r) in enumerate(places):
        Boulder(seed + i, at=(x, r * 0.35, z), size=(r, r * 0.75, r * 0.9), sides=8, rough=0.12, turn=(0, rng.uniform(0, 3), 0), floor=0.0).build(k, mats[i % len(mats)], bevel=0.10, foot=0.9)


def _field_rock(low, high, seed, stone, moss, extra):
    """A big stone with smaller ones leaning on it, a cap of moss and a few cracks."""
    k = Kit()
    main = Boulder(seed, at=(0.05, 0.62, 0.0), size=(0.95, 0.88, 0.80), sides=17, rough=0.16, floor=-0.08).build(k, stone, bevel=0.10, foot=0.82)
    for i, (x, y, z, s, side) in enumerate(((-0.72, 0.26, 0.42, 0.42, 13), (0.80, 0.22, 0.40, 0.36, 12), (-0.62, 0.18, -0.52, 0.30, 11), (0.30, 0.13, 0.80, 0.22, 11), *extra)):
        b = Boulder(seed + 7 * i + 1, at=(x, y, z), size=(s, s * 0.86, s * 0.92), sides=side, rough=0.14, floor=-0.08).build(k, (stone + "_light", stone + "_dark", stone)[i % 3], bevel=0.10, foot=0.82)
        if i < 2:
            b.patch(k, moss[1], (0.1, 1.0, 0.25), 0.62, 0.50, seed=i, thick=0.10, n=11, rings=2, wavy=0.3)
    main.patch(k, moss[0], (0.12, 1.0, 0.22), 0.80, 0.62, seed=seed, thick=0.07, n=20, rings=3, wavy=0.42, spin=0.5)
    main.patch(k, moss[1], (-0.10, 1.0, 0.02), 0.40, 0.30, seed=seed + 1, thick=0.11, n=12, rings=2, wavy=0.3)
    main.patch(k, moss[0], (0.95, 0.40, 0.35), 0.24, 0.16, seed=seed + 2, thick=0.06, n=10, rings=2, wavy=0.3)
    main.crack(k, stone + "_dark", (-0.30, 0.35, 1.0), 0.34, 0.075, spin=1.2, seed=seed)
    main.crack(k, stone + "_dark", (0.45, 0.10, 1.0), 0.26, 0.060, spin=2.0, seed=seed + 1)
    _pebbles(k, (stone + "_light", stone, stone + "_dark"), ((-0.95, 0.66, 0.10), (0.55, 0.88, 0.09), (1.02, 0.05, 0.11)), seed + 40)
    return fit(k, low, high)


def _basalt(low, high, seed, count, hot):
    """Dark blocks heaped up; in the hot one lava shows in the joints between them."""
    k, rng = Kit(), np.random.default_rng(seed)
    if hot:  # what shines out between the blocks
        Boulder(seed + 90, at=(0, 0.45, 0), size=(0.70, 0.56, 0.60), sides=12, floor=0.0).build(k, "lava_glow", bevel=0.05)
    spots = [(0.0, 0.62, -0.02, 0.62)]
    ring = count - 3
    spots += [(math.cos(i * math.tau / ring + 0.3) * 0.74, 0.30, math.sin(i * math.tau / ring + 0.3) * 0.64, rng.uniform(0.36, 0.44)) for i in range(ring)]
    spots += [(-0.42, 0.86, 0.10, 0.36), (0.40, 0.90, -0.16, 0.38)]
    for i, (x, y, z, s) in enumerate(spots):
        b = Boulder(seed + i, at=(x, y, z), size=(s, s * 0.92, s * 0.94), sides=13, rough=0.15, turn=(0, rng.uniform(0, 3), 0), floor=-0.04).build(k, ("basalt_soft", "basalt_dark", "basalt_light")[(i * 2) % 3], bevel=0.10, foot=0.82)
        if i % 3 == 0 and y > 0.5:
            b.patch(k, "ash", (0.1, 1.0, 0.1), 0.55, 0.42, seed=i, thick=0.05, n=12, rings=2, wavy=0.35)
        if hot and i % 2 == 0:
            b.crack(k, "lava_glow", (x * 0.6 - 0.15, 0.45, z * 0.6 + 0.8), 0.42, 0.085, spin=rng.uniform(0, 3), seed=i, lift=0.012)
        elif i % 2:
            b.crack(k, "basalt_dark" if i % 3 else "basalt_light", (x * 0.5 - 0.2, 0.4, z * 0.5 + 0.8), 0.36, 0.06, spin=rng.uniform(0, 3), seed=i)
    _pebbles(k, ("basalt_soft", "basalt_light", "basalt_dark"), ((-0.98, 0.62, 0.12), (0.25, 0.98, 0.11), (1.05, 0.42, 0.10), (0.92, -0.70, 0.09)), seed + 60)
    return fit(k, low, high)


def _chimney(low, high, seed, top, lip, look, glow=False, n=22):
    """A fluted cone of basalt with a ragged mouth; `top`: the mouth's width against the foot's, `lip`: its colour."""
    k, rng = Kit(), np.random.default_rng(seed)
    a = np.arange(n) * math.tau / n
    flute = 1.0 + 0.10 * np.sin(a * 5 + 0.7) + 0.05 * np.sin(a * 11 + 2.0)
    ragged = 0.055 * np.sin(a * 4 + 1.0) + 0.045 * np.sin(a * 7)
    ring = lambda r, y, rough=1.0, rag=0.0: np.stack([np.cos(a) * r * (1 + (flute - 1) * rough), y + ragged * rag, np.sin(a) * r * (1 + (flute - 1) * rough)], axis=1)
    curve = lambda t: top + (1.0 - top) * (1.0 - t) ** 2.0
    body, light, dark = look
    pool = 0.885 if glow else 0.80  # lava stands high enough to be seen over the rim
    k.loft([ring(curve(t), t) for t in (0.0, 0.07, 0.16, 0.27)], dark, top=False, crease=80.0, foot=0.85, wound=True)
    k.loft([ring(curve(0.27) * 1.03, 0.262), *(ring(curve(t), t) for t in (0.31, 0.42, 0.54, 0.66))], body, top=False, crease=80.0, foot=0.92, wound=True)
    k.loft([ring(curve(0.66) * 1.05, 0.652, 0.8), ring(curve(0.70) * 1.02, 0.71, 0.8), ring(curve(0.82), 0.83, 0.7, 0.4), ring(curve(1.0) * 1.05, 0.97, 0.6, 1.0), ring(curve(1.0) * 0.98, 1.0, 0.6, 1.0),
            ring(curve(1.0) * 0.80, 0.97, 0.6, 0.9), ring(curve(1.0) * 0.66, pool, 0.4)], lip, top=False, crease=80.0, edge_bands=(3,), foot=1.0, wound=True)
    k.cyl(0, pool, 0, curve(1.0) * 0.72, 0.012, "lava_glow" if glow else "ink", b=0.0, n=14, foot=1.0)
    for i, (t, w) in enumerate(((0.16, 0.9), (0.5, 1.7), (0.34, 3.0), (0.60, 4.3), (0.22, 5.2), (0.42, 0.2))):  # ledges and knobs down its sides
        r = curve(t) * 0.98
        Boulder(seed + i, at=(math.cos(w) * r, t, math.sin(w) * r), size=(0.20 * (1.2 - t), 0.055, 0.17 * (1.2 - t)), sides=10, rough=0.12, turn=(0, -w, 0)).build(k, light, bevel=0.10)
    _pebbles(k, (light, body, dark), [(math.cos(w) * 0.98, math.sin(w) * 0.98, r) for w, r in ((0.5, 0.13), (1.4, 0.10), (2.6, 0.14), (3.9, 0.11), (5.3, 0.13))], seed + 30)
    for m in range(len(k.batches) - 5, len(k.batches)):  # stones keep their shape when the cone is stretched
        mat, tris, nrm, shade, joint = k.batches[m]
        k.batches[m] = (mat, tris * np.array([1.0, 1.2 / max(high[1], 1.0), 1.0]), nrm, shade, joint)
    return fit(k, low, high)


def _iceberg(low, high, seed, count):
    """Pillars of ice in a ring, the tallest in the middle, with snow at their feet."""
    k, rng = Kit(), np.random.default_rng(seed)
    for i in range(count):
        a, far = i * 2.4 + 0.5, 0.72 * math.sqrt(i / count)
        x, z = math.cos(a) * far, math.sin(a) * far
        tall = (1.0 if i == 0 else (0.98 - 0.95 * far) * rng.uniform(0.72, 0.95)) * 2.6
        r = 0.24 * (1.0 - 0.45 * far) * rng.uniform(0.85, 1.15) * (1.15 if i == 0 else 1.0)
        crystal(k, (x, -0.02, z), (x * 0.30 + rng.normal(0, 0.03), 1.0, z * 0.30 + rng.normal(0, 0.03)), r, tall, ("glacier", "glacier_dark", "glacier")[i % 3], tip="glacier_light", n=6, point=0.24, spin=rng.uniform(0, 1), flat=0.85)
    for i in range(9):
        a = i * math.tau / 9 + rng.uniform(-0.2, 0.2)
        s = rng.uniform(0.13, 0.22)
        b = Boulder(seed + i, at=(math.cos(a) * 0.80, 0.08, math.sin(a) * 0.78), size=(s, s * 1.1, s), sides=10, rough=0.14, floor=0.0).build(k, ("glacier_light", "glacier", "glacier_dark")[i % 3], bevel=0.10, foot=0.9)
        if i % 3:
            b.patch(k, "glacier_light", (0, 1, 0.1), 0.70, seed=i, thick=0.10, n=9, rings=2)
    return fit(k, low, high)


def _fulgurite(low, high, seed, arms):
    """Glass that lightning left in the sand: a hollow trunk with roots, knobs and broken arms."""
    k, rng = Kit(), np.random.default_rng(seed)

    def pipe(points, r, r2, n=9):
        k.tube(points, r, "fulgurite", n=n, caps=False, bend=3, r2=r2)
        p, way = np.array(points[-1]), kit.unit(np.array(points[-1]) - np.array(points[-2]))
        with _along(k, p, way):  # its broken end: a bright lip round a dark hollow
            k.lathe(0, 0, 0, [(r2 * 1.02, -0.05), (r2 * 1.16, 0.0), (r2 * 0.98, 0.035), (r2 * 0.70, 0.015), (r2 * 0.62, -0.06)], "fulgurite_light", n=n, top=False, crease=80.0, foot=1.0, wound=True)
            k.cyl(0, -0.055, 0, r2 * 0.68, 0.012, "ink", b=0.0, n=n, foot=1.0)
    tall = 3.0
    pipe([(0.0, -0.05, 0.0), (0.05, 0.7, 0.03), (-0.06, 1.5, 0.0), (0.03, 2.3, 0.05), (0.08, tall, 0.0)], 0.34, 0.19, 12)
    for i in range(arms):
        a, y = i * 2.4 + 0.4, 0.75 + 1.35 * i / max(arms - 1, 1)
        c, s = math.cos(a), math.sin(a)
        reach = rng.uniform(0.62, 0.85)
        pipe([(c * 0.12, y, s * 0.12), (c * reach * 0.75, y + 0.18, s * reach * 0.75), (c * reach, y + 0.75, s * reach)], 0.13, 0.085, 8)
    for i in range(7):  # roots
        a = i * math.tau / 7 + 0.2
        c, s = math.cos(a), math.sin(a)
        k.tube([(c * 0.18, 0.42, s * 0.18), (c * 0.44, 0.13, s * 0.44), (c * rng.uniform(0.72, 0.92), 0.0, s * rng.uniform(0.72, 0.92))], 0.13, "fulgurite_dark", n=7, bend=2, r2=0.025)
    for i in range(8):
        a, y = i * 1.9, 0.45 + 0.28 * i
        k.ball(math.cos(a) * 0.29, y, math.sin(a) * 0.29, 0.085, 0.10, 0.085, "fulgurite_light" if i % 2 else "fulgurite_dark", n=8, rows=4, foot=1.0)
    _pebbles(k, ("fulgurite_light", "fulgurite", "fulgurite_dark"), ((0.85, 0.55, 0.10), (-0.70, 0.75, 0.09), (-0.90, -0.40, 0.11), (0.35, -0.92, 0.08)), seed)
    return fit(k, low, high)


def _along(k, p, way):
    return k.at(*p, rx=math.acos(float(np.clip(way[1], -1, 1))), ry=math.atan2(way[0], way[2]))


def _stromatolite(low, high, seed, looks, tall):
    """Mounds that grew a layer at a time: stacked cushions in turning colours."""
    k = Kit()
    for m, (x, z, r, h) in enumerate(((0.0, -0.06, 0.40, tall), (-0.50, 0.20, 0.27, tall * 0.62), (0.50, 0.12, 0.27, tall * 0.68), (-0.05, 0.48, 0.25, tall * 0.50), (-0.42, -0.42, 0.21, tall * 0.46), (0.40, -0.44, 0.20, tall * 0.40))):
        layers = 6 if m == 0 else 4
        y = 0.0
        for i in range(layers):
            t = i / layers
            wide, high_ = r * (1.0 - 0.62 * t ** 1.4) * (1.06 if i % 2 == 0 else 0.98), h / layers * (1.25, 1.10, 0.62)[i % 3]
            o = blob(13, wide, wide * 0.94, 0.06, seed + m * 10 + i)
            top = i == layers - 1
            k.loft(rising(o, [(0.90, y - 0.02), (1.0, y + high_ * 0.30), (0.99, y + high_ * 0.66), (0.80, y + high_ * (1.06 if top else 1.0))] + ([(0.42, y + high_ * 1.30)] if top else []), (x, z)), looks[i % len(looks)], crease=80.0, edge_bands=(2,), foot=0.92 if i == 0 else 1.0)
            y += high_
    _pebbles(k, looks, ((0.72, 0.46, 0.07), (-0.74, -0.16, 0.06), (0.20, 0.72, 0.06), (0.02, -0.62, 0.07)), seed)
    return fit(k, low, high)


BASALT = ("basalt_soft", "basalt_light", "basalt_dark")
ROCKS = {
    "big-rock": lambda: _field_rock((-0.99, -0.11, -0.86), (1.17, 1.36, 0.87), 11, "stone_field", ("moss_soft", "moss_light"), ()),
    "big-sand-rock": lambda: _field_rock((-1.32, -0.12, -0.95), (1.17, 1.32, 0.95), 23, "stone_sand", ("moss_dry", "moss_light"), ()),
    "huge-rock": lambda: _field_rock((-1.38, -0.20, -1.48), (1.61, 2.14, 1.28), 37, "stone_field", ("moss_soft", "moss_light"), ((0.62, 0.34, -0.62, 0.42, 13), (-0.20, 0.16, 0.86, 0.26, 12))),
    "big-volcanic-rock": lambda: _basalt((-1.38, -0.05, -1.19), (1.38, 1.82, 1.19), 51, 9, False),
    "big-volcanic-rock-hot": lambda: _basalt((-1.38, -0.05, -1.19), (1.38, 1.82, 1.19), 51, 9, True),
    "huge-volcanic-rock": lambda: _basalt((-1.82, -0.05, -1.68), (1.82, 2.24, 1.68), 64, 11, False),
    "huge-volcanic-rock-hot": lambda: _basalt((-1.82, -0.05, -1.68), (1.82, 2.24, 1.68), 64, 11, True),
    "vulcanus-chimney": lambda: _chimney((-1.26, -0.05, -1.18), (1.26, 3.92, 1.18), 71, 0.34, "sulfur_crust", BASALT, glow=True),
    "vulcanus-chimney-cold": lambda: _chimney((-1.39, -0.05, -1.33), (1.39, 3.76, 1.33), 72, 0.34, "ash", BASALT),
    "vulcanus-chimney-faded": lambda: _chimney((-1.76, -0.05, -1.63), (1.76, 4.34, 1.63), 73, 0.30, "sulfur_crust", BASALT),
    "vulcanus-chimney-short": lambda: _chimney((-0.92, -0.05, -0.93), (0.92, 1.50, 0.93), 74, 0.60, "basalt_light", BASALT),
    "vulcanus-chimney-truncated": lambda: _chimney((-1.43, -0.05, -1.30), (1.43, 1.71, 1.30), 75, 0.64, "ash", BASALT),
    "lithium-iceberg-big": lambda: _iceberg((-0.96, -0.03, -0.90), (0.96, 2.27, 0.90), 81, 13),
    "lithium-iceberg-huge": lambda: _iceberg((-2.32, -0.03, -1.70), (2.32, 5.36, 1.70), 82, 21),
    "fulgurite": lambda: _fulgurite((-1.13, -0.05, -1.12), (1.13, 3.84, 1.12), 91, 5),
    "fulgurite-small": lambda: _fulgurite((-0.65, -0.05, -0.59), (0.65, 1.69, 0.59), 92, 3),
    "copper-stromatolite": lambda: _stromatolite((-0.75, -0.05, -0.58), (0.75, 0.84, 0.58), 101, ("stroma_copper", "stroma_copper_light", "stroma_teal"), 0.80),
    "iron-stromatolite": lambda: _stromatolite((-0.77, -0.05, -0.66), (0.77, 1.22, 0.66), 102, ("stroma_iron", "stroma_iron_light", "stroma_blue"), 1.10),
}


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    return {name: lambda path, name=name, make=make: kit.save(path, [Node(name, make())]) for name, make in ROCKS.items()}
