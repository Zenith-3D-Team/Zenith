"""Batch 025: Ground & legacy rail pieces (12 GLBs) built directly in forge.py.

Exact Factorio 2.1 + legacy 1.1 track spline endpoints matching tools/models/rails.py and
tools/models/placeholders.py, exported as static single-node (`body`) GLBs in Godot coords
(x east, y up, -z north) with zero ballast jitter at piece ends so consecutive track pieces
weld with no seam step.
"""
from math import atan2, ceil, cos, pi, sin, sqrt, tau
from pathlib import Path
import json
import random
import struct
import sys
import zlib

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import finish  # noqa: E402
import forge  # noqa: E402

DEFAULT_OUT = Path(r"I:\Factorio 3D\art-src\model-review\scratch-batch-025")

# Track dimensions matching tools/models/rails.py (in tiles / metres).
GAUGE = 0.586        # centre line to rail centre
TIE_HALF = 0.78      # sleeper half-length across track
TIE_WIDTH = 0.125    # sleeper width along track
TIE_STEP = 0.4       # target sleeper spacing along arc length
BED_HALF = 1.02      # ballast base half-width at y = 0
BED_TOP_HALF = 0.80  # ballast shoulder half-width at BED_Z
BED_Z = 0.07         # ballast shoulder height
TIE_Z0 = 0.05        # sleeper bottom (sunk 0.02 into ballast)
TIE_Z1 = 0.105       # sleeper top (0.035 proud of ballast shoulder)
PLATE_Z = 0.12       # tie plate nominal top
RAIL_BASE_Z = PLATE_Z - 0.003  # 0.117 -> rail head top at 0.212

MAX_SWATCHES = 10

# Flanged I-profile rail cross-section: (across_left, up), CCW around +tangent.
RAIL_PROFILE = [
    (-0.045, 0.0),    # 0: bottom-left foot
    (0.045, 0.0),     # 1: bottom-right foot
    (0.045, 0.014),   # 2: top-right foot outer
    (0.013, 0.024),   # 3: bottom-right web
    (0.013, 0.062),   # 4: top-right web
    (0.026, 0.070),   # 5: bottom-right head
    (0.026, 0.095),   # 6: top-right head corner
    (-0.026, 0.095),  # 7: top-left head corner
    (-0.026, 0.070),  # 8: bottom-left head
    (-0.013, 0.062),  # 9: top-left web
    (-0.013, 0.024),  # 10: bottom-left web
    (-0.045, 0.014),  # 11: top-left foot outer
]

# Explicit CCW triangulation of the concave 12-gon rail end cap (zero ear-clipping risk).
RAIL_CAP_TRIS = (
    (0, 1, 2), (0, 2, 11),
    (11, 2, 3), (11, 3, 10),
    (10, 3, 4), (10, 4, 9),
    (9, 4, 5), (9, 5, 8),
    (8, 5, 6), (8, 6, 7),
)

# Material per side segment j -> (j+1)%12 along the rail sweep.
RAIL_FACE_MATS = (
    "iron",         # 0->1: foot underside
    "iron",         # 1->2: right foot outer edge
    "iron",         # 2->3: right foot slope
    "rust_smooth",  # 3->4: right web
    "rust_smooth",  # 4->5: right under-head bevel
    "rail_steel",   # 5->6: right head flank
    "rail_steel",   # 6->7: worn running top
    "rail_steel",   # 7->8: left head flank
    "rust_smooth",  # 8->9: left under-head bevel
    "rust_smooth",  # 9->10: left web
    "iron",         # 10->11: left foot slope
    "iron",         # 11->0: left foot outer edge
)

# Convex trapezoidal ballast bed profile: (across_left, up), CCW around +tangent.
BED_PROFILE = [
    (-BED_HALF, 0.0),          # 0: left toe (zero jitter)
    (BED_HALF, 0.0),           # 1: right toe (zero jitter)
    (0.915, BED_Z * 0.52),     # 2: right mid-slope
    (BED_TOP_HALF, BED_Z),     # 3: right shoulder
    (0.32, BED_Z + 0.012),     # 4: right crown
    (-0.32, BED_Z + 0.012),    # 5: left crown
    (-BED_TOP_HALF, BED_Z),    # 6: left shoulder
    (-0.915, BED_Z * 0.52),    # 7: left mid-slope
]

