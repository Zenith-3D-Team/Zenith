#!/usr/bin/env python3
"""Cozy's nests and Gleba's small crawlers: the biter spawner, the egg rafts and the wriggler.

The client lets each nest's soft parts breathe (cozy_rig, creature_rigs.json): the dome is limb 1, an egg its own.
"""

import math

import numpy as np

import cozy_kit as kit
import cozy_rig
from cozy_ground import blob, pebble, rising
from cozy_rig import RigKit

DOME = (0.62, 0.75)        # the tier's colour over the dome's own (cozy_rig, "mask")
DOME_RIM = (0.95, 0.60)
SKIN = (0.70, 0.90)        # a wriggler's
SKIN_LIGHT = (1.10, 0.75)

kit.PALETTE.update({
    "stone_spawner_dirt": ("#8C6B4E", 0.94, 0.00), "flesh_spawner": ("#B97A66", 0.84, 0.00), "flesh_spawner_dome": ("#DDB0A0", 0.82, 0.00),
    "flesh_spawner_hollow": ("#8A5480", 0.62, 0.00), "goo": ("#B27AA6", 0.45, 0.00), "den": ("#4A2E3E", 0.85, 0.00), "eggshell": ("#F1E4C8", 0.70, 0.00),
    "flesh_puff": ("#C9A94E", 0.84, 0.00), "puff_light": ("#E0C772", 0.84, 0.00), "flesh_egg": ("#8DB552", 0.50, 0.00), "egg_light": ("#C3DB85", 0.45, 0.00),
    "egg_heart": ("#4E6B34", 0.60, 0.00), "flesh_slime": ("#6F8F48", 0.40, 0.00), "slime_light": ("#A5C26A", 0.35, 0.00),
    "flesh_olive": ("#B9AE58", 0.82, 0.00), "flesh_olive_light": ("#E6DDA0", 0.82, 0.00), "chitin_wriggler_leg": ("#A79E50", 0.82, 0.00),
})


def lens(k, at, d, size, wide, mat, n=13):
    """A round spot of `wide` times the size, lying on the ball `size` at `at` in direction `d`."""
    out = kit.unit(np.array(d, dtype=np.float64))
    flat = math.sqrt(1.0 - wide * wide)
    with k.at(*(np.array(at) + out * flat * np.array(size)), ry=math.atan2(out[0], out[2])), k.at(rx=math.acos(np.clip(out[1], -1.0, 1.0))):
        r = float(np.mean(size))
        k.ball(0, 0, 0, wide * r, (1.045 - flat) * r, wide * r, mat, n=n, rows=6, foot=1.0)


def _on_dome(k, turn, lean, rx, ry, rz):
    """The place on a dome `lean` down from its top and `turn` round it, with the local y axis pointing out."""
    d = np.array([math.sin(lean) * math.sin(turn), math.cos(lean), math.sin(lean) * math.cos(turn)])
    p = d * (rx, ry, rz)
    n = kit.unit(d / (rx, ry, rz))
    return k.at(*p, ry=math.atan2(n[0], n[2])), k.at(rx=math.acos(np.clip(n[1], -1.0, 1.0)))


def _skirt(k, rng):
    """The trodden earth round a nest, with stones."""
    o = blob(26, 3.02, 2.60, 0.10, 21)
    k.loft(rising(o, [(1.0, 0.0), (0.95, 0.13), (0.82, 0.24), (0.55, 0.32)]), "stone_spawner_dirt", crease=65.0, edge_bands=(1,))
    for t in (0.35, 1.25, 2.05, 2.9, 3.75, 4.6, 5.65):
        pebble(k, 2.62 * math.cos(t), 0.12, 2.26 * math.sin(t), rng.uniform(0.15, 0.24), "stone_warm" if t < 3 else "earth_light", rng)


