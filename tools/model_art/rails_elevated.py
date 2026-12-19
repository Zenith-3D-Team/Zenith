"""Batch 026 — Elevated Rails (8 GLBs) for the Foundry model pack.

Builds all 8 Factorio 2.1 elevated rail pieces in Z-up tile space
(+X east, +Y north, +Z up) and exports ground-centred glTF 2.0 binaries (-Z north):
  - elevated-straight-rail,        elevated-straight-rail-ne
  - elevated-half-diagonal-rail,   elevated-half-diagonal-rail-ne
  - elevated-curved-rail-a,        elevated-curved-rail-a-ne
  - elevated-curved-rail-b,        elevated-curved-rail-b-ne

Exact spline endpoints and track geometry match tools/models/rails.py so every
piece joins straight, diagonal, half-diagonal, curved-a, curved-b, rail-ramp,
and rail-support seamlessly with zero jitter at piece boundaries.

Weathered industrial viaduct aesthetic matched to Foundry rail-ramp and
rail-support (orbital_rails.py): muted brick-red guardrails, stanchions, kick
plates and upper deck crossbeams; dark cast-iron/gunmetal flanged I-beam side
girders and inner rail stringers; diagonal X-bracing with gusset plates;
creosote wooden sleepers, bolted iron tie plates, steel spike heads, subtle
brass splice bolts, and swept flanged railway steel rails.

All exports default to the scratch review directory (never mutates model-packs/foundry/).
"""
from math import atan2, ceil, cos, hypot, sin, sqrt, tau
from pathlib import Path
import random
import sys
import zlib

_HERE = Path(__file__).resolve().parent
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))

import finish  # noqa: E402
from forge import Model, Z, add, cross, dot, godot, mul, sub, unit  # noqa: E402

DEFAULT_OUT = Path(r"I:\Factorio 3D\art-src\model-review\scratch-batch-026")

# Exact dimensions shared with tools/models/rails.py and placeholders/elevated-*.glb.
ELEVATION = 4.5
DECK_HALF = 1.0
GAUGE = 0.586
TIE_HALF = 0.78
TIE_WIDTH = 0.132
TIE_STEP = 0.4
TRACK_Z = ELEVATION - 0.05  # 4.450 (ties 4.500..4.555, plates 4.570, rail top 4.662)
TIE_Z0 = TRACK_Z + 0.045    # 4.495 (seats solidly on inner stringers at 4.498)
TIE_Z1 = TRACK_Z + 0.105    # 4.555
PLATE_Z = TRACK_Z + 0.120   # 4.570
RAIL_Z = PLATE_Z - 0.003    # 4.567 (top = 4.567 + 0.095 = 4.662)

# Flanged I-profile railway rail (across, up), CCW in (left_normal, +Z).
RAIL_PROFILE = (
    (-0.045, 0.000), (0.045, 0.000), (0.045, 0.014), (0.013, 0.024),
    (0.013, 0.062), (0.026, 0.070), (0.026, 0.095), (-0.026, 0.095),
    (-0.026, 0.070), (-0.013, 0.062), (-0.013, 0.024), (-0.045, 0.014),
)
# Per-edge material split: bright worn steel running head, darker iron foot & web.
RAIL_EDGE_MATS = (
    "iron", "iron", "iron", "iron", "rail_steel", "rail_steel",
    "rail_steel", "rail_steel", "iron", "iron", "iron", "iron",
)

# Flanged cast-iron side I-beam girder (across, up relative to ELEVATION = 4.5).
# Bottom = 4.50 - 0.34 = 4.160; top = 4.500.
GIRDER_PROFILE = (
    (-0.074, -0.340), (0.074, -0.340), (0.074, -0.296), (0.026, -0.284),
    (0.026, -0.052), (0.078, -0.040), (0.078, 0.000), (-0.078, 0.000),
    (-0.078, -0.040), (-0.026, -0.052), (-0.026, -0.284), (-0.074, -0.296),
)
GIRDER_EDGE_MATS = (
    "iron", "iron", "iron", "charcoal", "iron", "gunmetal",
    "gunmetal", "gunmetal", "iron", "charcoal", "iron", "iron",
)

