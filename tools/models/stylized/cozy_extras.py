#!/usr/bin/env python3
"""Details added to the models Cozy repaints (cozy_looks), where the shipped shape is bare. Sizes are in tiles.

Each function returns {node name: Kit}, in that node's own space.
"""

import math

import cozy_kit
from cozy_kit import Kit

cozy_kit.PALETTE.update({"wire_red": ("#E2453B", 0.60, 0.00), "wire_green": ("#58B63F", 0.60, 0.00)})


def storage_tank():
    """Two painted bands with rivets, a ladder, a dial and a lid with a wheel, on a plain drum."""
    k = Kit()
    for y in (0.42, 1.12):
        k.lathe(0, y, 0, [(1.36, 0.0), (1.405, 0.012), (1.405, 0.13), (1.36, 0.142)], "sky", n=32, top=False, foot=1.0, edge_bands=(0, 2))
        for i in range(16):
            a = math.tau * (i + 0.5) / 16
            with k.at(math.cos(a) * 1.40, y + 0.071, math.sin(a) * 1.40, ry=-a), k.at(rz=-math.pi * 0.5):
                k.bolt(0, 0, 0.03, "cream", n=5)
    a = math.radians(118.0)
    with k.at(math.cos(a) * 1.42, 0.0, math.sin(a) * 1.42, ry=math.pi * 0.5 - a):
        for s in (-1, 1):
            k.tube([(s * 0.15, 0.05, 0.05), (s * 0.15, 1.62, 0.05), (s * 0.15, 1.72, -0.08), (s * 0.15, 1.52, -0.22)], 0.024, "gold", n=6)
        for i in range(7):
            k.tube([(-0.15, 0.22 + i * 0.21, 0.05), (0.15, 0.22 + i * 0.21, 0.05)], 0.018, "gold", n=5, caps=False)
    k.lathe(-0.72, 1.50, 0.42, [(0.27, 0.0), (0.27, 0.05), (0.24, 0.075)], "iron_light", n=14, foot=1.0, edge_bands=(1,))
    k.ring(-0.72, 1.64, 0.42, 0.13, 0.022, "tomato", n=12, m=5)
    k.cyl(-0.72, 1.57, 0.42, 0.03, 0.08, "slate_dark", b=0.0, n=6, foot=1.0)
    for t in (0.0, math.pi / 3, -math.pi / 3):
        k.box(-0.72, 1.632, 0.42, 0.25, 0.018, 0.026, "tomato", b=0.0, ry=t, foot=1.0)
    return {"body": k}


def steel_furnace():
    """A barred window in the fire door: the shipped shape hides its fire behind the plate."""
    body, fire = Kit(), Kit()
    with body.side("s", 0.0, 0.45, 0.735):
        body.frame(0, 0, 0.62, 0.30, "slate_dark", rim=0.05, h=0.05)
        for i in range(4):
            body.box(-0.195 + 0.13 * i, 0.0, 0, 0.035, 0.035, 0.24, "slate_dark", b=0.0, foot=1.0)
    with fire.side("s", 0.0, 0.45, 0.735):
        fire.box(0, 0.0, 0, 0.54, 0.014, 0.22, "hearth_glow", b=0.0, foot=1.0)
    return {"body": body, "glow": fire}


# The machine turns and its sign with it, so each sign looks the same from all four sides.
SIGN_Z = -0.035


def _plus(k, y):
    for w, d in ((0.215, 0.062), (0.062, 0.215)):
        k.box(0, y, SIGN_Z, w, 0.022, d, "gold", b=0.0, foot=1.0)


def _compare(k, y):
    """Less and greater than, back to back, both ways."""
    for turn in range(4):
        with k.at(0, 0, SIGN_Z, ry=turn * math.pi * 0.5):
            for s in (-1, 1):
                k.box(0.093, y, s * 0.028, 0.082, 0.022, 0.038, "mint_bright", b=0.0, ry=s * 0.80, foot=1.0)


def _pick(k, y):
    """One picked out of nine."""
    for i in range(9):
        x, z = (i % 3 - 1) * 0.088, (i // 3 - 1) * 0.088
        a = 0.074 if i == 4 else 0.044
        k.box(x, y, SIGN_Z + z, a, 0.022, a, "gold" if i == 4 else "ember", b=0.0, foot=1.0)


SIGNS = {"arithmetic-combinator": _plus, "decider-combinator": _compare, "selector-combinator": _pick}


def _combinator(name, screen, back, front):
    """A sign on the screen (its height), and a red and a green wire over the housing, from the terminals at the back to
    those in front (their heights)."""
    def build():
        k = Kit()
        SIGNS[name](k, screen - 0.004)
        for s, colour in ((-1, "wire_red"), (1, "wire_green")):
            k.tube([(s * 0.25, back, -0.655), (s * 0.32, back + 0.05, -0.50), (s * 0.355, screen - 0.022, -0.24), (s * 0.355, screen - 0.022, 0.08), (s * 0.34, screen - 0.10, 0.29), (s * 0.29, front + 0.10, 0.46), (s * 0.24, front, 0.560)],
                   0.029, colour, n=7, bend=3, caps=False)
        return {"body": k}
    return build


EXTRAS = {"storage-tank": storage_tank, "steel-furnace": steel_furnace, **{name + "-combinator": _combinator(name + "-combinator", *heights) for name, heights in {
    "arithmetic": (0.60, 0.60, 0.42), "decider": (0.75, 0.73, 0.48), "selector": (0.64, 0.64, 0.43)}.items()}}
