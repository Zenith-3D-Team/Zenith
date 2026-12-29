#!/usr/bin/env python3
"""The Cozy pack's models in families, for contact sheets and the table of what they cost.

    python tools/models/stylized/cozy_families.py list PACK_DIR
    python tools/models/stylized/cozy_families.py sheets PACK_DIR OUT_DIR [--after DIR] [--only a,b] [--jobs 4]
    python tools/models/stylized/cozy_families.py costs BEFORE_DIR AFTER_DIR
    python tools/models/stylized/cozy_families.py rigs BEFORE_DIR AFTER_DIR

`list` names every model and fails when one is in no family. `sheets` draws a page a family
(cozy_sheet.py). `costs` prints triangles, materials and picture sizes before and after, a row a family.
`rigs` compares what must not change: node names, pivots, bones, clips, glow materials and the size.
"""

import argparse
import fnmatch
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import cozy_sheet  # noqa: E402

# In the order they are worked on: what players see most first. A model belongs to the first that names it.
FAMILIES = (
    ("belts", ("transport-belt*", "fast-transport-belt*", "express-transport-belt*", "turbo-transport-belt*")),
    ("splitters-undergrounds", ("*splitter", "*underground-belt*", "loader*")),
    ("inserters", ("*inserter",)),
    ("machines", ("assembling-machine-*", "*furnace", "lab", "beacon", "centrifuge", "chemical-plant*")),
    ("drills", ("burner-mining-drill*", "electric-mining-drill*", "pumpjack*")),
    ("chests", ("*-chest",)),
    ("pipes", ("pipe*", "storage-tank", "pump", "*-valve*", "offshore-pump*")),
    ("poles", ("*electric-pole", "substation", "small-lamp")),
    ("power", ("boiler*", "steam-engine*", "steam-turbine", "solar-panel", "accumulator", "heat-*",
               "nuclear-reactor")),
    ("oil", ("oil-refinery", "crude-oil")),
    ("trains", ("*-rail", "*-rail-*", "rail-*", "locomotive", "*wagon", "train-stop")),
    ("vehicles", ("car", "tank", "spidertron")),
    ("defence", ("gun-turret", "*r-turret", "*t-turret", "*a-turret", "*y-turret", "railgun-turret", "land-mine", "gate*", "stone-wall*", "radar")),
    ("robots", ("*robot", "roboport", "defender", "distractor", "destroyer")),
    ("rocket", ("rocket-silo*", "cargo-*", "landing-pad*", "market")),
    ("circuits", ("*combinator", "power-switch", "programmable-speaker", "display-panel")),
    ("character", ("character*",)),
    ("biters", ("big-biter*", "big-spitter*", "biter-spawner*", "big-worm*", "captive-biter-spawner", "fish")),
    ("space-machines", ("foundry", "electromagnetic-plant", "biochamber", "cryogenic-plant", "big-mining-drill",
                        "recycler", "agricultural-tower", "heating-tower", "biolab", "fusion-*", "lightning-*",
                        "crusher*", "asteroid-collector", "thruster", "space-platform-hub")),
    ("space-creatures", ("*pentapod*", "*stomper*", "*demolisher*", "gleba-spawner*")),
    ("asteroids", ("*asteroid", "*asteroid-chunk")),
    ("trees", ("tree-0*", "dead-*", "dry-*", "tree-plant", "yumako-tree", "jellystem", "ashland-*", "water-cane",
               "boompuff", "cuttlepop", "funneltrunk", "hairyclubnub", "lickmaw", "slipstack", "stingfrond",
               "sunnycomb", "teflilly")),
    ("rocks", ("*-rock*", "*stromatolite", "vulcanus-chimney*", "lithium-iceberg*", "fulgurite*", "*geyser",
               "*-vent", "lithium-brine")),
    ("cliffs", ("cliff-*",)),
    ("ores", ("coal*", "copper-ore*", "iron-ore*", "stone", "stone-*", "uranium-ore*", "calcite", "tungsten-ore",
              "scrap")),
    ("ruins", ("crash-site*", "fulgor*")),
    ("items", ("items/*",)),
)


def names_in(folder):
    out = [f[:-4] for f in os.listdir(folder) if f.endswith(".glb")]
    items = os.path.join(folder, "items")
    if os.path.isdir(items):
        out += [f"items/{f[:-4]}" for f in os.listdir(items) if f.endswith(".glb")]
    return sorted(out)


def family_of(name):
    for family, patterns in FAMILIES:
        if ("/" in name) != (family == "items"):
            continue
        if any(fnmatch.fnmatchcase(name, p) for p in patterns):
            return family
    return None


def grouped(folder):
    out = {family: [] for family, _ in FAMILIES}
    lost = []
    for name in names_in(folder):
        family = family_of(name)
        (out[family] if family else lost).append(name)
    return out, lost


def path_of(folder, name):
    return os.path.join(folder, *name.split("/")) + ".glb"


def facts(path):
    """(triangles, draw parts, materials, pictures, picture pixels, bytes) of one file."""
    doc, blob = cozy_sheet.load_glb(path)
    tris = parts = 0
    for node in doc["nodes"]:
        if "mesh" in node:
            for p in doc["meshes"][node["mesh"]]["primitives"]:
                parts += 1
                key = p["indices"] if "indices" in p else p["attributes"]["POSITION"]
                tris += doc["accessors"][key]["count"] // 3
    used = {p.get("material") for n in doc["nodes"] if "mesh" in n for p in doc["meshes"][n["mesh"]]["primitives"]}
    pictures = set()
    for i in used:
        if i is None:
            continue
        m = doc["materials"][i]
        for ref in (m.get("pbrMetallicRoughness", {}).get("baseColorTexture"), m.get("emissiveTexture")):
            if ref:
                pictures.add(doc["textures"][ref["index"]]["source"])
    pixels = 0
    for i in pictures:
        bv = doc["bufferViews"][doc["images"][i]["bufferView"]]
        raw = blob[bv.get("byteOffset", 0):bv.get("byteOffset", 0) + bv["byteLength"]]
        w, h = cozy_sheet.Image.open(cozy_sheet.io.BytesIO(raw)).size
        pixels += w * h
    return tris, parts, len(used), len(pictures), pixels, os.path.getsize(path)


