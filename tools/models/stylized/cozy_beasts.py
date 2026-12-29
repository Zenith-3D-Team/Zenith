#!/usr/bin/env python3
"""Cozy's big beasts: Gleba's stompers and strafers, Vulcanus' demolishers, and the fish.

A pentapod's legs are parts of their own (anim_leg_upper, anim_leg_lower), which vehicle_anim.gd swings about the
hip and the knee; both and the foot are where the shipped model has them. A demolisher is a head, a row of
segments that lie over each other like roof tiles, and a tail.
"""

import math
import os

import numpy as np

import build_cozy_pack as pack
import cozy_kit as kit
import cozy_rig
from cozy_kit import Kit, Node
from cozy_nests import cushion, lens

TIERS = {"small": 0.5625, "medium": 0.75, "big": 1.0}
SHIPPED = os.path.join(pack.REPO, "client", "assets", "models", "packs", "placeholders")

kit.PALETTE.update({
    "pod_small": ("#B4B15E", 0.82, 0.00), "pod_small_dark": ("#7F7C41", 0.84, 0.00),
    "pod_medium": ("#D09C58", 0.82, 0.00), "pod_medium_dark": ("#966A3C", 0.84, 0.00),
    "pod_big": ("#C5705F", 0.82, 0.00), "pod_big_dark": ("#8A4A45", 0.84, 0.00),
    "pod_belly": ("#EAD9B4", 0.84, 0.00), "pod_pad": ("#6B5A50", 0.86, 0.00), "pod_spot": ("#F3E6BE", 0.70, 0.00), "pod_crack": ("#4A3432", 0.90, 0.00),
    "rock_demolisher": ("#8A6A60", 0.88, 0.00), "rock_demolisher_dark": ("#5F4A48", 0.90, 0.00), "rock_demolisher_light": ("#AE8B78", 0.86, 0.00),
    "lava_demolisher": ("#FF7A2A", 0.70, 0.00), "lava_demolisher_dim": ("#8C3A24", 0.80, 0.00),
    "fish_back": ("#6E93A8", 0.45, 0.02), "fish_belly": ("#DDE3DC", 0.45, 0.02), "fish_fin": ("#D98A5A", 0.60, 0.00),
})
kit.EMISSIVE.update({"lava_demolisher": [1.0, 0.07, 0.0, 2.5], "lava_demolisher_dim": [0.21, 0.01, 0.0]})


# --- pentapods -----------------------------------------------------------------

def _legs(name):
    """[(upper's name, hip, lower's name, knee, foot)] of the shipped model, in tiles."""
    doc, blob = pack.read_glb(os.path.join(SHIPPED, name + ".glb"))
    nodes = {n.get("name"): n for n in doc["nodes"]}
    out = []
    for i in range(5):
        tail = f".{i:03d}" if i else ""
        up, low = nodes["anim_leg_upper" + tail], nodes["anim_leg_lower" + tail]
        hip, knee = np.array(up["translation"], dtype=float), np.array(low["translation"], dtype=float)
        p = np.concatenate([kit._accessor(doc, blob, q["attributes"]["POSITION"]).astype(float) for q in doc["meshes"][low["mesh"]]["primitives"]]) + knee
        on_floor = p[p[:, 1] < p[:, 1].min() + 0.06 * knee[1]]
        out.append(("anim_leg_upper" + tail, hip, "anim_leg_lower" + tail, knee, (on_floor.min(axis=0) + on_floor.max(axis=0)) * 0.5 * (1.0, 0.0, 1.0)))
    return out


