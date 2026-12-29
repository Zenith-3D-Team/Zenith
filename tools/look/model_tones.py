#!/usr/bin/env python3
"""How bright and what colour Zenith's models are beside Factorio's sprites, and the packs' `tones` that make up for it.

    python tools/look/model_tones.py <folder of planet_nauvis.py's pictures> [--old-light] [--saturation 1.25]
        [--check] [--write] [--fragment FILE] [--marks FOLDER]

Reads `<station>-noon-factorio.png` and `<station>-noon-zenith.png` (tools/look/planet_nauvis.py), finds each building by
where that tool put it, and takes the mean colour of its pixels: in Factorio the sprite itself, read from the player's
install (client/data/entity_pictures.json), or its pixels in the picture where a sprite says too little (fire, several
layers); in Zenith the model's pixels, by its outline as seen from Factorio's view. Zenith's side is brought to 100 %
saturation (the setting's 125 % is a matter of taste, and the ground is matched at 100 too) and a cloud's shadow is taken
off by the grass round the building.

--write puts a gain a colour channel (linear light) into the built-in packs' pack.json, `"tones": {"<model>": [r, g, b]}`
(docs/MODEL-PACK-STANDARD.md), on top of the one the pictures were taken with (--untoned: they were taken without). The models' own files stay as their makers
left them. --fragment writes the same for the Zenith pack's models as a file of its own (its source is elsewhere).
--check ends with 1 when a built-in model is under 80 or over 125 % of Factorio's brightness.
--old-light: the pictures are from before the Factorio look's plain white noon (--planet-light=old).
Needs numpy, scipy and Pillow (the repo's .venv); no game, no window.
"""
import argparse
import json
import math
from pathlib import Path
import struct
import sys

import numpy as np
from PIL import Image
from scipy import ndimage

REPO = Path(__file__).resolve().parents[2]
PACKS = REPO / "client/assets/models/packs"
TILE = 32 / 1.55        # planet_nauvis.py WIDE: pixels a tile down both pictures
NARROW = 0.7431         # and ZENITH_X: Zenith's is this much wider a tile across
AIM = 0.9               # Zenith looks at a point one tile up, so everything lies this many tiles lower
RISE = 0.9              # tiles down the picture a tile of height takes in Zenith
LUMA = np.array([0.2126, 0.7152, 0.0722])
GRASS = np.array([0.62, 0.355, 0.03])   # the station's grass-1, each channel's share of its light
OPEN_GRASS = np.array([88, 71, 20])     # and its colour in Zenith without a cloud over it
WHITE_NOON = np.array([0.958, 1.005, 1.085])  # looks.gd plain_noon's light over the one before, on level ground
LOW, HIGH = 0.80, 1.25
LEAVE = 0.08            # a model this near Factorio's stays as it is

MACHINES = [("burner-mining-drill", 2), ("electric-mining-drill", 3), ("stone-furnace", 2), ("steel-furnace", 2), ("electric-furnace", 3),
            ("assembling-machine-1", 3), ("assembling-machine-2", 3), ("assembling-machine-3", 3), ("chemical-plant", 3), ("oil-refinery", 5),
            ("centrifuge", 3), ("lab", 3), ("beacon", 3), ("radar", 3), ("roboport", 4), ("biolab", 5), ("captive-biter-spawner", 5)]
SMALL = ["wooden-chest", "iron-chest", "steel-chest", "passive-provider-chest", "active-provider-chest", "storage-chest", "buffer-chest",
         "requester-chest", "small-lamp", "small-electric-pole", "medium-electric-pole", "constant-combinator", "display-panel",
         "programmable-speaker", "land-mine", "rail-signal", "rail-chain-signal", "pipe", "pipe-to-ground", "heat-pipe", "stone-wall", "gate",
         "burner-inserter", "inserter", "long-handed-inserter", "fast-inserter", "bulk-inserter", "stack-inserter",
         "arithmetic-combinator", "decider-combinator", "selector-combinator", "power-switch"]
