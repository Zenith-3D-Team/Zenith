#!/usr/bin/env python3
"""Dead biters and burst spitters, fitted to the outline of Factorio's last dying frame.

    python tools/models/creature_corpses.py --fit [big-spitter-corpse-2 ...]   search the pose, keep it, write the models
    python tools/models/creature_corpses.py [name ...] [--out FOLDER]          write the models from the poses kept
    python tools/models/creature_corpses.py --score [name ...]                 how far each outline agrees now

Factorio's dying sheets hold four falls that take turns round the sixteen directions, so each corpse is four models
(creature_pose.py corpse_model). A dead biter lies curled on its side or its back, its legs flung out. A dead spitter is
burst open: its rear, a cap of plates, lies apart from its front, torn flesh hangs out of both, and pieces of it lie round
them. The walking model lying whole on its belly was half as long again as either.

So each corpse is the walking model with its legs turned at hip and knee, its back bent (up or down and to a side) and its
body rolled, pitched, turned and scaled; a spitter is first cut in two behind its second pair of legs, both ends closed
with torn flesh, its front laid by itself, and four pieces are strewn round it. The numbers are those whose outline agrees
best with the sprite's (mean over the fall's four directions of what both cover over what either covers), searched from a
grid of starts and kept in creature_corpse_poses.json (numbers only). The sprites are read from the player's install.

Writes both packs that have the creatures: placeholders (drawn unless another pack is chosen; its poses also go to
client/data/creature_poses.json, by which the living model falls into its corpse) and wube3dp, whose prints keep their
licence. Needs numpy, scipy and Pillow.
"""
import argparse
import json
import math
import os
import re
import sys

import numpy as np
from PIL import Image
from scipy import ndimage

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import biter  # noqa: E402
import spitter  # noqa: E402

REPO = os.path.dirname(os.path.dirname(HERE))
PACKS = os.path.join(REPO, "client", "assets", "models", "packs")
FITS = os.path.join(HERE, "creature_corpse_poses.json")
FALLS = os.path.join(REPO, "client", "data", "creature_poses.json")
RIGS = os.path.join(REPO, "client", "data", "creature_rigs.json")
MAKERS = {"biter": biter, "spitter": spitter}
LAST_FRAME = {"biter": 16, "spitter": 14}
CUT = -0.28             # where a spitter bursts, tiles from its middle towards its head
RISE = 0.71             # tiles up the picture a tile of height takes in Factorio's sprites
FINE = 16               # pixels a tile the outlines are compared at
SIZE = 12 * FINE
GORE = np.array([0.105, 0.014, 0.060])      # the sprites' torn flesh, linear
SHREDS = 4
# How a biter comes to lie in each of the four falls, seen in the sprites (an outline alone doesn't tell a back from a
# belly): on its side, half on its back, and twice on its belly; to which side is searched. And how far to the left of
# the frame's direction its head points, least and most.
ROLLS = (1.4, 2.1, 0.0, 0.35)
HEADS = ((-0.5, 0.5), (0.3, 1.2), (0.0, 1.0), (-0.5, 0.5))
BODY = ("scale", "wide", "long", "flat", "x", "z", "yaw", "roll", "pitch", "bend", "twist")
FRONT = ("front.x", "front.z", "front.yaw", "front.roll", "front.pitch")
RANGE = {"x": (-2.0, 2.0), "z": (-2.0, 2.0), "yaw": (-math.pi, math.pi), "pitch": (-1.0, 1.0), "bend": (-1.7, 1.7), "twist": (-1.4, 1.4),
         "front.x": (-1.4, 1.4), "front.z": (-1.4, 1.4), "front.yaw": (-1.3, 1.3), "front.roll": (-1.2, 1.2), "front.pitch": (-0.9, 0.9)}
STEP = {"scale": 0.06, "wide": 0.1, "long": 0.08, "flat": 0.1, "x": 0.15, "z": 0.15, "yaw": 0.3, "roll": 0.35, "pitch": 0.25, "bend": 0.35, "twist": 0.3,
        "front.x": 0.2, "front.z": 0.2, "front.yaw": 0.4, "front.roll": 0.35, "front.pitch": 0.3}


# --- the walking models ----------------------------------------------------------------------------------------------

