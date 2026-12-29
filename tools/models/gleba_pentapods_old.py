"""Gleba's strafers, stompers, their shells and the egg rafts as they were before gleba_pentapods.py, in Blender. Written as
`<name>-old.glb`, which `--pentapod-models=old` draws, never over the present ones; space_skin.py gives them their colours.

    blender --background --factory-startup --python tools/models/build.py -- big-stomper-pentapod-old ...
"""

import math

import bmesh
from mathutils import Vector

import kit
import stomper_shell_data
from kit import Part, model
from space_kit import COS_P, SIN_P, blob, profile_loft, stalk


# ---------------------------------------------------------------------------------------------
# Strafers and stompers, small to big. Their five legs are separate entities in Factorio that step on
# their own (the bridge sends their feet, `legs`): each leg here is an upper part (`anim_leg_upper`, pivot at the hip) and a lower part
# (`anim_leg_lower`, pivot at the knee) standing in its rest pose, which the client bends between
# hip, knee and wherever the foot stands (vehicle_anim.gd), as Factorio stretches its leg
# sprites. The torsos are lofted through rings measured from their 64 rotation frames
# (creature_hull.py, creature_profiles.py), lifted by the prototype's `height`. Tiers are the big
# one scaled as Factorio scales their sprites and legs (small 0.5625, medium 0.75), each its own
# model since the legs' parts carry their own transforms.

kit.MATERIALS.update({
    "flesh_shell_light": ("8a7f80", 0.75, 0.0, None, 0),
    "flesh_shell_dark": ("4e4646", 0.8, 0.0, None, 0),
    "flesh_shell_husk": ("383234", 0.85, 0.0, None, 0),  # a dead stomper's shell, darker than the living one
    # Stomper legs, from its leg sprites under their tint: the thigh dark purple at the hip,
    # ribbed ochre towards the knee; the knee and shin warty red-brown; the foot a dark pad.
    "flesh_stomper_hip": ("2a1a1a", 0.7, 0.0, None, 0),
    "flesh_stomper_thigh": ("4a3a2a", 0.7, 0.0, None, 0),
    "flesh_stomper_knee": ("4a4038", 0.75, 0.0, None, 0),
    "flesh_stomper_shin": ("3a2c28", 0.75, 0.0, None, 0),
    "flesh_stomper_foot": ("2c2c22", 0.8, 0.0, None, 0),
    # Strafer: olive flesh, glossy black eyes; legs olive-brown.
    "flesh_olive_dark": ("4e4534", 0.7, 0.0, None, 0),
    "flesh_olive_light": ("7e7455", 0.7, 0.0, None, 0),
    "flesh_eye": ("1a1816", 0.15, 0.1, None, 0),
    "flesh_strafer_thigh": ("3e3628", 0.7, 0.0, None, 0),
    "flesh_strafer_knee": ("4a4436", 0.7, 0.0, None, 0),
    "flesh_strafer_shin": ("5a5444", 0.7, 0.0, None, 0),
})

# spider_engine.legs of the big tiers (`factorio --dump-data`): mount and ground positions
# (Factorio's x east, y south) and walking group, in the order the bridge sends their feet.
STOMPER_LEGS = [((-1.0345, -1.4239), (-6.5832, -9.0610), 1), ((-1.6739, 0.5439), (-10.6518, 3.4610), 3),
                ((0.0, 1.76), (0.0, 11.2), 5), ((1.6739, 0.5439), (10.6518, 3.4610), 2),
                ((1.0345, -1.4239), (6.5832, -9.0610), 4)]
STRAFER_LEGS = [((-0.3236, -0.2351), (-6.4721, -4.7023), 1), ((-0.3236, 0.2351), (-6.4721, 4.7023), 3),
                ((0.1236, 0.3804), (2.4721, 7.6085), 5), ((0.4, 0.0), (8.0, 0.0), 2),
                ((0.1236, -0.3804), (2.4721, -7.6085), 4)]
PENTAPOD_TIERS = (("small-", 0.5625), ("medium-", 0.75), ("big-", 1.0))
STOMPER_HEIGHT, STRAFER_HEIGHT = 0.7, 1.5  # the prototypes' torso `height`
STOMPER_TORSO = {"a": "flesh_shell_dark", "b": "flesh_shell", "c": "flesh_shell", "d": "flesh_shell_light"}
STRAFER_TORSO = {"a": "flesh_eye", "b": "flesh_olive_dark", "c": "flesh_olive", "d": "flesh_olive",
                 "e": "flesh_olive_light"}
