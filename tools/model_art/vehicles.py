"""Foundry Batch 019: Vehicles and railway wagons.

Built in Blender Z-up tile coordinates (+Y north, +X east, +Z up) using forge.py primitives
and finish.py swatches only (<= 16 distinct swatches per model). Exported via Model.save()
to Godot Y-up (-Z north) at exact placeholder node names and animation pivots.

Models:
    - build_car()                  -> Model("car")
    - build_tank()                 -> Model("tank")
    - build_spidertron()           -> Model("spidertron")
    - build_artillery_wagon()      -> Model("artillery-wagon")
    - build_infinity_cargo_wagon() -> Model("infinity-cargo-wagon")
    - validate()                   -> dict of triangle counts, pivots & budget checks
"""

from math import acos, atan2, cos, hypot, pi, radians, sin, sqrt, tau
from pathlib import Path
import json
import struct

import finish
from forge import Model, O, X, Y, Z, add, cross, dot, mul, rotate, sub, unit
import mechanisms


# ---------------------------------------------------------------------------------------------
# Exact placeholder animation pivots (Blender Z-up: gx, -gz, gy from Godot placeholder GLBs)

CAR_PIVOTS = {
    "body": (0.0, 0.0, 0.0),
    "anim_engine_fan": (0.0, -0.96, 0.7),
    "anim_headlight": (0.0, 1.345, 0.63),
    "anim_steer_front": (-0.745, 0.985, 0.358),
    "anim_steer_front.001": (0.745, 0.985, 0.358),
    "anim_wheel_front": (-0.745, 0.985, 0.358),
    "anim_wheel_front.001": (0.745, 0.985, 0.358),
    "anim_wheel_rear": (-0.745, -0.655, 0.41),
    "anim_wheel_rear.001": (0.745, -0.655, 0.41),
    "anim_turret_head": (0.0, 0.0, 0.99),
    "anim_turret_barrel": (0.0, 0.0, 0.99),
}

TANK_PIVOTS = {
    "body": (0.0, 0.0, 0.0),
    "anim_headlight": (0.0, 1.39, 0.78),
    "anim_tread_l": (-0.66, 0.0, 0.62),
    "anim_tread_r": (0.66, 0.0, 0.62),
    "anim_turret_head": (0.0, 0.0, 1.4),
    "anim_turret_barrel": (0.0, 0.0, 1.4),
    "anim_turret_coax": (0.0, 0.0, 1.4),
    "anim_wheel_track": (-0.66, -0.58, 0.22),
    "anim_wheel_track.001": (-0.66, -0.23, 0.22),
    "anim_wheel_track.002": (-0.66, 0.12, 0.22),
    "anim_wheel_track.003": (-0.66, 0.47, 0.22),
    "anim_wheel_track.004": (-0.66, 0.82, 0.22),
    "anim_wheel_track.005": (-0.66, 1.24, 0.39),
    "anim_wheel_track.006": (-0.66, -1.06, 0.34),
    "anim_wheel_track.007": (0.66, -0.58, 0.22),
    "anim_wheel_track.008": (0.66, -0.23, 0.22),
    "anim_wheel_track.009": (0.66, 0.12, 0.22),
    "anim_wheel_track.010": (0.66, 0.47, 0.22),
    "anim_wheel_track.011": (0.66, 0.82, 0.22),
    "anim_wheel_track.012": (0.66, 1.24, 0.39),
    "anim_wheel_track.013": (0.66, -1.06, 0.34),
}

SPIDER_PIVOTS = {
    "body": (0.0, 0.0, 0.0),
    "anim_torso": (0.0, 0.0, 2.55),
    "anim_leg_upper": (-0.53906, 0.79062, 2.47),
    "anim_leg_upper.001": (0.53906, 0.79062, 2.47),
    "anim_leg_upper.002": (-0.82656, 0.35938, 2.47),
    "anim_leg_upper.003": (0.82656, 0.35938, 2.47),
    "anim_leg_upper.004": (-0.89844, -0.14375, 2.47),
    "anim_leg_upper.005": (0.89844, -0.14375, 2.47),
    "anim_leg_upper.006": (-0.53906, -0.61094, 2.47),
    "anim_leg_upper.007": (0.53906, -0.61094, 2.47),
    "anim_leg_lower": (-1.22344, 1.47438, 3.8),
    "anim_leg_lower.001": (1.22344, 1.47438, 3.8),
    "anim_leg_lower.002": (-1.69594, 0.61563, 3.8),
    "anim_leg_lower.003": (1.69594, 0.61563, 3.8),
    "anim_leg_lower.004": (-1.73906, -0.48625, 3.8),
    "anim_leg_lower.005": (1.73906, -0.48625, 3.8),
    "anim_leg_lower.006": (-1.22344, -1.36656, 3.8),
    "anim_leg_lower.007": (1.22344, -1.36656, 3.8),
}

# Rest foot targets matching Factorio's spider_engine.legs (paired with SPIDER_PIVOTS above).
SPIDER_FEET = [
    (-2.25, 2.50, 0.0), (2.25, 2.50, 0.0),
    (-3.00, 1.00, 0.0), (3.00, 1.00, 0.0),
    (-3.00, -1.00, 0.0), (3.00, -1.00, 0.0),
    (-2.25, -2.50, 0.0), (2.25, -2.50, 0.0),
]

ARTILLERY_PIVOTS = {
    "body": (0.0, 0.0, 0.0),
    "anim_turret_head": (0.0, -2.07, 1.9),
    "anim_turret_barrel": (0.0, -2.07, 1.9),
    "anim_wheel_rail": (0.0, -2.5, 0.36),
    "anim_wheel_rail.001": (0.0, -1.5, 0.36),
    "anim_wheel_rail.002": (0.0, 1.5, 0.36),
    "anim_wheel_rail.003": (0.0, 2.5, 0.36),
}

INFINITY_CARGO_PIVOTS = {
    "body": (0.0, 0.0, 0.0),
    "anim_door_wagon_w": (-0.42, 0.0, 2.13),
    "anim_door_wagon_e": (0.42, 0.0, 2.13),
    "anim_wheel_rail": (0.0, -2.5, 0.36),
    "anim_wheel_rail.001": (0.0, -1.5, 0.36),
    "anim_wheel_rail.002": (0.0, 1.5, 0.36),
    "anim_wheel_rail.003": (0.0, 2.5, 0.36),
}

EXPECTED_PIVOTS = {
    "car": CAR_PIVOTS,
    "tank": TANK_PIVOTS,
    "spidertron": SPIDER_PIVOTS,
    "artillery-wagon": ARTILLERY_PIVOTS,
    "infinity-cargo-wagon": INFINITY_CARGO_PIVOTS,
}

# Closed-loop 3-circle caterpillar track contour (matches vehicle_anim.gd verbatim).
TANK_CIRCLES = ((-1.06, 0.34, 0.28), (0.82, 0.22, 0.16), (1.24, 0.39, 0.23))
TANK_CLEATS = 32
TANK_CLEAT_START_Y = 0.85


# ---------------------------------------------------------------------------------------------
# Shared geometry helpers (pure math on forge.Part)

def _slab(part, mat, x0, y0, z0, x1, y1, z1, bevel=0.0):
    cx = (x0 + x1) * 0.5
    cy = (y0 + y1) * 0.5
    cz = (z0 + z1) * 0.5
    sx = abs(x1 - x0)
    sy = abs(y1 - y0)
    sz = abs(z1 - z0)
    part.box(mat, (cx, cy, cz), (sx, sy, sz), bevel=bevel)


def _extrude_yz(part, mat, pts_yz, x0, x1):
    pts = [(x0, y, z) for y, z in pts_yz]
    part.prism(mat, pts, (x1 - x0, 0.0, 0.0))


def _extrude_xz(part, mat, pts_xz, y0, y1):
    pts = [(x, y0, z) for x, z in pts_xz]
    part.prism(mat, pts, (0.0, y1 - y0, 0.0))


def _extrude_xy(part, mat, pts_xy, z0, z1):
    pts = [(x, y, z0) for x, y in pts_xy]
    part.prism(mat, pts, (0.0, 0.0, z1 - z0))


def _mirrored_xz(half):
    return half + [(-x, z) for x, z in reversed(half)]


def _rivet_line(part, p0, p1, count, normal, r=0.014, h=0.014, mat="rustic_steel", segs=4):
    n = unit(normal)
    up = Y if abs(dot(n, Z)) > 0.99 else Z
    u = unit(cross(up, n))
    v = cross(n, u)
    for i in range(count):
        t = 0.5 if count == 1 else i / (count - 1)
        pos = add(p0, mul(sub(p1, p0), t))
        # Crisp 4-sided raised rivet cap (10 tris, no unseen back face).
        top = add(pos, mul(n, h * 0.75))
        base = add(pos, mul(n, h * 0.05))
        bpts = [
            add(base, add(mul(u, r), mul(v, r))),
            add(base, add(mul(u, -r), mul(v, r))),
            add(base, add(mul(u, -r), mul(v, -r))),
            add(base, add(mul(u, r), mul(v, -r))),
        ]
        tpts = [
            add(top, add(mul(u, r * 0.72), mul(v, r * 0.72))),
            add(top, add(mul(u, -r * 0.72), mul(v, r * 0.72))),
            add(top, add(mul(u, -r * 0.72), mul(v, -r * 0.72))),
            add(top, add(mul(u, r * 0.72), mul(v, -r * 0.72))),
        ]
        part.face(mat, tpts)
        for k in range(4):
            j = (k + 1) % 4
            part.face(mat, [bpts[k], bpts[j], tpts[j], tpts[k]])


def _bolt_ring(part, center, axis, radius, count, r=0.016, h=0.016, mat="rustic_steel", start=0.0):
    w = unit(axis)
    up = Y if abs(dot(w, Z)) > 0.99 else Z
    u = unit(cross(up, w))
    v = cross(w, u)
    for i in range(count):
        ang = start + tau * i / count
        off = add(mul(u, radius * cos(ang)), mul(v, radius * sin(ang)))
        pos = add(center, off)
        top = add(pos, mul(w, h * 0.75))
        base = add(pos, mul(w, h * 0.05))
        bpts = [
            add(base, add(mul(u, r), mul(v, r))),
            add(base, add(mul(u, -r), mul(v, r))),
            add(base, add(mul(u, -r), mul(v, -r))),
            add(base, add(mul(u, r), mul(v, -r))),
        ]
        tpts = [
            add(top, add(mul(u, r * 0.72), mul(v, r * 0.72))),
            add(top, add(mul(u, -r * 0.72), mul(v, r * 0.72))),
            add(top, add(mul(u, -r * 0.72), mul(v, -r * 0.72))),
            add(top, add(mul(u, r * 0.72), mul(v, -r * 0.72))),
        ]
        part.face(mat, tpts)
        for k in range(4):
            j = (k + 1) % 4
            part.face(mat, [bpts[k], bpts[j], tpts[j], tpts[k]])


def _sphere(part, mat, center, r, segs=10, rings=5, scale=(1.0, 1.0, 1.0), hemi=False):
    """Low-poly faceted sphere/dome built cleanly without degenerate pole quads."""
    cx, cy, cz = center
    sx, sy, sz = scale
    phi_min = 0.0 if hemi else -pi * 0.5
    phi_max = pi * 0.5
    ring_pts = []
    for k in range(rings + 1):
        phi = phi_min + (phi_max - phi_min) * k / rings
        cp, sp = cos(phi), sin(phi)
        if abs(cp) < 1e-4:
            ring_pts.append([(cx, cy, cz + sz * r * sp)])
        else:
            ring_pts.append([
                (cx + sx * r * cp * cos(tau * i / segs),
                 cy + sy * r * cp * sin(tau * i / segs),
                 cz + sz * r * sp)
                for i in range(segs)
            ])
    for k in range(rings):
        r0, r1 = ring_pts[k], ring_pts[k + 1]
        if len(r0) == 1 and len(r1) > 1:
            pole = r0[0]
            for i in range(segs):
                j = (i + 1) % segs
                part.face(mat, [pole, r1[j], r1[i]])
        elif len(r1) == 1 and len(r0) > 1:
            pole = r1[0]
            for i in range(segs):
                j = (i + 1) % segs
                part.face(mat, [r0[i], r0[j], pole])
        elif len(r0) > 1 and len(r1) > 1:
            for i in range(segs):
                j = (i + 1) % segs
                part.face(mat, [r0[i], r0[j], r1[j], r1[i]])
    if hemi and len(ring_pts[0]) > 1:
        part.face(mat, ring_pts[0][::-1])


def _dome_profile(part, mat, center, profile_rz, segs=18, scale_xy=(1.0, 1.0),
                  cap_top=True, cap_bot=False, smooth=True):
    """Smooth revolved dome from list of (radius, z_offset) pairs around center."""
    cx, cy, cz = center
    sx, sy = scale_xy
    rings = []
    normals = []
    n_prof = len(profile_rz)
    for k, (r, dz) in enumerate(profile_rz):
        if k == 0:
            dr = profile_rz[1][0] - r
            ddz = profile_rz[1][1] - dz
        elif k == n_prof - 1:
            dr = r - profile_rz[k - 1][0]
            ddz = dz - profile_rz[k - 1][1]
        else:
            dr = profile_rz[k + 1][0] - profile_rz[k - 1][0]
            ddz = profile_rz[k + 1][1] - profile_rz[k - 1][1]
        # Outward radial/vertical normal from tangent (dr, ddz).
        nr, nz = ddz, -dr
        nl = hypot(nr, nz)
        nr, nz = (nr / nl, nz / nl) if nl > 1e-8 else (0.0, 1.0)
        if r <= 1e-4:
            rings.append([(cx, cy, cz + dz)])
            normals.append([(0.0, 0.0, 1.0 if nz >= 0 else -1.0)])
        else:
            r_pts, r_nrm = [], []
            for i in range(segs):
                a = tau * i / segs
                ca, sa = cos(a), sin(a)
                r_pts.append((cx + sx * r * ca, cy + sy * r * sa, cz + dz))
                nx, ny = nr * ca / max(sx, 1e-4), nr * sa / max(sy, 1e-4)
                ln = sqrt(nx * nx + ny * ny + nz * nz)
                r_nrm.append((nx / ln, ny / ln, nz / ln))
            rings.append(r_pts)
            normals.append(r_nrm)
    for k in range(n_prof - 1):
        r0, r1 = rings[k], rings[k + 1]
        n0, n1 = normals[k], normals[k + 1]
        if len(r0) > 1 and len(r1) > 1:
            for i in range(segs):
                j = (i + 1) % segs
                u0, u1 = i / segs, (i + 1) / segs
                v0, v1 = k / max(1, n_prof - 1), (k + 1) / max(1, n_prof - 1)
                nrm = [n0[i], n0[j], n1[j], n1[i]] if smooth else None
                part.face(mat, [r0[i], r0[j], r1[j], r1[i]],
                          uv=[(u0, v0), (u1, v0), (u1, v1), (u0, v1)], normals=nrm)
        elif len(r0) > 1 and len(r1) == 1:
            for i in range(segs):
                j = (i + 1) % segs
                nrm = [n0[i], n0[j], n1[0]] if smooth else None
                part.face(mat, [r0[i], r0[j], r1[0]],
                          uv=[(i / segs, 0.7), ((i + 1) / segs, 0.7), (0.5, 1.0)], normals=nrm)
        elif len(r0) == 1 and len(r1) > 1:
            for i in range(segs):
                j = (i + 1) % segs
                nrm = [n0[0], n1[j], n1[i]] if smooth else None
                part.face(mat, [r0[0], r1[j], r1[i]],
                          uv=[(0.5, 0.0), ((i + 1) / segs, 0.3), (i / segs, 0.3)], normals=nrm)
    if cap_top and len(rings[-1]) > 1:
        part.face(mat, rings[-1])
    if cap_bot and len(rings[0]) > 1:
        part.face(mat, rings[0][::-1])


