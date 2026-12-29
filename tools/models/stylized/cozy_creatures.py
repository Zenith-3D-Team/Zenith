#!/usr/bin/env python3
"""Cozy's biters, spitters and worms: round shells and big eyes, put together from cozy_kit's parts.

Small, medium, big and behemoth ones are one model each, in their own colours (cozy_rig).
"""

import math

import numpy as np

import build_cozy_pack as pack
import cozy_kit as kit
import cozy_rig
from cozy_rig import RigKit

SHELL = (1.68, 0.29, 0.18, 0.25)   # the tier's first colour (over kit.PLAIN, which the shade takes off again)
STRIPE = (0.93, 2.67, 1.50, 0.25)  # mostly its second

HIDE = (0.60, 0.80)                # a worm's back: the tier's colour over a grey hide, which calms the red and the green one
RIDGE = (0.95, 0.70)               # and its lighter ridges

kit.PALETTE.update({
    "tongue": ("#D9707A", 0.60, 0.00),
    "chitin_spitter": pack.COZY_PALETTE["chitin_big"], "flesh_spitter": ("#C08E6E", 0.84, 0.00),
    "acid": ("#B9D25A", 0.55, 0.00), "flesh_worm": ("#A9A39E", 0.84, 0.00), "belly_worm": ("#EBCFA6", 0.86, 0.00),
    "horn_worm": ("#F4EDE0", 0.72, 0.00), "mouth_worm": ("#8E3F50", 0.60, 0.00),
})


def _shell(k, y, z, rx, ry, rz, tilt, n=14, rows=4, mat="chitin_big", lip="chitin_big"):
    """One plate of the back: the upper part of an egg with a turned-in lip."""
    rings = []
    for t in np.linspace(-0.10, math.pi * 0.5, rows + 1):
        rings.append([(rx * math.cos(t) * math.cos(a), ry * math.sin(t), rz * math.cos(t) * math.sin(a)) for a in np.arange(n) * math.tau / n])
    foot = np.array(rings[0])
    inner = foot * np.array([0.90, 1.0, 0.90]) - np.array([0.0, 0.045, 0.0])
    with k.at(0, y, z, rx=tilt):
        k.loft([inner, foot], lip, top=False, crease=30.0, edge_bands=(0,), foot=1.0)
        k.loft(rings, mat, top=False, crease=70.0, foot=0.80)


def _patch(k, x, y, z, rx, ry, rz, r, mat="chitin_big", n=9):
    """A flat round spot lying on an egg's surface, as an oval cap."""
    k.ball(x, y, z, rx, ry, rz, mat, n=n, rows=4, turn=r, foot=1.0)


