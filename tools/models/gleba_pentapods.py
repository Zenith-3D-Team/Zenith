"""Gleba's strafers and stompers, the bodies they leave, a dead stomper's shell and the egg rafts they hatch from.

    <venv python> tools/models/gleba_pentapods.py [names...] [--out DIR] [--check]

Writes into client/assets/models/packs/placeholders; `--check` only builds and measures. Plain Python (numpy, scipy, Pillow):
no Blender, no Godot, and it runs apart from build.py. Colours are painted here, so part_colors.py and bake_pbr.py have
nothing to do for these models. Those before them are kept as `<name>-old.glb` (gleba_pentapods_old.py), drawn with
--pentapod-models=old.

  <size>-stomper-pentapod         dark armour under a crust in green, orange or crimson by size, rows of pale spikes in front,
                                  dark pits over the round back; wrinkled thighs, knobbly knee caps with a scalloped rim,
                                  ringed crusty shins with spikes at the foot
  <size>-strafer-pentapod         a head in green, yellow or red with black eyes over a cluster of brown eggs; thin ringed
                                  legs with glossy round knees
  <size>-stomper-shell            the shell a dead stomper leaves, an entity of its own: dark violet grey, spiky, half of it
                                  still in its size's colour (outline: stomper_shell_data.py)
  <size>-stomper-pentapod-corpse  a starfish of five slack purple-grey legs round a flat middle; the shell lies on it
  <size>-strafer-pentapod-corpse  a collapsed head and five bent legs flat on the ground
  gleba-spawner, -small           yellow-green heaps of glossy sacs in stringy membrane

A strafer's and a stomper's five legs are entities of their own in Factorio that step by themselves (the bridge sends
their feet): each leg is an upper part (`anim_leg_upper`, pivot at the hip) and a lower one (`anim_leg_lower`, pivot at the
knee) in its rest pose, which the client bends between hip, knee and wherever the foot stands (vehicle_anim.gd). These
names and pivots stay as they are. The torsos are lofted through rings measured from their 64 rotation frames
(creature_profiles.py). All is built at the big one's size; the others are that at the scale Factorio gives their
sprites and legs (PENTAPOD_TIERS), with colours of their own.

The egg rafts breathe in the vertex shader (creature_rigs.json: a sac is a limb), so they carry no pictures but a colour for each
vertex, and their first ten and two sacs are the ones that table lists.

From Factorio come only sizes and mean colours, as the numbers below.
"""

import argparse
import math
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import skin_paint as sp  # noqa: E402
import stomper_shell_data as shell_data  # noqa: E402
from creature_profiles import PROFILES, RELIEFS  # noqa: E402
from skin_paint import clouds, mix, noise, ramp, unit, warts  # noqa: E402

REPO = os.path.dirname(os.path.dirname(HERE))
PACK = os.path.join(REPO, "client", "assets", "models", "packs", "placeholders")
GENERATOR = "Zenith tools/models/gleba_pentapods.py"

# spider_engine.legs of the big tiers (`factorio --dump-data`): mount and ground positions (Factorio's x east, y south),
# in the order the bridge sends their feet.
STOMPER_LEGS = [((-1.0345, -1.4239), (-6.5832, -9.0610)), ((-1.6739, 0.5439), (-10.6518, 3.4610)), ((0.0, 1.76), (0.0, 11.2)),
                ((1.6739, 0.5439), (10.6518, 3.4610)), ((1.0345, -1.4239), (6.5832, -9.0610))]
STRAFER_LEGS = [((-0.3236, -0.2351), (-6.4721, -4.7023)), ((-0.3236, 0.2351), (-6.4721, 4.7023)), ((0.1236, 0.3804), (2.4721, 7.6085)),
                ((0.4, 0.0), (8.0, 0.0)), ((0.1236, -0.3804), (2.4721, -7.6085))]
STOMPER_HEIGHT, STRAFER_HEIGHT = 0.7, 1.5  # the prototypes' torso `height`
# Hips a quarter of the way up the torso; knees knee_distance_factor of the way out and this far over the hip.
STOMPER_KNEE = (0.55, 2.4)
STRAFER_KNEE = (0.5, 2.0)
HIP_UP = 0.25
SHELL_SCALE = 1.76  # Factorio's stomper_scale for the big one

# Each size: its scale, its pictures' width and height, and its colours as Factorio's screen shows them (sRGB).
PENTAPOD_TIERS = {
    "small": {"scale": 0.5625, "share": 0.5, "tint": (0x6f, 0x8f, 0x4a), "cap": (136, 142, 96), "thigh": (100, 106, 52),
              "shell": (88, 132, 62), "head": (132, 156, 52), "bead": (124, 164, 80), "limb": (92, 94, 56), "dead": (140, 146, 82)},
    "medium": {"scale": 0.75, "share": 0.75, "tint": (0xc0, 0x7a, 0x35), "cap": (178, 128, 80), "thigh": (124, 116, 46),
               "shell": (196, 118, 48), "head": (226, 172, 48), "bead": (228, 176, 66), "limb": (104, 94, 50), "dead": (170, 150, 76)},
    "big": {"scale": 1.0, "share": 1.0, "tint": (0xb0, 0x40, 0x5a), "cap": (184, 88, 102), "thigh": (126, 78, 54),
            "shell": (172, 46, 72), "head": (212, 92, 60), "bead": (204, 72, 84), "limb": (114, 80, 54), "dead": (180, 112, 86)},
}
BASE = (0x3a, 0x34, 0x30)
CRUST = (158, 146, 140)
CRACK = (24, 20, 20)
BONE, BONE_FOOT = (206, 184, 168), (104, 88, 86)
MEMBRANE, MEMBRANE_GOLD, SAC, SAC_LIGHT = (0x80, 0x70, 0x1c), (188, 120, 22), (0x4c, 0x7a, 0x1e), (146, 180, 50)
PBR_GAIN, FACTORIO_GAIN = 0.95, 1.0  # the corpses are drawn with Factorio's own light, in which a top face shows its colour

BUDGETS = {"stomper-pentapod": 9000, "strafer-pentapod": 9000, "stomper-shell": 9000, "stomper-pentapod-corpse": 3000,
           "strafer-pentapod-corpse": 3000, "gleba-spawner": 9000, "gleba-spawner-small": 9000}


# --- Torsos ----------------------------------------------------------------------------------------------------------

def torso(name, height):
    """The torso's rings from the measured profile: (rows, 37, 3), front (north) first, closed at both ends; smoothed once
    round and along to take the measuring steps off."""
    rings = PROFILES[name]["rings"]
    radii = np.array([list(r[3]) for r in rings], float)
    n = radii.shape[1]
    for row in radii:  # an empty direction takes its neighbours' radius
        for i in np.nonzero(row <= 0.0)[0]:
            good = [row[j % n] for j in (i - 1, i + 1) if row[j % n] > 0.0]
            row[i] = sum(good) / len(good) if good else 0.05
    before, after = np.concatenate([radii[:1], radii[:-1]]), np.concatenate([radii[1:], radii[-1:]])
    radii = 0.4 * radii + 0.15 * (np.roll(radii, 1, 1) + np.roll(radii, -1, 1)) + 0.15 * (before + after)
    z = np.array([r[0] for r in rings])
    cu, cy = np.array([r[1] for r in rings]), np.array([r[2] for r in rings])
    step = (z[-1] - z[0]) / (len(z) - 1)

    def ring(at, u, h, r):
        a = 2 * np.pi * np.arange(n) / n
        return np.stack([u + r * np.cos(a), np.maximum(0.0, h + r * np.sin(a) + height), np.full(n, at)], -1)

    rows = [ring(z[0] - step / 2, cu[0], cy[0], radii[0] * k) for k in (0.0, 0.5)]
    rows += [ring(z[k], cu[k], cy[k], radii[k]) for k in range(len(z))]
    rows += [ring(z[-1] + step / 2, cu[-1], cy[-1], radii[-1] * k) for k in (0.5, 0.0)]
    pts = np.array(rows)
    return np.concatenate([pts, pts[:, :1]], axis=1)


