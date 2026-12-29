"""Every entity a model pack can replace: writes docs/MODEL-PACK-ENTITIES.md and pack_entities.json.

    python tools/models/pack_entities.py            # write both files
    python tools/models/pack_entities.py --check    # exit 1 when either is out of date

The page is the reference table of the model pack standard (docs/MODEL-PACK-STANDARD.md); the JSON
beside this file is what the validator (validate_pack.py) reads, so a modeller needs only that
script, the JSON and the schema.

Nothing here comes from a Factorio install. The names and the order are GROUPS below, the sizes and
triangle budgets our own specs.py, the pieces the client's own tables (model_library.gd, read as
text), and the moving parts the node names in Zenith's own models (Placeholders).
"""

import argparse
import glob
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)

import check  # noqa: E402
import specs  # noqa: E402

LIBRARY = os.path.join(REPO, "client", "scripts", "world", "model_library.gd")
ANIM = os.path.join(REPO, "client", "scripts", "world", "anim.gd")
CREATURES = os.path.join(REPO, "client", "scripts", "world", "creature_models.gd")
PLACEHOLDERS = os.path.join(REPO, "client", "assets", "models", "packs", "placeholders")
PAGE = os.path.join(REPO, "docs", "MODEL-PACK-ENTITIES.md")
DATA = os.path.join(HERE, "pack_entities.json")

# The sets a pack can be complete for (standard section 3).
SETS = {
    "base": "Base game: everything a player builds, drives or fights with the base game alone",
    "space-age": "Space Age and Elevated Rails: what those add to build, drive and fight",
    "nature": "Nature: ores, trees, rocks, cliffs, plants, ruins and asteroids",
    "extra": "Extras: editor entities, old saves, the crash site and other rare things",
}