def build_biter(limbs, asleep=False):
    k = RigKit({"chitin_big": "masks"}, SHELL)
    # body: a soft belly in two lobes under the shell
    k.ball(0, 1.02, -0.18, 0.55, 0.42, 0.66, "flesh_biter", n=14, rows=6)
    k.ball(0, 0.98, 0.52, 0.52, 0.42, 0.62, "flesh_biter", n=14, rows=6)
    k.seal()
    # four plates, each tucked under the one before it
    plates = ((1.12, -0.52, 0.60, 0.46, 0.46, 0.16), (1.13, -0.08, 0.68, 0.62, 0.52, 0.02), (1.08, 0.42, 0.63, 0.54, 0.52, -0.16), (0.98, 0.88, 0.48, 0.42, 0.42, -0.34))
    for y, z, rx, ry, rz, tilt in plates[::-1]:
        with k.paint(SHELL):
            _shell(k, y, z, rx, ry, rz, tilt)
            k.seal()
    with k.paint(STRIPE):
        # a ridge of blunt horns down the middle, and spots on the two big plates
        for y, z, r, h, tilt in ((1.53, -0.60, 0.11, 0.24, -0.15), (1.70, -0.14, 0.135, 0.30, 0.10), (1.56, 0.42, 0.12, 0.26, 0.30), (1.33, 0.94, 0.09, 0.20, 0.55)):
            k.lathe(0, y, z, [(r, 0.0), (r * 0.80, h * 0.45), (r * 0.42, h * 0.86), (0.001, h)], "chitin_big", n=8, top=False, rx=tilt, crease=70.0)
        for s in (-1, 1):
            for x, y, z, r, turn in ((0.36, 1.60, -0.16, 0.13, 0.62), (0.52, 1.36, 0.00, 0.09, 1.0), (0.33, 1.49, 0.36, 0.115, 0.62), (0.47, 1.28, 0.55, 0.075, 0.95)):
                _patch(k, s * x, y, z, r, 0.045, r * 1.15, (-0.1 if z < 0.2 else 0.25, 0.0, -s * turn))
        k.seal()
    # the head: a big round face under a brow plate
    k.ball(0, 1.00, -0.98, 0.42, 0.34, 0.40, "flesh_biter", n=14, rows=7, turn=(0.10, 0.0, 0.0))
    k.ball(0, 0.86, -1.20, 0.25, 0.13, 0.17, "flesh_leg", n=10, rows=4)
    k.ball(0, 0.90, -1.335, 0.15, 0.05, 0.045, "tongue", n=8, rows=3, foot=1.0)
    k.seal()
    with k.paint(SHELL):
        _shell(k, 1.09, -0.93, 0.46, 0.34, 0.45, 0.22, n=14, rows=3)
        k.seal()
    for s in (-1, 1):
        if asleep:
            cozy_rig.eye(k, s * 0.215, 1.09, -1.285, 0.11, (s * 0.30, 0.0, -1.0), shut="flesh_leg")
            k.ball(s * 0.222, 1.062, -1.372, 0.066, 0.014, 0.026, "biter_eyes", n=8, rows=3, turn=(0.0, s * 0.30, 0.0), foot=1.0)  # a last glimmer under the lid
        else:
            k.ball(s * 0.215, 1.09, -1.285, 0.125, 0.125, 0.09, "biter_eyes", n=11, rows=6, turn=(0.0, s * 0.30, 0.0), foot=1.0)
            k.ball(s * 0.205, 1.085, -1.352, 0.055, 0.075, 0.040, "pupil", n=8, rows=4, turn=(0.0, s * 0.30, 0.0), foot=1.0)
            k.ball(s * 0.180, 1.120, -1.385, 0.018, 0.018, 0.012, "eye_white", n=5, rows=3, foot=1.0)
        # jaws curve in from the cheeks
        k.tube([(s * 0.27, 0.90, -1.12), (s * 0.40, 0.86, -1.38), (s * 0.33, 0.84, -1.60), (s * 0.12, 0.85, -1.68)], 0.085, "biter_fangs", n=7, bend=2, r2=0.018)
        k.tube([(s * 0.10, 0.80, -1.30), (s * 0.095, 0.72, -1.37)], 0.034, "biter_fangs", n=5, r2=0.006)
        k.seal()
        with k.paint(STRIPE):
            k.box(s * 0.225, 1.185, -1.285, 0.27, 0.065, 0.13, "chitin_big", b=0.022, rx=0.20, ry=s * 0.28, rz=s * 0.30, bot=True, foot=1.0)
            k.tube([(s * 0.25, 1.32, -0.92), (s * 0.40, 1.52, -1.00), (s * 0.47, 1.66, -1.18)], 0.075, "chitin_big", n=7, bend=2, r2=0.014)
            k.seal()
    # six legs on the rig's hips and knees
    feet = ((-0.92, 0.0, -0.98), (-0.98, 0.0, -0.14), (-0.92, 0.0, 0.96), (0.92, 0.0, -0.94), (0.98, 0.0, -0.02), (0.92, 0.0, 1.06))
    for i, info in enumerate(limbs):
        hip, knee, foot = np.array(info["joint"]), np.array(info["knee"]), np.array(feet[i])
        s = 1.0 if foot[0] > 0 else -1.0
        ankle = foot + (0.0, 0.10, 0.0)
        with k.limb(i + 1, hip, knee, 0.05, 0.92):
            mid = hip * 0.5 + knee * 0.5 + (0.0, 0.05, 0.0)
            k.tube([hip, mid, knee], 0.155, "flesh_leg", n=8, bend=2, r2=0.115, caps=False)
            k.seal()
        with k.limb(i + 1, wa=0.80), k.paint(SHELL):
            p = hip * 0.45 + knee * 0.55 + (0.0, 0.085, 0.0)
            along = knee - hip
            with k.at(*p, ry=-math.atan2(along[2], along[0])), k.at(rz=math.atan2(along[1], math.hypot(along[0], along[2]))):
                k.ball(0, 0, 0, 0.22, 0.135, 0.175, "chitin_big", n=10, rows=4)
            k.seal()
        with k.limb(i + 1, wa=0.96), k.paint(STRIPE):
            k.ball(*knee, 0.135, 0.135, 0.135, "chitin_big", n=9, rows=5)
            k.seal()
        with k.limb(i + 1, knee, ankle, 0.98, 1.0):
            bow = knee * 0.45 + ankle * 0.55 + (s * 0.10, 0.0, 0.0)
            k.tube([knee, bow, ankle], 0.115, "flesh_leg", n=8, bend=2, r2=0.065, caps=False)
            k.seal()
        with k.limb(i + 1, wa=1.0):
            out = kit.unit(np.array([foot[0], 0.0, foot[2] * 0.6]))
            k.ball(*(foot + (0.0, 0.07, 0.0)), 0.10, 0.07, 0.10, "biter_claws", n=8, rows=4)
            for t in (-0.5, 0.5):
                c, q = math.cos(t), math.sin(t)
                d = np.array([out[0] * c - out[2] * q, 0.0, out[0] * q + out[2] * c])
                k.tube([foot + d * 0.05 + (0, 0.07, 0), foot + d * 0.21 + (0, 0.012, 0)], 0.048, "biter_claws", n=5, r2=0.010)
            k.seal()
    return k