def rig_of(family):
    with open(RIGS, encoding="utf-8") as f:
        return json.load(f)["big-" + family]


def walking(family, pack):
    """[(material, vertices, faces, limb and weight, colour)] of the living model: built afresh, or read from the prints."""
    maker = MAKERS[family]
    if pack == "placeholders":
        return getattr(maker, "build_big_" + family)(rig_of(family))
    import struct
    raw = open(os.path.join(PACKS, pack, "big-%s.glb" % family), "rb").read()
    size = struct.unpack_from("<I", raw, 12)[0]
    doc, blob = json.loads(raw[20:20 + size]), raw[28 + size:]

    def values(i):
        a = doc["accessors"][i]
        view = doc["bufferViews"][a["bufferView"]]
        n = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}[a["type"]]
        kind = np.dtype({5121: "u1", 5123: "<u2", 5125: "<u4", 5126: "<f4"}[a["componentType"]])
        start, step = view.get("byteOffset", 0) + a.get("byteOffset", 0), view.get("byteStride") or kind.itemsize * n
        rows = np.lib.stride_tricks.as_strided(np.frombuffer(blob, "u1", step * (a["count"] - 1) + kind.itemsize * n, start),
                                               (a["count"], kind.itemsize * n), (step, 1))
        out = rows.copy().view(kind).reshape(-1, n).astype(float)
        return out / np.iinfo(kind).max if a.get("normalized") else out
    out = []
    for node in doc["nodes"]:
        if "mesh" not in node:
            continue
        assert not {"rotation", "scale", "matrix"} & set(node), "a turned node in %s" % family
        for prim in doc["meshes"][node["mesh"]]["primitives"]:
            at = prim["attributes"]
            v = values(at["POSITION"]) + np.array(node.get("translation", (0, 0, 0)))
            colour = np.column_stack((values(at["TEXCOORD_4"]), values(at["TEXCOORD_5"])[:, :1])) * maker.PART_RANGE
            f = values(prim["indices"]).astype(int).reshape(-1, 3)
            out.append((doc["materials"][prim["material"]]["name"], *welded(v, f, values(at["TEXCOORD_0"])[:, :2], colour)))
    return out


def welded(v, f, uv, colour):
    """Corners at one place made one vertex, so a surface can be cut and closed."""
    key = np.column_stack((np.round(v, 5), np.round(uv[:, 0]), np.round(uv[:, 1], 3)))
    _, first, back = np.unique(key, axis=0, return_index=True, return_inverse=True)
    f = back.reshape(-1)[f]
    f = f[(f[:, 0] != f[:, 1]) & (f[:, 1] != f[:, 2]) & (f[:, 0] != f[:, 2])]
    return v[first], f, uv[first], colour[first]


def cut(group, z, keep_front):
    """The part of a group before (or behind) the plane at `z`, each hole closed with torn flesh: [group, its caps]. A leg
    goes whole with its hip."""
    material, v, f, uv, colour = group
    side = (v[:, 2] - z) * (-1 if keep_front else 1)  # over 0: kept
    hip = np.round(uv[:, 0]).astype(int)
    whole = np.zeros(len(v), bool)
    for limb in np.unique(hip[hip > 0]):
        mine = hip == limb
        whole |= mine
        side[mine] = 1.0 if np.average(side[mine], weights=np.maximum(1.0 - uv[mine, 1], 1e-3)) > 0 else -1.0
    verts, uvs, colours = [*v], [*uv], [*colour]
    made, faces, edges = {}, [], []

    def between(a, b):
        key = (min(a, b), max(a, b))
        if key not in made:
            t = side[a] / (side[a] - side[b])
            made[key] = len(verts)
            verts.append(v[a] + t * (v[b] - v[a]))
            uvs.append(uv[a] + t * (uv[b] - uv[a]))
            colours.append(colour[a] + t * (colour[b] - colour[a]))
        return made[key]
    for tri in f:
        s = side[tri] > 0
        if s.all():
            faces.append(tri)
        elif s.any():
            k = int(np.argmax(s if s.sum() == 1 else ~s))
            a, b, c = tri[k], tri[(k + 1) % 3], tri[(k + 2) % 3]
            ab, ac = between(a, b), between(a, c)
            if s.sum() == 1:
                faces.append((a, ab, ac))
                edges.append((ab, ac))
            else:
                faces += [(ab, b, c), (ab, c, ac)]
                edges.append((ac, ab))
    caps = []
    follow = dict(edges)
    while follow:
        start, at = next(iter(follow.items()))
        loop = [start]
        del follow[start]
        while at != start and at in follow:
            loop.append(at)
            at = follow.pop(at)
        if len(loop) >= 3:
            caps.append(np.array([verts[i] for i in loop[::-1]]))
    if not faces:
        return None, caps
    faces = np.array(faces)
    used, back = np.unique(faces, return_inverse=True)
    return (material, np.array(verts)[used], back.reshape(-1, 3), np.array(uvs)[used], np.array(colours)[used]), caps


