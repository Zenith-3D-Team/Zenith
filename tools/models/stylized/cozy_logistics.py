#!/usr/bin/env python3
"""Cozy's inserters and chests, put together from cozy_kit's parts.

Each `build_*` fills in a Kit or writes a file; `MODELS` lists them by the model's name. Sizes are in tiles,
north is -Z. Bones and pivots are the ones the client moves (docs/MODEL-PACK-STANDARD.md, 8.4).
"""

import io
import math

import numpy as np
from PIL import Image

import build_cozy_pack as pack
import cozy_kit as kit
from cozy_kit import Kit, Node

def _arrow(k, x, y, z, w, mat, h=0.016, tilt=0.0):
    """A chevron lying at (x, y, z), pointing north."""
    t = w * 0.36
    out = [(0.0, -w * 0.5), (w * 0.5, 0.0), (w * 0.5, t), (0.0, t - w * 0.5), (-w * 0.5, t), (-w * 0.5, 0.0)]
    k.prism(x, y, z, out, h, mat, rx=tilt, foot=1.0)


# --- inserters ----------------------------------------------------------------------------------

INSERTERS = {
    # name: (tier colour, trim, reach, fat claws, burner)
    "burner-inserter": ("tier_brown", "ember", 1.0, False, True),
    "inserter": ("tier_yellow", "cream", 1.0, False, False),
    "long-handed-inserter": ("tier_red", "cream", 1.5, False, False),
    "fast-inserter": ("tier_blue", "cream", 1.0, False, False),
    "bulk-inserter": ("tier_green", "cream", 1.0, True, False),
    "stack-inserter": ("tier_white", "gold", 1.0, True, False),
}


def build_inserter(path, name):
    tier, trim, reach, fat, burner = INSERTERS[name]
    dark = tier + "_dark"
    elbow = 0.30 + 0.70 * reach
    wrist = elbow + 0.82 * reach
    joints = (("Base", -1, (0, 0, 0)), ("Rotation", 0, (0, 0.14, 0)), ("Lower Arm", 1, (0, 0.30, 0)),
              ("Upper Arm", 2, (0, elbow, 0)), ("Pincer1", 3, (0, wrist, 0)), ("Pincer2", 3, (0, wrist, 0)))
    k = Kit()
    # the foot: a rounded block on four toes, the north one longest (it tells the model's facing)
    k.slab(0, 0.0, 0, 0.56, 0.13, 0.56, tier, r=0.13, b=0.03, segs=2, lean=True)
    for x, z, w, d in ((0, -0.36, 0.2, 0.32), (0, 0.33, 0.2, 0.22), (-0.33, 0, 0.22, 0.2), (0.33, 0, 0.22, 0.2)):
        k.box(x, 0.0, z, w, 0.085, d, "slate_dark", b=0.022)
        k.bolt(x * 1.12, z * 1.12, 0.03, "brass", y=0.085, n=5)
    if burner:
        k.box(0.0, 0.06, 0.27, 0.32, 0.17, 0.2, "slate_dark", b=0.025)
        with k.side("s", 0.0, 0.145, 0.37):
            k.grate(0, 0, 0.2, 0.1, bars=3, rim=0.02, h=0.025, frame="ember")
    with k.joint(1):
        k.cyl(0, 0.13, 0, 0.215, 0.05, "brass", b=0.015, n=12)
        k.cyl(0, 0.18, 0, 0.17, 0.06, "slate_dark", b=0.02, n=10)
        for s in (-1, 1):
            k.box(s * 0.105, 0.2, 0, 0.045, 0.17, 0.15, dark, b=0.0, taper=(1.0, 0.7))
    thick = 0.075 if fat else 0.062
    with k.joint(2):
        k.cyl(-0.145, 0.30, 0, 0.066, 0.29, "iron", b=0.012, n=8, rz=-math.pi * 0.5, bot=True)
        length = elbow - 0.30
        k.box(0, 0.30, 0, thick * 2.2, length, thick * 2.0, tier, b=0.022, taper=0.76, foot=1.0)
        # two painted bands and a piston beside the arm
        for f in (0.36, 0.62):
            w = 2.2 * (1.0 - 0.24 * f)
            k.box(0, 0.30 + length * f, 0, thick * w + 0.014, 0.05, thick * w * 0.92 + 0.014, trim, b=0.0, foot=1.0)
        k.cyl(0, 0.36, thick + 0.035, 0.03, length * 0.45, "slate_dark", b=0.006, n=6, foot=1.0)
        k.cyl(0, 0.36 + length * 0.4, thick + 0.032, 0.016, length * 0.44, "iron_light", b=0.0, n=6, foot=1.0)
    with k.joint(3):
        k.cyl(-0.115, elbow, 0, 0.082, 0.23, "brass", b=0.016, n=8, rz=-math.pi * 0.5, bot=True)
        for s in (-1, 1):
            k.cyl(s * 0.115, elbow, 0, 0.042, 0.02, "slate_dark", b=0.0, n=6, rz=-s * math.pi * 0.5, foot=1.0)
        length = wrist - elbow
        k.box(0, elbow, 0, thick * 1.8, length, thick * 1.7, tier, b=0.018, taper=0.74, foot=1.0)
        k.box(0, elbow + length * 0.42, 0, thick * 1.62 + 0.014, 0.05, thick * 1.53 + 0.014, trim, b=0.0, foot=1.0)
        k.tube([(0, elbow + 0.05, thick + 0.02), (0, elbow + length * 0.5, thick + 0.055), (0, wrist - 0.05, thick * 0.6)], 0.014, "ink", n=5, caps=False)
        k.box(0, wrist - 0.055, 0, 0.30 if fat else 0.27, 0.075, 0.12, "slate_dark", b=0.018, foot=1.0, bot=True)
    base, pad = (0.155, 0.075) if fat else (0.145, 0.058)
    for j, s in ((4, -1), (5, 1)):
        with k.joint(j):
            k.box(s * base, wrist + 0.005, 0, pad, 0.15, 0.09, dark, b=0.014, rz=s * 0.16, foot=1.0)
            k.box(s * (base - 0.014), wrist + 0.13, 0, pad * 0.9, 0.12, 0.082, "iron_light", b=0.012, rz=-s * 0.3, foot=1.0)
            k.box(s * (base - 0.05), wrist + 0.16, 0, 0.016, 0.08, 0.07, "ink", b=0.0, rz=-s * 0.3, foot=1.0)
    save_skinned(path, name, k, joints)
    return k.triangles()


