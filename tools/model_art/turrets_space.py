"""Space Age turrets for the Foundry pack: rocket-turret, tesla-turret, railgun-turret.

Reworked to match Factorio 2.1 Space Age's real in-game entity sprites (weathered
dark steel-grey / gunmetal / charcoal industrial palettes, accurate silhouettes,
exposed gear rings, slender tesla pylon + rear cable loop, and low horizontal
perforated twin-rail railgun barrel).

Blender coordinates: Z up, +X east, +Y north, -Y south.
forge.py exports with godot(x, y, z) = (x, z, -y), so north is -Z in Godot.
All three turrets use static hook nodes named `anim_turret_head` (motion=None)
with exact world pivots matching the client's turret rotation rig:
  - rocket-turret:  3x3, pivot (0.0,  0.00, 0.74) -> Godot (0.0, 0.74, 0.00)
  - tesla-turret:   4x4, pivot (0.0,  0.00, 2.30) -> Godot (0.0, 2.30, 0.00)
  - railgun-turret: 3x5, pivot (0.0, -0.10, 0.85) -> Godot (0.0, 0.85, 0.10)

Note: In-game, client/scripts/world/turrets.gd folds `railgun-turret` upward
by `pose.pitch = 1.0` rad when idle and lowers it to horizontal (0 deg) to fire;
its GLB rest pose is therefore built horizontal along +Y north so the firing
beam aligns cleanly with the central rail slot.
"""
from math import cos, dist, pi, sin, sqrt, tau
from pathlib import Path
import json

from forge import Model, O, X, Y, Z, add, cross, dot, mul, rotate, sub, unit
from mechanisms import corrugated_hose, curved_pipe, dome

ROCKET_PIVOT = (0.0, 0.0, 0.74)
TESLA_PIVOT = (0.0, 0.0, 2.30)
RAILGUN_PIVOT = (0.0, -0.10, 0.85)


# ---------------------------------------------------------------------------
# Shared geometry helpers
# ---------------------------------------------------------------------------

def _oct_ring(p, mat, z0, z1, r_outer, r_inner, n=16):
    p.ring(mat, (0.0, 0.0, z0), (0.0, 0.0, z1), r_outer, r_inner, n)


def _oct_ring_at(p, mat, cx, cy, z0, z1, r_outer, r_inner, n=16):
    p.ring(mat, (cx, cy, z0), (cx, cy, z1), r_outer, r_inner, n)


def _bolt_circle(p, mat, radius, z0, z1, count, bolt_r=0.026, phase=0.0, segs=6):
    for i in range(count):
        a = phase + i * tau / count
        x, y = radius * cos(a), radius * sin(a)
        p.cyl(mat, (x, y, z0), (x, y, z1), bolt_r, segs)


def _bolt_circle_at(p, mat, cx, cy, radius, z0, z1, count, bolt_r=0.022, segs=6):
    for i in range(count):
        a = i * tau / count
        p.cyl(mat, (cx + radius * cos(a), cy + radius * sin(a), z0),
              (cx + radius * cos(a), cy + radius * sin(a), z1), bolt_r, segs)


def _angled_box(p, mat, center, size, rot=O, bevel=0.0):
    p.box(mat, center, size, bevel=bevel, rot=rot)


def _xform_pt(pt, origin, rot):
    return add(origin, rotate(pt, rot))


def _local_box(p, mat, origin, rot, local_center, size, bevel=0.0, local_rot=O):
    """Box defined in a local rotated frame anchored at `origin` with Euler `rot`."""
    c = _xform_pt(local_center, origin, rot)
    # Only single-axis parent + optional same-axis/simple compositions used here.
    comb = (rot[0] + local_rot[0], rot[1] + local_rot[1], rot[2] + local_rot[2])
    p.box(mat, c, size, bevel=bevel, rot=comb)


def _local_cyl(p, mat, origin, rot, a, b, r, n=8, r2=None, caps=True):
    pa = _xform_pt(a, origin, rot)
    pb = _xform_pt(b, origin, rot)
    p.cyl(mat, pa, pb, r, n, r2=r2, caps=caps)


def _local_ring(p, mat, origin, rot, a, b, r_outer, r_inner, n=8):
    pa = _xform_pt(a, origin, rot)
    pb = _xform_pt(b, origin, rot)
    p.ring(mat, pa, pb, r_outer, r_inner, n)


def _smooth_curve(points, steps=6):
    """Quadratic/chained smooth polyline interpolation through control points."""
    if len(points) < 3:
        return list(points)
    out = [points[0]]
    for i in range(1, len(points) - 1):
        p0 = mul(add(points[i - 1], points[i]), 0.5) if i > 1 else points[i - 1]
        p1 = points[i]
        p2 = mul(add(points[i], points[i + 1]), 0.5) if i < len(points) - 2 else points[i + 1]
        for k in range(1, steps + 1):
            t = k / steps
            u = 1.0 - t
            pt = (
                u * u * p0[0] + 2 * u * t * p1[0] + t * t * p2[0],
                u * u * p0[1] + 2 * u * t * p1[1] + t * t * p2[1],
                u * u * p0[2] + 2 * u * t * p1[2] + t * t * p2[2],
            )
            if dist(pt, out[-1]) > 1e-4:
                out.append(pt)
    if dist(points[-1], out[-1]) > 1e-4:
        out.append(points[-1])
    return out


def _torus_ring(p, mat, center, major_r, minor_r, maj_segs=20, min_segs=6, axis=Z):
    """Closed segmented torus around `axis` centred at `center`."""
    cx, cy, cz = center
    if axis != Z:
        raise ValueError("Only Z-axis torus supported")
    rings = []
    for i in range(maj_segs):
        theta = i * tau / maj_segs
        ct, st = cos(theta), sin(theta)
        ring = []
        for j in range(min_segs):
            phi = j * tau / min_segs
            rr = major_r + minor_r * cos(phi)
            zz = cz + minor_r * sin(phi)
            ring.append((cx + rr * ct, cy + rr * st, zz))
        rings.append(ring)
    for i in range(maj_segs):
        r0 = rings[i]
        r1 = rings[(i + 1) % maj_segs]
        for j in range(min_segs):
            jn = (j + 1) % min_segs
            p.face(mat, [r0[j], r1[j], r1[jn], r0[jn]])


def _ellipsoid(p, mat, center, rx, ry, rz, segs=14, rings=6, lat0=-pi * 0.5, lat1=pi * 0.5):
    """Smooth ellipsoidal shell between latitude angles `lat0` and `lat1`."""
    cx, cy, cz = center
    rows = []
    for r_i in range(rings + 1):
        lat = lat0 + (lat1 - lat0) * (r_i / rings)
        cl, sl = cos(lat), sin(lat)
        row = []
        for s_i in range(segs):
            ang = s_i * tau / segs
            row.append((cx + rx * cl * cos(ang), cy + ry * cl * sin(ang), cz + rz * sl))
        rows.append((lat, row))
    for r_i in range(rings):
        lat_a, row_a = rows[r_i]
        lat_b, row_b = rows[r_i + 1]
        for s_i in range(segs):
            sn = (s_i + 1) % segs
            a0, a1, b1, b0 = row_a[s_i], row_a[sn], row_b[sn], row_b[s_i]
            if abs(cos(lat_a)) < 1e-4:
                p.face(mat, [a0, b1, b0])
            elif abs(cos(lat_b)) < 1e-4:
                p.face(mat, [a0, a1, b0])
            else:
                p.face(mat, [a0, a1, b1, b0])


def _hemi_dome_axis(p, mat, center, axis, radius, length, segs=10, rings=3):
    """Smooth rounded dome protruding from `center` along unit `axis`."""
    w = unit(axis)
    up = Y if abs(dot(w, Z)) > 0.99 else Z
    u = unit(cross(up, w))
    v = cross(w, u)
    rows = []
    for k in range(rings + 1):
        lat = (pi * 0.5) * k / rings
        rr = radius * cos(lat)
        zz = length * sin(lat)
        ring = []
        for i in range(segs):
            a = i * tau / segs
            pt = add(center, add(add(mul(u, rr * cos(a)), mul(v, rr * sin(a))), mul(w, zz)))
            ring.append(pt)
        rows.append((k == rings, ring))
    for k in range(rings):
        is_pole, r0 = rows[k + 1][0], rows[k][1]
        r1 = rows[k + 1][1]
        for i in range(segs):
            inext = (i + 1) % segs
            if is_pole:
                p.face(mat, [r0[i], r0[inext], r1[i]])
            else:
                p.face(mat, [r0[i], r0[inext], r1[inext], r1[i]])


def _check_part_geometry(part, label):
    """Assert non-degenerate triangles, unit normals, and valid UVs for a Part."""
    tris = 0
    for key, (verts, indices) in part.groups.items():
        for pos, norm, uv in verts:
            n2 = norm[0] * norm[0] + norm[1] * norm[1] + norm[2] * norm[2]
            assert abs(n2 - 1.0) < 1e-3, f"{label}/{part.name}/{key}: non-unit normal {n2}"
            assert 0.0 <= uv[0] <= 1.0 and 0.0 <= uv[1] <= 1.0, (
                f"{label}/{part.name}/{key}: UV out of range {uv}"
            )
        for k in range(0, len(indices), 3):
            a = verts[indices[k]][0]
            b = verts[indices[k + 1]][0]
            c = verts[indices[k + 2]][0]
            ab = (b[0] - a[0], b[1] - a[1], b[2] - a[2])
            ac = (c[0] - a[0], c[1] - a[1], c[2] - a[2])
            cr = cross(ab, ac)
            assert dot(cr, cr) > 1e-20, f"{label}/{part.name}/{key}: degenerate tri {k // 3}"
            tris += 1
    return tris