S2 = 1.0 / sqrt(2.0)
S5 = 1.0 / sqrt(5.0)

# Factorio axes (x east, y south): (start, start_dir, end, end_dir, tangent_len).
PIECES = {
    "straight":           ((0, 1),  (0, -1),            (0, -1),  (0, -1),            None),
    "straight-ne":        ((-1, 1), (S2, -S2),          (1, -1),  (S2, -S2),          None),
    "half-diagonal":      ((1, 2),  (-S5, -2.0 * S5),   (-1, -2), (-S5, -2.0 * S5),   None),
    "half-diagonal-ne":   ((-1, 2), (S5, -2.0 * S5),    (1, -2),  (S5, -2.0 * S5),    None),
    "curved-a":           ((0, 2),  (0, -1),            (-1, -3), (-S5, -2.0 * S5),   1.4),
    "curved-a-ne":        ((0, 2),  (0, -1),            (1, -3),  (S5, -2.0 * S5),    1.4),
    "curved-b":           ((1, 2),  (-S5, -2.0 * S5),   (-2, -2), (-S2, -S2),         1.8),
    "curved-b-ne":        ((-1, 2), (S5, -2.0 * S5),    (2, -2),  (S2, -S2),          1.8),
    "legacy-straight":    ((0, 1),  (0, -1),            (0, -1),  (0, -1),            None),
    "legacy-straight-ne": ((0, -1), (S2, S2),           (1, 0),   (S2, S2),           None),
    "legacy-curved":      ((1, 4),  (0, -1),            (-2, -3), (-S2, -S2),         2.8),
    "legacy-curved-ne":   ((-1, 4), (0, -1),            (2, -3),  (S2, -S2),          2.8),
}

# (model_name, piece_key, tri_budget)
RAIL_SPECS = (
    ("straight-rail",          "straight",           6000),
    ("straight-rail-ne",       "straight-ne",        6000),
    ("half-diagonal-rail",     "half-diagonal",      6000),
    ("half-diagonal-rail-ne",  "half-diagonal-ne",   6000),
    ("curved-rail-a",          "curved-a",           6000),
    ("curved-rail-a-ne",       "curved-a-ne",        6000),
    ("curved-rail-b",          "curved-b",           6000),
    ("curved-rail-b-ne",       "curved-b-ne",        6000),
    ("legacy-straight-rail",    "legacy-straight",    9000),
    ("legacy-straight-rail-ne", "legacy-straight-ne", 9000),
    ("legacy-curved-rail",      "legacy-curved",      9000),
    ("legacy-curved-rail-ne",   "legacy-curved-ne",   9000),
)

_SPEC_BY_NAME = {name: (piece, budget) for name, piece, budget in RAIL_SPECS}

# Ballast stone swatch mix (matte warm rock hues from finish.py — zero cold white confetti).
_STONE_WEIGHTS = (
    ("rail_ballast", 0.50),
    ("cliff_crest",  0.68),
    ("cliff_scree",  0.86),
    ("charcoal",     1.00),
)


def _norm2(vx, vy):
    d = sqrt(vx * vx + vy * vy)
    return (vx / d, vy / d) if d > 1e-12 else (0.0, 1.0)


def _tri_wave(x, lo=0.08, hi=0.92):
    """Smooth continuous triangle wave for seamless UV tiling along track length."""
    f = x % 2.0
    t = f if f <= 1.0 else 2.0 - f
    return lo + (hi - lo) * t