SHADES = 32


def save_skinned(path, name, k, joints):
    """An inserter: one skinned mesh and one material, as its arm needs (docs/MODEL-PACK-STANDARD.md, 8.4). Its
    colours come from a tiny picture, a column a colour, going from dark (top) to light: a corner's shade and
    baked occlusion pick its row."""
    mats = sorted({b[0] for b in k.batches})
    rows = np.linspace(0.30, 1.0, SHADES)
    art = np.zeros((SHADES, len(mats) * 8, 3))
    for i, m in enumerate(mats):
        lin = np.array(pack.hex_to_linear("#FFA648" if m == "hearth_glow" else kit.PALETTE[m][0])) / kit.PLAIN
        art[:, i * 8:(i + 1) * 8] = np.minimum(lin[None, :] * (rows if m not in kit.EMISSIVE else np.ones(SHADES))[:, None], 1.0)[:, None]
    srgb = np.where(art <= 0.0031308, art * 12.92, 1.055 * art ** (1 / 2.4) - 0.055)
    buf = io.BytesIO()
    Image.fromarray(np.round(srgb * 255).astype(np.uint8)).save(buf, format="PNG", optimize=True)

    ao = kit.occlude([(k, np.eye(3), np.zeros(3))])[0]
    ao = kit.AO_FLOOR + (1.0 - kit.AO_FLOOR) * np.clip(ao, 0.0, 1.0)
    out, at = [], 0
    for mat, tris, nrm, shade, joint in k.batches:
        n = len(tris)
        light = np.clip((shade * ao[at:at + n] - 0.30) / 0.70, 0.0, 1.0)
        at += n
        u = np.full((n, 3, 1), (mats.index(mat) + 0.5) / len(mats))
        v = ((0.5 + light * (SHADES - 1)) / SHADES)[:, :, None]
        out.append(np.concatenate([tris, nrm, u, v, np.full((n, 3, 1), float(joint))], axis=2).reshape(-1, 9))
    rows = np.concatenate(out)
    key = np.round(rows * np.array([16384] * 3 + [256] * 3 + [4096] * 2 + [1])).astype(np.int64)
    _, first, inverse = np.unique(key, axis=0, return_index=True, return_inverse=True)
    v = rows[first]
    bb = pack.BinBuilder()
    joint_arr = np.zeros((len(v), 4), dtype=np.uint8)
    joint_arr[:, 0] = v[:, 8].astype(np.uint8)
    weight_arr = np.zeros((len(v), 4), dtype=np.float32)
    weight_arr[:, 0] = 1.0
    prim = {"attributes": {
        "POSITION": bb.add_accessor(v[:, :3].astype(np.float32), "VEC3", with_minmax=True),
        "NORMAL": bb.add_accessor((v[:, 3:6] / np.maximum(np.linalg.norm(v[:, 3:6], axis=1), 1e-9)[:, None]).astype(np.float32), "VEC3"),
        "TEXCOORD_0": bb.add_accessor(v[:, 6:8].astype(np.float32), "VEC2"),
        "JOINTS_0": bb.add_accessor(joint_arr, "VEC4"), "WEIGHTS_0": bb.add_accessor(weight_arr, "VEC4")},
        "indices": bb.add_accessor(inverse.reshape(-1).astype(np.uint16), "SCALAR", target=34963), "material": 0, "mode": 4}
    png = bb.add_view(buf.getvalue(), target=None)
    nodes, ibms = [], []
    for i, (jname, parent, pos) in enumerate(joints):
        p = np.array(pos, dtype=np.float64)
        rel = p - np.array(joints[parent][2], dtype=np.float64) if parent >= 0 else p
        d = {"name": jname}
        if np.abs(rel).max() > 1e-6:
            d["translation"] = [float(c) for c in rel]
        kids = [j for j, q in enumerate(joints) if q[1] == i]
        if kids:
            d["children"] = kids
        nodes.append(d)
        m = np.eye(4, dtype=np.float32)
        m[3, :3] = -p
        ibms.append(m.reshape(16))
    nodes.append({"name": name, "mesh": 0, "skin": 0})
    ibm = bb.add_accessor(np.stack(ibms), "MAT4", target=None)
    kit._write(path, bb, {
        "scenes": [{"name": "Scene", "nodes": [len(nodes) - 1, 0]}], "nodes": nodes,
        "meshes": [{"name": name, "primitives": [prim]}],
        "skins": [{"joints": list(range(len(joints))), "skeleton": 0, "inverseBindMatrices": ibm}],
        "samplers": [{"magFilter": 9729, "minFilter": 9729, "wrapS": 33071, "wrapT": 33071}],
        "images": [{"bufferView": png, "mimeType": "image/png"}], "textures": [{"sampler": 0, "source": 0}],
        "materials": [{"name": "cozy_inserter", "doubleSided": False, "pbrMetallicRoughness": {
            "baseColorTexture": {"index": 0}, "baseColorFactor": [1.0, 1.0, 1.0, 1.0], "metallicFactor": 0.04, "roughnessFactor": 0.80}}]})