def _model_bounds(model):
    lo = [1e9, 1e9, 1e9]
    hi = [-1e9, -1e9, -1e9]
    tris = 0
    for part in model.parts:
        tris += _check_part_geometry(part, model.name)
        px, py, pz = part.pivot
        gx, gy, gz = px, pz, -py
        for verts, _ in part.groups.values():
            for (x, y, z), _, _ in verts:
                wx, wy, wz = x + gx, y + gy, z + gz
                if wx < lo[0]: lo[0] = wx
                if wy < lo[1]: lo[1] = wy
                if wz < lo[2]: lo[2] = wz
                if wx > hi[0]: hi[0] = wx
                if wy > hi[1]: hi[1] = wy
                if wz > hi[2]: hi[2] = wz
    return lo, hi, tris


# ---------------------------------------------------------------------------
# 1. Rocket Turret (3x3, overhang 0.03, pivot (0, 0, 0.74))
# Swatches (<=16):
#   steel, collar, gunmetal, deck, iron, charcoal, chrome,
#   tarnish, rib, rust, copper, brass, olive, hose_brown, signal_red, grille
# ---------------------------------------------------------------------------

def _rocket_base(p):
    # Wide low circular armored plinth flush on z = 0 (darker iron base so steel head pops).
    p.cyl("black", (0.0, 0.0, 0.0), (0.0, 0.0, 0.10), 1.32, 16)
    p.cyl("black", (0.0, 0.0, 0.10), (0.0, 0.0, 0.22), 1.28, 16, r2=1.20)
    p.cyl("iron", (0.0, 0.0, 0.22), (0.0, 0.0, 0.58), 1.18, 16, r2=1.04)

    # Dark recessed raceway pit inside the turret ring.
    p.cyl("charcoal", (0.0, 0.0, 0.18), (0.0, 0.0, 0.28), 0.90, 14)
    p.ring("black", (0.0, 0.0, 0.26), (0.0, 0.0, 0.60), 1.04, 0.86, 16)
    # Dark bronze/iron crossbeams visible deep inside well.
    for a in (0.45, 2.02, 3.59, 5.16):
        p.cyl("rib", (0.62 * cos(a), 0.62 * sin(a), 0.26),
              (0.86 * cos(a), 0.86 * sin(a), 0.44), 0.042, 6)

    # 12 flared radial steel/iron buttress ribs around the circular skirt.
    for i in range(12):
        a = i * tau / 12
        c, s = cos(a), sin(a)
        p.beam("collar" if i % 2 == 0 else "iron",
               (1.29 * c, 1.29 * s, 0.06), (1.03 * c, 1.03 * s, 0.58), 0.095, 0.14)
        # Small dark steel fastener lug at rib base.
        _angled_box(p, "deck", (1.30 * c, 1.30 * s, 0.065), (0.14, 0.15, 0.11), rot=(0, 0, a))
        # Subtle steel upper bracket strap connecting adjacent ribs.
        am = a + tau / 24
        cm, sm = cos(am), sin(am)
        _angled_box(p, "rib", (1.09 * cm, 1.09 * sm, 0.53), (0.065, 0.36, 0.055), rot=(0, 0, am))
        _angled_box(p, "charcoal", (1.09 * cm, 1.09 * sm, 0.34), (0.055, 0.30, 0.26), rot=(0, 0, am))

    # Perimeter steel/iron hydraulic ring manifold (subtle copper union collars only).
    ring_pts = [(1.14 * cos(i * tau / 16), 1.14 * sin(i * tau / 16), 0.54) for i in range(17)]
    p.pipe("deck", ring_pts, 0.025, n=5)
    for i in range(8):
        a = (i + 0.5) * tau / 8
        c, s = cos(a), sin(a)
        p.cyl("rustic_copper", (1.14 * c - 0.04 * s, 1.14 * s + 0.04 * c, 0.54),
              (1.14 * c + 0.04 * s, 1.14 * s - 0.04 * c, 0.54), 0.036, 6)

    # Prominent toothed slewing gear ring (z = 0.58 -> 0.74), dark weathered tarnish/rib rim.
    _oct_ring(p, "rib", 0.58, 0.71, 1.08, 0.88, n=20)
    _oct_ring(p, "iron", 0.70, 0.748, 1.06, 0.90, n=20)
    _oct_ring(p, "charcoal", 0.58, 0.70, 0.88, 0.81, n=20)
    # 28 crisp inner ring gear teeth.
    n_teeth = 28
    for i in range(n_teeth):
        a = i * tau / n_teeth
        tx, ty = 0.855 * cos(a), 0.855 * sin(a)
        _angled_box(p, "rustic_steel" if i % 2 == 0 else "gunmetal", (tx, ty, 0.665),
                    (0.062, 0.056, 0.088), rot=(0, 0, a))
    _bolt_circle(p, "iron", 1.00, 0.742, 0.764, 16, bolt_r=0.017, segs=4)

    # Front-left (SW) & Front-right (SE) heavy bolted anchor pads matching sprite foreground.
    for side in (-1, 1):
        ax, ay = side * 1.055, -1.135
        a = -pi * 0.5 + side * 0.70
        _angled_box(p, "iron", (ax, ay, 0.05), (0.48, 0.30, 0.10), rot=(0, 0, a))
        _angled_box(p, "collar", (ax + side * 0.05, ay - 0.06, 0.095), (0.14, 0.32, 0.05), rot=(0, 0, a))
        for off in (-0.11, 0.11):
            bx = ax + side * 0.09 - off * sin(a)
            by = ay - 0.09 + off * cos(a)
            p.cyl("rustic_steel", (bx, by, 0.09), (bx, by, 0.15), 0.042, 6)
        # Anchor gusset back into base ring.
        p.beam("gunmetal", (ax * 0.94, ay * 0.94, 0.12), (ax * 0.76, ay * 0.76, 0.52), 0.18, 0.14)

    # Rear-left (NW) & Rear-right (NE) sloped armored stabilizer blocks tucked inside 3x3.
    for side in (-1, 1):
        ax, ay = side * 1.145, 1.04
        a = pi * 0.5 - side * 0.76
        _angled_box(p, "iron", (ax, ay, 0.11), (0.44, 0.34, 0.22), rot=(0, 0, a))
        _angled_box(p, "gunmetal", (ax * 0.94, ay * 0.94, 0.28), (0.38, 0.30, 0.20),
                    rot=(-0.38, side * 0.28, a))
        _angled_box(p, "grille", (ax * 0.92, ay * 0.92, 0.38), (0.28, 0.22, 0.04),
                    rot=(-0.38, side * 0.28, a))

    # Front-left (SW) iconic rounded vented armor hood + curved steel guard rail.
    hx, hy = -0.68, -0.96
    ha = -2.18
    _angled_box(p, "collar", (hx, hy, 0.32), (0.38, 0.34, 0.42), rot=(0, -0.28, ha), bevel=0.04)
    _angled_box(p, "rustic_steel", (hx - 0.04, hy - 0.06, 0.48), (0.32, 0.30, 0.14), rot=(0, -0.28, ha), bevel=0.02)
    _angled_box(p, "grille", (hx - 0.06, hy - 0.08, 0.545), (0.22, 0.22, 0.04), rot=(0, -0.28, ha))
    # Guard bar wrapping front-left bay.
    curved_pipe(p, "tarnish", _smooth_curve([
        (-1.12, -0.78, 0.26), (-0.98, -1.16, 0.22), (-0.54, -1.24, 0.24), (-0.30, -1.06, 0.38)
    ], steps=4), 0.030, n=5, bend_r=0.06, bend_steps=1, flanges=False)

    # Front-center (-Y) vertical armored drain & crossbar pipes.
    curved_pipe(p, "deck", _smooth_curve([
        (0.0, -1.08, 0.50), (0.0, -1.24, 0.28), (0.08, -1.32, 0.08)
    ], steps=3), 0.038, n=6, bend_r=0.06, bend_steps=1, flange_mat="iron")
    curved_pipe(p, "rustic_steel", _smooth_curve([
        (-0.34, -1.08, 0.34), (-0.18, -1.22, 0.24), (0.24, -1.22, 0.24), (0.48, -1.08, 0.34)
    ], steps=3), 0.028, n=5, bend_r=0.06, bend_steps=1, flange_mat="rustic_copper")

    # Front-right (SE) iconic muted sage/olive-green capacitor canister + steel straps + brown hose.
    cx, cy, cz = 0.966, -0.829, 0.35
    ca = 0.72  # tangent to base ring
    dx, dy = cos(ca), sin(ca)
    p.cyl("rustic_olive", (cx - 0.28 * dx, cy - 0.28 * dy, cz), (cx + 0.28 * dx, cy + 0.28 * dy, cz), 0.19, 10)
    _hemi_dome_axis(p, "rustic_olive", (cx + 0.28 * dx, cy + 0.28 * dy, cz), (dx, dy, 0.0), 0.19, 0.13, segs=10, rings=2)
    _hemi_dome_axis(p, "rustic_olive", (cx - 0.28 * dx, cy - 0.28 * dy, cz), (-dx, -dy, 0.0), 0.19, 0.13, segs=10, rings=2)
    for off in (-0.18, 0.18):
        sx, sy = cx + off * dx, cy + off * dy
        p.ring("rustic_steel", (sx - 0.032 * dx, sy - 0.032 * dy, cz),
               (sx + 0.032 * dx, sy + 0.032 * dy, cz), 0.212, 0.182, 10)
    # Corrugated dark brown/rust hose feeding canister into SE anchor bay.
    corrugated_hose(p, "hose_brown", _smooth_curve([
        (cx + 0.38 * dx, cy + 0.38 * dy, cz),
        (1.24, -0.44, 0.24),
        (1.26, -0.10, 0.26),
        (1.12, 0.16, 0.44),
    ], steps=3), 0.056, segs=6, ring_step=0.14, rib_mat="iron")
    curved_pipe(p, "collar", _smooth_curve([
        (cx - 0.36 * dx, cy - 0.36 * dy, cz), (0.48, -1.16, 0.22), (0.28, -1.12, 0.42)
    ], steps=3), 0.034, n=5, bend_r=0.06, bend_steps=1, flange_mat="iron")

    # West (-X) compact auxiliary dark olive/iron drum & curved brown corrugated hoses.
    wx = -1.20
    p.cyl("gunmetal", (wx, -0.24, 0.38), (wx, 0.24, 0.38), 0.15, 10)
    p.cyl("rustic_olive", (wx, -0.09, 0.38), (wx, 0.09, 0.38), 0.158, 10)
    for sy in (-0.19, 0.19):
        p.ring("rustic_steel", (wx, sy - 0.025, 0.38), (wx, sy + 0.025, 0.38), 0.168, 0.145, 10)
        p.box("iron", (wx + 0.06, sy, 0.18), (0.24, 0.07, 0.30))
    corrugated_hose(p, "hose_brown", _smooth_curve([
        (wx, 0.26, 0.38), (-1.24, 0.56, 0.24), (-1.04, 0.80, 0.34), (-0.86, 0.82, 0.52)
    ], steps=3), 0.052, segs=6, ring_step=0.14, rib_mat="iron")
    corrugated_hose(p, "hose_brown", _smooth_curve([
        (wx, -0.26, 0.38), (-1.18, -0.58, 0.24), (-0.98, -0.78, 0.28)
    ], steps=3), 0.046, segs=6, ring_step=0.14, rib_mat="iron")

    # Subtle weathered east (+X) armored exhaust stack / gauge cap tucked inside ring edge.
    p.cyl("gunmetal", (1.20, 0.42, 0.16), (1.20, 0.42, 0.48), 0.12, 8)
    p.ring("collar", (1.20, 0.42, 0.44), (1.20, 0.42, 0.50), 0.135, 0.08, 8)
    p.cyl("grille", (1.20, 0.42, 0.46), (1.20, 0.42, 0.50), 0.08, 8)


