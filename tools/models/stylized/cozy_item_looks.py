#!/usr/bin/env python3
"""Cozy's other items: the shapes Zenith ships (placeholders, GPL-3.0) in storybook colours (cozy_repaint), with
soft edges as far as an item's 500 triangles go. Every part takes the storybook colour nearest its own."""

import colorsys
import os

import numpy as np

import build_cozy_pack as pack
import cozy_kit as kit
import cozy_repaint
from cozy_repaint import Roles

BUDGET = 500
kit.PALETTE.update({
    "item_white": ("#F4EEE4", 0.72, 0.00), "item_grey_light": ("#C9D0D6", 0.68, 0.04), "item_grey": ("#99A5B0", 0.70, 0.06), "item_grey_dark": ("#66717E", 0.74, 0.06), "item_black": ("#3E444F", 0.78, 0.02),
    "item_sand": ("#E2C79A", 0.82, 0.00), "item_tan": ("#C49B70", 0.84, 0.00), "item_brown": ("#8E6547", 0.86, 0.00), "item_brown_dark": ("#604638", 0.88, 0.00),
    "item_red": ("#D9493F", 0.70, 0.00), "item_red_dark": ("#97353A", 0.76, 0.00), "item_coral": ("#EE8468", 0.72, 0.00), "item_orange": ("#E98842", 0.72, 0.00), "item_orange_dark": ("#B25F34", 0.78, 0.00),
    "item_gold": ("#F0BB46", 0.68, 0.00), "item_gold_dark": ("#B98A35", 0.74, 0.02), "item_yellow": ("#F6DC72", 0.72, 0.00),
    "item_lime": ("#B4D455", 0.76, 0.00), "item_olive": ("#8B9A48", 0.82, 0.00), "item_green": ("#69B454", 0.76, 0.00), "item_green_dark": ("#3E7A48", 0.80, 0.00),
    "item_teal": ("#57B3A8", 0.76, 0.00), "item_teal_dark": ("#35737A", 0.80, 0.00), "item_sky": ("#86CBEA", 0.66, 0.00), "item_blue": ("#4C8FD2", 0.70, 0.00), "item_blue_dark": ("#2F5790", 0.76, 0.00),
    "item_violet": ("#9A6FD0", 0.72, 0.00), "item_violet_dark": ("#5E4390", 0.78, 0.00), "item_pink": ("#E77FB4", 0.72, 0.00), "item_magenta": ("#BE4C97", 0.74, 0.00),
})
COLOURS = [name for name in kit.PALETTE if name.startswith("item_")]


def _clean(rgb):
    """What Cozy makes of a colour: a little lighter, never quite black or garish."""
    h, light, s = colorsys.rgb_to_hls(*[float(np.clip(c, 0.0, 1.0)) for c in rgb])
    return colorsys.hls_to_rgb(h, 0.10 + 0.86 * light, min(s, 0.85))


def _lab(rgb):
    """CIE Lab from sRGB 0..1."""
    lin = np.where(np.asarray(rgb) <= 0.04045, np.asarray(rgb) / 12.92, ((np.asarray(rgb) + 0.055) / 1.055) ** 2.4)
    xyz = lin @ np.array([[0.4124, 0.2126, 0.0193], [0.3576, 0.7152, 0.1192], [0.1805, 0.0722, 0.9505]]) / np.array([0.9505, 1.0, 1.089])
    f = np.where(xyz > 0.008856, np.cbrt(xyz), 7.787 * xyz + 16 / 116)
    return np.stack([116 * f[..., 1] - 16, 500 * (f[..., 0] - f[..., 1]), 200 * (f[..., 1] - f[..., 2])], axis=-1)


APART = 24.0  # how far (CIE Lab) a face is from its part before it keeps its own colour
APARTS = {"carbon-fiber": 6.0, "depleted-uranium-fuel-cell": 12.0, "pentapod-egg": 99.0}
GAIN = {"carbon-fiber": 2.4, "logistic-robot": 1.7, "tesla-ammo": 1.6}  # those drawn too dark to read
TABLE = _lab(np.array([[int(kit.PALETTE[n][0][i:i + 2], 16) / 255.0 for i in (1, 3, 5)] for n in COLOURS]))


def _own_faces(swap, apart, gain):
    """Lets faces that are plainly another colour than the rest of their part keep it: a painted dome, a seam, a rim."""
    def faces(s):
        lab = _lab(s["colour"] * gain) * np.array([0.75, 1.0, 1.0])
        for part in np.unique(s["part"]):
            on = np.flatnonzero(s["part"] == part)
            middle = cozy_repaint._middle(s["colour"][on], s["area"][on])
            away = np.linalg.norm(lab[on] - _lab(middle * gain) * np.array([0.75, 1.0, 1.0]), axis=1)
            for i in on[away > apart]:
                if isinstance(s["paint"][i], str):  # (not what glows)
                    colour = nearest(s["colour"][i] * gain)
                    s["paint"][i] = swap.get(colour, colour)
    return faces


def nearest(rgb):
    """The storybook colour nearest `rgb`; its hue counts for more than how light it is."""
    d = (_lab(np.array(_clean(rgb))) - TABLE) * np.array([0.75, 1.0, 1.0])
    return COLOURS[int(np.argmin((d ** 2).sum(axis=1)))]


def source_of(item):
    return os.path.join(pack.PLACEHOLDERS_DIR, "items", item + ".glb")


def _swap(text):
    """{nearest colour: the one to take instead} from "black=grey_dark ...", without the item_ in front."""
    return {f"item_{a}": f"item_{b}" for a, b in (pair.split("=") for pair in text.split())}