def costs(before, after):
    groups, _ = grouped(after)
    rows, total = [], [0] * 12
    for family, names in groups.items():
        sums = [0] * 12
        for name in names:
            for k, folder in enumerate((before, after)):
                p = path_of(folder, name)
                if os.path.isfile(p):
                    for j, v in enumerate(facts(p)):
                        sums[k * 6 + j] += v
        rows.append((family, len(names), sums))
        total = [a + b for a, b in zip(total, sums)]
    rows.append(("all", sum(r[1] for r in rows), total))
    print("| Family | Models | Triangles | Draw parts | Materials | Pictures | Picture pixels (M) | Size (MB) |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|")
    for family, count, s in rows:
        change = f" ({(s[6] / s[0] - 1) * 100:+.0f} %)" if s[0] else ""
        print(f"| {family} | {count} | {s[0]:,} > {s[6]:,}{change} | {s[1]:,} > {s[7]:,} | {s[2]:,} > {s[8]:,} "
              f"| {s[3]:,} > {s[9]:,} | {s[4] / 1e6:.2f} > {s[10] / 1e6:.2f} | {s[5] / 1e6:.1f} > {s[11] / 1e6:.1f} |")


GLOW_WORDS = ("light", "glow", "fire", "spark", "arc", "lamp", "flame", "molten")


def rig(path):
    """What the client finds by name in a file."""
    doc, _blob = cozy_sheet.load_glb(path)
    world = {}

    def visit(i, parent):
        world[i] = parent @ cozy_sheet.node_matrix(doc["nodes"][i])
        for c in doc["nodes"][i].get("children", []):
            visit(c, world[i])

    for root in doc["scenes"][doc.get("scene", 0)]["nodes"]:
        visit(root, cozy_sheet.np.eye(4))
    joints = {j for s in doc.get("skins", []) for j in s["joints"]}
    parts = {}
    for i, m in world.items():
        name = doc["nodes"][i].get("name", "")
        if name.startswith("anim_") or i in joints:
            parts[name] = tuple(round(float(v), 4) for v in m[:3, 3])
    model = cozy_sheet.Model(path)
    glow = {m["name"]: tuple(round(float(v), 2) for v in m["glow"]) for m in model.materials if (m["glow"] > 0).any()}
    return {
        "parts": parts,
        "clips": sorted(a.get("name", "") for a in doc.get("animations", [])),
        "belt": any("belt_surface" in m["name"] for m in model.materials),
        "glows": glow,
        "low": [round(float(v), 3) for v in model.low],
        "high": [round(float(v), 3) for v in model.high],
    }


def rigs(before, after, slack=0.04):
    """Differences in names, pivots, clips, glow and size; the number found."""
    found = 0
    for name in names_in(before):
        b = path_of(after, name)
        if not os.path.isfile(b):
            print(f"{name}: missing")
            found += 1
            continue
        old, new = rig(path_of(before, name)), rig(b)
        says = []
        for part, at in old["parts"].items():
            if part not in new["parts"]:
                says.append(f"lost part {part}")
            elif max(abs(x - y) for x, y in zip(at, new["parts"][part])) > 0.002:
                says.append(f"{part} moved from {at} to {new['parts'][part]}")
        says += [f"new part {p}" for p in new["parts"] if p not in old["parts"]]
        for key in ("clips", "belt", "glows"):
            if old[key] != new[key]:
                says.append(f"{key}: {old[key]} is now {new[key]}")
        for axis, k in (("x", 0), ("z", 2)):
            for side in ("low", "high"):
                if abs(old[side][k] - new[side][k]) > slack:
                    says.append(f"{side} {axis} {old[side][k]} is now {new[side][k]}")
        if says:
            found += 1
            print(f"{name}: " + "; ".join(says))
    print(f"{found} of {len(names_in(before))} models differ")
    return found


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("what", choices=("list", "sheets", "costs", "rigs"))
    ap.add_argument("folder")
    ap.add_argument("out", nargs="?")
    ap.add_argument("--after")
    ap.add_argument("--only", default="")
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--cell", type=int, default=230)
    ap.add_argument("--cols", type=int, default=8)
    ap.add_argument("--page", type=int, default=48)
    a = ap.parse_args()
    if a.what == "costs":
        costs(a.folder, a.out)
        return
    if a.what == "rigs":
        sys.exit(1 if rigs(a.folder, a.out) else 0)
    groups, lost = grouped(a.folder)
    if a.what == "list":
        print(json.dumps({f: n for f, n in groups.items()}, indent=1))
        print({f: len(n) for f, n in groups.items()}, "in no family:", lost)
        sys.exit(1 if lost else 0)
    only = [o for o in a.only.split(",") if o]
    for family, names in groups.items():
        if only and family not in only:
            continue
        for k in range(0, len(names), a.page):
            part = names[k:k + a.page]
            tail = f"-{k // a.page + 1}" if len(names) > a.page else ""
            out = os.path.join(a.out, f"{family}{tail}.jpg")
            cozy_sheet.sheet(a.folder, part, out, after=a.after, cell=a.cell, cols=a.cols, jobs=a.jobs,
                             title=f"Cozy: {family}{tail}", turn=28.0, pitch=45.0)
            print(out, len(part))


if __name__ == "__main__":
    main()