def _rocket_head(p):
    # Seat the slide just inside the 0.58-high plinth, even when fully raised.
    p.cyl("charcoal", (0.0, 0.0, 0.56), (0.0, 0.0, 0.995), 0.47, 14)
    p.ring("rib", (0.0, 0.0, 0.75), (0.0, 0.0, 0.82), 0.55, 0.43, 14)

    # Pinned elevation links ride the rotating yoke.
    for side in (-1, 1):
        p.cyl("rib", (side*0.34, -0.33, 0.82), (side*0.54, -0.33, 0.82), 0.115, 8)
        # Rear elevation hydraulic struts.
        p.cyl("iron", (side * 0.28, -0.52, 0.82), (side * 0.22, -0.24, 1.24), 0.068, 6)
        p.cyl("rustic_chrome", (side * 0.22, -0.24, 1.24), (side * 0.18, -0.06, 1.44), 0.038, 6)
        # Front pivot hinge bar.
        p.beam("gunmetal", (side * 0.30, 0.26, 0.84), (side * 0.24, 0.18, 1.20), 0.09, 0.08)

    # Rear triangular articulated brace linking yoke back to central olive tank.
    p.beam("collar", (-0.18, -0.60, 0.82), (-0.12, -0.38, 1.28), 0.075, 0.075)
    p.beam("collar", (0.18, -0.60, 0.82), (0.12, -0.38, 1.28), 0.075, 0.075)
    p.cyl("rustic_steel", (-0.28, -0.60, 0.82), (0.28, -0.60, 0.82), 0.045, 6)

    # Central heavy curved armored dome hood (weathered bright steel-grey, facing +Y north).
    p.box("iron", (0.0, -0.10, 1.16), (0.86, 0.88, 0.36))
    # Rounded rear spine carapace behind dome (sculpted bevel, not boxy cube).
    _ellipsoid(p, "gunmetal", (0.0, -0.34, 1.54), 0.44, 0.48, 0.44, segs=12, rings=4, lat0=-0.25, lat1=pi * 0.5)
    p.box("collar", (0.0, -0.44, 1.38), (0.58, 0.44, 0.36), bevel=0.04)
    p.box("rustic_steel", (0.0, -0.38, 1.88), (0.34, 0.48, 0.12), bevel=0.03)
    # Main sweeping rounded curved dome carapace arching over front sensor eye.
    _ellipsoid(p, "rustic_steel", (0.0, 0.15, 1.50), 0.59, 0.71, 0.604, segs=16, rings=6, lat0=-0.18, lat1=pi * 0.5)
    _ellipsoid(p, "collar", (0.0, -0.02, 1.48), 0.56, 0.52, 0.50, segs=12, rings=4, lat0=-0.6, lat1=0.1)
    # Smooth sweeping brow visor rim framing the recessed dark sensor housing (+Y north).
    visor_pts = [
        (0.58 * cos(-0.22 + k * (pi + 0.44) / 14), 0.46, 1.44 + 0.52 * sin(-0.22 + k * (pi + 0.44) / 14))
        for k in range(15)
    ]
    p.pipe("gunmetal", visor_pts, 0.068, n=6)
    for k in (1, 3, 5, 7, 9, 11, 13):
        vx, vy, vz = visor_pts[k]
        p.cyl("rustic_chrome", (vx, vy + 0.055, vz), (vx, vy + 0.082, vz), 0.015, 4)
    # Smooth curved longitudinal steel seam rib hugging the crown dome.
    p.pipe("collar", [
        (0.0, 0.06 + 0.605 * cos(0.22 + k * 0.24), 1.50 + 0.575 * sin(0.22 + k * 0.24))
        for k in range(7)
    ], 0.042, n=5)
    # Longitudinal raised plate with folded metal edging behind the visor.
    p.box("iron", (0, -0.40, 1.953), (0.42, 0.62, 0.09), bevel=0.04)
    for x in (-0.18, 0.18):
        p.pipe("collar", [(x, -0.704, 1.53), (x, -0.704, 1.96), (x, -0.575, 2.012),
                          (x, -0.104, 2.012), (x, 0, 1.92)], 0.027, n=6)
        for y in (-0.60, -0.265):
            p.cyl("charcoal", (x*0.65, y, 1.99), (x*0.65, y, 2.019), 0.020, 6)

    # Dark recessed central targeting turret eye housing under the sweeping visor lip (+Y).
    p.box("charcoal", (0.0, 0.40, 1.30), (0.68, 0.34, 0.40))
    # Large central crimson sensor lens inside deep beveled bezel.
    p.cyl("iron", (0.0, 0.44, 1.30), (0.0, 0.84, 1.30), 0.22, 12)
    p.ring("rustic_steel", (0.0, 0.79, 1.30), (0.0, 0.87, 1.30), 0.20, 0.14, 12)
    p.cyl("charcoal", (0.0, 0.52, 1.30), (0.0, 0.85, 1.30), 0.14, 10)
    _hemi_dome_axis(p, "signal_red", (0.0, 0.836, 1.30), (0.0, 1.0, 0.0), 0.132, 0.09, segs=12, rings=3)
    # Flanking smaller crimson sensor eyes matching ref-south.png (2 on +X side, 1 on -X side).
    for ex, ez, r_eye in ((0.27, 1.34, 0.072), (0.28, 1.18, 0.052), (-0.27, 1.28, 0.076)):
        p.cyl("iron", (ex, 0.38, ez), (ex, 0.61, ez), r_eye + 0.04, 8)
        p.ring("gunmetal", (ex, 0.58, ez), (ex, 0.64, ez), r_eye + 0.032, r_eye * 0.85, 8)
        _hemi_dome_axis(p, "signal_red", (ex, 0.61, ez), (0.0, 1.0, 0.0), r_eye * 0.92, r_eye * 0.72, segs=8, rings=2)
    # Subtle tiny brow red dot on +X side (seen in ref-north/east).
    p.cyl("iron", (0.34, 0.28, 1.88), (0.38, 0.32, 1.94), 0.048, 6)
    _hemi_dome_axis(p, "signal_red", (0.38, 0.32, 1.94), (0.4, 0.3, 0.8), 0.038, 0.032, segs=6, rings=2)

    # Twin bulky rounded armored 3-tube missile pods flanking dome (6 total tubes -> turrets.gd).
    # Hug tightly around the dome shoulders, flared slightly wider at bottom like ref-south/north.
    for side in (-1, 1):
        origin = (side * 0.892, 0.036, 1.625)
        rot = (0.0, -side * 0.34, 0.0)
        # Mounting bridge connecting pod solidly into central housing.
        p.box("iron", (side * 0.56, -0.04, 1.50), (0.58, 0.52, 0.36))
        # Main beveled weathered steel carapace body.
        _local_box(p, "rustic_steel", origin, rot, (0.0, 0.0, 0.0), (0.47, 1.07, 0.82), bevel=0.065)
        # Inner dark armored cheek & top clamping seam strap.
        _local_box(p, "gunmetal", origin, rot, (-side * 0.04, -0.02, -0.02), (0.40, 0.88, 0.72), bevel=0.03)
        # Subtle dark bronze/copper clamping collars near front and rear of pod.
        for sy in (-0.28, 0.34):
            _local_box(p, "rib", origin, rot, (0.0, sy, 0.0), (0.50, 0.084, 0.865), bevel=0.015)
        # Armored recessed front faceplate framing 3 stacked circular launcher tubes (+Y face).
        _local_box(p, "iron", origin, rot, (0.0, 0.545, 0.0), (0.38, 0.12, 0.72), bevel=0.025)
        for oz in (-0.21, 0.0, 0.21):
            _local_ring(p, "collar", origin, rot, (0.0, 0.565, oz), (0.0, 0.684, oz), 0.11, 0.080, 10)
            _local_cyl(p, "charcoal", origin, rot, (0.0, 0.54, oz), (0.0, 0.611, oz), 0.080, 8)
            # Recessed muted brass/olive warhead tips peeking softly inside dark tubes.
            _local_cyl(p, "rustic_brass", origin, rot, (0.0, 0.605, oz), (0.0, 0.633, oz), 0.064, 8)
            _local_cyl(p, "rustic_olive", origin, rot, (0.0, 0.633, oz), (0.0, 0.66, oz), 0.060, 8, r2=0.022)
        # Slotted outer flank steel detail plate & rear exhaust cap.
        _local_box(p, "collar", origin, rot, (side * 0.235, -0.06, -0.04), (0.04, 0.52, 0.38), bevel=0.01)
        _local_box(p, "iron", origin, rot, (0.0, -0.546, 0.0), (0.36, 0.07, 0.66), bevel=0.02)

        # One exhaust and one armoured return line for each launcher.
        for z in (-0.21, 0, 0.21):
            _local_ring(p, "rib", origin, rot, (0, -0.563, z), (0, -0.635, z), 0.097, 0.066)
            _local_cyl(p, "charcoal", origin, rot, (0, -0.579, z), (0, -0.593, z), 0.064)
            q = _xform_pt((-0.085*side, -0.575, z), origin, rot)
            p.pipe("iron", [q, (q[0]*0.91, -0.677, q[2]), (side*0.46, -0.76, 1.42+z*0.7),
                            (side*0.26, -0.56, 1.34+z*0.6)], 0.034, n=5)

    # Rear olive hydraulic accumulator tank nestled cleanly behind rear dome (matches ref-north!).
    p.cyl("rustic_olive", (0.0, -0.71, 1.12), (0.0, -0.71, 1.50), 0.16, 10)
    p.ring("rustic_steel", (0.0, -0.71, 1.44), (0.0, -0.71, 1.49), 0.178, 0.15, 10)
    p.ring("rustic_steel", (0.0, -0.71, 1.18), (0.0, -0.71, 1.23), 0.178, 0.15, 10)
    for side in (-1, 1):
        corrugated_hose(p, "hose_brown", _smooth_curve([
            (side * 0.13, -0.71, 1.36),
            (side * 0.42, -0.77, 1.22),
            (side * 0.66, -0.62, 1.30),
            (side * 0.86, -0.42, 1.55),
        ], steps=2), 0.044, segs=6, ring_step=0.14, rib_mat="iron")
        curved_pipe(p, "collar", _smooth_curve([
            (side * 0.24, -0.62, 1.72), (side * 0.52, -0.50, 1.84), (side * 0.66, -0.14, 1.84)
        ], steps=2), 0.032, n=5, bend_r=0.07, bend_steps=2, flange_mat="iron")

    # Right-side (+X) tapered copper/rib antenna turret & twin slender whip antennas.
    # Confirmed from ref-north (right), ref-south (left), ref-east (near), ref-west (far).
    ax, ay, az = 0.91, -0.22, 1.92
    p.cyl("gunmetal", (ax, ay, az - 0.14), (ax, ay, az + 0.06), 0.145, 10)
    p.cyl("rib", (ax, ay, az + 0.06), (ax, ay, az + 0.28), 0.135, 10, r2=0.095)
    p.ring("rustic_copper", (ax, ay, az + 0.08), (ax, ay, az + 0.14), 0.148, 0.115, 10)
    for dx, h_top in ((-0.035, 2.88), (0.035, 2.84)):
        p.cyl("rustic_brass", (ax + dx, ay - 0.02, az + 0.26), (ax + dx, ay - 0.03, az + 0.34), 0.020, 6)
        p.cyl("rustic_steel", (ax + dx, ay - 0.03, az + 0.34), (ax + dx, ay - 0.14, h_top), 0.013, 5, r2=0.006)
        p.cyl("rustic_chrome", (ax + dx, ay - 0.14, h_top), (ax + dx, ay - 0.15, h_top + 0.03), 0.020, 6)