class Track:
    """Arc-length parameterized cubic Bezier centre line in forge axes (x east, y north)."""

    def __init__(self, piece_key):
        p0, d0, p1, d1, a = PIECES[piece_key]
        self.p0 = (float(p0[0]), -float(p0[1]))
        self.p1 = (float(p1[0]), -float(p1[1]))
        self.d0 = _norm2(float(d0[0]), -float(d0[1]))
        self.d1 = _norm2(float(d1[0]), -float(d1[1]))
        self.curved = a is not None
        chord = sqrt((self.p1[0] - self.p0[0]) ** 2 + (self.p1[1] - self.p0[1]) ** 2)
        if a is None:
            a = chord / 3.0
        c1 = (self.p0[0] + self.d0[0] * a, self.p0[1] + self.d0[1] * a)
        c2 = (self.p1[0] - self.d1[0] * a, self.p1[1] - self.d1[1] * a)
        n = 400
        self.pts = []
        for i in range(n + 1):
            t = i / n
            u = 1.0 - t
            b0 = u * u * u
            b1 = 3.0 * u * u * t
            b2 = 3.0 * u * t * t
            b3 = t * t * t
            self.pts.append((
                self.p0[0] * b0 + c1[0] * b1 + c2[0] * b2 + self.p1[0] * b3,
                self.p0[1] * b0 + c1[1] * b1 + c2[1] * b2 + self.p1[1] * b3,
            ))
        self.cum = [0.0]
        for q0, q1 in zip(self.pts, self.pts[1:]):
            self.cum.append(self.cum[-1] + sqrt((q1[0] - q0[0]) ** 2 + (q1[1] - q0[1]) ** 2))
        self.length = self.cum[-1]

    def at(self, s):
        """Return ((x, y), (tx, ty), (nx, ny)) with left normal n = (-ty, tx)."""
        s = min(max(s, 0.0), self.length)
        lo, hi = 0, len(self.cum) - 1
        while hi - lo > 1:
            mid = (lo + hi) // 2
            if self.cum[mid] <= s:
                lo = mid
            else:
                hi = mid
        denom = max(self.cum[hi] - self.cum[lo], 1e-9)
        f = (s - self.cum[lo]) / denom
        px = self.pts[lo][0] + (self.pts[hi][0] - self.pts[lo][0]) * f
        py = self.pts[lo][1] + (self.pts[hi][1] - self.pts[lo][1]) * f
        if s <= 1e-9:
            tx, ty = self.d0
        elif s >= self.length - 1e-9:
            tx, ty = self.d1
        else:
            tx, ty = _norm2(self.pts[hi][0] - self.pts[lo][0], self.pts[hi][1] - self.pts[lo][1])
        return (px, py), (tx, ty), (-ty, tx)

    def stations(self, step=0.25, force_subdivide=False):
        if not self.curved and not force_subdivide:
            return [0.0, self.length]
        n = max(2, int(ceil(self.length / step)))
        return [self.length * i / n for i in range(n + 1)]

    def tie_positions(self):
        n = max(1, round(self.length / TIE_STEP))
        return [self.length * (i + 0.5) / n for i in range(n)]


def bed_height(across):
    """Nominal ballast bed surface height matching BED_PROFILE."""
    a = abs(across)
    if a <= 0.32:
        return BED_Z + 0.012
    if a <= BED_TOP_HALF:
        t = (a - 0.32) / (BED_TOP_HALF - 0.32)
        return (BED_Z + 0.012) * (1.0 - t) + BED_Z * t
    if a <= 0.915:
        t = (a - BED_TOP_HALF) / (0.915 - BED_TOP_HALF)
        return BED_Z * (1.0 - t) + (BED_Z * 0.52) * t
    if a <= BED_HALF:
        t = (a - 0.915) / (BED_HALF - 0.915)
        return (BED_Z * 0.52) * (1.0 - t)
    return 0.0


def _pick_stone_mat(rng):
    v = rng.random()
    for name, cutoff in _STONE_WEIGHTS:
        if v <= cutoff:
            return name
    return "rail_ballast"


def _local_to_world(origin, tangent, normal, lx, ly, lz):
    """Map local frame (along=tangent, across=normal, up=Z) to forge 3D coords."""
    return (
        origin[0] + tangent[0] * lx + normal[0] * ly,
        origin[1] + tangent[1] * lx + normal[1] * ly,
        lz,
    )