# (title, set, names). A name is Factorio's entity name; every model in the Placeholders pack and
# every entry in specs.py belongs to one of them (test_pack_entities.py).
GROUPS = [
    ("Belts", "base", "transport-belt fast-transport-belt express-transport-belt underground-belt "
     "fast-underground-belt express-underground-belt splitter fast-splitter express-splitter"),
    ("Inserters", "base", "burner-inserter inserter long-handed-inserter fast-inserter bulk-inserter"),
    ("Chests", "base", "wooden-chest iron-chest steel-chest active-provider-chest passive-provider-chest "
     "storage-chest buffer-chest requester-chest"),
    ("Pipes and fluids", "base", "pipe pipe-to-ground storage-tank pump offshore-pump"),
    ("Power", "base", "boiler steam-engine solar-panel accumulator nuclear-reactor heat-pipe heat-exchanger "
     "steam-turbine small-electric-pole medium-electric-pole big-electric-pole substation power-switch"),
    ("Mining and smelting", "base", "burner-mining-drill electric-mining-drill pumpjack stone-furnace "
     "steel-furnace electric-furnace"),
    ("Production", "base", "assembling-machine-1 assembling-machine-2 assembling-machine-3 oil-refinery "
     "chemical-plant centrifuge lab beacon rocket-silo rocket-silo-rocket"),
    ("Circuits, lamps and radar", "base", "small-lamp arithmetic-combinator decider-combinator "
     "selector-combinator constant-combinator programmable-speaker display-panel radar"),
    ("Robots", "base", "roboport logistic-robot construction-robot defender distractor destroyer"),
    ("Railway", "base", "straight-rail half-diagonal-rail curved-rail-a curved-rail-b rail-signal "
     "rail-chain-signal train-stop locomotive cargo-wagon fluid-wagon artillery-wagon"),
    ("Vehicles", "base", "car tank spidertron"),
    ("Defence", "base", "stone-wall gate gun-turret laser-turret flamethrower-turret artillery-turret land-mine"),
    ("Character", "base", "character"),
    ("Enemies of Nauvis", "base", "small-biter medium-biter big-biter behemoth-biter small-spitter medium-spitter "
     "big-spitter behemoth-spitter small-worm-turret medium-worm-turret big-worm-turret behemoth-worm-turret "
     "biter-spawner spitter-spawner"),
    ("Landing pad and cargo pod", "base", "cargo-landing-pad cargo-pod cargo-pod-container"),
    ("Space Age logistics", "space-age", "turbo-transport-belt turbo-underground-belt turbo-splitter stack-inserter"),
    ("Space Age machines", "space-age", "foundry big-mining-drill electromagnetic-plant recycler biochamber "
     "agricultural-tower biolab captive-biter-spawner cryogenic-plant heating-tower fusion-reactor fusion-generator "
     "lightning-rod lightning-collector landing-pad-unloading-bay"),
    ("Space platforms", "space-age", "space-platform-hub cargo-bay thruster asteroid-collector crusher"),
    ("Space Age turrets and robots", "space-age", "rocket-turret tesla-turret railgun-turret capture-robot"),
    ("Elevated rails", "space-age", "elevated-straight-rail elevated-half-diagonal-rail elevated-curved-rail-a "
     "elevated-curved-rail-b rail-ramp rail-support"),
    ("Enemies of Vulcanus and Gleba", "space-age", "demolisher-head demolisher-segment demolisher-tail "
     "small-wriggler-pentapod medium-wriggler-pentapod big-wriggler-pentapod small-strafer-pentapod "
     "medium-strafer-pentapod big-strafer-pentapod small-stomper-pentapod medium-stomper-pentapod "
     "big-stomper-pentapod small-stomper-shell medium-stomper-shell big-stomper-shell gleba-spawner "
     "gleba-spawner-small"),
    ("Ores and vents", "nature", "iron-ore copper-ore coal stone uranium-ore tungsten-ore calcite scrap crude-oil "
     "sulfuric-acid-geyser lithium-brine fluorine-vent"),
    ("Trees and plants of Nauvis", "nature", "tree-01 tree-02 tree-02-red tree-03 tree-04 tree-05 tree-06 "
     "tree-06-brown tree-07 tree-08 tree-08-brown tree-08-red tree-09 tree-09-brown tree-09-red tree-plant "
     "dead-dry-hairy-tree dead-grey-trunk dead-tree-desert dry-hairy-tree dry-tree fish"),
    ("Rocks and cliffs", "nature", "big-rock huge-rock big-sand-rock cliff cliff-vulcanus cliff-gleba cliff-fulgora "
     "crater-cliff"),
    ("Vulcanus", "nature", "big-volcanic-rock big-volcanic-rock-hot huge-volcanic-rock huge-volcanic-rock-hot "
     "vulcanus-chimney vulcanus-chimney-faded vulcanus-chimney-cold vulcanus-chimney-short "
     "vulcanus-chimney-truncated ashland-lichen-tree ashland-lichen-tree-flaming"),
    ("Fulgora", "nature", "fulgoran-ruin-small fulgoran-ruin-medium fulgoran-ruin-stonehenge "
     "fulgoran-ruin-big fulgoran-ruin-huge fulgoran-ruin-colossal fulgoran-ruin-vault fulgoran-ruin-attractor "
     "fulgora-sunk-ruin-big fulgora-sunk-ruin-medium-tall fulgurite fulgurite-small big-fulgora-rock"),
    ("Gleba", "nature", "yumako-tree jellystem boompuff cuttlepop funneltrunk hairyclubnub lickmaw slipstack "
     "stingfrond sunnycomb teflilly water-cane copper-stromatolite iron-stromatolite"),
    ("Aquilo", "nature", "lithium-iceberg-big lithium-iceberg-huge"),
    ("Asteroids", "nature", " ".join("%s-%s-asteroid" % (_size, _kind)
                                     for _kind in ("metallic", "carbonic", "oxide", "promethium")
                                     for _size in ("small", "medium", "big", "huge"))
     + " metallic-asteroid-chunk carbonic-asteroid-chunk oxide-asteroid-chunk promethium-asteroid-chunk"),
    ("Crash site", "extra", "crash-site-spaceship crash-site-spaceship-wreck-big-1 crash-site-spaceship-wreck-big-2 "
     "crash-site-spaceship-wreck-medium-1 crash-site-spaceship-wreck-medium-2 crash-site-spaceship-wreck-medium-3 "
     "crash-site-spaceship-wreck-small-1 crash-site-spaceship-wreck-small-2 crash-site-spaceship-wreck-small-3 "
     "crash-site-spaceship-wreck-small-4 crash-site-spaceship-wreck-small-5 crash-site-spaceship-wreck-small-6 "
     "crash-site-chest-1 crash-site-chest-2"),
    ("Editor, scenario and old-save entities", "extra", "loader fast-loader express-loader turbo-loader loader-1x1 "
     "lane-splitter linked-belt one-way-valve overflow-valve top-up-valve infinity-pipe infinity-cargo-wagon "
     "burner-generator market legacy-straight-rail legacy-curved-rail"),
]