def build_rocket_turret():
    m = Model("rocket-turret")
    _rocket_base(m.body)
    head = m.part("anim_turret_head", pivot=ROCKET_PIVOT, axis=Z, motion=None)
    _rocket_head(head)
    return m


# ---------------------------------------------------------------------------
# 2. Tesla Turret (4x4, overhang 0.5, pivot (0, 0, 2.30))
# Swatches (<=16):
#   steel, collar, deck, gunmetal, iron, charcoal, rubber,
#   copper, olive, ochre, grille, ceramic, red, green, blue, arc
# ---------------------------------------------------------------------------

def _tesla_base(p):
    # Wide circular recessed armored ring base (4x4 footprint, r_outer = 1.98).
    _oct_ring(p, "charcoal", 0.0, 0.18, 1.98, 1.72, n=24)
    _oct_ring(p, "iron", 0.14, 0.22, 1.95, 1.73, n=24)
    _oct_ring(p, "rubber", 0.0, 0.10, 1.76, 0.12, n=20)
    # Inner stepped radial equipment floor plates.
    p.cyl("iron", (0.0, 0.0, 0.06), (0.0, 0.0, 0.14), 1.18, 16)
    for i in range(12):
        a = i * tau / 12
        c, s = cos(a), sin(a)
        p.beam("charcoal", (0.94 * c, 0.94 * s, 0.12), (1.76 * c, 1.76 * s, 0.12), 0.095, 0.085)
    # 8 prominent cool-steel rim clamps gripping outer ring (signature Factorio detail).
    for i in range(8):
        a = i * tau / 8 + 0.18
        c, s = cos(a), sin(a)
        _angled_box(p, "rustic_steel", (1.85 * c, 1.85 * s, 0.19),
                    (0.32, 0.21, 0.19), rot=(0, 0, a), bevel=0.018)
        _angled_box(p, "deck", (1.82 * c, 1.82 * s, 0.10), (0.36, 0.25, 0.12), rot=(0, 0, a))

    # Central tapered pale steel-grey pylon tower (bolder lower drum + slender upper neck!).
    p.cyl("iron", (0.0, 0.0, 0.12), (0.0, 0.0, 0.28), 1.08, 14, r2=0.98)
    p.cyl("charcoal", (0.0, 0.0, 0.28), (0.0, 0.0, 0.92), 0.96, 14, r2=0.74)
    _oct_ring(p, "collar", 0.88, 1.00, 0.80, 0.62, n=14)

    # 4 iconic angled gusseted A-frame bracing legs with dark trapezoidal cutout look.
    for i in range(4):
        a = (i + 0.5) * pi * 0.5
        c, s = cos(a), sin(a)
        p.beam("charcoal", (1.58 * c, 1.58 * s, 0.14), (0.72 * c, 0.72 * s, 1.10), 0.34, 0.16)
        p.beam("rubber", (1.34 * c, 1.34 * s, 0.34), (0.92 * c, 0.92 * s, 0.88), 0.14, 0.175)
        _angled_box(p, "collar", (1.60 * c, 1.60 * s, 0.13), (0.40, 0.42, 0.14), rot=(0, 0, a))
        _angled_box(p, "rustic_steel", (0.72 * c, 0.72 * s, 1.06), (0.22, 0.34, 0.15), rot=(0, 0, a))

        # Retaining bars across the recesses and the little bolted foot plates.
        for r, z in ((1.39, 0.39), (0.92, 0.91)):
            _angled_box(p, "rustic_steel", (r*c, r*s, z), (0.12, 0.31, 0.085), rot=(0, 0, a))
        for side in (-1, 1):
            q = (1.72*c - side*0.145*s, 1.72*s + side*0.145*c, 0.195)
            p.cyl("iron", q, add(q, (0,0,0.041)), 0.033, 6)
    # Mid slotted cooling drum showing warm wound copper coils inside (z = 0.96 -> 1.56).
    p.cyl("rustic_copper", (0.0, 0.0, 0.98), (0.0, 0.0, 1.56), 0.60, 14)
    p.cyl("collar", (0.0, 0.0, 0.96), (0.0, 0.0, 1.56), 0.68, 14, r2=0.58)
    for i in range(8):
        a = i * tau / 8
        c, s = cos(a), sin(a)
        _angled_box(p, "charcoal", (0.645 * c, 0.645 * s, 1.26), (0.06, 0.16, 0.40), rot=(0, 0, a))
        for rz in (1.15, 1.26, 1.37):
            _angled_box(p, "rustic_copper", (0.658 * c, 0.658 * s, rz), (0.05, 0.13, 0.036), rot=(0, 0, a))

    # Iconic thick wound copper Tesla coil collar ring crowning the mid drum (z = 1.54 -> 1.80).
    _torus_ring(p, "rustic_copper", (0.0, 0.0, 1.64), 0.58, 0.105, maj_segs=20, min_segs=6)
    for i in range(18):
        a = i * tau / 18
        c, s = cos(a), sin(a)
        p.cyl("iron", (0.58 * c - 0.025 * s, 0.58 * s + 0.025 * c, 1.53),
              (0.58 * c + 0.025 * s, 0.58 * s - 0.025 * c, 1.75), 0.020, 4)

    # TALL SLENDER vertical cylindrical steel pylon neck column (z = 1.68 -> 2.34) — KEY silhouette!
    p.cyl("rustic_steel", (0.0, 0.0, 1.68), (0.0, 0.0, 1.96), 0.46, 14, r2=0.30)
    _oct_ring(p, "collar", 1.90, 2.00, 0.36, 0.25, n=12)
    p.cyl("rustic_steel", (0.0, 0.0, 1.96), (0.0, 0.0, 2.34), 0.255, 12, r2=0.235)
    _oct_ring(p, "gunmetal", 2.22, 2.33, 0.305, 0.21, n=12)
    # 4 slim vertical stiffening ribs up the lower neck.
    for i in range(4):
        a = i * pi * 0.5
        c, s = cos(a), sin(a)
        p.beam("deck", (0.48 * c, 0.48 * s, 1.68), (0.27 * c, 0.27 * s, 2.22), 0.06, 0.065)

    # Thick curved vertical steel conduit climbing SW flank right up to coil shoulder (matches sprite!).
    curved_pipe(p, "collar", _smooth_curve([
        (-0.84, -0.84, 0.16), (-0.70, -0.70, 0.58), (-0.54, -0.54, 1.38),
        (-0.42, -0.42, 1.72), (-0.28, -0.28, 1.82)
    ], steps=3), 0.072, n=6, bend_r=0.10, bend_steps=2, flange_mat="iron")
    p.ring("gunmetal", (-0.56, -0.56, 1.16), (-0.56, -0.56, 1.28), 0.105, 0.06, 8)

    # Iconic small olive-green horizontal capacitor drum on SE flank of pedestal!
    p.box("deck", (0.58, -0.54, 0.90), (0.28, 0.28, 0.34), rot=(0, 0, -pi * 0.25))
    p.cyl("rustic_olive", (0.64, -0.60, 0.92), (0.82, -0.78, 0.92), 0.145, 10)
    p.ring("rustic_steel", (0.76, -0.72, 0.92), (0.80, -0.76, 0.92), 0.16, 0.135, 10)

    # --- Asymmetric Equipment Bays Around the Ring (matching ref-3q/north/east/south/west!) ---

    # East / NE (+1.32, +0.76): iconic boxy pale weathered steel-grey transformer cabinet.
    cab_c = (1.36, 0.72, 0.90)
    cab_r = (0.0, 0.0, -0.35)
    _angled_box(p, "rustic_steel", cab_c, (0.80, 1.00, 1.50), rot=cab_r, bevel=0.10)
    _angled_box(p, "collar", (1.34, 0.70, 1.60), (0.72, 0.90, 0.14), rot=cab_r, bevel=0.04)
    # Slats on the transformer roof, terminal box and its ribbed cable duct.
    _local_box(p, "rubber", cab_c, cab_r, (0, 0, 0.77), (0.42, 0.67, 0.038))
    for x in range(-2, 3):
        _local_box(p, "iron", cab_c, cab_r, (0.079*x, 0, 0.797), (0.041, 0.64, 0.025))
    _local_box(p, "deck", cab_c, cab_r, (0, -0.514, 0.33), (0.64, 0.13, 0.49), bevel=0.04)
    for x in (-0.225, 0.225):
        for z in (0.19, 0.48):
            _local_cyl(p, "iron", cab_c, cab_r, (x, -0.57, z), (x, -0.61, z), 0.045, 6)
    for z in (0.49, 0.61, 0.73, 0.85):
        _local_box(p, "charcoal", cab_c, cab_r, (0, -0.52, z - 0.90), (0.68, 0.18, 0.076))
    # Recessed lower cooling grate with copper coil sliver inside + front louvers.
    _angled_box(p, "charcoal", (1.62, 0.48, 0.86), (0.14, 0.48, 0.56), rot=cab_r)
    _angled_box(p, "rustic_copper", (1.64, 0.48, 0.86), (0.08, 0.36, 0.40), rot=cab_r)
    _angled_box(p, "grille", (1.70, 0.46, 0.86), (0.05, 0.44, 0.50), rot=cab_r)
    # Vertical cylindrical stack/conduit on outer edge of cabinet.
    p.cyl("collar", (1.76, 0.98, 0.22), (1.76, 0.98, 1.32), 0.095, 8)
    p.cyl("rustic_steel", (1.76, 0.98, 1.32), (1.76, 0.98, 1.48), 0.072, 8)
    # Slatted rectangular cable duct bridging cabinet into tower drum.
    p.beam("collar", (1.06, 0.58, 0.60), (0.62, 0.36, 0.64), 0.40, 0.26)
    p.beam("grille", (1.02, 0.56, 0.74), (0.66, 0.38, 0.76), 0.28, 0.04)

    # NW (-1.22, +1.12): curved rectangular dark tray holding twin round capacitor drums + copper straps.
    tray_c = (-1.24, 1.12, 0.24)
    tray_r = (0.0, 0.0, pi * 0.24)
    _angled_box(p, "iron", tray_c, (1.28, 0.76, 0.36), rot=tray_r, bevel=0.07)
    _angled_box(p, "gunmetal", (-1.24, 1.12, 0.42), (1.16, 0.66, 0.10), rot=tray_r, bevel=0.04)
    for off in (-0.28, 0.28):
        cx = -1.24 + off * cos(pi * 0.24)
        cy = 1.12 + off * sin(pi * 0.24)
        p.cyl("charcoal", (cx, cy, 0.42), (cx, cy, 0.88), 0.285, 12)
        p.ring("rustic_steel", (cx, cy, 0.80), (cx, cy, 0.90), 0.305, 0.22, 12)
        p.cyl("deck", (cx, cy, 0.84), (cx, cy, 0.91), 0.22, 10)
        p.ring("iron", (cx, cy, 0.875), (cx, cy, 0.96), 0.158, 0.105, 10)
    p.pipe("rubber", [(-1.82, 0.77, 0.46), (-1.86, 0.92, 0.91), (-1.07, 1.72, 0.96),
                      (-0.69, 1.61, 0.84), (-0.75, 1.44, 0.48)], 0.058, n=6)
    # Twin copper bus straps clamping across both drums.
    p.beam("rustic_copper", (-1.54, 0.86, 0.94), (-0.96, 1.38, 0.94), 0.072, 0.036)
    p.beam("rustic_copper", (-1.42, 0.78, 0.94), (-0.86, 1.28, 0.94), 0.062, 0.032)
    # Horizontal steel cylinder with copper-wound coil end right SW of NW tray.
    p.cyl("rustic_steel", (-1.58, 0.42, 0.46), (-1.18, 0.20, 0.46), 0.20, 10)
    p.cyl("rustic_copper", (-1.72, 0.50, 0.46), (-1.56, 0.41, 0.46), 0.18, 10)
    p.ring("rustic_enamel", (-1.62, 0.44, 0.46), (-1.58, 0.42, 0.46), 0.215, 0.16, 10)
    corrugated_hose(p, "rustic_yellow", _smooth_curve([
        (-1.16, 0.20, 0.46), (-0.92, 0.12, 0.34), (-0.66, 0.10, 0.46)
    ], steps=3), 0.062, segs=6, ring_step=0.14, rib_mat="iron")

    # SE (+1.48, -1.65): low riveted steel dome pod with radial circular vent on top.
    dx_p, dy_p = 1.48, -1.65
    p.cyl("iron", (dx_p, dy_p, 0.10), (dx_p, dy_p, 0.24), 0.48, 14)
    dome(p, "collar", (dx_p, dy_p, 0.24), 0.46, 0.36, segs=14, rings=3)
    p.ring("deck", (dx_p, dy_p, 0.56), (dx_p, dy_p, 0.62), 0.20, 0.14, 10)
    p.cyl("grille", (dx_p, dy_p, 0.56), (dx_p, dy_p, 0.61), 0.14, 10)
    _angled_box(p, "rustic_steel", (dx_p + 0.34, dy_p - 0.24, 0.34), (0.08, 0.24, 0.18), rot=(0, 0, -0.62))
    corrugated_hose(p, "rustic_yellow", _smooth_curve([
        (1.28, -1.45, 0.32), (0.72, -0.68, 0.28), (0.56, -0.50, 0.40)
    ], steps=3), 0.066, segs=6, ring_step=0.14, rib_mat="iron")

    # SW (-1.08, -1.32): stepped armored junction box + curved heavy dark steel pipe into base.
    _angled_box(p, "iron", (-1.52, -1.58, 0.22), (0.72, 0.62, 0.32), rot=(0, 0, -0.68), bevel=0.025)
    _angled_box(p, "collar", (-1.54, -1.60, 0.48), (0.54, 0.48, 0.24), rot=(0, 0, -0.68), bevel=0.025)
    curved_pipe(p, "gunmetal", _smooth_curve([
        (-1.39, -1.64, 0.42), (-0.78, -1.89, 0.24), (-0.28, -1.24, 0.26), (-0.18, -0.84, 0.46)
    ], steps=3), 0.102, n=6, bend_r=0.10, bend_steps=2, flange_mat="rustic_steel")

    for x, y in ((-1.52, -1.58), (dx_p, dy_p)):
        p.beam("charcoal", (x*0.72, y*0.72, 0.14), (x, y, 0.14), 0.36, 0.17)
    for k in range(6):
        a = k*pi/3
        p.beam("iron", (dx_p, dy_p, 0.618),
               (dx_p + 0.15*cos(a), dy_p + 0.15*sin(a), 0.618), 0.023)
    for side in (-1, 1):
        p.pipe("rubber", [(1.04, -0.46 + side*0.18, 0.20), (1.42, -0.65, 0.38),
                          (1.67, -1.13, 0.39), (1.49, -1.54, 0.35)], 0.041, n=6)
    # Front-south slanted vent grating plate.
    _angled_box(p, "grille", (0.58, -1.95, 0.16), (0.44, 0.30, 0.06), rot=(0.24, 0, -0.18))
    # Subtle thin red, green, and blue control wires hugging base ring & lower pylon.
    for mat, pts in (
        ("rustic_red", _smooth_curve([(-1.74, -0.48, 0.20), (-1.42, -0.92, 0.22), (-0.98, -0.82, 0.24), (-0.64, -0.44, 0.72)], steps=3)),
        ("rustic_olive", _smooth_curve([(-1.70, -0.38, 0.22), (-1.38, -0.84, 0.24), (-0.92, -0.74, 0.26), (-0.58, -0.38, 0.76)], steps=3)),
        ("rustic_blue", _smooth_curve([(0.44, -0.78, 0.88), (0.64, -0.58, 1.18), (0.52, -0.38, 1.54), (0.28, -0.26, 1.72)], steps=3)),
        ("rustic_red", _smooth_curve([(1.12, -0.68, 0.22), (0.98, 0.12, 0.22), (0.86, 0.62, 0.56)], steps=3)),
        ("rustic_olive", _smooth_curve([(1.06, -0.62, 0.24), (0.92, 0.18, 0.24), (0.80, 0.68, 0.60)], steps=3)),
        ("rustic_olive", _smooth_curve([(-0.48, -0.66, 0.42), (-0.36, -0.62, 0.96), (-0.28, -0.44, 1.48)], steps=3)),
        ("rustic_red", _smooth_curve([(-0.42, -0.70, 0.40), (-0.30, -0.66, 0.94), (-0.22, -0.48, 1.46)], steps=3)),
    ):
        p.pipe(mat, pts, 0.020, n=4)