def _add_ballast_bed(part, track, rng):
    """Sweep the trapezoidal crushed-gravel ballast bed with zero end jitter."""
    stations = track.stations(step=0.25, force_subdivide=True)
    last = len(stations) - 1
    k = len(BED_PROFILE)
    rows = []
    for i, s in enumerate(stations):
        (px, py), _t, (nx, ny) = track.at(s)
        row = []
        for j, (across, h) in enumerate(BED_PROFILE):
            if i == 0 or i == last or j < 2:
                dz = 0.0
            elif j in (2, 7):
                dz = rng.uniform(-0.005, 0.008)
            else:
                dz = rng.uniform(-0.009, 0.013)
            z = max(0.0, min(TIE_Z1 - 0.012, h + dz))
            row.append((px + nx * across, py + ny * across, z))
        rows.append(row)

    # Profile arc coordinate for natural gravel UV scaling across the bed.
    u_coords = [0.06, 0.94, 0.84, 0.72, 0.56, 0.44, 0.28, 0.16]
    for i in range(last):
        r0, r1 = rows[i], rows[i + 1]
        v0 = _tri_wave(stations[i] * 0.7, 0.08, 0.92)
        v1 = _tri_wave(stations[i + 1] * 0.7, 0.08, 0.92)
        for j in range(k):
            j2 = (j + 1) % k
            u0, u1 = u_coords[j], u_coords[j2]
            if j == 0:
                u0, u1 = 0.12, 0.88  # flat underside
            part.face("rail_ballast", [r0[j], r0[j2], r1[j2], r1[j]],
                      uv=[(u0, v0), (u1, v0), (u1, v1), (u0, v1)])

    # Start cap (outward normal = -d0) and end cap (outward normal = +d1).
    start_uv = [(0.5 + 0.38 * (a / BED_HALF), 0.15 + 0.70 * (h / (BED_Z + 0.012)))
                for a, h in BED_PROFILE]
    part.face("rail_ballast", list(reversed(rows[0])), uv=list(reversed(start_uv)))
    part.face("rail_ballast", rows[-1], uv=start_uv)


def _add_stone_chip(part, cx, cy, z_bed, size, rng):
    """Emit a grounded low-profile angular crushed-stone pebble (8 tris, blunt & TAA-safe)."""
    mat = _pick_stone_mat(rng)
    sx = size * rng.uniform(0.86, 1.30)
    sy = size * rng.uniform(0.80, 1.24)
    # Oblate gravel proportions so chips read as packed ballast, never spiky pyramids.
    sz = size * rng.uniform(0.30, 0.46)
    yaw = rng.uniform(0.0, tau)
    pitch = rng.uniform(-0.16, 0.16)
    roll = rng.uniform(-0.16, 0.16)

    ring_local = []
    for i in range(4):
        ang = i * (pi * 0.5) + rng.uniform(-0.26, 0.26)
        rx = sx * rng.uniform(0.82, 1.14)
        ry = sy * rng.uniform(0.82, 1.14)
        ring_local.append((cos(ang) * rx, sin(ang) * ry, rng.uniform(-0.12, 0.14) * sz))
    top_local = (rng.uniform(-0.20, 0.20) * sx, rng.uniform(-0.20, 0.20) * sy, sz * 0.92)
    bot_local = (rng.uniform(-0.14, 0.14) * sx, rng.uniform(-0.14, 0.14) * sy, -sz * 0.95)

    # Seat slightly embedded in the bed while lifting the top cleanly past interior bed bumps.
    top_target = min(TIE_Z1 + 0.004, z_bed + max(0.032, sz + 0.016))
    z_center = max(z_bed + 0.008, top_target - sz * 0.92)

    def xform(pt):
        rx, ry, rz = forge.rotate(pt, (pitch, roll, yaw))
        return (cx + rx, cy + ry, z_center + rz)

    pts = [xform(p) for p in ring_local]
    top = xform(top_local)
    bot = xform(bot_local)

    # Keep lowest vertex >= 0.0 so check.py ground tolerance is never violated.
    min_z = min(bot[2], *(p[2] for p in pts))
    if min_z < 0.001:
        lift = 0.001 - min_z
        pts = [(p[0], p[1], p[2] + lift) for p in pts]
        top = (top[0], top[1], top[2] + lift)
        bot = (bot[0], bot[1], bot[2] + lift)

    # Emit 8 outward-oriented triangular faces with varied swatch interior UVs.
    ou = rng.uniform(0.12, 0.52)
    ov = rng.uniform(0.12, 0.52)
    du = rng.uniform(0.18, 0.32)
    dv = rng.uniform(0.18, 0.32)
    tri_uv = [(ou, ov), (ou + du, ov), (ou + du * 0.5, ov + dv)]
    for i in range(4):
        j = (i + 1) % 4
        part.face(mat, [pts[i], pts[j], top], uv=tri_uv)
        part.face(mat, [pts[j], pts[i], bot], uv=tri_uv)