# Legs come out from under the shell (Factorio draws the torso over the hips): hips a quarter of
# the way up the torso; knees knee_distance_factor of the way out and this far over the hip (big
# tier, tiles), below the shell's top as the leg sprites bend them.
STOMPER_KNEE = (0.55, 2.4)
STRAFER_KNEE = (0.5, 2.0)
HIP_UP = 0.25


def _pentapod(scale, profile, classes, height, legs, knee, leg_fn):
    from creature_profiles import PROFILES
    p = Part()
    p.sharp_angle = 70.0
    profile_loft(p, PROFILES[profile], classes, scale=scale, lift=height)
    rings = PROFILES[profile]["rings"]
    lows, highs = [], []
    for _s, _u, cy, radii, _cls in rings:
        n = len(radii)
        hs = [cy + r * math.sin(2 * math.pi * i / n) for i, r in enumerate(radii)]
        lows.append(min(hs))
        highs.append(max(hs))
    bottom, top = max(0.0, min(lows) + height), max(highs) + height
    hip_z = (bottom + HIP_UP * (top - bottom)) * scale
    parts = [p]
    for (mx, my), (gx, gy), _group in legs:
        hip = Vector((mx * scale, -my * scale, hip_z))
        foot = Vector((gx * scale, -gy * scale, 0.0))
        k = hip + (foot - hip) * knee[0]
        k.z = hip_z + knee[1] * scale
        upper = Part("anim_leg_upper", pivot=tuple(hip))
        lower = Part("anim_leg_lower", pivot=tuple(k))
        leg_fn(upper, lower, hip, k, foot, scale)
        parts += [upper, lower]
    return parts


def _stomper_leg(upper, lower, hip, knee, foot, s):
    """Stomper's leg: a thick tapering thigh (the bulbous joint at the hip, ribbed towards the
    knee), a knee ball, a warty shin narrowing to a dark foot pad (the leg sprites' widths)."""
    d = knee - hip
    stalk(upper, [hip, hip + d * 0.5], 0.9 * s, 1.3 * s, "flesh_stomper_hip", segs=10, smooth=1)
    stalk(upper, [hip + d * 0.5, knee], 1.3 * s, 1.0 * s, "flesh_stomper_thigh", segs=10, smooth=1)
    lower.sphere(tuple(knee), 1.25 * s, "flesh_stomper_knee", segs=12, rings=7)
    e = foot - knee
    ankle = foot + Vector((0, 0, 0.9 * s))
    stalk(lower, [knee, knee + e * 0.5 + Vector((0, 0, -0.2 * s)), ankle], 1.15 * s, 0.35 * s, "flesh_stomper_shin",
          segs=10, smooth=3)
    lower.cyl((foot.x, foot.y, 0.45 * s), 1.45 * s, 0.9 * s, "flesh_stomper_foot", segs=12, radius_top=0.45 * s)


def _strafer_leg(upper, lower, hip, knee, foot, s):
    """Strafer's leg: a thin olive thigh, a knobbly knee, a long shin tapering to a point."""
    stalk(upper, [hip, knee], 0.3 * s, 0.38 * s, "flesh_strafer_thigh", segs=8, smooth=1)
    lower.sphere(tuple(knee), 0.48 * s, "flesh_strafer_knee", segs=10, rings=6)
    e = foot - knee
    stalk(lower, [knee, knee + e * 0.5 + Vector((0, 0, 0.15 * s)), foot], 0.16 * s, 0.03 * s, "flesh_strafer_shin",
          segs=8, smooth=3)


def _stomper(scale):
    """Stomper: a broad shell of mauve-grey armour, studded with pale spikes and holes, held
    low on five massive legs that come out from under it, bend at knees about as high as its
    shell and reach down to wide foot pads eleven tiles out (big)."""
    return _pentapod(scale, "stomper-torso", STOMPER_TORSO, STOMPER_HEIGHT, STOMPER_LEGS, STOMPER_KNEE, _stomper_leg)


def _strafer(scale):
    """Strafer: an olive head studded with black eyes over a cluster of yellow eggs and a spongy
    tip at the back, held high on five thin legs with sharp knees."""
    return _pentapod(scale, "strafer-torso", STRAFER_TORSO, STRAFER_HEIGHT, STRAFER_LEGS, STRAFER_KNEE, _strafer_leg)