ORES = ["iron-ore", "copper-ore", "coal", "stone", "uranium-ore"]
# Drawn by the Zenith pack, a separate download: reported, never written into the repository.
ZENITH = {"burner-mining-drill", "electric-mining-drill", "assembling-machine-1", "pipe", "pipe-to-ground", "stone-wall", "gate",
          "burner-inserter", "inserter", "long-handed-inserter", "fast-inserter", "bulk-inserter", "stack-inserter", "gun-turret", *ORES}
# In both built-in packs, drawn from Placeholders (model_packs.gd PREFERRED_..., settings.gd DEFAULT_MODEL_CHOICES).
FACTORIO = []           # its data folder, once found
OWN_FIRST = {"assembling-machine-2", "assembling-machine-3", "beacon", "lab", "active-provider-chest", "passive-provider-chest", "storage-chest",
             "buffer-chest", "requester-chest", "rocket-silo"}
# entity_pictures.json's picture has the fire in it, lacks layers or is another direction's: the picture taken in the game is asked.
FROM_PICTURE = {"stone-furnace", "steel-furnace", "electric-furnace", "boiler", "captive-biter-spawner", "roboport", "heat-pipe", "pump",
                "cargo-landing-pad", "cargo-bay", "rocket-silo", "fluid-wagon", "cargo-wagon", "artillery-wagon", "locomotive", "rail-signal", "rail-chain-signal",
                "train-stop", "steam-turbine", "stone-wall", "gate", "cliff", *ORES}
# So thin that grass shows between their parts in Zenith's picture: their grass-coloured pixels don't count, and the
# rest gives a brightness only, no colour.
THIN = {"small-electric-pole", "medium-electric-pole", "small-lamp", "land-mine", "programmable-speaker"}
# Drawn in pieces: one tone for all of them.
WHOLE = {"cargo-bay": "cargo-bay*"}
# Drawn the same way whichever way they were placed.
UPRIGHT = {"small-lamp", "small-electric-pole", "medium-electric-pole", "programmable-speaker", "land-mine", "display-panel"}
APART = 1.6             # a channel's gain at most this many times over or under the three's
# Not corrected: a player's colour lies on them (turrets, vehicles, trains and stops) or a lamp's (signals); a tone under it would
# change that colour too. And the power switch, whose picture in Factorio is two halves.
NEVER = {"laser-turret", "flamethrower-turret", "artillery-turret", "car", "tank", "spidertron", "locomotive", "cargo-wagon", "train-stop",
         "rail-signal", "rail-chain-signal", "power-switch"}


def linear(c):
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


def screen(c):
    c = np.clip(c, 0.0, 1.0)
    return np.where(c <= 0.0031308, c * 12.92, 1.055 * np.maximum(c, 1e-9) ** (1 / 2.4) - 0.055)