def _add_ballast_stones(part, track, tie_s_list, rng, per_tile):
    """Scatter chunky angular stone chips (>= 0.055m) proud of the bed without clipping ties."""
    count = int(round(track.length * per_tile))
    s_pad = 0.085
    across_max = BED_HALF - 0.13
    placed = 0
    attempts = 0
    while placed < count and attempts < count * 8:
        attempts += 1
        s = rng.uniform(s_pad, max(s_pad + 0.01, track.length - s_pad))
        size = rng.uniform(0.055, 0.086)
        min_tie_dist = min((abs(s - ts) for ts in tie_s_list), default=99.0)
        # Keep gravel cleanly clear of wooden sleepers (either in inter-tie cribs or outer shoulders).
        if min_tie_dist < TIE_WIDTH * 0.5 + size * 0.78:
            side = -1.0 if rng.random() < 0.5 else 1.0
            lo_a = TIE_HALF + 0.03 + size * 0.68
            if lo_a >= across_max - 0.01:
                continue
            across = side * rng.uniform(lo_a, across_max)
        else:
            across = rng.uniform(-across_max, across_max)
            # Clear the steel rail foot + slight flange margin.
            if abs(abs(across) - GAUGE) < 0.095 + size * 0.45:
                continue
        (px, py), _t, (nx, ny) = track.at(s)
        qx = px + nx * across
        qy = py + ny * across
        _add_stone_chip(part, qx, qy, bed_height(across), size, rng)
        placed += 1


def _add_chamfered_sleeper(part, origin, tangent, normal, half_len, half_wid, z0, z1, bevel, rng):
    """Emit a top-beveled creosote timber sleeper (bottom face omitted inside ballast)."""
    mat = "rail_tie"
    hx = half_wid
    hy = half_len
    ix = max(0.01, hx - bevel)
    iy = max(0.01, hy - bevel)
    zb = z1 - bevel

    def wp(lx, ly, lz):
        return _local_to_world(origin, tangent, normal, lx, ly, lz)

    # Slight organic wood UV offset per tie so adjacent sleepers never look cloned.
    u0 = rng.uniform(0.06, 0.22)
    u1 = u0 + 0.68
    v0 = rng.uniform(0.04, 0.12)
    v1 = v0 + 0.82

    # Top rectangle corners (CCW seen from +Z).
    t0 = wp(-ix, -iy, z1)
    t1 = wp(ix, -iy, z1)
    t2 = wp(ix, iy, z1)
    t3 = wp(-ix, iy, z1)
    part.face(mat, [t0, t1, t2, t3], uv=[(u0, v0), (u1, v0), (u1, v1), (u0, v1)])

    # Middle ring at zb around the outer perimeter (8 vertices chamfered corners).
    m = [
        wp(-ix, -hy, zb),  # 0
        wp(ix, -hy, zb),   # 1
        wp(hx, -iy, zb),   # 2
        wp(hx, iy, zb),    # 3
        wp(ix, hy, zb),    # 4
        wp(-ix, hy, zb),   # 5
        wp(-hx, iy, zb),   # 6
        wp(-hx, -iy, zb),  # 7
    ]
    b = [wp(lx, ly, z0) for lx, ly in (
        (-ix, -hy), (ix, -hy), (hx, -iy), (hx, iy),
        (ix, hy), (-ix, hy), (-hx, iy), (-hx, -iy),
    )]

    # 4 upper bevel quads + 4 corner bevel triangles (all CCW outward).
    part.face(mat, [m[0], m[1], t1, t0], uv=[(u0, 0.04), (u1, 0.04), (u1, 0.16), (u0, 0.16)])
    part.face(mat, [m[1], m[2], t1], uv=[(u1, 0.06), (0.94, 0.14), (u1, 0.16)])
    part.face(mat, [m[2], m[3], t2, t1], uv=[(0.82, v0), (0.94, v1), (0.82, v1), (0.72, v0)])
    part.face(mat, [m[3], m[4], t2], uv=[(0.94, 0.86), (u1, 0.94), (u1, 0.84)])
    part.face(mat, [m[4], m[5], t3, t2], uv=[(u1, 0.94), (u0, 0.94), (u0, 0.82), (u1, 0.82)])
    part.face(mat, [m[5], m[6], t3], uv=[(u0, 0.94), (0.06, 0.86), (u0, 0.84)])
    part.face(mat, [m[6], m[7], t0, t3], uv=[(0.06, v1), (0.18, v0), (0.28, v0), (0.18, v1)])
    part.face(mat, [m[7], m[0], t0], uv=[(0.06, 0.14), (u0, 0.06), (u0, 0.16)])

    # 8 vertical skirt quads sunk cleanly into the ballast bed (CCW outward).
    for i in range(8):
        j = (i + 1) % 8
        part.face(mat, [b[i], b[j], m[j], m[i]],
                  uv=[(0.12, 0.25), (0.88, 0.25), (0.88, 0.55), (0.12, 0.55)])