# Inner longitudinal under-tie stringer directly under each rail (±GAUGE).
STRINGER_PROFILE = (
    (-0.048, -0.145), (0.048, -0.145), (0.048, 0.000), (-0.048, 0.000),
)
STRINGER_EDGE_MATS = ("charcoal", "charcoal", "iron", "charcoal")

# Outer painted guardrail kick-plate fascia (bevelled chamfer box, 4.330..4.570).
KICK_PROFILE = (
    (-0.022, -0.120), (0.022, -0.120), (0.022, 0.110),
    (0.014, 0.120), (-0.014, 0.120), (-0.022, 0.110),
)
KICK_EDGE_MATS = (
    "rustic_sienna", "rustic_red", "rustic_red",
    "rustic_red", "rustic_red", "rustic_red",
)

# Top handrail bar at offset ±(DECK_HALF + 0.12) = ±1.12, z = 4.920..4.970.
HANDRAIL_PROFILE = (
    (-0.035, 0.000), (0.035, 0.000), (0.035, 0.050), (-0.035, 0.050),
)
# Secondary mid safety rail bar at z = 4.720..4.754.
MIDRAIL_PROFILE = (
    (-0.018, 0.000), (0.018, 0.000), (0.018, 0.034), (-0.018, 0.034),
)

_S5 = 1.0 / sqrt(5.0)
_S2 = 1.0 / sqrt(2.0)

# Exact Factorio axes from tools/models/rails.py: (start, start_dir, end, end_dir, tangent_len).
_PIECES = {
    "straight": ((0, 1), (0, -1), (0, -1), (0, -1), None),
    "straight-ne": ((-1, 1), (_S2, -_S2), (1, -1), (_S2, -_S2), None),
    "half-diagonal": ((1, 2), (-_S5, -2 * _S5), (-1, -2), (-_S5, -2 * _S5), None),
    "half-diagonal-ne": ((-1, 2), (_S5, -2 * _S5), (1, -2), (_S5, -2 * _S5), None),
    "curved-a": ((0, 2), (0, -1), (-1, -3), (-_S5, -2 * _S5), 1.4),
    "curved-a-ne": ((0, 2), (0, -1), (1, -3), (_S5, -2 * _S5), 1.4),
    "curved-b": ((1, 2), (-_S5, -2 * _S5), (-2, -2), (-_S2, -_S2), 1.8),
    "curved-b-ne": ((-1, 2), (_S5, -2 * _S5), (2, -2), (_S2, -_S2), 1.8),
}

ELEVATED_SPECS = {
    "elevated-straight-rail": {"piece": "straight", "budget": 9000, "lift": 4.2, "size": (2.4, 2.1)},
    "elevated-straight-rail-ne": {"piece": "straight-ne", "budget": 9000, "lift": 4.2, "size": (3.7, 3.7)},
    "elevated-half-diagonal-rail": {"piece": "half-diagonal", "budget": 9000, "lift": 4.2, "size": (4.1, 5.1)},
    "elevated-half-diagonal-rail-ne": {"piece": "half-diagonal-ne", "budget": 9000, "lift": 4.2, "size": (4.1, 5.1)},
    "elevated-curved-rail-a": {"piece": "curved-a", "budget": 9000, "lift": 4.2, "size": (3.2, 5.6)},
    "elevated-curved-rail-a-ne": {"piece": "curved-a-ne", "budget": 9000, "lift": 4.2, "size": (3.2, 5.6)},
    "elevated-curved-rail-b": {"piece": "curved-b", "budget": 9000, "lift": 4.2, "size": (4.9, 5.4)},
    "elevated-curved-rail-b-ne": {"piece": "curved-b-ne", "budget": 9000, "lift": 4.2, "size": (4.9, 5.4)},
}