# What a modeller must know about one entity beyond its row, in a few words. `§` is a section of the
# standard.
NOTES = {
    "transport-belt": "§9.1. The surface that moves is the material `belt_surface`",
    "underground-belt": "§9.1",
    "splitter": "§9.1. Two tiles wide, centred on the line between them",
    "inserter": "§8.7. The arm is its own rig",
    "pipe": "§9.2",
    "heat-pipe": "§9.2",
    "stone-wall": "§9.3",
    "gate": "§9.3",
    "cliff": "§9.6",
    "crater-cliff": "§9.6. Four parts of a ring; turned half round they are the other four",
    "cargo-bay": "§9.5. The edge pieces are 2 x 2 each",
    "straight-rail": "§9.4",
    "rail-signal": "§9.4. The client nudges it beside the rail",
    "rail-chain-signal": "§9.4. The client nudges it beside the rail",
    "locomotive": "§8.6",
    "cargo-wagon": "§8.6",
    "fluid-wagon": "§8.6",
    "artillery-wagon": "§8.6",
    "car": "§8.6",
    "tank": "§8.6",
    "spidertron": "§8.8. The client places every leg",
    "character": "§8.9. Skeleton and clip names matter",
    "gun-turret": "§8.5",
    "laser-turret": "§8.5",
    "flamethrower-turret": "§8.5",
    "artillery-turret": "§8.5",
    "rocket-turret": "§8.5",
    "tesla-turret": "§8.5",
    "railgun-turret": "§8.5",
    "logistic-robot": "§8.10. Origin at the middle of the body",
    "construction-robot": "§8.10. Origin at the middle of the body",
    "rocket-silo": "§8.11",
    "rocket-silo-rocket": "§8.11",
    "iron-ore": "§9.7",
    "copper-ore": "§9.7",
    "coal": "§9.7",
    "stone": "§9.7",
    "uranium-ore": "§9.7",
    "foundry": "Always drawn facing north, whichever way it is built",
    "crusher": "Drawn along its axis only: south as north, west as east",
    "electric-mining-drill": "`-wet` is drawn over it while it mines with a fluid",
    "small-worm-turret": "§8.12",
    "demolisher-head": "§8.12. Modelled at the big demolisher's size",
    "demolisher-segment": "§8.12. Modelled at the big demolisher's size",
    "demolisher-tail": "§8.12. Modelled at the big demolisher's size",
    "pump": "`-wagon-arm-…` is its arm to a standing fluid wagon: post, a tile of hose, claw",
    "offshore-pump": "The origin is its land tile; the pump reaches north over the water",
    "thruster": "The bell hangs below the ground plane, off the platform's south edge",
    "asteroid-collector": "The chute hangs below the ground plane",
}

# Ore models: "-rich"/"-sparse" by how much is left, or numbered rocks scattered on the tile.
ORES = ("iron-ore", "copper-ore", "coal", "stone", "uranium-ore")

# Pieces a pack need not have even when it is complete: each has a stand-in the client draws.
OPTIONAL = re.compile(r"-(window|start|end|wet|rich|sparse|fill|east|south|west|attack|gun|armor-\d|mech-armor|"
                      r"corpse|corpse-\d|gate-[a-z-]+|wagon-arm-(mast|boom|clamp)|(sides|outer|inner|exit|entrance)-\d+)$")

# Not a modeller's concern: kept for a command-line switch, or older drawing that only the built-in
# pack uses.
INTERNAL = re.compile(r"(-old|^gate-old|^inserter-arm-.*)$")


def names(text):
    return text.split()


def groups():
    return [(title, group_set, names(text)) for title, group_set, text in GROUPS]


def entities():
    return [name for _title, _set, members in groups() for name in members]