def hip_height(name, height):
    """How high the hips are at the big one's size."""
    low, high = 1e9, -1e9
    for _z, _u, cy, radii, _cls in PROFILES[name]["rings"]:
        h = [cy + r * math.sin(2 * math.pi * i / len(radii)) for i, r in enumerate(radii)]
        low, high = min(low, min(h)), max(high, max(h))
    low, high = max(0.0, low + height), high + height
    return low + HIP_UP * (high - low)


def joints(legs, knee, hip_y):
    """[(hip, knee, foot), ...] in rest, at the big one's size."""
    out = []
    for (mx, my), (gx, gy) in legs:
        hip, foot = np.array((mx, hip_y, my)), np.array((gx, 0.0, gy))
        k = hip + (foot - hip) * knee[0]
        k[1] = hip_y + knee[1]
        out.append((hip, k, foot))
    return out


# --- Paint -----------------------------------------------------------------------------------------------------------

def under(n, low=0.5):
    """Less light on what faces down."""
    return low + (1 - low) * ramp(-0.7, 0.45, n[..., 1])


def paint_spike(t):
    """Pale at the tip, the armour's grey at the foot, with a lengthwise grain."""
    grain = noise(np.stack([t.u * 9, t.t * 1.5, t.t * 0], -1), 1.0, 3)
    colour = mix(BONE_FOOT, BONE, ramp(0.05, 0.7, t.t)) * (0.82 + 0.3 * grain)[..., None]
    return colour, grain * 0.012, 0.6, 0.6 + 0.4 * ramp(0.0, 0.35, t.t)


def paint_armour(tint, plates, pits, dome):
    """A stomper's torso: `plates` the middles of its plates (dark cracks between them, their edges crusted pale), `pits` the round holes,
    `dome(p)` 0 in front, 1 over the round back."""
    def paint(t):
        p, back = t.p, dome(t.p)
        big, fine = clouds(p, 1.1, 1), clouds(p, 5.0, 2)
        grit = noise(p, 26.0, 4)
        edge, _which = sp.cells(p + (noise(p, 2.2, 5) - 0.5)[..., None] * 0.35, plates)
        crack = (1 - ramp(0.02, 0.12, edge)) * (1 - back * 0.75)
        rim = (1 - ramp(0.10, 0.80, edge + (fine - 0.5) * 0.9)) * (1 - back * 0.85)
        bumps = warts(p, 0.46, 7) * (1 - 0.55 * back)
        beads = warts(p, 0.17, 8) * (0.35 + 0.65 * noise(p, 1.7, 9))
        d, _i = sp.near(p, pits)
        hole = 1 - ramp(0.085, 0.15, d)
        lip = ramp(0.10, 0.17, d) * (1 - ramp(0.17, 0.27, d))
        colour = mix(BASE, tint, ramp(0.26, 0.62, big * 0.5 + fine * 0.55 + 0.04 + back * 0.14))
        colour = mix(colour, CRUST, rim * (0.40 + 0.75 * fine) * 0.95)
        colour = mix(colour, CRUST, ramp(0.30, 0.85, bumps) * 0.70 + beads * (0.34 - 0.16 * back) + lip * 0.35)
        colour = mix(colour, CRUST, 0.42 * ramp(0.55, 0.95, grit))
        colour = colour * (0.62 + 0.52 * fine + 0.30 * (grit - 0.5))[..., None]
        colour = mix(colour, CRACK, np.maximum(crack * 0.95, hole * 0.95))
        height = 0.10 * ramp(0.0, 0.30, edge) * (1 - back * 0.7) + 0.085 * bumps + 0.03 * beads + 0.02 * grit + 0.06 * fine - 0.11 * hole + 0.02 * lip
        return colour, height, 0.82 - 0.4 * hole - 0.1 * back, under(t.n) * (1 - 0.6 * crack) * (1 - 0.55 * hole)
    return paint


def paint_thigh(colour, length):
    """Smooth wet hide in rings, dark by the hip and in the wrinkles."""
    def paint(t):
        along = t.t * length
        wave = (clouds(t.p, 0.8, 11) - 0.5) * 1.1 + (noise(t.p, 3.5, 12) - 0.5) * 0.16
        fold = np.abs(np.sin((along + wave) * np.pi / 0.46))
        small = np.abs(np.sin((along + wave * 1.4) * np.pi / 0.15))
        deep = ramp(0.35, 0.65, clouds(t.p, 1.3, 14))  # not every fold is deep all the way round
        wrinkle = (1 - ramp(0.0, 0.7, fold)) * (0.25 + 0.75 * deep)
        fine = clouds(t.p, 4.0, 13)
        hip = 1 - ramp(0.10, 0.66, t.t + (fine - 0.5) * 0.35)
        c = mix(colour, tuple(v * 0.36 for v in colour), hip * 0.75) * (0.66 + 0.45 * fine + 0.16 * small)[..., None]
        c = mix(c, (34, 25, 28), wrinkle * 0.42)
        height = 0.05 * fold ** 0.6 * (0.3 + 0.7 * deep) + 0.012 * small + 0.03 * fine
        return c, height, 0.40 + 0.2 * wrinkle, under(t.n, 0.45) * (1 - 0.35 * wrinkle)
    return paint


def paint_cap(colour):
    """A knee's cap, from its top (t 0) to under its rim: speckled, a knob on top, pale at the scalloped edge, dark below."""
    def paint(t):
        fine, grit = clouds(t.p, 4.5, 21), noise(t.p, 30.0, 22)
        lumps = warts(t.p, 0.62, 23)
        rim = ramp(0.49, 0.545, t.t) * (1 - ramp(0.60, 0.64, t.t))
        below = ramp(0.60, 0.66, t.t)
        lines = (1 - np.abs(np.sin(t.t * 62 + (fine - 0.5) * 7))) * ramp(0.30, 0.46, t.t) * (1 - below)
        c = mix(colour, CRUST, 0.10 + 0.40 * ramp(0.50, 0.85, grit) + 0.35 * lumps) * (0.62 + 0.62 * fine)[..., None]
        c = mix(c, tuple(v * 0.35 for v in colour), lines * 0.55 + ramp(0.42, 0.50, t.t) * (1 - ramp(0.50, 0.53, t.t)) * 0.45)
        c = mix(c, (214, 194, 164), rim * 0.8)
        c = mix(c, (36, 27, 27), below * 0.92)
        height = 0.06 * lumps + 0.018 * grit + 0.04 * fine - 0.02 * lines + 0.05 * rim
        return c, height, 0.72, under(t.n, 0.55) * (1 - 0.6 * below)
    return paint


def paint_shin(tint, length):
    """Ringed and warty: the size's colour between grey crusts, darker in the rings, pale splinters by the foot."""
    def paint(t):
        along = t.t * length + (clouds(t.p, 1.3, 31) - 0.5) * 0.9
        ring = np.abs(np.sin(along * np.pi / 0.62))
        gap = 1 - ramp(0.0, 0.45, ring)
        lumps, beads, fine = warts(t.p, 0.40, 32), warts(t.p, 0.16, 33), clouds(t.p, 3.2, 34)
        foot = ramp(0.55, 1.0, t.t)
        c = mix(BASE, tint, ramp(0.26, 0.62, fine + 0.08))
        c = mix(c, CRUST, ramp(0.25, 0.85, lumps) * 0.80 + beads * (0.45 + 0.3 * foot) + 0.35 * ramp(0.6, 0.95, noise(t.p, 24.0, 35)))
        c = mix(c * (0.62 + 0.55 * fine)[..., None], CRACK, gap * 0.5)
        return c, 0.08 * ring ** 0.7 + 0.08 * lumps + 0.03 * beads, 0.8, under(t.n, 0.5) * (1 - 0.45 * gap)
    return paint


def paint_plain(colour, dark, rough=0.7, scale=3.0):
    def paint(t):
        fine = clouds(t.p, scale, 41)
        return mix(dark, colour, ramp(0.25, 0.7, fine)), 0.04 * fine, rough, under(t.n, 0.5)
    return paint


# --- Stompers --------------------------------------------------------------------------------------------------------

def stomper_dome(p):
    """0 over the armoured front of a stomper's torso, 1 over its round back."""
    return ramp(0.7, 2.0, p[..., 2] + 0.25 * (p[..., 1] - 3.0))