def _tesla_head(p):
    # Revolving slender neck collar anchored cleanly at TESLA_PIVOT z = 2.30.
    p.cyl("gunmetal", (0.0, 0.0, 2.26), (0.0, 0.0, 3.40), 0.225, 12)
    _oct_ring(p, "collar", 2.48, 2.58, 0.265, 0.20, n=12)
    _oct_ring(p, "iron", 3.29, 3.40, 0.28, 0.20, n=12)

    # Compact spherical riveted pale steel-grey emitter head (z = 3.320 -> 4.480, r ~ 0.58).
    hc = (0.0, 0.02, 3.900)
    _ellipsoid(p, "rustic_enamel", hc, 0.58, 0.60, 0.58, segs=18, rings=8)
    # Meridian riveted steel seam straps curving over top & sides of head.
    for rot_z in (-0.48, 0.0, 0.48):
        pts = []
        for k in range(9):
            ang = -0.35 + k * 0.28
            rx_xy = 0.595 * cos(ang)
            zz = hc[2] + 0.595 * sin(ang)
            pts.append((rx_xy * sin(rot_z), hc[1] - rx_xy * cos(rot_z), zz))
        p.pipe("collar", pts, 0.030, n=4)
        for k in (1, 3, 5, 7):
            q = pts[k]
            p.cyl("iron", q, add(q, mul(unit(sub(q, hc)), 0.032)), 0.021, 4)

    # Horizontal equatorial collar band & recessed dark side ear caps.
    p.ring("deck", (0.0, hc[1] - 0.03, hc[2] - 0.045), (0.0, hc[1] - 0.03, hc[2] + 0.045), 0.608, 0.55, 18)
    for side in (-1, 1):
        p.cyl("collar", (side * 0.54, hc[1], hc[2]), (side * 0.63, hc[1], hc[2]), 0.19, 10)
        p.cyl("gunmetal", (side * 0.61, hc[1], hc[2]), (side * 0.68, hc[1], hc[2]), 0.13, 8)
        # Iconic sharp lateral discharge prongs arching slightly outward/forward!
        p.cyl("deck", (side * 0.63, hc[1] + 0.02, hc[2] + 0.05),
              (side * 0.78, hc[1] + 0.10, hc[2] + 0.08), 0.034, 5, r2=0.008)
        # Lower angled ceramic/copper probe electrode hanging slightly downward/forward.
        p.cyl("iron", (side * 0.44, hc[1] - 0.04, hc[2] - 0.28),
              (side * 0.56, hc[1] + 0.12, hc[2] - 0.46), 0.052, 6)
        p.cyl("rustic_enamel", (side * 0.53, hc[1] + 0.08, hc[2] - 0.42),
              (side * 0.62, hc[1] + 0.18, hc[2] - 0.54), 0.062, 6)
        p.cyl("rustic_copper", (side * 0.62, hc[1] + 0.18, hc[2] - 0.54),
              (side * 0.69, hc[1] + 0.26, hc[2] - 0.63), 0.034, 6)
        p.cyl("arc", (side * 0.69, hc[1] + 0.26, hc[2] - 0.63),
              (side * 0.74, hc[1] + 0.31, hc[2] - 0.68), 0.030, 6, r2=0.012)

    # Small roof fittings on the riveted shell, clear of the discharge axis.
    for x in (-0.175, 0.175):
        p.cyl("deck", (x, -0.06, 4.410), (x, -0.06, 4.480), 0.041, 6)
        p.pipe("rustic_blue", [(x, -0.06, 4.480), (x, 0.15, 4.480),
                (x*1.95, 0.33, 4.290), (x*2.55, 0.25, 4.120)], 0.021, n=5)

    # Front (+Y north) circular recessed emitter aperture bezel & subtle arc ring.
    p.cyl("deck", (0.0, 0.44, 3.900), (0.0, 0.66, 3.900), 0.33, 14)
    p.ring("rustic_steel", (0.0, 0.62, 3.900), (0.0, 0.71, 3.900), 0.295, 0.20, 14)
    p.ring("iron", (0.0, 0.68, 3.900), (0.0, 0.74, 3.900), 0.22, 0.145, 12)
    p.cyl("charcoal", (0.0, 0.52, 3.900), (0.0, 0.67, 3.900), 0.145, 10)
    # Restrained crisp cyan-arc inner emitter core ring recessed deep inside bezel.
    p.ring("arc", (0.0, 0.65, 3.900), (0.0, 0.69, 3.900), 0.125, 0.088, 10)
    p.cyl("charcoal", (0.0, 0.64, 3.900), (0.0, 0.69, 3.900), 0.084, 8)
    # Tiny forward discharge prongs framing aperture edge.
    for side in (-1, 1):
        p.cyl("rustic_steel", (side * 0.273, 0.55, 4.040), (side * 0.342, 0.72, 4.060), 0.020, 5, r2=0.005)

    # Six glands seal the rear cable entries in the shell.
    for x in (-0.24, -0.144, -0.048, 0.048, 0.144, 0.24):
        y = -sqrt(0.58**2 - x**2)
        p.cyl("gunmetal", (x, y+0.066, 3.910), (x, y-0.041, 3.910), 0.064, 8)
    # SIGNATURE 6-cable dark charcoal/rubber braided bundle looping boldly out the REAR (-Y south)!
    for i, x_off in enumerate((-0.24, -0.144, -0.048, 0.048, 0.144, 0.24)):
        out_y = -0.94 - (0.09 if abs(i - 2.5) < 1.2 else 0.0)
        z_top = 3.960 + (0.05 if abs(i - 2.5) < 1.2 else -0.05)
        pts = _smooth_curve([
            (x_off * 0.88, -0.40, z_top),
            (x_off * 1.15, out_y, 3.860),
            (x_off * 1.18, out_y - 0.06, 3.400),
            (x_off * 0.85, -0.50, 3.120),
            (x_off * 0.54, -0.18, 3.080),
        ], steps=4)
        p.pipe("rubber", pts, 0.052, n=6)
    # Bolted steel clamp collar cinching the rear cable bundle.
    _angled_box(p, "collar", (0.0, -0.966, 3.320), (0.68, 0.30, 0.11), rot=(0.45, 0, 0), bevel=0.018)
    # Thin blue dangling jumper wire accent on left rear of head (tiny real-sprite detail!).
    p.pipe("rustic_blue", _smooth_curve([
        (-0.36, -0.22, 3.880), (-0.48, -0.28, 3.600), (-0.42, -0.14, 3.480)
    ], steps=3), 0.015, n=4)