def _source(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def _block(text, const):
    """The body of a GDScript const dictionary or array, brackets not included."""
    at = text.index("const %s := " % const)
    start = min(i for i in (text.find("{", at), text.find("[", at)) if i >= 0)
    depth = 0
    for i in range(start, len(text)):
        if text[i] in "{[":
            depth += 1
        elif text[i] in "}]":
            depth -= 1
            if depth == 0:
                return text[start + 1:i]
    raise ValueError("%s has no end" % const)


def client_tables():
    """The client's own name tables: a wrong guess here would be a wrong page, so they are read."""
    lib, creatures = _source(LIBRARY), _source(CREATURES)
    facing = {name: [s for s in re.findall(r'"([^"]*)"', row) if s]
              for name, row in re.findall(r'"([a-z0-9-]+)": \[([^\]]*)\]', _block(lib, "FACING_MODELS"))}
    borrowed = dict(re.findall(r'"([a-z0-9-]+)": \["([a-z0-9-]+)", Color', _block(lib, "TIER_TINTS")))
    borrowed.update(re.findall(r'"([a-z0-9-]+)": \["([a-z0-9-]+)", Color', _block(lib, "WHOLE_TINTS")))
    borrowed.update((a, b) for a, b in re.findall(r'"([a-z0-9-]+)": "([a-z0-9-]+)"', _block(lib, "MODEL_ALIASES"))
                    if not a.endswith("-east"))
    scaled = {name: (base, float(scale)) for name, base, scale in
              re.findall(r'"([a-z0-9-]+)": \["([a-z0-9-]+)", ([0-9.]+),', _block(creatures, "ALIASES"))
              if name != base}
    return {"facing": {k: sorted(set(v), key=v.index) for k, v in facing.items()}, "borrowed": borrowed,
            "scaled": scaled, "pipes": re.findall(r'"([a-z-]+)"', _block(lib, "PIPE_SHAPES")),
            "walls": re.findall(r'"([a-z]+)"', _block(lib, "WALL_SHAPES")),
            "parts": sorted({k for table in ("CYCLES", "HATCHES", "SLIDE_KINDS")
                             for k in re.findall(r'"([a-z0-9_]+)": (?:\{|Vector3)', _block(lib, table)) if k != "axis"} - {"slide"} | {
                                 k for table in ("SPIN_SPEEDS", "SPIN_SPEEDS_EXTRA") for k in re.findall(r'"([a-z_]+)":', _block(_source(ANIM), table))})}


def pieces(name, tables):
    """The other models drawn for `name`: its suffixes, in specs.py's order."""
    base = name
    if name in tables["borrowed"]:
        base = tables["borrowed"][name]
    if name in tables["scaled"]:
        return []
    out = []
    for model, spec in specs.SPECS.items():
        if model == base or INTERNAL.search(model):
            continue
        if spec.get("base") == base and model.startswith(base + "-"):
            out.append(model[len(base):])
        elif base in ORES and model in (base + "-rich", base + "-sparse"):
            out.append(model[len(base):])
        elif base.startswith("cliff") and spec.get("base") == "cliff" \
                and re.fullmatch(re.escape(base) + "-(sides|outer|inner|exit|entrance)", model):
            out.append(model[len(base):])
    if base == "cliff":  # the other planets' pieces are their own entities' rows
        out = [p for p in out if re.fullmatch("-(sides|outer|inner|exit|entrance)(-\\d+)?", p)]
    if base == "cargo-bay":
        out = [m[len(base):] for m in specs.SPECS if re.fullmatch(r"cargo-bay-(wall|corner|inner)-[a-z]+", m)]
    if base == "electric-mining-drill":
        out = ["-wet"]
    if name in tables["facing"]:
        out = [s for s in tables["facing"][name]] + [s for s in out if s not in tables["facing"][name]]
    return list(dict.fromkeys(out))


def needs_plain(name, tables):
    """False for the entities whose plain `<name>.glb` is only a stand-in (or no model at all)."""
    return name not in ("underground-belt", "linked-belt", "cliff", "cliff-vulcanus", "cliff-gleba", "cliff-fulgora",
                        "crater-cliff") \
        and tables["borrowed"].get(name) != "underground-belt"


def built_in(name):
    """Whether one of the packs that come with Zenith has this entity (its plain model or its pieces)."""
    return any(os.path.isfile(os.path.join(os.path.dirname(PLACEHOLDERS), pack, name + s + ".glb"))
               for pack in ("fue5", "wube3dp", "placeholders") for s in ("", "-input"))


def moving_parts(name):
    """The moving parts in Zenith's own model: `anim_` kinds without copy numbers, or its clip."""
    path = os.path.join(PLACEHOLDERS, name + ".glb")
    if not os.path.isfile(path):
        for suffix in ("-input", "-sides"):
            if os.path.isfile(os.path.join(PLACEHOLDERS, name + suffix + ".glb")):
                path = os.path.join(PLACEHOLDERS, name + suffix + ".glb")
    if not os.path.isfile(path):
        return []
    doc = check.read_glb(path)
    kinds = []
    for node in doc.get("nodes", []):
        kind = re.sub(r"\d+$", "", node.get("name", "").split(".")[0]).rstrip("_")
        if kind.startswith("anim_") and kind not in kinds:
            kinds.append(kind)
    if doc.get("animations"):
        kinds.append("clip")
    return kinds


def entity(name, group_set, tables):
    row = {"name": name, "set": group_set}
    spec = specs.SPECS.get(name)
    source = name
    if name in tables["scaled"]:
        base, scale = tables["scaled"][name]
        row["drawn_as"], row["scale"] = base, scale
        source = base
    elif name in tables["borrowed"]:
        source = tables["borrowed"][name]
        if built_in(name):  # Zenith's own model of it is drawn before another pack's yellow one, recoloured
            row["recoloured"] = source
        else:
            row["drawn_as"] = source
    if spec is None:
        spec = specs.SPECS.get(source) or next(
            (s for n, s in specs.SPECS.items() if s.get("base") in (source, "cliff") and n.startswith(source + "-")), None)
    if spec is None:
        raise ValueError("no size for %s: add it to specs.py" % name)
    row["tiles"] = [round(v * row.get("scale", 1.0), 2) for v in spec["size"]]
    row["triangles"] = spec["budget"]
    found = pieces(name, tables)
    row["plain"] = needs_plain(name, tables)
    row["pieces"] = [p for p in found if not OPTIONAL.search(p)]
    row["optional"] = [p for p in found if OPTIONAL.search(p)]
    row["moving"] = moving_parts(source)
    if name in NOTES:
        row["note"] = NOTES[name]
    return row


def build():
    tables = client_tables()
    rows = [{"title": title, "set": group_set, "entities": [entity(n, group_set, tables) for n in members]}
            for title, group_set, members in groups()]
    limits = {}  # every model name the validator can measure: what specs.py says of it
    for model, spec in specs.SPECS.items():
        if INTERNAL.search(model):
            continue
        limits[model] = {"size": [round(v, 2) for v in spec["size"]], "budget": spec["budget"],
                         "overhang": round(spec.get("overhang", specs.OVERHANG), 3),
                         "sink": round(spec.get("sink", 0.0), 3), "lift": spec.get("lift", 0.0),
                         "centre": spec.get("centre", specs.CENTRE_TOLERANCE),
                         "fill": list(spec.get("fill", specs.DEFAULT_FILL))}
        if spec.get("base"):
            limits[model]["base"] = spec["base"]
    return {
        "about": "Made by tools/models/pack_entities.py; do not edit by hand.",
        "sets": SETS,
        "groups": rows,
        "limits": limits,
        "items": sorted(check.known_items()),
        "decoratives": sorted(check.known_decoratives()),
        "pipe_shapes": tables["pipes"],
        "wall_shapes": tables["walls"],
        "parts": tables["parts"],
    }


def _number(v):
    return ("%g" % round(v, 2))


def _tiles(row):
    return "%s × %s" % (_number(row["tiles"][0]), _number(row["tiles"][1]))


def _suffixes(items):
    return " ".join("`%s`" % s for s in items)


def _pieces_cell(row, shown):
    if row["name"] in ("pipe", "heat-pipe"):
        shown.setdefault("pipes", True)
        return "16 shapes (§9.2)", "`-…-window`" if row["optional"] else ""
    if row["name"] == "stone-wall":
        return "16 shapes (§9.3)", "`-<shape>-fill` `-gate-…`"
    if row["name"] == "cargo-bay":
        return "12 edge pieces (§9.5)", ""
    return _suffixes(row["pieces"]), _suffixes(row["optional"])


def page(data):
    out = ["# Model pack entities", "",
           "Every entity a model pack can replace, with the names its models have. Part of the "
           "[model pack standard](MODEL-PACK-STANDARD.md); new to packs? Start with the [quick start](MODELLERS.md).", "",
           "This page is made by `python tools/models/pack_entities.py`. Don't edit it by hand.", "",
           "## How to read the tables", "",
           "- **Model**: the entity's Factorio name. Your file is `<name>.glb`.",
           "- **Tiles**: its footprint facing north, east-west × north-south. One tile is one metre.",
           "- **Pieces**: the other files a complete set has. A piece is the name plus the suffix, so "
           "`transport-belt` with `-curve-left` is `transport-belt-curve-left.glb`. *No plain model* means only the "
           "pieces are drawn.",
           "- **Optional**: pieces the client can do without. The [standard](MODEL-PACK-STANDARD.md#9-tilesets-and-variants) "
           "says what it draws instead.",
           "- **Triangles**: the most a model may have at the *Standard* level (section 5).",
           "- **Moves in Zenith's model**: the moving parts of Zenith's own model of it, as a starting point. "
           "`clip` means one glTF animation. Your model may move other things, or nothing.",
           "- **Drawn from**: the model Zenith uses for this entity, recoloured or scaled, when no pack has one of its "
           "own. A pack is complete without it.", ""]
    count = sum(len(g["entities"]) for g in data["groups"])
    out += ["There are **%d entities** in %d groups." % (count, len(data["groups"])), "",
            "| Set | Entities | What is in it |", "|---|---:|---|"]
    for key, text in data["sets"].items():
        n = sum(len(g["entities"]) for g in data["groups"] if g["set"] == key)
        title, _, what = text.partition(": ")
        out.append("| **%s** (`%s`) | %d | %s |" % (title, key, n, what[0].upper() + what[1:]))
    out.append("")
    shown = {}
    last = ""
    for group in data["groups"]:
        if group["set"] != last:
            last = group["set"]
            out += ["## %s" % data["sets"][last].partition(": ")[0], ""]
        out += ["### %s" % group["title"], "",
                "| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |",
                "|---|---|---|---|---:|---|---|"]
        for row in group["entities"]:
            need, may = _pieces_cell(row, shown)
            if not row["plain"]:
                need = (need + " " if need else "") + "*(no plain model)*"
            notes = []
            if "drawn_as" in row:
                how = "at %s×, recoloured" % _number(row["scale"]) if "scale" in row else "recoloured"
                if row["drawn_as"] == "steam-engine":
                    how = "as it is"
                notes.append("Drawn from `%s`, %s" % (row["drawn_as"], how))
            if "recoloured" in row:
                notes.append("Needs its own model: `%s` is recoloured only when the player picks your pack for it "
                             "(§9.1)" % row["recoloured"])
            if "note" in row:
                notes.append(row["note"])
            out.append("| `%s` | %s | %s | %s | %s | %s | %s |" % (
                row["name"], _tiles(row), need, may, "{:,}".format(row["triangles"]),
                " ".join("`%s`" % k for k in row["moving"]), ". ".join(notes)))
        out.append("")
    out += ["## Items", "",
            "A model in the `items/` folder is an item on a belt, on the ground or in an inserter's hand: "
            "`items/<item name>.glb`, at most 1 × 1 tile and %d triangles (standard section 9.8). Any item name works. "
            "Zenith's own pack has these %d:" % (specs.ITEM_BUDGET, len(data["items"])), "",
            ", ".join("`%s`" % n for n in data["items"]) + ".", "",
            "## Decoratives", "",
            "`decoratives/<name>.glb` (or a picture) replaces ground plants, small stones and decals (standard "
            "section 9.10). The %d names:" % len(data["decoratives"]), "",
            ", ".join("`%s`" % n for n in data["decoratives"]) + ".", ""]
    return "\n".join(out)


def data_text(data):
    """Readable but not huge: one line per entity and per limit."""
    lines = ["{"]
    for key in ("about", "sets", "items", "decoratives", "pipe_shapes", "wall_shapes", "parts"):
        lines.append(" %s: %s," % (json.dumps(key), json.dumps(data[key], ensure_ascii=False)))
    lines.append(' "limits": {')
    lines.append(",\n".join("  %s: %s" % (json.dumps(k), json.dumps(v)) for k, v in data["limits"].items()))
    lines.append(' },\n "groups": [')
    chunks = []
    for g in data["groups"]:
        rows = ",\n".join("   " + json.dumps(e, ensure_ascii=False) for e in g["entities"])
        chunks.append('  {"title": %s, "set": %s, "entities": [\n%s\n  ]}' % (json.dumps(g["title"]), json.dumps(g["set"]), rows))
    lines.append(",\n".join(chunks))
    lines.append(" ]\n}")
    return "\n".join(lines) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--check", action="store_true", help="write nothing; exit 1 when a file is out of date")
    a = ap.parse_args(argv)
    data = build()
    stale = []
    for path, text in ((PAGE, page(data)), (DATA, data_text(data))):
        old = ""
        if os.path.isfile(path):
            with open(path, encoding="utf-8", newline="") as f:
                old = f.read().replace("\r\n", "\n")
        if old == text:
            continue
        stale.append(os.path.relpath(path, REPO).replace("\\", "/"))
        if not a.check:
            with open(path, "w", encoding="utf-8", newline="\n") as f:
                f.write(text)
    if a.check and stale:
        print("out of date: %s\nrun: python tools/models/pack_entities.py" % ", ".join(stale))
        return 1
    print("%d entities, %s" % (sum(len(g["entities"]) for g in data["groups"]),
                               "written: " + ", ".join(stale) if stale else "up to date"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