def scattered(pts, normals, keep, apart, seed, most=1000):
    """Grid points (place, normal) in a repeatable order, none nearer than `apart` to another; `keep(p, n)` says which."""
    p, n = pts[:, :-1].reshape(-1, 3), normals[:, :-1].reshape(-1, 3)
    chosen = []
    for k in np.random.default_rng(seed).permutation(len(p)):
        if len(chosen) == most:
            break
        if keep(p[k], n[k]) and all(np.linalg.norm(p[k] - p[c]) >= apart for c in chosen):
            chosen.append(k)
    return p[chosen], n[chosen]


def stomper(tier):
    """A stomper: the torso held low between five massive legs, whose knees stand as high as its shell."""
    look = PENTAPOD_TIERS[tier]
    m = sp.Model(tier + "-stomper-pentapod", size=int(1024 * look["share"]), gain=PBR_GAIN)
    pts = torso("stomper-torso", STOMPER_HEIGHT)
    _tris, normals = sp.skin(pts)
    normals = normals.reshape(pts.shape)
    plates, _n = scattered(pts, normals, lambda p, n: n[1] > -0.3 and p[2] < 2.2, 1.55, 5)
    pits, _n = scattered(pts, normals, lambda p, n: n[1] > -0.35 and p[2] > 1.0, 0.62, 6)
    more, _n = scattered(pts, normals, lambda p, n: n[1] > 0.0 and p[2] <= 1.0, 1.7, 7)
    body = m.node("body")
    body.lay(m.sheet("torso", pts, paint_armour(look["tint"], plates, np.concatenate([pits, more]), stomper_dome), weight=1.25))
    # Spikes in rows: on every second point of every second ring, longest round the front and along the rim.
    spike = m.sheet("spike", sp.cone((0, 0, 0), (0, 1, 0), 0.16, 0.5), paint_spike, weight=1.4)
    rnd = sp.spread(4000, 11).reshape(-1, 4)
    k = 0
    for i in range(3, len(pts) - 3, 2):
        for j in range((i // 2) % 2, pts.shape[1] - 1, 2):
            k += 1
            p, n, r = pts[i, j], normals[i, j], rnd[k % len(rnd)]
            back = float(stomper_dome(p))
            rim = 1 - float(ramp(0.25, 0.7, n[1]))
            if n[1] < -0.25 or r[0] > 0.62 - 0.45 * back + 0.35 * rim:
                continue
            long = 0.25 + 0.25 * min(1.0, (0.35 + 0.65 * rim) * (1 - 0.5 * back) * (0.7 + 0.6 * r[1]))
            lean = np.array((0.0, -0.18 * rim, -0.15)) + (r[1:4] - 0.5) * 0.35
            body.lay(spike, sp.cone(p - n * 0.05, n, 0.36 * long + 0.03, long + 0.05, lean=lean))
    # The two horns at its sides.
    for side in (-1, 1):
        row = pts[13:16, :-1].reshape(-1, 3)
        root = row[np.argmax(row[:, 0] * side)]
        body.lay(spike, sp.cone(root - np.array((0.3 * side, 0, 0)), (side, 0.12, -0.1), 0.32, 0.8))

    hips = joints(STOMPER_LEGS, STOMPER_KNEE, hip_height("stomper-torso", STOMPER_HEIGHT))
    sheets = None
    lowers, uppers = [], []
    for hip, knee, foot in hips:
        thigh, cap, ball, shin, pad, thorns = stomper_leg(hip, knee, foot)
        if sheets is None:
            sheets = [m.sheet("thigh", thigh, paint_thigh(look["thigh"], np.linalg.norm(knee - hip))),
                      m.sheet("cap", cap, paint_cap(look["cap"]), out=tuple(knee)),
                      m.sheet("ball", ball, paint_plain(tuple(c * 0.5 for c in look["thigh"]), (30, 24, 24)), weight=0.4),
                      m.sheet("shin", shin, paint_shin(look["tint"], np.linalg.norm(foot - knee))),
                      m.sheet("pad", pad, paint_shin(look["tint"], 1.0), weight=0.8)]
        upper, lower = sp.Node("anim_leg_upper", hip), sp.Node("anim_leg_lower", knee)
        upper.lay(sheets[0], thigh)
        lower.lay(sheets[1], cap, out=tuple(knee))
        lower.lay(sheets[2], ball)
        lower.lay(sheets[3], shin)
        lower.lay(sheets[4], pad)
        for at, along, r, long in thorns:
            lower.lay(spike, sp.cone(at, along, r, long))
        uppers.append(upper)
        lowers.append(lower)
    add_legs(m, uppers, lowers)
    return m


def add_legs(m, uppers, lowers):
    """The legs' nodes under the names they always had: anim_leg_lower, anim_leg_lower.001, ..."""
    for kind in (lowers, uppers):
        for k, n in enumerate(kind):
            n.name = n.name if k == 0 else "%s.%03d" % (n.name, k)
            m.nodes.append(n)


def stomper_leg(hip, knee, foot):
    """The grids of one leg, and its thorns [(place, direction, radius, length), ...]."""
    d, e = knee - hip, foot - knee
    ts = np.linspace(0, 1, 9)
    swell = np.interp(ts, (0, 0.2, 0.55, 1), (0.95, 1.22, 1.32, 1.18)) * (1 + 0.035 * np.sin(np.arange(9) * 2.4))
    thigh = sp.tube(hip + ts[:, None] * d, swell, 12, caps=False)
    # The cap sits over the bend, over both the thigh and the shin.
    axis = unit(unit(d) - unit(e))
    segs = 14
    lobes = 1 + 0.05 * np.sin(np.arange(segs) * 2 * np.pi / segs * 5) + 0.05 * (sp.spread(segs, 31) - 0.5)
    profile = [(0.0, 1.42), (0.20, 1.34), (0.62, 1.16), (1.12, 0.80), (1.48, 0.30), (1.66, -0.12), (1.56, -0.26), (1.05, -0.10), (0.0, 0.10)]
    reach = [np.ones(segs)] * 3 + [1 + (lobes - 1) * k for k in (0.4, 0.8, 1.6, 1.6, 0.5, 0.0)]
    cap = sp.turned(axis, profile, segs, knee, reach, start=(0.0, 1.0, 0.0))
    ball = sp.turned(axis, [(1.18 * math.sin(a), 1.18 * math.cos(a)) for a in np.linspace(0.6, math.pi, 5)], 10, knee, start=(0.0, 1.0, 0.0))
    # The shin: a ring in, a ring out, knobbly, ending above the ground in splinters.
    ankle = foot + np.array((0.0, 0.55, 0.0))
    path = sp.curve([knee, knee + (ankle - knee) * 0.5 - np.array((0.0, 0.2, 0.0)), ankle], 6)
    n = len(path)
    width = np.linspace(1.14, 0.74, n) * (1 + 0.07 * np.where(np.arange(n) % 2 == 0, -1, 1))
    knobs = 1 + 0.10 * (np.random.default_rng(37).random((n, 12)) - 0.5)
    shin = sp.tube(path, width, 12, caps=False, bumps=knobs)
    pad = sp.turned((0, 1, 0), [(0.0, 0.95), (0.70, 0.88), (1.02, 0.30), (1.10, 0.0)], 12, foot,
                    [np.ones(12)] * 2 + [1 + 0.14 * (np.random.default_rng(38).random(12) - 0.5)] * 2, start=e)
    thorns = []
    rnd = sp.spread(200, 39)
    for k in range(18):  # round the shin, thicker to the foot
        i = 1 + int((rnd[k * 4] ** 0.75) * (n - 2))
        j = int(rnd[k * 4 + 1] * 12)
        p = shin[i, j]
        out = unit(p - path[i])
        if out[1] < -0.55:
            continue
        thorns.append((p - out * 0.08, out + unit(e) * (0.5 * rnd[k * 4 + 2]), 0.13 + 0.05 * rnd[k * 4 + 3], 0.28 + 0.17 * rnd[k * 4 + 2]))
    for k in range(9):  # and a crown of them at the foot
        a = 2 * math.pi * (k + 0.5 * rnd[100 + k]) / 9
        out = np.array((math.cos(a), 0.0, math.sin(a)))
        thorns.append((foot + out * 0.80 + np.array((0, 0.42, 0)), out + np.array((0, 0.15 - 0.6 * rnd[110 + k], 0)), 0.17, 0.36 + 0.14 * rnd[120 + k]))
    return thigh, cap, ball, shin, pad, thorns


# --- Strafers --------------------------------------------------------------------------------------------------------

def paint_head(look):
    """A strafer's torso: the size's colour in front, brown eggs behind it, a spongy pale tip."""
    def paint(t):
        p = t.p
        z = p[..., 2] + 0.5 * np.abs(p[..., 0]) + (clouds(p, 1.6, 51) - 0.5) * 0.7
        rear, tip = ramp(0.15, 0.55, z), ramp(2.1, 2.7, z)
        fine, lumps = clouds(p, 4.0, 52), warts(p, 0.55, 53)
        eggs, beads = warts(p, 0.30, 54, 0.68), warts(p, 0.13, 55, 0.55)
        fold = 1 - ramp(0.0, 0.16, np.abs(p[..., 0] + (noise(p, 1.8, 56) - 0.5) * 0.35))  # the crease down its middle
        crease = np.maximum(fold * ramp(0.2, 0.7, t.n[..., 1]), 1 - ramp(0.0, 0.10, np.abs(noise(p, 1.5, 57) - 0.5) * 2)) * (1 - rear) * 0.8
        c = np.asarray(look["head"], float) * (0.66 + 0.55 * fine + 0.16 * lumps)[..., None]
        c = mix(c, (236, 204, 150), ramp(0.55, 1.0, lumps) * 0.18)
        egg = mix((62, 50, 30), (142, 120, 72), eggs * 0.75 + fine * 0.35)
        sponge = mix((96, 84, 52), (168, 152, 104), beads * 0.8 + fine * 0.35)
        c = mix(mix(c, egg, rear), sponge, tip)
        c = mix(c, (44, 26, 18), crease * 0.7)
        height = (0.10 * lumps + 0.05 * fine) * (1 - rear) + 0.09 * eggs * rear * (1 - tip) + 0.05 * beads * tip - 0.06 * crease
        return c, height, 0.45 + 0.3 * rear, under(t.n) * (1 - 0.4 * crease) * (1 - 0.35 * rear * (1 - eggs))
    return paint


def paint_eye(t):
    glint = noise(t.p, 6.0, 61)
    return mix((14, 13, 12), (34, 31, 27), glint), 0.0, 0.12, 1.0


def paint_limb(colour, length, ring, bead=None, deep=0.7):
    """A thin leg in swelling rings; by its end the knee's colour, if given."""
    def paint(t):
        along = t.t * length + (noise(t.p, 1.6, 71) - 0.5) * 0.25
        fold = np.abs(np.sin(along * np.pi / ring))
        fine = clouds(t.p, 6.0, 72)
        gap = (1 - ramp(0.0, 0.6, fold)) * (0.35 + 0.65 * ramp(0.35, 0.6, clouds(t.p, 2.2, 73))) * deep
        c = np.asarray(colour, float) * (0.62 + 0.42 * fine + 0.26 * fold)[..., None]
        if bead is not None:
            c = mix(c, bead, (1 - ramp(0.05, 0.45, t.t)) * 0.85)
        c = mix(c, (30, 24, 18), gap * 0.55)
        return c, 0.05 * deep * fold ** 0.7 + 0.015 * fine, 0.45, under(t.n) * (1 - 0.35 * gap)
    return paint


def paint_bead(colour):
    """A strafer's round knee: glossy, a crease across it, darker below."""
    def paint(t):
        fine = clouds(t.p, 3.0, 81)
        crease = 1 - ramp(0.0, 0.07, np.abs(t.t - 0.62 - 0.05 * np.sin(t.u * 4 * np.pi)))
        c = np.asarray(colour, float) * (0.78 + 0.4 * fine)[..., None]
        c = mix(c, tuple(v * 0.3 for v in colour), crease * 0.7)
        return c, 0.02 * fine - 0.03 * crease, 0.22, under(t.n, 0.6) * (1 - 0.3 * crease)
    return paint


def strafer(tier):
    """A strafer: a coloured head studded with black eyes, a cluster of eggs behind it, high on five thin legs."""
    look = PENTAPOD_TIERS[tier]
    m = sp.Model(tier + "-strafer-pentapod", size=int(1024 * look["share"]), gain=PBR_GAIN)
    pts = torso("strafer-torso", STRAFER_HEIGHT)
    _tris, normals = sp.skin(pts)
    normals = normals.reshape(pts.shape)
    body = m.node("body")
    body.lay(m.sheet("torso", pts, paint_head(look), weight=1.3))
    eye = m.sheet("eye", eye_grid((0, 0, 0), (0, 1, 0), 0.2), paint_eye, weight=1.0)
    spots, faces = scattered(pts, normals, lambda p, n: p[2] < 0.1 and n[1] > -0.1, 0.62, 21, 13)
    for k, (p, n) in enumerate(zip(spots, faces)):
        body.lay(eye, eye_grid(p, n, 0.12 + 0.10 * ((k * 0.618) % 1.0)))

    sheets = None
    uppers, lowers = [], []
    for hip, knee, foot in joints(STRAFER_LEGS, STRAFER_KNEE, hip_height("strafer-torso", STRAFER_HEIGHT)):
        thigh, bead, shin = strafer_leg(hip, knee, foot)
        if sheets is None:
            sheets = [m.sheet("thigh", thigh, paint_limb(look["limb"], np.linalg.norm(knee - hip), 0.34)),
                      m.sheet("bead", bead, paint_bead(look["bead"])),
                      m.sheet("shin", shin, paint_limb((172, 150, 126), np.linalg.norm(foot - knee), 0.9, look["bead"], 0.12))]
        upper, lower = sp.Node("anim_leg_upper", hip), sp.Node("anim_leg_lower", knee)
        upper.lay(sheets[0], thigh)
        lower.lay(sheets[1], bead)
        lower.lay(sheets[2], shin)
        uppers.append(upper)
        lowers.append(lower)
    add_legs(m, uppers, lowers)
    return m


def eye_grid(at, along, r):
    """Half a ball that stands out of the skin."""
    return sp.turned(along, [(r * 1.0, -0.25 * r), (r * 0.92, 0.32 * r), (r * 0.55, 0.78 * r), (0.0, 0.95 * r)], 9, at)


def strafer_leg(hip, knee, foot):
    d = knee - hip
    ts = np.linspace(0, 1, 13)
    thigh = sp.tube(hip + ts[:, None] * d, np.interp(ts, (0, 0.5, 1), (0.40, 0.38, 0.31)) * (1 + 0.07 * np.where(np.arange(13) % 2, 1, -1)), 10, caps=False)
    axis = unit(unit(d) - unit(foot - knee))
    bead = sp.turned(axis, [(0.47 * math.sin(a), 0.47 * math.cos(a)) for a in np.linspace(0, math.pi, 8)], 12, knee, start=(0.0, 1.0, 0.0))
    tip = foot + np.array((0.0, 0.04, 0.0))
    path = sp.curve([knee, knee + (tip - knee) * 0.5 + np.array((0.0, 0.15, 0.0)), tip], 4)
    shin = sp.tube(path, np.interp(np.linspace(0, 1, len(path)), (0, 0.18, 0.9, 1), (0.27, 0.19, 0.11, 0.05)), 8, caps=False)
    return thigh, bead, shin


# --- The shell a stomper leaves ---------------------------------------------------------------------------------------

UP = np.array((0.0, 0.462, -0.691))  # a step of 1 up Factorio's screen, square to its view
COS_P, SIN_P = math.cos(math.radians(48)), math.sin(math.radians(48))
VIEW = np.array((0.0, SIN_P, COS_P))


class Shell:
    """The dome of a dead stomper's shell at stomper_scale 1: its outline on Factorio's screen is the picture's
    (stomper_shell_data.py)."""

    def __init__(self, segs=60, rows=22):
        self.cx, self.cu = shell_data.CENTRE
        self.size = np.array((3.3, 2.1, 2.75)) / 1.76  # x, y, z
        self.y0 = 0.34 * self.size[1]
        self.z0 = -(self.cu - COS_P * self.y0)
        a = 2 * np.pi * np.arange(segs) / segs
        e = np.linspace(-0.5, math.pi / 2, rows)
        dome = np.stack([self.cx + self.size[0] * np.cos(e)[:, None] * np.cos(a), np.broadcast_to((self.y0 + self.size[1] * np.sin(e))[:, None], (rows, segs)),
                         self.z0 + self.size[2] * np.cos(e)[:, None] * np.sin(a)], -1)
        self.bins = len(shell_data.OUTLINE)
        angle, reach = self.polar(dome)
        k = (angle / (2 * np.pi) * self.bins).astype(int) % self.bins
        own = np.zeros(self.bins)
        np.maximum.at(own, k.reshape(-1), reach.reshape(-1))
        filled = np.nonzero(own > 0)[0]
        self.ratio = np.asarray(shell_data.OUTLINE) / np.interp(np.arange(self.bins), filled, own[filled], period=self.bins)
        pts = self.fit(dome)
        self.normals = self.outward(pts)
        self.pts = pts

    @staticmethod
    def screen(p):
        return p[..., 0], -p[..., 2] + COS_P * p[..., 1]

    def polar(self, p):
        x, u = self.screen(p)
        return np.arctan2(u - self.cu, x - self.cx) % (2 * np.pi), np.hypot(x - self.cx, u - self.cu)

    def fit(self, p):
        """Moves points in the screen's plane until the outline is the picture's."""
        angle, _reach = self.polar(p)
        ratio = np.interp(angle / (2 * np.pi) * self.bins - 0.5, np.arange(self.bins), self.ratio, period=self.bins)
        x, u = self.screen(p)
        return p + np.array((1.0, 0.0, 0.0)) * ((x - self.cx) * (ratio - 1))[..., None] + UP * ((u - self.cu) * (ratio - 1))[..., None]

    def outward(self, p):
        n = (p - np.array((self.cx, self.y0, self.z0))) / self.size ** 2
        return n / np.linalg.norm(n, axis=-1, keepdims=True)

    def shown(self, p, n):
        """Where on the picture a place is; the far side, which it doesn't show, as the near one turned half round."""
        x, u = self.screen(p)
        far = (n @ VIEW) < 0
        return np.stack([np.where(far, 2 * self.cx - x, x), np.where(far, 2 * self.cu - u, u), np.zeros(x.shape)], -1)

    def under(self, x, u):
        """The place on the near side under a mark in the picture."""
        near = (self.normals @ VIEW) > 0.05
        p = self.pts[near]
        sx, su = self.screen(p)
        return p[np.argmin((sx - x) ** 2 + (su - u) ** 2)]


def stomper_shell(tier):
    """The shell: a lumpy dome of dark violet-grey armour, spikes round its rim and over its back, pits and a long crack,
    one side of it in the size's colour."""
    look = PENTAPOD_TIERS[tier]
    m = sp.Model(tier + "-stomper-shell", size=int(1024 * look["share"]), gain=PBR_GAIN)
    s = Shell()
    ss = SHELL_SCALE
    knobs = np.array([(x, u, 0.0) for x, u, _r, _b in shell_data.KNOBS])
    pits = np.array([(x, u, 0.0) for x, u, _r in shell_data.PITS])
    # The coloured half has rows of pits: more of them than the few the picture's fit found.
    extra, _n = scattered(np.concatenate([s.pts, s.pts[:, :1]], 1), np.concatenate([s.normals, s.normals[:, :1]], 1),
                          lambda p, n: p[0] < 0.1 and n[1] > 0.05, 0.40, 71)
    groove = np.array(chain(shell_data.GROOVES))
    plates, _n = scattered(np.concatenate([s.pts, s.pts[:, :1]], 1), np.concatenate([s.normals, s.normals[:, :1]], 1), lambda p, n: n[1] > -0.2, 0.95, 72)

    # Knobs raise the ground they stand on; the crack cuts in.
    seen = s.shown(s.pts, s.normals)
    d, _i = sp.near(seen, knobs)
    cut, _i = sp.near(seen, groove)
    push = 0.10 * np.exp(-(d / 0.13) ** 2) - 0.07 * np.exp(-(cut / 0.08) ** 2) + 0.05 * (sp.clouds(s.pts, 3.0, 72) - 0.5)
    pts = s.pts + s.normals * push[..., None]
    pts[..., 1] = np.maximum(pts[..., 1], -0.26)
    pts = np.concatenate([pts, pts[:, :1]], 1) * ss
    pts[-1] = pts[-1].mean(0)

    def paint(t):
        q = t.p / ss
        where = s.shown(q, t.n)
        d, _k = sp.near(where, knobs)
        knob = 1 - ramp(0.02, 0.11, d)
        bent = q + (np.stack([noise(q, 3.0, 73), noise(q, 3.0, 79), noise(q, 3.0, 80)], -1) - 0.5) * 0.22
        edge = np.minimum(sp.near(where + (noise(q, 6.0, 73) - 0.5)[..., None] * 0.06, groove)[0] + 0.01, sp.cells(bent, plates)[0] * 0.8 + 0.4 * ramp(-0.1, -0.6, q[..., 0]))
        crack = 1 - ramp(0.018, 0.060, edge)
        rim = 1 - ramp(0.05, 0.26, edge)
        hole_at = np.minimum(sp.near(where, pits)[0], sp.near(q, extra)[0])
        hole = 1 - ramp(0.035, 0.06, hole_at)
        big, fine, grit = clouds(q, 1.8, 74), clouds(q, 8.0, 75), noise(q, 46.0, 76)
        beads = warts(q, 0.10, 77)
        side = ramp(-0.30, 0.60, -(q[..., 0] - 0.10) * 0.9 + (big - 0.5) * 3.4 + (fine - 0.5) * 1.2)
        c = mix((62, 54, 56), (112, 100, 102), ramp(0.28, 0.75, fine + 0.15 * (grit - 0.5)))
        c = mix(c, np.asarray(look["shell"], float) * 0.95, side * ramp(0.28, 0.62, fine * 0.75 + big * 0.35) * 0.92)
        c = mix(c, CRUST, 0.32 * ramp(0.58, 0.95, grit))
        c = mix(c, (150, 138, 136), knob * 0.45 + beads * 0.22 + rim * 0.25)
        c = mix(c * (0.72 + 0.5 * fine)[..., None], CRACK, np.maximum(crack, hole) * 0.95)
        height = (0.05 * knob + 0.022 * beads + 0.012 * grit + 0.03 * fine - 0.07 * hole - 0.09 * crack) * ss
        return c, height, 0.84 - 0.35 * hole, under(t.n, 0.45) * (1 - 0.55 * np.maximum(crack, hole))

    body = m.node("body")
    body.lay(m.sheet("dome", pts, paint, disc=True))
    spike = m.sheet("spike", sp.cone((0, 0, 0), (0, 1, 0), 0.16, 0.5), paint_spike, weight=1.2)

    def stand(root, tip, r):
        root, tip = np.asarray(root) * ss, np.asarray(tip) * ss
        body.lay(spike, sp.cone(root, tip - root, r * ss, np.linalg.norm(tip - root)))

    for x0, u0, x1, u1, width in shell_data.SPIKES:  # round the rim, where the picture's outline has them
        if math.hypot(x1 - x0, u1 - u0) < 0.1:
            continue
        root = s.under(x0, u0)
        tip = root + np.array((x1 - x0, 0, 0)) + UP * (u1 - u0)
        stand(root - unit(tip - root) * 0.1, tip, max(0.07, min(width, 0.12)))
    # Over the back a spike on the brighter knobs, on both sides, and a row along the rim.
    for k, (x, u, _r, _b) in enumerate(sorted(shell_data.KNOBS, key=lambda v: -v[3])[:46]):
        p = s.under(x, u)
        for q in (p, np.array((2 * s.cx - p[0], p[1], 2 * s.z0 - p[2])))[: 2 if k % 2 == 0 else 1]:
            q = s.fit(q) if q is not p else p
            n = s.outward(q)
            stand(q - n * 0.03, q + n * (0.125 + 0.03 * (k % 4)), 0.066 + 0.010 * (k % 3))
    count = 26
    rnd = sp.spread(count * 2, 78)
    for k in range(count):
        i, j = (3 if k % 2 else 5), int((k + 0.6 * rnd[k]) / count * s.pts.shape[1]) % s.pts.shape[1]
        p, n = s.pts[i, j], s.normals[i, j]
        stand(p - n * 0.04, p + n * (0.12 + 0.10 * rnd[count + k]) - np.array((0, 0.05, 0)), 0.095)
    return m


def chain(dots, step=0.03):
    """The crack's dots joined to their nearest neighbours, a point every `step`."""
    dots = [np.array((x, u, 0.0)) for x, u in dots]
    out = list(dots)
    for a in dots:
        for b in sorted((q for q in dots if q is not a), key=lambda q: np.linalg.norm(q - a))[:2]:
            long = np.linalg.norm(b - a)
            if long < 0.42:
                out += [a + (b - a) * t for t in np.arange(0, 1, step / long)]
    return out


# --- What they leave --------------------------------------------------------------------------------------------------

def paint_slack(tint):
    """A stomper's emptied leg: skin in fine lines across it like a shell's, violet grey and ochre by turns, purple stains,
    dark at its edges and torn end; a cast of the size's colour in the ochre."""
    def paint(t):
        p = t.p
        v = np.abs(t.u * 2 - 1)
        along = t.t * 8.0 + 1.3 * v * v + (clouds(p, 0.6, 91) - 0.5) * 3.2 + (noise(p, 2.4, 92) - 0.5) * 0.35
        band = noise(np.stack([along * 2.1, along * 0, along * 0], -1), 1.0, 90)
        line = np.abs(np.sin(along * np.pi / 0.21))
        big, fine = clouds(p, 0.8, 93), clouds(p, 5.0, 94)
        ochre = ramp(0.35, 0.75, band) * ramp(0.30, 0.62, big) * (1 - 0.5 * v)
        c = mix((100, 86, 90), mix((142, 126, 90), tint, np.float64(0.35)), ochre)
        c = mix(c, (92, 54, 84), ramp(0.56, 0.76, clouds(p, 0.9, 95)) * 0.8 + (1 - line) * 0.20 * ochre)
        dark = 0.6 * ramp(0.72, 1.0, v) + 0.45 * ramp(0.84, 1.0, t.t)
        c = mix(c * (0.55 + 0.62 * fine + 0.10 * line)[..., None], (50, 36, 46), dark)
        fold = np.abs(noise(np.stack([t.u * 7, t.t * 1.6, t.t * 0], -1), 1.0, 89) - 0.5) * 2  # the long creases it fell into
        crease = 1 - ramp(0.0, 0.22, fold)
        c = mix(c, (54, 42, 50), crease * 0.45)
        return c, 0.02 * line + 0.05 * fine + 0.12 * big - 0.14 * crease, 0.5, under(t.n, 0.55) * (1 - 0.35 * crease)
    return paint


def paint_middle(tint):
    """The flat middle the shell lies on: dark torn flesh, crusts in the size's colour round it."""
    def paint(t):
        p = t.p
        fine, lumps, beads = clouds(p, 3.5, 96), warts(p, 0.75, 97, 0.6), warts(p, 0.28, 98)
        patch = ramp(0.48, 0.66, clouds(p, 0.9, 99))
        c = mix((58, 40, 52), (110, 84, 98), lumps * 0.7 + fine * 0.4)
        c = mix(c, tint, patch * 0.75)
        c = mix(c, (138, 126, 124), beads * 0.35 * patch) * (0.62 + 0.6 * fine)[..., None]
        return c, 0.14 * lumps + 0.05 * beads + 0.05 * fine, 0.5, under(t.n) * (0.7 + 0.3 * lumps)
    return paint


def slack_arm(angle, seed, reach):
    """One emptied leg on the ground, from under the middle outward: an arched sheet, collapsing to its torn end."""
    rnd = np.random.default_rng(seed)
    rows, cols = 12, 11
    bend, sag = (rnd.random() - 0.5) * 1.1, 0.5 + 0.5 * rnd.random()
    out = []
    phase = rnd.random(3) * 6.28
    for i in range(rows):
        t = i / (rows - 1)
        half = np.interp(t, (0, 0.25, 0.6, 0.88, 1), (1.7, 1.95, 1.75, 1.45, 1.15)) * (1 + 0.10 * math.sin(t * 7 + phase[2]))
        tall = np.interp(t, (0, 0.2, 0.55, 0.85, 1), (0.25, 0.80, 0.95, 0.65, 0.22)) * (0.75 + 0.5 * sag)
        side = bend * t * t * 1.6
        row = []
        for j in range(cols):
            v = j / (cols - 1) * 2 - 1
            r = 1.2 + (reach - 1.2) * t
            if i == rows - 1:
                r += 0.75 * (rnd.random() - 0.65) + 0.35 * abs(v)  # the torn end
            arch = max(0.0, 1 - abs(v) ** 2.4) ** 0.6
            fold = 0.30 * math.sin(v * 5.0 + phase[0] + t * 3.0) * t + 0.14 * math.sin(t * 9 + phase[1])
            h = tall * arch * (1 + fold) + (0.03 if abs(v) < 1 else 0.0)
            if t > 0.8:
                h += 0.5 * (t - 0.8) / 0.2 * max(0.0, v * (1 if phase[2] > 3.14 else -1)) * sag  # one corner curls up
            row.append((side + v * half, max(h, 0.0), -r))
        out.append(row)
    return sp.turn_y(np.array(out), angle)


def stomper_corpse(tier):
    """A dead stomper: a starfish of five slack legs round a flat middle, low enough for its shell to lie on."""
    look = PENTAPOD_TIERS[tier]
    # (60 texels a tile, about Factorio's: it lies flat, and for a minute only)
    m = sp.Model(tier + "-stomper-pentapod-corpse", size=int(768 * look["share"]), material="flesh_pentapod_corpse", gain=FACTORIO_GAIN)
    body = m.node("body")
    sheets = []
    rnd = sp.spread(20, 101)
    for k, (_mount, (gx, gy)) in enumerate(STOMPER_LEGS):
        angle = math.atan2(-gx, -gy) + (rnd[k] - 0.5) * 0.3
        arm = slack_arm(angle, 110 + k % 3, 8.0 + 1.3 * rnd[5 + k])
        if k < 3:
            sheets.append(m.sheet("arm %d" % k, arm, paint_slack(look["tint"]), out="up", closed=False, weight=0.8))
        body.lay(sheets[k % 3], arm, out="up")
    segs = 20
    wave = 1 + 0.16 * (np.random.default_rng(120).random((6, segs)) - 0.5)
    middle = sp.turned((0, 1, 0), [(3.0, 0.0), (2.7, 0.45), (2.0, 0.78), (1.1, 0.88), (0.45, 0.80), (0.0, 0.82)], segs, (0, 0, 0), wave)
    middle[-1] = middle[-1].mean(0)
    body.lay(m.sheet("middle", middle, paint_middle(look["tint"]), out="up", disc=True))
    spike = m.sheet("spike", sp.cone((0, 0, 0), (0, 1, 0), 0.16, 0.5), paint_spike, weight=0.8)
    for k in range(16):  # splinters of the armour, still round it
        a = 2 * math.pi * (k + 0.7 * rnd[k % 20]) / 16
        out = np.array((math.cos(a), 0.0, math.sin(a)))
        body.lay(spike, sp.cone(out * (2.35 + 0.35 * rnd[(k * 7) % 20]) + np.array((0, 0.45, 0)), out + np.array((0, 0.5 + 0.6 * rnd[(k * 3) % 20], 0)), 0.2,
                                0.5 + 0.35 * rnd[(k * 5) % 20]))
    return m


def paint_dead_head(look):
    """A strafer's collapsed head: a last trace of its colour in front (the grid's first rows), grey olive behind, dark holes."""
    def paint(t):
        p = t.p
        fine, lumps, beads = clouds(p, 3.2, 131), warts(p, 0.62, 132, 0.6), warts(p, 0.16, 133)
        rear = ramp(-0.35, 0.65, p[..., 2] + (clouds(p, 1.4, 134) - 0.5) * 1.2)
        hole = ramp(0.35, 0.6, warts(p + 7.3, 0.62, 135, 0.42)) * (1 - 0.6 * rear)
        c = mix(look["dead"], (122, 114, 86), rear) * (0.60 + 0.55 * fine + 0.2 * lumps)[..., None]
        c = mix(c, (164, 152, 118), beads * 0.3)
        c = mix(c, (34, 25, 20), hole * 0.9)
        return c, 0.09 * lumps + 0.02 * beads - 0.10 * hole, 0.6, under(t.n) * (1 - 0.5 * hole)
    return paint


def paint_ooze(t):
    fine = clouds(t.p, 5.0, 141)
    return mix((96, 44, 14), (190, 98, 28), fine), 0.02 * fine, 0.25, 0.9


# A strafer's dead legs, each: the way it leaves the body (degrees from the front, clockwise), then its bends: how far on, how far
# aside (tiles).
DEAD_LEGS = [(-142, [(1.7, 0.15), (3.0, -0.45), (4.2, -0.2)]), (-82, [(2.0, 0.2), (3.4, 0.45), (3.9, 1.9)]), (-30, [(1.8, -0.25), (2.9, -1.0), (4.0, -1.3)]),
             (50, [(1.9, 0.3), (3.2, -0.2), (4.4, -1.25), (5.4, -1.1)]), (150, [(1.7, -0.15), (3.0, 0.4), (4.3, 0.3)])]


def strafer_corpse(tier):
    """A dead strafer: its head sunk together, five bent legs flat on the ground."""
    look = PENTAPOD_TIERS[tier]
    m = sp.Model(tier + "-strafer-pentapod-corpse", size=int(768 * look["share"]) // 4 * 4, material="flesh_pentapod_corpse", gain=FACTORIO_GAIN)
    body = m.node("body")
    # The head: rings from its front (north) to its limp tip, sunk to a third of their height.
    rows = []
    segs = 18
    rough = np.random.default_rng(150).random((12, segs)) - 0.5
    for i, z in enumerate(np.linspace(-1.75, 2.35, 12)):
        t = i / 11
        half = np.interp(t, (0, 0.06, 0.2, 0.45, 0.7, 0.92, 1), (0.0, 0.85, 1.30, 1.35, 0.95, 0.48, 0.0))
        tall = np.interp(t, (0, 0.06, 0.2, 0.45, 0.7, 0.92, 1), (0.0, 0.42, 0.78, 0.92, 0.72, 0.62, 0.35))
        a = 2 * np.pi * np.arange(segs) / segs - np.pi / 2
        k = 1 + 0.16 * rough[i]
        ring = np.stack([0.25 * math.sin(t * 3.0) + np.cos(a) * half * k, np.maximum(tall * 0.42 + np.sin(a) * tall * 0.62 * k, 0.0), np.full(segs, z)], -1)
        rows.append(np.concatenate([ring, ring[:1]]))
    head = np.array(rows)
    body.lay(m.sheet("head", head, paint_dead_head(look), weight=1.2))
    sheet = None
    for degrees, bends in DEAD_LEGS:
        a = math.radians(degrees)
        on, aside = np.array((math.sin(a), 0.0, -math.cos(a))), np.array((math.cos(a), 0.0, math.sin(a)))
        points = [on * 0.55 + np.array((0, 0.45, 0))] + [on * f + aside * s + np.array((0, 0.30 - 0.05 * k, 0)) for k, (f, s) in enumerate(bends)]
        path = sp.curve(points, 12 // len(bends))
        assert len(path) == 13
        wide = np.interp(np.linspace(0, 1, 13), (0, 0.3, 0.85, 1), (0.46, 0.42, 0.28, 0.13)) * (1 + 0.05 * np.where(np.arange(13) % 2, 1, -1))
        path[:, 1] = np.maximum(path[:, 1], wide * 0.9)
        leg = sp.tube(path, wide, 9, flat=0.85)
        if sheet is None:
            sheet = m.sheet("leg", leg, paint_limb((152, 142, 120), 5.4, 0.62, None, 0.45))
        body.lay(sheet, leg)
    segs = 16
    jag = 1 + 0.55 * (np.random.default_rng(160).random((2, segs)) - 0.5)
    pool = sp.turned((0, 1, 0), [(1.55, 0.02), (0.0, 0.035)], segs, (0.1, 0, -0.45), [jag[0], jag[1]])
    body.lay(m.sheet("ooze", pool, paint_ooze, out="up", disc=True, weight=0.6))
    return m


# --- Egg rafts --------------------------------------------------------------------------------------------------------

def spawner(name):
    """[(material, places, normals, limb and weight, colour, shade, triangles), ...]: the membrane and the sacs."""
    relief = RELIEFS[name]
    columns = np.array(relief["columns"], float)  # x, middle z, half depth, height
    sacs = [np.array(b, float) for b in relief["bulbs"][:12]]
    for s in sacs:
        s[3] *= SAC_SWELL  # the pictures' heaps are mostly sac

    # The membrane: half rings east to west, in strings; the picture's steps from one column to the next taken off.
    for _ in range(3):
        columns[1:-1, 1:] = 0.5 * columns[1:-1, 1:] + 0.25 * (columns[:-2, 1:] + columns[2:, 1:])
    ends = np.minimum(np.arange(len(columns)), np.arange(len(columns))[::-1])
    columns[:, 2:] *= np.sqrt(np.clip((ends[:, None] + 0.6) / (len(columns) * 0.16), 0, 1))  # (it runs out at both ends)
    segs = 20
    a = np.pi * np.arange(segs + 1) / segs
    pts = np.stack([np.broadcast_to(columns[:, :1], (len(columns), segs + 1)), columns[:, 3:4] * np.sin(a) - 0.1,
                    columns[:, 1:2] + columns[:, 2:3] * np.cos(a)], -1)
    pts = np.concatenate([np.stack([pts[:1].mean((0, 1))] * (segs + 1))[None], pts, np.stack([pts[-1:].mean((0, 1))] * (segs + 1))[None]])
    tris, normals = sp.skin(pts, "up")
    strings = sp.clouds(pts * np.array((1.0, 2.2, 1.0)), 2.6, 171) - 0.5
    pts = pts + normals.reshape(pts.shape) * (0.30 * strings * ramp(-0.1, 0.15, pts[..., 1]))[..., None]
    tris, normals = sp.skin(pts, "up")
    p = pts.reshape(-1, 3)
    d = np.min([np.linalg.norm(p - s[:3], axis=1) / s[3] for s in sacs], axis=0)
    gold = ramp(0.40, 0.62, sp.clouds(p * np.array((1.0, 2.6, 1.0)), 2.3, 172))
    colour = mix(mix(MEMBRANE, MEMBRANE_GOLD, gold * 0.5), SAC, (1 - ramp(1.0, 1.35, d)) * 0.5)
    colour = colour * (0.60 + 0.80 * sp.clouds(p, 4.5, 173))[..., None]
    colour = colour * (1 - 0.5 * ramp(0.56, 0.68, sp.clouds(p, 6.5, 174)))[..., None]  # the holes between the strings
    shade = (0.62 + 0.38 * ramp(-0.05, 0.6, p[:, 1])) * (0.70 + 0.30 * ramp(0.95, 1.3, d))
    parts = [("flesh_puff", p, normals, np.zeros((len(p), 2)), colour, shade, tris)]

    # The sacs: glossy, lighter on top, a dark spot where the wriggler shows through; the listed ones breathe.
    grids = [(s[:3], s[3], k + 1.0) for k, s in enumerate(sacs)]
    grids += [(q, r, 0.0) for q, r in small_sacs(name, pts, normals.reshape(pts.shape), sacs)]
    for k, (at, r, limb) in enumerate(grids):
        n = 14 if r > 0.3 else 10
        rows = [(r * math.sin(b), r * 0.95 * math.cos(b)) for b in np.linspace(0, math.pi, 9 if r > 0.3 else 6)]
        wobble = 1 + 0.05 * (np.random.default_rng(180 + k).random((len(rows), n)) - 0.5)
        ball = sp.turned((0.0, 1.0, 0.0), rows, n, at, wobble)
        t, nn = sp.skin(ball, tuple(at))
        q = ball.reshape(-1, 3)
        top = ramp(-0.5, 0.9, nn[:, 1])
        web = ramp(0.55, 0.72, sp.clouds(q * np.array((1.0, 2.0, 1.0)), 3.2, 190 + k)) * (1 - 0.5 * top)
        spot = 1 - ramp(0.25, 0.75, np.linalg.norm(nn - unit((0.15, 0.55, 0.8)), axis=1))
        c = mix(mix(SAC, SAC_LIGHT, top * 0.8), MEMBRANE_GOLD, web * 0.7) * (0.72 + 0.5 * sp.clouds(q, 4.0, 210 + k))[..., None]
        c = mix(c, (34, 50, 18), spot * 0.55)
        weight = np.stack([np.full(len(q), limb), np.full(len(q), 1.0 if limb else 0.0)], -1)
        parts.append(("flesh_egg", q, nn, weight, c, 0.6 + 0.4 * ramp(-0.8, 0.4, nn[:, 1]), t))
        if r > 0.2:
            parts += strands(np.array(at, float), r, limb, 6 if r > 0.3 else 3, 300 + k)
    for part in parts:  # nothing sinks further than tools/models/specs.py lets it
        part[1][:, 1] = np.maximum(part[1][:, 1], -0.12)
    return parts


SAC_SWELL = 1.14


def strands(at, r, limb, count, seed):
    """Strings of membrane drawn over a sac, thick at their ends and thin over the top; they breathe with it."""
    rng = np.random.default_rng(seed)
    out, steps = [], 9
    for _ in range(count):
        heading = rng.uniform(0, 2 * math.pi)
        flat = np.array((math.cos(heading), 0.0, math.sin(heading)))
        side = np.array((-flat[2], 0.0, flat[0]))
        off, phase = rng.uniform(-0.5, 0.5), rng.uniform(0, 6.3)
        points, normals = [], []
        for i, b in enumerate(np.linspace(-1.9, 1.9, steps)):
            lean = off + 0.22 * math.sin(phase + 2.6 * b)
            n = unit(np.array((0.0, math.cos(b) * math.cos(lean), 0.0)) + flat * math.sin(b) * math.cos(lean) + side * math.sin(lean))
            along = unit(flat * math.cos(b) + np.array((0.0, -math.sin(b), 0.0)))
            across = unit(np.cross(n, along))
            wide = r * (0.05 + 0.16 * abs(b / 1.9) ** 2)
            centre = at + n * r * 1.02 * np.array((1.0, 0.95, 1.0))
            for way, lift in ((-across, 0.0), (n, 0.7), (across, 0.0)):
                points.append(centre + way * wide * (1.0 if lift == 0.0 else lift))
                normals.append(unit(n + way * 0.6))
        points, normals = np.array(points), np.array(normals)
        points[:, 1] = np.maximum(points[:, 1], -0.1)  # a string ends at the ground
        tris = []
        for i in range(steps - 1):
            for j in (0, 1):
                a, b2, c, d = 3 * i + j, 3 * i + j + 1, 3 * i + 3 + j, 3 * i + 4 + j
                tris += [(a, c, b2), (b2, c, d)]
        colour = mix(MEMBRANE, MEMBRANE_GOLD, sp.clouds(points * 2.0, 2.6, seed)) * (0.9 + 0.35 * sp.clouds(points, 5.0, seed + 1))[..., None]
        weight = np.stack([np.full(len(points), limb), np.full(len(points), 1.0 if limb else 0.0)], -1)
        shade = 0.7 + 0.3 * ramp(-0.05, 0.6, points[:, 1])
        out.append(("flesh_puff", points, normals, weight, colour, shade, np.array(tris)))
    return out


def small_sacs(name, pts, normals, sacs):
    """More, smaller ones between the listed sacs, which don't move: the pictures' heaps are thick with them."""
    ring = np.concatenate([pts, pts[:, :1]], 1), np.concatenate([normals, normals[:, :1]], 1)

    def free(p, n):
        return n[1] > 0.15 and p[1] > 0.12 and all(np.linalg.norm(p - s[:3]) > s[3] * 1.15 for s in sacs)

    many, r0 = (16, 0.17) if name == "gleba-spawner" else (5, 0.12)
    places, _n = scattered(*ring, free, r0 * 2.6, 200, many)
    r = r0 * (0.7 + 0.9 * sp.spread(len(places), 201))
    return list(zip(places, r))


def save_spawner(name, path):
    """Written as part_colors.py stores a creature's colours: TEXCOORD_0 the limb, _1 no worn edges, _2 and _3 seen from
    everywhere, _4 and _5 the colour (linear, a quarter) and its share, COLOR_0 white with the shade."""
    import part_colors as pc
    prims, materials = [], []
    looks = {"flesh_puff": 0.7, "flesh_egg": 0.28}
    whole = {}
    for part in spawner(name):
        whole.setdefault(part[0], []).append(part[1:])
    for material, parts in whole.items():
        base, joined = 0, [[], [], [], [], [], []]
        for p, n, limb, colour, shade, tris in parts:
            for k, a in enumerate((p, n, limb, colour, shade, tris + base)):
                joined[k].append(a)
            base += len(p)
        p, n, limb, colour, shade, tris = (np.concatenate(j) for j in joined)
        linear = pc.srgb_to_linear(np.clip(colour, 0, 255) / 255.0)
        stored = np.concatenate([linear / pc.RANGE, np.full((len(p), 1), pc.SHARE)], 1)
        stored = np.round(np.clip(stored, 0, 1) * 65535).astype("<u2")
        ones = np.ones((len(p), 2))
        prims.append({"material": len(materials), "indices": tris.reshape(-1), "attributes": {
            "POSITION": p, "NORMAL": n, "TEXCOORD_0": limb, "TEXCOORD_1": np.tile([0.0, 0.5], (len(p), 1)), "TEXCOORD_2": ones, "TEXCOORD_3": ones,
            "COLOR_0": np.concatenate([np.ones((len(p), 3)), shade[:, None]], 1), "TEXCOORD_4": stored[:, :2], "TEXCOORD_5": stored[:, 2:]}})
        mean = linear.mean(0)
        materials.append({"doubleSided": True, "name": material, "pbrMetallicRoughness": {
            "baseColorFactor": [float(c) for c in mean] + [1.0], "metallicFactor": 0.0, "roughnessFactor": looks[material]}})
    if path:
        sp.write_glb(path, [{"name": "body", "pivot": (0.0, 0.0, 0.0), "prims": prims}], materials, [], GENERATOR)
    return sum(len(q["indices"]) // 3 for q in prims), prims


# --- All of them ------------------------------------------------------------------------------------------------------

KINDS = {"stomper-pentapod": stomper, "strafer-pentapod": strafer, "stomper-shell": stomper_shell,
         "stomper-pentapod-corpse": stomper_corpse, "strafer-pentapod-corpse": strafer_corpse}
NAMES = ["%s-%s" % (tier, kind) for kind in KINDS for tier in PENTAPOD_TIERS] + ["gleba-spawner", "gleba-spawner-small"]


def build(name, path=None):
    """Builds one, writes it to `path` if given: (triangles, least corner, greatest corner)."""
    if name.startswith("gleba-spawner"):
        count, prims = save_spawner(name, path)
        p = np.concatenate([q["attributes"]["POSITION"] for q in prims])
        return count, p.min(0), p.max(0)
    tier, kind = name.split("-", 1)
    m = KINDS[kind](tier)
    scale = PENTAPOD_TIERS[tier]["scale"]
    if path:
        m.save(path, scale, GENERATOR, plain=kind.endswith("-corpse"))
    return (m.triangles(),) + m.box(scale)


def main():
    args = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    args.add_argument("names", nargs="*")
    args.add_argument("--out", default=PACK)
    args.add_argument("--check", action="store_true")
    o = args.parse_args()
    over = 0
    for name in o.names or NAMES:
        path = None if o.check else os.path.join(o.out, name + ".glb")
        count, low, high = build(name, path)
        budget = BUDGETS[name] if name in BUDGETS else BUDGETS[name.split("-", 1)[1]]
        over += count > budget
        print("%-32s %5d triangles%s  %s .. %s%s" % (name, count, " OVER %d" % budget if count > budget else "", np.round(low, 2), np.round(high, 2),
                                                     "" if o.check else "  %d KB" % (os.path.getsize(path) // 1024)))
    return 1 if over else 0


if __name__ == "__main__":
    sys.exit(main())
