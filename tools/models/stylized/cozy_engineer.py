#!/usr/bin/env python3
"""Cozy's engineer: a round-headed tinkerer in an orange suit, in three armours, plus the mech armour.

character_pose.gd moves the bones of client/data/creature_rigs.json; each part here hangs on one of them
(`on`), with a ball at every joint so nothing opens up when it bends. North (-Z) is where the face looks.
"""

import io
import math
import os
from contextlib import contextmanager

import numpy as np
from PIL import Image

import build_cozy_pack as pack
import cozy_kit as kit
import cozy_rig
from cozy_rig import RigKit

ROOT, SPINE, HEAD, ARM_R, FORE_R, ARM_L, FORE_L, THIGH_R, SHIN_R, THIGH_L, SHIN_L = range(11)

kit.PALETTE.update({
    "skin": ("#F0BE94", 0.72, 0.00), "blush": ("#E59A7C", 0.76, 0.00), "leather": ("#8A5E40", 0.84, 0.00), "leather_dark": ("#5E4232", 0.86, 0.00),
    "suit_dark": ("#B85A31", 0.84, 0.00), "strap": ("#F2E3C4", 0.84, 0.00), "canvas": ("#C9AE7C", 0.90, 0.00), "goggle": ("#9AD4E8", 0.25, 0.00),
    "armour_steel": ("#8FA3B8", 0.70, 0.08), "armour_steel_dark": ("#5F7288", 0.74, 0.08), "armour_power": ("#E6EDF2", 0.62, 0.05), "armour_blue": ("#5B9BD0", 0.66, 0.05),
})


@contextmanager
def on(k, bone):
    with k.limb(17 * bone, wa=1.0):  # bone + 16 * bone: the part follows this bone alone
        yield k


def _limb(k, bone, a, b, r, r2, mat, n=9):
    """A sleeve or trouser leg from joint `a` to joint `b`."""
    with on(k, bone):
        k.ball(*a, r * 1.02, r * 1.02, r * 1.02, mat, n=n, rows=6)
        k.tube([a, b], r, mat, n=n, r2=r2, caps=False)
        k.seal()


class Look:
    """What an armour changes: the colours of its cloth and plates, and how much of it there is."""

    def __init__(self, cloth="paint_character", helmet="paint_character", plate=None, trim="brass", legs="suit_dark", glow=None, caps=None):
        self.cloth, self.helmet, self.plate, self.trim, self.legs, self.glow, self.caps = cloth, helmet, plate, trim, legs, glow, caps


LOOKS = {
    "character": Look(),
    "character-gun": Look(),
    "character-armor-2": Look(helmet="armour_steel", plate="armour_steel", trim="brass", legs="armour_steel_dark", caps="sky_glow"),
    "character-armor-3": Look(cloth="armour_blue", helmet="armour_power", plate="armour_power", trim="brass", legs="armour_steel_dark", glow="sky_glow"),
}


def _leg(k, look, thigh, shin, s, spread=0.0, soles=False):
    hip, knee, heel = np.array([s * 0.135, 0.82, 0.0]), np.array([s * (0.15 + spread), 0.47, -0.02]), np.array([s * (0.135 + spread * 1.6), 0.12, -0.03])
    _limb(k, thigh, hip, knee, 0.115, 0.095, look.legs)
    _limb(k, shin, knee, heel, 0.095, 0.078, look.legs)
    x, z = heel[0], heel[2]
    with on(k, shin):
        k.cyl(x, 0.10, z, 0.108, 0.13, "leather", r2=0.112, b=0.02, n=10)
        k.slab(x, 0.022, z - 0.045, 0.185, 0.115, 0.29, "leather", r=0.085, b=0.045, segs=2)
        k.slab(x, 0.0, z - 0.045, 0.205, 0.035, 0.31, "leather_dark", r=0.095, b=0.010, segs=2, bot=soles)
        k.ring(x, 0.225, z, 0.112, 0.020, "strap", n=10, m=5)
        if look.plate:
            k.slab(x, 0.25, z - 0.075, 0.135, 0.20, 0.060, look.plate, r=0.028, b=0.018, segs=1, rx=0.05)
            k.ball(*(knee + (0, 0.01, -0.070)), 0.070, 0.075, 0.050, look.trim, n=9, rows=5)
        else:
            k.ball(*(knee + (0, 0.0, -0.062)), 0.062, 0.068, 0.045, "leather", n=8, rows=4)
        k.seal()
    if look.plate:
        with on(k, thigh):
            k.slab(hip[0] + s * 0.045, 0.55, -0.035, 0.115, 0.21, 0.175, look.plate, r=0.045, b=0.02, segs=1, taper=(1.05, 0.95))
            k.seal()