def _stomper_shell(scale):
    """The shell a dead stomper leaves (a rock-like simple-entity, mined for stone and spoilage),
    from Factorio's stomper-corpse-head picture (fit_shell.py, stomper_shell_data.py): a lumpy dome
    of dark mauve-grey armour, its outline the picture's, knobs raised and pale, pits and the long
    crack cut in where the picture has them, spikes standing round its rim and over its back. The
    far side, which the picture doesn't show, wears the same relief turned half round. `scale` is
    the tier's (PENTAPOD_TIERS: 1 is the big stomper's)."""
    ss = 1.76 * scale  # Factorio's stomper_scale for this tier (1.1 x 1.6 for the big one)
    data = stomper_shell_data
    up = Vector((0.0, 0.691, 0.462))    # a step of 1 up Factorio's screen, square to its view
    cam = Vector((0.0, -COS_P, SIN_P))  # towards the camera
    cx, cu = data.CENTRE
    w, d, h = 3.3, 2.75, 2.1            # the dome before the outline shapes it (stomper_scale 1: /1.76)
    w, d, h = w / 1.76, d / 1.76, h / 1.76
    z0 = 0.34 * h
    y0 = cu - COS_P * z0
    segs, rings = 128, 42
    e_lo = -0.5

    def screen(q):
        return q.x, q.y + COS_P * q.z

    def on_dome(a, e):
        return Vector((cx + w * math.cos(e) * math.cos(a), y0 + d * math.cos(e) * math.sin(a), z0 + h * math.sin(e)))

    grid = [[on_dome(2 * math.pi * s / segs, e_lo + (math.pi / 2 - e_lo) * r / rings) for s in range(segs)]
            for r in range(rings)]
    pole = on_dome(0.0, math.pi / 2)
    # The dome's own outline per direction, then every point moved in its screen plane to the picture's.
    bins = len(data.OUTLINE)
    outline = [0.0] * bins

    def polar(q):
        x, u = screen(q)
        a = math.atan2(u - cu, x - cx) % (2 * math.pi)
        return a, math.hypot(x - cx, u - cu)

    for row in grid:
        for q in row:
            a, rho = polar(q)
            k = int(a / (2 * math.pi) * bins) % bins
            outline[k] = max(outline[k], rho)
    for k in range(bins):
        if outline[k] == 0.0:
            outline[k] = outline[k - 1]

    def fitted(q):
        a, rho = polar(q)
        t = a / (2 * math.pi) * bins - 0.5
        k = int(math.floor(t)) % bins
        f = t - math.floor(t)
        ratio = (data.OUTLINE[k] / outline[k]) * (1 - f) + (data.OUTLINE[(k + 1) % bins] / outline[(k + 1) % bins]) * f
        x, u = screen(q)
        return q + Vector((1.0, 0.0, 0.0)) * ((x - cx) * (ratio - 1)) + up * ((u - cu) * (ratio - 1))

    def normal_of(q):
        return Vector(((q.x - cx) / (w * w), (q.y - y0) / (d * d), (q.z - z0) / (h * h))).normalized()

    def relief(q, n):
        """How far to push the surface out or in: soft lumps under the knobs, dents under pits."""
        x, u = screen(q)
        if n.dot(cam) < 0.0:   # round the far side: the near side's relief, turned half round
            x, u = 2 * cx - x, 2 * cu - u
        push = 0.0
        for kx, ku, r, _ in data.KNOBS:
            r = min(r, 0.13) * 0.8
            d2 = (x - kx) ** 2 + (u - ku) ** 2
            if d2 < 9 * r * r:
                push += math.exp(-d2 / (r * r)) * r * 1.2
        for kx, ku, r in data.PITS:
            d2 = (x - kx) ** 2 + (u - ku) ** 2
            if d2 < 9 * r * r:
                push -= math.exp(-d2 / (r * r)) * 0.09
        for kx, ku in data.GROOVES:
            d2 = (x - kx) ** 2 + (u - ku) ** 2
            if d2 < 0.012:
                push = min(push, -0.09 * math.exp(-d2 / 0.003))
        return min(push, 0.16)

    p = Part()
    p.sharp_angle = 70.0
    bm = p.bm

    def vert(q):
        q = fitted(q)
        n = normal_of(q)
        q = q + n * relief(q, n)
        q.z = max(q.z, -0.26)  # sunk no deeper than its spec allows
        return bm.verts.new(tuple(c * ss for c in q))

    rows = [[vert(q) for q in row] for row in grid]
    top = vert(pole)
    husk = p._mat_index("flesh_shell_husk")
    for r in range(rings - 1):
        for s in range(segs):
            t = (s + 1) % segs
            bm.faces.new([rows[r][s], rows[r][t], rows[r + 1][t], rows[r + 1][s]]).material_index = husk
    for s in range(segs):
        bm.faces.new([rows[-1][s], rows[-1][(s + 1) % segs], top]).material_index = husk

    # What the camera sees of the surface, to find the point under a mark in the picture.
    seen = [(q, *screen(q)) for q in (fitted(v) for row in grid[3:] for v in row) if normal_of(q).dot(cam) > 0.05]

    def under(x, u):
        return min(seen, key=lambda c: (c[1] - x) ** 2 + (c[2] - u) ** 2)[0]

    def far_side(q):
        return fitted(Vector((2 * cx - q.x, 2 * y0 - q.y, q.z)))

    def spike(root, tip, r):
        stalk(p, [tuple(c * ss for c in root), tuple(c * ss for c in tip)], r * ss, 0.012 * ss, "flesh_shell", segs=6, smooth=0)

    def knob(q, r):
        n = normal_of(q)
        p.sphere(tuple(c * ss for c in q + n * r * 0.1), r * ss, "flesh_shell", segs=6, rings=3)

    # Knobs where the picture has them, the far side's from the near side turned half round.
    knobs = sorted(data.KNOBS, key=lambda k: -k[3])[:45]
    for i, (kx, ku, r, _) in enumerate(knobs):
        q = under(kx, ku)
        size = max(0.04, min(r * 0.55, 0.075))
        knob(q, size)
        if i % 3 == 0:
            knob(far_side(q), size)
    for kx, ku, r in data.PITS:
        q = under(kx, ku)
        p.sphere(tuple(c * ss for c in q), max(0.035, r * 0.9), "flesh_eye", segs=8, rings=3)
    # The crack: its dots joined up in order, a dark line let into the shell.
    dots = [under(x, u) for x, u in data.GROOVES]
    while dots:
        line = [dots.pop(0)]
        for end in (0, -1):
            while dots:
                near = min(dots, key=lambda q: (q - line[end]).length)
                if (near - line[end]).length > 0.28:
                    break
                dots.remove(near)
                line.insert(0 if end == 0 else len(line), near)
        if len(line) >= 2:
            stalk(p, [tuple(c * ss for c in q) for q in line], 0.03 * ss, 0.03 * ss, "flesh_eye", segs=4, smooth=2)

    # Round the rim: from the shell under each silhouette spike's root, inward a little, out to its tip.
    for x0, u0, x1, u1, width in data.SPIKES:
        if math.hypot(x1 - x0, u1 - u0) < 0.1:  # a nick in the outline, not a spike
            continue
        mid = under(x0, u0)
        tip = mid + Vector((x1 - x0, 0.0, 0.0)) + up * (u1 - u0)
        spike(mid - (tip - mid).normalized() * 0.1, tip, max(0.07, min(width, 0.12)))
    # Over the back: the brightest small knobs stand up as short spikes, some round the far side.
    strong = sorted((k for k in data.KNOBS if k[2] < 0.16), key=lambda k: -k[3])[:14]
    for i, (kx, ku, r, _) in enumerate(strong):
        q = under(kx, ku)
        n = normal_of(q)
        spike(q - n * 0.03, q + n * (0.14 + 0.02 * (i % 4)), 0.07)
        if i % 2 == 0:
            b = far_side(q)
            nb = normal_of(b)
            spike(b - nb * 0.03, b + nb * 0.16, 0.07)
    for v in bm.verts:  # nothing sunk deeper than its spec allows
        v.co.z = max(v.co.z, -0.26 * ss)
    return p


