#!/usr/bin/env python3
"""Cozy's creatures as the client drives them: limbs, tier colours and the still poses of an attack or a corpse.

The client bends a creature's legs itself. Each corner carries its limb's number and how far it follows it
(`RigKit.limb`), and the skin says how much of a tier's own colours it takes (`RigKit.paint`), so one model serves
small, medium, big and behemoth. client/shaders/factorio_material.gdshaderinc (rig_mode, skin_mode) reads all this.
"""

import json
import math
import os
from contextlib import contextmanager

import numpy as np

import build_cozy_pack as pack
import cozy_kit as kit
from cozy_kit import Kit

DATA = os.path.join(pack.REPO, "client", "data")
PLAIN_SKIN = None

kit.PALETTE.update({"eye_white": ("#FFF3C9", 0.30, 0.00), "egg_yolk": ("#FFE066", 0.30, 0.00)})  # the glint in an eye, and the eye


class RigKit(Kit):
    """`skin`: {material: "masks" | "mask"}. A "masks" paint is (shade of the tier's first colour, of its second, how
    much the second covers, 0.25); a "mask" paint is (shade of the tier's colour, how much it covers) over the
    material's own colour, or None where the tier's colour stays away."""

    def __init__(self, skin=None, paint=PLAIN_SKIN):
        super().__init__()
        self.skin = skin or {}
        self.marks = []  # one a batch: (limb, from, to, weight from, weight to, paint)
        self._limb, self._paint = (0, None, None, 0.0, 0.0), paint

    @contextmanager
    def limb(self, index, a=None, b=None, wa=1.0, wb=1.0):
        self.seal()
        old, self._limb = self._limb, (index, a, b, wa, wb)
        try:
            yield self
        finally:
            self.seal()
            self._limb = old

    @contextmanager
    def paint(self, mask):
        self.seal()
        old, self._paint = self._paint, mask
        try:
            yield self
        finally:
            self.seal()
            self._paint = old

    def seal(self):
        """Notes the limb and paint of every batch added since the last call."""
        while len(self.marks) < len(self.batches):
            self.marks.append((*self._limb, self._paint))

    def weights(self, i):
        limb, a, b, wa, wb, _ = self.marks[i]
        tris = self.batches[i][1]
        if limb == 0:
            return np.zeros((len(tris), 3))
        if a is None:
            return np.full((len(tris), 3), wa)
        d = np.array(b, dtype=np.float64) - a
        t = np.clip(((tris - a) @ d) / float(d @ d), 0.0, 1.0)
        return wa + (wb - wa) * t


def rig(name):
    return _data("creature_rigs")[name]


def _data(name):
    with open(os.path.join(DATA, name + ".json"), encoding="utf-8") as f:
        return json.load(f)


def walking(name):
    """A creature's rig if the client stands it on bent legs, else None."""
    info = _data("creature_rigs").get(name)
    return info if info and info.get("mode") == "walk" else None


def skin_colour(name, material, part, vertex):
    """What the client makes of a creature's packed colours, in its big tier (linear rgb, one row a corner)."""
    skin = _data("creature_skins").get(name.split("-corpse")[0].removesuffix("-attack"), {})
    tiers = skin.get("tiers", {})
    if not tiers or not any(m in material for m in skin.get("materials", [])):
        return part * vertex
    one, two = (np.array(t) for t in next((t for n, t in tiers.items() if n.startswith("big-")), next(iter(tiers.values()))))
    if skin["mode"] == "masks":
        cover = np.clip(part[:, 2:3] * two[3], 0.0, 1.0)
        return part[:, :1] * one[:3] * (1.0 - cover) + part[:, 1:2] * two[:3] * cover
    bare = vertex[:, 2:3]
    shade = np.maximum(vertex[:, :1] - bare, 0.0)
    cover = np.clip(np.maximum(vertex[:, 1:2] - bare, 0.0) * two[3], 0.0, 1.0)
    return part * (1.0 - cover) + 4.0 * shade * shade * one[:3] * cover


def pose(name):
    return _data("creature_poses").get(name)


def _turn(v, axis, angle):
    """Turns rows of `v` about `axis`, each by its own angle."""
    c, s = np.cos(angle)[:, None], np.sin(angle)[:, None]
    return v * c + np.cross(axis, v) * s + axis * (v @ axis)[:, None] * (1.0 - c)


def stand(p, n, limb, w, info):
    """A walking creature as the client shows it at rest: its legs bent, its body lowered and pitched on them."""
    p, n = _legs(p, n, limb, w, [(0.0, i["bend"][2], i["bend"][0]) for i in info["limbs"]], info["limbs"])
    drop, pitch, high = info["body"]
    axis, by = np.array([1.0, 0.0, 0.0]), np.full(len(p), pitch)
    pivot = np.array([0.0, high, 0.0])
    return pivot + _turn(p - pivot, axis, by) + (0.0, drop, 0.0), _turn(n, axis, by)