def build_tesla_turret():
    m = Model("tesla-turret")
    _tesla_base(m.body)
    head = m.part("anim_turret_head", pivot=TESLA_PIVOT, axis=Z, motion=None)
    _tesla_head(head)
    return m


# ---------------------------------------------------------------------------
# 3. Railgun Turret (3x5, overhang 0.7, centre 0.35, pivot (0, -0.10, 0.85))
# Swatches (<=16):
#   steel, collar, gunmetal, deck, iron, charcoal, chrome,
#   tarnish, rust, copper, brass, ochre, hot, fulgora_blue, cyan, grille
# ---------------------------------------------------------------------------

def _railgun_base(p):
    # Heavy weathered dark steel/iron sled base (X in [-1.42, 1.42], Y in [-2.35, 1.85]).
    p.box("iron", (0, -0.25, 0.05), (2.72, 4, 0.10), bevel=0.02)
    p.box("iron", (0, 0.54, 0.18), (2.72, 2.42, 0.20), bevel=0.02)
    # Lower side skids & bolted tie-down shoes sitting flush on z = 0.
    for sx in (-1.22, 1.22):
        p.box("charcoal", (sx, -0.25, 0.075), (0.40, 4.16, 0.15), bevel=0.02)
        for sy in (-1.85, -0.75, 0.35, 1.45):
            p.box("gunmetal", (sx + (0.18 if sx > 0 else -0.18), sy, 0.095), (0.10, 0.22, 0.13))
            p.cyl("rustic_steel", (sx, sy, 0.14), (sx, sy, 0.18), 0.038, 5)

    # Central sunken U/cradle bay floor (y = -0.60 -> 1.58) with rusted warm dark plate & ochre cables.
    p.box("charcoal", (0.0, 0.49, 0.30), (1.92, 2.18, 0.12))
    p.box("rust_smooth", (0.0, 0.42, 0.34), (1.44, 1.86, 0.06))
    for bx in (-0.40, 0.40):
        p.box("rustic_copper", (bx, 0.445, 0.37), (0.14, 2.01, 0.055))
        for by in (-0.38, 0.22, 0.82, 1.26):
            p.box("rustic_brass", (bx, by, 0.395), (0.18, 0.08, 0.045))
    # Tangled inner ochre power cables nestled inside sunken bay (visible in ref-east/west!).
    for k in range(3):
        ox = -0.18 + k * 0.18
        p.pipe("rustic_yellow", _smooth_curve([
            (ox, -0.45, 0.40), (ox + 0.14, -0.24, 0.40), (ox - 0.10, 0.32, 0.40), (ox + 0.08, 0.92, 0.42)
        ], steps=3), 0.026, n=4)

    # North (+Y) iconic sloped vertical-ribbed armored recoil spade / glacis shield!
    p.box("iron", (0.0, 1.56, 0.42), (2.68, 0.44, 0.56), bevel=0.03)
    _angled_box(p, "iron", (0.0, 1.72, 0.58), (2.70, 0.24, 0.68), rot=(-0.44, 0, 0), bevel=0.025)
    # 9 prominent vertical serrated armor ribs along outer glacis face (matches ref-west/south!).
    for gx in (-1.16, -0.87, -0.58, -0.29, 0.0, 0.29, 0.58, 0.87, 1.16):
        _angled_box(p, "rustic_steel", (gx, 1.79, 0.58), (0.10, 0.18, 0.66), rot=(-0.44, 0, 0))
    # Inner steel reinforcing gussets behind spade.
    for gx in (-0.98, -0.48, 0.0, 0.48, 0.98):
        p.box("iron", (gx, 1.40, 0.56), (0.12, 0.32, 0.46))
    # Crisp bolted rivets along top crest of front glacis.
    for rx in (-1.12, -0.75, -0.38, 0.0, 0.38, 0.75, 1.12):
        p.cyl("rustic_chrome", (rx, 1.62, 0.86), (rx, 1.62, 0.90), 0.026, 6)

    # East & West armored side cheek walls with notched vertical ribs & curved steel rollbars.
    for side in (-1, 1):
        wx = side * 1.12
        p.box("charcoal", (wx, 0.34, 0.52), (0.48, 2.38, 0.50), bevel=0.025)
        for ry in (-0.52, -0.02, 0.48, 0.98):
            p.box("collar", (side * 1.32, ry, 0.52), (0.14, 0.22, 0.52))
            p.box("deck", (side * 0.86, ry, 0.54), (0.12, 0.18, 0.42))
        p.box("grille", (side * 1.37, 0.22, 0.40), (0.05, 1.24, 0.22))
        # Bent tubular steel grab-handle / guard bar arching along top of bay cheek (iconic sprite detail!).
        curved_pipe(p, "rustic_steel", _smooth_curve([
            (side * 0.94, 0.04, 0.76), (side * 0.94, 0.04, 0.94),
            (side * 0.94, 0.68, 0.94), (side * 0.94, 0.68, 0.76)
        ], steps=3), 0.032, n=5, bend_r=0.08, bend_steps=2, flanges=False)

    # Twin horizontal weathered cylindrical side tanks on outer flanks (clear of barrel).
    for side in (-1, 1):
        tx = side * 1.16
        p.cyl("iron", (tx, 0.28, 0.74), (tx, 1.24, 0.74), 0.22, 10)
        _hemi_dome_axis(p, "iron", (tx, 1.24, 0.74), (0.0, 1.0, 0.0), 0.22, 0.14, segs=10, rings=2)
        _hemi_dome_axis(p, "iron", (tx, 0.28, 0.74), (0.0, -1.0, 0.0), 0.22, 0.14, segs=10, rings=2)
        for sy in (0.46, 1.06):
            p.ring("iron", (tx, sy - 0.035, 0.74), (tx, sy + 0.035, 0.74), 0.238, 0.208, 10)
        curved_pipe(p, "rustic_steel", _smooth_curve([
            (tx, 1.36, 0.74), (side * 1.06, 1.54, 0.68), (side * 0.88, 1.52, 0.44)
        ], steps=3), 0.042, n=5, bend_r=0.06, bend_steps=1, flange_mat="iron")

    # Fixed U-shaped conduit over the front of the cradle. The recoiling
    # rails pass through it and pitch back towards the open well.
    p.pipe("iron", [(-0.91, 1.64, 0.77), (-0.91, 1.72, 1.16), (-0.77, 1.81, 1.21),
                    (0.77, 1.81, 1.21), (0.91, 1.72, 1.16), (0.91, 1.64, 0.77)], 0.038, n=8)
    for side in (-1, 1):
        p.cyl("gunmetal", (side*0.91, 1.65, 0.81), (side*0.91, 1.68, 0.98), 0.064, 8)
        p.cyl("iron", (side*1.16, 0.83, 0.93), (side*1.16, 0.83, 1.01), 0.102, 10)
        p.cyl("charcoal", (side*1.16, 0.83, 1.01), (side*1.16, 0.83, 1.025), 0.06, 6)
    # Central heavy slewing ring pedestal centred at RAILGUN_PIVOT (0, -0.10, 0.85).
    px, py, _ = RAILGUN_PIVOT
    # The pitch pin bears on the low turntable. A tall vertical drum here
    # would pass through the rear cowl as the gun folds up one radian.
    p.cyl("iron", (px, py, 0.28), (px, py, 0.568), 0.521, 16)
    _oct_ring_at(p, "collar", px, py, 0.365, 0.489, 0.584, 0.50, n=16)
    _bolt_circle_at(p, "rustic_chrome", px, py, 0.544, 0.485, 0.518, 12, bolt_r=0.020)

    # Rear (-Y) twin prominent armored ammo/power bunkers (y = -2.35 -> -0.78).
    # Leave a channel under the breech. It sweeps down between the
    # bunkers when stowed and slides 0.35 tile back on firing.
    for side in (-1, 1):
        p.box("charcoal", (side*1.081, -1.56, 0.46), (0.524, 1.58, 0.76), bevel=0.04)
    p.box("iron", (0, -2.11, 0.46), (2.62, 0.48, 0.76), bevel=0.04)
    # Deep open loading chute, with raised cheek plates and a cut-back lip.
    p.box("charcoal", (-0.97, -1.75, 0.88), (0.68, 1.13, 0.25), bevel=0.04)
    p.box("black", (-0.97, -1.72, 1.02), (0.51, 0.94, 0.06))
    for x in (-1.29, -0.728):
        p.prism("iron", [(x, -2.21, 0.93), (x, -1.31, 0.93), (x, -1.31, 1.5),
                           (x, -1.44, 1.50), (x, -2.01, 1.25), (x, -2.21, 1.25)], (0.092, 0, 0))
    for x in (-1.11, 0.70):
        p.cyl("iron", (x, -2.18, 0.05), (x, -2.18, 0.98), 0.306, 12)
        p.cyl("charcoal", (x, -2.18, 0.95), (x, -2.18, 1.17), 0.216, 10)
    # Rear center dark blue armored access hatch plate + brass dial + dark side grill.
    p.box("grille", (0.58, -2.36, 0.54), (0.88, 0.06, 0.42))
    p.box("fulgora_blue", (-0.28, -2.36, 0.54), (0.62, 0.08, 0.44))
    p.box("rustic_steel", (-0.28, -2.41, 0.56), (0.34, 0.04, 0.22))
    # Brass circular pressure gauge / hatch wheel above blue plate.
    p.cyl("rustic_brass", (-0.28, -2.26, 0.92), (-0.28, -2.40, 0.92), 0.11, 10)
    p.cyl("iron", (-0.28, -2.38, 0.92), (-0.28, -2.42, 0.92), 0.06, 8)
    # The level glass sits outside the casing, between the two guard rails.
    p.box("charcoal", (0.72, -2.32, 1.16), (0.32, 0.27, 0.54), bevel=0.045)
    p.cyl("cyan", (0.72, -2.455, 1.05), (0.72, -2.455, 1.326), 0.048, 8)
    for x in (0.62, 0.82):
        p.cyl("iron", (x, -2.45, 1.02), (x, -2.45, 1.35), 0.032, 6)
    # Rear-right (+X) taller stepped cable manifold tower & bolted junction box (matches ref-east!).
    p.box("charcoal", (1.084, -1.52, 0.86), (0.494, 0.98, 0.36), bevel=0.04)
    p.box("iron", (1.10, -1.42, 1.08), (0.48, 0.56, 0.54), bevel=0.04)
    p.box("iron", (1.22, -1.28, 0.72), (0.44, 0.64, 0.52), bevel=0.025)
    # Iconic bolted steel cable clamp block protruding cleanly on right flank.
    p.box("rustic_steel", (1.46, -0.88, 0.48), (0.20, 0.26, 0.34), bevel=0.02)

    # Dense iconic bundle of 7 bold curved ochre/yellow cables tucked cleanly along right (+X) flank!
    for k in range(7):
        oy = -1.79 + k * 0.083
        oz = 0.905 + k*0.049
        p.pipe("rustic_yellow", _smooth_curve([
            (1.24, oy, oz),
            (1.49, oy + 0.06, oz - 0.13),
            (1.56, oy + 0.26, 0.67),
            (1.48, -0.78 + k * 0.045, 0.57),
            (0.98, -0.76 + k * 0.045, 0.36),
        ], steps=2), 0.032, n=5)
    # 5 neat ochre feeder cables arching across top rear deck toward central pivot.
    for k in range(5):
        ox = 0.846 + k * 0.062
        p.pipe("rustic_yellow", _smooth_curve([
            (1.195, -1.42-ox*0.32, 1.21), (ox, -1.42-ox*0.32, 1.22), (ox, -1.24, 1.23), (ox*1.07, -0.65, 0.75)
        ], steps=2), 0.026, n=5)

    # Thick dark indigo-blue corrugated cryo hose curving on rear-left (SW) flank.
    corrugated_hose(p, "fulgora_blue", _smooth_curve([
        (-1.1, -2.18, 1.10), (-1.29, -2.00, 1.29), (-1.30, -1.55, 1.34), (-1.11, -1.26, 1.24)
    ], steps=4), 0.088, segs=6, ring_step=0.14, rib_mat="iron")