# --- chests -------------------------------------------------------------------------------------


def build_wooden_chest():
    """A plank crate with a board lid, rope handles and iron corners."""
    k = Kit()
    k.box(0, 0.02, 0, 0.70, 0.46, 0.64, "plank_dark", b=0.0)
    tones = ("plank", "plank_light", "plank", "wood")
    for i in range(3):
        y = 0.03 + i * 0.152
        lean = (0.012, -0.010, 0.006)[i]
        for s in (-1, 1):
            k.box(0, y, s * 0.335, 0.70, 0.138, 0.05, tones[(i + (s > 0)) % 4], b=0.016, rz=lean * s, foot=0.94)
            k.box(s * 0.365, y, 0, 0.05, 0.138, 0.62, tones[(i + 2 + (s > 0)) % 4], b=0.016, rx=lean * s, foot=0.94)
    for x in (-1, 1):
        for z in (-1, 1):
            k.box(x * 0.365, 0.0, z * 0.335, 0.095, 0.5, 0.095, "plank_dark", b=0.02)
            with k.side("s" if z > 0 else "n", x * z * 0.365, 0.40, 0.383):
                k.bolt(0, 0, 0.02, "iron_light", n=5)
                k.bolt(0, 0.30, 0.02, "iron_light", n=5)
    # the lid: boards with gaps, held by two battens
    k.box(0, 0.485, 0, 0.76, 0.03, 0.70, "plank_dark", b=0.0)
    for i in range(5):
        z = (i - 2) * 0.152
        k.box(0, 0.505, z, 0.84, 0.05, 0.142, ("plank_light", "plank", "wood", "plank", "plank_light")[i], b=0.016, ry=(0.012, -0.008, 0.0, 0.01, -0.012)[i])
    for x in (-0.27, 0.27):
        k.box(x, 0.552, 0, 0.09, 0.026, 0.76, "plank_dark", b=0.01)
        k.bolts([(x, -0.304), (x, -0.152), (x, 0.0), (x, 0.152), (x, 0.304)], 0.016, "iron_light", y=0.578, n=5)
    # the latch, and a rope loop on each end
    with k.side("s", 0, 0.47, 0.362):
        k.panel(0, 0.02, 0.13, 0.15, "brass", h=0.028, r=0.03, segs=1)
        k.bolt(0, 0.045, 0.022, "ink", y=0.028)
    for e in ("e", "w"):
        with k.side(e, 0, 0.33, 0.39):
            k.tube([(-0.13, 0.0, 0.0), (-0.10, 0.045, 0.07), (0.10, 0.045, 0.07), (0.13, 0.0, 0.0)], 0.018, "cork", n=5, caps=False)
    return k