def _add_tie_plate(part, origin, tangent, normal, z0, z1):
    """Emit a cast-iron tie plate (top + 4 vertical skirts, bottom omitted)."""
    hx = 0.078   # along track (0.156 wide)
    hy = 0.118   # across track (0.236 long)

    def wp(lx, ly, lz):
        return _local_to_world(origin, tangent, normal, lx, ly, lz)

    t0, t1, t2, t3 = wp(-hx, -hy, z1), wp(hx, -hy, z1), wp(hx, hy, z1), wp(-hx, hy, z1)
    b0, b1, b2, b3 = wp(-hx, -hy, z0), wp(hx, -hy, z0), wp(hx, hy, z0), wp(-hx, hy, z0)
    uvq = [(0.15, 0.15), (0.85, 0.15), (0.85, 0.85), (0.15, 0.85)]
    part.face("iron", [t0, t1, t2, t3], uv=uvq)
    part.face("iron", [b0, b1, t1, t0], uv=uvq)
    part.face("iron", [b1, b2, t2, t1], uv=uvq)
    part.face("iron", [b2, b3, t3, t2], uv=uvq)
    part.face("iron", [b3, b0, t0, t3], uv=uvq)


def _add_hex_spike(part, cx, cy, z0, z1, radius, mat):
    """Emit a crisp 6-sided hex rail spike head without hidden bottom cap (16 tris)."""
    bot = []
    top = []
    for i in range(6):
        ang = i * (tau / 6.0) + pi / 6.0
        ox = cos(ang) * radius
        oy = sin(ang) * radius
        bot.append((cx + ox, cy + oy, z0))
        top.append((cx + ox * 0.92, cy + oy * 0.92, z1))
    uv_side = [(0.2, 0.2), (0.8, 0.2), (0.8, 0.8), (0.2, 0.8)]
    for i in range(6):
        j = (i + 1) % 6
        part.face(mat, [bot[i], bot[j], top[j], top[i]], uv=uv_side)
    # Convex 6-gon top cap (4 tris via fan in Part.face).
    uv_top = [(0.5 + 0.32 * cos(i * tau / 6.0), 0.5 + 0.32 * sin(i * tau / 6.0)) for i in range(6)]
    part.face(mat, top, uv=uv_top)


def _add_ties_and_fasteners(part, track, rng):
    """Place weathered wooden sleepers, cast-iron tie plates, and hex spike bolt heads."""
    tie_s_list = track.tie_positions()
    for s in tie_s_list:
        (px, py), (tx, ty), (nx, ny) = track.at(s)
        wob = rng.uniform(-0.030, 0.030)  # ~ ±1.7 deg natural sleeper wobble
        cw, sw = cos(wob), sin(wob)
        wt = (tx * cw - ty * sw, tx * sw + ty * cw)
        wn = (-wt[1], wt[0])
        half_len = TIE_HALF + rng.uniform(-0.018, 0.018)
        _add_chamfered_sleeper(
            part, (px, py), wt, wn,
            half_len=half_len,
            half_wid=TIE_WIDTH * 0.5,
            z0=TIE_Z0,
            z1=TIE_Z1,
            bevel=0.012,
            rng=rng,
        )
        for side in (-1.0, 1.0):
            qc = (px + wn[0] * (side * GAUGE), py + wn[1] * (side * GAUGE))
            _add_tie_plate(part, qc, wt, wn, TIE_Z1 - 0.002, PLATE_Z + 0.002)
            for k in (-1.0, 1.0):
                bx = qc[0] + wn[0] * (k * 0.084)
                by = qc[1] + wn[1] * (k * 0.084)
                spike_mat = "rustic_steel" if rng.random() < 0.78 else "rust_smooth"
                _add_hex_spike(part, bx, by, PLATE_Z - 0.002, PLATE_Z + 0.022, 0.017, spike_mat)
    return tie_s_list


