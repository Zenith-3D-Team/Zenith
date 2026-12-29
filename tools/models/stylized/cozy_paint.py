#!/usr/bin/env python3
"""Colours picked part by part for the models Cozy repaints (cozy_looks), where a part's own colour says too little.

A paint is {a part's place by size: colour}, or a function: part -> colour or None (cozy_repaint.repaint).
"""

import numpy as np

RAILS = ("straight-rail", "curved-rail-a", "curved-rail-b", "half-diagonal-rail", "legacy-straight-rail", "legacy-curved-rail",
         "elevated-straight-rail", "elevated-curved-rail-a", "elevated-curved-rail-b", "elevated-half-diagonal-rail")


def _paint_locomotive(part):
    """Dark running gear with bright wheels under the red body."""
    if part["node"].startswith("anim_wheel"):
        return "iron_light"
    if part["count"] == 12 and part["low"][1] > 2.3 and part["low"][2] < -2.5:
        return "drop"  # rivets that hang in the air
    if part["high"][1] < 1.05:
        return "tomato_dark" if part["share"] > 0.05 else "slate_dark"
    return None


def _paint_rail(part):
    """Steel rails on wooden sleepers; girders of the raised ones in terracotta, their beams and piers in stone."""
    r, g, _b = part["rgb"]
    share = part["share"]
    if share > 0.30:
        return "ballast"
    if g < 0.52 * r:
        return "terracotta"
    if r - part["rgb"][2] > 0.09 and g > 0.60 * r:
        return "plank"
    if share > 0.02 and part["high"][1] - part["low"][1] < 0.30 and part["low"][1] > 0.05 and part["rank"] in (1, 2, 6, 7):
        return "rail_steel"
    return None


def _paint_car(part):
    """A sandy buggy with red mudguards, dark tyres and bright hubs."""
    low, high, node, share = part["low"], part["high"], part["node"], part["share"]
    if node.startswith("anim_wheel"):
        return "slate_dark" if share > 0.004 else "iron_light"
    if part["rank"] == 0:
        return "slate_dark"
    if part["rank"] in (1, 2, 15, 16, 10):
        return "sand"
    if 0.55 < low[1] and high[1] < 0.95 and share > 0.008 and abs(low[0] + high[0]) * 0.5 > 0.35:
        return "tomato"
    return None


def _paint_tank(part):
    """An olive hull and dome with a cream band, dark tracks, a golden plough."""
    low, high, node, share = part["low"], part["high"], part["node"], part["share"]
    if "track" in node or part["rank"] in (2, 3):
        return "slate_dark"
    if part["rank"] in (0, 1, 5, 6, 8):
        return "tank_olive"
    if part["rank"] in (11, 12):
        return "gold"
    if part["rank"] in (4, 9, 10, 20):
        return "cream"
    return None


def _paint_spidertron(part):
    """A golden shell on a dark belly; the legs' upper halves golden, their shins steel."""
    node, rank = part["node"], part["rank"]
    if node.startswith("anim_leg"):
        return None if part["share"] < 0.009 else ("iron_light" if part["low"][1] < 1.0 else "gold")
    return {0: "slate_dark", 1: "gold", 2: "cream", 3: "tomato_dark", 4: "slate_dark", 5: "cream", 6: "iron_light", 15: "slate_dark"}.get(rank)


def _paint_captive_nest(part):
    """The nest's own skin and claws, its doors shut with pale lids; the machinery on it steel and brass."""
    if part["rank"] in (0, 1):
        return "nest_skin"
    if part["node"] == "anim_pads_captive":
        return "eggshell" if part["rgb"][0] > part["rgb"][2] * 1.05 else None
    if part["rank"] in (11, 12, 13, 14):
        return "nest_claw"
    if part["rank"] in (8, 9, 21):
        return "bio_green"
    return "nest_skin" if part["share"] < 0.02 and part["rgb"][0] > 1.35 * part["rgb"][1] and part["high"][1] < 1.6 else None