def torn(loops, flesh, out_of, rng):
    """The caps' torn flesh: each hole's rim drawn out into a ragged, closed lump on `out_of`'s side (-1 north, 1 south)."""
    made = []
    for rim in sorted(loops, key=lambda r: -np.ptp(r, axis=0).prod(where=[True, True, False]))[:2]:
        rim = rim[np.linspace(0, len(rim), min(len(rim), 22), endpoint=False).astype(int)]  # (hidden in the lump)
        middle = rim.mean(axis=0)
        wide = np.ptp(rim[:, :2], axis=0).max()
        if wide < 0.15:
            continue
        rings = [rim + (middle - rim) * 0.02]
        for depth, narrow in ((0.14, 0.92), (0.34, 0.74), (0.56, 0.42)):
            ring = middle + (rim - middle) * (narrow * rng.uniform(0.82, 1.12, (len(rim), 1)))
            ring[:, 2] = middle[2] + out_of * depth * wide * rng.uniform(0.6, 1.4, len(rim))
            rings.append(ring)
        inside = middle - np.array([0, 0, out_of * 0.06])
        v = np.concatenate([*rings, [inside, middle + np.array([0, 0, out_of * 0.62 * wide])]])
        n, f = len(rim), []
        for k in range(len(rings) - 1):
            for i in range(n):
                j = (i + 1) % n
                f += [(k*n + i, k*n + j, k*n + n + j), (k*n + i, k*n + n + j, k*n + n + i)]
        for i in range(n):
            j = (i + 1) % n
            f += [(j, i, len(v) - 2), ((len(rings) - 1)*n + i, (len(rings) - 1)*n + j, len(v) - 1)]
        made.append(closed(flesh, v, np.array(f), GORE * rng.uniform(0.35, 1.35, (len(v), 1))))
    return made


def closed(material, v, f, colour):
    if np.einsum("ij,ij->i", v[f[:, 0]], np.cross(v[f[:, 1]], v[f[:, 2]])).sum() < 0:
        f = f[:, ::-1]
    return material, v, f, np.zeros((len(v), 2)), colour


def stripped(v, f, uv, colour, keep=3):
    """Of a shell only every `keep`-th plate: whole closed pieces, so none is left open."""
    joined = np.arange(len(v))
    for _ in range(64):
        low = joined[f].min(axis=1)
        new = joined.copy()
        for k in range(3):
            np.minimum.at(new, f[:, k], low)
        new = new[new]
        if (new == joined).all():
            break
        joined = new
    plates = np.unique(joined)
    kept = np.isin(joined, plates[np.argsort([v[joined == p][:, 2].mean() for p in plates])][::keep])
    f = f[kept[f].all(axis=1)]
    used, back = np.unique(f, return_inverse=True)
    return v[used], back.reshape(-1, 3), uv[used], colour[used]


def shred(flesh, plate, rng):
    """A torn-off piece lying at the origin: a curled scrap of shell, its flesh up."""
    maker = MAKERS["spitter"]
    out = []
    for material, high, colour in ((flesh, 0.05, GORE * 1.3), (plate, 0.0, None)):
        rough = rng.uniform(0.75, 1.2, 9)

        def ragged(p, rough=rough):
            a = np.arctan2(p[:, 2], p[:, 0]) / (2 * math.pi) % 1 * 9
            k = rough[a.astype(int) % 9] * (1 - a % 1) + rough[(a.astype(int) + 1) % 9] * (a % 1)
            q = p * np.column_stack((k, np.ones(len(p)), k))
            q[:, 1] += 0.55 * q[:, 0] ** 2
            return q
        v, f = maker.ellipsoid_solid(np.array([0.0, 0.05 + high, 0.0]), (0.24 - 0.7 * high, 0.05, 0.17 - 0.6 * high), rings=3, segs=9, deform_fn=ragged)[:2]
        if colour is None:
            out.append((material, v, f, np.zeros((len(v), 2)), np.tile((0.16, 0.2, 0.7), (len(v), 1))))
        else:
            out.append(closed(material, v, f, colour * rng.uniform(0.8, 1.6, (len(v), 1))))
    return out