def build_iron_chest():
    """A riveted sheet-iron box: rounded corners, two bands around it and a hinged lid."""
    k = Kit()
    k.slab(0, 0.0, 0, 0.84, 0.06, 0.78, "slate_dark", r=0.08, b=0.015, segs=2)
    k.slab(0, 0.05, 0, 0.80, 0.40, 0.74, "iron", r=0.07, b=0.0, segs=2)
    for y in (0.085, 0.375):
        k.slab(0, y, 0, 0.835, 0.062, 0.775, "iron_light", r=0.085, b=0.012, segs=2)
        for s in ("n", "e", "s", "w"):
            with k.side(s, 0, y + 0.031, 0.387 if s in "ns" else 0.417):
                k.bolts([(-0.27, 0), (-0.09, 0), (0.09, 0), (0.27, 0)], 0.019, "ink", n=5)
    k.slab(0, 0.455, 0, 0.86, 0.10, 0.80, "iron_light", r=0.09, b=0.035, segs=2)
    k.panel(0, 0, 0.62, 0.56, "iron", h=0.018, r=0.06, y=0.553)
    k.bolts([(x * 0.35, z * 0.32) for x in (-1, 1) for z in (-1, 1)], 0.024, "ink", y=0.555, n=5)
    k.handle(0, 0, 0.24, "slate_dark", r=0.018, out=0.05, y=0.571)
    for x in (-0.22, 0.22):
        k.cyl(x - 0.06, 0.47, -0.395, 0.026, 0.12, "slate_dark", b=0.0, n=8, rz=-math.pi * 0.5, bot=True)
    with k.side("s", 0, 0.44, 0.395):
        k.panel(0, 0.0, 0.15, 0.15, "slate_dark", h=0.03, r=0.03, segs=1)
        k.bolt(0, 0.022, 0.026, "brass", y=0.03)
    return k


def build_steel_chest():
    """The strong one: pale steel, heavy blue-grey corner posts, crossed braces and a wheel lock on the front."""
    k = Kit()
    k.slab(0, 0.0, 0, 0.86, 0.07, 0.80, "slate_dark", r=0.06, b=0.02, segs=1)
    k.box(0, 0.06, 0, 0.76, 0.41, 0.70, "iron_light", b=0.0)
    for s in ("n", "e", "s", "w"):
        wide, out = (0.60, 0.35) if s in "ns" else (0.54, 0.38)
        with k.side(s, 0, 0.27, out):
            k.frame(0, 0, wide, 0.37, "steel_soft", rim=0.045, h=0.028)
            if s != "s":
                turn = math.atan2(0.28, wide - 0.09)
                for w in (-1, 1):
                    k.box(0, 0.0, 0, math.hypot(0.28, wide - 0.09), 0.018, 0.045, "steel_soft", b=0.0, ry=w * turn, foot=1.0)
                k.bolt(0, 0, 0.035, "brass", y=0.018)
    for x in (-1, 1):
        for z in (-1, 1):
            k.box(x * 0.375, 0.0, z * 0.345, 0.11, 0.50, 0.11, "steel_soft", b=0.026)
            with k.side("s" if z > 0 else "n", x * z * 0.375, 0.27, 0.40):
                k.bolt(0, -0.14, 0.022, "cream", n=5)
                k.bolt(0, 0.14, 0.022, "cream", n=5)
    k.slab(0, 0.475, 0, 0.86, 0.09, 0.80, "cream", r=0.06, b=0.03, segs=1)
    k.panel(0, 0, 0.66, 0.60, "iron_light", h=0.018, r=0.04, y=0.563, segs=1)
    for x in (-0.2, 0.2):
        k.box(x, 0.56, 0, 0.07, 0.034, 0.80, "steel_soft", b=0.012)
        k.bolts([(x, z) for z in (-0.33, 0.33)], 0.022, "brass", y=0.594, n=5)
    with k.side("s", 0, 0.29, 0.372):
        k.cyl(0, 0, 0, 0.115, 0.022, "slate_dark", b=0.0, n=12, foot=1.0)
        k.ring(0, 0.032, 0, 0.078, 0.014, "brass", n=12, m=5)
        for a in (0.0, math.pi / 3, -math.pi / 3):
            k.box(0, 0.024, 0, 0.15, 0.014, 0.018, "brass", b=0.0, ry=a, foot=1.0)
    return k