def _paint_cargo_wagon(part):
    """Clay ends and wooden boards between hoops, dark running gear."""
    if part["high"][1] < 0.85:
        return "slate_dark" if part["share"] > 0.004 else None
    if part["low"][1] > 1.0 and 0.0012 < part["share"] < 0.009:
        return "plank"
    return {0: "clay", 1: "slate_dark", 2: "clay_dark", 3: "clay_dark", 4: "clay_dark", 5: "clay_dark", 12: "slate_dark", 13: "slate_dark",
            **{r: "cream" for r in (6, 7, 8, 9, 10, 11, 14, 15)}}.get(part["rank"])


def _ranks(**by_colour):
    """{rank: colour} written the other way round: sky=(1, 2)."""
    return {rank: colour for colour, ranks in by_colour.items() for rank in ranks}


def _wired(**by_colour):
    """A combinator: its wires and terminals in red and green, which the shipped picture darkens to near grey, and
    without the pegs on its screen, where cozy_extras draws its sign."""
    ranks = _ranks(**by_colour)

    def paint(part):
        r, g, b = part["rgb"]
        if part["rank"] in ranks:
            return ranks[part["rank"]]
        if part["node"] != "body":
            return None
        if (part["high"] - part["low"]).max() < 0.04 and part["count"] == 12:
            return "drop"
        return "wire_red" if r > 1.7 * max(g, b) else "wire_green" if g > 1.15 * r and g > 1.45 * b else None
    return paint


def _strata(*colours):
    """Colours the largest part of a model in waving layers, a hand high."""
    def faces(s):
        mid, part = s["world"].mean(axis=1), s["part"]
        on = part == np.bincount(part).argmax()
        wave = mid[:, 1] + 0.10 * np.sin(mid[:, 0] * 1.9 + mid[:, 2] * 1.3) + 0.05 * np.sin(mid[:, 0] * 5.1)
        s["paint"][on] = np.array(colours, dtype=object)[np.floor(wave[on] / 0.42).astype(int) % len(colours)]
    return faces


FACES = {"fulgora-sunk-ruin-big": _strata("ruin_brick_deep", "ruin_brick", "ruin_brick_light", "ruin_brick", "ruin_brick_pale", "ruin_brick")}  # single triangles recoloured


def _paint_centrifuge(part):
    """The baskets' domes are Factorio's glowing green ones, in lime."""
    if part["node"].startswith("Basket"):
        return "lime_wash" if part["share"] > 0.012 else "cream"
    return "cream" if part["rank"] == 1 else None


def _paint_burner_drill(part):
    """Clay legs under a cream gearbox, the firebox in red."""
    low, high = part["low"], part["high"]
    mid, wide = (low + high) * 0.5, high - low
    if low[1] < 0.06 and 0.75 < high[1] < 1.0 and max(wide[0], wide[2]) < 0.40:
        return "tomato"
    if low[1] > 1.0 and part["share"] > 0.02:
        return "cream"
    if max(abs(mid[0]), abs(mid[2])) > 0.30 and part["share"] > 0.012 and high[1] < 1.2:
        return "clay"
    if max(abs(mid[0]), abs(mid[2])) > 0.30 and part["share"] > 0.002 and high[1] < 1.2 and part["count"] <= 12:
        return "iron_light"  # the slats between the legs' boards, all one colour
    return "slate_dark" if part["share"] > 0.05 else None


def _hued(blue=None, green=None, red=None, **ranks):
    """Named parts by size as in _ranks; any other that is plainly blue, green or rusty red in the source gets that colour."""
    named = _ranks(**ranks)

    def paint(part):
        r, g, b = part["rgb"]
        if part["rank"] in named:
            return named[part["rank"]]
        if blue and b > 1.12 * r and b > 1.05 * g:
            return blue
        if green and g > 1.05 * r and g > 1.2 * b:
            return green
        return red if red and r > 1.45 * g else None
    return paint