def _pod_shell(k, tint, y, rx, ry, rz, folds=5):
    """The ribbed dome on a stomper's back, with a horn on every rib."""
    cushion(k, 0, y, 0, rx, ry, rz, folds, tint, turn=math.pi / 10, depth=0.075, down=0.22 * ry)
    k.ball(0, y + ry * 0.92, 0, rx * 0.30, ry * 0.17, rz * 0.30, tint + "_dark", n=14, rows=6, foot=1.0)
    for j in range(folds):
        a = math.tau * j / folds - math.pi / 10
        for lean, h in ((0.62, 0.23), (1.08, 0.30)):
            c, s = math.cos(a), math.sin(a)
            p = np.array([rx * math.sin(lean) * c, y + ry * math.cos(lean), rz * math.sin(lean) * s])
            n = kit.unit(np.array([c * math.sin(lean), 0.75 * math.cos(lean) + 0.20, s * math.sin(lean)]))
            k.tube([p - n * 0.10 * rx, p + n * h * 0.55 * rx, p + n * h * rx + (0, 0.05 * rx, 0)], 0.115 * rx, "pod_spot", n=7, bend=1, r2=0.02 * rx, caps=False)
        for t in (-0.32, 0.32):
            c, s = math.cos(a + t), math.sin(a + t)
            lens(k, (0, y, 0), (0.80 * c, 0.58, 0.80 * s), np.array([rx, ry, rz]) * 0.955, 0.10, tint + "_dark", n=9)


def build_stomper(name):
    """A tortoise on five pillars: ribbed shell, wide feet, a row of eyes under the rim."""
    tier = name.split("-")[0]
    q, tint = TIERS[tier] / TIERS["small"], "pod_" + tier
    body = Kit()
    with body.at(scale=q):
        body.ball(0, 1.42, 0, 1.48, 0.98, 1.48, "pod_belly", n=18, rows=9)
        _pod_shell(body, tint, 1.55, 1.98, 1.62, 1.98)
        for x, y, z, r in ((-0.52, 1.36, -1.42, 0.27), (0.52, 1.36, -1.42, 0.27), (0.0, 1.10, -1.44, 0.17), (-0.98, 1.22, -1.16, 0.17), (0.98, 1.22, -1.16, 0.17)):
            cozy_rig.eye(body, x, y, z, r, (x * 0.55, 0.18, -1.0))
    nodes = [Node("body", body)]
    for up, hip, low, knee, foot in _legs(name):
        a, b = Kit(), Kit()
        d, out = knee - hip, kit.unit((foot - knee) * (1.0, 0.0, 1.0))
        a.tube([-0.12 * d, 0.45 * d + (0, 0.30 * q, 0), d], 0.40 * q, tint + "_dark", n=10, bend=2, r2=0.31 * q, caps=False)
        for t in (0.35, 0.62):
            p = d * t + (0, 0.27 * q, 0)
            a.ball(*(p + (0, 0.24 * q, 0)), 0.30 * q, 0.20 * q, 0.30 * q, tint, n=9, rows=5, turn=(0, 0, 0))
        f = foot - knee
        b.ball(0, 0, 0, 0.45 * q, 0.45 * q, 0.45 * q, tint, n=11, rows=6)
        b.ball(*(np.array([0, 0.30, 0]) * q + out * 0.16 * q), 0.15 * q, 0.11 * q, 0.15 * q, "pod_spot", n=8, rows=4, foot=1.0)
        b.tube([(0, 0, 0), f * 0.55 + out * 0.22 * q, f + (0, 0.42 * q, 0)], 0.33 * q, tint + "_dark", n=10, bend=2, r2=0.27 * q, caps=False)
        for t in (0.36, 0.62):
            b.ring(*(f * t + out * 0.17 * q), 0.335 * q, 0.075 * q, tint, n=10, m=4, rx=out[2] * -0.42, rz=out[0] * 0.42)
        b.lathe(f[0], f[1], f[2], [(0.76 * q, 0.0), (0.80 * q, 0.09 * q), (0.62 * q, 0.24 * q), (0.36 * q, 0.44 * q), (0.28 * q, 0.56 * q)], "pod_pad", n=12, crease=55.0)
        for j in range(5):
            t = math.tau * j / 5 + math.atan2(out[2], out[0])
            b.ball(f[0] + 0.70 * q * math.cos(t), f[1] + 0.10 * q, f[2] + 0.70 * q * math.sin(t), 0.15 * q, 0.12 * q, 0.15 * q, "pod_spot", n=6, rows=3)
        nodes += [Node(up, a, at=hip), Node(low, b, at=knee)]
    return nodes