# Used swatches (9 total, <= 10 limit), matching Foundry rail-ramp & rail-support.
PALETTE_SWATCHES = (
    "rail_tie",
    "rail_steel",
    "rustic_red",
    "rustic_sienna",
    "iron",
    "charcoal",
    "gunmetal",
    "rustic_steel",
    "rustic_brass",
)


def _v2_norm(v):
    length = hypot(v[0], v[1])
    return (v[0] / length, v[1] / length)


def _v2_add(a, b):
    return (a[0] + b[0], a[1] + b[1])


def _v2_sub(a, b):
    return (a[0] - b[0], a[1] - b[1])


def _v2_mul(a, k):
    return (a[0] * k, a[1] * k)


def _v2_lerp(a, b, f):
    return (a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f)


class TrackSpline:
    """Arc-length parameterised cubic Bezier matching tools/models/rails.py Track."""

    def __init__(self, piece):
        p0, d0, p1, d1, a = _PIECES[piece]
        # Factorio (x east, y south) -> Forge Z-up (x east, y north).
        self.p0 = (float(p0[0]), float(-p0[1]))
        self.p1 = (float(p1[0]), float(-p1[1]))
        self.d0 = _v2_norm((float(d0[0]), float(-d0[1])))
        self.d1 = _v2_norm((float(d1[0]), float(-d1[1])))
        self.curved = a is not None
        if a is None:
            dx, dy = self.p1[0] - self.p0[0], self.p1[1] - self.p0[1]
            a = hypot(dx, dy) / 3.0
        c1 = _v2_add(self.p0, _v2_mul(self.d0, a))
        c2 = _v2_sub(self.p1, _v2_mul(self.d1, a))
        n = 400
        self.pts = []
        for i in range(n + 1):
            t = i / n
            u = 1.0 - t
            u2, u3 = u * u, u * u * u
            t2, t3 = t * t, t * t * t
            self.pts.append((
                self.p0[0] * u3 + c1[0] * 3 * u2 * t + c2[0] * 3 * u * t2 + self.p1[0] * t3,
                self.p0[1] * u3 + c1[1] * 3 * u2 * t + c2[1] * 3 * u * t2 + self.p1[1] * t3,
            ))
        self.cum = [0.0]
        for q0, q1 in zip(self.pts, self.pts[1:]):
            self.cum.append(self.cum[-1] + hypot(q1[0] - q0[0], q1[1] - q0[1]))
        self.length = self.cum[-1]

    def at(self, s):
        """Return ((px, py), (tx, ty), (nx, ny)) with left normal n = (-ty, tx)."""
        s = min(max(s, 0.0), self.length)
        lo, hi = 0, len(self.cum) - 1
        while hi - lo > 1:
            mid = (lo + hi) // 2
            if self.cum[mid] <= s:
                lo = mid
            else:
                hi = mid
        f = (s - self.cum[lo]) / max(self.cum[hi] - self.cum[lo], 1e-9)
        p = _v2_lerp(self.pts[lo], self.pts[hi], f)
        if s <= 0.0:
            t = self.d0
        elif s >= self.length:
            t = self.d1
        else:
            t = _v2_norm(_v2_sub(self.pts[hi], self.pts[lo]))
        return p, t, (-t[1], t[0])

    def stations(self, step=0.34):
        """Smooth arc-length stations for swept girders/rails; 1 segment for straight pieces."""
        if not self.curved:
            return [0.0, self.length]
        n = max(2, int(ceil(self.length / step)))
        return [self.length * i / n for i in range(n + 1)]


def _pt3(p2, n2, across, z):
    return (p2[0] + n2[0] * across, p2[1] + n2[1] * across, z)


