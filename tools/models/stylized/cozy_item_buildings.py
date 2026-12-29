#!/usr/bin/env python3
"""Cozy's items for the buildings placed by the hundred (chests, belts, pipes, walls, floors): small, lean copies of
the pack's own buildings, in the same colours. Drawn in tiles and then fitted to the item's size; at most 500
triangles, the belts and pipes far fewer than before."""

import math

import cozy_belts
import cozy_kit as kit
import cozy_items
import cozy_walls  # noqa: F401  (its colours)
from cozy_kit import Kit, Node
from cozy_rocks import fit

TIERS = {"": "tier_yellow", "fast-": "tier_red", "express-": "tier_blue", "turbo-": "tier_green"}
CHEST = {"passive-provider": "tier_red", "active-provider": "tier_purple", "storage": "tier_yellow", "buffer": "tier_green", "requester": "tier_blue"}


def _box(k, high, half=0.12, wide=None):
    """Fits the kit to an item's size: `half` each way on the ground (`wide`: along x)."""
    return fit(k, (-(wide or half), 0.0, -half), (wide or half, high, half))


def _wooden_chest():
    k = Kit()
    k.box(0, 0, 0, 0.72, 0.50, 0.66, "plank_dark", b=0.0)
    for i, z in enumerate((-0.26, 0.0, 0.26)):
        k.box(0, 0.505, z, 0.84, 0.055, 0.245, ("plank_light", "plank", "plank_light")[i], b=0.018, foot=1.0)
    for y in (0.045, 0.27):
        k.box(0, y, 0, 0.76, 0.20, 0.70, "plank", b=0.018)
    for x in (-0.37, 0.37):
        for z in (-0.34, 0.34):
            k.box(x, 0, z, 0.10, 0.505, 0.10, "plank_dark", b=0.018)
    for x in (-0.24, 0.24):
        k.box(x, 0.555, 0, 0.09, 0.03, 0.78, "plank_dark", b=0.0, foot=1.0)
    k.box(0, 0.36, 0.37, 0.12, 0.14, 0.03, "brass", b=0.0, foot=1.0)
    return _box(k, 0.200, 0.115)


def _metal_chest(body, lid, band, lock):
    k = Kit()
    k.slab(0, 0, 0, 0.80, 0.44, 0.76, body, r=0.12, b=0.03, segs=2)
    k.slab(0, 0.44, 0, 0.88, 0.15, 0.84, lid, r=0.14, b=0.045, segs=2, foot=1.0)
    k.slab(0, 0.59, 0, 0.58, 0.02, 0.54, band, r=0.08, b=0.01, segs=1, foot=1.0)
    k.slab(0, 0.0, 0, 0.86, 0.09, 0.82, band, r=0.13, b=0.02, segs=2)
    k.box(0, 0.32, 0.40, 0.17, 0.19, 0.06, "slate_dark", b=0.02, foot=1.0)
    k.box(0, 0.36, 0.43, 0.07, 0.08, 0.05, lock, b=0.0, foot=1.0)
    k.box(0, 0.605, 0, 0.26, 0.05, 0.07, "slate_dark", b=0.0, foot=1.0)
    for x in (-0.36, 0.36):
        for z in (-0.34, 0.34):
            k.bolt(x, z, 0.035, "slate_dark", y=0.588, n=5)
    return k


def _steel_chest():
    k = _metal_chest("chest_steel", "chest_pale", "chest_steel", "brass")
    for x in (-0.20, 0.20):
        k.box(x, 0.445, 0, 0.08, 0.165, 0.87, "slate_dark", b=0.0, foot=1.0)
    return _box(k, 0.205, 0.118)


def _logistic_chest(tier):
    """A bin in the network's colour between cream corners, a dark dial on its hatch."""
    k = Kit()
    k.box(0, 0, 0, 0.74, 0.44, 0.70, tier + "_dark", b=0.0)
    for y in (0.13, 0.29):
        k.box(0, y, 0, 0.78, 0.10, 0.74, tier, b=0.0)
    for x in (-0.37, 0.37):
        for z in (-0.35, 0.35):
            k.box(x, 0, z, 0.12, 0.45, 0.12, "cream", b=0.025)
    k.slab(0, 0.44, 0, 0.90, 0.13, 0.86, "cream", r=0.12, b=0.04, segs=2, foot=1.0)
    k.slab(0, 0.565, 0, 0.72, 0.025, 0.68, tier, r=0.08, b=0.012, segs=1, foot=1.0)
    k.cyl(0, 0.588, 0, 0.23, 0.02, "slate_dark", b=0.0, n=10, foot=1.0)
    k.cyl(0, 0.606, 0, 0.09, 0.02, "cream", b=0.0, n=4, foot=1.0)
    return _box(k, 0.212, 0.121)