def _hazard_quad(part, mat, pts, u0=0.0, v0=0.0, u1=1.0, v1=1.0):
    """Quad with explicit UVs so hazard stripes align cleanly along edges."""
    part.face(mat, pts, uv=[(u0, v0), (u1, v0), (u1, v1), (u0, v1)])


def _coil_spring(part, a, b, radius, wire_r, turns=4, segs_per_turn=5, mat="rustic_steel", sides=4):
    span = sub(b, a)
    w = unit(span)
    up = Y if abs(dot(w, Z)) > 0.99 else Z
    u = unit(cross(up, w))
    v = cross(w, u)
    steps = turns * segs_per_turn
    pts = []
    for i in range(steps + 1):
        t = i / steps
        ang = tau * turns * t
        c = add(a, mul(span, t))
        pts.append(add(c, add(mul(u, radius * cos(ang)), mul(v, radius * sin(ang)))))
    part.pipe(mat, pts, wire_r, sides)


def _curved_pipe(part, mat, points, r, n=5, bend_r=0.14, bend_steps=1):
    mechanisms.curved_pipe(part, mat, points, r, n=n, bend_r=bend_r, bend_steps=bend_steps,
                           flange_mat="iron", flanges=False)


def _cycle_fender(part, x, y, z, r_in, r_out, width, a0_deg, a1_deg, segs=10,
                  mat="rustic_enamel", liner_mat="iron"):
    outer = []
    inner = []
    liner = []
    for k in range(segs + 1):
        a = radians(a0_deg + (a1_deg - a0_deg) * k / segs)
        ca, sa = cos(a), sin(a)
        outer.append((y + r_out * ca, z + r_out * sa))
        inner.append((y + r_in * ca, z + r_in * sa))
        liner.append((y + (r_in - 0.012) * ca, z + (r_in - 0.012) * sa))
    _extrude_yz(part, mat, outer + list(reversed(inner)), x - width * 0.5, x + width * 0.5)
    _extrude_yz(part, liner_mat, inner + list(reversed(liner)), x - width * 0.46, x + width * 0.46)


def _tread_tyre(part, cx, cy, cz, r, w, segs=12, lugs=12):
    """Chunky off-road tyre with 12 symmetric lugs touching exactly z = cz +- r."""
    sx = 1.0 if cx >= 0 else -1.0
    hx = w * 0.5
    # Main carcass slightly inset for lugs.
    part.cyl("rubber", (cx - hx, cy, cz), (cx + hx, cy, cz), r - 0.014, segs)
    # Beveled shoulder rings.
    for end_s in (-1.0, 1.0):
        x0 = cx + end_s * (hx - 0.032)
        x1 = cx + end_s * (hx + 0.008)
        part.cyl("rubber", (x0, cy, cz), (x1, cy, cz), r - 0.018, segs, r2=r - 0.048, caps=True)
    # 12 symmetric tread lugs hitting exact top (90 deg) and bottom (270 deg).
    lug_len = 0.056
    lug_h = 0.014
    for k in range(lugs):
        a = tau * k / lugs
        ca, sa = cos(a), sin(a)
        ly = cy + ca * (r - lug_h * 0.5)
        lz = cz + sa * (r - lug_h * 0.5)
        part.box("rubber", (cx, ly, lz), (w * 0.84, lug_len, lug_h), rot=(a - pi * 0.5, 0.0, 0.0))
    # Outer deep-dish bolted dark steel rim (matches Factorio's dark grimy wheel hubs).
    out_x = cx + sx * hx
    part.ring("iron", (out_x - sx * 0.025, cy, cz), (out_x + sx * 0.020, cy, cz),
              r * 0.60, r * 0.46, 10)
    part.cyl("black", (out_x - sx * 0.012, cy, cz), (out_x + sx * 0.005, cy, cz), r * 0.49, 10)
    part.cyl("charcoal", (out_x + sx * 0.002, cy, cz), (out_x + sx * 0.042, cy, cz), r * 0.24, 8)
    part.cyl("gunmetal", (out_x + sx * 0.038, cy, cz), (out_x + sx * 0.056, cy, cz), r * 0.13, 6)
    for k in range(6):
        a = tau * k / 6
        sy_dir, sz_dir = cos(a), sin(a)
        p0 = (out_x + sx * 0.018, cy + sy_dir * r * 0.20, cz + sz_dir * r * 0.20)
        p1 = (out_x + sx * 0.010, cy + sy_dir * r * 0.50, cz + sz_dir * r * 0.50)
        part.beam("gunmetal", p0, p1, 0.036, 0.024, up=(sx, 0.0, 0.0))
        bx = out_x + sx * 0.030
        part.cyl("gunmetal", (bx, cy + cos(a + 0.52) * r * 0.35, cz + sin(a + 0.52) * r * 0.35),
                 (bx + sx * 0.020, cy + cos(a + 0.52) * r * 0.35, cz + sin(a + 0.52) * r * 0.35), 0.018, 4)
    # Inner hub plate.
    in_x = cx - sx * hx
    part.cyl("iron", (in_x - sx * 0.018, cy, cz), (in_x + sx * 0.015, cy, cz), r * 0.45, 8)


def _tank_track_segments():
    c0, c1, c2 = TANK_CIRCLES

    def ext_tangent(a, b):
        ay, az, ra = a
        by, bz, rb = b
        dy, dz = by - ay, bz - az
        d = hypot(dy, dz)
        ang = atan2(dz, dy) + acos((ra - rb) / d)
        nx, nz = cos(ang), sin(ang)
        return (ay + ra * nx, az + ra * nz), (by + rb * nx, bz + rb * nz), ang

    top_a, top_b, ang_top = ext_tangent(c0, c2)
    diag_a, diag_b, ang_diag = ext_tangent(c2, c1)
    bot_a, bot_b, ang_bot = ext_tangent(c1, c0)
    segs = [
        ("line", (TANK_CLEAT_START_Y, top_b[1]), top_b, ang_top),
        ("arc", c2, ang_top, ang_diag),
        ("line", diag_a, diag_b, ang_diag),
        ("arc", c1, ang_diag, ang_bot - tau if ang_bot > ang_diag else ang_bot),
        ("line", bot_a, bot_b, ang_bot),
        ("arc", c0, ang_bot if ang_bot < ang_top else ang_bot - tau, ang_top - tau),
        ("line", top_a, (TANK_CLEAT_START_Y, top_a[1]), ang_top),
    ]
    out = []
    total = 0.0
    for seg in segs:
        if seg[0] == "line":
            _, p0, p1, ang = seg
            length = hypot(p1[0] - p0[0], p1[1] - p0[1])
            out.append(("line", length, p0, p1, ang))
        else:
            _, (cy, cz, r), a0, a1 = seg
            while a1 > a0:
                a1 -= tau
            length = r * (a0 - a1)
            out.append(("arc", length, cy, cz, r, a0, a1))
        total += length
    return out, total


_TANK_SEGS, _TANK_PERIM = _tank_track_segments()


def _tank_track_sample(s):
    s = s % _TANK_PERIM
    for seg in _TANK_SEGS:
        length = seg[1]
        if s <= length or seg is _TANK_SEGS[-1]:
            t = 0.0 if length <= 1e-8 else min(1.0, s / length)
            if seg[0] == "line":
                _, _, p0, p1, ang = seg
                return p0[0] + (p1[0] - p0[0]) * t, p0[1] + (p1[1] - p0[1]) * t, ang
            _, _, cy, cz, r, a0, a1 = seg
            ang = a0 + (a1 - a0) * t
            return cy + r * cos(ang), cz + r * sin(ang), ang
        s -= length
    return TANK_CLEAT_START_Y, 0.62, pi * 0.5


def _rail_axle(part, y, gauge_half=0.75, r=0.36):
    """Flanged-profile steel rail wheelset with spoked face & axle boxes (lowest z == 0.0)."""
    part.cyl("rustic_steel", (-gauge_half - 0.10, y, r), (gauge_half + 0.10, y, r), 0.062, 6)
    for sx in (-1.0, 1.0):
        wx = sx * gauge_half
        # Outer tread cylinder (radius exactly 0.36 so lowest point is z = 0.0).
        part.cyl("black", (wx - 0.062, y, r), (wx + 0.062, y, r), r, 12)
        # Inner raised shoulder ring (same outer radius keeps bottom strictly >= 0.0).
        part.cyl("gunmetal", (wx - sx * 0.068, y, r), (wx - sx * 0.044, y, r), r, 12, r2=r * 0.90, caps=False)
        # Axle boss & hub cap.
        part.cyl("iron", (wx + sx * 0.04, y, r), (wx + sx * 0.10, y, r), 0.135, 8)
        part.cyl("rustic_steel", (wx + sx * 0.095, y, r), (wx + sx * 0.125, y, r), 0.082, 6)
        # 4 radial spokes / web ribs so rotation reads clearly.
        for k in range(4):
            a = tau * k / 4
            p0 = (wx + sx * 0.052, y + cos(a) * 0.10, r + sin(a) * 0.10)
            p1 = (wx + sx * 0.052, y + cos(a) * (r * 0.80), r + sin(a) * (r * 0.80))
            part.beam("rustic_steel", p0, p1, 0.044, 0.030, up=(sx, 0.0, 0.0))


def _rail_bogie(body, y, frame_mat="pole_rust", dark_mat="iron", steel_mat="rustic_steel", open_frame=False):
    """Twin-axle industrial bogie sideframes, coil springs, brake shoes, and bolster beam."""
    for sx in (-1.0, 1.0):
        fx = sx * 0.89
        pts = [
            (y - 0.86, 0.28), (y + 0.86, 0.28), (y + 0.86, 0.44),
            (y + 0.68, 0.66), (y + 0.30, 0.82), (y - 0.30, 0.82),
            (y - 0.68, 0.66), (y - 0.86, 0.44),
        ]
        if open_frame:
            # Artillery sideframes expose the running wheels below the top chord.
            for sign in (-1, 1):
                body.beam(frame_mat, (fx, y + sign * 0.5, 0.42), (fx, y + sign * 0.62, 0.582),
                          0.092, 0.078, up=X)
                body.beam(frame_mat, (fx, y + sign * 0.62, 0.582), (fx, y + sign * 0.19, 0.717),
                          0.096, 0.078, up=X)
        else:
            _extrude_yz(body, frame_mat, pts, fx - 0.055, fx + 0.055)
        _slab(body, dark_mat, fx - 0.068, y - 0.78, 0.25, fx + 0.068, y + 0.78, 0.32)
        _slab(body, dark_mat, fx - 0.072, y - 0.26, 0.66, fx + 0.072, y + 0.26, 0.86)
        # Twin coil spring nest inside bolster window.
        for dy in (-0.11, 0.11):
            body.cyl("black", (fx + sx * 0.02, y + dy, 0.34), (fx + sx * 0.02, y + dy, 0.68), 0.048, 6)
            for k in range(3):
                sz = 0.40 + k * 0.095
                body.cyl(steel_mat, (fx + sx * 0.02, y + dy, sz - 0.018),
                         (fx + sx * 0.02, y + dy, sz + 0.018), 0.068, 6)
        for dy in (-0.5, 0.5):
            _slab(body, dark_mat, fx - 0.085, y + dy - 0.12, 0.26,
                  fx + 0.085, y + dy + 0.12, 0.50)
            _rivet_line(body, (fx + sx * 0.088, y + dy - 0.06, 0.38),
                        (fx + sx * 0.088, y + dy + 0.06, 0.38), 2, (sx, 0, 0), r=0.02, mat=steel_mat)
            bs_y = y + dy * 0.38
            _slab(body, "black", sx * 0.69, bs_y - 0.04, 0.24, sx * 0.81, bs_y + 0.04, 0.44)
        body.cyl("gunmetal", (fx, y, 0.82), (fx, y, 1.00), 0.11, 6)
    _slab(body, frame_mat, -0.94, y - 0.24, 0.78, 0.94, y + 0.24, 1.04)
    body.cyl("iron", (-0.82, y, 0.34), (0.82, y, 0.34), 0.028, 5)


def _rail_buffers(body, y_end):
    """End buffer beam, twin sprung buffers, knuckle coupler, and brake hose loop."""
    sy = 1.0 if y_end > 0 else -1.0
    # Heavy buffer beam.
    _slab(body, "gunmetal", -0.98, y_end - sy * 0.24, 0.72, 0.98, y_end - sy * 0.02, 1.02, bevel=0.02)
    # Twin cylindrical buffers with disc face plates.
    for sx in (-1.0, 1.0):
        bx = sx * 0.66
        body.cyl("iron", (bx, y_end - sy * 0.04, 0.87), (bx, y_end + sy * 0.16, 0.87), 0.075, 10)
        body.cyl("black", (bx, y_end + sy * 0.15, 0.87), (bx, y_end + sy * 0.19, 0.87), 0.135, 12)
        # End grab iron.
        _curved_pipe(body, "rustic_steel", [
            (sx * 0.36, y_end - sy * 0.04, 0.98),
            (sx * 0.36, y_end + sy * 0.06, 0.98),
            (sx * 0.82, y_end + sy * 0.06, 0.98),
            (sx * 0.82, y_end - sy * 0.04, 0.98),
        ], 0.016, n=6, bend_r=0.03, bend_steps=2)
    # Central knuckle coupler & draft pocket.
    _slab(body, "black", -0.22, y_end - sy * 0.30, 0.56, 0.22, y_end + sy * 0.06, 0.84, bevel=0.02)
    _slab(body, "iron", -0.10, y_end + sy * 0.04, 0.63, 0.10, y_end + sy * 0.22, 0.79, bevel=0.015)
    # Air-brake hose hanging beneath coupler.
    _curved_pipe(body, "black", [
        (0.28, y_end - sy * 0.06, 0.76),
        (0.28, y_end + sy * 0.06, 0.54),
        (0.14, y_end + sy * 0.10, 0.44),
    ], 0.022, n=6, bend_r=0.05, bend_steps=2)