def _add_rail_sweep(part, track, side):
    """Sweep one flanged I-profile rail at `side * GAUGE` with multi-material steel/rust/iron."""
    stations = track.stations(step=0.25, force_subdivide=False)
    offset = side * GAUGE
    k = len(RAIL_PROFILE)
    rows = []
    for s in stations:
        (px, py), _t, (nx, ny) = track.at(s)
        row = []
        for across, up in RAIL_PROFILE:
            q_across = offset + across
            row.append((px + nx * q_across, py + ny * q_across, RAIL_BASE_Z + up))
        rows.append(row)

    for i in range(len(rows) - 1):
        r0, r1 = rows[i], rows[i + 1]
        v0 = _tri_wave(stations[i] * 0.9, 0.12, 0.88)
        v1 = _tri_wave(stations[i + 1] * 0.9, 0.12, 0.88)
        for j in range(k):
            j2 = (j + 1) % k
            mat = RAIL_FACE_MATS[j]
            # Keep running top bright in clean interior steel band; dark oil-rust web in soot band.
            if j == 6:
                u0, u1 = 0.28, 0.72
                fv0, fv1 = v0, v1
            elif j in (5, 7):
                u0, u1 = 0.10, 0.28
                fv0, fv1 = v0, v1
            elif mat == "rust_smooth":
                u0, u1 = 0.18, 0.82
                fv0 = 0.06 + 0.28 * v0
                fv1 = 0.06 + 0.28 * v1
            else:
                u0, u1 = 0.18, 0.82
                fv0, fv1 = v0, v1
            part.face(mat, [r0[j], r0[j2], r1[j2], r1[j]],
                      uv=[(u0, fv0), (u1, fv0), (u1, fv1), (u0, fv1)])

    # Explicit non-degenerate end caps (start: -d0, end: +d1).
    cap_uv = [(0.5 + 0.30 * (a / 0.045), 0.18 + 0.64 * (h / 0.095)) for a, h in RAIL_PROFILE]
    for a, b, c in RAIL_CAP_TRIS:
        # Start cap reversed -> outward normal -d0.
        part.face("iron" if max(a, b, c) <= 3 or a >= 10 else "rail_steel",
                  [rows[0][c], rows[0][b], rows[0][a]],
                  uv=[cap_uv[c], cap_uv[b], cap_uv[a]])
        # End cap CCW -> outward normal +d1.
        part.face("iron" if max(a, b, c) <= 3 or a >= 10 else "rail_steel",
                  [rows[-1][a], rows[-1][b], rows[-1][c]],
                  uv=[cap_uv[a], cap_uv[b], cap_uv[c]])


def build_rail(name):
    """Build one ground or legacy rail piece as a static single-node forge.Model."""
    if name not in _SPEC_BY_NAME:
        raise KeyError(f"Unknown rail model: {name!r}")
    piece_key, budget = _SPEC_BY_NAME[name]
    track = Track(piece_key)
    rng = random.Random(zlib.crc32(piece_key.encode("utf-8")) ^ 0xB025)
    model = forge.Model(name)
    body = model.body

    _add_ballast_bed(body, track, rng)
    tie_s_list = _add_ties_and_fasteners(body, track, rng)
    # Keep stone count rich while comfortably under per-piece tri budgets.
    per_tile = 42.0 if budget <= 6000 else 38.0
    if piece_key == "straight":
        per_tile = 46.0
    elif piece_key == "curved-b":
        per_tile = 36.0
    _add_ballast_stones(body, track, tie_s_list, rng, per_tile=per_tile)
    for side in (-1.0, 1.0):
        _add_rail_sweep(body, track, side)
    return model


def build_all_rails():
    """Build all 12 ground & legacy rail models in RAIL_SPECS order."""
    return [build_rail(name) for name, _, _ in RAIL_SPECS]