def _belt(tier):
    """A tile of belt: tracks in the tier's colour, two chevrons on the dark band."""
    k = Kit()
    k.box(0, 0.02, 0, 0.74, 0.17, 0.98, "ink", b=0.02)
    for x in (-0.42, 0.42):
        k.box(x, 0, 0, 0.13, 0.26, 1.0, tier, b=0.035)
        for z in (-0.28, 0.28):
            k.box(x, 0.0, z, 0.155, 0.275, 0.11, tier + "_dark", b=0.0)
    for z in (-0.20, 0.24):
        k.prism(0, 0.186, z, [(0.0, -0.16), (0.24, 0.03), (0.24, 0.13), (0.0, -0.05), (-0.24, 0.13), (-0.24, 0.03)], 0.020, tier, foot=1.0)
    return fit(k, (-0.130, 0.0, -0.135), (0.130, 0.074, 0.135))


def _underground(tier):
    """The tunnel's portal, as the building: a rounded hood, its cream mouth and the way it leads."""
    k = Kit()
    k.box(0, 0.05, 0.20, 0.70, 0.14, 0.58, "ink", b=0.0, foot=1.0)
    for x in (-0.42, 0.42):
        k.box(x, 0, 0.28, 0.13, 0.24, 0.44, tier, b=0.03)
    cozy_belts._shell(k, [(0.10, 0.475, 0.60), (-0.18, 0.475, 0.60), (-0.34, 0.465, 0.46), (-0.46, 0.43, 0.13)], tier, edge=(1, 2))
    cozy_belts._shell(k, [(0.02, 0.49, 0.618), (-0.05, 0.49, 0.618)], tier + "_dark", cap=False)
    cozy_belts._mouth(k, 0.135, 0.495, 0.645, 0.392, 0.50, 0.30, "cream")
    k.prism(0, 0.594, -0.10, [(0.0, -0.09), (0.21, 0.02), (0.21, 0.09), (0.0, -0.01), (-0.21, 0.09), (-0.21, 0.02)], 0.03, "cream", foot=1.0)
    return fit(k, (-0.120, 0.0, -0.130), (0.120, 0.156, 0.130))


def _splitter(tier):
    """Two belts side by side under one housing with its gears showing."""
    k = Kit()
    with k.at(ry=math.pi * 0.5):  # its long side north-south, as the item lies
        for s in (-0.5, 0.5):
            k.box(s, 0.02, 0, 0.74, 0.17, 0.98, "ink", b=0.0)
            for x in (-0.42, 0.42):
                k.box(s + x, 0, 0, 0.13, 0.25, 1.0, tier, b=0.0)
        k.slab(0, 0.25, 0, 1.98, 0.29, 0.60, tier, r=0.12, b=0.06, segs=2, foot=1.0)
        k.box(0, 0.535, 0, 1.56, 0.015, 0.34, "ink", b=0.0, foot=1.0)
        for x, r, mat in ((-0.52, 0.17, "brass"), (0.0, 0.20, "cream"), (0.52, 0.17, "brass")):
            k.prism(x, 0.55, 0, kit.gear_outline(r, 7, 0.26), 0.035, mat, foot=1.0)
        for s in (-0.5, 0.5):
            k.prism(s, 0.192, 0.40, [(0.0, -0.08), (0.18, 0.05), (0.0, 0.01), (-0.18, 0.05)], 0.012, tier, foot=1.0)
    return fit(k, (-0.100, 0.0, -0.152), (0.100, 0.092, 0.152))