def build_shell(name):
    """A stomper's shell left on the ground, cracked, with something looking out of it."""
    tier = name.split("-")[0]
    q, tint = TIERS[tier] / TIERS["small"], "pod_" + tier
    k = Kit()
    with k.at(0, 0, 0.30 * q, scale=q), k.at(rx=0.06, rz=-0.05):
        _pod_shell(k, tint, 0.10, 2.0, 1.42, 1.50)
        # a hole broken into the front, and a crack running up from it
        k.ball(0.30, 0.42, -1.22, 0.46, 0.34, 0.24, "pod_crack", n=12, rows=6, turn=(0.35, -0.2, 0.0), foot=1.0)
        for s in (-1, 1):
            cozy_rig.eye(k, 0.30 + s * 0.16, 0.43, -1.42, 0.105, (0.15, 0.25, -1.0), n=9)
        on = lambda turn, lean: np.array([2.0 * math.sin(lean) * math.sin(turn), 0.10 + 1.42 * math.cos(lean), -1.50 * math.sin(lean) * math.cos(turn)]) * 0.965
        k.tube([on(0.20, 1.10), on(0.08, 0.92), on(0.34, 0.72), on(0.15, 0.50), on(0.60, 0.30)], 0.060, "pod_crack", n=5, r2=0.03)
        k.tube([on(-0.62, 1.30), on(-0.50, 1.08), on(-0.78, 0.88), on(-0.66, 0.70)], 0.050, "pod_crack", n=5, r2=0.02)
        k.tube([on(2.75, 1.25), on(2.92, 1.00), on(2.70, 0.80), on(2.95, 0.58)], 0.055, "pod_crack", n=5, r2=0.02)
        for x, z, r in ((0.72, -1.50, 0.17), (-0.22, -1.62, 0.13), (1.25, -1.28, 0.12)):
            k.box(x, 0.06, z, r * 2, r * 0.7, r * 1.4, tint, b=r * 0.22, ry=x * 2.0, rz=0.18, bot=True)
    return k


def build_strafer(name):
    """A quick one on stilts: a pear of a body, big eyes, and the spout it throws its young from."""
    tier = name.split("-")[0]
    q, tint = TIERS[tier], "pod_" + tier
    body = Kit()
    with body.at(scale=q):
        body.ball(0, 2.45, -0.15, 1.12, 0.92, 1.35, tint, n=16, rows=9)
        body.ball(0, 2.20, -0.10, 1.02, 0.80, 1.20, "pod_belly", n=14, rows=7)
        body.ball(0, 2.95, 1.05, 1.22, 1.08, 1.38, tint, n=16, rows=9, turn=(-0.35, 0, 0))
        for z, r, y in ((0.45, 1.13, 2.92), (1.05, 1.23, 3.06), (1.65, 1.12, 3.20)):
            body.ring(0, y - 0.12, z, r, 0.115, tint + "_dark", n=18, m=5, rx=math.pi * 0.5 - 0.35)
        body.tube([(0, 3.55, 1.55), (0, 3.95, 2.15), (0, 4.02, 2.62)], 0.42, tint + "_dark", n=10, bend=1, r2=0.30, caps=False)
        body.ring(0, 4.03, 2.66, 0.29, 0.10, "pod_spot", n=12, m=6, rx=math.pi * 0.5 - 0.15)
        body.ball(0, 4.02, 2.62, 0.25, 0.25, 0.07, "pod_crack", n=10, rows=4, foot=1.0)
        for x, y, z, r in ((-0.50, 2.92, -1.12, 0.33), (0.50, 2.92, -1.12, 0.33), (0.0, 3.18, -0.88, 0.20)):
            cozy_rig.eye(body, x, y, z, r, (x * 0.7, 0.35, -1.0))
        for s in (-1, 1):
            body.tube([(s * 0.30, 2.22, -1.30), (s * 0.46, 2.00, -1.75), (s * 0.20, 1.80, -2.05)], 0.13, "pod_spot", n=7, bend=2, r2=0.025)
            for z, y, r in ((0.55, 3.50, 0.16), (1.15, 3.82, 0.19), (0.0, 3.12, 0.13)):
                body.ball(s * 0.62, y, z, r, r * 0.5, r, "pod_spot", n=8, rows=4, turn=(0, 0, -s * 0.55), foot=1.0)
    nodes = [Node("body", body)]
    for up, hip, low, knee, foot in _legs(name):
        a, b = Kit(), Kit()
        d, f = knee - hip, foot - knee
        a.tube([-0.10 * d, 0.5 * d + (0, 0.16 * q, 0), d], 0.25 * q, tint + "_dark", n=9, bend=1, r2=0.17 * q, caps=False)
        a.ball(*(d * 0.30 + (0, 0.22 * q, 0)), 0.24 * q, 0.17 * q, 0.24 * q, tint, n=9, rows=5)
        b.ball(0, 0, 0, 0.34 * q, 0.34 * q, 0.34 * q, tint, n=11, rows=7)
        b.tube([(0, 0, 0), f * 0.42 + (0, 0.35 * q, 0), f * 0.86 + (0, 0.05 * q, 0)], 0.19 * q, tint + "_dark", n=8, bend=2, r2=0.11 * q, caps=False)
        b.tube([f * 0.80 + (0, 0.09 * q, 0), f + (0, 0.01, 0)], 0.135 * q, "pod_spot", n=7, r2=0.03 * q, caps=False)
        b.ring(*(f * 0.82 + (0, 0.075 * q, 0)), 0.125 * q, 0.05 * q, tint, n=9, m=5)
        nodes += [Node(up, a, at=hip), Node(low, b, at=knee)]
    return nodes