def _sweep(part, track, profile, mat, offset=0.0, z=0.0, step=0.34,
           edge_mats=None, cap_mat=None, caps=True):
    """Sweep a CCW (across, up) profile along `track` with zero jitter and clean UVs in [0, 1].

    Because (t, n, Z) is right-handed (cross(n, t) = -Z), quad [r0[j], r0[j2], r1[j2], r1[j]]
    always faces strictly outward, r0[::-1] faces -t0, and r_last faces +t1.
    """
    stations = track.stations(step)
    k = len(profile)
    rows = []
    tangents = []
    u_vals = []
    inv_len = 1.0 / max(track.length, 1e-6)
    for s in stations:
        p2, t2, n2 = track.at(s)
        tangents.append((t2[0], t2[1], 0.0))
        u_vals.append(0.12 + 0.76 * (s * inv_len))
        rows.append([_pt3(p2, n2, offset + a, z + h) for a, h in profile])

    # Precompute perimeter v coordinates strictly inside swatch padding [0.10, 0.90].
    perim = [0.0]
    for j in range(k):
        a0, h0 = profile[j]
        a1, h1 = profile[(j + 1) % k]
        perim.append(perim[-1] + hypot(a1 - a0, h1 - h0))
    total_p = max(perim[-1], 1e-6)
    v_vals = [0.10 + 0.80 * (d / total_p) for d in perim]

    for i in range(len(rows) - 1):
        r0, r1 = rows[i], rows[i + 1]
        u0, u1 = u_vals[i], u_vals[i + 1]
        for j in range(k):
            j2 = (j + 1) % k
            emat = edge_mats[j] if edge_mats else mat
            v0, v1 = v_vals[j], v_vals[j + 1]
            part.face(
                emat,
                [r0[j], r0[j2], r1[j2], r1[j]],
                uv=[(u0, v0), (u0, v1), (u1, v1), (u1, v0)],
            )

    if caps:
        cmat = cap_mat if cap_mat else mat
        t0 = mul(tangents[0], -1.0)
        t1 = tangents[-1]
        concave = k > 4
        uv_cap = [
            (0.15 + 0.70 * ((a - min(p[0] for p in profile)) / max(1e-6, max(p[0] for p in profile) - min(p[0] for p in profile))),
             0.15 + 0.70 * ((h - min(p[1] for p in profile)) / max(1e-6, max(p[1] for p in profile) - min(p[1] for p in profile))))
            for a, h in profile
        ]
        part.face(cmat, rows[0][::-1], uv=uv_cap[::-1], normals=[t0] * k, concave=concave)
        part.face(cmat, rows[-1], uv=uv_cap, normals=[t1] * k, concave=concave)


def _stud_cube(part, mat, center, normal, half_xy=0.018, depth=0.022, up=Z):
    """Low-cost 6-face rivet/bolt head protruding cleanly along `normal` (12 tris)."""
    n = unit(normal)
    u = unit(cross(up, n)) if abs(dot(n, up)) < 0.99 else (1.0, 0.0, 0.0)
    v = cross(n, u)
    base = add(center, mul(n, -depth * 0.20))
    tip = add(center, mul(n, depth * 0.80))
    part.beam(mat, base, tip, half_xy * 2.0, half_xy * 2.0, up=v)