def _tube(k, length, turned=None):
    """One end of a pipe along +y: the tube, its gold band and the flange with a dark mouth."""
    k.lathe(0, 0, 0, [(0.30, 0.0), (0.30, length - 0.13)], "pipe_blue", n=10, top=False, foot=1.0)
    k.lathe(0, length - 0.24, 0, [(0.30, 0.0), (0.325, 0.01), (0.325, 0.05), (0.30, 0.06)], "brass", n=10, top=False, foot=1.0)
    k.lathe(0, length - 0.13, 0, [(0.31, 0.0), (0.40, 0.012), (0.40, 0.13), (0.27, 0.13), (0.27, 0.05)], "pipe_blue", n=10, top=False, foot=1.0)
    k.cyl(0, length - 0.09, 0, 0.275, 0.01, "ink", b=0.0, n=10, foot=1.0)


def _pipe():
    k = Kit()
    for turn in (math.pi * 0.5, -math.pi * 0.5):
        with k.at(0, 0.40, 0, rx=turn):
            _tube(k, 0.5)
    k.ring(0, 0.40, 0, 0.305, 0.05, "cream", n=10, m=3, rx=math.pi * 0.5)
    k.box(0, 0.0, 0, 0.30, 0.13, 0.22, "slate_dark", b=0.02)
    return fit(k, (-0.104, 0.0, -0.129), (0.104, 0.208, 0.129))


def _to_ground():
    """A bend out of a square foot plate, its flange to the south."""
    k = Kit()
    k.box(0, 0, -0.10, 0.86, 0.09, 0.80, "slate_dark", b=0.03)
    k.tube([(0, 0.05, -0.12), (0, 0.24, -0.12), (0, 0.41, -0.03), (0, 0.46, 0.14)], 0.30, "pipe_blue", n=10, caps=False)
    with k.at(0, 0.46, 0.10, rx=math.pi * 0.5):
        _tube(k, 0.42)
    k.lathe(0, 0.09, -0.12, [(0.40, 0.0), (0.40, 0.04), (0.31, 0.06)], "brass", n=10, top=False, foot=1.0)
    return fit(k, (-0.112, 0.0, -0.125), (0.112, 0.225, 0.125))


def _wall():
    """A post of big blocks under a pale cap, a stub of wall on each side."""
    k = Kit()
    for y, w, mat in ((0.0, 0.62, "wall_grey"), (0.31, 0.58, "wall_warm")):
        k.box(0, y, 0, w, 0.30, w, mat, b=0.04)
        for s in (-1, 1):
            k.box(s * 0.42, y, 0, 0.26, 0.27, 0.42, ("wall_warm", "wall_grey")[y > 0], b=0.03)
    k.box(0, 0.60, 0, 0.74, 0.13, 0.74, "wall_top", b=0.04, foot=1.0)
    for s in (-1, 1):
        k.box(s * 0.46, 0.575, 0, 0.22, 0.09, 0.52, "wall_top", b=0.025, foot=1.0)
    k.box(0, 0.73, 0, 0.40, 0.05, 0.40, "roof_red", b=0.02, foot=1.0)
    return fit(k, (-0.141, 0.0, -0.110), (0.141, 0.215, 0.110))


def _floor(base, top, joint, slabs, stripes=False):
    """A stack of floor: a base with `slabs` x `slabs` tiles on it, and warning stripes across them."""
    k = Kit()
    k.box(0, 0, 0, 0.98, 0.36, 0.98, base, b=0.05)
    k.box(0, 0.36, 0, 0.94, 0.06, 0.94, joint, b=0.0, foot=1.0)
    step = 0.96 / slabs
    for i in range(slabs):
        for j in range(slabs):
            x, z = (i + 0.5) * step - 0.48, (j + 0.5) * step - 0.48
            mat = top if not stripes else ("hazard", "item_black")[(i + j) % 2]
            k.box(x, 0.40, z, step - 0.04, 0.20, step - 0.04, mat, b=0.035, foot=1.0)
    return _box(k, 0.150, 0.128)


def _solid_fuel():
    """Two pressed bricks tied into one with a band."""
    k = Kit()
    for y, turn in ((0.0, 0.0), (0.44, 0.0)):
        k.slab(0, y, 0, 0.92, 0.42, 0.92, "fuel_dark", r=0.16, b=0.07, segs=2)
    k.box(0, 0.02, 0, 0.24, 0.86, 0.95, "item_orange", b=0.0, foot=1.0)
    k.slab(0, 0.86, 0, 0.44, 0.03, 0.44, "item_yellow", r=0.08, b=0.015, segs=1, foot=1.0)
    return _box(k, 0.150, 0.086)


