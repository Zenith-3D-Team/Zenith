"""Gleba's wriggler and what a dead spawner leaves on the ground. The stompers, strafers, shells and living spawners are
in a file of their own, gleba_pentapods.py.
"""

import math

import bmesh
from mathutils import Vector

import kit
from kit import Part, model
from space_kit import blob, stalk

kit.MATERIALS.update({
    "flesh_olive_light": ("7e7455", 0.7, 0.0, None, 0),
    "flesh_eye": ("1a1816", 0.15, 0.1, None, 0),
    # Wriggler legs: pale green, tinted per tier by the client (creature_models.gd).
    "chitin_wriggler_leg": ("7c9a48", 0.5, 0.0, None, 0),
    "flesh_slime": ("2c3a22", 0.3, 0.0, None, 0),  # a dead spawner's splash
})


# ---------------------------------------------------------------------------------------------
# Wriggler: the run sprite's grub, a small olive head (black eyes at the front) on five long
# pale-green legs splayed round it, which wriggle as it scuttles. Rigged like Nauvis's biters
# (wube_rig.py's limb rig): every vertex of a leg carries its limb and how much it follows it in
# TEXCOORD_0, and the client swings the legs in the vertex shader with the distance walked
# (creatures.gd). Big tier; the client scales and tints the others (creature_models.gd).
# Its legs as the run sprite spreads them: (degrees clockwise from north, reach in tiles): two
# short ones curling forward, two long ones out to the sides, one behind.
WRIGGLER_LEGS = ((35.0, 1.3), (95.0, 1.95), (180.0, 1.35), (265.0, 1.95), (325.0, 1.3))
WRIGGLER_HEAD_Z = 0.36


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


@model("big-wriggler-pentapod")
def big_wriggler():
    """Wriggler: a small olive head with black eyes, on five long pale-green legs splayed round
    it, arching up from the head and down to the ground two tiles out."""
    import wube_rig
    p = Part()
    p.sharp_angle = 70.0
    rig = _Limbs(p)
    hz = WRIGGLER_HEAD_Z
    # Head: about 1.2 tiles across in the run sprite, hunched low, a paler plate over its back.
    blob(p, (0, 0.05, hz), 1.0, "flesh_olive", segs=16, rings=9, scale=(0.66, 0.74, 0.38), seed=111, wobble=0.08)
    blob(p, (0, -0.12, hz + 0.16), 1.0, "flesh_olive_light", segs=12, rings=6, scale=(0.54, 0.56, 0.28), seed=112)
    for x, y, z, r in ((-0.2, 0.6, hz + 0.1, 0.09), (0.2, 0.6, hz + 0.1, 0.09), (0.0, 0.68, hz - 0.02, 0.08),
                       (-0.38, 0.45, hz + 0.02, 0.07), (0.38, 0.45, hz + 0.02, 0.07), (-0.1, 0.5, hz + 0.26, 0.06),
                       (0.1, 0.5, hz + 0.26, 0.06)):
        p.sphere((x, y, z), r, "flesh_eye", segs=8, rings=4)
    limbs = {}
    for i, (deg, reach) in enumerate(WRIGGLER_LEGS):
        a = math.radians(deg)
        dx, dy = math.sin(a), math.cos(a)  # Blender: x east, y north
        # Each leg curls a little sideways towards its tip, as the sprite's tentacles do.
        sx, sy = dy * 0.25, -dx * 0.25
        hip = Vector((0.4 * dx, 0.4 * dy, hz - 0.08))
        knee = Vector((0.6 * reach * dx + sx * 0.4, 0.6 * reach * dy + sy * 0.4, hz + 0.3))
        foot = Vector((reach * dx + sx, reach * dy + sy, 0.06))
        rig.joints.append(hip)
        with rig.on(i):
            stalk(p, [hip, hip.lerp(knee, 0.6), knee, knee.lerp(foot, 0.5) + Vector((0, 0, 0.04)), foot],
                  0.25, 0.1, "chitin_wriggler_leg", segs=7, smooth=3)
        # glTF axes for the rig table (x east, y up, z south).
        limbs["leg_%d" % i] = [(hip.x, hip.z, -hip.y), (knee.x, knee.z, -knee.y), (foot.x, foot.z, -foot.y)]
    # The five legs wriggle in turn round the body, as the run sheet's 21 frames do.
    gait = {"leg_%d" % i: (i * 0.4 % 1.0, 24.0, 16.0, 0.0) for i in range(len(WRIGGLER_LEGS))}
    wube_rig.write_rig_table("big-wriggler-pentapod", {"mode": "walk", "limbs": limbs, "gait": gait})
    return p


# ---------------------------------------------------------------------------------------------
# A dead spawner.

@model("gleba-spawner-corpse")
def gleba_spawner_corpse():
    """What a Gleba spawner leaves: a dark green splash of slime on the ground, a sunken crater
    where the heap stood and streaks thrown out round it (Factorio's corpse picture, at the big
    spawner's 0.9 scale; the small one's is the same at 0.3)."""
    from creature_profiles import RELIEFS
    p = Part()
    step = 0.0625
    bm = bmesh.new()
    for x, zc, d, h in RELIEFS["gleba-spawner-corpse"]["columns"]:
        # Each stretch a flat strip on the ground: the splash is all top.
        vs = [bm.verts.new((x + dx, -(zc + dz), h)) for dx, dz in
              ((-step / 2, -d), (step / 2, -d), (step / 2, d), (-step / 2, d))]
        bm.faces.new(vs)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    for f in bm.faces:
        if f.normal.z < 0:
            f.normal_flip()
    p.merge(bm, "flesh_slime")
    bm.free()
    return p