def _build_deck(part, track):
    """Construct flanged side I-beam girders, inner stringers, painted guardrails,
    transverse cross-frames, upper red tie beams, stanchion posts, gussets, and X-bracing."""
    h = ELEVATION
    step = 0.34  # 16 segments on curved-a (sagitta ~1.1 mm)

    for side in (-1.0, 1.0):
        # 1. Outer cast-iron/gunmetal flanged I-beam girder (±1.00, z = 4.160..4.500).
        _sweep(
            part, track, GIRDER_PROFILE, "iron",
            offset=side * DECK_HALF, z=h, step=step,
            edge_mats=GIRDER_EDGE_MATS, cap_mat="iron",
        )
        # 2. Inner longitudinal under-tie stringer directly under each rail (±GAUGE, z = 4.355..4.500).
        _sweep(
            part, track, STRINGER_PROFILE, "charcoal",
            offset=side * GAUGE, z=h, step=step,
            edge_mats=STRINGER_EDGE_MATS, cap_mat="charcoal",
        )
        # 3. Outer painted brick-red kick-plate fascia (±1.10, z = 4.330..4.570).
        _sweep(
            part, track, KICK_PROFILE, "rustic_red",
            offset=side * (DECK_HALF + 0.10), z=h - 0.05, step=step,
            edge_mats=KICK_EDGE_MATS, cap_mat="rustic_sienna",
        )
        # 4. Top painted brick-red handrail bar (±1.12, z = 4.920..4.970).
        _sweep(
            part, track, HANDRAIL_PROFILE, "rustic_red",
            offset=side * (DECK_HALF + 0.12), z=h + 0.42, step=step,
        )
        # 5. Secondary mid safety rail bar (±1.118, z = 4.720..4.754).
        _sweep(
            part, track, MIDRAIL_PROFILE, "rustic_sienna",
            offset=side * (DECK_HALF + 0.118), z=h + 0.22, step=step,
        )

    # Cross-frame stations spaced ~0.67 tiles apart; inset ends slightly to prevent join z-fight.
    n_bays = max(2, round(track.length / 0.67))
    marks = [track.length * i / n_bays for i in range(n_bays + 1)]
    frame_pts = []
    for i, s in enumerate(marks):
        p2, t2, n2 = track.at(s)
        inset = 0.055 if i == 0 else (-0.055 if i == n_bays else 0.0)
        pc = _v2_add(p2, _v2_mul(t2, inset))
        yaw = atan2(t2[1], t2[0])
        is_end = i in (0, n_bays)
        frame_pts.append((pc, t2, n2))

        # Lower transverse steel cross-beam: center z = 4.180, depth = 0.070 -> bottom EXACTLY 4.145!
        a_bot = _pt3(pc, n2, DECK_HALF * 0.99, h - 0.320)
        b_bot = _pt3(pc, n2, -DECK_HALF * 0.99, h - 0.320)
        part.beam("iron", a_bot, b_bot, 0.072, 0.070, up=Z)

        # Upper muted brick-red transverse tie-beam visible right between sleepers (4.395..4.485).
        a_top = _pt3(pc, n2, DECK_HALF * 0.975, h - 0.060)
        b_top = _pt3(pc, n2, -DECK_HALF * 0.975, h - 0.060)
        part.beam("rustic_red", a_top, b_top, 0.088, 0.082, up=Z)

        for side in (-1.0, 1.0):
            # Vertical girder web stiffener ribs (inside and outside web pocket).
            for woff in (DECK_HALF - 0.048 * side, DECK_HALF + 0.048 * side):
                wpt = _pt3(pc, n2, side * woff, h - 0.168)
                part.box("rustic_sienna", wpt, (0.052, 0.044, 0.250), rot=(0.0, 0.0, yaw))

            # Bottom corner diagonal gusset brace tying cross-beam to girder web.
            g_lo = _pt3(pc, n2, side * (DECK_HALF - 0.24), h - 0.300)
            g_hi = _pt3(pc, n2, side * (DECK_HALF - 0.025), h - 0.125)
            part.beam("rustic_sienna", g_lo, g_hi, 0.046, 0.042, up=Z)

            # Outer guardrail stanchion post (4.35..4.93), base mounting shoe & top cap collar.
            post_c = _pt3(pc, n2, side * (DECK_HALF + 0.12), h + 0.220)
            part.box("rustic_red", post_c, (0.062, 0.058, 0.425), rot=(0.0, 0.0, yaw))
            shoe_c = _pt3(pc, n2, side * (DECK_HALF + 0.12), h - 0.025)
            part.box("rustic_sienna", shoe_c, (0.084, 0.072, 0.195), rot=(0.0, 0.0, yaw))
            cap_c = _pt3(pc, n2, side * (DECK_HALF + 0.12), h + 0.405)
            part.box("rustic_sienna", cap_c, (0.080, 0.074, 0.040), rot=(0.0, 0.0, yaw))

            # Exterior diagonal knee-brace tying stanchion base cleanly under the girder flange.
            knee_lo = _pt3(pc, n2, side * (DECK_HALF + 0.020), h - 0.300)
            knee_hi = _pt3(pc, n2, side * (DECK_HALF + 0.115), h - 0.065)
            part.beam("rustic_sienna", knee_lo, knee_hi, 0.042, 0.042, up=Z)

            # Outer rivet studs on stanchion collar & end brass inspection splice cap.
            out_n = (n2[0] * side, n2[1] * side, 0.0)
            rivet_mat = "rustic_brass" if is_end else "rustic_steel"
            _stud_cube(
                part, rivet_mat,
                _pt3(pc, n2, side * (DECK_HALF + 0.156), h - 0.025),
                out_n, half_xy=0.017, depth=0.020,
            )
            _stud_cube(
                part, "rustic_steel",
                _pt3(pc, n2, side * (DECK_HALF + 0.156), h + 0.240),
                out_n, half_xy=0.015, depth=0.018,
            )

    # Diagonal X-bracing bays + central gusset hubs + girder web rivets between frames.
    for (p0, _t0, n0), (p1, _t1, n1) in zip(frame_pts, frame_pts[1:]):
        for k in (-1.0, 1.0):
            a = _pt3(p0, n0, k * DECK_HALF * 0.94, h - 0.215)
            b = _pt3(p1, n1, -k * DECK_HALF * 0.94, h - 0.215)
            part.beam("rustic_sienna", a, b, 0.056, 0.044, up=Z)

        # Central dark-iron gusset plate + bolt at the X intersection.
        mid_p = _v2_lerp(p0, p1, 0.5)
        mid_t = _v2_norm(_v2_sub(p1, p0))
        mid_yaw = atan2(mid_t[1], mid_t[0])
        part.box("charcoal", (mid_p[0], mid_p[1], h - 0.215), (0.140, 0.140, 0.058), rot=(0.0, 0.0, mid_yaw))
        _stud_cube(part, "rustic_steel", (mid_p[0], mid_p[1], h - 0.180), Z, half_xy=0.018, depth=0.020, up=(1, 0, 0))

        # Mid-bay girder web rivet studs on both outer girder faces.
        mid_n = (-mid_t[1], mid_t[0])
        for side in (-1.0, 1.0):
            out_n = (mid_n[0] * side, mid_n[1] * side, 0.0)
            for z_off in (-0.175, -0.045):
                _stud_cube(
                    part, "rustic_steel",
                    _pt3(mid_p, mid_n, side * (DECK_HALF + (0.122 if z_off > -0.10 else 0.032)), h + z_off),
                    out_n, half_xy=0.015, depth=0.018,
                )