def _atomic_bomb():
    """A round warhead on its fins; the tip glows as shipped."""
    kit.PALETTE["uranium_glow"], kit.EMISSIVE["uranium_glow"] = ("#9BDD68", 0.55, 0.0), kit.pack.COZY_EMISSIVE["uranium_glow"]
    k = Kit()
    k.lathe(0, 0.0, 0, [(0.085, 0.0), (0.100, 0.02), (0.100, 0.055), (0.072, 0.075)], "slate_dark", n=12)
    for i in range(4):
        with k.at(ry=i * math.pi * 0.5):
            k.prism(0.0, 0.0, 0.0, [(0.070, -0.012), (0.145, -0.012), (0.145, 0.012), (0.070, 0.012)], 0.155, "item_red", b=0.0)
    k.lathe(0, 0.070, 0, [(0.066, 0.0), (0.104, 0.07), (0.116, 0.15), (0.108, 0.25), (0.092, 0.300)], "item_olive", n=12, top=False, crease=60.0, foot=0.95)
    k.lathe(0, 0.190, 0, [(0.112, 0.0), (0.121, 0.004), (0.121, 0.058), (0.112, 0.062)], "item_yellow", n=12, top=False, foot=1.0)
    k.lathe(0, 0.355, 0, [(0.088, 0.0), (0.100, 0.006), (0.098, 0.028), (0.086, 0.034)], "slate_dark", n=12, foot=1.0)
    k.dome(0, 0.385, 0, 0.082, 0.133, "uranium_glow", n=12, rows=3, foot=1.0)
    return k


kit.PALETTE.update({
    "chest_iron": ("#A9B4BF", 0.70, 0.08), "chest_iron_light": ("#CBD3DA", 0.66, 0.08), "chest_steel": ("#B9C6CF", 0.66, 0.08), "chest_pale": ("#E9EEF0", 0.62, 0.04),
    "pipe_blue": ("#7FB0D8", 0.62, 0.06), "roof_red": ("#D98A6C", 0.84, 0.00), "fuel_dark": ("#4A4F5C", 0.80, 0.00),
    "floor_grey": ("#B4B2AC", 0.90, 0.00), "floor_light": ("#D2D0C8", 0.90, 0.00), "floor_dark": ("#7E7D7A", 0.92, 0.00), "floor_blue": ("#A3AFBA", 0.86, 0.00), "floor_pale": ("#D8E0E6", 0.84, 0.00),
})
ITEMS = {
    "wooden-chest": _wooden_chest, "iron-chest": lambda: _box(_metal_chest("chest_iron", "chest_iron_light", "chest_iron", "brass"), 0.200, 0.120), "steel-chest": _steel_chest,
    "pipe": _pipe, "pipe-to-ground": _to_ground, "stone-wall": _wall, "solid-fuel": _solid_fuel, "atomic-bomb": _atomic_bomb,
    "concrete": lambda: _floor("floor_grey", "floor_light", "floor_dark", 3), "hazard-concrete": lambda: _floor("floor_grey", None, "floor_dark", 3, True),
    "refined-concrete": lambda: _floor("floor_blue", "floor_pale", "floor_dark", 2), "refined-hazard-concrete": lambda: _floor("floor_blue", None, "floor_dark", 2, True),
    "lithium-plate": lambda: cozy_items._plate("gem_lithium", "gem_lithium_light", 0.045), "holmium-plate": lambda: cozy_items._plate("gem_holmium", "gem_holmium_light", 0.050),
    "tungsten-plate": lambda: cozy_items._steel("ore_violet_dark", "ore_violet"),
    **{f"{kind}-chest": lambda tier=tier: _logistic_chest(tier) for kind, tier in CHEST.items()},
    **{f"{tier}transport-belt": lambda mat=mat: _belt(mat) for tier, mat in TIERS.items()},
    **{f"{tier}underground-belt": lambda mat=mat: _underground(mat) for tier, mat in TIERS.items()},
    **{f"{tier}splitter": lambda mat=mat: _splitter(mat) for tier, mat in TIERS.items()},
}


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    return {"items/" + name: lambda path, name=name, make=make: kit.save(path, [Node(name, make())]) for name, make in ITEMS.items()}