def _roots(k, n, low, claws=True):
    """Fat roots that hold the nest down, each ending in a claw."""
    for i in range(n):
        t = math.tau * i / n + 0.12 * math.sin(i * 2.3)
        c, s = math.cos(t), math.sin(t) * 0.88
        far = 2.62 + 0.22 * math.sin(i * 1.9)
        k.tube([(1.45 * c, 0.85 * low, 1.45 * s), (2.02 * c, 0.68 * low, 2.02 * s), (far * c, 0.18, far * s)], 0.34, "flesh_spawner", n=8, bend=2, r2=0.15, caps=False)
        if claws:
            k.tube([(far * 0.985 * c, 0.20, far * 0.985 * s), ((far + 0.20) * c, 0.19, (far + 0.20) * s), ((far + 0.36) * c, 0.03, (far + 0.36) * s)], 0.135, "eggshell", n=7, bend=1, r2=0.02, caps=False)


def _den(k, r, inside):
    """A round doorway in the dome: a lip, the dark behind it, and who lives there."""
    k.ball(0, -0.02, 0, r * 0.98, 0.075, r * 0.98, "den", n=12, rows=4, foot=1.0)
    if inside == "eyes":
        for s in (-1, 1):
            cozy_rig.eye(k, s * r * 0.40, 0.075, 0.04, r * 0.30, (0.0, 1.0, 0.45), n=9)
    else:
        k.ball(0, 0.03, 0, r * 0.66, r * 0.50, r * 0.66, "eggshell", n=11, rows=5, foot=1.0)
    k.seal()
    with k.paint(DOME_RIM):
        k.ring(0, 0.03, 0, r * 1.02, r * 0.25, "flesh_spawner_dome", n=14, m=6)
        k.seal()


def build_spawner():
    k = RigKit({"flesh_spawner_dome": "mask"}, DOME)
    _skirt(k, np.random.default_rng(4))
    _roots(k, 11, 1.0)
    for t in (0.6, 2.4, 4.1, 5.3):  # eggs waiting outside
        for j in range(3):
            a = t + 0.10 * (j - 1)
            r = 2.28 + 0.17 * (j % 2)
            k.ball(r * math.cos(a), 0.34, r * 0.87 * math.sin(a), 0.125, 0.155, 0.125, "eggshell", n=8, rows=5)
    k.seal()
    size = (1.98, 1.76, 1.78)
    with k.limb(1, wa=1.0):
        n, tilt = 26, np.linspace(0.0, math.pi * 0.5, 8)
        k.loft([[(size[0] * math.cos(t) * math.cos(a), size[1] * math.sin(t), size[2] * math.cos(t) * math.sin(a)) for a in np.arange(n) * math.tau / n] for t in tilt], "flesh_spawner_dome", top=False, crease=80.0)
        k.seal()
        dens = ((0.30, 0.20, 0.31, "eyes"), (1.55, 0.80, 0.29, "egg"), (0.55, 0.92, 0.33, "eyes"), (-0.50, 0.88, 0.27, "egg"), (-1.65, 0.78, 0.30, "eyes"), (2.60, 0.80, 0.30, "egg"),
                (-2.65, 0.92, 0.28, "eyes"), (2.05, 1.24, 0.22, "egg"), (1.02, 1.28, 0.21, "egg"), (-0.98, 1.27, 0.23, "egg"), (-2.18, 1.30, 0.20, "egg"), (-0.02, 1.27, 0.22, "egg"))
        for turn, lean, r, inside in dens:
            a, b = _on_dome(k, turn, lean, *size)
            with a, b:
                _den(k, r, inside)
        with k.paint(DOME_RIM):
            for turn, lean, r in ((0.95, 0.52, 0.10), (-0.10, 0.60, 0.08), (2.05, 0.45, 0.09), (-1.10, 0.50, 0.11), (3.14, 0.55, 0.09), (-2.0, 0.95, 0.08), (1.95, 0.82, 0.07)):
                a, b = _on_dome(k, turn, lean, *size)
                with a, b:
                    k.ball(0, 0, 0, r, 0.045, r, "flesh_spawner_dome", n=8, rows=4, foot=1.0)
            k.seal()
    return k