# ---------------------------------------------------------------------------------------------
# 1. CAR (Factorio armored off-road industrial buggy)

def build_car():
    """Chipped ivory and dark-steel Factorio buggy facing north (+Y). <= 16 swatches."""
    m = Model("car")
    body = m.body

    # 4 wide chunky treaded wheels at exact placeholder pivots + exposed A-arms & coil-overs.
    wheel_specs = (
        ("anim_wheel_front", -0.745, 0.985, 0.358, 0.320, True),
        ("anim_wheel_front.001", 0.745, 0.985, 0.358, 0.320, True),
        ("anim_wheel_rear", -0.745, -0.655, 0.410, 0.365, False),
        ("anim_wheel_rear.001", 0.745, -0.655, 0.410, 0.365, False),
    )
    for wname, wx, wy, r, width, is_front in wheel_specs:
        sx = -1.0 if wx < 0 else 1.0
        wp = m.part(wname, pivot=(wx, wy, r), axis=X, motion=None)
        _tread_tyre(wp, wx, wy, r, r, width, segs=12, lugs=12)

        # Heavy dark upright hub knuckle & double wishbone tubular A-arms.
        _slab(body, "iron", min(sx * 0.54, sx * 0.65), wy - 0.06, r - 0.05,
              max(sx * 0.54, sx * 0.65), wy + 0.06, r + 0.16)
        for dy in (-0.15, 0.15):
            body.cyl("iron", (sx * 0.36, wy + dy * 1.45, 0.32), (sx * 0.59, wy + dy * 0.32, r - 0.03), 0.028, 6)
            body.cyl("gunmetal", (sx * 0.39, wy + dy * 1.15, 0.58), (sx * 0.59, wy + dy * 0.28, r + 0.10), 0.024, 6)
        # Exposed angled tubular corner shock tower & 4-ring coil-over damper.
        s_bot = (sx * 0.57, wy, r + 0.07)
        s_top = (sx * 0.43, wy, r + 0.50)
        body.cyl("charcoal", s_bot, s_top, 0.028, 6)
        s_dir = unit(sub(s_top, s_bot))
        for k in range(5):
            t = 0.18 + k * 0.16
            sc = add(s_bot, mul(sub(s_top, s_bot), t))
            body.cyl("rustic_steel", add(sc, mul(s_dir, -0.015)), add(sc, mul(s_dir, 0.015)), 0.056, 7)
        body.box("iron", (sx * 0.43, wy, r + 0.52), (0.09, 0.11, 0.065))
        # Outer angled roll-bar suspension brace strut (Factorio's signature A-bracket over wheels).
        for dy in (-0.14, 0.14):
            body.cyl("iron", (sx * 0.44, wy + dy * 0.4, r + 0.51),
                     (sx * 0.62, wy + dy * 1.55, r + 0.22), 0.020, 6)

        guard = body
        if is_front:
            sname = "anim_steer_front" if sx < 0 else "anim_steer_front.001"
            guard = m.part(sname, pivot=(wx, wy, r), axis=Z, motion=None)
        # The painted arches steer with their stays. Keep the stays inboard
        # of the rotating rubber and bolt them through the lip of the arch.
        _cycle_fender(guard, wx, wy, r, r + 0.024, r + 0.050, width + 0.045,
                      65, 151, segs=10, mat="paint/rustic_enamel", liner_mat="patina")
        inner = wx - sx * (width * 0.5 + 0.024)
        # A rolled outer lip follows the wheel arc.
        _cycle_fender(guard, wx + sx * (width * 0.5 + 0.016), wy, r, r + 0.031, r + 0.056,
                      0.022, 65, 151, segs=8, mat="paint/patina", liner_mat="black")
        for angle in (73, 141):
            dy, dz = cos(radians(angle)), sin(radians(angle))
            hub = (inner, wy, r)
            joint = (inner, wy + dy * (r + 0.035), r + dz * (r + 0.035))
            guard.cyl("iron", hub, joint, 0.020, 6)
            guard.cyl("patina", joint, add(joint, (sx * 0.056, 0, 0)), 0.029, 6)
        guard.cyl("gunmetal", (inner - sx * 0.043, wy, r), (inner + sx * 0.02, wy, r), 0.066, 8)

    # Skeletal chassis tub, dark steel side frame rails & rear live axle differential.
    _slab(body, "charcoal", -0.42, -1.08, 0.24, 0.42, 1.24, 0.46, bevel=0.025)
    for sx in (-1.0, 1.0):
        body.beam("iron", (sx * 0.44, -1.08, 0.36), (sx * 0.44, 1.26, 0.36), 0.07, 0.09)
    _slab(body, "patina", -0.47, -0.34, 0.38, 0.47, 0.42, 0.56, bevel=0.025)
    body.cyl("iron", (-0.60, -0.655, 0.410), (0.60, -0.655, 0.410), 0.050, 8)
    _sphere(body, "black", (0.0, -0.655, 0.410), 0.118, segs=10, rings=4)

    # Sloped dark-steel hood cheeks, slatted armored front louver deck (matches ref-south/east).
    hood_cheek = [(0.26, 0.46), (1.18, 0.46), (1.18, 0.60), (0.36, 0.94), (0.26, 0.94)]
    for sx in (-1.0, 1.0):
        x0, x1 = sorted((sx * 0.31, sx * 0.45))
        _extrude_yz(body, "patina", hood_cheek, x0, x1)
        _rivet_line(body, (sx * 0.38, 0.40, 0.935), (sx * 0.38, 1.12, 0.642), 6, (0, 0.38, 0.92), mat="iron")
    _extrude_yz(body, "black", [(0.34, 0.44), (1.16, 0.44), (1.16, 0.56), (0.38, 0.89), (0.34, 0.89)],
                -0.31, 0.31)
    # Rolled steel louvres, with a rust line below each overlapping lip.
    for k in range(11):
        t = (k + 0.5) / 11
        gy = 0.38 + 0.77 * t
        gz = 0.92 - 0.33 * t
        smat = "patina" if k % 3 == 0 else "pole_rust"
        body.beam(smat, (-0.31, gy, gz), (0.31, gy, gz), 0.042, 0.022, up=(0, 0.38, 0.92))
        body.cyl("rustic_steel", (-0.31, gy + 0.018, gz + 0.01),
                 (0.31, gy + 0.018, gz + 0.01), 0.012, 5, caps=False)
    for sx in (-1, 1):
        body.beam("iron", (sx * 0.316, 0.36, 0.92), (sx * 0.316, 1.16, 0.58),
                  0.04, 0.036, up=(0, 0.4, 1))

    # Rounded dark armored nose, riveted rust inspection plate, front tubular brush guard & headlights.
    _extrude_yz(body, "deck", [(1.08, 0.37), (1.35, 0.37), (1.35, 0.55), (1.24, 0.65), (1.08, 0.65)],
                -0.42, 0.42)
    _slab(body, "enamel", -0.25, 1.24, 0.42, 0.25, 1.37, 0.59, bevel=0.015)
    _slab(body, "iron", -0.42, 1.14, 0.61, 0.42, 1.28, 0.66, bevel=0.012)
    _rivet_line(body, (-0.20, 1.372, 0.54), (0.20, 1.372, 0.54), 5, (0, 1, 0), mat="iron")
    # Front tubular steel brush guard / bumper.
    body.cyl("iron", (-0.52, 1.39, 0.40), (0.52, 1.39, 0.40), 0.034, 8)
    body.cyl("iron", (-0.42, 1.38, 0.59), (0.42, 1.38, 0.59), 0.020, 6)
    for sx in (-1.0, 1.0):
        body.cyl("iron", (sx * 0.50, 1.39, 0.40), (sx * 0.40, 1.26, 0.40), 0.028, 6)
        body.cyl("iron", (sx * 0.40, 1.38, 0.40), (sx * 0.40, 1.38, 0.59), 0.020, 6)
        # Round headlight pod with brass bezel (matches ref-south!).
        body.cyl("gunmetal", (sx * 0.36, 1.22, 0.63), (sx * 0.36, 1.345, 0.63), 0.082, 12)
        body.ring("rustic_brass", (sx * 0.36, 1.325, 0.63), (sx * 0.36, 1.356, 0.63), 0.084, 0.060, 12)

    # Emissive twin headlights at exact placeholder pivot.
    hl = m.part("anim_headlight", pivot=CAR_PIVOTS["anim_headlight"], axis=Z, motion=None)
    for sx in (-1.0, 1.0):
        hl.cyl("lamp", (sx * 0.36, 1.340, 0.63), (sx * 0.36, 1.358, 0.63), 0.058, 12)

    # Low grimy armored cabin with rounded-corner doors, dark recessed side viewports & rusted seams.
    cab_sec = _mirrored_xz([(0.47, 0.46), (0.47, 0.80), (0.39, 0.96)])
    _extrude_xz(body, "paint/deck", cab_sec, -0.34, 0.34)
    # Front armored visor strip (low slit, matches real car).
    _slab(body, "iron", -0.37, 0.31, 0.83, 0.37, 0.37, 0.96, bevel=0.01)
    _slab(body, "black", -0.31, 0.355, 0.855, 0.31, 0.382, 0.925)
    for sx in (-1.0, 1.0):
        # Armored side door panel with thick bronze/patina bevel frame & dark recessed slit.
        x0, x1 = sorted((sx * 0.45, sx * 0.515))
        _slab(body, "paint/patina", x0, -0.26, 0.46, x1, 0.26, 0.83, bevel=0.022)
        _slab(body, "paint/enamel", min(sx * 0.48, sx * 0.525), -0.21, 0.50,
              max(sx * 0.48, sx * 0.525), 0.21, 0.79, bevel=0.018)
        _slab(body, "iron", min(sx * 0.512, sx * 0.534), -0.14, 0.60,
              max(sx * 0.512, sx * 0.534), 0.14, 0.75, bevel=0.012)
        _slab(body, "black", min(sx * 0.525, sx * 0.542), -0.105, 0.625,
              max(sx * 0.525, sx * 0.542), 0.105, 0.725)
        for ry, rz in ((-0.20, 0.51), (0.20, 0.51), (-0.20, 0.78), (0.20, 0.78)):
            _rivet_line(body, (sx * 0.525, ry, rz), (sx * 0.525, ry, rz), 1, (sx, 0, 0), r=0.014, mat="iron")
        # Rear quarter intake armor panel.
        _slab(body, "paint/patina", min(sx * 0.38, sx * 0.49), -0.54, 0.47,
              max(sx * 0.38, sx * 0.49), -0.32, 0.76, bevel=0.015)

    # Dark weathered cab roof plate & bolted turret collar ring.
    _slab(body, "paint/enamel", -0.39, -0.31, 0.94, 0.39, 0.32, 0.99, bevel=0.015)
    for sx in (-1, 1):
        body.beam("paint/rustic_enamel", (sx * 0.425, -0.305, 0.90), (sx * 0.425, 0.32, 0.90),
                  0.083, 0.093)
        body.cyl("iron", (sx * 0.433, -0.30, 0.954), (sx * 0.433, 0.34, 0.954), 0.018, 6)
    body.ring("gunmetal", (0.0, 0.0, 0.97), (0.0, 0.0, 1.03), 0.28, 0.19, 14)
    _bolt_ring(body, (0.0, 0.0, 1.03), Z, 0.235, 8, r=0.015, mat="iron")

    # Exposed rear engine bay: tubular steel roll-cage, V-engine, exhaust, hazard hose & fan.
    for sx in (-1.0, 1.0):
        _curved_pipe(body, "iron", [
            (sx * 0.36, -0.28, 0.96),
            (sx * 0.38, -0.70, 0.92),
            (sx * 0.42, -1.04, 0.56),
            (sx * 0.48, -1.10, 0.40),
        ], 0.028, n=6, bend_r=0.09, bend_steps=2)
        body.cyl("iron", (sx * 0.38, -0.70, 0.92), (sx * 0.42, -0.60, 0.44), 0.024, 6)
        body.cyl("pole_rust", (sx * 0.36, -0.30, 0.94), (sx * 0.32, -0.92, 0.74), 0.019, 6)
    body.cyl("iron", (-0.38, -0.70, 0.92), (0.38, -0.70, 0.92), 0.026, 6)
    # Cross bar tying rear roll cage over the fan shroud.
    body.cyl("pole_rust", (-0.38, -0.74, 0.89), (0.38, -0.74, 0.89), 0.022, 6)

    # Exposed V-engine block, cooling fins & intake manifold pipes.
    _slab(body, "black", -0.24, -0.90, 0.42, 0.24, -0.33, 0.78, bevel=0.02)
    _slab(body, "gunmetal", -0.17, -0.84, 0.76, 0.17, -0.36, 0.88, bevel=0.015)
    for sx in (-1.0, 1.0):
        body.box("iron", (sx * 0.19, -0.60, 0.70), (0.14, 0.42, 0.14),
                 bevel=0.014, rot=(0.0, sx * -0.48, 0.0))
        for k in range(4):
            ry = -0.76 + k * 0.105
            body.box("rustic_steel", (sx * 0.215, ry, 0.765), (0.145, 0.032, 0.020),
                     rot=(0.0, sx * -0.48, 0.0))
    # Rear-left curved rusted exhaust headers (matches ref-north & ref-west!).
    for dy in (-0.52, -0.66, -0.80):
        _curved_pipe(body, "pole_rust", [
            (-0.18, dy, 0.78), (-0.28, dy - 0.04, 0.90), (-0.24, dy - 0.10, 0.96),
        ], 0.024, n=5, bend_r=0.04, bend_steps=1)
    _curved_pipe(body, "gunmetal", [
        (0.16, -0.66, 0.86), (0.18, -0.88, 0.96), (0.04, -1.03, 0.94),
    ], 0.034, n=6, bend_r=0.06, bend_steps=2)
    # Rear circular cooling fan shroud.
    body.ring("gunmetal", (0.0, -0.99, 0.70), (0.0, -0.91, 0.70), 0.250, 0.198, 16)
    body.cyl("black", (0.0, -0.925, 0.70), (0.0, -0.895, 0.70), 0.198, 14)

    # Spinning engine cooling fan at exact placeholder pivot (rolls about Y -> Godot Z).
    fan = m.part("anim_engine_fan", pivot=CAR_PIVOTS["anim_engine_fan"], axis=Y, motion=None)
    fan.cyl("iron", (0.0, -0.99, 0.70), (0.0, -0.93, 0.70), 0.056, 8)
    for k in range(9):
        ang = tau * k / 9
        bx = cos(ang) * 0.115
        bz = 0.70 + sin(ang) * 0.115
        fan.box("rustic_steel", (bx, -0.96, bz), (0.145, 0.012, 0.040), rot=(0.46, -ang + 0.14, 0.0))

    # Rear tubular bumper bar with rusted corner brackets.
    body.cyl("iron", (-0.54, -1.11, 0.40), (0.54, -1.11, 0.40), 0.036, 8)
    for sx in (-1.0, 1.0):
        body.cyl("pole_rust", (sx * 0.50, -1.11, 0.40), (sx * 0.40, -1.00, 0.40), 0.030, 6)
        _slab(body, "pole_rust", sx * 0.31 - 0.03, -1.13, 0.36, sx * 0.31 + 0.03, -1.07, 0.46)

    # Signature chunky yellow/black corrugated intake hose looping rear-RIGHT (matches ref-north/east/3q!).
    _curved_pipe(body, "rustic_hazard", [
        (0.14, -0.44, 0.90),
        (0.32, -0.62, 1.02),
        (0.34, -0.84, 0.96),
        (0.264, -0.966, 0.746),
    ], 0.048, n=6, bend_r=0.09, bend_steps=2)
    # Reinforcing hoops run across the intake, perpendicular to each straight run.
    for a, b in [((0.32, -0.62, 1.02), (0.34, -0.84, 0.96)),
                 ((0.34, -0.84, 0.96), (0.264, -0.966, 0.746))]:
        axis = unit(sub(b, a))
        for k in range(4):
            center = add(a, mul(sub(b, a), (k + 1) / 5))
            body.cyl("black", add(center, mul(axis, -0.012)), add(center, mul(axis, 0.012)), 0.057, 7)
    # Thinner corrugated hoses tucked behind front wheels.
    for sx in (-1.0, 1.0):
        _curved_pipe(body, "rustic_hazard", [
            (sx * 0.45, 0.30, 0.50),
            (sx * 0.52, 0.48, 0.47),
            (sx * 0.44, 0.68, 0.48),
        ], 0.032, n=5, bend_r=0.05, bend_steps=1)

    # Compact low-profile gunmetal roof MG turret (`anim_turret_head`) + barrel (`anim_turret_barrel`).
    tz = CAR_PIVOTS["anim_turret_head"][2] + 0.10
    th = m.part("anim_turret_head", pivot=CAR_PIVOTS["anim_turret_head"], axis=Z, motion=None)
    th.cyl("iron", (0.0, 0.0, tz - 0.10), (0.0, 0.0, tz + 0.14), 0.098, 10)
    _slab(th, "patina", -0.12, -0.06, tz + 0.13, 0.12, 0.07, tz + 0.22, bevel=0.015)
    _slab(th, "gunmetal", -0.11, -0.30, tz + 0.19, 0.09, 0.15, tz + 0.38, bevel=0.02)
    _slab(th, "iron", -0.08, -0.26, tz + 0.37, 0.06, 0.09, tz + 0.42, bevel=0.012)
    _slab(th, "black", -0.09, -0.37, tz + 0.24, 0.07, -0.29, tz + 0.34, bevel=0.01)
    # Side ammo box + curving brass ammo belt feeding into receiver (signature ref-east/3q detail!).
    _slab(th, "charcoal", -0.22, -0.14, tz + 0.14, -0.10, 0.07, tz + 0.32, bevel=0.012)
    _curved_pipe(th, "rustic_brass", [
        (-0.18, -0.04, tz + 0.28),
        (-0.20, -0.18, tz + 0.34),
        (-0.12, -0.24, tz + 0.33),
        (-0.08, -0.16, tz + 0.30),
    ], 0.024, n=5, bend_r=0.05, bend_steps=2)
    th.ring("iron", (-0.01, -0.26, tz + 0.28), (0.04, -0.26, tz + 0.28), 0.11, 0.07, 10)

    tb = m.part("anim_turret_barrel", pivot=CAR_PIVOTS["anim_turret_barrel"], axis=Z, motion=None)
    tb.cyl("gunmetal", (-0.01, 0.135, tz + 0.31), (-0.01, 0.385, tz + 0.31), 0.044, 10)
    for y in (0.19, 0.26, 0.33):
        tb.cyl("black", (-0.01, y - 0.014, tz + 0.31), (-0.01, y + 0.014, tz + 0.31), 0.049, 10)
    tb.cyl("iron", (-0.01, 0.38, tz + 0.31), (-0.01, 0.56, tz + 0.31), 0.025, 10)
    tb.ring("iron", (-0.01, 0.53, tz + 0.31), (-0.01, 0.602, tz + 0.31), 0.036, 0.021, 10)
    tb.cyl("black", (-0.01, 0.56, tz + 0.31), (-0.01, 0.565, tz + 0.31), 0.021, 10)
    return m