def pieces(family, pack):
    """[[group, ...], ...]: the whole body of a biter; a spitter's rear, its front and its shreds."""
    groups = walking(family, pack)
    if family == "biter":  # its soft underside is bloodied
        return [[(m, v, f, uv, 0.45 * c + 0.55 * GORE) if m == "flesh_biter" else (m, v, f, uv, c) for m, v, f, uv, c in groups]]
    flesh, plate = "flesh_spitter", "chitin_spitter"
    rng = np.random.default_rng(7)
    out = []
    for front in (False, True):
        half, loops = [], []
        for g in groups:
            part, caps = cut(g, CUT, front)
            if part is not None:
                half.append(part)
            loops += caps
        if front:  # the end that burst: little of its shell is left, its flesh is torn
            half = [(m, v, f, uv, 0.35 * c + 0.65 * GORE * 1.6) if m == flesh else (m, *stripped(v, f, uv, c)) if m == plate else (m, v, f, uv, c)
                    for m, v, f, uv, c in half]
        out.append(half + torn(loops, flesh, 1 if front else -1, rng))
    return out + [shred(flesh, plate, rng) for _ in range(SHREDS)]


# --- the pose --------------------------------------------------------------------------------------------------------

def turn(yaw, roll, pitch):
    """About up, then the body's own length, then its width."""
    cy, sy, cr, sr, cp, sp = math.cos(yaw), math.sin(yaw), math.cos(roll), math.sin(roll), math.cos(pitch), math.sin(pitch)
    return np.array([[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]]) @ np.array([[cr, -sr, 0], [sr, cr, 0], [0, 0, 1]]) \
        @ np.array([[1, 0, 0], [0, cp, -sp], [0, sp, cp]])