def _verify_model(m, piece_key, budget):
    tris = 0
    swatches = set()
    min_y = 1e9
    max_y = -1e9
    assert len(m.parts) == 1 and m.parts[0].name == "body", (
        f"{m.name} must have single static 'body' node, got {[p.name for p in m.parts]}"
    )
    for p in m.parts:
        for verts, idxs in p.groups.values():
            tris += len(idxs) // 3
            for i in range(0, len(idxs), 3):
                a = verts[idxs[i]][0]
                b = verts[idxs[i + 1]][0]
                c = verts[idxs[i + 2]][0]
                ux, uy, uz = b[0] - a[0], b[1] - a[1], b[2] - a[2]
                vx, vy, vz = c[0] - a[0], c[1] - a[1], c[2] - a[2]
                cx = uy * vz - uz * vy
                cy = uz * vx - ux * vz
                cz = ux * vy - uy * vx
                area = sqrt(cx * cx + cy * cy + cz * cz)
                assert area > 1e-7, f"degenerate tri in {m.name} (area={area})"
            for pos, n, uv in verts:
                min_y = min(min_y, pos[1])
                max_y = max(max_y, pos[1])
                assert abs(n[0] * n[0] + n[1] * n[1] + n[2] * n[2] - 1.0) < 1e-4, (
                    f"non-unit normal in {m.name}: {n}"
                )
                assert 0.0 <= uv[0] <= 1.0 and 0.0 <= uv[1] <= 1.0, (
                    f"out-of-range UV in {m.name}: {uv}"
                )
                swatches.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))

    assert len(swatches) <= MAX_SWATCHES, f"{m.name} uses {len(swatches)} swatches (> {MAX_SWATCHES})"
    assert tris <= budget, f"{m.name} has {tris} tris (> budget {budget})"
    assert -0.005 <= min_y <= 0.005, f"{m.name} min_y={min_y:.4f} not grounded at 0"
    assert abs(max_y - (RAIL_BASE_Z + 0.095)) < 0.002, (
        f"{m.name} rail head top y={max_y:.4f}, expected {RAIL_BASE_Z + 0.095:.4f}"
    )

    # Verify exact seam cross-section endpoints (zero jitter at bed & exact rail head ends).
    track = Track(piece_key)
    all_pts = [v[0] for verts, _ in m.parts[0].groups.values() for v in verts]
    for s_end in (0.0, track.length):
        (px, py), _t, (nx, ny) = track.at(s_end)
        for across, up in BED_PROFILE:
            wx, wz = px + nx * across, -(py + ny * across)
            found = any(
                abs(v[0] - wx) < 1e-4 and abs(v[1] - up) < 1e-4 and abs(v[2] - wz) < 1e-4
                for v in all_pts
            )
            assert found, f"{m.name} missing exact ballast seam vertex at s={s_end:.2f} across={across}"
        for side in (-1.0, 1.0):
            for across, up in RAIL_PROFILE:
                wx = px + nx * (side * GAUGE + across)
                wz = -(py + ny * (side * GAUGE + across))
                wy = RAIL_BASE_Z + up
                found = any(
                    abs(v[0] - wx) < 1e-4 and abs(v[1] - wy) < 1e-4 and abs(v[2] - wz) < 1e-4
                    for v in all_pts
                )
                assert found, f"{m.name} missing exact rail seam vertex at s={s_end:.2f} side={side}"

    return tris, len(swatches), min_y, max_y, track.length


def validate(out_dir=DEFAULT_OUT, export=True):
    """Build (and optionally export) all 12 ground & legacy rail GLBs and verify invariants."""
    out_dir = Path(out_dir)
    if export:
        out_dir.mkdir(parents=True, exist_ok=True)
    results = {}
    for name, piece_key, budget in RAIL_SPECS:
        m = build_rail(name)
        tris, sw, lo_y, hi_y, length = _verify_model(m, piece_key, budget)
        glb_path = None
        if export:
            glb_path = out_dir / f"{name}.glb"
            m.save(glb_path)
        results[name] = {
            "piece": piece_key,
            "tris": tris,
            "budget": budget,
            "swatches": sw,
            "min_y": lo_y,
            "max_y": hi_y,
            "length": length,
            "path": str(glb_path) if glb_path else None,
        }
    return {"models": results, "count": len(results), "out_dir": str(out_dir)}


def main():
    out_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_OUT
    report = validate(out_dir=out_dir, export=True)
    for name, info in report["models"].items():
        print(f"{name:24s}  {info['tris']:4d}/{info['budget']:4d} tris  "
              f"{info['swatches']:2d} sw  len={info['length']:4.2f}  "
              f"y=[{info['min_y']:+.3f},{info['max_y']:.3f}]")
    print(f"OK: {report['count']} rails exported to {report['out_dir']}")


if __name__ == "__main__":
    main()