def _hand(k, bone, at, s):
    with on(k, bone):
        k.ball(*at, 0.075, 0.085, 0.080, "leather", n=9, rows=5)
        k.ball(at[0] - s * 0.050, at[1] + 0.010, at[2] - 0.055, 0.030, 0.042, 0.032, "leather", n=6, rows=4)
        k.seal()


def _arm(k, look, upper, fore, s, elbow, hand):
    shoulder = np.array([s * 0.235, 1.33, 0.05])
    elbow, hand = np.array(elbow), np.array(hand)
    _limb(k, upper, shoulder, elbow, 0.098, 0.082, look.cloth)
    _limb(k, fore, elbow, elbow * 0.22 + hand * 0.78, 0.083, 0.070, look.cloth)
    d = kit.unit(hand - elbow)
    with on(k, fore):
        w = elbow * 0.35 + hand * 0.65
        k.tube([w - d * 0.02, w + d * 0.075], 0.092, "leather", n=10)
        if look.plate:
            k.tube([elbow + d * 0.05, elbow + d * 0.16], 0.100, look.plate, n=9)
        k.seal()
    _hand(k, fore, hand, s)
    if look.plate:
        with on(k, upper):
            k.ball(s * 0.265, 1.365, 0.045, 0.135, 0.105, 0.145, look.plate, n=11, rows=6, turn=(0, 0, -s * 0.35))
            k.ring(s * 0.280, 1.315, 0.045, 0.118, 0.018, look.trim, n=11, m=5, rz=-s * 0.35)
            k.seal()


def _torso(k, look):
    with on(k, ROOT):
        k.ball(0, 0.86, 0.0, 0.205, 0.125, 0.165, look.legs, n=12, rows=6)
        k.lathe(0, 0.895, 0.0, [(0.205, 0.0), (0.216, 0.02), (0.216, 0.065), (0.205, 0.085)], "leather", n=14, top=False)
        k.slab(0, 0.895, -0.205, 0.105, 0.085, 0.035, "brass", r=0.02, b=0.012, segs=1)
        for x, z, turn in ((0.185, -0.105, 0.95), (-0.185, -0.105, -0.95), (0.20, 0.09, 2.0)):
            k.slab(x, 0.825, z, 0.095, 0.105, 0.060, "leather", r=0.018, b=0.015, segs=1, ry=-turn)
            k.ball(x * 1.13, 0.885, z * 1.13, 0.014, 0.014, 0.014, "brass", n=5, rows=3)
        k.seal()
    with on(k, SPINE):
        k.lathe(0, 0.95, 0.012, [(0.195, 0.0), (0.226, 0.10), (0.248, 0.26), (0.225, 0.38), (0.150, 0.46), (0.085, 0.49)], look.cloth, n=16, crease=80.0)
        k.ring(0, 1.418, 0.0, 0.105, 0.042, "strap", n=13, m=6)                              # a scarf round the neck
        if look.plate:
            k.slab(0, 1.115, -0.190, 0.330, 0.245, 0.125, look.plate, r=0.055, b=0.035, segs=2, taper=(0.86, 0.80), rx=-0.10)
            k.box(0, 1.045, -0.215, 0.20, 0.028, 0.030, look.trim, b=0.008, bot=True)
            if look.glow:
                k.ring(0, 1.215, -0.250, 0.058, 0.018, look.trim, n=12, m=5, rx=math.pi * 0.5)
                k.ball(0, 1.215, -0.250, 0.050, 0.050, 0.022, look.glow, n=10, rows=4, foot=1.0)
            else:
                k.slab(0, 1.185, -0.262, 0.105, 0.075, 0.022, look.trim, r=0.02, b=0.008, segs=1)
        else:
            for s in (-1, 1):                                                                 # braces and a chest pocket
                k.tube([(s * 0.105, 0.975, -0.198), (s * 0.120, 1.16, -0.243), (s * 0.115, 1.31, -0.205), (s * 0.105, 1.41, -0.075)], 0.026, "strap", n=6, bend=1)
            k.slab(0.0, 1.10, -0.242, 0.120, 0.105, 0.030, "suit_dark", r=0.02, b=0.010, segs=1, rx=-0.06)
            k.ball(0.0, 1.180, -0.262, 0.013, 0.013, 0.010, "brass", n=6, rows=3)
        _pack(k, look)
        k.seal()