# ---------------------------------------------------------------------------------------------
# 2. TANK (Factorio low chunky weathered grey/rust-steel industrial tank with twin barrels)

def _tank_wheel(part, wx, wy, wz, r, w, spokes=3, teeth=0):
    sx = 1.0 if wx > 0 else -1.0
    part.cyl("charcoal", (wx - w * 0.5, wy, wz), (wx + w * 0.5, wy, wz), r, 10)
    out_x = wx + sx * (w * 0.5 - 0.005)
    part.cyl("black", (out_x - sx * 0.01, wy, wz), (out_x + sx * 0.015, wy, wz), r * 0.74, 8)
    part.cyl("rust_smooth", (out_x, wy, wz), (out_x + sx * 0.030, wy, wz), r * 0.44, 7)
    if teeth > 0 or r > 0.20:
        part.cyl("iron", (out_x + sx * 0.012, wy, wz), (out_x + sx * 0.044, wy, wz), r * 0.22, 6)
    bar_count = 1 if spokes <= 3 else 2
    for k in range(bar_count):
        a = pi * k / bar_count
        part.box("gunmetal", (out_x + sx * 0.014, wy, wz), (0.022, r * 1.36, 0.038), rot=(a, 0.0, 0.0))
    if teeth > 0:
        nt = min(teeth, 8)
        for k in range(nt):
            a = tau * k / nt
            ca, sa = cos(a), sin(a)
            part.box("iron", (wx + sx * 0.01, wy + ca * (r - 0.005), wz + sa * (r - 0.005)),
                     (w * 0.94, 0.038, 0.030), rot=(a - pi * 0.5, 0.0, 0.0))


