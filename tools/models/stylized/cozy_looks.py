#!/usr/bin/env python3
"""How each shipped model is repainted for Cozy (cozy_repaint): its colours, its soft edges, the details added.

A model turned to face another way (`-east`, `-south`, `-west`, `-ne`) looks as the one it is named after.
"""

import fnmatch
import os
import re

import build_cozy_pack as pack
import cozy_kit as kit
import cozy_extras
import cozy_repaint
from cozy_paint import FACES, PAINT
from cozy_repaint import Roles

kit.PALETTE.update({
    "boiler_blue": ("#6FA0BC", 0.80, 0.02), "loco_red": ("#D8604F", 0.78, 0.02), "chem_teal": ("#6DB7A8", 0.80, 0.00),
    "blueprint": ("#5F98CC", 0.80, 0.02), "leaf_soft": ("#A9BE5A", 0.82, 0.00),
    "rail_steel": ("#A7B1BC", 0.60, 0.12), "ballast": ("#B9AB95", 0.94, 0.00), "tank_olive": ("#8FA060", 0.82, 0.00),
    "tesla_violet": ("#8E86D6", 0.78, 0.02), "bio_green": ("#7FB36A", 0.84, 0.00),
    "frost": ("#C9E4EE", 0.70, 0.00), "graphite": ("#5A6270", 0.80, 0.04), "sand": ("#E3C58F", 0.84, 0.00),
    "ship_gold": ("#E0AE4C", 0.78, 0.02), "ship_rust": ("#C9805A", 0.84, 0.00), "earth_scorched": ("#8A7666", 0.95, 0.00),
    "ruin_brick": ("#B9694F", 0.92, 0.00), "ruin_brick_light": ("#D08C68", 0.92, 0.00), "ruin_brick_deep": ("#94504A", 0.92, 0.00), "ruin_brick_pale": ("#DDA67F", 0.92, 0.00), "ruin_teal": ("#5DA3A0", 0.84, 0.00), "ruin_dark": ("#6B4550", 0.92, 0.00), "ruin_pale": ("#CDB79A", 0.90, 0.00), "ruin_steel": ("#8FA3B4", 0.72, 0.06),
    "bio_flesh": ("#D9877E", 0.84, 0.00), "nest_skin": ("#C98B74", 0.84, 0.00), "nest_claw": ("#A8604C", 0.82, 0.00), "eggshell": ("#F1E4C8", 0.70, 0.00),
})