# --- demolishers ---------------------------------------------------------------

def _arch(z, wide, high, bow, n, sag=0.0):
    """A half-hoop across the back at `z`, its crown `bow` further back."""
    a = np.linspace(-math.pi * 0.5, math.pi * 0.5, n + 1)
    c = np.cos(a)
    return np.stack([wide * np.sin(a), np.maximum(high * np.power(c, 0.82) - sag, 0.0), z + bow * c], axis=1)


def _plate(k, mat, stations, thick, n=16, lip="rock_demolisher_light"):
    """One roof tile of the back: arches from front to back, then a lip turned in under the rear edge."""
    rings = [_arch(*s, n) for s in stations]
    z, wide, high, bow = stations[-1]
    k.loft(rings, mat, top=False, closed=False, crease=55.0, foot=0.80)
    edge = [rings[-1], _arch(z + 0.10, wide - thick * 0.35, high - thick * 0.35, bow, n), _arch(z - 0.02, wide - thick, high - thick, bow, n), _arch(z - 0.9, wide - thick * 1.2, high - thick * 1.3, bow, n)]
    k.loft(edge, lip, top=False, closed=False, crease=40.0, foot=0.80, wound=True)
    _wall(k, edge[-1], 1.0)


def _wall(k, arch, way, mat="rock_demolisher_dark"):
    """Closes an arch down to the ground, facing the back (`way` 1) or the front (-1)."""
    mid = np.array([0.0, 0.0, arch[:, 2].min()])
    k.flat([(mid, a, b) if way < 0 else (mid, b, a) for a, b in zip(arch[:-1], arch[1:])], mat, 0.62)


def _spike(k, x, y, z, r, h, back, side, mat="rock_demolisher_light"):
    k.tube([(x, y - 0.25 * h, z - back * 0.2), (x + side * 0.4, y + 0.55 * h, z + back * 0.45), (x + side, y + h, z + back)], r, mat, n=8, bend=1, r2=r * 0.14, caps=False)