def build_tank():
    """Weathered dark-steel/rust Factorio tank facing north (+Y). Twin barrels, Cleat #0 exact."""
    m = Model("tank")
    body = m.body
    road_ys = (-0.58, -0.23, 0.12, 0.47, 0.82)
    w = 0.36

    # Left & right caterpillar track assemblies matching vehicle_anim.gd contour verbatim.
    w_idx = 0
    for sx, side_tag in ((-1.0, "l"), (1.0, "r")):
        tx = sx * 0.66
        core_pts = []
        for cy, cz, cr in ((-1.06, 0.34, 0.275), (1.24, 0.39, 0.225), (0.82, 0.22, 0.155)):
            for k in range(6):
                a = tau * k / 6
                core_pts.append((cy + cr * cos(a), cz + cr * sin(a)))
        core_pts.sort()
        def _cross2(o, a, b):
            return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])
        lower = []
        for pt in core_pts:
            while len(lower) >= 2 and _cross2(lower[-2], lower[-1], pt) <= 1e-6:
                lower.pop()
            lower.append(pt)
        upper = []
        for pt in reversed(core_pts):
            while len(upper) >= 2 and _cross2(upper[-2], upper[-1], pt) <= 1e-6:
                upper.pop()
            upper.append(pt)
        hull = lower[:-1] + upper[:-1]
        _extrude_yz(body, "black", hull, tx - w * 0.45, tx + w * 0.45)

        # Open exterior bogie suspension frame & swing arms.
        bx = tx + sx * (w * 0.5 + 0.055)
        _slab(body, "rust_smooth", bx - 0.035, -0.78, 0.17, bx + 0.035, 0.90, 0.25, bevel=0.01)
        body.beam("patina", (bx, 0.86, 0.22), (bx, 1.24, 0.39), 0.06, 0.06, up=(sx, 0, 0))
        body.beam("patina", (bx, -0.74, 0.22), (bx, -1.06, 0.34), 0.07, 0.07, up=(sx, 0, 0))
        body.cyl("iron", (bx - 0.035, 1.24, 0.39), (bx + 0.035, 1.24, 0.39), 0.08, 8)
        body.cyl("iron", (bx - 0.04, -1.06, 0.34), (bx + 0.04, -1.06, 0.34), 0.11, 8)
        for wy in road_ys:
            _slab(body, "iron", bx - 0.03, wy - 0.045, 0.20, bx + 0.03, wy + 0.045, 0.50)
            _rivet_line(body, (bx + sx * 0.035, wy, 0.22), (bx + sx * 0.035, wy, 0.22), 1,
                        (sx, 0, 0), r=0.022, mat="rustic_steel")

        # 7 wheels per side: 5 road wheels, 1 front idler, 1 toothed rear sprocket.
        for wy in road_ys:
            wn = "anim_wheel_track" if w_idx == 0 else f"anim_wheel_track.{w_idx:03d}"
            wp = m.part(wn, pivot=TANK_PIVOTS[wn], axis=X, motion=None)
            _tank_wheel(wp, tx, wy, 0.22, 0.155, w * 0.82, spokes=3)
            w_idx += 1
        wn = f"anim_wheel_track.{w_idx:03d}"
        wp = m.part(wn, pivot=TANK_PIVOTS[wn], axis=X, motion=None)
        _tank_wheel(wp, tx, 1.24, 0.39, 0.205, w * 0.84, spokes=4)
        w_idx += 1
        wn = f"anim_wheel_track.{w_idx:03d}"
        wp = m.part(wn, pivot=TANK_PIVOTS[wn], axis=X, motion=None)
        _tank_wheel(wp, tx, -1.06, 0.34, 0.255, w * 0.88, spokes=4, teeth=8)
        w_idx += 1

        # 32 closed-loop cleats (Cleat #0 sits at y=0.85, z=0.62..0.68 for vehicle_anim.gd).
        tname = "anim_tread_" + side_tag
        tread = m.part(tname, pivot=TANK_PIVOTS[tname], axis=X, motion=None)
        for k in range(TANK_CLEATS):
            y, z, ang = _tank_track_sample(_TANK_PERIM * k / TANK_CLEATS)
            rot_x = ang - pi * 0.5
            nx, nz = cos(ang), sin(ang)
            tread.box("rubber", (tx, y + nx * 0.023, z + nz * 0.023),
                      (w * 1.04, 0.118, 0.046), rot=(rot_x, 0.0, 0.0))
            tread.box("charcoal", (tx, y + nx * 0.053, z + nz * 0.053),
                      (w * 0.96, 0.032, 0.014), rot=(rot_x, 0.0, 0.0))

    # Lower heavy armored hull spine.
    _slab(body, "patina", -0.47, -1.10, 0.32, 0.47, 1.38, 0.74, bevel=0.03)

    # Heavy sloped dark-steel armored fenders + asymmetric Factorio side details.
    for sx in (-1.0, 1.0):
        x0, x1 = sorted((sx * 0.45, sx * 0.88))
        _slab(body, "iron", x0, -0.78, 0.69, x1, 0.72, 0.80, bevel=0.02)
        _rivet_line(body, (sx * 0.885, -0.60, 0.73), (sx * 0.885, 0.56, 0.73), 6, (sx, 0, 0), r=0.016, mat="rust_smooth")
    # RIGHT side (+X): two chunky bolted dark steel vertical side-skirt armor flaps (ref-east.png!).
    for dy0, dy1 in ((-0.36, -0.02), (0.02, 0.36)):
        _slab(body, "paint/iron", 0.86, dy0, 0.48, 0.96, dy1, 0.84, bevel=0.015)
        _rivet_line(body, (0.961, dy0 + 0.08, 0.76), (0.961, dy1 - 0.08, 0.76), 2, (1, 0, 0), r=0.018, mat="rust_smooth")
    # LEFT side (-X): signature perforated steel catwalk running board & pipe handrail (ref-west/north!).
    _slab(body, "perforated", -1.02, -1.32, 0.694, -0.69, -0.34, 0.75, bevel=0.012)
    for y in (-1.29, -0.38):
        body.beam("rust_smooth", (-1.02, y, 0.754), (-0.69, y, 0.754), 0.034, 0.035)
    _curved_pipe(body, "rust_smooth", [
        (-0.98, -1.30, 0.72), (-0.98, -1.30, 0.86), (-0.98, -0.36, 0.86), (-0.98, -0.36, 0.72),
    ], 0.018, n=5, bend_r=0.04, bend_steps=1)

    # Heavy V-notched dark rusted front bulldozer ram/plow (matches ref-south/east/west!).
    wing_prof = [
        (1.38, 0.12), (1.56, 0.10), (1.72, 0.22), (1.78, 0.44), (1.69, 0.69),
        (1.58, 0.74), (1.64, 0.44), (1.55, 0.26), (1.38, 0.25),
    ]
    for sx in (-1.0, 1.0):
        # Both blades sweep back from the notch. Their outer tips sit lower.
        inner = [(sx * 0.22, y + 0.115, z * 1.11 + 0.07) for y, z in wing_prof]
        body.prism("rust_smooth", inner, (sx * 0.64, -0.185, -0.095))
        body.beam("patina", (sx * 0.22, 1.75, 0.87), (sx * 0.86, 1.565, 0.775), 0.084, 0.048)
        body.beam("iron", (sx * 0.44, 1.22, 0.56), (sx * 0.56, 1.62, 0.38), 0.12, 0.08, up=Z)
        body.beam("iron", (sx * 0.38, 1.32, 0.34), (sx * 0.52, 1.58, 0.24), 0.10, 0.07, up=Z)
        _rivet_line(body, (sx * 0.32, 1.862, 0.54), (sx * 0.76, 1.736, 0.48), 3,
                    (sx * 0.29, 1, 0), r=0.032, h=0.03, mat="iron")
    _slab(body, "patina", -0.29, 1.36, 0.36, 0.29, 1.79, 0.54, bevel=0.018)

    # Front weathered engine deck, pale steel cowl hood & 4 thick curved exhaust manifold pipes/side.
    _slab(body, "paint/patina", -0.37, 0.52, 0.72, 0.37, 1.36, 1.02, bevel=0.025)
    _slab(body, "paint/tank_steel", -0.26, 0.58, 1.00, 0.26, 1.28, 1.09, bevel=0.016)
    _slab(body, "iron", -0.025, 0.58, 1.08, 0.025, 1.26, 1.11)
    for dy in (0.78, 1.08):
        _slab(body, "rust_smooth", -0.08, dy - 0.03, 1.08, 0.08, dy + 0.03, 1.12)
    for sx in (-1.0, 1.0):
        for k in range(4):
            py = 0.68 + k * 0.165
            _curved_pipe(body, "gunmetal", [
                (sx * 0.32, py, 0.94),
                (sx * 0.53, py, 0.91),
                (sx * 0.57, py, 0.71),
            ], 0.062, n=7, bend_r=0.08, bend_steps=2)

        body.beam("iron", (sx * 0.52, 0.58, 0.725), (sx * 0.52, 1.3, 0.725), 0.22, 0.07)
    # Recessed twin headlight bay + guard rail.
    _slab(body, "iron", -0.26, 1.26, 0.66, 0.26, 1.40, 0.92, bevel=0.018)
    _slab(body, "black", -0.22, 1.37, 0.70, 0.22, 1.41, 0.86)
    body.cyl("rustic_steel", (-0.24, 1.415, 0.87), (0.24, 1.415, 0.87), 0.022, 6)
    hl = m.part("anim_headlight", pivot=TANK_PIVOTS["anim_headlight"], axis=Z, motion=None)
    for sx in (-1.0, 1.0):
        body.ring("gunmetal", (sx * 0.12, 1.402, 0.78), (sx * 0.12, 1.434, 0.78),
                  0.067, 0.053, 10)
        hl.cyl("lamp", (sx * 0.12, 1.401, 0.78), (sx * 0.12, 1.425, 0.78), 0.052, 12)

    # Low sloped trapezoidal weathered armored casemate hull (dark weathered steel/patina).
    bot_poly = [(-0.68, -0.60), (0.68, -0.60), (0.68, 0.44), (0.48, 0.62), (-0.48, 0.62), (-0.68, 0.44)]
    top_poly = [(x * 0.82, y * 0.90) for x, y in bot_poly]
    zb, zt = 0.74, 1.34
    bot3 = [(x, y, zb) for x, y in bot_poly]
    top3 = [(x, y, zt) for x, y in top_poly]
    body.face("paint/patina", top3)
    body.face("patina", bot3[::-1])
    for i in range(len(bot_poly)):
        j = (i + 1) % len(bot_poly)
        fmat = "iron" if i in (1, 5) else "patina"
        body.face("paint/" + fmat, [bot3[i], bot3[j], top3[j], top3[i]])

    # Front driver viewport slit on sloped glacis.
    _slab(body, "tank_steel", -0.22, 0.52, 1.08, 0.22, 0.62, 1.24, bevel=0.014)
    _slab(body, "black", -0.17, 0.59, 1.13, 0.17, 0.63, 1.19)

    # Heavy bolted turret ring collar.
    body.ring("rust_smooth", (0.0, 0.0, 1.30), (0.0, 0.0, 1.38), 0.58, 0.48, 18)
    _bolt_ring(body, (0.0, 0.0, 1.38), Z, 0.53, 12, r=0.018, mat="pole_rust")

    # Bolted side access hatches with viewport slits + rear vertical exhaust stacks.
    for sx in (-1.0, 1.0):
        body.box("tank_steel", (sx * 0.61, -0.05, 1.05), (0.07, 0.48, 0.40),
                 bevel=0.014, rot=(0.0, sx * -0.16, 0.0))
        body.box("black", (sx * 0.642, -0.05, 1.07), (0.028, 0.16, 0.06),
                 rot=(0.0, sx * -0.16, 0.0))
        for dz in (-0.11, 0.11):
            body.box("rust_smooth", (sx * 0.652, -0.16, 1.05 + dz), (0.024, 0.20, 0.044),
                     rot=(0.0, sx * -0.16, 0.0))
        # Rear corner vertical cylindrical exhaust stacks with angled tip pipes.
        body.cyl("gunmetal", (sx * 0.59, -0.58, 0.80), (sx * 0.59, -0.58, 1.22), 0.105, 10)
        body.cyl("pole_rust", (sx * 0.59, -0.58, 1.20), (sx * 0.59, -0.66, 1.35), 0.048, 8)
        for z in (0.92, 1.12):
            body.cyl("rust_smooth", (sx * 0.59, -0.58, z - 0.018), (sx * 0.59, -0.58, z + 0.018), 0.118, 10)

    # Rear horizontal weathered pale-teal-cream cylindrical fuel tank + bolted cap + rack!
    _slab(body, "paint/patina", -0.56, -1.28, 0.72, 0.56, -0.60, 0.80, bevel=0.018)
    body.cyl("enamel", (-0.43, -0.94, 1.08), (0.43, -0.94, 1.08), 0.291, 14)
    for sx in (-1.0, 1.0):
        _sphere(body, "enamel", (sx * 0.43, -0.94, 1.08), 0.291, segs=12, rings=4, scale=(0.45, 1.0, 1.0))
        body.cyl("iron", (sx * 0.30 - 0.02, -0.94, 1.08), (sx * 0.30 + 0.02, -0.94, 1.08), 0.307, 14)
    body.cyl("enamel", (0.0, -0.94, 1.34), (0.0, -0.94, 1.406), 0.165, 10)
    _bolt_ring(body, (0.0, -0.94, 1.406), Z, 0.125, 8, r=0.018, mat="rust_smooth")
    for sx in (-1.0, 1.0):
        _curved_pipe(body, "paint/iron", [
            (sx * 0.56, -0.60, 1.24),
            (sx * 0.56, -1.28, 1.24),
            (sx * 0.56, -1.28, 0.78),
        ], 0.038, n=6, bend_r=0.06, bend_steps=2)
    body.cyl("paint/iron", (-0.56, -1.28, 1.24), (0.56, -1.28, 1.24), 0.038, 6)
    for sx in (-1, 1):
        body.cyl("iron", (sx * 0.535, -0.94, 1.08), (sx * 0.59, -0.94, 1.08), 0.085, 8)
        body.cyl("enamel", (sx * 0.59, -0.94, 1.08), (sx * 0.626, -0.94, 1.08), 0.057, 8)
    for rx in (-0.18, 0.0, 0.18):
        body.ring("iron", (rx, -1.428, 0.58), (rx, -1.092, 0.58), 0.055, 0.036, 8)
        body.cyl("black", (rx, -1.366, 0.58), (rx, -1.354, 0.58), 0.034, 6)

    # Low, compact, heavily riveted curved gunmetal dome turret (`anim_turret_head` at pivot (0,0,1.4)).
    tz = TANK_PIVOTS["anim_turret_head"][2]
    th = m.part("anim_turret_head", pivot=TANK_PIVOTS["anim_turret_head"], axis=Z, motion=None)
    th.cyl("paint/iron", (0.0, 0.0, tz - 0.04), (0.0, 0.0, tz + 0.06), 0.55, 18)
    # Squat smooth hemispherical dark cast-steel dome (matches Factorio's dark riveted grey dome!).
    turret_profile = [
        (0.56, 0.04), (0.57, 0.14), (0.53, 0.27), (0.45, 0.38), (0.34, 0.45), (0.30, 0.48),
    ]
    _dome_profile(th, "paint/iron", (0.0, 0.0, tz), turret_profile, segs=20, cap_top=True)
    # Prominent ring of 16 raised dark rusted dome rivets around shoulder.
    _bolt_ring(th, (0.0, 0.0, tz + 0.33), Z, 0.477, 16, r=0.034, h=0.055, mat="charcoal")
    # Recessed dark vision-slit cupola collar + smooth rounded top commander hatch.
    th.cyl("black", (0.0, 0.0, tz + 0.46), (0.0, 0.0, tz + 0.54), 0.28, 14)
    for k in range(6):
        ang = tau * k / 6
        th.box("iron", (0.285 * cos(ang), 0.285 * sin(ang), tz + 0.50), (0.028, 0.028, 0.09), rot=(0.0, 0.0, ang))
    cupola_profile = [(0.365, 0.53), (0.337, 0.60), (0.26, 0.66), (0.0, 0.69)]
    _dome_profile(th, "gunmetal", (0.0, 0.0, tz), cupola_profile, segs=18, cap_top=False)
    th.cyl("patina", (0.0, -0.01, tz + 0.66), (0.0, -0.01, tz + 0.71), 0.145, 10)
    _bolt_ring(th, (0.0, -0.01, tz + 0.71), Z, 0.105, 6, r=0.018, mat="rust_smooth")
    # Signature thick rusted-iron hinge strap wrapping down the BACK of the cupola (`-Y`).
    strap = [
        (-0.57, tz + 0.14), (-0.55, tz + 0.30), (-0.43, tz + 0.48), (-0.28, tz + 0.65),
        (-0.08, tz + 0.70), (-0.08, tz + 0.64), (-0.24, tz + 0.59), (-0.37, tz + 0.43),
        (-0.47, tz + 0.27), (-0.49, tz + 0.14),
    ]
    _extrude_yz(th, "rust_smooth", strap, -0.09, 0.09)
    th.cyl("iron", (-0.153, -0.35, tz + 0.566), (0.153, -0.35, tz + 0.566), 0.046, 8)
    for side in (-1, 1):
        th.cyl("rust_smooth", (side * 0.09, -0.35, tz + 0.566),
               (side * 0.146, -0.35, tz + 0.566), 0.061, 8)
    # Compact armored front gun mantlet & twin recoil housings.
    _slab(th, "paint/patina", -0.25, 0.34, tz + 0.08, 0.25, 0.58, tz + 0.38, bevel=0.02)
    for sx in (-1.0, 1.0):
        # The receiver stays with the turret. Allow both air-cooled jackets
        # to slide into their sleeves, including the cannon's full 0.22 stroke.
        th.ring("iron", (sx * 0.115, 0.44, tz + 0.25), (sx * 0.115, 0.64, tz + 0.25),
                0.100, 0.076, 12)
        th.ring("rust_smooth", (sx * 0.115, 0.61, tz + 0.25), (sx * 0.115, 0.66, tz + 0.25),
                0.108, 0.076, 12)

    # Iconic Factorio twin side-by-side tank barrels (`anim_turret_barrel` & `anim_turret_coax`).
    def _build_twin_barrel(part, bx):
        bz = tz + 0.25
        part.cyl("gunmetal", (bx, 0.45, bz), (bx, 0.90, bz), 0.072, 12)
        part.cyl("tank_steel", (bx, 0.89, bz), (bx, 1.08, bz), 0.056, 12, r2=0.044)
        part.cyl("rust_smooth", (bx, 0.86, bz), (bx, 0.90, bz), 0.074, 10)
        part.cyl("gunmetal", (bx, 1.06, bz), (bx, 1.24, bz), 0.044, 12)
        part.ring("iron", (bx, 1.22, bz), (bx, 1.38, bz), 0.058, 0.035, 12)
        for dy in (1.26, 1.33):
            part.ring("black", (bx, dy - 0.015, bz), (bx, dy + 0.015, bz), 0.062, 0.054, 10)
        part.cyl("black", (bx, 1.24, bz), (bx, 1.25, bz), 0.035, 10)

    tb = m.part("anim_turret_barrel", pivot=TANK_PIVOTS["anim_turret_barrel"], axis=Z, motion=None)
    _build_twin_barrel(tb, -0.115)
    tc = m.part("anim_turret_coax", pivot=TANK_PIVOTS["anim_turret_coax"], axis=Z, motion=None)
    _build_twin_barrel(tc, 0.115)
    return m


# ---------------------------------------------------------------------------------------------
# 3. SPIDERTRON (Rounded armored gunmetal carapace dome + glowing RED optical sensors)

def _spider_shaft(part, start, end, radius, turns):
    """Steel strut, helical sleeve and end fittings, in the limb's local frame."""
    displacement = sub(end, start)
    axis = unit(displacement)
    u = unit(cross(axis, Z))
    v = cross(axis, u)
    part.cyl("iron", start, end, radius, 8)
    for origin, direction in ((start, axis), (end, mul(axis, -1))):
        part.cyl("gunmetal", origin, add(origin, mul(direction, 0.25)), radius * 1.33, 7, r2=radius * 1.16)
        part.cyl("rust_smooth", add(origin, mul(direction, 0.21)),
                 add(origin, mul(direction, 0.265)), radius * 1.29, 7, caps=False)
    a = add(start, mul(axis, 0.24))
    span = sub(displacement, mul(axis, 0.48))
    points = []
    for k in range(turns * 7 + 1):
        angle = k * tau / 7
        radial = add(mul(u, cos(angle)), mul(v, sin(angle)))
        points.append(add(add(a, mul(span, k / (turns * 7))), mul(radial, radius * 1.08)))
    part.pipe("rustic_chrome", points, 0.020, 3)