def plant(info, i, foot):
    """Where limb `i`'s foot sits in the model so that it stands at `foot` when the client has bent the leg."""
    drop, pitch, high = info["body"]
    limb = info["limbs"][i]
    joint, up, knee = (np.array(limb[k], dtype=np.float64) for k in ("joint", "lift", "knee"))
    axis = np.array([1.0, 0.0, 0.0])
    p = np.array(foot, dtype=np.float64) - (0.0, drop + high, 0.0)
    p = _turn(p[None], axis, np.array([-pitch]))[0] + (0.0, high, 0.0) - joint
    p = _turn(p[None], up, np.array([-limb["bend"][2]]))[0] - (knee - joint)
    return knee + _turn(p[None], up, np.array([-limb["bend"][0]]))[0]


@contextmanager
def standing(k, info):
    """Parts added inside are placed as the client shows the creature at rest, not as its model rears up."""
    drop, pitch, high = info["body"]
    with k.at(0, high, 0, rx=-pitch), k.at(0, -high - drop, 0):
        yield k


def _by_quat(v, q):
    qv, qw = np.array(q[:3]), float(q[3])
    t = 2.0 * np.cross(qv, v)
    return v + qw * t + np.cross(qv, t)


def _legs(p, n, limb, w, angles, limbs):
    """Bends every leg by its (swing, lift, knee), as the shader does it: knee first, then lift, then swing."""
    p, n = p.copy(), n.copy()
    for i, (swing, lift, knee) in enumerate(angles):
        on = np.flatnonzero((limb == i + 1) & (w > 0.0))
        if len(on) == 0:
            continue
        info = limbs[i]
        joint, up, side, reach = (np.array(info[k], dtype=np.float64) for k in ("joint", "lift", "swing", "reach"))
        v, m, f = p[on] - joint, n[on], w[on]
        if reach > 0.0 and abs(knee) > 1e-6:
            at = np.array(info["knee"]) - joint
            t = np.clip((np.linalg.norm(v, axis=1) - 0.45 * reach) / (0.12 * reach), 0.0, 1.0)
            fold = knee * t * t * (3.0 - 2.0 * t)
            v, m = at + _turn(v - at, up, fold), _turn(m, up, fold)
        v, m = _turn(v, up, lift * f), _turn(m, up, lift * f)
        p[on], n[on] = joint + _turn(v, side, swing * f), _turn(m, side, swing * f)
    return p, n


def _posed(p, n, limb, w, entry, limbs):
    """creature_poses.json's pose: the legs, then the body's fall."""
    p, n = _legs(p, n, limb, w, entry.get("legs", []), limbs)
    p = np.array(entry["to"]) + _by_quat((p - np.array(entry["at"])) * float(entry.get("scale", 1.0)), entry["turn"])
    return p, _by_quat(n, entry["turn"])


def _u16(bb, rows):
    bb.accessors.append({"bufferView": bb.add_view(rows.astype("<u2").tobytes()), "componentType": 5123, "normalized": True, "count": len(rows), "type": "VEC2"})
    return len(bb.accessors) - 1


def _colours(mat, light, paint, mode):
    """COLOR_0 (rgb, a) for a batch's corners, and the four numbers of its part colour or masks (0..1)."""
    n = len(light)
    if mode == "masks":
        four = np.array([paint[0] / 4.0, paint[1] / 4.0, paint[2] / 4.0, paint[3]])
        return np.repeat(light[:, None], 3, axis=1), np.tile(four, (n, 1))
    if mode == "mask":
        own = np.array(pack.hex_to_linear(kit.PALETTE[mat][0]))
        part = np.concatenate([own * light[:, None] / 4.0, np.full((n, 1), 0.25)], axis=1)
        if paint is None:
            return np.ones((n, 3)), part
        return np.stack([np.sqrt(np.clip(paint[0] * light / 4.0, 0.0, 1.0)), np.full(n, paint[1]), np.zeros(n)], axis=1), part
    return np.repeat(light[:, None], 3, axis=1), None