def build_segment():
    k = Kit()
    _plate(k, "rock_demolisher", [(-3.30, 3.10, 1.55, 0.0), (-2.55, 3.80, 2.35, 0.10), (-1.60, 4.20, 3.20, 0.25), (-0.85, 4.38, 3.95, 0.45)], 0.42)
    _wall(k, _arch(-3.30, 3.10, 1.55, 0.0, 16), -1.0)
    k.loft([_arch(z, w, h, b, 16) for z, w, h, b in ((-1.25, 3.95, 3.30, 0.45), (-0.10, 4.05, 3.72, 0.55))], "lava_demolisher", top=False, closed=False, crease=80.0)
    _plate(k, "rock_demolisher", [(-0.45, 4.02, 3.50, 0.55), (0.10, 4.36, 4.25, 0.80), (0.70, 4.42, 4.95, 1.30), (1.10, 4.25, 5.45, 2.00), (1.30, 4.00, 5.65, 2.45)], 0.50)
    for a, h in ((0.0, 1.0), (-0.62, 0.82), (0.62, 0.82), (-1.12, 0.6), (1.12, 0.6)):
        c, s = math.cos(a), math.sin(a)
        _spike(k, 4.30 * s, 5.10 * c ** 0.82, 0.55 + 1.35 * c, 0.42 * h, 0.95 * h, 0.75, 0.35 * s)
        _spike(k, 4.05 * s, 3.05 * c ** 0.82, -1.80 + 0.22 * c, 0.27 * h, 0.55 * h, 0.40, 0.2 * s, "rock_demolisher_dark")
    for s in (-1, 1):  # flank stones along the ground
        for z, r in ((-1.9, 0.50), (-0.7, 0.62), (0.5, 0.58)):
            k.ball(s * 4.10, 0.42, z, r * 0.62, min(r, 0.50), r, "rock_demolisher_dark", n=9, rows=6)
    return k


def build_head():
    k = Kit()
    _plate(k, "rock_demolisher", [(-0.60, 3.75, 4.10, 0.0), (0.40, 3.92, 4.70, 0.25), (1.20, 3.60, 5.00, 0.85), (1.75, 3.00, 5.05, 1.60)], 0.50)
    skull = [(-3.95, 1.55, 1.35, -0.15), (-3.55, 2.25, 2.10, -0.20), (-2.70, 3.05, 2.95, -0.10), (-1.60, 3.50, 3.70, 0.0), (-0.40, 3.62, 4.05, 0.0)]
    k.loft([_arch(*s, 18) for s in skull], "rock_demolisher_dark", top=False, closed=False, crease=60.0, foot=0.80)
    _wall(k, _arch(*skull[0], 18), -1.0)
    k.ball(0, 0.62, -3.45, 1.75, 0.60, 0.72, "rock_demolisher_light", n=14, rows=6)                       # the lower jaw
    k.ball(0, 1.02, -3.72, 1.55, 0.26, 0.50, "pod_crack", n=14, rows=5, foot=1.0)                          # and the gap above it
    for i in range(7):
        a = (i - 3) / 3.0 * 1.05
        x, z = 1.52 * math.sin(a), -3.58 - 0.52 * math.cos(a)
        k.tube([(x, 1.42, z + 0.05), (x * 1.02, 0.92, z - 0.02)], 0.17, "eggshell", n=6, r2=0.03)
    for s in (-1, 1):
        cozy_rig.eye(k, s * 1.55, 2.62, -2.92, 0.52, (s * 0.45, 0.20, -1.0), n=14)
        k.ball(s * 1.50, 2.92, -2.62, 0.78, 0.30, 0.62, "rock_demolisher_light", n=12, rows=6, turn=(0.42, s * 0.30, -s * 0.30))      # a heavy brow
        k.tube([(s * 2.75, 1.30, -2.20), (s * 3.55, 1.25, -3.05), (s * 3.10, 1.05, -3.95), (s * 2.05, 0.95, -4.35)], 0.50, "eggshell", n=9, bend=2, r2=0.07, caps=False)   # jaws
        k.ball(s * 0.42, 1.92, -3.86, 0.17, 0.12, 0.10, "pod_crack", n=8, rows=4, foot=1.0)
        _spike(k, s * 2.35, 4.05, 0.30, 0.42, 1.0, 0.9, s * 0.45)
        _spike(k, s * 3.40, 2.55, 0.10, 0.36, 0.8, 0.7, s * 0.50)
        _spike(k, s * 1.25, 3.55, -1.45, 0.28, 0.6, 0.5, s * 0.15)
    _spike(k, 0, 4.85, 0.75, 0.50, 1.15, 1.1, 0.0)
    _spike(k, 0, 3.95, -1.10, 0.34, 0.75, 0.6, 0.0)
    return k