R = Roles
EXTRAS = cozy_extras.EXTRAS  # {model: a function that returns {node: Kit}, details to add to it}
LOOKS = {
    # machines
    "assembling-machine-2": R("blueprint"), "assembling-machine-3": R("leaf_soft"), "beacon": R("terracotta", second="cream"), "centrifuge": R("lime_wash"),
    "chemical-plant": R("chem_teal"), "electric-furnace": R("cream", second="terracotta"), "lab": R("cream", metal="sky", warm="cream", hues={"ember": "sky"}),
    "steel-furnace": R("steel_soft", second="cream"),
    # drills
    "burner-mining-drill": R("clay", trim="clay", dark="slate_dark"), "electric-mining-drill-wet": R("sand"), "pumpjack": R("sage"),
    # pipes
    "offshore-pump": R("sky"), "one-way-valve": R("sky"), "overflow-valve": R("sky"), "top-up-valve": R("sky"), "pump": R("sky"), "storage-tank": R("cream", second="sky"),
    # poles
    "big-electric-pole": R("steel_soft"), "medium-electric-pole": R("slate_dark", warm="clay"), "small-lamp": R("cream"), "substation": R("steel_soft", second="sky"),
    # power
    "accumulator": R("cream", second="gold"), "boiler": R("boiler_blue"), "heat-exchanger": R("terracotta"), "nuclear-reactor": R("cream", second="lime_wash"),
    "solar-panel": R("denim"), "steam-engine": R("clay"), "steam-turbine": R("boiler_blue"),
    # oil
    "fluorine-vent": R("slate_blue", trim="slate_blue", hues={"denim": "slate_blue"}), "lithium-brine": R("frost", trim="sky_light", hues={"moss_green": "lime_wash"}),
    "oil-refinery": R("cream", second="terracotta"),
    # trains
    "locomotive": R("loco_red"), "cargo-wagon": R("clay"), "fluid-wagon": R("steel_soft"), "artillery-wagon": R("tank_olive"), "infinity-cargo-wagon": R("lavender"),
    "rail-signal": R("steel_soft"), "rail-chain-signal": R("steel_soft"), "train-stop": R("loco_red"), "rail-support": R("stone_warm"), "rail-ramp": R("stone_warm"),
    **{r: R("ballast") for r in ("straight-rail", "curved-rail-a", "curved-rail-b", "half-diagonal-rail", "legacy-straight-rail", "legacy-curved-rail")},
    **{"elevated-" + r: R("stone_warm") for r in ("straight-rail", "curved-rail-a", "curved-rail-b", "half-diagonal-rail")},
    # vehicles
    "car": R("sand"), "tank": R("tank_olive"), "spidertron": R("gold"),
    # defence
    "artillery-turret": R("tank_olive"), "flamethrower-turret": R("loco_red"), "laser-turret": R("cream", second="loco_red"), "rocket-turret": R("loco_red"),
    "tesla-turret": R("tesla_violet"), "railgun-turret": R("steel_soft"), "land-mine": R("loco_red"), "radar": R("sage"), "gate": R("stone_warm"), "gate-old": R("stone_warm"),
    # robots
    "roboport": R("steel_soft", warm="gold"), "construction-robot": R("sand"), "logistic-robot": R("steel_soft"), "defender": R("sand"), "distractor": R("loco_red"),
    "destroyer": R("tesla_violet"), "capture-robot": R("bio_green"),
    # rocket
    "rocket-silo": R("stone_warm", second="steel_soft"), "rocket-silo-rocket": R("cream"), "cargo-bay": R("cream"), "cargo-landing-pad": R("cream", second="steel_soft"),
    "cargo-pod": R("cream"), "cargo-pod-container": R("cream"), "landing-pad-unloading-bay": R("cream"), "market": R("sand"),
    **{f"cargo-bay-{part}-{d}": R("steel_soft") for part, sides in (("wall", "n e s w"), ("corner", "ne nw se sw"), ("inner", "ne nw se sw")) for d in sides.split()},
    # circuits
    "arithmetic-combinator": R("denim"), "decider-combinator": R("gold"), "selector-combinator": R("lavender"), "constant-combinator": R("loco_red"),
    "display-panel": R("slate_dark"), "power-switch": R("steel_soft"), "programmable-speaker": R("cream"),
    # Space Age
    "captive-biter-spawner": R("steel_soft"),
    "agricultural-tower": R("bio_green"), "asteroid-collector": R("steel_soft"), "big-mining-drill": R("sand"), "biochamber": R("bio_green"), "biolab": R("bio_green"),
    "crusher": R("clay"), "cryogenic-plant": R("frost"), "electromagnetic-plant": R("tesla_violet"), "foundry": R("clay"), "fusion-generator": R("frost"),
    "fusion-reactor": R("tesla_violet"), "heating-tower": R("terracotta"), "lightning-collector": R("steel_soft"), "lightning-rod": R("steel_soft"), "recycler": R("sage"),
    "space-platform-hub": R("cream"), "thruster": R("steel_soft"),
    # the crashed ship and Fulgora's ruins
    **{f"crash-site-spaceship{part}": R("ship_gold", second="cream", warm="earth_scorched") for part in ("", "-wreck-big-1", "-wreck-big-2")},
    "crash-site-chest-1": R("ship_gold", second="cream"), "crash-site-chest-2": R("ship_gold", second="cream"),
    "crash-site-spaceship-wreck-medium-1": R("steel_soft", warm="earth_scorched"), "crash-site-spaceship-wreck-medium-2": R("cream", second="steel_soft", warm="earth_scorched"),
    "crash-site-spaceship-wreck-medium-3": R("ship_gold"), **{f"crash-site-spaceship-wreck-small-{i}": R("ship_gold" if i > 4 else "ship_rust", second="cream") for i in range(1, 7)},
    **{r: R("ruin_brick", trim="ruin_pale", second="ruin_dark", warm="ruin_brick_light", metal="ruin_steel", small="ruin_steel")
       for r in ("fulgora-sunk-ruin-big", "fulgora-sunk-ruin-medium-tall", *(f"fulgoran-ruin-{k}" for k in ("attractor", "big", "colossal", "huge", "medium", "small", "stonehenge", "tiny", "vault")))},
}


def base_name(name):
    return re.sub(r"-(east|south|west|ne)$", "", name) if name not in LOOKS else name


def look(name):
    b = base_name(name)
    return LOOKS.get(b)


def source_path(name):
    return os.path.join(pack.PLACEHOLDERS_DIR, *name.split("/")) + ".glb"


FIRES = {"steel-furnace": "hearth_glow"}  # what burns in Cozy's own colour of fire
# These stand by the hundred, so they stay close to what they cost today.
LEAN = ("*-pole", "substation", "*rail*", "stone-wall*", "gate*", "small-lamp", "*-ore*")


def budget(triangles, name=""):
    """Room for soft edges: small models may grow most, none past the standard's 16,000 for a machine."""
    if name in FACES:  # one folded mass: soft edges would double it and not show
        return triangles
    if any(fnmatch.fnmatchcase(name, p) for p in LEAN):
        return max(min(int(triangles * 1.25), 16000), triangles)
    return int(max(min(triangles * 2.2, 9000), min(triangles * 1.3, 15500), triangles))


def _write(path, name):
    source = source_path(name)
    n = sum(cozy_repaint.triangles_of(source))
    base = base_name(name)
    return cozy_repaint.repaint(source, path, look(name), PAINT.get(base), budget=budget(n, name), faces=FACES.get(base), glow=FIRES.get(base), extra=EXTRAS[base]() if base in EXTRAS else None)


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    names = (f[:-4] for f in sorted(os.listdir(pack.PLACEHOLDERS_DIR)) if f.endswith(".glb"))
    return {name: lambda path, name=name: _write(path, name) for name in names if look(name) is not None}