class Corpse:
    """A creature's pieces and the numbers that lay them."""

    def __init__(self, family, rig, parts):
        self.family, self.limbs, self.parts = family, rig["limbs"], parts
        body = np.concatenate([v[np.round(uv[:, 0]) < 1] for _, v, _, uv, _ in (g for p in parts[:2] for g in p)])
        self.middle = np.array([0.0, (body[:, 1].min() + body[:, 1].max()) / 2, (body[:, 2].min() + body[:, 2].max()) / 2])
        self.length = np.ptp(body[:, 2])
        self.names = [*BODY]
        if family == "spitter":
            self.names += [*FRONT, *("shred%d.%s" % (i, k) for i in range(SHREDS) for k in ("x", "z", "yaw", "scale"))]
        self.names += ["%s.%s" % (l["name"], k) for l in self.limbs for k in ("swing", "lift", "knee")]
        self.range = {n: self._range(n) for n in self.names}
        self.step = {n: STEP.get(n) or (0.25 if n.startswith("shred") and not n.endswith("scale") else 0.15 if n.startswith("shred") else 0.45)
                     for n in self.names}

    def _range(self, name):
        if name == "scale":
            return (0.62, 0.95) if self.family == "spitter" else (0.8, 1.05)
        if name == "flat":
            return 0.6, 1.0
        if name in ("wide", "long"):  # a carcass sinks into itself: broader, shorter
            return ((1.0, 1.65), (0.6, 1.0))[name == "long"] if self.family == "spitter" else ((0.95, 1.25), (0.8, 1.0))[name == "long"]
        if name == "yaw":  # the frame's direction is where it was heading when it fell
            return (-0.9, 0.9) if self.family == "spitter" else (-1.2, 1.2)
        if name == "roll":  # a spitter's plates stay up; a biter's fall: ROLLS
            return (-1.1, 1.1) if self.family == "spitter" else (-math.pi, math.pi)
        if name in RANGE:
            return RANGE[name]
        if name.startswith("shred"):
            return {"x": (-2.2, 2.2), "z": (-1.9, 1.9), "yaw": (-math.pi, math.pi), "scale": (0.7, 1.35)}[name.split(".")[1]]
        return (-1.5, 1.5)

    def start(self, **given):
        x = {n: 0.0 for n in self.names}
        x.update({n: sum(self.range[n]) / 2 for n in ("scale", "wide", "long", "flat")})
        for i in range(SHREDS if self.family == "spitter" else 0):
            a = (i + 0.5) * 2 * math.pi / SHREDS
            x.update({"shred%d.x" % i: 1.3 * math.cos(a), "shred%d.z" % i: 1.0 * math.sin(a), "shred%d.scale" % i: 1.0})
        x.update(given)
        return x

    def bent(self, p, z, x):
        """Points `p` moved with the back at `z` (a leg's, all with its hip): the spine an arc up or down, then to a side."""
        for name, k in (("bend", 1), ("twist", 0)):
            if x[name] == 0:
                continue
            by = x[name] / self.length
            a = by * (z - self.middle[2])
            off, along = p[:, k] - self.middle[k], p[:, 2] - z
            p = p.copy()
            p[:, k] = self.middle[k] + (1 / by + off) * np.cos(a) - 1 / by - along * np.sin(a)
            p[:, 2] = self.middle[2] + (1 / by + off) * np.sin(a) + along * np.cos(a)
        return p

    def legs(self, v, uv, x):
        p, hip, w = v.copy(), np.round(uv[:, 0]).astype(int) - 1, uv[:, 1]
        root = v[:, 2].copy()
        for i, l in enumerate(self.limbs):
            mine = (hip == i) & (w > 0)
            if not mine.any():
                continue
            joint = np.asarray(l["joint"], float)
            root[mine] = joint[2]
            swing, lift, knee = (x["%s.%s" % (l["name"], k)] for k in ("swing", "lift", "knee"))
            q = p[mine] - joint
            reach = float(l.get("reach", 0.0))
            if reach > 0 and knee:
                k = np.asarray(l["knee"], float) - joint
                q = k + spitter.rodrigues(q - k, l["lift"], knee * spitter.smoothstep(0.45 * reach, 0.57 * reach, np.linalg.norm(q, axis=1)))
            q = spitter.rodrigues(q, l["lift"], lift * w[mine])
            p[mine] = joint + spitter.rodrigues(q, l["swing"], swing * w[mine])
        return p, root

    def laid(self, clouds, x):
        """The pieces' points, [(points, limb and weight), ...] a piece, where the numbers put them, each piece on the ground."""
        out = []
        for i, (v, uv) in enumerate(clouds):
            if i < 2:
                p, root = self.legs(v, uv, x)
                p = (self.bent(p, root, x) - self.middle) * np.array([x["wide"], 1.0, x["long"]])
                p = p @ turn(x["yaw"], x["roll"], x["pitch"]).T * x["scale"]
                if i == 1:
                    at = p.mean(axis=0)
                    p = (p - at) @ turn(x["front.yaw"], x["front.roll"], x["front.pitch"]).T + at
                    p += np.array([x["front.x"], 0, x["front.z"]])
                p += np.array([x["x"], 0, x["z"]])
            else:
                n = "shred%d." % (i - 2)
                p = v @ turn(x[n + "yaw"], 0, 0).T * x[n + "scale"] + np.array([x[n + "x"], 0, x[n + "z"]])
            p[:, 1] = (p[:, 1] - p[:, 1].min()) * (x["flat"] if i < 2 else 1.0)
            out.append(p)
        return out

    def groups(self, x):
        """What is written: the pieces laid, one group a material."""
        by = {}
        for i, piece in enumerate(self.parts):
            clouds = [(np.concatenate([g[1] for g in piece]), np.concatenate([g[3] for g in piece]))]
            p = self.laid([(np.zeros((1, 3)), np.zeros((1, 2)))] * i + clouds, x)[-1]
            at = 0
            for material, v, f, _uv, colour in piece:
                by.setdefault(material, []).append((p[at:at + len(v)], f, colour))
                at += len(v)
        out = []
        for material, *_ in MAKERS[self.family].MATERIALS:
            if material not in by:
                continue
            offsets = np.cumsum([0] + [len(p) for p, _, _ in by[material]])
            v = np.concatenate([p for p, _, _ in by[material]])
            f = np.concatenate([f + o for (_, f, _), o in zip(by[material], offsets)])
            size = np.linalg.norm(np.cross(v[f[:, 1]] - v[f[:, 0]], v[f[:, 2]] - v[f[:, 0]]), axis=1)
            out.append((material, v, f[size > 1e-9], v[:, [0, 2]].copy(), np.concatenate([c for _, _, c in by[material]])))
        return out