def _pack(k, look):
    """The backpack: a canvas bag, two brass bottles and a rolled blanket."""
    bag = look.plate or "canvas"
    k.slab(0, 1.00, 0.275, 0.310, 0.340, 0.165, bag, r=0.055, b=0.035, segs=2)
    k.slab(0, 1.215, 0.295, 0.330, 0.140, 0.180, "leather" if not look.plate else look.trim, r=0.055, b=0.035, segs=2)
    for s in (-1, 1):
        k.box(s * 0.085, 1.10, 0.385, 0.030, 0.150, 0.016, "leather_dark", b=0.004, bot=True)
        k.cyl(s * 0.205, 1.015, 0.285, 0.052, 0.235, "copper_soft" if not look.glow else "armour_steel", b=0.022, n=10, bot=True)
        k.cyl(s * 0.205, 1.245, 0.285, 0.020, 0.035, "iron", b=0.006, n=7)
        if look.caps:  # the bottles' lit lids
            k.dome(s * 0.205, 1.235, 0.285, 0.050, 0.055, look.caps, n=10, rows=3, foot=1.0)
        if look.glow:
            k.ring(s * 0.205, 1.135, 0.285, 0.050, 0.013, look.glow, n=10, m=4)
    if not look.glow:
        k.tube([(-0.185, 1.415, 0.285), (0.185, 1.415, 0.285)], 0.066, "strap" if not look.plate else "canvas", n=10)
        for s in (-1, 1):
            k.ring(s * 0.105, 1.415, 0.285, 0.068, 0.012, "leather_dark", n=10, m=4, rz=math.pi * 0.5)


def _face(k, look, asleep):
    y = 1.635
    k.ball(0, y, -0.005, 0.178, 0.170, 0.172, "skin", n=16, rows=9, foot=1.0)
    k.ball(0, y - 0.030, -0.180, 0.026, 0.024, 0.026, "blush", n=8, rows=4, foot=1.0)
    for s in (-1, 1):
        if asleep:
            k.tube([(s * 0.092, y + 0.004, -0.155), (s * 0.066, y - 0.006, -0.167), (s * 0.040, y + 0.004, -0.173)], 0.007, "pupil", n=4)
        else:
            k.ball(s * 0.064, y + 0.008, -0.160, 0.021, 0.029, 0.013, "pupil", n=8, rows=5, turn=(0, -s * 0.35, 0), foot=1.0)
            k.ball(s * 0.058, y + 0.020, -0.172, 0.007, 0.008, 0.004, "eye_white", n=5, rows=3, foot=1.0)
        k.ball(s * 0.108, y - 0.045, -0.132, 0.026, 0.017, 0.012, "blush", n=7, rows=3, turn=(0, -s * 0.70, 0), foot=1.0)
        k.ball(s * 0.176, y - 0.012, 0.0, 0.026, 0.042, 0.034, "skin", n=7, rows=4, foot=1.0)
    k.tube([(-0.042, y - 0.080, -0.150), (0.0, y - 0.092, -0.155), (0.042, y - 0.080, -0.150)], 0.008, "pupil", n=4, bend=2)