def _railgun_head(p):
    # Exact pivot (0.0, -0.10, 0.85). Built HORIZONTAL (0 deg) along +Y north.
    px, py, _ = RAILGUN_PIVOT

    # Horizontal trunnion concentric with the pitch axis, on the slewing plate.
    p.cyl("iron", (-0.586, py, 0.85), (0.586, py, 0.85), 0.28, 16)
    for side in (-1, 1):
        p.cyl("collar", (side*0.584, py, 0.85), (side*0.653, py, 0.85), 0.216, 12)
        p.cyl("rustic_steel", (side*0.651, py, 0.85), (side*0.70, py, 0.85), 0.114, 8)
    p.box("gunmetal", (0.0, py, 1.24), (1.30, 0.88, 0.38), bevel=0.025)
    for side in (-1, 1):
        p.box("collar", (side * 0.58, py, 1.36), (0.24, 0.70, 0.56), bevel=0.02)
        p.cyl("rustic_chrome", (side * 0.68, py, 1.44), (side * 0.78, py, 1.44), 0.135, 10)
        p.ring("iron", (side * 0.66, py, 1.44), (side * 0.72, py, 1.44), 0.185, 0.13, 10)
        # Dual articulated hydraulic elevation struts reaching forward under the rails.
        p.cyl("iron", (side * 0.54, py + 0.12, 1.12), (side * 0.50, py + 0.76, 1.24), 0.080, 6)
        p.cyl("rustic_chrome", (side * 0.50, py + 0.76, 1.24), (side * 0.46, py + 1.22, 1.34), 0.050, 6)
        p.cyl("rustic_steel", (side * 0.46, py + 1.22, 1.26), (side * 0.46, py + 1.22, 1.40), 0.066, 6)

    # Sculpted faceted armored breech cowl / carapace (y = -1.14 -> -0.04).
    p.box("iron", (0.0, -0.60, 1.54), (1.06, 1.06, 0.60), bevel=0.07)
    _angled_box(p, "rustic_steel", (0.0, -0.46, 1.86), (0.68, 0.86, 0.22), rot=(-0.22, 0, 0), bevel=0.045)
    _angled_box(p, "collar", (0.0, -1.04, 1.62), (0.76, 0.24, 0.50), rot=(0.34, 0, 0), bevel=0.03)
    p.box("iron", (0.0, -1.14, 1.44), (0.86, 0.14, 0.36))
    # Rear breech ammo/cryo cylinder on +X side & dark blue trim plate on -X side.
    p.cyl("collar", (0.60, -0.64, 1.48), (0.60, -0.64, 1.86), 0.15, 10)
    p.ring("iron", (0.60, -0.64, 1.76), (0.60, -0.64, 1.82), 0.17, 0.14, 10)
    p.cyl("rustic_copper", (0.60, -0.64, 1.46), (0.60, -0.64, 1.52), 0.165, 10)
    p.box("fulgora_blue", (-0.56, -0.64, 1.52), (0.07, 0.42, 0.30))

    # Compact forward targeting optic pod on breech brow with tiny cyan lens dot.
    p.box("collar", (0.0, 0.06, 1.86), (0.28, 0.36, 0.24), bevel=0.02)
    p.cyl("iron", (0.0, 0.20, 1.86), (0.0, 0.29, 1.86), 0.068, 8)
    p.cyl("cyan", (0.0, 0.27, 1.86), (0.0, 0.30, 1.86), 0.042, 8)

    # Signature triple curved steel hydraulic/cryo manifold pipes sweeping per side into rail flanks.
    for side in (-1, 1):
        for k, (dz, dy) in enumerate(((0.0, 0.0), (0.11, 0.14), (0.22, 0.28))):
            curved_pipe(p, "rustic_steel" if k != 1 else "collar", _smooth_curve([
                (side * 0.54, -0.22 + dy * 0.3, 1.50 + dz * 0.5),
                (side * 0.78, 0.08 + dy * 0.5, 1.48 + dz * 0.4),
                (side * 0.68, 0.48 + dy * 0.7, 1.44 + dz * 0.2),
                (side * 0.50, 0.66 + dy * 0.7, 1.46),
            ], steps=3), 0.036, n=5, bend_r=0.07, bend_steps=2, flange_mat="iron")

    # Long, heavy weathered dark-steel twin-rail electromagnetic barrel (+Y: -0.04 -> 2.86).
    # Deep dark recessed central accelerator slot (NO giant glowing white-blue neon bar!).
    p.box("charcoal", (0.0, 1.24, 1.34), (0.68, 2.66, 0.14))
    p.box("charcoal", (0.0, 1.24, 1.50), (0.20, 2.62, 0.22))
    for side in (-1, 1):
        rx = side * 0.245
        p.box("gunmetal", (rx, 1.24, 1.55), (0.34, 2.68, 0.42), bevel=0.025)
        p.box("rustic_steel", (rx, 1.24, 1.755), (0.28, 2.62, 0.05))
        # Dark recessed inner wall + gleaming copper/iron electromagnetic rail busbar inside slot!
        p.box("iron", (side * 0.125, 1.24, 1.54), (0.05, 2.62, 0.32))
        p.box("rustic_copper", (side * 0.105, 1.24, 1.52), (0.028, 2.54, 0.11))
        p.box("iron", (side * 0.40, 1.24, 1.37), (0.07, 2.48, 0.10))

        # 9 crisp evenly spaced notched cooling slots along upper flank of each rail!
        for k in range(9):
            fy = 0.24 + k * 0.25
            p.box("collar", (side * 0.415, fy, 1.59), (0.11, 0.13, 0.38))
            p.box("iron", (rx + side * 0.10, fy, 1.77), (0.18, 0.095, 0.06))
            if k < 8:
                p.box("charcoal", (side * 0.407, fy + 0.127, 1.60), (0.07, 0.11, 0.32))

        # 5 compact side capacitor charge-cell housings tucked underneath rail flank + subtle hot amber glow!
        for k in range(5):
            cy = 0.72 + k * 0.32
            p.box("rustic_brass", (side * 0.465, cy, 1.37), (0.14, 0.20, 0.16))
            p.box("hot", (side * 0.531, cy, 1.38), (0.028, 0.11, 0.062))
            if k < 4:
                p.cyl("rustic_yellow", (side * 0.465, cy + 0.07, 1.30),
                      (side * 0.465, cy + 0.25, 1.30), 0.022, 5)

    # Dark internal rail cross-ties deep inside central slot (matches ref-north/east/west!).
    for ny in (0.58, 1.18, 1.78, 2.38):
        p.box("iron", (0.0, ny, 1.40), (0.28, 0.10, 0.08))

    # Heavy bolted stepped armored muzzle brake block at north tip (y = 2.48 -> 2.94).
    for side in (-1, 1):
        p.box("collar", (side * 0.24, 2.68, 1.56), (0.40, 0.46, 0.52), bevel=0.03)
        p.box("gunmetal", (side * 0.25, 2.90, 1.56), (0.32, 0.08, 0.40))
        p.box("iron", (side * 0.24, 2.62, 1.24), (0.26, 0.36, 0.16))
    # Dark recessed central muzzle bore surround.
    p.ring("gunmetal", (0, 2.88, 1.55), (0, 3.035, 1.55), 0.205, 0.143, 14)
    p.cyl("black", (0, 2.91, 1.55), (0, 2.957, 1.55), 0.144, 14)
    p.box("rustic_steel", (0.0, 2.66, 1.80), (0.78, 0.40, 0.10), bevel=0.015)
    p.box("iron", (0.0, 2.62, 1.29), (0.88, 0.40, 0.12))
    # Bolted side rivets on muzzle brake cheeks.
    for side in (-1, 1):
        for ry in (2.56, 2.78):
            for rz in (1.42, 1.68):
                p.cyl("rustic_chrome", (side * 0.435, ry, rz), (side * 0.465, ry, rz), 0.022, 5)