LOGISTIC = {
    # name: (colour, which way the arrow on the lid points: in, out, both, none)
    "passive-provider-chest": ("tier_red", "out"),
    "active-provider-chest": ("tier_purple", "far"),
    "storage-chest": ("tier_yellow", "none"),
    "buffer-chest": ("tier_green", "both"),
    "requester-chest": ("tier_blue", "in"),
}


def build_logistic_chest(name):
    """A ribbed bin in the network's colour with cream corners; its hatch shows what it does."""
    col, way = LOGISTIC[name]
    k = Kit()
    k.slab(0, 0.0, 0, 0.86, 0.07, 0.80, "slate_dark", r=0.09, b=0.02, segs=2)
    k.box(0, 0.06, 0, 0.72, 0.40, 0.66, col + "_dark", b=0.0)
    for s in ("n", "e", "s", "w"):
        wide, out = (0.60, 0.33) if s in "ns" else (0.54, 0.36)
        with k.side(s, 0, 0.27, out):
            for i in range(3):
                k.box(0, 0.0, (i - 1) * 0.118, wide, 0.026, 0.084, col, b=0.012, foot=1.0)
    for x in (-1, 1):
        for z in (-1, 1):
            k.box(x * 0.365, 0.0, z * 0.335, 0.105, 0.49, 0.105, "cream", b=0.024)
            k.box(x * 0.365, 0.0, z * 0.335, 0.122, 0.07, 0.122, "slate_dark", b=0.014)
    k.slab(0, 0.475, 0, 0.86, 0.085, 0.80, "cream", r=0.09, b=0.03, segs=2)
    k.panel(0, 0, 0.70, 0.64, col, h=0.02, r=0.07, y=0.558)
    # the hatch the robots use
    k.lathe(0, 0.572, 0, [(0.235, 0.0), (0.235, 0.022), (0.215, 0.034), (0.185, 0.034), (0.18, 0.012)], "iron_light", n=14, top=False, foot=1.0, edge_bands=(1,))
    k.cyl(0, 0.572, 0, 0.185, 0.014, "ink", b=0.0, n=14, foot=1.0)
    if way == "none":
        k.box(0, 0.586, 0, 0.15, 0.014, 0.15, "sky_glow", b=0.0, foot=1.0)
    else:
        for turn in {"out": (0,), "far": (0,), "in": (math.pi,), "both": (0, math.pi)}[way]:
            with k.at(0, 0, 0, ry=turn):
                shift = -0.055 if way == "both" else 0.0
                _arrow(k, 0, 0.586, shift, 0.17, "sky_glow", h=0.012)
                if way == "far":
                    _arrow(k, 0, 0.586, 0.085, 0.17, "sky_glow", h=0.012)
    k.bolts([(x * 0.31, z * 0.28) for x in (-1, 1) for z in (-1, 1)], 0.022, "brass", y=0.578, n=5)
    k.box(0.0, 0.565, -0.355, 0.30, 0.02, 0.05, "sky_glow", b=0.0, foot=1.0)
    with k.side("s", 0, 0.46, 0.392):
        k.panel(0, 0.01, 0.16, 0.12, "slate_dark", h=0.022, r=0.03, segs=1)
        k.lamp(0, 0.01, 0.022, "mint_bright", "iron", y=0.02, n=6)
    return k


def models():
    """{model name: a function that writes it to a path}"""
    out = {name: lambda path, name=name: build_inserter(path, name) for name in INSERTERS}
    chest = lambda make, *args: lambda path: kit.save(path, [Node("body", make(*args))])
    out["wooden-chest"] = chest(build_wooden_chest)
    out["iron-chest"] = chest(build_iron_chest)
    out["steel-chest"] = chest(build_steel_chest)
    for name in LOGISTIC:
        out[name] = chest(build_logistic_chest, name)
    return out