for _prefix, _scale in PENTAPOD_TIERS:
    model(_prefix + "stomper-pentapod-old")(lambda s=_scale: _stomper(s))
    model(_prefix + "strafer-pentapod-old")(lambda s=_scale: _strafer(s))
    model(_prefix + "stomper-shell-old")(lambda s=_scale: _stomper_shell(s))


class _Limbs:
    """Collects which limb each vertex added in `with limbs.on(i)` belongs to; Part.uv_fn then
    writes (limb + 1, 1 - weight) per vertex (the glTF exporter flips v), the weight rising from
    0 at the joint to 1 `soft` tiles out, as wube_rig.weights does."""

    def __init__(self, part, soft=(0.08, 0.45)):
        self.part, self.soft = part, soft
        self.of = {}
        self.joints = []
        self._limb = None
        part.uv_fn = self.uv

    def on(self, limb):
        self._limb = limb
        return self

    def __enter__(self):
        self.part.bm.verts.ensure_lookup_table()
        self._start = len(self.part.bm.verts)
        return self.part

    def __exit__(self, *exc):
        bm = self.part.bm
        bm.verts.ensure_lookup_table()
        for v in bm.verts[self._start:]:
            self.of[(round(v.co.x, 4), round(v.co.y, 4), round(v.co.z, 4))] = self._limb
        return False

    def uv(self, co):
        limb = self.of.get((round(co.x, 4), round(co.y, 4), round(co.z, 4)))
        if limb is None:
            return (0.0, 1.0)
        d = (co - self.joints[limb]).length
        t = min(1.0, max(0.0, (d - self.soft[0]) / (self.soft[1] - self.soft[0])))
        return (limb + 1.0, 1.0 - t * t * (3 - 2 * t))