def build_railgun_turret():
    m = Model("railgun-turret")
    _railgun_base(m.body)
    head = m.part("anim_turret_head", pivot=RAILGUN_PIVOT, axis=Z, motion=None)
    _railgun_head(head)
    return m


# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------

def validate():
    """Build all three Space Age turrets and verify geometry, pivots, and budgets."""
    specs = (
        ("rocket-turret", build_rocket_turret, ROCKET_PIVOT, (3.0, 3.0), 0.03, 0.15, 10000),
        ("tesla-turret", build_tesla_turret, TESLA_PIVOT, (4.0, 4.0), 0.50, 0.15, 10000),
        ("railgun-turret", build_railgun_turret, RAILGUN_PIVOT, (3.0, 5.0), 0.70, 0.35, 10000),
    )
    report = {}
    for name, fn, pivot, (sw, sd), overhang, centre_tol, budget in specs:
        model = fn()
        assert model.name == name, f"Expected model name {name}, got {model.name}"
        parts_by_name = {p.name: p for p in model.parts}
        assert "body" in parts_by_name, f"{name}: missing body part"
        assert "anim_turret_head" in parts_by_name, f"{name}: missing anim_turret_head part"
        head = parts_by_name["anim_turret_head"]
        assert head.motion is None, f"{name}: anim_turret_head must have motion=None"
        assert head.pivot == pivot, f"{name}: pivot {head.pivot} != expected {pivot}"

        if name == "rocket-turret":
            # The client lowers the yoke by one fifth of the moving height.
            heights = [pos[1] + pivot[2] for verts, _ in head.groups.values() for pos, _, _ in verts]
            bottom = min(heights)
            assert bottom <= 0.58 and bottom - 0.20*(max(heights) - bottom) >= 0, "rocket yoke travel"
        lo, hi, tris = _model_bounds(model)
        w, d, h = hi[0] - lo[0], hi[2] - lo[2], hi[1] - lo[1]
        cx, cz = (hi[0] + lo[0]) * 0.5, (hi[2] + lo[2]) * 0.5

        assert abs(lo[1]) <= 0.02, f"{name}: lowest point y={lo[1]:.4f} not on ground"
        assert w <= sw + overhang and d <= sd + overhang, (
            f"{name}: footprint {w:.2f}x{d:.2f} exceeds {sw}+{overhang} x {sd}+{overhang}"
        )
        assert w >= sw * 0.6 and d >= sd * 0.6, (
            f"{name}: footprint {w:.2f}x{d:.2f} too small for {sw}x{sd}"
        )
        assert abs(cx) <= centre_tol * sw and abs(cz) <= centre_tol * sd, (
            f"{name}: centre ({cx:.3f}, {cz:.3f}) out of tolerance"
        )
        assert tris <= budget, f"{name}: {tris} tris exceeds budget {budget}"

        # Assert north-facing turret front reaches further along -Z (Godot north = +Y Blender).
        head_lo_z = min(v[0][2] - head.pivot[1] for verts, _ in head.groups.values() for v in verts)
        head_hi_z = max(v[0][2] - head.pivot[1] for verts, _ in head.groups.values() for v in verts)
        assert abs(head_lo_z) > abs(head_hi_z) * 0.9 or name == "tesla-turret", (
            f"{name}: head does not appear oriented north (-Z)"
        )

        import finish
        used_swatches = {
            int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1])
            for part in model.parts
            for verts, _ in part.groups.values()
            for _, _, uv in verts
        }
        assert len(used_swatches) <= 16, f"{name}: uses {len(used_swatches)} swatches (>16)"

        report[name] = {
            "tris": tris,
            "swatches": len(used_swatches),
            "size_godot_wdh": (round(w, 3), round(d, 3), round(h, 3)),
            "centre_xz": (round(cx, 3), round(cz, 3)),
            "min_y": round(lo[1], 4),
            "pivot_blender": head.pivot,
            "pivot_godot": (head.pivot[0], head.pivot[2], -head.pivot[1]),
        }
    return report


def _export_scratch(out_dir):
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    for fn in (build_rocket_turret, build_tesla_turret, build_railgun_turret):
        m = fn()
        m.save(out / f"{m.name}.glb")


if __name__ == "__main__":
    out_dir = Path(r"I:\Factorio 3D\art-src\model-review\scratch-batch-017")
    _export_scratch(out_dir)
    info = validate()
    print(json.dumps(info, indent=2))