def _build_track(part, track, seed):
    """Lay weathered creosote wooden sleepers, bolted tie plates, spike heads, and swept rails."""
    rng = random.Random(seed)
    n_ties = max(1, round(track.length / TIE_STEP))
    tie_h = TIE_Z1 - TIE_Z0
    tie_zc = (TIE_Z0 + TIE_Z1) * 0.5

    for i in range(n_ties):
        s = track.length * (i + 0.5) / n_ties
        p2, t2, n2 = track.at(s)
        yaw = atan2(t2[1], t2[0]) + rng.uniform(-0.016, 0.016)
        w = TIE_WIDTH * rng.uniform(0.96, 1.04)
        # Beveled weathered creosote sleeper resting solidly on inner stringers.
        part.box("rail_tie", (p2[0], p2[1], tie_zc), (w, TIE_HALF * 2.0, tie_h), bevel=0.010, rot=(0.0, 0.0, yaw))

        # Tie plates + twin spike heads under both rails.
        for side in (-1.0, 1.0):
            q2 = _v2_add(p2, _v2_mul(n2, side * GAUGE))
            plate_zc = (TIE_Z1 + PLATE_Z) * 0.5
            part.box(
                "iron", (q2[0], q2[1], plate_zc),
                (0.168, 0.244, PLATE_Z - TIE_Z1 + 0.004),
                rot=(0.0, 0.0, yaw),
            )
            for k in (-1.0, 1.0):
                sp2 = _v2_add(q2, _v2_mul(n2, k * 0.088))
                _stud_cube(part, "rustic_steel", (sp2[0], sp2[1], PLATE_Z + 0.004), Z,
                           half_xy=0.017, depth=0.020, up=(t2[0], t2[1], 0.0))

    # Swept flanged I-profile steel rails (bright worn steel head, darker iron web/foot).
    for side in (-1.0, 1.0):
        _sweep(
            part, track, RAIL_PROFILE, "rail_steel",
            offset=side * GAUGE, z=RAIL_Z, step=0.34,
            edge_mats=RAIL_EDGE_MATS, cap_mat="rail_steel",
        )