def _head(k, look, asleep=False):
    """A face under a round helmet, the goggles pushed up; power armour has a glowing visor instead."""
    with on(k, HEAD):
        k.cyl(0, 1.44, 0.0, 0.080, 0.09, "skin", b=0.0, n=9, top=False)
        _face(k, look, asleep)
        with k.at(0, 1.722, 0.016, rx=0.20):
            shell = [(0.196 * math.cos(t), 0.186 * math.sin(t)) for t in np.linspace(0.0, math.pi * 0.5, 6)]
            k.lathe(0, 0, 0, shell, look.helmet, n=18, crease=80.0)
            k.lathe(0, -0.022, 0, [(0.170, 0.0), (0.212, 0.0), (0.222, 0.014), (0.212, 0.030), (0.195, 0.034)], look.trim if look.plate else "suit_dark", n=18, top=False, crease=60.0, wound=True)
            k.slab(0, -0.012, -0.212, 0.190, 0.018, 0.070, look.trim if look.plate else "suit_dark", r=0.04, b=0.008, segs=2)
            k.tube([(0, 0.10, -0.178), (0, 0.188, -0.06), (0, 0.186, 0.07), (0, 0.10, 0.176)], 0.030, look.trim if look.plate else "strap", n=6, bend=2)
            if look.glow:
                k.slab(0, 0.020, -0.196, 0.215, 0.062, 0.050, look.glow, r=0.022, b=0.014, segs=2, rx=-0.22)
                for s in (-1, 1):
                    k.ball(s * 0.200, 0.045, 0.0, 0.030, 0.052, 0.052, look.trim, n=9, rows=5)
            else:
                for s in (-1, 1):
                    k.cyl(s * 0.062, 0.070, -0.178, 0.054, 0.045, "brass", b=0.010, n=12, rx=-math.pi * 0.5 + 0.32)
                    k.ball(s * 0.062, 0.084, -0.219, 0.041, 0.041, 0.014, "goggle" if asleep else "sky_glow", n=10, rows=4, turn=(0.32, 0, 0), foot=1.0)
                k.tube([(-0.112, 0.070, -0.165), (-0.196, 0.062, 0.0), (-0.12, 0.060, 0.158), (0.12, 0.060, 0.158), (0.196, 0.062, 0.0), (0.112, 0.070, -0.165)], 0.018, "leather_dark", n=5, bend=2)
            k.ball(0, 0.150, -0.150, 0.026, 0.026, 0.026, "goggle" if asleep else "lamp_warm", n=8, rows=5, foot=1.0)
        k.seal()


def _gun(k):
    """The submachine gun, held out in front."""
    with on(k, FORE_R):
        k.slab(0, 1.125, -0.44, 0.075, 0.095, 0.36, "ink", r=0.025, b=0.018, segs=1)
        k.cyl(0, 1.182, -0.61, 0.030, 0.23, "iron", b=0.006, n=9, rx=-math.pi * 0.5)
        k.cyl(0, 1.182, -0.79, 0.038, 0.06, "ink", b=0.008, n=9, rx=-math.pi * 0.5)
        k.box(0, 1.00, -0.50, 0.050, 0.150, 0.075, "brass", b=0.012, rx=0.16, bot=True)
        k.slab(0, 1.105, -0.235, 0.060, 0.085, 0.13, "plank_dark", r=0.02, b=0.015, segs=1)
        k.box(0, 1.232, -0.42, 0.020, 0.028, 0.10, "iron", b=0.006)
        k.seal()


def build(name, asleep=False):
    look = LOOKS[name]
    k = RigKit()
    _torso(k, look)
    _head(k, look, asleep)
    _leg(k, look, THIGH_R, SHIN_R, 1, 0.05 if asleep else 0.0, asleep)
    _leg(k, look, THIGH_L, SHIN_L, -1, 0.05 if asleep else 0.0, asleep)
    if name == "character-gun":
        _arm(k, look, ARM_R, FORE_R, 1, (0.285, 1.10, -0.10), (0.045, 1.125, -0.30))
        _arm(k, look, ARM_L, FORE_L, -1, (-0.270, 1.11, -0.18), (-0.030, 1.105, -0.52))
        _gun(k)
    elif asleep:
        _arm(k, look, ARM_R, FORE_R, 1, (0.44, 1.18, 0.02), (0.52, 1.46, -0.04))
        _arm(k, look, ARM_L, FORE_L, -1, (-0.42, 1.12, 0.02), (-0.50, 0.84, -0.04))
    else:
        _arm(k, look, ARM_R, FORE_R, 1, (0.26, 1.07, 0.07), (0.265, 0.775, -0.03))
        _arm(k, look, ARM_L, FORE_L, -1, (-0.27, 1.07, 0.07), (-0.275, 0.775, -0.05))
    return k


def write_corpse(path):
    """The engineer asleep on their front, the backpack on top."""
    up, flat = build("character", asleep=True), RigKit()
    with flat.at(0, 0.18, 0.84, rx=-math.pi * 0.5, scale=0.91):
        flat.take(up)
    flat.seal()
    return cozy_rig.write(path, flat, still=True)


# --- the mech armour --------------------------------------------------------------
# Its paint is a picture, because the client reads the player's colour through the picture's alpha
# (factorio_material.gdshaderinc, rig_mode 3): one row a colour, from its shadow to its full light.