# ---------------------------------------------------------------------------------------------
# Gleba spawners: a heap of yellow-orange veined membrane bulging with glossy green egg sacs.
# Factorio has one picture of each (three variations of the big one, two of the small; the
# first is used), so they are measured as heaps (creature_hull.py `relief`, RELIEFS): every
# east-west column is a half-ellipse across a round footprint whose top shows where the picture's
# outline is, and the sacs are set into it where the picture's green bulges are. The sacs swell and settle
# on Factorio's idle loop (16 frames forward then back, 30 steps, at 0.1 a tick: 5 s), in the vertex
# shader: each is a `sac_*` limb of an idle rig (wube_rig.py's table, creature_models.gd).

SPAWNER_RATE = 0.1 * 60 / 30  # loops a second (the biter spawner's 0.9 counts its loop the same way)
SPAWNER_PULSE = 0.09  # how much a sac swells


def relief_loft(p, columns, mat, segs=12, sink=0.0):
    """A heap through east-west columns (x, centre z, half depth, height: glTF's z, south +):
    each a half-ellipse standing on the ground, closed underneath and at both ends."""
    bm = bmesh.new()
    rows = []
    for x, zc, d, h in columns:
        row = []
        for i in range(segs + 1):
            t = math.pi * i / segs
            z, y = zc + d * math.cos(t), h * math.sin(t)
            row.append(bm.verts.new((x, -z, y - sink)))
        rows.append(row)
    for a_, b_ in zip(rows, rows[1:]):
        for i in range(segs):
            bm.faces.new([a_[i], b_[i], b_[i + 1], a_[i + 1]])
        bm.faces.new([a_[segs], b_[segs], b_[0], a_[0]])
    bm.faces.new(rows[0])
    bm.faces.new(list(reversed(rows[-1])))
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    p.merge(bm, mat)
    bm.free()
    return p


def _gleba_spawner(name):
    import wube_rig
    from creature_profiles import RELIEFS
    relief = RELIEFS[name]
    p = Part()
    p.sharp_angle = 70.0
    sacs = _Limbs(p, soft=(-2.0, -1.0))  # a sac swells whole
    relief_loft(p, relief["columns"], "flesh_puff", sink=0.1)
    limbs, gait = {}, {}
    for i, (x, y, z, r) in enumerate(relief["bulbs"][:12]):
        c = Vector((x, -z, y))
        sacs.joints.append(c)
        with sacs.on(i):
            blob(p, tuple(c), r, "flesh_egg", segs=14, rings=8, scale=(1.0, 1.0, 0.92), seed=300 + i, wobble=0.05)
        limbs["sac_%d" % i] = [(x, y, z), (x, y + r, z)]
        gait["sac_%d" % i] = ((i * 0.37) % 1.0, 0.0, 0.0, SPAWNER_PULSE)
    wube_rig.write_rig_table(name, {"mode": "idle", "rate": round(SPAWNER_RATE, 4), "limbs": limbs, "gait": gait})
    return p


@model("gleba-spawner-old")
def gleba_spawner():
    """Gleba spawner: a broad heap of veined yellow-orange membrane bulging with glossy green
    egg sacs, which swell and settle as it breathes."""
    return _gleba_spawner("gleba-spawner")


@model("gleba-spawner-small-old")
def gleba_spawner_small():
    """Small Gleba spawner: a low mound of the same membrane round a couple of egg sacs."""
    return _gleba_spawner("gleba-spawner-small")