def build_spidertron():
    """Weathered gunmetal/bronze Factorio spidertron facing north (+Y). <= 16 swatches."""
    m = Model("spidertron")
    body = m.body
    zb = 2.55

    # Wide circular bronze/rusted-iron undercarriage bowl & toothed waist gear ring.
    body.cyl("patina", (0.0, 0.0, zb - 0.14), (0.0, 0.0, zb + 0.16), 0.62, 22, r2=0.84)
    body.ring("rust_smooth", (0.0, 0.0, zb + 0.03), (0.0, 0.0, zb + 0.15), 0.882, 0.78, 22)
    body.ring("pole_rust", (0.0, 0.0, zb - 0.04), (0.0, 0.0, zb + 0.04), 0.875, 0.78, 22)
    # Toothed waist ring lugs matching real Factorio sprite.
    for k in range(16):
        a = tau * k / 16
        body.box("iron", (0.87 * cos(a), 0.87 * sin(a), zb + 0.01), (0.06, 0.09, 0.08), rot=(0.0, 0.0, a))
    body.cyl("iron", (0.0, 0.0, zb - 0.28), (0.0, 0.0, zb - 0.12), 0.60, 16)
    _sphere(body, "charcoal", (0.0, 0.0, zb - 0.28), 0.42, segs=12, rings=4, scale=(1.0, 1.0, 0.45))

    # 8 bolted armored hip ball-joint sockets at exact placeholder hip pivots.
    hip_keys = [
        "anim_leg_upper", "anim_leg_upper.001", "anim_leg_upper.002", "anim_leg_upper.003",
        "anim_leg_upper.004", "anim_leg_upper.005", "anim_leg_upper.006", "anim_leg_upper.007",
    ]
    knee_keys = [
        "anim_leg_lower", "anim_leg_lower.001", "anim_leg_lower.002", "anim_leg_lower.003",
        "anim_leg_lower.004", "anim_leg_lower.005", "anim_leg_lower.006", "anim_leg_lower.007",
    ]
    for hk in hip_keys:
        hx, hy, hz = SPIDER_PIVOTS[hk]
        ang = atan2(hy, hx)
        # Weathered bronze hip ball + angled dark steel armored housing hood.
        _sphere(body, "patina", (hx, hy, hz), 0.143, segs=8, rings=3)
        body.box("paint/iron", (hx * 0.87, hy * 0.87, hz - 0.064), (0.28, 0.26, 0.16), rot=(0.0, 0.0, ang))
        body.beam("iron", (hx * 0.66, hy * 0.66, zb - 0.22), (hx * 1.04, hy * 1.04, hz), 0.11, 0.09)

        # Fork plates flank the hip so the strut can swing above the pin.
        across = (-sin(ang), cos(ang), 0)
        for side in (-1, 1):
            offset = mul(across, side * 0.142)
            body.beam("iron", add((hx * 0.74, hy * 0.74, hz), offset),
                      add((hx * 1.03, hy * 1.03, hz - 0.078), offset), 0.044, 0.145)
        body.cyl("rustic_brass", sub((hx, hy, hz), mul(across, 0.18)),
                 add((hx, hy, hz), mul(across, 0.18)), 0.065, 7)

    # Rotating wide, low, smoothly rounded armored steel carapace dome (`anim_torso`).
    torso = m.part("anim_torso", pivot=SPIDER_PIVOTS["anim_torso"], axis=Z, motion=None)
    # Iconic wide low rounded gunmetal dome covering the waist ring.
    dome_prof = [
        (0.795, 0.135), (0.815, 0.24), (0.79, 0.43), (0.74, 0.55),
        (0.61, 0.69), (0.49, 0.77), (0.28, 0.81), (0.0, 0.82),
    ]
    _dome_profile(torso, "paint/gunmetal", (0, 0, zb), dome_prof, segs=20, cap_top=False)
    torso.ring("patina", (0, 0, zb + 0.16), (0, 0, zb + 0.22), 0.84, 0.74, 20)
    _bolt_ring(torso, (0, 0, zb + 0.22), Z, 0.815, 16, r=0.019, mat="iron")
    # The eye hood and the shell around the launcher are separate castings.
    _sphere(torso, "paint/gunmetal", (0, 0.353, zb + 0.61), 0.575,
            segs=20, rings=10, scale=(1.075, 0.915, 0.62))
    _sphere(torso, "paint/gunmetal", (0, -0.48, zb + 0.49), 0.55,
            segs=16, rings=8, scale=(1.12, 0.79, 0.76))
    for side in (-1, 1):
        torso.pipe("patina", [(side * x, y, zb + z) for x, y, z in (
            (0, -0.075, 0.827), (0.29, -0.044, 0.82), (0.51, 0.056, 0.73),
            (0.61, 0.27, 0.60), (0.62, 0.49, 0.47), (0.49, 0.71, 0.44),
            (0.31, 0.786, 0.49), (0, 0.869, 0.55))], 0.026, 5)
    for side in (-1, 1):
        for dz in (-0.11, 0.11):
            torso.box("iron", (side * 0.761, 0, zb + 0.409 + dz), (0.068, 0.17, 0.052))

    # Front prominent glowing RED optical sensor cluster facing north (+Y, matches ref-south.png!).
    # Large central recessed cyclops red lens inside dark flanged barrel housing.
    torso.cyl("iron", (0.0, 0.66, zb + 0.34), (0.0, 0.99, zb + 0.34), 0.187, 14)
    torso.ring("charcoal", (0.0, 0.95, zb + 0.34), (0.0, 1.03, zb + 0.34), 0.187, 0.134, 14)
    _sphere(torso, "signal_red", (0.0, 1.019, zb + 0.34), 0.14, segs=12, rings=5, scale=(1.0, 0.45, 1.0))
    # Flanking pairs of smaller recessed glowing RED eyes + upper stalks sitting proud of dome surface!
    eye_specs = (
        (0.305, 0.794, 0.335, 0.078), (-0.305, 0.794, 0.335, 0.078),
        (0.46, 0.695, 0.30, 0.057), (-0.46, 0.695, 0.30, 0.057),
        # Upper asymmetrical red sensor stalks protruding clearly from dome crown (ref-north/east/south/west!).
        (0.443, 0.32, 0.869, 0.061), (-0.443, 0.32, 0.869, 0.061),
        (0.613, 0.44, 0.596, 0.057), (-0.613, 0.44, 0.596, 0.057),
    )
    for ex, ey, ez, er in eye_specs:
        d_vec = unit((ex, ey, max(0.18, ez - 0.18)))
        base = sub((ex, ey, zb + ez), mul(d_vec, er * 2.2))
        tip = add((ex, ey, zb + ez), mul(d_vec, er * 0.4))
        torso.cyl("iron", base, tip, er * 1.42, 7)
        torso.cyl("charcoal", sub(tip, mul(d_vec, er * 0.35)), add(tip, mul(d_vec, er * 0.15)), er * 1.22, 7)
        _sphere(torso, "signal_red", add(tip, mul(d_vec, er * 0.18)), er * 0.88, segs=7, rings=3)

    # The four launch ports point forward above a ribbed, inclined rear cover.
    bay = (0, -0.782, zb + 0.615)
    incline = (-0.66, 0, 0)
    def on_bay(x, y, z):
        return add(bay, rotate((x, y, z), incline))

    torso.box("paint/patina", bay, (0.69, 0.315, 0.58), bevel=0.038, rot=incline)
    torso.box("paint/gunmetal", on_bay(0, -0.155, 0), (0.64, 0.056, 0.51), bevel=0.022, rot=incline)
    for x in (-0.237, -0.079, 0.079, 0.237):
        torso.box("rustic_chrome", on_bay(x, -0.19, 0), (0.032, 0.031, 0.314), rot=incline)
        torso.ring("rust_smooth", on_bay(x, -0.055, 0.27), on_bay(x, -0.055, 0.325),
                   0.073, 0.05, 8)
        torso.cyl("red", on_bay(x, -0.055, 0.29), on_bay(x, -0.055, 0.304), 0.05, 8)

    # RIGHT cheek (+X): circular hinged crew hatch door with porthole & louver step (ref-east.png!).
    torso.cyl("rust_smooth", (0.72, -0.12, zb + 0.42), (0.86, -0.12, zb + 0.42), 0.25, 14)
    torso.cyl("paint/gunmetal", (0.79, -0.12, zb + 0.42), (0.88, -0.12, zb + 0.42), 0.20, 14)
    torso.cyl("black", (0.85, -0.06, zb + 0.45), (0.90, -0.06, zb + 0.45), 0.065, 10)
    for dz in (-0.09, 0.09):
        torso.box("pole_rust", (0.86, -0.28, zb + 0.42 + dz), (0.04, 0.09, 0.036))
    _slab(torso, "iron", 0.76, -0.34, zb + 0.18, 0.96, 0.10, zb + 0.22)

    # LEFT cheek (-X): round bronze/oxide turret radar dome + twin angled whip antennas (ref-west.png!).
    torso.cyl("rust_smooth", (-0.72, -0.08, zb + 0.42), (-0.824, -0.08, zb + 0.42), 0.235, 12)
    torso.cyl("paint/gunmetal", (-0.81, -0.08, zb + 0.42), (-0.837, -0.08, zb + 0.42), 0.196, 12)
    torso.cyl("black", (-0.83, -0.02, zb + 0.448), (-0.85, -0.02, zb + 0.448), 0.053, 8)
    _sphere(torso, "patina", (-0.64, -0.32, zb + 0.62), 0.21, segs=12, rings=5)
    torso.cyl("iron", (-0.72, -0.32, zb + 0.62), (-0.82, -0.32, zb + 0.62), 0.10, 8)
    for dy in (-0.04, 0.04):
        torso.cyl("charcoal", (-0.64, -0.32 + dy, zb + 0.76), (-0.64, -0.38 + dy, zb + 0.88), 0.028, 6)
        torso.cyl("rustic_chrome", (-0.64, -0.38 + dy, zb + 0.86), (-0.77, -0.72 + dy, zb + 1.26 + dy), 0.014, 6)

    # 8 articulated weathered iron/bronze hydraulic legs at exact placeholder hip & knee pivots.
    for hk, kk, foot in zip(hip_keys, knee_keys, SPIDER_FEET):
        hip = SPIDER_PIVOTS[hk]
        knee = SPIDER_PIVOTS[kk]
        # Each coil is attached to one shaft, clear of the rotating knuckle.
        up_part = m.part(hk, pivot=hip, axis=Z, motion=None)
        _spider_shaft(up_part, hip, knee, 0.098, 3)
        lo_part = m.part(kk, pivot=knee, axis=Z, motion=None)
        side = unit(cross(sub(foot, knee), Z))
        lo_part.cyl("iron", sub(knee, mul(side, 0.125)), add(knee, mul(side, 0.125)), 0.13, 9)
        lo_part.cyl("rustic_brass", sub(knee, mul(side, 0.14)), add(knee, mul(side, 0.14)), 0.078, 7)
        ankle = add(foot, (0, 0, 0.285))
        _spider_shaft(lo_part, knee, ankle, 0.083, 4)
        # A slim articulated toe below the shin guard, tapering to the foot target.
        lo_part.cyl("gunmetal", ankle, add(foot, (0, 0, 0.10)), 0.065, 7, r2=0.035)
        lo_part.cyl("charcoal", add(foot, (0, 0, 0.12)), foot, 0.042, 6, r2=0.026)
    return m


# ---------------------------------------------------------------------------------------------
# 4. ARTILLERY WAGON (Recessed circular turret pit + hazard chevron end-cap + brass shell rack)

def _wagon_gun(model, ry, zr):
    """Coaxial yaw pivots. The client slides only the upper carriage along local -Y."""
    head = model.part("anim_turret_head", pivot=ARTILLERY_PIVOTS["anim_turret_head"], axis=Z)
    gun = model.part("anim_turret_barrel", pivot=ARTILLERY_PIVOTS["anim_turret_barrel"], axis=Z)
    head.ring("gunmetal", (0, ry, zr), (0, ry, zr + 0.14), 0.91, 0.72, 22)
    head.cyl("charcoal", (0, ry, zr - 0.04), (0, ry, zr + 0.14), 0.724, 20)
    # The two side plates clear the shoes over the full 0.30 tile recoil stroke.
    cheek = [(ry + y, zr + z) for y, z in [(-0.68, 0.12), (0.60, 0.12), (0.72, 0.69),
                                           (0.58, 0.84), (0.21, 0.48), (-0.58, 0.36)]]
    for side in (-1, 1):
        x = side * 0.445
        _extrude_yz(head, "iron", cheek, *sorted((side * 0.538, side * 0.627)))
        head.box("gunmetal", (side * 0.272, ry - 0.09, zr + 0.19), (0.17, 1.432, 0.117))
        head.box("iron", (side * 0.456, ry - 0.19, zr + 0.21), (0.198, 0.946, 0.15))
        head.cyl("gunmetal", (side * 0.538, ry + 0.564, zr + 0.651),
                 (side * 0.668, ry + 0.564, zr + 0.651), 0.118, 10)
        head.cyl("iron", (side * 0.664, ry + 0.564, zr + 0.651),
                 (side * 0.701, ry + 0.564, zr + 0.651), 0.062, 8)
        head.box("iron", (side * 0.842, ry - 0.228, zr + 0.153), (0.225, 0.333, 0.085))
        head.cyl("signal_red", (side * 0.87, ry - 0.254, zr + 0.19),
                 (side * 0.87, ry - 0.254, zr + 0.26), 0.042, 7)
        # Stationary cylinders receive the rods from the sliding crosshead.
        z = zr + 0.362
        head.ring("iron", (x, ry - 0.628, z), (x, ry + 0.126, z), 0.087, 0.052, 9)
        head.ring("gunmetal", (x, ry + 0.062, z), (x, ry + 0.137, z), 0.096, 0.05, 9)
        gun.cyl("rustic_chrome", (x, ry - 0.124, z), (x, ry + 0.573, z), 0.044, 8)
        gun.beam("iron", (x, ry + 0.546, z), (side * 0.19, ry + 0.546, zr + 0.934), 0.113, 0.09)
        head.pipe("rustic_copper", [(x, ry - 0.602, z), (x, ry - 0.743, z),
                                    (x, ry - 0.786, zr + 0.238), (x, ry - 0.593, zr + 0.206)], 0.028, 6)

        # The diagonal brace carries the cheek load down to the rotating rim.
        head.beam("gunmetal", (side * 0.641, ry - 0.08, zr + 0.23),
                  (side * 0.641, ry + 0.566, zr + 0.65), 0.06, 0.055, up=X)
        _rivet_line(head, (side * 0.63, ry - 0.485, zr + 0.292),
                    (side * 0.63, ry + 0.10, zr + 0.34), 4, (side, 0, 0), r=0.022)
        gun.cyl("iron", (side * 0.302, ry - 0.181, zr + 0.66),
                (side * 0.394, ry - 0.181, zr + 0.66), 0.126, 10)
        gun.cyl("gunmetal", (side * 0.382, ry - 0.181, zr + 0.66),
                (side * 0.416, ry - 0.181, zr + 0.66), 0.082, 9)

    # Saddle, breech and tube form one moving unit. Only the tube is inclined.
    gun.box("iron", (0, ry - 0.037, zr + 0.309), (0.696, 1.11, 0.12), bevel=0.018)
    gun.box("gunmetal", (0, ry - 0.116, zr + 0.601), (0.633, 0.878, 0.57), bevel=0.067)
    gun.box("iron", (0, ry - 0.613, zr + 0.605), (0.554, 0.155, 0.443), bevel=0.037)
    gun.cyl("gunmetal", (0, ry - 0.691, zr + 0.608), (0, ry - 0.748, zr + 0.608), 0.201, 12)
    gun.box("iron", (0, ry - 0.29, zr + 0.91), (0.553, 0.144, 0.108), bevel=0.018)
    _rivet_line(gun, (-0.22, ry - 0.29, zr + 0.964), (0.22, ry - 0.29, zr + 0.964), 5, Z, r=0.026)
    gun.cyl("iron", (0.225, ry + 0.06, zr + 0.815), (0.225, ry + 0.06, zr + 1.14), 0.093, 10)
    gun.cyl("gunmetal", (0.225, ry + 0.06, zr + 1.124), (0.225, ry + 0.06, zr + 1.17), 0.112, 10)
    _curved_pipe(gun, "gunmetal", [(-0.218, ry - 0.386, zr + 0.841),
                                      (-0.218, ry - 0.386, zr + 1.102),
                                      (-0.218, ry - 0.024, zr + 1.102),
                                      (-0.218, ry - 0.024, zr + 0.88)],
                 0.018, n=5, bend_r=0.034, bend_steps=2)
    for x in (-0.112, 0, 0.112):
        gun.pipe("rustic_copper", [(x, ry - 0.41, zr + 0.866), (x, ry - 0.68, zr + 0.866),
                                   (x, ry - 0.773, zr + 0.73), (x, ry - 0.729, zr + 0.619)], 0.027, 5)
    elevation = radians(28.0)
    bore = (0, cos(elevation), sin(elevation))

    def at(distance):
        return add((0, ry, zr + 0.81), mul(bore, distance))

    gun.cyl("iron", at(-0.385), at(0.63), 0.281, 16)
    gun.cyl("gunmetal", at(0.42), at(0.78), 0.295, 16, r2=0.24)
    gun.cyl("iron", at(0.49), at(0.554), 0.305, 16, caps=False)
    gun.cyl("steel", at(0.764), at(2.044), 0.237, 16, r2=0.220)
    gun.cyl("black", at(2.043), at(2.64), 0.219, 16, r2=0.214)
    gun.cyl("steel", at(2.639), at(3.89), 0.215, 16, r2=0.194)
    gun.ring("gunmetal", at(3.885), at(4.039), 0.201, 0.141, 18)
    gun.cyl("black", at(3.89), at(3.904), 0.141, 16)