SPITTER_FEET = ((-0.66, -1.22), (-0.86, -0.70), (-0.92, 0.30), (-0.88, 0.66), (-0.86, 1.02), (-0.70, 1.42),
                (0.66, -1.22), (0.86, -0.76), (0.90, -0.34), (0.94, 0.16), (0.90, 0.80), (0.74, 1.46))


def _spitter_legs(k, info):
    """Twelve stubby legs, each planted where the client's walk sets it down."""
    for i, limb in enumerate(info["limbs"]):
        x, z = SPITTER_FEET[i]
        hip, knee = np.array(limb["joint"]), np.array(limb["knee"])
        foot = cozy_rig.plant(info, i, (x, 0.07, z))
        with k.limb(i + 1, hip, knee, 0.05, 0.95):
            k.tube([hip * (0.15, 1.0, 0.92) + (0.0, 0.26, 0.0), hip, knee], 0.150, "flesh_leg", n=7, r2=0.105, caps=False)
            k.seal()
        with k.limb(i + 1, wa=1.0):
            with k.paint(SHELL):
                k.ball(*knee, 0.125, 0.125, 0.125, "chitin_spitter", n=8, rows=4)
            k.tube([knee, foot], 0.095, "flesh_leg", n=7, r2=0.060, caps=False)
            k.ball(*foot, 0.095, 0.075, 0.095, "biter_claws", n=7, rows=4)
            k.seal()


def _spitter_head(k, asleep):
    """A round face with a spout for the acid, full cheeks and eyes on top."""
    k.ball(0, 0.98, -1.28, 0.45, 0.46, 0.42, "flesh_spitter", n=14, rows=7)
    k.tube([(0, 0.90, -1.46), (0, 0.84, -1.74), (0, 0.80, -1.90)], 0.225, "flesh_leg", n=11, r2=0.165, caps=False)
    k.ring(0, 0.795, -1.915, 0.150, 0.052, "flesh_spitter", n=12, m=6, rx=math.pi * 0.5 + 0.22)
    k.ball(0, 0.80, -1.895, 0.125, 0.125, 0.035, "acid", n=10, rows=4, turn=(0.22, 0.0, 0.0), foot=1.0)
    for s in (-1, 1):
        k.ball(s * 0.33, 0.80, -1.42, 0.19, 0.17, 0.19, "acid", n=10, rows=5, foot=1.0)
        cozy_rig.eye(k, s * 0.245, 1.34, -1.46, 0.165, (s * 0.38, 0.42, -1.0), shut="flesh_spitter" if asleep else None)
        k.tube([(s * 0.30, 0.72, -1.52), (s * 0.42, 0.62, -1.76), (s * 0.27, 0.56, -1.96)], 0.070, "biter_fangs", n=6, bend=2, r2=0.014)
    k.seal()