def _paint_wreck(earth=(), **ranks):
    """The crashed ship: its scorched ground, olive plates in the ship's gold, black ones and frames as they are."""
    named = _ranks(earth_scorched=earth, **ranks)

    def paint(part):
        r, g, b = part["rgb"]
        if part["rank"] in named:
            return named[part["rank"]]
        if g > 0.92 * r and g > 1.6 * b:
            return "ship_gold"
        if max(r, g, b) < 0.16:
            return "slate_dark"
        if r > 1.35 * b and part["high"][1] < 0.75 and part["share"] > 0.004:
            return "earth_scorched"
        return None
    return paint


def _paint_ruin(**ranks):
    """Fulgora's ruins: masonry in bricks of four tones, dark slabs in plum, pipes in steel."""
    named = _ranks(**ranks)

    def paint(part):
        r, g, b = part["rgb"]
        if part["rank"] in named:
            return named[part["rank"]]
        if b > 1.08 * r:
            return "ruin_steel" if part["share"] < 0.05 else "ruin_teal"
        if r - b > 0.07 and part["count"] <= 140:
            return ("ruin_brick", "ruin_brick_light", "ruin_brick", "ruin_brick_deep", "ruin_brick_pale")[part["rank"] % 5]
        if max(r, g, b) < 0.20:
            return "ruin_dark" if part["rank"] % 3 else "ruin_brick_deep"
        return None
    return paint