def build_artillery_wagon():
    """Factorio railway artillery wagon facing north (+Y). <= 16 swatches."""
    m = Model("artillery-wagon")
    body = m.body

    # 4 flanged-profile rail axles at exact placeholder pivots.
    for i, y in enumerate((-2.5, -1.5, 1.5, 2.5)):
        wn = "anim_wheel_rail" if i == 0 else f"anim_wheel_rail.{i:03d}"
        wp = m.part(wn, pivot=ARTILLERY_PIVOTS[wn], axis=X, motion=None)
        _rail_axle(wp, y, gauge_half=0.75, r=0.36)

    # Open bogie frames leave the wheels visible.
    _rail_bogie(body, -2.0, open_frame=True)
    _rail_bogie(body, 2.0, open_frame=True)

    # Heavy riveted dark flatcar chassis & end buffers/couplers.
    deck_sec = _mirrored_xz([(0.84, 0.85), (0.91, 1.22)])
    _extrude_xz(body, "iron", deck_sec, -3.22, -0.99)
    _extrude_xz(body, "iron", deck_sec, 1.03, 3.22)
    _slab(body, "charcoal", -0.761, -1.01, 0.85, 0.761, 1.05, 1.22)
    for side in (-1, 1):
        x = side * 0.859
        body.beam("iron", (x, -1.22, 1.179), (x, -0.78, 0.907), 0.091, 0.11, up=X)
        body.beam("iron", (x, -0.78, 0.907), (x, 0.633, 0.907), 0.091, 0.11, up=X)
        body.beam("iron", (x, 0.633, 0.907), (x, 1.25, 1.297), 0.091, 0.11, up=X)
    _slab(body, "iron", -0.84, -3.12, 0.72, 0.84, 3.12, 0.86)
    for sx in (-1.0, 1.0):
        for sy in (-1, 1):
            _rivet_line(body, (sx * 0.893, sy * 1.16, 1.12), (sx * 0.893, sy * 3.08, 1.12),
                        5, (sx, 0, 0), r=0.017)
    for sy in (-1.0, 1.0):
        _rail_buffers(body, sy * 3.28)

    # Sloping ammunition bunker opposite the gun.
    # Chamfered cross-section profile with continuous wrapped diagonal yellow/black hazard stripes.
    y_b0, y_b1 = 1.60, 3.116
    z_bot, z_mid, z_top = 1.22, 1.99, 2.40
    hw_bot, hw_top = 0.852, 0.635
    # Solid dark steel inner bunker core & rear bulkhead backing.
    bunk_sec = _mirrored_xz([(hw_bot - 0.01, z_bot), (hw_bot - 0.01, z_mid), (hw_top - 0.01, z_top)])
    _extrude_xz(body, "iron", bunk_sec, y_b0, y_b1 - 0.02)
    # Clean UV-mapped hazard panels on left/right lower walls & upper sloped shoulders.
    for sx in (-1.0, 1.0):
        if sx > 0:
            _hazard_quad(body, "hazard", [
                (hw_bot, y_b0 + 0.04, z_bot + 0.04), (hw_bot, y_b1, z_bot + 0.04),
                (hw_bot, y_b1, z_mid), (hw_bot, y_b0 + 0.04, z_mid),
            ], 0.0, 0.0, 1.0, 0.55)
            _hazard_quad(body, "hazard", [
                (hw_bot, y_b0 + 0.04, z_mid), (hw_bot, y_b1, z_mid),
                (hw_top, y_b1, z_top), (hw_top, y_b0 + 0.04, z_top),
            ], 0.0, 0.55, 1.0, 1.0)
        else:
            _hazard_quad(body, "hazard", [
                (-hw_bot, y_b1, z_bot + 0.04), (-hw_bot, y_b0 + 0.04, z_bot + 0.04),
                (-hw_bot, y_b0 + 0.04, z_mid), (-hw_bot, y_b1, z_mid),
            ], 0.0, 0.0, 1.0, 0.55)
            _hazard_quad(body, "hazard", [
                (-hw_bot, y_b1, z_mid), (-hw_bot, y_b0 + 0.04, z_mid),
                (-hw_top, y_b0 + 0.04, z_top), (-hw_top, y_b1, z_top),
            ], 0.0, 0.55, 1.0, 1.0)
        # Riveted seam strip separating hazard sides from front rack bulkhead.
        _rivet_line(body, (sx * hw_bot, y_b0 + 0.10, z_mid), (sx * hw_bot, y_b1 - 0.06, z_mid), 6, (sx, 0, 0), r=0.016)
    # Mirrored bold V-chevron hazard stripes across end face (`y = y_b1 + 0.004`, outward +Y normal!).
    y_ef = y_b1 + 0.004
    _hazard_quad(body, "hazard", [
        (0.0, y_ef, z_bot + 0.04), (-hw_bot, y_ef, z_bot + 0.04),
        (-hw_bot, y_ef, z_mid), (0.0, y_ef, z_mid),
    ], 1.0, 0.0, 0.0, 0.55)
    _hazard_quad(body, "hazard", [
        (hw_bot, y_ef, z_bot + 0.04), (0.0, y_ef, z_bot + 0.04),
        (0.0, y_ef, z_mid), (hw_bot, y_ef, z_mid),
    ], 0.0, 0.0, 1.0, 0.55)
    _hazard_quad(body, "hazard", [
        (0.0, y_ef, z_mid), (-hw_bot, y_ef, z_mid),
        (-hw_top, y_ef, z_top), (0.0, y_ef, z_top),
    ], 1.0, 0.55, 0.0, 1.0)
    _hazard_quad(body, "hazard", [
        (hw_bot, y_ef, z_mid), (0.0, y_ef, z_mid),
        (0.0, y_ef, z_top), (hw_top, y_ef, z_top),
    ], 0.0, 0.55, 1.0, 1.0)
    # Top dark louvered radiator panel on bunker roof + red corner marker lights.
    # Offset lengthwise ribs leave the stripe wrapping over the left shoulder.
    _slab(body, "iron", -0.39, 1.74, z_top - 0.02, 0.656, 2.905, z_top + 0.055, bevel=0.018)
    _slab(body, "black", -0.35, 1.78, z_top + 0.038, 0.62, 2.87, z_top + 0.065)
    for k in range(9):
        rx = -0.311 + k * 0.11
        body.box("iron", (rx, 2.32, z_top + 0.074), (0.085, 1.055, 0.037))
    _hazard_quad(body, "hazard", [(-hw_top, y_b0 + 0.04, z_top + 0.003),
                                  (hw_top, y_b0 + 0.04, z_top + 0.003),
                                  (hw_top, y_b1, z_top + 0.003), (-hw_top, y_b1, z_top + 0.003)])
    for sx in (-1.0, 1.0):
        _sphere(body, "signal_red", (sx * 0.58, y_b1 - 0.06, z_top + 0.04), 0.046, segs=6, rings=3)
        _sphere(body, "signal_red", (sx * 0.78, y_b1 - 0.04, z_mid - 0.02), 0.042, segs=6, rings=3)
    # End grab handle rail + front-facing warm amber lamp over shell rack (signature ref-3q detail!).
    _curved_pipe(body, "rustic_steel", [
        (-0.28, y_b1, 2.30), (-0.28, y_b1 + 0.12, 2.495), (0.28, y_b1 + 0.12, 2.495), (0.28, y_b1, 2.30),
    ], 0.024, n=6, bend_r=0.04, bend_steps=2)
    # Curved feed cover bridges the magazine and shell carrier.
    _extrude_yz(body, "gunmetal", [(1.015, 1.34), (1.613, 1.34), (1.613, 2.36),
                                  (1.29, 2.32), (1.015, 2.19)], -0.81, 0.81)
    body.box("iron", (0.293, 1.25, 2.322), (0.31, 0.161, 0.072), rot=(0.36, 0, 0))
    body.box("lamp", (0.293, 1.238, 2.357), (0.206, 0.104, 0.036), rot=(0.36, 0, 0))
    for sx in (-1, 1):
        body.cyl("iron", (sx * 0.614, 0.968, 2.034), (sx * 0.87, 0.968, 2.034), 0.127, 9)
        body.cyl("rustic_copper", (sx * 0.866, 0.968, 2.034), (sx * 0.911, 0.968, 2.034), 0.081, 8)
        body.beam("iron", (sx * 0.769, 0.672, 1.47), (sx * 0.769, 0.962, 2.041), 0.083, 0.11)
        body.cyl("black", (sx * 0.76, 1.15, 1.563), (sx * 0.76, 1.15, 2.24), 0.058, 7)

    # Five brass shells in the open rack between the bogies.
    _slab(body, "black", -0.70, -0.96, 1.22, 0.70, y_b0, 1.33)
    for sx in (-1.0, 1.0):
        # Angled steel lower rack side skirts & rivet lines.
        _slab(body, "iron", min(sx * 0.62, sx * 0.884), -0.92, 1.22,
              max(sx * 0.62, sx * 0.884), y_b0 - 0.02, 1.56, bevel=0.025)
        _rivet_line(body, (sx * 0.888, -0.82, 1.46), (sx * 0.888, 1.36, 1.46), 9, (sx, 0, 0), r=0.015)
        # Longitudinal shell cradle rails & twin signature diagonal cross-braces over shells!
        body.beam("iron", (sx * 0.56, -0.96, 1.32), (sx * 0.56, y_b0, 1.32), 0.072, 0.065)
        body.beam("iron", (sx * 0.56, -0.96, 1.61), (sx * 0.60, 0.11, 1.71), 0.065, 0.057)
        body.beam("iron", (sx * 0.60, 0.11, 1.71), (sx * 0.68, 0.93, 2.06), 0.065, 0.057)
        body.beam("gunmetal", (sx * 0.60, -0.45, 1.52), (sx * 0.643, 0.55, 1.896), 0.052, 0.048)
        body.beam("gunmetal", (sx * 0.60, 0.55, 1.52), (sx * 0.64, 1.42, 2.04), 0.052, 0.048)
        for ry, h in ((-0.86, 1.63), (-0.16, 1.68), (0.54, 1.91), (1.24, 1.86)):
            body.beam("iron", (sx * 0.56, ry, 1.30), (sx * 0.618, ry, h), 0.060, 0.060, up=Y)
        # Hydraulic conduit running beside shell rack.
        body.cyl("rustic_copper", (sx * 0.80, -0.52, 1.60), (sx * 0.80, 1.12, 1.60), 0.052, 8)
        body.cyl("iron", (sx * 0.80, -0.52, 1.535), (sx * 0.80, -0.52, 1.655), 0.069, 7)
        for y in (0.39, 0.58, 0.77, 0.96):
            body.ring("gunmetal", (sx * 0.88, y, 1.327), (sx * 0.916, y, 1.327),
                      0.079, 0.059, 6)
            body.cyl("black", (sx * 0.885, y, 1.327), (sx * 0.893, y, 1.327), 0.06, 6, caps=True)
    # Driving bands and tapered shell noses sit between the rails.
    for sy in (-0.70, -0.325, 0.05, 0.425, 0.80):
        body.cyl("rustic_brass", (-0.44, sy, 1.52), (0.36, sy, 1.52), 0.150, 8)
        body.cyl("rustic_copper", (-0.46, sy, 1.52), (-0.42, sy, 1.52), 0.158, 7)
        body.cyl("iron", (0.36, sy, 1.52), (0.60, sy, 1.52), 0.150, 8, r2=0.048)
        # Subtle steel driving band on brass casing.
        body.cyl("rustic_steel", (-0.12, sy, 1.52), (-0.06, sy, 1.52), 0.155, 8, caps=False)
    # Two parallel guides rise over the brass shells into the feed cover.
    for sx in (-1, 1):
        guides = [(sx * 0.236, y, z) for y, z in [(-1.06, 1.75), (0.04, 1.775),
                                                 (0.49, 2.001), (1.04, 2.06)]]
        for p0, p1 in zip(guides, guides[1:]):
            body.beam("rustic_steel", p0, p1, 0.085, 0.058)
    body.cyl("iron", (-0.745, 0.94, 2.034), (0.745, 0.94, 2.034), 0.065, 8)

    # Compact recessed curved dark-steel circular turret pit (`y = -2.07`).
    ry, zr = -2.07, 1.9
    c = 0.30
    base_xy = [
        (1.0, -3.2 + c), (1.0, -0.95 - c), (1.0 - c, -0.95), (-1.0 + c, -0.95),
        (-1.0, -0.95 - c), (-1.0, -3.2 + c), (-1.0 + c, -3.2), (1.0 - c, -3.2),
    ]
    _extrude_xy(body, "iron", base_xy, 1.22, 1.50)
    # Deep recessed bowl/pit ring (matches real Factorio curved circular turret well!).
    body.ring("gunmetal", (0.0, ry, 1.48), (0.0, ry, 1.78), 1.05, 0.80, 24)
    body.ring("iron", (0.0, ry, 1.76), (0.0, ry, zr), 1.08, 0.78, 24)
    body.cyl("black", (0.0, ry, 1.50), (0.0, ry, 1.62), 0.80, 22)
    _bolt_ring(body, (0.0, ry, zr), Z, 0.96, 16, r=0.026, mat="rustic_steel")
    # A short stanchion carries the handwheel to the left of the ring.
    body.box("iron", (-0.865, -1.35, 1.43), (0.354, 0.309, 0.144), bevel=0.016)
    body.cyl("gunmetal", (-0.96, -1.35, 1.48), (-0.96, -1.35, 1.88), 0.19, 10)
    body.ring("rustic_steel", (-0.96, -1.35, 1.90), (-0.96, -1.35, 1.94), 0.14, 0.11, 10)
    body.cyl("iron", (-0.96, -1.35, 1.86), (-0.96, -1.35, 1.965), 0.042, 7)
    for k in range(3):
        a = tau * k / 3
        body.beam("rustic_steel", (-0.96, -1.35, 1.92),
                  (-0.96 + 0.12 * cos(a), -1.35 + 0.12 * sin(a), 1.92), 0.018, 0.018)
    _slab(body, "black", 0.72, -3.14, 1.50, 0.96, -2.84, 1.72, bevel=0.02)

    _wagon_gun(m, ry, zr)
    return m