def build_tail():
    k = Kit()
    _plate(k, "rock_demolisher", [(-2.60, 3.10, 1.60, 0.0), (-1.80, 3.80, 2.70, 0.15), (-0.80, 4.05, 3.90, 0.45), (0.05, 4.00, 4.60, 1.05)], 0.46)
    k.loft([_arch(z, w, h, b, 16) for z, w, h, b in ((-0.30, 3.60, 3.85, 1.0), (0.75, 3.62, 4.00, 1.0))], "lava_demolisher", top=False, closed=False, crease=80.0)
    _plate(k, "rock_demolisher", [(0.30, 3.60, 3.80, 1.0), (1.10, 3.70, 4.15, 1.05), (1.85, 3.45, 3.95, 1.35)], 0.42)
    k.loft([_arch(z, w, h, b, 14) for z, w, h, b in ((1.70, 3.05, 3.15, 1.0), (2.60, 2.90, 3.05, 1.0))], "lava_demolisher_dim", top=False, closed=False, crease=80.0)
    _plate(k, "rock_demolisher", [(2.15, 3.00, 2.95, 1.0), (2.85, 2.95, 3.00, 1.05), (3.45, 2.60, 2.65, 1.15)], 0.38, n=14)
    k.loft([_arch(z, w, h, b, 12) for z, w, h, b in ((3.25, 2.30, 2.05, 0.8), (4.10, 2.05, 1.85, 0.8))], "lava_demolisher_dim", top=False, closed=False, crease=80.0)
    _plate(k, "rock_demolisher", [(3.70, 2.15, 1.85, 0.8), (4.40, 1.95, 1.75, 0.8), (4.85, 1.55, 1.35, 0.65)], 0.30, n=12)
    k.tube([(0, 0.55, 5.0), (0, 0.62, 5.6), (0, 0.42, 6.15)], 0.70, "rock_demolisher_light", n=10, bend=1, r2=0.12, caps=False)
    for z, y, h in ((0.55, 4.55, 1.0), (2.45, 4.05, 0.8), (4.00, 2.85, 0.62)):
        _spike(k, 0, y, z, 0.42 * h, 1.0 * h, 0.8 * h, 0.0)
        for s in (-1, 1):
            _spike(k, s * 2.05 * h, y * 0.84, z - 0.25, 0.34 * h, 0.75 * h, 0.7 * h, s * 0.3)
    return k


def build_fish():
    """A little silver fish, just under the water."""
    k, tail = Kit(), Kit()
    k.ball(0, -0.200, -0.02, 0.070, 0.042, 0.205, "fish_belly", n=9, rows=5, foot=1.0)
    k.ball(0, -0.190, -0.01, 0.062, 0.040, 0.195, "fish_back", n=9, rows=4, foot=1.0)
    for s in (-1, 1):
        k.ball(s * 0.092, -0.202, -0.005, 0.052, 0.008, 0.028, "fish_fin", n=8, rows=3, turn=(0, -s * 0.55, 0), foot=1.0)
        k.ball(s * 0.045, -0.178, -0.140, 0.019, 0.017, 0.019, "eye_white", n=6, rows=3, foot=1.0)
        k.ball(s * 0.050, -0.168, -0.146, 0.010, 0.010, 0.010, "pupil", n=5, rows=3, foot=1.0)
    k.ball(0, -0.156, 0.01, 0.010, 0.016, 0.060, "fish_fin", n=6, rows=3, foot=1.0)
    for s in (-1, 1):
        tail.ball(s * 0.030, 0.0, 0.045, 0.022, 0.008, 0.055, "fish_fin", n=8, rows=3, turn=(0, s * 0.55, 0), foot=1.0)
    return [Node("body", k), Node("anim_tail_fish", tail, at=(0, -0.2, 0.2))]


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    out = {"demolisher-head": build_head, "demolisher-segment": build_segment, "demolisher-tail": build_tail, "fish": build_fish}
    for tier in TIERS:
        for kind, make in (("stomper-pentapod", build_stomper), ("stomper-shell", build_shell), ("strafer-pentapod", build_strafer)):
            out[f"{tier}-{kind}"] = lambda n=f"{tier}-{kind}", make=make: make(n)
    return {name: lambda path, make=make: kit.save(path, make()) for name, make in out.items()}