def write(path, k, entry=None, limbs=(), still=False):
    """`k` at `path`; `entry`: a pose (pose()), `still`: a model the client doesn't move. Returns its triangles."""
    k.seal()
    ao = kit.occlude([(k, np.eye(3), np.zeros(3))])[0]
    ao = kit.AO_FLOOR + (1.0 - kit.AO_FLOOR) * np.clip(ao, 0.0, 1.0)
    rows, at = {}, 0
    for i, (mat, tris, nrm, shade, _joint) in enumerate(k.batches):
        light = (np.ones_like(shade) if mat in kit.EMISSIVE else shade * ao[at:at + len(tris)]).reshape(-1)
        at += len(tris)
        limb, w = np.full(len(light), k.marks[i][0]), k.weights(i).reshape(-1)
        p, n = tris.reshape(-1, 3), nrm.reshape(-1, 3)
        if entry is not None:
            p, n = _posed(p, n, limb, w, entry, limbs)
        rgb, four = _colours(mat, light, k.marks[i][5], k.skin.get(mat))
        uv = np.zeros((len(p), 2)) if still else np.stack([limb, w], axis=1)
        rows.setdefault(mat, []).append(np.concatenate([p, n, uv, rgb] + ([four] if four is not None else []), axis=1))
    rows = {mat: np.concatenate(r) for mat, r in rows.items()}
    low = min(r[:, 1].min() for r in rows.values())
    bb, prims, mats = pack.BinBuilder(), [], []
    for mat in sorted(rows):
        r = rows[mat].astype(np.float32)
        r[:, 1] -= low if still else 0.0  # the client's joints hold for the model as it is
        r, index = np.unique(np.round(r, 5), axis=0, return_inverse=True)
        ones = np.ones((len(r), 2), dtype=np.float32)
        attrs = {"POSITION": bb.add_accessor(r[:, 0:3], "VEC3", with_minmax=True), "NORMAL": bb.add_accessor(r[:, 3:6], "VEC3"),
                 "TEXCOORD_0": bb.add_accessor(r[:, 6:8], "VEC2"), "COLOR_0": bb.add_accessor(np.concatenate([r[:, 8:11], ones[:, :1]], axis=1), "VEC4"),
                 "TEXCOORD_1": bb.add_accessor(ones * np.array([0.0, 0.5], dtype=np.float32), "VEC2")}
        if r.shape[1] > 11:
            # Godot loads TEXCOORD_4 and 5 only when 0 to 3 are there too; (1, 1) is the shader's neutral value.
            attrs["TEXCOORD_2"], attrs["TEXCOORD_3"] = bb.add_accessor(ones, "VEC2"), bb.add_accessor(ones, "VEC2")
            four = np.round(np.clip(r[:, 11:15], 0.0, 1.0) * 65535.0)
            attrs["TEXCOORD_4"], attrs["TEXCOORD_5"] = _u16(bb, four[:, :2]), _u16(bb, four[:, 2:])
        index = index.reshape(-1).astype(np.uint16 if len(r) < 65535 else np.uint32)
        prims.append({"attributes": attrs, "indices": bb.add_accessor(index, "SCALAR", target=34963), "material": len(mats), "mode": 4})
        mats.append(kit._material(mat))
    name = os.path.basename(path)[:-4]
    pack.write_glb(path, {"asset": {"version": "2.0", "generator": pack.GENERATOR}, "scene": 0, "scenes": [{"name": "Scene", "nodes": [0]}],
                          "nodes": [{"name": "body", "mesh": 0}], "meshes": [{"name": name, "primitives": prims}], "materials": mats,
                          "buffers": [{"byteLength": len(bb.buf)}], "bufferViews": bb.views, "accessors": bb.accessors}, bb.buf)
    return k.triangles()


def write_posed(name, make, corpses=("-corpse", "-corpse-1", "-corpse-2", "-corpse-3")):
    """{model name: a function that writes it} for a walking creature: itself, its attack and its corpses."""
    limbs = rig(name)["limbs"]
    asleep = lambda s: {"asleep": True} if "corpse" in s else {}
    return {name + s: lambda path, s=s: write(path, make(limbs, **asleep(s)), pose(name + s) if s else None, limbs, still=bool(s)) for s in ("", "-attack") + tuple(corpses)}


def eye(k, x, y, z, r, look, white="egg_yolk", n=11, shut=None):
    """A round eye (only a biter's glow, so not these) with a dark pupil and a highlight, looking along `look`; `shut`: closed, its lid of that material."""
    d = kit.unit(np.array(look, dtype=np.float64))
    c = np.array([x, y, z], dtype=np.float64)
    turn = (0.0, math.atan2(d[0], d[2]), 0.0)
    if shut:
        k.ball(*c, r, r, r, shut, n=n, rows=6, foot=1.0)
        side = kit.unit(np.cross([0.0, 1.0, 0.0], d))
        line = [c + kit.unit(d * math.cos(0.9 * t) + side * math.sin(0.9 * t) - np.array([0.0, 0.28 * math.cos(1.4 * t), 0.0])) * r * 1.01 for t in (-1.0, -0.5, 0.0, 0.5, 1.0)]
        k.tube(line, r * 0.10, "pupil", n=5)
        return
    k.ball(*c, r, r, r, white, n=n, rows=6, foot=1.0)
    k.ball(*(c + d * r * 0.62), r * 0.52, r * 0.60, r * 0.52, "pupil", n=8, rows=5, turn=turn, foot=1.0)
    side = kit.unit(np.cross([0.0, 1.0, 0.0], d))
    k.ball(*(c + d * r * 1.03 + side * r * 0.16 + np.array([0.0, 0.22 * r, 0.0])), r * 0.15, r * 0.15, r * 0.15, "eye_white", n=5, rows=3, foot=1.0)