# --- the sprites and the search --------------------------------------------------------------------------------------

def factorio():
    sys.path.insert(0, os.path.join(HERE, "nature"))
    import tree_sprites
    return os.path.join(tree_sprites.data_dir(), "base", "graphics", "entity")


def sprite(family, direction):
    """The outline of the last dying frame, FINE pixels a tile, the corpse's position in the middle."""
    folder = os.path.join(factorio(), family)
    text = open(os.path.join(folder, family + "-die.lua"), encoding="utf-8").read()
    wide, high, line, lines = (int(re.search(k + r"\s*=\s*(\d+)", text)[1]) for k in ("width", "height", "line_length", "lines_per_file"))
    right, down = (float(c) for c in re.search(r"by_pixel\(\s*([-\d.]+),\s*([-\d.]+)", text).groups())
    frame = direction * (LAST_FRAME[family] + 1) + LAST_FRAME[family]
    sheet, k = divmod(frame, line * lines)
    left, top = k % line * wide, k // line * high
    picture = Image.open(os.path.join(folder, "%s-die-%d.png" % (family, sheet + 1))).convert("RGBA").crop((left, top, left + wide, top + high))
    cut_out = np.asarray(picture.resize((wide * FINE // 64, high * FINE // 64), Image.BOX))[..., 3] > 128
    out = np.zeros((SIZE, SIZE), bool)
    x = SIZE // 2 + round(right * FINE / 32) - cut_out.shape[1] // 2
    y = SIZE // 2 + round(down * FINE / 32) - cut_out.shape[0] // 2
    out[y:y + cut_out.shape[0], x:x + cut_out.shape[1]] = cut_out
    return out


def outline(points, direction):
    a = -direction * math.pi / 8
    across = points[:, 0] * math.cos(a) + points[:, 2] * math.sin(a)
    down = points[:, 2] * math.cos(a) - points[:, 0] * math.sin(a) - RISE * points[:, 1]
    j, i = (SIZE / 2 + across * FINE).astype(int), (SIZE / 2 + down * FINE).astype(int)
    ok = (i >= 0) & (j >= 0) & (i < SIZE) & (j < SIZE)
    out = np.zeros((SIZE, SIZE), bool)
    out[i[ok], j[ok]] = True
    return ndimage.binary_closing(out)


def agreement(points, sprites):
    shares = []
    for direction, theirs in sprites.items():
        ours = outline(points, direction)
        shares.append((ours & theirs).sum() / (ours | theirs).sum())
    return float(np.mean(shares))


def cloud(piece, spacing=0.055):
    """Points spread over a piece's surface."""
    out, weights = [], []
    for _, v, f, uv, _ in piece:
        a, b, c = v[f[:, 0]], v[f[:, 1]], v[f[:, 2]]
        n = np.maximum(1, np.ceil(np.linalg.norm(np.cross(b - a, c - a), axis=1) / 2 / spacing ** 2)).astype(int)
        pick = np.repeat(np.arange(len(f)), n)
        r = np.random.default_rng(3).random((len(pick), 2))
        r[r.sum(1) > 1] = 1 - r[r.sum(1) > 1]
        w = np.column_stack((1 - r.sum(1), r))[..., None]
        out.append((v[f[pick]] * w).sum(1))
        weights.append(np.column_stack((uv[f[pick, 0], 0], (uv[f[pick], 1] * w[..., 0]).sum(1))))
    return np.concatenate(out), np.concatenate(weights)


def fit(corpse, sprites, variant, like=None, keep=3):
    """The numbers with the best outline. `like`: the other pack's, whose side and heading they keep, for the living model
    of either pack falls by the one table (creature_poses.json)."""
    if corpse.family == "biter":
        corpse.range["roll"] = (-ROLLS[variant] - 0.5, ROLLS[variant] + 0.5)
        corpse.range["yaw"] = HEADS[variant]
    roll, yaw = corpse.range["roll"], corpse.range["yaw"]
    if like is not None:
        roll, yaw = ((max(r[0], like.get(n, 0.0) - w), min(r[1], like.get(n, 0.0) + w)) for n, r, w in (("roll", roll, 0.35), ("yaw", yaw, 0.25)))
        corpse.range.update(roll=roll, yaw=yaw)
    clouds = [cloud(p) for p in corpse.parts]
    asked = 0

    def score(x):
        nonlocal asked
        asked += 1
        reach = sum(abs(x[n]) for n in corpse.names if n.endswith((".swing", ".lift", ".knee")))
        turned = max(0.0, ROLLS[variant] - 0.5 - abs(x["roll"])) if corpse.family == "biter" else 0.0
        return agreement(np.concatenate(corpse.laid(clouds, x)), sprites) - 0.0008 * reach - turned  # (no leg bent for nothing)
    if corpse.family == "spitter":
        starts = [corpse.start(**{"yaw": yaw, "bend": bend, "front.z": -0.35, "front.x": side, "z": 0.3 * back}) for yaw in (-0.6, -0.2, 0.2, 0.6)
                  for bend in (0.0, 0.8, -0.8) for side in (-0.3, 0.3) for back in (0, 1)]
    else:
        starts = [corpse.start(yaw=yaw, roll=side * ROLLS[variant], bend=bend, twist=twist) for yaw in np.linspace(*HEADS[variant], 4) for side in (1, -1)
                  for bend in (0.0, 0.8, -0.8) for twist in (0.0, 0.7, -0.7)]
    for x in starts:
        x["roll"], x["yaw"] = float(np.clip(x["roll"], *roll)), float(np.clip(x["yaw"], *yaw))
    best = sorted(((score(x), i) for i, x in enumerate(starts)), reverse=True)[:keep]
    found = None
    body = [n for n in corpse.names if not n.endswith((".swing", ".lift", ".knee"))]
    for s, i in best:
        x = starts[i]
        for size, names, rounds in ((1.0, body, 4), (0.6, corpse.names, 2), (0.5, body, 4), (0.4, corpse.names, 2), (0.25, body, 4), (0.8, corpse.names, 3), (0.25, corpse.names, 3), (0.12, corpse.names, 2)):
            for _ in range(rounds):
                before = s
                for n in names:
                    low, high = corpse.range[n]
                    for way in (1, -1):
                        y = dict(x)
                        y[n] = min(high, max(low, x[n] + way * corpse.step[n] * size))
                        t = score(y)
                        if t > s + 1e-4:
                            x, s = y, t
                            break
                if s - before < 0.002:
                    break
        if found is None or s > found[0]:
            found = s, x
    print("    %d outlines asked, %.3f" % (asked, found[0]), flush=True)
    return found[1]


# --- files -----------------------------------------------------------------------------------------------------------

def names(asked):
    every = ["big-%s-corpse%s" % (f, "-%d" % v if v else "") for f in ("spitter", "biter") for v in range(4)]
    unknown = set(asked) - set(every)
    if unknown:
        raise SystemExit("not a corpse made here: " + ", ".join(sorted(unknown)))
    return asked or every


def family_of(name):
    return name.split("-")[1], int(name.rsplit("-", 1)[1]) if name[-1].isdigit() else 0


def fall(name, corpse, x):
    """The living model's way into the corpse (creatures.gd, creature_pose.py write_fall): its body's middle, turn and scale
    and its legs'. The bend and the burst come with the corpse itself."""
    body = np.concatenate([v[np.round(uv[:, 0]) < 1] for _, v, _, uv, _ in (g for p in corpse.parts[:2] for g in p)])
    at = body.mean(axis=0)
    r = turn(x["yaw"], x["roll"], x["pitch"])
    whole = (corpse.legs(body, np.zeros((len(body), 2)), x)[0] - corpse.middle) @ r.T * x["scale"]
    to = whole.mean(axis=0) - np.array([0, whole[:, 1].min(), 0]) + np.array([x["x"], 0, x["z"]])
    w = math.sqrt(max(0.0, 1.0 + np.trace(r))) / 2
    if w > 1e-4:
        q = [(r[2, 1] - r[1, 2]) / (4*w), (r[0, 2] - r[2, 0]) / (4*w), (r[1, 0] - r[0, 1]) / (4*w), w]
    else:
        import creature_pose
        q = list(creature_pose._quat_any(r))
    with open(FALLS, encoding="utf-8") as f:
        table = json.load(f)
    table[name] = {"from": "big-" + corpse.family, "at": [round(float(c), 4) for c in at], "to": [round(float(c), 4) for c in to],
                   "turn": [round(float(c), 5) for c in q], "scale": round(x["scale"], 4),
                   "legs": [[round(x["%s.%s" % (l["name"], k)], 4) for k in ("swing", "lift", "knee")] for l in corpse.limbs]}
    with open(FALLS, "w", encoding="utf-8", newline="\n") as f:
        f.write("{\n" + ",\n".join('  "%s": %s' % (k, json.dumps(table[k])) for k in sorted(table)) + "\n}\n")


def write(name, pack, corpse, x, folder):
    maker = MAKERS[corpse.family]
    was = maker.COPYRIGHT, maker.GENERATOR
    if pack == "wube3dp":
        import wube_recipes
        maker.COPYRIGHT = wube_recipes.COPYRIGHT
    maker.GENERATOR = "Zenith tools/models/creature_corpses.py"
    try:
        groups = corpse.groups(x)
        maker.write_glb(os.path.join(folder, name + ".glb"), groups)
    finally:
        maker.COPYRIGHT, maker.GENERATOR = was
    return sum(len(g[2]) for g in groups)


def write_print(name, folder=None):
    """A corpse of Wube's prints from the pose kept, for wube.py's builds: (its path, its triangles)."""
    family, _ = family_of(name)
    corpse = Corpse(family, rig_of(family), pieces(family, "wube3dp"))
    with open(FITS, encoding="utf-8") as f:
        x = dict({n: 0.0 for n in corpse.names}, **json.load(f)["wube3dp"][name])
    folder = folder or os.path.join(PACKS, "wube3dp")
    return os.path.join(folder, name + ".glb"), write(name, "wube3dp", corpse, x, folder)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("names", nargs="*")
    ap.add_argument("--fit", action="store_true")
    ap.add_argument("--score", action="store_true")
    ap.add_argument("--pack", choices=("placeholders", "wube3dp"))
    ap.add_argument("--out")
    a = ap.parse_args(argv)
    kept = json.load(open(FITS, encoding="utf-8")) if os.path.exists(FITS) else {}
    made = {}
    for pack in (a.pack,) if a.pack else ("placeholders", "wube3dp"):
        for name in names(a.names):
            family, variant = family_of(name)
            if (family, pack) not in made:
                made[family, pack] = Corpse(family, rig_of(family), pieces(family, pack))
            corpse = made[family, pack]
            sprites = {d: sprite(family, d) for d in range(variant, 16, 4)} if a.fit or a.score else {}
            if a.fit:
                corpse.range = {n: corpse._range(n) for n in corpse.names}
                x = fit(corpse, sprites, variant, kept.get("placeholders", {}).get(name) if pack == "wube3dp" else None)
                kept = json.load(open(FITS, encoding="utf-8")) if os.path.exists(FITS) else {}
                kept.setdefault(pack, {})[name] = {n: round(float(v), 4) for n, v in x.items() if abs(v) > 1e-6}
                with open(FITS, "w", encoding="utf-8", newline="\n") as f:
                    json.dump(kept, f, indent=1, sort_keys=True)
                    f.write("\n")
            x = dict({n: 0.0 for n in corpse.names}, **kept[pack][name])
            line = "%s %s" % (pack, name)
            if sprites:
                line += ": %.0f%% of the outline" % (100 * agreement(np.concatenate(corpse.laid([cloud(p) for p in corpse.parts], x)), sprites))
            if not a.score:
                line += ", %d triangles" % write(name, pack, corpse, x, a.out or os.path.join(PACKS, pack))
                if pack == "placeholders" and not a.out:
                    fall(name, corpse, x)
            print(line, flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