# ---------------------------------------------------------------------------------------------
# 5. INFINITY CARGO WAGON (Heavy dark-gunmetal ribbed 3-bay boxcar w/ subtle muted purple trim)

def build_infinity_cargo_wagon():
    """Dark-gunmetal ribbed Factorio cargo wagon with subtle purple trim (+Y north). <= 16 swatches."""
    m = Model("infinity-cargo-wagon")
    body = m.body

    # 4 flanged-profile rail axles at exact placeholder pivots.
    for i, y in enumerate((-2.5, -1.5, 1.5, 2.5)):
        wn = "anim_wheel_rail" if i == 0 else f"anim_wheel_rail.{i:03d}"
        wp = m.part(wn, pivot=INFINITY_CARGO_PIVOTS[wn], axis=X, motion=None)
        _rail_axle(wp, y, gauge_half=0.75, r=0.36)

    # Twin-axle bogies & central belly manifold pipe between bogies (matches ref-east/south!).
    _rail_bogie(body, -2.0, frame_mat="iron", dark_mat="black", steel_mat="rustic_steel")
    _rail_bogie(body, 2.0, frame_mat="iron", dark_mat="black", steel_mat="rustic_steel")
    _extrude_xz(body, "gunmetal", _mirrored_xz([(0.92, 0.80), (0.98, 1.00)]), -1.04, 1.04)
    for sx in (-1.0, 1.0):
        _curved_pipe(body, "tarnish", [
            (sx * 0.96, -0.58, 0.96), (sx * 0.96, -0.58, 0.72),
            (sx * 0.96, 0.58, 0.72), (sx * 0.96, 0.58, 0.96),
        ], 0.042, n=6, bend_r=0.06, bend_steps=2)
    _slab(body, "iron", -0.96, -3.12, 0.96, 0.96, 3.12, 1.12)

    # Main 3-bay chamfered dark-gunmetal steel boxcar body (NO glowing bright magenta!): a tub with a
    # dark hold; the roof halves and the shoulders are the doors, folded by the client towards their
    # origin on the shoulder's edge (as tools/models/vehicles.py's cargo wagon).
    car_sec = _mirrored_xz([(1.00, 1.10), (1.00, 1.46), (0.44, 2.15)])
    doors = {sx: m.part(n, pivot=INFINITY_CARGO_PIVOTS[n], axis=Y, motion=None)
             for sx, n in ((-1.0, "anim_door_wagon_w"), (1.0, "anim_door_wagon_e"))}
    _slab(body, "tarnish", -1.00, -3.00, 1.10, 1.00, 3.00, 1.18)
    _slab(body, "charcoal", -0.96, -3.00, 1.17, 0.96, 3.00, 1.21)
    for sx in (-1.0, 1.0):
        _slab(body, "charcoal", min(sx * 0.95, sx * 1.00), -3.00, 1.18, max(sx * 0.95, sx * 1.00), 3.00, 1.46)
    for y0, y1 in ((-3.00, -2.91), (-1.11, -0.93), (0.93, 1.11), (2.91, 3.00)):
        _extrude_xz(body, "charcoal", car_sec, y0, y1)

    # Sloped end bulkheads, protruding rounded buffer bellows housing, ladders & warm corner lights.
    for sy in (-1.0, 1.0):
        y0, y1 = sy * 3.00, sy * 3.28
        a_sec = [(x, y0, z) for x, z in car_sec]
        b_sec = [(x * 0.95, y1, 1.12 + (z - 1.12) * 0.50) for x, z in car_sec]
        if sy < 0:
            body.face("gunmetal", b_sec)
            body.face("gunmetal", a_sec[::-1])
        else:
            body.face("gunmetal", b_sec[::-1])
            body.face("gunmetal", a_sec)
        for i in range(len(car_sec)):
            j = (i + 1) % len(car_sec)
            body.face("gunmetal", [a_sec[i], a_sec[j], b_sec[j], b_sec[i]])
        _rail_buffers(body, sy * 3.28)
        # Signature chunky rounded accordion bellows housing at end (ref-north/east/3q!).
        _slab(body, "iron", -0.38, min(sy * 2.98, sy * 3.26), 1.10,
              0.38, max(sy * 2.98, sy * 3.26), 1.76, bevel=0.04)
        body.cyl("deck", (-0.30, sy * 3.24, 1.44), (0.30, sy * 3.24, 1.44), 0.23, 10)
        # Subtle muted dark-purple recessed end trim stripe.
        _slab(body, "purple", -0.30, sy * 3.265 - 0.015, 1.72, 0.30, sy * 3.265 + 0.015, 1.79)
        # Corner vertical industrial ladder.
        mechanisms.ladder(body, (0.68, sy * 3.27, 1.00), (0.68, sy * 3.27, 1.88),
                          (0.0, sy, 0.0), width=0.26, rung_step=0.28, mat="rustic_steel")

    # 3 recessed bays: deeply ribbed corrugated steel roof hatches + clamping straps + side doors!
    for k in range(3):
        y0 = -2.92 + k * 2.00
        y1 = -1.12 + k * 2.00
        # Dark door plates under the thick raised steel perimeter frame.
        for sx, door in doors.items():
            _slab(door, "charcoal", min(sx * 0.01, sx * 0.42), y0, 2.12, max(sx * 0.01, sx * 0.42), y1, 2.17)
            door.beam("tarnish", (sx * 0.705, y0, 1.79), (sx * 0.705, y1, 1.79), 0.87, 0.04, up=(sx * 0.776, 0.0, 0.63))
        for dx in (-0.38, 0.38):
            _slab(body, "iron", dx - 0.045, y0 + 0.10, 2.15, dx + 0.045, y1 - 0.10, 2.23)
        for dy in (y0 + 0.12, y1 - 0.12):
            _slab(body, "iron", -0.42, dy - 0.045, 2.15, 0.42, dy + 0.045, 2.23)
        # Longitudinal corrugated roof ribs running along Y inside each bay.
        for rx in (-0.25, -0.10, 0.10, 0.25):
            _slab(doors[-1.0 if rx < 0 else 1.0], "rib", rx - 0.048, y0 + 0.18, 2.18, rx + 0.048, y1 - 0.18, 2.225)
        # 2 signature raised curved transverse clamping straps over the roof hatch ribs.
        for sy_pos in (y0 + 0.44, y1 - 0.44):
            for sx, door in doors.items():
                door.beam("gunmetal", (sx * 0.02, sy_pos, 2.19), (sx * 0.45, sy_pos, 2.19), 0.084, 0.05)
                door.beam("gunmetal", (sx * 0.45, sy_pos, 2.19), (sx * 1.03, sy_pos, 1.475), 0.084, 0.05,
                          up=(sx * 0.776, 0.0, 0.63))

        # Sloped ribbed steel side doors + vertical locking bars + subtle muted purple accent stripe!
        for sx in (-1.0, 1.0):
            # 4 longitudinal corrugated door ribs along the sloped upper shoulder.
            for t in (0.18, 0.40, 0.62, 0.84):
                px = sx * (1.00 - (1.00 - 0.44) * t)
                pz = 1.46 + (2.15 - 1.46) * t
                doors[sx].beam("rib", (px + sx * 0.022, y0 + 0.12, pz),
                          (px + sx * 0.022, y1 - 0.12, pz), 0.072, 0.038, up=(sx * 0.72, 0.0, 0.69))
            # Lower heavy framed recessed side door panel in dark gunmetal/iron.
            _slab(body, "iron", min(sx * 0.995, sx * 1.050), y0 + 0.12, 1.12,
                  max(sx * 0.995, sx * 1.050), y1 - 0.12, 1.44)
            _slab(body, "deck", min(sx * 1.028, sx * 1.054), y0 + 0.20, 1.17,
                  max(sx * 1.028, sx * 1.054), y1 - 0.20, 1.39)
            # Subtle muted dark-purple infinity trim band recessed along lower waist seam!
            _slab(body, "purple", min(sx * 1.032, sx * 1.058), y0 + 0.20, 1.24,
                  max(sx * 1.032, sx * 1.058), y1 - 0.20, 1.32)
            # Vertical locking bars & shoulder hinge brackets (matching ref-east/south!).
            for hy in (y0 + 0.44, y1 - 0.44):
                _slab(body, "rustic_steel", min(sx * 1.046, sx * 1.068), hy - 0.028, 1.14,
                      max(sx * 1.046, sx * 1.068), hy + 0.028, 1.45)
            _rivet_line(body, (sx * 1.052, y0 + 0.20, 1.42), (sx * 1.052, y1 - 0.20, 1.42),
                        4, (sx, 0, 0), r=0.015, mat="rustic_steel")

    # Thick raised riveted transverse bulkhead ribs dividing the 3 bays & at ends!
    frame_sec = _mirrored_xz([(1.065, 1.02), (1.065, 1.50), (0.47, 2.24)])
    for y in (-3.00, -1.02, 1.02, 3.00):
        _extrude_xz(body, "gunmetal", frame_sec, y - 0.072, y + 0.072)
        for sx in (-1.0, 1.0):
            _rivet_line(body, (sx * 1.072, y, 1.12), (sx * 1.072, y, 1.42), 3, (sx, 0, 0), r=0.016)
            _rivet_line(body, (sx * 1.00, y, 1.62), (sx * 0.62, y, 2.08), 3, (0, 0, 1), r=0.016)
    for sx in (-1.0, 1.0):
        body.beam("iron", (sx * 1.048, -3.00, 1.45), (sx * 1.048, 3.00, 1.45), 0.075, 0.065, up=(sx, 0, 0))
        body.beam("iron", (sx * 1.040, -3.00, 1.08), (sx * 1.040, 3.00, 1.08), 0.075, 0.055, up=(sx, 0, 0))
        _rivet_line(body, (sx * 1.075, -2.90, 1.08), (sx * 1.075, 2.90, 1.08), 8, (sx, 0, 0), r=0.015)
        # Subtle warm-amber corner marker lights on top end frames (matches real cargo-wagon!).
        for sy in (-1.0, 1.0):
            _sphere(body, "lamp", (sx * 0.43, sy * 2.96, 2.24), 0.045, segs=8, rings=4)
    return m


# ---------------------------------------------------------------------------------------------
# Builders & validation

BUILDERS = {
    "car": build_car,
    "tank": build_tank,
    "spidertron": build_spidertron,
    "artillery-wagon": build_artillery_wagon,
    "infinity-cargo-wagon": build_infinity_cargo_wagon,
}

BUDGETS = {
    "car": 10000,
    "tank": 10000,
    "spidertron": 10000,
    "artillery-wagon": 10000,
    "infinity-cargo-wagon": 10000,
}


def _model_stats(model):
    tris = 0
    swatch_indices = set()
    bad_normals = 0
    bad_uvs = 0
    nodes = {}
    for p in model.parts:
        nodes[p.name] = tuple(round(v, 5) for v in p.pivot)
        for vertices, indices in p.groups.values():
            tris += len(indices) // 3
            for _xyz, norm, (u, v) in vertices:
                nlen = sqrt(dot(norm, norm))
                if abs(nlen - 1.0) > 1e-3:
                    bad_normals += 1
                if not (0.0 <= u <= 1.0 and 0.0 <= v <= 1.0):
                    bad_uvs += 1
                swatch_indices.add(int(finish.GRID * u) + finish.GRID * int(finish.GRID * v))
            for k in range(0, len(indices), 3):
                a, b, c = (vertices[indices[k + j]][0] for j in range(3))
                n = cross(sub(b, a), sub(c, a))
                if dot(n, n) <= 1e-20:
                    raise AssertionError(f"{model.name}/{p.name}: degenerate triangle")
    return {
        "tris": tris,
        "swatches": len(swatch_indices),
        "bad_normals": bad_normals,
        "bad_uvs": bad_uvs,
        "nodes": nodes,
    }


def validate(out_dir=None):
    """Validate triangle budgets, swatch caps, normals, UVs, and exact node pivots."""
    report = {}
    for name, fn in BUILDERS.items():
        model = fn()
        stats = _model_stats(model)
        expected = EXPECTED_PIVOTS[name]
        missing = sorted(set(expected) - set(stats["nodes"]))
        extra = sorted(set(stats["nodes"]) - set(expected))
        max_pivot_err = 0.0
        for k, exp in expected.items():
            if k in stats["nodes"]:
                got = stats["nodes"][k]
                err = max(abs(a - b) for a, b in zip(got, exp))
                max_pivot_err = max(max_pivot_err, err)
        assert not missing, f"{name}: missing nodes {missing}"
        assert not extra, f"{name}: unexpected nodes {extra}"
        assert max_pivot_err <= 1e-4, f"{name}: pivot drift {max_pivot_err}"
        assert stats["tris"] <= BUDGETS[name], f"{name}: {stats['tris']} > {BUDGETS[name]}"
        assert stats["swatches"] <= 16, f"{name}: {stats['swatches']} swatches > 16"
        assert stats["bad_normals"] == 0, f"{name}: {stats['bad_normals']} non-unit normals"
        assert stats["bad_uvs"] == 0, f"{name}: {stats['bad_uvs']} out-of-range UVs"
        if out_dir is not None:
            model.save(Path(out_dir) / f"{name}.glb")
        report[name] = {
            "tris": stats["tris"],
            "budget": BUDGETS[name],
            "swatches": stats["swatches"],
            "node_count": len(stats["nodes"]),
            "missing": missing,
            "extra": extra,
            "max_pivot_err": round(max_pivot_err, 6),
        }
    return report


def export_all(out_dir):
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        fn().save(out / f"{name}.glb")


if __name__ == "__main__":
    import sys
    target = sys.argv[1] if len(sys.argv) > 1 else r"I:\Factorio 3D\art-src\model-review\scratch-batch-019"
    res = validate(target)
    print(json.dumps(res, indent=2))