MECH = ("mech_paint", "mech_paint_dark", "ink", "iron", "iron_light", "brass", "goggle", "leather", "slate_dark", "strap")
kit.PALETTE.update({"mech_paint": ("#F4F0E8", 0.60, 0.05), "mech_paint_dark": ("#C2BDB4", 0.62, 0.05)})
LEVELS, ROW = 64, 8


def _mech_picture():
    rows = np.zeros((len(MECH) * ROW, LEVELS, 4), dtype=np.uint8)
    light = np.linspace(0.30, 1.0, LEVELS)[:, None]
    for i, mat in enumerate(MECH):
        lin = np.minimum(np.array(pack.hex_to_linear(kit.PALETTE[mat][0])) / kit.PLAIN, 1.0) * light
        srgb = np.where(lin <= 0.0031308, lin * 12.92, 1.055 * np.power(lin, 1 / 2.4) - 0.055)
        rows[i * ROW:(i + 1) * ROW, :, :3] = np.round(srgb * 255.0)
        rows[i * ROW:(i + 1) * ROW, :, 3] = 255 if mat.startswith("mech_paint") else 0
    out = io.BytesIO()
    Image.fromarray(rows, "RGBA").save(out, "PNG", optimize=True)
    return out.getvalue()


def _mech_body(k):
    with on(k, ROOT):
        k.ball(0, 1.32, 0.02, 0.30, 0.17, 0.22, "slate_dark", n=14, rows=6)
        k.lathe(0, 1.36, 0.03, [(0.27, 0.0), (0.30, 0.03), (0.30, 0.09), (0.26, 0.12)], "iron", n=16, top=False)
        k.slab(0, 1.20, -0.20, 0.20, 0.20, 0.07, "mech_paint", r=0.05, b=0.02, segs=2, taper=(1.25, 1.0))
        k.seal()
    with on(k, SPINE):
        k.lathe(0, 1.46, 0.08, [(0.24, 0.0), (0.37, 0.16), (0.45, 0.42), (0.44, 0.66), (0.36, 0.88), (0.20, 1.02), (0.001, 1.06)], "mech_paint", n=22, crease=80.0)
        k.ring(0, 1.70, 0.08, 0.405, 0.028, "mech_paint_dark", n=22, m=5)
        k.slab(0, 1.58, -0.300, 0.30, 0.22, 0.10, "ink", r=0.04, b=0.02, segs=2, rx=0.20)
        for i in range(4):
            k.box(0, 1.610 + 0.045 * i, -0.352 - 0.010 * i, 0.23, 0.018, 0.02, "iron_light", b=0.005, bot=True)
        for s in (-1, 1):  # goggle eyes
            k.cyl(s * 0.165, 2.10, -0.265, 0.140, 0.115, "brass", b=0.02, n=16, rx=-math.pi * 0.5)
            k.ball(s * 0.165, 2.10, -0.375, 0.112, 0.112, 0.035, "goggle", n=14, rows=5, foot=1.0)
            k.ball(s * 0.165 - 0.035, 2.145, -0.402, 0.026, 0.026, 0.012, "strap", n=7, rows=3, foot=1.0)
            k.slab(s * 0.165, 2.250, -0.300, 0.30, 0.035, 0.16, "mech_paint_dark", r=0.05, b=0.012, segs=2, rx=0.12)
            for y in (1.62, 1.98):
                k.bolt(s * 0.36, -0.13, r=0.028, mat="iron_light", y=y)
            # shoulder yoke, exhausts and boosters
            k.ball(s * 0.400, 2.09, 0.34, 0.125, 0.135, 0.135, "iron", n=12, rows=6)
            k.cyl(s * 0.17, 1.72, 0.60, 0.115, 0.46, "mech_paint", b=0.04, n=14, bot=True)
            k.ring(s * 0.17, 1.95, 0.60, 0.117, 0.018, "brass", n=14, m=5)
            k.lathe(s * 0.17, 1.55, 0.60, [(0.120, 0.0), (0.075, 0.17)], "ink", n=12, top=False)
            k.tube([(s * 0.13, 2.30, 0.46), (s * 0.13, 2.62, 0.52), (s * 0.13, 2.72, 0.62)], 0.045, "iron", n=8, bend=1)
        k.slab(0, 1.66, 0.45, 0.42, 0.62, 0.22, "slate_dark", r=0.06, b=0.04, segs=2)
        k.slab(0, 1.85, 0.545, 0.14, 0.24, 0.10, "iron_light", r=0.03, b=0.02, segs=1)
        k.seal()
    with on(k, HEAD):
        k.cyl(0, 2.50, 0.09, 0.16, 0.06, "brass", b=0.015, n=16)
        k.dome(0, 2.555, 0.09, 0.145, 0.11, "goggle", n=16, rows=4)
        k.tube([(-0.11, 2.52, 0.20), (-0.11, 2.78, 0.22)], 0.010, "ink", n=5)
        k.ball(-0.11, 2.79, 0.22, 0.022, 0.022, 0.022, "brass", n=7, rows=4)
        k.seal()