def places():
    """Station -> [(model, x, y, quarter turns, tiles to each side, up, down)], round the station's middle (planet_nauvis.py STATIONS)."""
    out = {"machines-idle": [], "small": [], "ores": [], "rocks": []}
    for i, (name, z) in enumerate(MACHINES):
        off = 0.5 * (z % 2)
        out["machines-idle"].append((name, -22 + i % 8 * 6 + off, -14 + i // 8 * 8 + off, 0, z / 2 + 0.4, z / 2 + 1.6, z / 2 + 0.4))
    for i, name in enumerate(SMALL):
        for d in range(4):
            y = math.floor(-15.5 + i // 16 * 16 + d * 3.5) + 0.5  # a thing one tile wide stands on a tile's middle
            out["small"].append((name, -30.5 + i % 16 * 4, y, 0 if name in UPRIGHT else d, 0.9, {"small-electric-pole": 4.5, "medium-electric-pole": 5.0, "programmable-speaker": 4.0}.get(name, 1.4), 0.9))
    out["defence"] = ([("substation", -18 + i * 9, -8, 0, 1.2, 3.0, 1.2) for i in range(5)]
                      + [("gun-turret", -20 + i * 4, -3, i, 1.3, 1.8, 1.3) for i in range(4)]
                      + [("laser-turret", -2 + i * 4, -3, i, 1.3, 1.8, 1.2) for i in range(4)]
                      + [("flamethrower-turret", -20 + i * 6, 4, i, 1.9, 2.2, 1.9) for i in range(4)]
                      + [("artillery-turret", 8.5, 4.5, 0, 1.7, 4.0, 1.7)]
                      + [("stone-wall", x + 0.5, 11.5, None, 0.5, 0.8, 0.45) for x in (*range(-22, -3), *range(5, 22))]
                      + [("gate", 1, 11.5, None, 0.8, 0.4, 0.4)])
    out["vehicles"] = ([("car", -22 + i * 6, -8, i, 2.0, 2.0, 2.0) for i in range(4)] + [("tank", -22 + i * 6, 0, i, 2.2, 2.4, 2.2) for i in range(4)]
                       + [("spidertron", 8 + i * 6, -4, 0, 3.0, 3.6, 3.0) for i in range(4)])
    out["steam"] = ([("boiler", -8.1, y, 1, 1.6, 2.0, 1.6) for y in (-9, -1, 7)]
                    + [("steam-engine", x, y + 0.5, 1, 2.4, 1.3, 1.6) for y in (-9, -1, 7) for x in (-4.5, 0.5)]  # (steam over the rest)
                    + [("solar-panel", 14.5 + i * 3, -10.5 + j * 3, 0, 1.4, 1.4, 1.4) for i in range(3) for j in range(3)]
                    + [("accumulator", 14 + i * 3, 2, 0, 1.1, 1.8, 1.1) for i in range(3)])
    out["nuclear"] = [("nuclear-reactor", -18.5, 13.5, 0, 2.6, 3.0, 2.5), ("heat-exchanger", 2.5, -8.5, 0, 1.6, 1.6, 1.2),
                      *(("steam-turbine", 2.5 + i * 4, -12.5, 0, 1.6, 0.2, 2.4) for i in range(4))]  # (steam over its north)
    out["rails"] = ([(name, 6 - 7 * i, -9, 1, 3.1, 2.2, 1.4) for i, name in enumerate(("locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon"))]
                    + [("train-stop", 10, -11, 1, 1.2, 3.0, 1.2)])
    out["silo"] = [("rocket-silo", 24.5, 8.5, 0, 4.6, 5.0, 4.6), ("cargo-landing-pad", 8, 0, 0, 4.0, 4.5, 4.0), ("cargo-bay", 14, -2, 0, 2.0, 2.5, 2.0)]
    out["fluids"] = [("storage-tank", -25.5 + i * 7, -10.5, 0, 1.7, 2.2, 1.6) for i in range(8)] + [("pump", -25.5 + i * 7, 4, 2, 0.6, 1.2, 1.1) for i in range(8)]
    out["oil"] = [("pumpjack", -16 + i * 9, 0, i, 1.7, 2.4, 1.7) for i in range(4)]
    for i, (name, r) in enumerate((("huge-rock", 2.6), ("big-rock", 1.4), ("big-sand-rock", 1.4))):
        out["rocks"] += [(name, -24 + v * 7, -10 + i * 9, None, r, r * 1.2, r) for v in range(8)]
    # Two straight cliffs of the map's own (seed and place as planet_nauvis.py's), a box within the face in both games.
    out["wild-cliffs"] = [("cliff", x, y, None, 2.4, 1.1, 1.1) for x, y in ((-17.9, 6.55), (-9.15, 10.6))]
    for r, name in enumerate(ORES):
        out["ores"] += [(name, -24.5 + a * 7, -13.5 + r * 6, None, 2.2, 2.2, 2.2) for a in range(3, 8)]
    return out


# --- the models -------------------------------------------------------------------------------------------------------------

def pack_of(name):
    if name == "cliff":
        return "placeholders"
    if name in ZENITH:
        return "zenith"
    for pack in (("placeholders", "fue5") if name in OWN_FIRST else ("fue5", "placeholders")):
        if (PACKS / pack / f"{name}.glb").exists():
            return pack
    return ""


def triangles(path):
    """Every triangle of a .glb, (n, 3, 3), at rest."""
    raw = path.read_bytes()
    size = struct.unpack_from("<I", raw, 12)[0]
    doc, blob = json.loads(raw[20:20 + size]), raw[28 + size:]
    out = []

    def values(i):
        a = doc["accessors"][i]
        view = doc["bufferViews"][a["bufferView"]]
        n = {"SCALAR": 1, "VEC3": 3}[a["type"]]
        kind = np.dtype({5121: "u1", 5123: "<u2", 5125: "<u4", 5126: "<f4"}[a["componentType"]])
        start, step = view.get("byteOffset", 0) + a.get("byteOffset", 0), view.get("byteStride") or kind.itemsize * n
        rows = np.lib.stride_tricks.as_strided(np.frombuffer(blob, "u1", step * (a["count"] - 1) + kind.itemsize * n, start),
                                               (a["count"], kind.itemsize * n), (step, 1))
        return rows.copy().view(kind).reshape(-1, n)

    def walk(i, above):
        node = doc["nodes"][i]
        m = np.eye(4)
        if "matrix" in node:
            m = np.array(node["matrix"], float).reshape(4, 4).T
        else:
            x, y, z, w = node.get("rotation", (0, 0, 0, 1))
            m[:3, :3] = np.array([[1 - 2*(y*y + z*z), 2*(x*y - z*w), 2*(x*z + y*w)], [2*(x*y + z*w), 1 - 2*(x*x + z*z), 2*(y*z - x*w)],
                                  [2*(x*z - y*w), 2*(y*z + x*w), 1 - 2*(x*x + y*y)]]) * np.array(node.get("scale", (1, 1, 1)))
            m[:3, 3] = node.get("translation", (0, 0, 0))
        m = above @ m
        for prim in doc["meshes"][node["mesh"]]["primitives"] if "mesh" in node else ():
            points = values(prim["attributes"]["POSITION"]) @ m[:3, :3].T + m[:3, 3]
            order = values(prim["indices"]).ravel() if "indices" in prim else np.arange(len(points))
            out.append(points[order].reshape(-1, 3, 3))
        for child in node.get("children", ()):
            walk(child, m)

    for root in doc["scenes"][doc.get("scene", 0)]["nodes"]:
        walk(root, np.eye(4))
    return np.concatenate(out)


_outlines = {}
FINE = 20               # pixels a tile in an outline
SPAN = 12               # tiles across it


def outline(name, turns):
    """The model's shape in Factorio's view, its position at (SPAN / 2, SPAN * 0.6)."""
    if (name, turns) not in _outlines:
        t = triangles(PACKS / pack_of(name) / f"{name}.glb")
        a = -turns * math.pi / 2
        x, z = t[..., 0] * math.cos(a) + t[..., 2] * math.sin(a), t[..., 2] * math.cos(a) - t[..., 0] * math.sin(a)
        across, down = (x + SPAN / 2) * FINE, (z - RISE * t[..., 1] + SPAN * 0.6) * FINE
        shape = np.zeros((SPAN * FINE, SPAN * FINE), bool)
        area = np.abs((across[:, 1] - across[:, 0]) * (down[:, 2] - down[:, 0]) - (across[:, 2] - across[:, 0]) * (down[:, 1] - down[:, 0]))
        n = np.minimum(np.ceil(area * 2).astype(int) + 3, 20000)
        pick = np.repeat(np.arange(len(t)), n)
        r = np.random.default_rng(1).random((len(pick), 2))
        r[r.sum(1) > 1] = 1 - r[r.sum(1) > 1]
        w = np.column_stack((1 - r.sum(1), r))
        px, py = (across[pick] * w).sum(1).astype(int), (down[pick] * w).sum(1).astype(int)
        ok = (px >= 0) & (py >= 0) & (px < shape.shape[1]) & (py < shape.shape[0])
        shape[py[ok], px[ok]] = True
        shape = ndimage.binary_closing(shape)
        less = ndimage.binary_erosion(shape)
        _outlines[name, turns] = shape if name in THIN else less
    return _outlines[name, turns]


# --- the pictures -----------------------------------------------------------------------------------------------------------

def not_grass(picture, box, grass):
    """The pixels of a box that are neither the grass round it nor the grass in a shadow: those keep its colour, only darker."""
    x0, x1, y0, y1 = box
    own = unlike(linear(picture[y0:y1, x0:x1]), grass)
    own = ndimage.binary_closing(ndimage.median_filter(own.astype("u1"), 3).astype(bool), iterations=3)
    own = ndimage.binary_opening(ndimage.binary_fill_holes(own))
    labels, count = ndimage.label(own)
    if count:
        sizes = ndimage.sum(own, labels, range(1, count + 1))
        own = np.isin(labels, 1 + np.nonzero(sizes >= 0.12 * sizes.max())[0])
    return own


def unlike(c, grass):
    """Pixels of another colour than the grass, or much brighter."""
    share = c / np.maximum(c.sum(-1, keepdims=True), 1e-5)
    return (np.abs(share - grass / grass.sum()).sum(-1) > 0.16) | (c @ LUMA > 1.9 * (grass @ LUMA))


def sampled(folder, station, things, zenith, args):
    """[(model, its pixels in linear light)], the pictures' marks beside."""
    picture = np.asarray(Image.open(folder / f"{station}-noon-{'zenith' if zenith else 'factorio'}.png").convert("RGB")).astype(float) / 255
    if zenith:
        middle = picture.mean(-1, keepdims=True)
        picture = np.clip(middle + (picture - middle) / args.saturation, 0, 1)
        if args.old_light:
            picture = screen(linear(picture) * WHITE_NOON)
    high, wide = picture.shape[:2]
    across, lower = (TILE / NARROW, AIM * TILE) if zenith else (TILE, 0.0)
    out, marks = [], (picture * 255).astype("u1").copy()
    for name, x, y, turns, side, up, down in things:
        box = (max(0, int(wide / 2 + (x - side) * across)), min(wide, int(wide / 2 + (x + side) * across) + 1),
               max(0, int(high / 2 + (y - up) * TILE + lower)), min(high, int(high / 2 + (y + down) * TILE + lower) + 1))
        ring = picture[max(0, box[2] - 14):box[3] + 14, max(0, box[0] - 14):box[1] + 14]
        inside = np.zeros(ring.shape[:2], bool)
        top, left = box[2] - max(0, box[2] - 14), box[0] - max(0, box[0] - 14)
        inside[top:top + box[3] - box[2], left:left + box[1] - box[0]] = True
        round_it = linear(ring[~inside])
        light = round_it @ LUMA
        grass = round_it[(light >= np.percentile(light, 55)) & (light <= np.percentile(light, 95))].mean(0)
        if name in ("stone-wall", "gate", "cliff") and turns is None:
            own = np.ones((box[3] - box[2], box[1] - box[0]), bool)  # nothing but wall or rock in the box
        elif zenith and turns is not None and pack_of(name) in ("fue5", "placeholders"):
            shape = outline(name, turns)
            rows, columns = np.mgrid[box[2]:box[3], box[0]:box[1]]
            j = (((columns + 0.5 - wide / 2) / across - x + SPAN / 2) * FINE).astype(int)
            i = (((rows + 0.5 - high / 2 - lower) / TILE - y + SPAN * 0.6) * FINE).astype(int)
            ok = (i >= 0) & (j >= 0) & (i < shape.shape[0]) & (j < shape.shape[1])
            own = np.zeros(ok.shape, bool)
            own[ok] = shape[i[ok], j[ok]]
            if name in THIN:  # its edges are half shadow: the pixels with the model on both sides
                own = ndimage.binary_erosion(own, np.ones((1, 3), bool))
                own &= unlike(linear(picture[box[2]:box[3], box[0]:box[1]]), grass)
        else:
            own = not_grass(picture, box, grass)
        if own.sum() < 8:
            continue
        cloud = 1.0
        if zenith and np.abs(grass / grass.sum() - GRASS).sum() < 0.12:
            cloud = float(np.clip(linear(OPEN_GRASS / 255) @ LUMA / (grass @ LUMA), 1.0, 1.6))
        cut = (slice(box[2], box[3]), slice(box[0], box[1]))
        out.append((name, linear(picture[cut][own]) * cloud))
        marks[cut][own ^ ndimage.binary_erosion(own)] = (255, 0, 255)
    return out, marks


def sprite(name):
    """The pixels of Factorio's own picture of a thing, from the player's install, or None."""
    layers = json.loads((REPO / "client/data/entity_pictures.json").read_text(encoding="utf-8")).get(name)
    if not layers or name in FROM_PICTURE:
        return None
    sheet = np.zeros((1600, 1600, 4))
    for file, x, y, w, h, scale, right, down, *_ in next(iter(layers.values())):
        path = data_dir() / file.replace("__", "", 1).replace("__", "", 1)
        if "shadow" in file or not path.exists():
            continue
        cut = Image.open(path).convert("RGBA").crop((x, y, x + w, y + h)).resize((max(1, round(w * scale * 2)), max(1, round(h * scale * 2))))
        a = np.asarray(cut).astype(float) / 255
        i, j = int(800 + down * 64 - a.shape[0] / 2), int(800 + right * 64 - a.shape[1] / 2)
        under = sheet[i:i + a.shape[0], j:j + a.shape[1]]
        under[:] = np.concatenate((a[..., :3], np.ones_like(a[..., 3:])), -1) * a[..., 3:] + under * (1 - a[..., 3:])
    solid = sheet[..., 3] > 0.5
    return linear(sheet[solid][:, :3]) if solid.any() else None


def data_dir():
    if FACTORIO:
        return FACTORIO[0]
    sys.path.insert(0, str(REPO / "tools/models/nature"))
    import tree_sprites
    FACTORIO.append(Path(tree_sprites.data_dir()))
    return FACTORIO[0]


def gain(wanted, drawn):
    """A channel at a time, the gain in linear light that brings the mean on screen to Factorio's."""
    out = []
    for k in range(3):
        goal, low, high = screen(wanted[:, k]).mean(), 0.05, 8.0
        for _ in range(30):
            middle = math.sqrt(low * high)
            low, high = (middle, high) if screen(drawn[:, k] * middle).mean() < goal else (low, middle)
        out.append(middle)
    return np.array(out)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("folder", type=Path)
    ap.add_argument("--old-light", action="store_true")
    ap.add_argument("--saturation", type=float, default=1.25)
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--write", action="store_true")
    ap.add_argument("--untoned", action="store_true", help="the pictures are from before the tones, or with --model-tones=old")
    ap.add_argument("--fragment", type=Path)
    ap.add_argument("--marks", type=Path)
    ap.add_argument("--factorio-data", type=Path)
    args = ap.parse_args()
    if args.factorio_data:
        FACTORIO.append(args.factorio_data)
    seen = {}
    for station, things in places().items():
        if not (args.folder / f"{station}-noon-zenith.png").exists():
            print(f"{station}: no picture")
            continue
        for zenith in (False, True):
            got, marks = sampled(args.folder, station, things, zenith, args)
            for name, pixels in got:
                seen.setdefault(name, ([], []))[zenith].append(pixels)
            if args.marks:
                args.marks.mkdir(parents=True, exist_ok=True)
                Image.fromarray(marks).save(args.marks / f"{station}-{'zenith' if zenith else 'factorio'}.png")
    tones, off = {}, []
    for name, (there, here) in seen.items():
        drawn = np.concatenate(here) if here else np.zeros((0, 3))
        wanted = sprite(name)
        asked = "sprite" if wanted is not None else "picture"
        if wanted is None and there:
            wanted = np.concatenate(there)
        if wanted is None or not len(drawn):
            print(f"{name:<26} not seen")
            continue
        a, b = screen(wanted).mean(0) * 255, screen(drawn).mean(0) * 255
        share = b @ LUMA / (a @ LUMA)
        g = gain(wanted, drawn)
        middle = float(g @ LUMA)
        g = np.full(3, middle) if name in THIN else np.clip(g, middle / APART, middle * APART)
        pack = pack_of(name)
        far = abs(share - 1) > (2 * LEAVE if name in THIN else LEAVE) or name not in THIN and np.abs(b / a - 1).max() > 2 * LEAVE
        if far and name not in NEVER and name != "cliff":  # (which pieces are in the picture, thin or wide, only a look tells)
            tones.setdefault(pack, {})[WHOLE.get(name, name)] = g
        if pack != "zenith" and not LOW <= share <= HIGH:
            off.append(name)
        print(f"{name:<26}{pack:<13}{asked:<8} Factorio {a.round().astype(int)} Zenith {b.round().astype(int)} {share:5.0%}  gain {g.round(2)}"
              + ("" if far and name not in NEVER and name != "cliff" else "  stays"))
    print("under 80 or over 125 % of Factorio's brightness: " + (", ".join(off) or "none"))
    if args.write:
        for pack in ("fue5", "placeholders"):
            put(PACKS / pack / "pack.json", tones.get(pack, {}), {WHOLE.get(n, n) for n in seen if n != "cliff"} if args.untoned else ())
    if args.fragment:
        args.fragment.write_text(json.dumps({"tones": {n: rounded(g) for n, g in tones.get("zenith", {}).items()}}, indent=1) + "\n", encoding="utf-8")
    return 1 if args.check and off else 0


def rounded(g):
    return [round(float(x), 2) for x in g]


def put(path, tones, fresh=()):
    """`tones` over the ones in a pack.json (in place of those named in `fresh`), everything else in it as it is."""
    raw = path.read_bytes().decode("utf-8")
    info = json.loads(raw)
    had = {n: g for n, g in info.get("tones", {}).items() if n not in fresh}
    for name, g in tones.items():
        was = had.get(name, 1.0)
        had[name] = rounded(g * np.array(was if isinstance(was, list) else [was] * 3))
    info["tones"] = {k: had[k] for k in sorted(had)}
    text = json.dumps(info, indent="\t" if "\n\t" in raw else 2, ensure_ascii=False)
    text = compact(text) + ("\n" if raw.endswith("\n") else "")
    path.write_bytes((text.replace("\n", "\r\n") if "\r\n" in raw else text).encode("utf-8"))


def compact(text):
    """The three numbers of a tone on one line."""
    head, mark, tail = text.partition('"tones": {')
    end = tail.index("}")
    lines = "".join(line.strip() + ("\n" if line.strip().startswith("]") else " ") for line in tail[:end].splitlines())
    pad = "\t\t" if "\n\t" in text else "    "
    return head + mark + "\n" + "\n".join(pad + " ".join(line.split()).replace("[ ", "[").replace(" ]", "]") for line in lines.splitlines() if line.strip()) \
        + "\n" + pad[:len(pad) // 2] + tail[end:]


if __name__ == "__main__":
    sys.exit(main())