def build_spawner_corpse():
    """The dome gone, a torn rim round a purple hollow with the last broken eggs in it."""
    k = RigKit()
    rng = np.random.default_rng(4)
    _skirt(k, rng)
    _roots(k, 11, 0.55)
    o = blob(22, 1.60, 1.40, 0.06, 8)
    k.loft(rising(o, [(1.12, 0.10), (1.10, 0.36), (1.00, 0.52), (0.90, 0.48), (0.80, 0.36)]), "flesh_spawner", top=False, crease=70.0, edge_bands=(2,), wound=True)
    k.loft(rising(o, [(0.86, 0.40), (0.60, 0.365), (0.25, 0.36)]), "flesh_spawner_hollow", crease=80.0)
    for i in range(9):
        t = math.tau * i / 9 + 0.2 * math.sin(i * 1.7)
        c, s = math.cos(t), math.sin(t) * 0.88
        h = 0.22 + 0.10 * math.sin(i * 2.9)
        k.tube([(1.62 * c, 0.44, 1.62 * s), (1.72 * c, 0.50 + h, 1.72 * s), (1.98 * c, 0.56 + h, 1.98 * s)], 0.24, "flesh_spawner", n=7, bend=1, r2=0.04)
    for x, z, r in ((0.35, 0.25, 0.20), (-0.45, 0.30, 0.16), (0.05, -0.45, 0.22), (-0.60, -0.25, 0.13), (0.70, -0.25, 0.15)):
        k.dome(x, 0.355, z, r, r * 0.8, "goo", n=10, rows=3, foot=1.0)
    for x, z, r, turn in ((-0.10, 0.10, 0.15, 0.4), (0.62, 0.58, 0.13, -0.6), (-0.82, 0.62, 0.12, 0.8), (-0.35, -0.75, 0.13, -0.3)):
        k.lathe(x, 0.36, z, [(r * 0.55, 0.0), (r, r * 0.55), (r * 0.94, r * 1.15), (r * 0.80, r * 1.05), (r * 0.60, r * 0.35)], "eggshell", n=9, top=False, rx=turn, crease=60.0, wound=True)
    k.seal()
    return k


def _egg(k, i, at, r, size):
    """A clear green egg with something curled up inside, breathing as limb `i`."""
    x, y, z = at
    with k.limb(i, wa=1.0):
        k.ball(x, y, z, r * size[0], r * size[1], r * size[2], "flesh_egg", n=13, rows=7)
        out = kit.unit(np.array([x * 0.55, 1.0, z * 0.55 + 0.35]))
        for d, wide, mat in ((out, 0.38, "egg_heart"), (kit.unit(out + (-0.72, 0.12, -0.36)), 0.20, "egg_light")):
            lens(k, (x, y, z), d, r * np.array(size), wide, mat)
        k.seal()


def cushion(k, x, y, z, rx, ry, rz, folds, mat, turn=0.0, depth=0.10, down=None):
    """A drooping dome with soft folds running down from its top; `down`: how far its hem reaches below it."""
    n = folds * 4
    rows = []
    for t, fold in ((1.52, 1.0), (1.25, 1.2), (0.90, 0.9), (0.55, 0.5), (0.22, 0.2)):
        ring = []
        for j in range(n):
            a = math.tau * j / n
            q = 1.0 - depth * fold * (1.0 - math.cos(folds * a))
            ring.append((rx * math.sin(t) * q * math.cos(a), ry * math.cos(t), rz * math.sin(t) * q * math.sin(a)))
        rows.append(ring)
    hem = np.array(rows[0]) * (0.90, 1.0, 0.90) - (0.0, y if down is None else down, 0.0)
    with k.at(x, y, z, ry=turn):
        k.loft([hem] + rows, mat, crease=80.0, foot=0.75)