def _mech_leg(k, thigh, shin, s, knee, foot):
    hip = np.array([s * 0.30, 1.333, 0.06])
    _limb(k, thigh, hip, knee, 0.120, 0.105, "slate_dark", n=10)
    with on(k, thigh):
        m = hip * 0.5 + knee * 0.5
        k.slab(m[0] + s * 0.055, m[1] - 0.16, m[2] - 0.02, 0.17, 0.34, 0.25, "mech_paint", r=0.06, b=0.03, segs=2, rx=0.22)
        k.seal()
    _limb(k, shin, knee, foot, 0.110, 0.085, "slate_dark", n=10)
    x, z = foot[0], foot[2]
    with on(k, shin):
        k.ball(*(knee + (0, 0.01, -0.095)), 0.085, 0.095, 0.060, "brass", n=10, rows=5)
        k.lathe(x, 0.17, z - 0.01, [(0.135, 0.0), (0.165, 0.10), (0.170, 0.30), (0.130, 0.48)], "mech_paint", n=14, crease=60.0)
        k.ring(x, 0.35, z - 0.01, 0.172, 0.016, "mech_paint_dark", n=14, m=5)
        k.slab(x, 0.0, z - 0.09, 0.29, 0.13, 0.42, "slate_dark", r=0.10, b=0.035, segs=2)
        k.slab(x, 0.075, z - 0.19, 0.245, 0.115, 0.215, "mech_paint", r=0.09, b=0.04, segs=2)
        k.seal()


def _mech_arms(k):
    sh, el, hand = np.array([0.458, 2.075, 0.349]), np.array([0.559, 1.702, 0.318]), np.array([0.586, 1.535, -0.729])
    _limb(k, ARM_R, sh, el, 0.100, 0.090, "slate_dark", n=10)
    with on(k, ARM_R):
        k.ball(0.515, 2.09, 0.345, 0.165, 0.150, 0.185, "mech_paint", n=13, rows=7, turn=(0, 0, -0.35))
        k.seal()
    with on(k, FORE_R):  # the gun arm
        d = kit.unit(hand - el)
        k.ball(*el, 0.115, 0.115, 0.115, "slate_dark", n=10, rows=6)
        k.tube([el + d * 0.02, el + d * 0.50], 0.135, "mech_paint", n=12, r2=0.125)
        k.tube([el + d * 0.44, el + d * 0.62], 0.115, "ink", n=12)
        for i in range(5):
            a = math.tau * i / 5
            o = np.array([0.062 * math.cos(a), 0.062 * math.sin(a), 0.0])
            k.tube([el + d * 0.55 + o, el + d * 1.04 + o], 0.026, "iron", n=6)
        for t in (0.70, 0.98):
            k.tube([el + d * t, el + d * (t + 0.035)], 0.100, "iron_light", n=12)
        k.slab(el[0] + 0.02, el[1] - 0.24, el[2] - 0.22, 0.14, 0.17, 0.22, "brass", r=0.03, b=0.02, segs=1)
        k.seal()
    sh, el, hand = np.array([-0.421, 2.075, 0.393]), np.array([-0.538, 1.782, 0.238]), np.array([-0.627, 1.511, -0.257])
    _limb(k, ARM_L, sh, el, 0.100, 0.090, "slate_dark", n=10)
    with on(k, ARM_L):
        k.ball(-0.485, 2.09, 0.375, 0.165, 0.150, 0.185, "mech_paint", n=13, rows=7, turn=(0, 0, 0.35))
        k.seal()
    with on(k, FORE_L):  # and the hand
        d = kit.unit(hand - el)
        k.ball(*el, 0.110, 0.110, 0.110, "slate_dark", n=10, rows=6)
        k.tube([el + d * 0.03, el + d * 0.40], 0.120, "mech_paint", n=12, r2=0.130)
        k.tube([el + d * 0.38, el + d * 0.44], 0.137, "brass", n=12)
        k.ball(*(el + d * 0.52), 0.098, 0.098, 0.098, "slate_dark", n=10, rows=6)
        side, up = kit.unit(np.cross(d, (0.0, 1.0, 0.0))), np.array([0.0, 1.0, 0.0])
        for a, b in ((-0.055, 0.045), (0.055, 0.045), (0.0, -0.075)):
            p = el + d * 0.54 + side * a + up * b
            k.tube([p, p + d * 0.10 + (side * a + up * b) * 0.7, p + d * 0.20 - (side * a + up * b) * 0.2], 0.038, "iron_light", n=7, bend=1, r2=0.026)
        k.seal()