# Where the nearest colour isn't the pack's: mostly buildings, which take the colours of their Cozy model.
SWAPS = {item: _swap(text) for item, text in {
    "accumulator": "grey=gold black=grey grey_dark=grey_light", "arithmetic-combinator": "grey_dark=blue brown=blue_dark", "decider-combinator": "brown_dark=gold brown=gold_dark",
    "assembling-machine-1": "black=orange_dark brown_dark=white brown=sand", "assembling-machine-2": "black=blue grey_dark=white brown=sand", "assembling-machine-3": "green_dark=olive black=white gold_dark=gold",
    "beacon": "black=orange_dark grey_dark=white brown=orange grey=grey_light", "chemical-plant": "black=grey_dark gold_dark=gold", "boiler": "black=blue brown_dark=grey_light grey_dark=blue_dark brown=tan",
    "bulk-inserter": "lime=green", "burner-inserter": "black=brown grey_dark=grey_dark brown_dark=orange_dark", "stack-inserter": "gold=gold grey=white",
    "burner-mining-drill": "brown_dark=tan orange_dark=red black=grey_dark tan=white", "cargo-wagon": "grey=tan grey_dark=brown black=grey_dark", "fluid-wagon": "grey=white black=grey_dark grey_dark=grey",
    "centrifuge": "black=grey grey=white grey_dark=green_dark", "construction-robot": "black=sand grey=grey_light brown=white gold_dark=red", "electric-furnace": "grey_dark=white black=grey_dark orange=orange_dark",
    "electric-mining-drill": "black=blue teal_dark=white grey_dark=blue_dark", "flamethrower-turret": "brown_dark=grey_light brown=red", "gate": "black=grey_dark grey_dark=sand", "gun-turret": "gold_dark=white brown_dark=gold grey=red",
    "heat-exchanger": "brown_dark=white brown=orange_dark black=grey", "lab": "grey=white grey_dark=blue", "laser-turret": "gold_dark=red brown_dark=white grey_dark=grey_light", "locomotive": "grey=white grey_dark=sand",
    "medium-electric-pole": "brown_dark=orange_dark brown=orange", "nuclear-reactor": "grey=white grey_dark=sand orange=orange_dark black=grey", "oil-refinery": "black=grey_dark grey=white grey_light=sand",
    "pump": "black=blue grey=grey_light grey_dark=blue orange_dark=tan", "pumpjack": "green_dark=green lime=gold", "radar": "grey=white brown_dark=sand grey_dark=grey_light grey_light=gold",
    "rail-chain-signal": "grey_dark=grey_light brown=gold", "roboport": "grey_dark=grey_light brown_dark=sand grey=gold black=grey_dark", "small-electric-pole": "brown=tan grey_dark=grey", "small-lamp": "grey_dark=white",
    "steam-engine": "black=grey_dark grey=orange_dark tan=sand orange_dark=tan", "steam-turbine": "black=grey_dark grey_dark=white grey=tan brown=orange_dark", "stone-furnace": "brown_dark=tan olive=sand",
    "storage-tank": "tan=white brown_dark=blue sand=blue", "substation": "blue_dark=grey_light grey_dark=grey grey=white", "train-stop": "brown=grey_light", "big-electric-pole": "grey=grey_light brown=grey",
    "foundation": "black=violet_dark brown_dark=tan grey_dark=violet", "space-platform-foundation": "black=grey grey_dark=grey_light grey=white", "landfill": "brown_dark=brown brown=tan", "tungsten-carbide": "black=violet_dark",
    "spoilage": "grey=olive grey_dark=brown_dark", "carbon-fiber": "white=grey_light grey=grey_dark grey_dark=black", "pentapod-egg": "olive=lime", "nutrients": "grey_light=sand", "jellynut-seed": "grey=pink", "copper-bacteria": "gold_dark=orange", "iron-bacteria": "blue=sky blue_dark=blue", "bioplastic": "grey_light=lime",
    "speed-module": "blue_dark=blue", "speed-module-2": "blue_dark=blue", "speed-module-3": "blue_dark=blue", "efficiency-module": "green_dark=green", "efficiency-module-2": "green_dark=green", "efficiency-module-3": "green_dark=green",
    "productivity-module-2": "orange_dark=red", "productivity-module-3": "orange_dark=red", "productivity-module": "red_dark=red", "steel-furnace": "black=grey_dark grey_dark=grey grey=grey_light",
    "rail": "grey=grey_light brown_dark=brown", "low-density-structure": "brown=orange_dark", "artillery-shell": "brown=orange_dark brown_dark=orange_dark", "supercapacitor": "blue_dark=blue", "superconductor": "blue_dark=blue",
}.items()}


def _write(path, name):
    source, swap, gain = source_of(name[6:]), SWAPS.get(name[6:], {}), GAIN.get(name[6:], 1.0)

    def paint(part):
        colour = nearest(part["rgb"] * gain)
        return swap.get(colour, colour)

    n = sum(cozy_repaint.triangles_of(source))
    for room in (max(n, min(BUDGET, int(n * 1.6))), BUDGET * 0.85, n):  # (the last bevel may go over the budget)
        done = cozy_repaint.repaint(source, path, Roles("item_grey"), paint, budget=int(room), width=0.0075, faces=_own_faces(swap, APARTS.get(name[6:], APART), gain))
        if done <= BUDGET:
            break
    return done


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    names = (f[:-4] for f in sorted(os.listdir(os.path.join(pack.PLACEHOLDERS_DIR, "items"))) if f.endswith(".glb"))
    return {"items/" + name: lambda path, name="items/" + name: _write(path, name) for name in names}