def _puff(k, x, y, z, rx, ry, rz, folds, turn=0.0):
    cushion(k, x, y, z, rx, ry, rz, folds, "flesh_puff", turn)
    with k.at(x, y, z, ry=turn):
        for j in range(folds):
            a = math.tau * j / folds
            k.ball(rx * 0.66 * math.cos(a), ry * 0.70, rz * 0.66 * math.sin(a), 0.085, 0.045, 0.085, "puff_light", n=7, rows=3, foot=1.0)


def build_raft():
    limbs = cozy_rig.rig("gleba-spawner")["limbs"]
    k = RigKit()
    _puff(k, 0.42, 0.30, 0.42, 1.42, 1.02, 1.30, 7)
    _puff(k, -0.62, 0.22, 0.62, 1.10, 0.62, 1.18, 6, 0.4)
    _puff(k, 0.10, 0.20, -0.92, 1.30, 0.60, 1.05, 6, 0.9)
    k.seal()
    radii = (0.62, 0.55, 0.46, 0.40, 0.35, 0.34, 0.30, 0.29, 0.26, 0.23)
    for i, (limb, r) in enumerate(zip(limbs, radii)):
        x, y, z = limb["joint"]
        _egg(k, i + 1, (x, max(y, r * 0.80), z), r, (1.0, 1.06, 1.0))
    return k


def build_raft_small():
    limbs = cozy_rig.rig("gleba-spawner-small")["limbs"]
    k = RigKit()
    _puff(k, 0.30, 0.08, 0.38, 0.55, 0.42, 0.60, 5)
    _puff(k, 0.18, 0.06, -0.42, 0.62, 0.36, 0.48, 5, 0.5)
    _puff(k, -0.45, 0.05, 0.42, 0.45, 0.24, 0.42, 5, 1.0)
    k.seal()
    for i, (limb, r) in enumerate(zip(limbs, (0.40, 0.33))):
        x, y, z = limb["joint"]
        _egg(k, i + 1, (x, max(y, r * 0.95), z), r, (1.0, 1.08, 1.0))
    return k


def build_raft_corpse():
    """What a burst raft leaves: a flat splash of slime with drops thrown wide and some shell."""
    k, rng = RigKit(), np.random.default_rng(17)
    k.loft(rising(blob(34, 2.75, 2.10, 0.12, 5), [(1.0, 0.0), (0.985, 0.045), (0.94, 0.06)]), "flesh_slime", crease=60.0, foot=1.0)
    for i in range(13):  # tongues that ran out from the middle
        t = math.tau * i / 13 + rng.uniform(-0.12, 0.12)
        far, wide = rng.uniform(0.55, 1.45), rng.uniform(0.16, 0.30)
        k.ball(2.55 * math.cos(t), 0.0, 1.95 * math.sin(t), far, 0.055, wide, "flesh_slime", n=12, rows=4, turn=(0.0, -t, 0.0), foot=1.0)
        k.ball((2.55 + far * 0.93) * math.cos(t), 0.0, (1.95 + far * 0.93) * math.sin(t), wide * 0.75, 0.058, wide * 0.75, "flesh_slime", n=9, rows=4, foot=1.0)
    for x, z, r in ((0.6, 0.3, 0.70), (-0.9, -0.5, 0.55), (-0.2, 0.95, 0.42), (1.35, -0.75, 0.36), (-1.55, 0.55, 0.34)):
        k.loft(rising(blob(14, r, r * 0.8, 0.10, int(r * 100)), [(1.0, 0.058), (0.86, 0.085)], (x, z)), "slime_light", crease=60.0, foot=1.0)
    for i in range(20):
        t, r = rng.uniform(0, math.tau), rng.uniform(1.18, 1.75)
        k.dome(3.0 * r * math.cos(t), 0.0, 2.3 * r * math.sin(t), rng.uniform(0.06, 0.20), 0.06, "flesh_slime", n=8, rows=2, foot=1.0)
    for x, z, r, turn in ((-0.5, 0.2, 0.24, 0.5), (1.0, 0.75, 0.20, -0.5), (0.25, -0.85, 0.22, 0.8), (-1.45, -0.85, 0.16, -0.7)):
        k.lathe(x, 0.05, z, [(r * 0.55, 0.0), (r, r * 0.45), (r * 0.92, r * 0.95), (r * 0.78, r * 0.85), (r * 0.55, r * 0.25)], "egg_light", n=9, top=False, rx=turn, crease=60.0, wound=True)
    k.seal()
    return k