# {model: {part's place by size: colour} or a function}, where Roles alone picks badly (parts are numbered by
# cozy_repaint.Source; the biggest is 0).
PAINT = {
    "locomotive": _paint_locomotive,
    "car": _paint_car, "rocket-silo": _ranks(gold=(1, 2)),
    "tank": _paint_tank,
    "spidertron": _paint_spidertron,
    "cargo-wagon": _paint_cargo_wagon,
    "artillery-wagon": _ranks(tank_olive=(0, 1, 2, 18, 19), cream=(3, 5, 6, 8, 10), slate_dark=(4, 7, 9, 20, 21, 22, 23), brass=(14, 15)),
    "railgun-turret": _ranks(steel_soft=(0,), slate_dark=(1, 2, 10, 11), denim=(6, 7, 21, 22), cream=(12, 13, 14, 15, 16, 17), brass=(3,)),
    "laser-turret": _ranks(loco_red=(0, 8, 22), cream=(2, 3, 4, 5, 6), slate_dark=(1, 7)),
    "rocket-turret": _ranks(slate_dark=(0, 5), stone_warm=(1, 2), cream=(3, 6, 10, 11, 12, 13), loco_red=(8, 9, 15, 18, 19)),
    "capture-robot": _ranks(steel_soft=(0,), cream=(2,), bio_green=(3, 4, 7, 8, 9)),
    "arithmetic-combinator": _wired(denim=(0, 2, 3), slate_dark=(1,)),
    "decider-combinator": _wired(gold=(0, 2, 3), slate_dark=(1,)),
    "selector-combinator": _wired(chem_teal=(0, 2, 3), slate_dark=(1,)),
    "constant-combinator": _wired(loco_red=(0,), slate_dark=(1,)),
    "power-switch": _ranks(denim=(1, 2), slate_dark=(0,)),
    "display-panel": _ranks(sage=(0,), slate_dark=(1, 3)),
    "landing-pad-unloading-bay": _ranks(slate_dark=(0,), steel_soft=(1,), loco_red=(2, 4, 6, 9, 10, 17), cream=(7, 8)),
    "programmable-speaker": _ranks(cream=(0,), denim=(1, 5, 6, 7), brass=(2,)),
    "captive-biter-spawner": _paint_captive_nest,
    **{f"cargo-bay-wall-{d}": _ranks(slate_dark=(0,), steel_soft=(1,), brass=(2,), cream=(3, 4), gold=(5,)) for d in ("n", "e", "s", "w")},
    **{f"cargo-bay-corner-{d}": _ranks(slate_dark=(0, 6), steel_soft=(1, 9, 10), cream=(2, 3, 4, 8), denim=(5, 12), brass=(7, 11)) for d in ("ne", "nw", "se", "sw")},
    **{f"cargo-bay-inner-{d}": _ranks(slate_dark=(0,), cream=(1,), steel_soft=(2,)) for d in ("ne", "nw", "se", "sw")},
    "fluorine-vent": lambda part: ("slate_blue" if part["rank"] % 3 else "sky_light") if part["rank"] else None,
    "lithium-brine": lambda part: {0: "frost", 1: "leaf_soft"}.get(part["rank"], "cream" if part["rank"] % 3 else "sky_light"),
    "agricultural-tower": _hued(red="terracotta", slate_dark=(7, 14), sage=(1, 2), stone_warm=(3, 6, 9, 17), bio_green=(0,), terracotta=(4, 5, 10, 23, 24)),
    "asteroid-collector": _hued(red="tomato", slate_dark=(1, 3, 10), steel_soft=(0, 5, 6, 7, 8, 9), cream=(2, 4), terracotta=(11, 25)),
    "biochamber": _hued(red="terracotta", slate_dark=(0, 4), terracotta=(11, 12, 23), cream=(1,), clay=(3, 9, 13, 18)),
    "biolab": _hued(blue="sky", green="chem_teal", red="bio_flesh", slate_dark=(0, 11), steel_soft=(2, 4), cream=(5, 6, 7, 8, 10, 17), bio_flesh=(1, 3, 20, 22), lavender=(9,)),
    "crusher": _hued(red="terracotta", stone_warm=(0,), slate_dark=(1,), clay=(2, 3, 4, 5), cream=(6, 12, 10, 11), ballast=(7, 8, *range(15, 23))),
    "crusher-east": _hued(red="terracotta"),
    "cryogenic-plant": _hued(blue="chem_teal", slate_dark=(0,), chem_teal=(1, 3, 4), cream=(5, 7, 23), steel_soft=(6, 2)),
    "electromagnetic-plant": _hued(blue="denim", green="sage", red="terracotta", slate_dark=(0, 2, 4), steel_soft=(1, 3), denim=(5, 6, 21, 22), cream=(11, 12, 13), terracotta=(7, 8, 9, 10)),
    "foundry": _hued(green="sage", red="terracotta", slate_dark=(1,), clay=(0, 6, 8), terracotta=(7, 9, 15), cream=(2, 13)),
    "fusion-generator": _hued(blue="denim", slate_dark=(0,), steel_soft=(1,), denim=(2, 4, 5, 9, 11), cream=(3, 6, 7, 8)),
    "fusion-reactor": _hued(blue="tesla_violet", slate_dark=(1,), tesla_violet=(0,), cream=(2, 5, 6), gold=(3,), denim=(7, 8, 9, 10)),
    "heating-tower": _hued(red="terracotta", stone_warm=(0,), slate_dark=(1,), terracotta=(2, 3, 7, 8, 18), cream=(4, 5, 6), brass=(9,)),
    "lightning-collector": _hued(blue="denim", slate_dark=(1,), denim=(0, 5, 7), cream=(2, 6), steel_soft=(3, 4, 9)),
    "lightning-rod": _hued(blue="denim", slate_dark=(1, 9), denim=(4,), cream=(2, 3), steel_soft=(0,)),
    "recycler": _hued(green="leaf_soft", slate_dark=(1, 10), terracotta=(11, 17), steel_soft=(2, 5), sage=(0,)),
    "space-platform-hub": _hued(blue="denim", slate_dark=(0, 16, 17), steel_soft=(1, 5, 6, 8), denim=(12, 14, 9), gold=(20,)),
    "thruster": _hued(red="terracotta", terracotta=(7, 14), denim=(1, 4)),
    "crash-site-spaceship": _paint_wreck((0, 1, 6), ship_gold=(2, 3)),
    "crash-site-spaceship-wreck-big-1": _paint_wreck((1,)),
    "crash-site-spaceship-wreck-big-2": _paint_wreck((2, 3), slate_dark=(4, 5, 7)),
    "crash-site-spaceship-wreck-medium-1": _paint_wreck((2,), slate_dark=(0,), steel_soft=(1,), cream=(3, 4, 5, 6)),
    "crash-site-spaceship-wreck-medium-2": _paint_wreck((1,), cream=(0,), slate_dark=(2, 3), steel_soft=(4,)),
    "crash-site-spaceship-wreck-small-3": {0: "ship_rust", 1: "steel_soft", 2: "ship_gold", 3: "ship_rust", 4: "steel_soft"},
    "fulgoran-ruin-small": _paint_ruin(ruin_teal=(0,), ruin_brick=(1,), ruin_dark=(2, 3), ruin_pale=(4,), ruin_brick_light=(5, 6, 7), ruin_brick_pale=(8, 9, 10)),
    "fulgora-sunk-ruin-medium-tall": _paint_ruin(),
    **{f"fulgoran-ruin-{k}": _paint_ruin() for k in ("attractor", "big", "colossal", "huge", "medium", "stonehenge", "tiny", "vault")},
    "train-stop": _ranks(cream=(0, 1, 3, 10), loco_red=(2, 11), steel_soft=(4, 12, 15, 20, 21, 22), gold=(6, 7, 8, 9), slate_dark=(5, 13, 14)),
    "rail-signal": _ranks(steel_soft=(0, 1, 2), cream=(3, 4, 5), slate_dark=(6, 7, 8, 9, 10, 11), gold=(12,)),
    "rail-chain-signal": _ranks(slate_dark=(0, 7, 8), steel_soft=(1,), gold=(2, 15), cream=(9, 10, 11, 12, 13, 14)),
    **{r: _paint_rail for r in RAILS},
    "rail-ramp": _paint_rail,
    "rail-support": _paint_rail,
    "centrifuge": _paint_centrifuge,
    "burner-mining-drill": _paint_burner_drill,
    "steel-furnace": _ranks(slate_dark=(2,), iron=(3, 6), iron_light=(7, 9), terracotta=(4,), steel_soft=(0, 1), cream=(5, 8, 10, 16, 18)),
    "small-lamp": _ranks(steel_soft=(1,), cream=(0,), butter=(2,)),
    "one-way-valve": _ranks(sky=(0, 5), cream=(3, 4, 6, 7, 11, 12), denim=(8,)),
    "overflow-valve": _ranks(sky=(0, 3), cream=(4, 5, 6, 7, 12, 13)),
    "top-up-valve": _ranks(sky=(0, 5), cream=(3, 4, 6, 7, 11, 13), sage=(8, 9, 12), mint_bright=(14, 17, 25)),
    "pump": _ranks(cream=(3, 4), sky=(0, 8, 9), brass=(2, 5), iron_light=(6, 7)),
    "offshore-pump": _ranks(sky=(0, 1, 2), cream=(3, 8, 9, 12, 13), gold=(10, 11), brass=(4, 5)),
    "accumulator": _ranks(cream=(0,), gold=(1, 2, 3, 4), slate_dark=(5, 6, 7, 8)),
    "solar-panel": lambda part: {0: "slate_dark", 1: "slate_dark", 2: "slate_dark", 3: "slate_dark", 4: "denim", 5: "denim", 6: "denim", 7: "denim"}.get(part["rank"], "cream" if 13 <= part["rank"] <= 20 else None),
    "storage-tank": _ranks(cream=(0,), sky=(2, 3, 6, 7), slate_dark=(1,)),
    "steam-engine": _ranks(clay=(2, 3, 4), slate_dark=(0,), clay_dark=(1,)),
    "steam-turbine": _ranks(boiler_blue=(1, 4), slate_dark=(0,), cream=(3, 5, 8, 9, 13), brass=(10, 11, 12)),
    "nuclear-reactor": _ranks(cream=(0,), lime_wash=(3, 5, 6), slate_dark=(1,)),
    "oil-refinery": _ranks(slate_dark=(1,), terracotta=(5, 6, 9, 11, 13, 15), cream=(3, 4, 7), sage=(8, 10), iron=(2,)),
}