def build_spitter(limbs, asleep=False):
    info = cozy_rig.rig("big-spitter")
    k = RigKit({"chitin_spitter": "masks"}, SHELL)
    with cozy_rig.standing(k, info), k.at(scale=0.93):  # (as long as the standard lets it be)
        for y, z, rx, ry, rz in ((0.98, -0.70, 0.56, 0.60, 0.56), (1.02, 0.05, 0.61, 0.72, 0.62), (0.86, 0.78, 0.55, 0.60, 0.56), (0.72, 1.28, 0.38, 0.42, 0.38)):
            k.ball(0, y, z, rx, ry, rz, "flesh_spitter", n=13, rows=6)
        _spitter_head(k, asleep)
        # six narrow plates over a high back, the tail one first
        plates = ((1.10, -1.02, 0.50, 0.62, 0.36, 0.42), (1.20, -0.62, 0.62, 0.88, 0.42, 0.20), (1.20, -0.14, 0.69, 0.99, 0.44, 0.03), (1.10, 0.36, 0.67, 0.92, 0.44, -0.12), (0.96, 0.84, 0.58, 0.74, 0.42, -0.28), (0.80, 1.28, 0.42, 0.52, 0.38, -0.46))
        for y, z, rx, ry, rz, tilt in plates[::-1]:
            _shell(k, y, z, rx, ry, rz, tilt, n=13, rows=4, mat="chitin_spitter", lip="chitin_spitter")
        k.seal()
        with k.paint(STRIPE):
            # a crest of swept-back quills, and a row of spots along each side
            for y, z, h, lean in ((1.68, -1.10, 0.24, 0.05), (2.00, -0.66, 0.34, 0.35), (2.13, -0.16, 0.40, 0.55), (1.97, 0.36, 0.34, 0.75), (1.65, 0.84, 0.27, 0.95), (1.27, 1.30, 0.20, 1.15)):
                k.tube([(0, y, z), (0, y + h * 0.62 * math.cos(lean), z + h * 0.62 * math.sin(lean)), (0, y + h * math.cos(lean + 0.35), z + h * math.sin(lean + 0.35) + 0.04)], 0.095, "chitin_spitter", n=6, bend=1, r2=0.016)
            for s in (-1, 1):
                for x, y, z, r, turn in ((0.44, 1.76, -0.62, 0.100, 0.72), (0.49, 1.80, -0.12, 0.120, 0.72), (0.47, 1.66, 0.38, 0.110, 0.72), (0.41, 1.40, 0.86, 0.085, 0.75)):
                    _patch(k, s * x, y, z, r, 0.045, r * 1.15, (0.0, 0.0, -s * turn), mat="chitin_spitter")
            k.seal()
    _spitter_legs(k, info)
    return k


WORM_BEND = 0.95                   # radians its head is bent forward as it attacks (factorio_material.gdshaderinc, rig_mode 4)
WORM_RINGS = ((0.00, 1.26), (0.52, 1.30), (1.02, 1.24), (1.50, 1.15), (1.96, 1.06), (2.40, 0.99), (2.82, 0.94), (3.20, 0.93))


def _arc(r, y, a, b, n):
    return [(r * math.sin(t), y, -r * math.cos(t)) for t in np.linspace(a, b, n + 1)]