def build_mech():
    k = RigKit()
    _mech_body(k)
    _mech_leg(k, THIGH_R, SHIN_R, 1, np.array([0.35, 0.835, -0.10]), np.array([0.36, 0.20, 0.04]))
    _mech_leg(k, THIGH_L, SHIN_L, -1, np.array([-0.35, 0.817, -0.03]), np.array([-0.36, 0.19, 0.11]))
    _mech_arms(k)
    return k


def write_mech(path):
    """One material and one small picture; TEXCOORD_1 carries the bones, as the client's mech rig wants it."""
    k = build_mech()
    ao = kit.occlude([(k, np.eye(3), np.zeros(3))])[0]
    ao = kit.AO_FLOOR + (1.0 - kit.AO_FLOOR) * np.clip(ao, 0.0, 1.0)
    rows, at = [], 0
    for i, (mat, tris, nrm, shade, _joint) in enumerate(k.batches):
        light = np.clip((shade * ao[at:at + len(tris)]).reshape(-1), 0.30, 1.0)
        at += len(tris)
        u = (0.5 + (light - 0.30) / 0.70 * (LEVELS - 1)) / LEVELS
        v = np.full(len(u), (MECH.index(mat) + 0.5) / len(MECH))
        bone = np.full(len(u), k.marks[i][0])
        rows.append(np.stack([*tris.reshape(-1, 3).T, *nrm.reshape(-1, 3).T, u, v, bone, np.ones(len(u))], axis=1))
    r, index = np.unique(np.round(np.concatenate(rows).astype(np.float32), 5), axis=0, return_inverse=True)
    r[:, 1] -= r[:, 1].min()
    bb = pack.BinBuilder()
    attrs = {"POSITION": bb.add_accessor(r[:, 0:3], "VEC3", with_minmax=True), "NORMAL": bb.add_accessor(r[:, 3:6], "VEC3"),
             "TEXCOORD_0": bb.add_accessor(r[:, 6:8], "VEC2"), "TEXCOORD_1": bb.add_accessor(r[:, 8:10], "VEC2")}
    prim = {"attributes": attrs, "indices": bb.add_accessor(index.reshape(-1).astype(np.uint16), "SCALAR", target=34963), "material": 0, "mode": 4}
    picture = bb.add_view(_mech_picture())
    pack.write_glb(path, {
        "asset": {"version": "2.0", "generator": pack.GENERATOR}, "scene": 0, "scenes": [{"name": "Scene", "nodes": [0]}],
        "nodes": [{"name": "body", "mesh": 0}], "meshes": [{"name": os.path.basename(path)[:-4], "primitives": [prim]}],
        "materials": [{"name": "mech_enamel", "pbrMetallicRoughness": {"baseColorTexture": {"index": 0}, "metallicFactor": 0.03, "roughnessFactor": 0.65}}],
        "textures": [{"source": 0, "sampler": 0}], "samplers": [{"magFilter": 9729, "minFilter": 9987, "wrapS": 33071, "wrapT": 33071}],
        "images": [{"bufferView": picture, "mimeType": "image/png"}],
        "buffers": [{"byteLength": len(bb.buf)}], "bufferViews": bb.views, "accessors": bb.accessors}, bb.buf)
    return k.triangles()


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    out = {name: lambda path, name=name: cozy_rig.write(path, build(name)) for name in LOOKS}
    out["character-corpse"] = write_corpse
    out["character-mech-armor"] = write_mech
    return out