def build_elevated_rail(name):
    """Build one Foundry elevated rail piece Model by prototype name."""
    if name not in ELEVATED_SPECS:
        raise KeyError(f"Unknown elevated rail piece: {name!r}")
    piece = ELEVATED_SPECS[name]["piece"]
    track = TrackSpline(piece)
    m = Model(name, seconds=2.0)
    _build_deck(m.body, track)
    _build_track(m.body, track, seed=zlib.crc32(piece.encode()))
    return m


def build_all_elevated_rails():
    """Return dict {name: Model} for all 8 elevated rail pieces."""
    return {name: build_elevated_rail(name) for name in ELEVATED_SPECS}


def validate(out_dir=DEFAULT_OUT, export=True):
    """Validate geometry invariants for all 8 elevated rails and optionally export GLBs."""
    out_dir = Path(out_dir)
    if export:
        out_dir.mkdir(parents=True, exist_ok=True)
    summary = {}
    models = build_all_elevated_rails()

    for name, m in models.items():
        spec = ELEVATED_SPECS[name]
        names = [p.name for p in m.parts]
        assert names == ["body"], f"{name}: expected static ['body'] node, got {names}"

        tris = 0
        swatches = set()
        lo = [float("inf")] * 3
        hi = [float("-inf")] * 3
        for p in m.parts:
            assert p.groups, f"{name}: empty part {p.name}"
            for _, (verts, idxs) in p.groups.items():
                tris += len(idxs) // 3
                for i in range(0, len(idxs), 3):
                    a, b, c = [verts[k][0] for k in idxs[i:i + 3]]
                    nv = cross(sub(b, a), sub(c, a))
                    assert dot(nv, nv) > 1e-20, f"{name}: degenerate triangle"
                for pos, nrm, uv in verts:
                    for ax in range(3):
                        lo[ax] = min(lo[ax], pos[ax])
                        hi[ax] = max(hi[ax], pos[ax])
                    nlen2 = dot(nrm, nrm)
                    assert abs(nlen2 - 1.0) < 1e-4, f"{name}: non-unit normal ({nlen2})"
                    assert 0.0 <= uv[0] <= 1.0 and 0.0 <= uv[1] <= 1.0, (
                        f"{name}: uv out of [0,1]: {uv}"
                    )
                    swatches.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))

        assert tris <= spec["budget"], f"{name}: {tris} tris exceeds budget {spec['budget']}"
        assert len(swatches) <= 10, f"{name}: {len(swatches)} swatches (> 10)"
        assert 4.14 <= lo[1] <= 4.18, f"{name}: min_y={lo[1]:.4f} outside [4.14, 4.18]"

        if export:
            m.save(out_dir / f"{name}.glb")

        used_names = [list(finish.PALETTE)[idx] for idx in sorted(swatches)]
        summary[name] = {
            "tris": tris,
            "swatches": len(swatches),
            "swatch_names": used_names,
            "min": [round(x, 3) for x in lo],
            "max": [round(x, 3) for x in hi],
            "parts": names,
        }
        print(
            f"{name:32s}  {tris:5d} tris  {len(swatches):2d} swatches  "
            f"y=[{lo[1]:.3f}, {hi[1]:.3f}]  "
            f"xz=[{lo[0]:.2f}..{hi[0]:.2f}, {lo[2]:.2f}..{hi[2]:.2f}]"
        )

    if export:
        print(f"Exported {len(models)} GLBs to {out_dir}")
    return summary


if __name__ == "__main__":
    validate()