def _worm_neck(k):
    """Fat rings, hide on the back and a pale belly to the front."""
    belly = 0.95
    for i, (y, r) in enumerate(WORM_RINGS[:-1]):
        y2, r2 = WORM_RINGS[i + 1]
        h = y2 - y
        prof = ((r * 0.90, max(y - 0.05, 0.0)), (r * 1.02, y + h * 0.22), (r2 * 1.03, y + h * 0.66), (r2 * 0.90, y2 + 0.04))
        k.loft([_arc(q * 0.985, v, -belly, belly, 6) for q, v in prof], "belly_worm", top=False, closed=False, crease=80.0, foot=0.82)
        k.loft([_arc(q, v, belly, math.tau - belly, 13) for q, v in prof], "flesh_worm", top=False, closed=False, crease=80.0, foot=0.82)
    k.seal()
    with k.paint(RIDGE):
        for y, r in WORM_RINGS[1:-1]:
            for t in (math.pi - 0.62, math.pi, math.pi + 0.62):
                k.ball(r * 1.01 * math.sin(t), y + 0.24, -r * 1.01 * math.cos(t), 0.15, 0.17, 0.10, "flesh_worm", n=8, rows=4, turn=(0.0, math.pi - t, 0.0), foot=1.0)
        k.seal()


def _worm_head(k, asleep):
    """A wide round mouth looking up out of a fat lip, four curling horns, and eyes on top of the lip's back: over the
    mouth when it stands, and on top of the head when the client bends it at its target, mouth first (WORM_BEND)."""
    k.lathe(0, 3.14, 0, [(0.84, 0.0), (1.02, 0.20), (1.08, 0.46), (0.99, 0.74), (0.80, 0.90)], "flesh_worm", n=18, top=False, crease=80.0)
    k.seal()
    with k.paint(RIDGE):
        k.ring(0, 4.03, 0, 0.70, 0.145, "flesh_worm", n=18, m=7)
        k.seal()
    k.lathe(0, 3.62, 0, [(0.10, 0.0), (0.40, 0.10), (0.62, 0.42)], "mouth_worm", n=14, top=True, crease=80.0, wound=False, foot=0.7)
    k.lathe(0, 3.62, 0, [(0.66, 0.44), (0.42, 0.12), (0.001, 0.03)], "mouth_worm", n=14, top=False, crease=80.0, wound=True, foot=0.7)
    for i in range(9):
        t = math.tau * (i + 0.5) / 9
        k.tube([(0.63 * math.sin(t), 4.05, -0.63 * math.cos(t)), (0.42 * math.sin(t), 4.10, -0.42 * math.cos(t))], 0.075, "horn_worm", n=5, r2=0.018)
    for s in (-1, 1):
        cozy_rig.eye(k, *(s * 0.33, 4.17, 0.73), 0.235, (s * 0.16, 0.80, -0.55), shut="belly_worm" if asleep else None)
        for t in (0.85, 1.90):
            c, q = math.cos(t), s * math.sin(t)
            k.tube([(0.92 * q, 3.72, -0.92 * c), (1.16 * q, 4.02, -1.16 * c), (0.98 * q, 4.34, -0.98 * c), (0.70 * q, 4.40, -0.70 * c)], 0.135, "horn_worm", n=8, bend=2, r2=0.022)
    k.seal()


def build_worm(mound=True):
    k = RigKit({"flesh_worm": "mask"}, HIDE)
    _worm_neck(k)
    _worm_head(k, not mound)
    if mound:
        k.lathe(0, 0, 0, [(1.62, 0.0), (1.50, 0.13), (1.32, 0.20), (1.16, 0.17)], "earth", n=18, top=False, crease=60.0)
        for i in range(11):
            t = math.tau * i / 11 + 0.2 * math.sin(i * 2.4)
            r, q = 1.44 + 0.07 * math.sin(i * 1.7), 0.115 + 0.045 * math.sin(i * 3.1)
            k.ball(r * math.sin(t), 0.09, r * math.cos(t), q * 1.2, q, q, "earth_light" if i % 3 else "stone_warm", n=7, rows=4, turn=(0.0, t, 0.0))
        k.seal()
    return k


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    out = cozy_rig.write_posed("big-biter", build_biter)
    out.update(cozy_rig.write_posed("big-spitter", build_spitter))
    out["big-worm-turret"] = lambda path: cozy_rig.write(path, build_worm())
    out["big-worm-turret-corpse"] = lambda path: cozy_rig.write(path, build_worm(False), cozy_rig.pose("big-worm-turret-corpse"), still=True)
    return out