WRIGGLER_FEET = ((0.92, -0.95), (1.62, 0.36), (-0.26, 1.42), (-1.66, -0.06), (-0.74, -1.12))


def build_wriggler(_limbs, asleep=False):
    """A round five-armed crawler, mostly eyes."""
    info = cozy_rig.rig("big-wriggler-pentapod")
    k = RigKit({"flesh_olive": "mask", "chitin_wriggler_leg": "mask"}, SKIN)
    k.ball(0, 0.40, 0.02, 0.62, 0.42, 0.62, "flesh_olive", n=16, rows=8)
    k.ball(0, 0.26, 0.0, 0.56, 0.26, 0.56, "flesh_olive_light", n=14, rows=5)
    k.seal()
    with k.paint(SKIN_LIGHT):
        for x, z, r in ((0.0, 0.18, 0.13), (0.27, 0.05, 0.085), (-0.26, 0.08, 0.095), (0.17, 0.38, 0.075), (-0.18, 0.40, 0.07)):
            y = 0.40 + 0.42 * math.sqrt(max(0.0, 1.0 - (x / 0.62) ** 2 - ((z - 0.02) / 0.62) ** 2))
            k.ball(x, y, z, r, 0.035, r, "flesh_olive", n=8, rows=4, turn=(z * 0.9, 0.0, -x * 1.1), foot=1.0)
        k.seal()
    for s in (-1, 1):
        cozy_rig.eye(k, s * 0.235, 0.62, -0.42, 0.185, (s * 0.25, 0.45, -1.0), shut="flesh_olive_light" if asleep else None)
    k.ball(0, 0.38, -0.585, 0.105, 0.045, 0.045, "den", n=8, rows=4, foot=1.0)
    k.seal()
    for i, limb in enumerate(info["limbs"]):
        hip, knee = np.array(limb["joint"]), np.array(limb["knee"])
        foot = cozy_rig.plant(info, i, (WRIGGLER_FEET[i][0], 0.055, WRIGGLER_FEET[i][1]))
        with k.limb(i + 1, hip, knee, 0.05, 0.95):
            k.tube([hip * (0.4, 1.0, 0.4), hip * 0.5 + knee * 0.5, knee], 0.185, "chitin_wriggler_leg", n=9, bend=1, r2=0.135, caps=False)
            k.seal()
        with k.limb(i + 1, wa=1.0):
            k.ball(*knee, 0.137, 0.137, 0.137, "chitin_wriggler_leg", n=9, rows=5)
            k.tube([knee, knee * 0.5 + foot * 0.5, foot], 0.130, "chitin_wriggler_leg", n=9, r2=0.070, caps=False)
            k.ball(*foot, 0.105, 0.075, 0.105, "flesh_olive_light", n=9, rows=4)
            for t in (0.38, 0.68):
                p = knee * (1.0 - t) + foot * t
                k.ball(*(p + (0.0, 0.120 - 0.055 * t, 0.0)), 0.060, 0.035, 0.060, "flesh_olive_light", n=7, rows=4, foot=1.0)
            k.seal()
    return k


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    out = {
        "biter-spawner": lambda path: cozy_rig.write(path, build_spawner()),
        "biter-spawner-corpse": lambda path: cozy_rig.write(path, build_spawner_corpse(), still=True),
        "gleba-spawner": lambda path: cozy_rig.write(path, build_raft()),
        "gleba-spawner-small": lambda path: cozy_rig.write(path, build_raft_small()),
        "gleba-spawner-corpse": lambda path: cozy_rig.write(path, build_raft_corpse(), still=True),
    }
    out.update(cozy_rig.write_posed("big-wriggler-pentapod", build_wriggler, corpses=("-corpse",)))
    return out
