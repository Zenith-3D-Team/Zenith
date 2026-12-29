"""Batch 033 — Nauvis Rocks & Fluid Vents for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched natural rock and fluid vent models in Z-up tile
coordinates (+X east, +Y north, +Z up) and exports ground-centred glTF 2.0 PBR
binaries (-Z north):
  - big-rock              (~2.02 x 2.06, h ~1.44,  ~800-1,400 tris)
  - huge-rock             (~2.77 x 2.09, h ~2.42, ~1,100-1,800 tris)
  - big-sand-rock         (~2.54 x 2.20, h ~1.36,  ~900-1,500 tris)
  - sulfuric-acid-geyser  (~1.84 x 2.58, h ~0.62, ~1,400-2,200 tris)
  - fluorine-vent         (~2.20 x 1.96, h ~0.18,  ~700-1,200 tris)

Uses ONLY existing swatches in tools/model_art/finish.py (<= 16 per GLB).
All rock, sulfur, ice, and pool swatches are strict dielectrics (metallic = 0.0).
"""
from __future__ import annotations

from math import atan2, cos, pi, sin, sqrt, tau
from pathlib import Path
import random
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import finish  # noqa: E402
from forge import Model, cross, dot, sub  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"

TRI_TARGETS = {
    "big-rock": (800, 1400),
    "huge-rock": (1100, 1800),
    "big-sand-rock": (900, 1500),
    "sulfuric-acid-geyser": (1400, 2200),
    "fluorine-vent": (700, 1200),
}

MAX_SWATCHES = 16


# ---------------------------------------------------------------------------
# Pure math & rock-sculpting helpers
# ---------------------------------------------------------------------------

def _clamp(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


def _lerp(a, b, t):
    return a + (b - a) * t


def _smoothstep(a, b, x):
    t = _clamp((x - a) / max(1e-9, b - a), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def _unit_safe(v, fallback=(0.0, 0.0, 1.0)):
    ll = v[0] * v[0] + v[1] * v[1] + v[2] * v[2]
    if ll < 1e-16:
        return fallback
    inv = 1.0 / sqrt(ll)
    return (v[0] * inv, v[1] * inv, v[2] * inv)


def _newell(pts):
    nx = ny = nz = 0.0
    n = len(pts)
    for i in range(n):
        a = pts[i]
        b = pts[(i + 1) % n]
        nx += (a[1] - b[1]) * (a[2] + b[2])
        ny += (a[2] - b[2]) * (a[0] + b[0])
        nz += (a[0] - b[0]) * (a[1] + b[1])
    return (nx, ny, nz)


def _tri_area2(a, b, c):
    ux, uy, uz = b[0] - a[0], b[1] - a[1], b[2] - a[2]
    vx, vy, vz = c[0] - a[0], c[1] - a[1], c[2] - a[2]
    cx = uy * vz - uz * vy
    cy = uz * vx - ux * vz
    cz = ux * vy - uy * vx
    return sqrt(cx * cx + cy * cy + cz * cz)


def _rot_xy(x, y, ang):
    c, s = cos(ang), sin(ang)
    return (x * c - y * s, x * s + y * c)


def _rot_3d(p, rot):
    x, y, z = p
    rx, ry, rz = rot
    if rx:
        cx, sx = cos(rx), sin(rx)
        y, z = y * cx - z * sx, y * sx + z * cx
    if ry:
        cy, sy = cos(ry), sin(ry)
        x, z = x * cy + z * sy, -x * sy + z * cy
    if rz:
        cz, sz = cos(rz), sin(rz)
        x, y = x * cz - y * sz, x * sz + y * cz
    return (x, y, z)


def _strata_uv(pts, n, height_scale=1.8):
    """World-aligned UVs keeping vertical fissures vertical and bedding strata horizontal."""
    if abs(n[2]) >= 0.65:
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        minx, maxx = min(xs), max(xs)
        miny, maxy = min(ys), max(ys)
        sx = max(0.32, maxx - minx)
        sy = max(0.32, maxy - miny)
        return [(_clamp(0.06 + (p[0] - minx) / sx * 0.88, 0.03, 0.97),
                 _clamp(0.06 + (p[1] - miny) / sy * 0.88, 0.03, 0.97)) for p in pts]
    hx, hy = -n[1], n[0]
    hl = sqrt(hx * hx + hy * hy)
    if hl < 1e-6:
        hx, hy = 1.0, 0.0
    else:
        hx, hy = hx / hl, hy / hl
    us = [p[0] * hx + p[1] * hy for p in pts]
    minu, maxu = min(us), max(us)
    spanu = max(0.28, maxu - minu)
    zs = [p[2] for p in pts]
    minz, maxz = min(zs), max(zs)
    spanz = max(0.45, maxz - minz)
    out = []
    for p, u_raw in zip(pts, us):
        u = _clamp(0.06 + (u_raw - minu) / spanu * 0.88, 0.03, 0.97)
        if spanu < 1.1:
            v = _clamp((p[2] / max(0.5, height_scale)) * 0.86 + 0.07, 0.03, 0.97)
        else:
            v = _clamp(0.06 + (p[2] - minz) / spanz * 0.88, 0.03, 0.97)
        out.append((u, v))
    return out


def _add_poly(part, mat, pts, normals=None, uvs=None, height_scale=1.8, outward_hint=None):
    """Emit a flat- or smooth-shaded convex polygon as non-degenerate triangles."""
    cleaned = []
    for v in pts:
        if not cleaned or sum((v[i] - cleaned[-1][i]) ** 2 for i in range(3)) > 1e-10:
            cleaned.append(v)
    if len(cleaned) >= 2 and sum((cleaned[0][i] - cleaned[-1][i]) ** 2 for i in range(3)) <= 1e-10:
        cleaned.pop()
    if len(cleaned) < 3:
        return 0
    nn = _newell(cleaned)
    if nn[0] * nn[0] + nn[1] * nn[1] + nn[2] * nn[2] < 1e-12:
        return 0
    if outward_hint is not None and dot(nn, outward_hint) < 0.0:
        cleaned.reverse()
        if normals is not None:
            normals = list(reversed(normals))
        if uvs is not None:
            uvs = list(reversed(uvs))
        nn = (-nn[0], -nn[1], -nn[2])
    n = _unit_safe(nn)
    norms = [_unit_safe(nv, n) for nv in normals] if (normals and len(normals) == len(cleaned)) else [n] * len(cleaned)
    uv_list = uvs if (uvs and len(uvs) == len(cleaned)) else _strata_uv(cleaned, n, height_scale)
    emitted = 0
    if len(cleaned) == 3:
        if _tri_area2(cleaned[0], cleaned[1], cleaned[2]) >= 1e-6:
            part.face(mat, cleaned, uv=uv_list, normals=norms)
            emitted = 1
        return emitted
    for i in range(2, len(cleaned)):
        tri = [cleaned[0], cleaned[i - 1], cleaned[i]]
        if _tri_area2(tri[0], tri[1], tri[2]) >= 1e-6:
            part.face(mat, tri, uv=[uv_list[0], uv_list[i - 1], uv_list[i]],
                      normals=[norms[0], norms[i - 1], norms[i]])
            emitted += 1
    return emitted


def _add_quad(part, mat, a, b, c, d, height_scale=1.8, outward_hint=None):
    """Emit quad split cleanly along the shorter diagonal to avoid shading creases."""
    d_ac = (a[0] - c[0]) ** 2 + (a[1] - c[1]) ** 2 + (a[2] - c[2]) ** 2
    d_bd = (b[0] - d[0]) ** 2 + (b[1] - d[1]) ** 2 + (b[2] - d[2]) ** 2
    if d_ac <= d_bd:
        return (
            _add_poly(part, mat, [a, b, c], height_scale=height_scale, outward_hint=outward_hint)
            + _add_poly(part, mat, [a, c, d], height_scale=height_scale, outward_hint=outward_hint)
        )
    return (
        _add_poly(part, mat, [a, b, d], height_scale=height_scale, outward_hint=outward_hint)
        + _add_poly(part, mat, [b, c, d], height_scale=height_scale, outward_hint=outward_hint)
    )


def _seat_ground(model, target_min_y=-0.05):
    """Shift Godot Y (forge Z) so the lowest vertex lands cleanly at target_min_y."""
    min_y = min(pos[1] for p in model.parts for verts, _ in p.groups.values() for pos, _, _ in verts)
    dy = target_min_y - min_y
    if abs(dy) > 1e-5:
        for p in model.parts:
            for key, (verts, idxs) in list(p.groups.items()):
                p.groups[key] = ([((pos[0], pos[1] + dy, pos[2]), n, uv) for pos, n, uv in verts], idxs)


def _center_xy(model):
    """Centre footprint in Godot XZ (forge XY) around the origin."""
    xs = [pos[0] for p in model.parts for verts, _ in p.groups.values() for pos, _, _ in verts]
    zs = [pos[2] for p in model.parts for verts, _ in p.groups.values() for pos, _, _ in verts]
    dx = -0.5 * (min(xs) + max(xs))
    dz = -0.5 * (min(zs) + max(zs))
    for p in model.parts:
        for key, (verts, idxs) in list(p.groups.items()):
            p.groups[key] = ([((pos[0] + dx, pos[1], pos[2] + dz), n, uv) for pos, n, uv in verts], idxs)


def _fit(model, half_x, half_z, top):
    """Stretches a finished model to the shipped bounds (Godot half-width, half-depth, top)."""
    pts = [pos for p in model.parts for verts, _ in p.groups.values() for pos, _, _ in verts]
    kx = half_x / max(abs(p[0]) for p in pts)
    kz = half_z / max(abs(p[2]) for p in pts)
    ky = top / max(p[1] for p in pts)
    for p in model.parts:
        for key, (verts, idxs) in list(p.groups.items()):
            out = []
            for pos, n, uv in verts:
                n = _unit_safe((n[0] / kx, n[1] / (ky if pos[1] > 0 else 1.0), n[2] / kz))
                out.append(((pos[0] * kx, pos[1] * (ky if pos[1] > 0 else 1.0), pos[2] * kz), n, uv))
            p.groups[key] = (out, idxs)


def _ring_center(ring):
    inv = 1.0 / len(ring)
    return (sum(p[0] for p in ring) * inv, sum(p[1] for p in ring) * inv, sum(p[2] for p in ring) * inv)


def _sculpt_column(
    part,
    cx,
    cy,
    z0,
    z1,
    rx,
    ry,
    sides,
    tiers,
    rng,
    yaw=0.0,
    lean=(0.0, 0.0),
    top_scale=0.68,
    base_flare=1.22,
    top_tilt=(0.0, 0.0),
    side_mats=None,
    top_mat="nauvis_rock_top",
    base_mat="nauvis_rock_mid",
    cleft_angles=(),
    height_scale=2.0,
    crag=0.14,
):
    """Sculpt a fractured sedimentary rock pillar matching Nauvis cliff/rock strata."""
    # Angular radii shared down the shaft for crisp vertical fracture planes
    ang_base = [yaw + tau * i / sides + rng.uniform(-0.12, 0.12) * (tau / sides) for i in range(sides)]
    rad_mod = [1.0 + rng.uniform(-crag, crag) for _ in range(sides)]
    # Pinches carve deep vertical fissure grooves
    for ca, depth in cleft_angles:
        for i, a in enumerate(ang_base):
            d = abs(((a - ca + pi) % tau) - pi)
            if d < 0.55:
                rad_mod[i] *= 1.0 - depth * (1.0 - d / 0.55)

    rings = []
    for t_idx in range(tiers + 1):
        f = t_idx / tiers
        z_mid = _lerp(z0, z1, f)
        if t_idx == 0:
            sc = base_flare
        elif t_idx == tiers:
            sc = top_scale
        elif t_idx == tiers - 1:
            sc = _lerp(0.98, top_scale * 1.18, 0.55)
        else:
            # Subtle stepped sedimentary bedding ledges
            step = 1.0 + (0.05 if t_idx % 2 == 1 else -0.04)
            sc = _lerp(1.06, 0.90, f) * step
        ox = cx + lean[0] * f + rng.uniform(-0.025, 0.025) * (0.0 if t_idx == 0 else 1.0)
        oy = cy + lean[1] * f + rng.uniform(-0.025, 0.025) * (0.0 if t_idx == 0 else 1.0)
        ring = []
        for i in range(sides):
            a = ang_base[i]
            jitter = 1.0 if t_idx in (0, tiers) else (1.0 + rng.uniform(-0.06, 0.06))
            lx = cos(a) * rx * rad_mod[i] * sc * jitter
            ly = sin(a) * ry * rad_mod[i] * sc * jitter
            dz = 0.0
            if t_idx == 0:
                dz = 0.0
            elif t_idx == tiers:
                dz = lx * top_tilt[0] + ly * top_tilt[1] + rng.uniform(-0.03, 0.04) * (z1 - z0)
            else:
                dz = (lx * top_tilt[0] + ly * top_tilt[1]) * (f * 0.65) + rng.uniform(-0.035, 0.035)
            ring.append((ox + lx, oy + ly, z_mid + dz))
        rings.append(ring)

    # Connect side tiers
    for t_idx in range(tiers):
        r0, r1 = rings[t_idx], rings[t_idx + 1]
        f = (t_idx + 0.5) / tiers
        for i in range(sides):
            j = (i + 1) % sides
            p0, p1, p2, p3 = r0[i], r0[j], r1[j], r1[i]
            mid = ((p0[0] + p1[0] + p2[0] + p3[0]) * 0.25,
                   (p0[1] + p1[1] + p2[1] + p3[1]) * 0.25,
                   (p0[2] + p1[2] + p2[2] + p3[2]) * 0.25)
            ctr = (cx + lean[0] * f, cy + lean[1] * f, mid[2])
            hint = (mid[0] - ctr[0], mid[1] - ctr[1], 0.08)
            n_est = _unit_safe(_newell([p0, p1, p2, p3]))
            if dot(n_est, hint) < 0.0:
                n_est = (-n_est[0], -n_est[1], -n_est[2])
            ang_face = atan2(n_est[1], n_est[0])
            in_cleft = any(abs(((ang_face - ca + pi) % tau) - pi) < 0.42 for ca, _ in cleft_angles)
            if side_mats is not None:
                mat = side_mats(f, n_est, in_cleft, mid, rng)
            else:
                if t_idx == 0 and f < 0.22:
                    mat = base_mat
                elif in_cleft or n_est[2] < -0.18:
                    mat = "cliff_cleft"
                elif n_est[2] > 0.48 or (t_idx == tiers - 1 and n_est[2] > 0.28):
                    mat = top_mat
                elif rng.random() < 0.14:
                    mat = "nauvis_granite"
                else:
                    mat = "nauvis_rock_mid"
            _add_quad(part, mat, p0, p1, p2, p3, height_scale=height_scale, outward_hint=hint)

    # Crown cap with slightly raised faceted peak for catching light cleanly
    top_ring = rings[-1]
    tc = _ring_center(top_ring)
    apex = (tc[0] + rng.uniform(-0.06, 0.06) * rx,
            tc[1] + rng.uniform(-0.06, 0.06) * ry,
            tc[2] + rng.uniform(0.05, 0.12) * max(0.35, min(rx, ry)))
    for i in range(sides):
        j = (i + 1) % sides
        mat = top_mat if rng.random() < 0.80 else "nauvis_rock_mid"
        _add_poly(part, mat, [top_ring[i], top_ring[j], apex],
                  height_scale=height_scale, outward_hint=(0.0, 0.0, 1.0))

    # Grounded bottom cap
    bot_ring = rings[0]
    bc = _ring_center(bot_ring)
    for i in range(sides):
        j = (i + 1) % sides
        _add_poly(part, "cliff_cleft", [bot_ring[j], bot_ring[i], bc],
                  height_scale=height_scale, outward_hint=(0.0, 0.0, -1.0))


def _rubble_chip(part, cx, cy, z0, sx, sy, sz, yaw, tilt, side_mat, top_mat, rng, sides=6, height_scale=1.2):
    """Low-poly angular grounded rubble block / shard / nodule."""
    base_ring = []
    mid_ring = []
    top_ring = []
    for i in range(sides):
        a = tau * i / sides + rng.uniform(-0.18, 0.18)
        rm = 1.0 + rng.uniform(-0.20, 0.22)
        bx, by = cos(a) * sx * rm, sin(a) * sy * rm
        mx, my = bx * 0.94 + rng.uniform(-0.04, 0.04) * sx, by * 0.94 + rng.uniform(-0.04, 0.04) * sy
        tx, ty = bx * 0.54 + rng.uniform(-0.06, 0.06) * sx, by * 0.54 + rng.uniform(-0.06, 0.06) * sy
        b_pt = _rot_3d((bx, by, -0.02), (tilt[0], tilt[1], yaw))
        m_pt = _rot_3d((mx, my, sz * 0.52), (tilt[0], tilt[1], yaw))
        t_pt = _rot_3d((tx, ty, sz * (0.90 + rng.uniform(-0.10, 0.16))), (tilt[0], tilt[1], yaw))
        base_ring.append((cx + b_pt[0], cy + b_pt[1], z0 + b_pt[2]))
        mid_ring.append((cx + m_pt[0], cy + m_pt[1], z0 + m_pt[2]))
        top_ring.append((cx + t_pt[0], cy + t_pt[1], z0 + t_pt[2]))

    ctr = (cx, cy, z0 + sz * 0.42)
    for i in range(sides):
        j = (i + 1) % sides
        mid_low = ((base_ring[i][0] + mid_ring[j][0]) * 0.5, (base_ring[i][1] + mid_ring[j][1]) * 0.5, (base_ring[i][2] + mid_ring[j][2]) * 0.5)
        _add_quad(part, side_mat, base_ring[i], base_ring[j], mid_ring[j], mid_ring[i],
                  height_scale=height_scale, outward_hint=sub(mid_low, ctr))
        mid_hi = ((mid_ring[i][0] + top_ring[j][0]) * 0.5, (mid_ring[i][1] + top_ring[j][1]) * 0.5, (mid_ring[i][2] + top_ring[j][2]) * 0.5)
        _add_quad(part, side_mat if rng.random() < 0.65 else top_mat,
                  mid_ring[i], mid_ring[j], top_ring[j], top_ring[i],
                  height_scale=height_scale, outward_hint=sub(mid_hi, ctr))
    tc = _ring_center(top_ring)
    for i in range(sides):
        j = (i + 1) % sides
        _add_poly(part, top_mat, [top_ring[i], top_ring[j], tc],
                  height_scale=height_scale, outward_hint=(0.0, 0.0, 1.0))
    bc = _ring_center(base_ring)
    for i in range(sides):
        j = (i + 1) % sides
        _add_poly(part, side_mat, [base_ring[j], base_ring[i], bc],
                  height_scale=height_scale, outward_hint=(0.0, 0.0, -1.0))


def _moss_skirt_mat(f, n, in_cleft, mid, rng):
    """Side swatch picker for Nauvis sandstone boulders with subtle mossy base skirt."""
    if mid[2] < 0.24 and mid[1] < 0.20 and mid[0] < 0.35 and rng.random() < 0.52:
        return "gleba_rock"
    if f < 0.24:
        return "cliff_cleft" if rng.random() < 0.45 else "nauvis_rock_mid"
    if in_cleft or n[2] < -0.18:
        return "cliff_cleft"
    if n[2] > 0.44:
        return "nauvis_rock_top"
    return "nauvis_rock_mid"


# ---------------------------------------------------------------------------
# 1. big-rock (~2.02 x 2.06, h ~1.44, target 800-1,400 tris)
# ---------------------------------------------------------------------------

def build_big_rock():
    """Fractured columnar brownish-ochre Nauvis boulder matching Factorio 2.1 sprite."""
    m = Model("big-rock")
    b = m.body
    rng = random.Random(3301)

    # Wide low mossy-brown stepped rock plinth / skirt grounding the boulder
    _sculpt_column(
        b, 0.0, -0.02, -0.08, 0.32, 0.88, 0.92, sides=16, tiers=3, rng=rng,
        yaw=0.22, top_scale=0.86, base_flare=1.10, top_tilt=(0.04, 0.05),
        side_mats=_moss_skirt_mat, top_mat="nauvis_rock_mid", base_mat="nauvis_rock_mid",
        cleft_angles=((-1.15, 0.16), (0.65, 0.14), (2.40, 0.18)), height_scale=1.2, crag=0.14,
    )

    # Hero front-left tall chamfered split-rock monolith (distinctive lighter brow in sprite)
    _sculpt_column(
        b, -0.18, -0.34, -0.04, 1.08, 0.44, 0.44, sides=10, tiers=5, rng=rng,
        yaw=0.35, lean=(0.04, -0.02), top_scale=0.66, base_flare=1.16,
        top_tilt=(-0.20, 0.14), side_mats=_moss_skirt_mat, top_mat="nauvis_rock_top",
        base_mat="nauvis_rock_mid", cleft_angles=((0.20, 0.18), (-2.30, 0.15)),
        height_scale=1.40, crag=0.13,
    )

    # Taller rounded-top central-back core block
    _sculpt_column(
        b, -0.04, 0.24, -0.04, 1.24, 0.56, 0.52, sides=12, tiers=5, rng=rng,
        yaw=-0.18, lean=(-0.03, 0.02), top_scale=0.64, base_flare=1.18,
        top_tilt=(0.12, -0.14), side_mats=_moss_skirt_mat, top_mat="nauvis_rock_top",
        base_mat="nauvis_rock_mid", cleft_angles=((-1.40, 0.20), (1.10, 0.16)),
        height_scale=1.42, crag=0.15,
    )

    # Stout right-rear fractured pillar
    _sculpt_column(
        b, 0.46, 0.14, -0.05, 1.00, 0.37, 0.45, sides=10, tiers=4, rng=rng,
        yaw=0.45, lean=(-0.04, -0.03), top_scale=0.68, base_flare=1.18,
        top_tilt=(0.18, 0.10), side_mats=_moss_skirt_mat, top_mat="nauvis_rock_top",
        base_mat="nauvis_rock_mid", cleft_angles=((-2.90, 0.18), (0.80, 0.12)),
        height_scale=1.35, crag=0.14,
    )

    # Left flank angled shoulder block
    _sculpt_column(
        b, -0.55, 0.06, -0.05, 0.88, 0.33, 0.39, sides=9, tiers=4, rng=rng,
        yaw=-0.32, lean=(0.06, 0.02), top_scale=0.62, base_flare=1.16,
        top_tilt=(-0.24, -0.10), side_mats=_moss_skirt_mat, top_mat="nauvis_rock_top",
        base_mat="nauvis_rock_mid", cleft_angles=((-0.15, 0.16),), height_scale=1.30, crag=0.16,
    )

    # Right-front low buttress slab wedged beside the hero monolith
    _sculpt_column(
        b, 0.40, -0.44, -0.06, 0.64, 0.33, 0.30, sides=8, tiers=3, rng=rng,
        yaw=0.62, lean=(-0.04, 0.04), top_scale=0.68, base_flare=1.18,
        top_tilt=(0.16, -0.18), side_mats=_moss_skirt_mat, top_mat="nauvis_rock_top",
        base_mat="nauvis_rock_mid", height_scale=1.15, crag=0.15,
    )

    # Grounded satellite rubble chunks & corner wedges
    rubbles = [
        (-0.78, -0.28, 0.22, 0.18, 0.26, 0.25, (0.14, -0.10), "gleba_rock", "nauvis_rock_mid"),
        (-0.70, 0.46, 0.20, 0.18, 0.30, -0.42, (-0.08, 0.12), "nauvis_rock_mid", "nauvis_rock_top"),
        (0.18, -0.82, 0.24, 0.18, 0.22, 0.55, (0.10, 0.08), "nauvis_rock_mid", "nauvis_rock_mid"),
        (0.72, -0.20, 0.20, 0.24, 0.24, -0.28, (-0.12, -0.08), "nauvis_rock_mid", "nauvis_rock_mid"),
        (0.64, 0.58, 0.22, 0.18, 0.26, 0.72, (0.06, 0.12), "nauvis_granite", "nauvis_rock_mid"),
        (-0.22, 0.82, 0.24, 0.19, 0.24, 0.18, (0.09, -0.12), "nauvis_rock_mid", "nauvis_rock_mid"),
        (-0.54, -0.66, 0.22, 0.16, 0.22, -0.52, (0.10, 0.06), "gleba_rock", "nauvis_rock_mid"),
        (0.10, 0.62, 0.20, 0.16, 0.34, 0.40, (-0.10, -0.08), "nauvis_rock_mid", "nauvis_rock_top"),
    ]
    for rx, ry, sx, sy, sz, yaw, tilt, sm, tm in rubbles:
        _rubble_chip(b, rx, ry, -0.04, sx, sy, sz, yaw, tilt, sm, tm, rng, sides=6)

    _center_xy(m)
    _seat_ground(m, -0.07)
    return m


# ---------------------------------------------------------------------------
# 2. huge-rock (~2.77 x 2.09, h ~2.42, target 1,100-1,800 tris)
# ---------------------------------------------------------------------------

def build_huge_rock():
    """Tall craggy cluster of jagged columnar sandstone pillars matching Factorio 2.1 sprite."""
    m = Model("huge-rock")
    b = m.body
    rng = random.Random(3302)

    def _huge_mat(f, n, in_cleft, mid, r):
        if mid[2] < 0.34 and mid[1] < 0.15 and mid[0] < 0.45 and r.random() < 0.46:
            return "gleba_rock"
        if f < 0.20:
            return "cliff_cleft" if r.random() < 0.45 else "nauvis_rock_mid"
        if in_cleft or n[2] < -0.18:
            return "cliff_cleft"
        if n[2] > 0.44:
            return "nauvis_rock_top"
        return "nauvis_rock_mid"

    # Broad stepped rocky talus base skirt spanning the ~2.75 x 2.08 footprint
    _sculpt_column(
        b, -0.05, 0.0, -0.08, 0.36, 1.24, 0.94, sides=18, tiers=3, rng=rng,
        yaw=0.14, top_scale=0.86, base_flare=1.08, top_tilt=(-0.03, 0.04),
        side_mats=_huge_mat, top_mat="nauvis_rock_mid", base_mat="nauvis_rock_mid",
        cleft_angles=((-0.85, 0.14), (1.40, 0.15), (2.70, 0.16)), height_scale=1.6, crag=0.14,
    )

    # Tall central-front hero hexagonal sandstone column
    _sculpt_column(
        b, -0.20, -0.22, -0.05, 1.92, 0.44, 0.42, sides=10, tiers=6, rng=rng,
        yaw=0.22, lean=(0.03, -0.02), top_scale=0.72, base_flare=1.18,
        top_tilt=(-0.16, 0.14), side_mats=_huge_mat, top_mat="nauvis_rock_top",
        base_mat="nauvis_rock_mid", cleft_angles=((0.55, 0.16), (-2.10, 0.14)),
        height_scale=2.2, crag=0.13,
    )

    # Tallest rear-right twin summit column (peaking near ~2.26 -> total h ~2.41)
    _sculpt_column(
        b, 0.34, 0.24, -0.05, 2.22, 0.44, 0.40, sides=10, tiers=6, rng=rng,
        yaw=-0.34, lean=(-0.04, 0.03), top_scale=0.66, base_flare=1.18,
        top_tilt=(0.20, -0.12), side_mats=_huge_mat, top_mat="nauvis_rock_top",
        base_mat="nauvis_rock_mid", cleft_angles=((-1.75, 0.20), (1.20, 0.14)),
        height_scale=2.3, crag=0.15,
    )

    # Upper rear-left backstop pillar
    _sculpt_column(
        b, -0.58, 0.26, -0.05, 1.78, 0.38, 0.38, sides=9, tiers=5, rng=rng,
        yaw=0.40, lean=(0.05, -0.02), top_scale=0.70, base_flare=1.16,
        top_tilt=(-0.20, -0.12), side_mats=_huge_mat, top_mat="nauvis_rock_top",
        base_mat="nauvis_rock_mid", cleft_angles=((-0.40, 0.16),), height_scale=2.0, crag=0.15,
    )

    # Front-right stepped mid-height crag column
    _sculpt_column(
        b, 0.48, -0.30, -0.05, 1.44, 0.36, 0.34, sides=9, tiers=5, rng=rng,
        yaw=0.58, lean=(-0.04, -0.02), top_scale=0.68, base_flare=1.18,
        top_tilt=(0.18, 0.16), side_mats=_huge_mat, top_mat="nauvis_rock_top",
        base_mat="nauvis_rock_mid", cleft_angles=((2.60, 0.15),), height_scale=1.9, crag=0.14,
    )

    # Far-left flanking buttress slab leaning into the hero column
    _sculpt_column(
        b, -0.92, -0.06, -0.06, 1.24, 0.32, 0.36, sides=8, tiers=4, rng=rng,
        yaw=-0.42, lean=(0.14, 0.03), top_scale=0.58, base_flare=1.18,
        top_tilt=(-0.34, 0.10), side_mats=_huge_mat, top_mat="nauvis_rock_top",
        base_mat="nauvis_rock_mid", height_scale=1.6, crag=0.16,
    )

    # Secondary front-center split shard column stepping down to the mossy skirt
    _sculpt_column(
        b, 0.06, -0.62, -0.06, 1.06, 0.28, 0.26, sides=8, tiers=4, rng=rng,
        yaw=0.18, lean=(-0.02, 0.06), top_scale=0.64, base_flare=1.20,
        top_tilt=(0.14, -0.24), side_mats=_huge_mat, top_mat="nauvis_rock_top",
        base_mat="nauvis_rock_mid", height_scale=1.5, crag=0.14,
    )

    # Right tail buttress sloping downward to give the dramatic asymmetrical diagonal sprite contour
    _sculpt_column(
        b, 0.96, 0.02, -0.06, 0.88, 0.32, 0.30, sides=8, tiers=4, rng=rng,
        yaw=-0.18, lean=(-0.10, -0.02), top_scale=0.60, base_flare=1.16,
        top_tilt=(0.28, 0.08), side_mats=_huge_mat, top_mat="nauvis_rock_mid",
        base_mat="nauvis_rock_mid", height_scale=1.4, crag=0.16,
    )

    # Scattered satellite rubble chunks & talus wedges
    rubbles = [
        (-1.12, -0.44, 0.24, 0.20, 0.34, 0.32, (0.14, -0.16), "gleba_rock", "nauvis_rock_mid"),
        (-1.04, 0.42, 0.22, 0.20, 0.42, -0.40, (-0.10, 0.14), "nauvis_rock_mid", "nauvis_rock_top"),
        (-0.48, -0.78, 0.28, 0.20, 0.28, 0.48, (0.12, 0.08), "gleba_rock", "nauvis_rock_mid"),
        (0.56, -0.74, 0.26, 0.20, 0.30, -0.22, (-0.08, -0.12), "nauvis_rock_mid", "nauvis_rock_mid"),
        (1.12, -0.36, 0.24, 0.18, 0.26, 0.65, (0.10, 0.14), "nauvis_rock_mid", "nauvis_rock_mid"),
        (0.92, 0.56, 0.24, 0.20, 0.32, -0.55, (-0.10, 0.10), "nauvis_granite", "nauvis_rock_mid"),
        (-0.14, 0.84, 0.28, 0.20, 0.36, 0.20, (0.08, -0.10), "nauvis_rock_mid", "nauvis_rock_mid"),
        (0.32, 0.82, 0.20, 0.18, 0.28, 0.76, (0.12, 0.06), "nauvis_granite_dark", "nauvis_rock_mid"),
        (-0.74, -0.52, 0.22, 0.18, 0.44, -0.18, (0.08, 0.12), "nauvis_rock_mid", "nauvis_rock_top"),
        (0.76, 0.28, 0.24, 0.20, 0.52, 0.34, (-0.10, 0.06), "nauvis_rock_mid", "nauvis_rock_top"),
    ]
    for rx, ry, sx, sy, sz, yaw, tilt, sm, tm in rubbles:
        _rubble_chip(b, rx, ry, -0.05, sx, sy, sz, yaw, tilt, sm, tm, rng, sides=6, height_scale=1.6)

    _center_xy(m)
    _seat_ground(m, -0.07)
    return m


# ---------------------------------------------------------------------------
# 3. big-sand-rock (~2.52 x 2.18, h ~1.35, target 900-1,500 tris)
# ---------------------------------------------------------------------------

def build_big_sand_rock():
    """Elongated wind-eroded warm sandy-ochre boulder with subtle olive-moss flank patches."""
    m = Model("big-sand-rock")
    b = m.body
    rng = random.Random(3303)

    # Diagonal orientation matching real sprite (~32 deg rotation)
    rot_ang = 0.56
    rings_n = 12
    segs = 26
    length = 1.22  # semi-length along main axis (keeps rotated bbox ~2.52 x 2.12 <= 2.60)
    width = 0.70   # semi-width across waist/lobes
    max_h = 1.24

    def _profile_pt(u, a):
        # u in [0, 1] from base (0) to spine crest (1)
        # Elongated two-lobed desert boulder silhouette with saddle waist
        ca, sa = cos(a), sin(a)
        lobe_env = 1.0 + 0.16 * cos(2.0 * a) - 0.08 * sin(3.0 * a + 0.6)
        waist_pinch = 1.0 - 0.14 * (sin(a) ** 2) * (0.4 + 0.6 * u)
        # Smooth wind-carved horizontal strata terracing
        strata = 0.035 * sin(u * pi * 5.0 + ca * 1.4) + 0.025 * cos(a * 5.0 + u * 4.0)
        rad_u = (1.0 - u ** 1.75) ** 0.58 if u < 1.0 else 0.0
        if u < 0.16:
            rad_u *= 1.05 - 0.18 * (u / 0.16)
        rx = (length * rad_u * lobe_env * waist_pinch + strata) * ca
        ry = (width * rad_u * (1.0 + 0.12 * sin(2.0 * a - 0.4)) + strata * 0.7) * sa
        # Asymmetric twin-hump ridge along the long axis (NE lobe taller like sprite)
        h_mod = 1.0 + 0.14 * ca - 0.08 * cos(2.0 * a) + 0.06 * sin(a * 4.0 + 0.8)
        z = -0.06 + (max_h + 0.06) * (u ** 0.90) * _clamp(h_mod, 0.78, 1.16)
        # Flatten the very top slightly into weathered sandstone slabs
        if u > 0.78:
            z = min(z, max_h * (0.94 + 0.08 * max(0.0, ca)))
        # Add subtle craggy bumpiness
        bump = 0.03 * sin(a * 7.0 + u * 6.0) + 0.02 * cos(a * 11.0 - u * 5.0)
        rx += bump * ca
        ry += bump * sa
        z += 0.025 * sin(a * 6.0 + u * 5.0) * u
        wx, wy = _rot_xy(rx, ry, rot_ang)
        return (wx, wy, z)

    rings = []
    for r_idx in range(rings_n):
        u = r_idx / rings_n
        ring = [_profile_pt(u, tau * i / segs) for i in range(segs)]
        rings.append(ring)

    def _sand_mat(n, mid, u):
        # Cohesive sandstone body by height: crest above 0.65, low olive/gleba skirt below 0.45.
        if n[2] < -0.15 or mid[2] < 0.08:
            return "cliff_cleft"
        if mid[2] > 0.65:
            return "nauvis_sand_top"
        if mid[2] < 0.45:
            return "moss" if (mid[2] < 0.22 and n[2] < 0.35) else "gleba_rock"
        return "nauvis_rock_mid"

    for r_idx in range(rings_n - 1):
        r0, r1 = rings[r_idx], rings[r_idx + 1]
        u_mid = (r_idx + 0.5) / rings_n
        for i in range(segs):
            j = (i + 1) % segs
            p0, p1, p2, p3 = r0[i], r0[j], r1[j], r1[i]
            mid = ((p0[0] + p1[0] + p2[0] + p3[0]) * 0.25,
                   (p0[1] + p1[1] + p2[1] + p3[1]) * 0.25,
                   (p0[2] + p1[2] + p2[2] + p3[2]) * 0.25)
            hint = (mid[0], mid[1], max(0.05, mid[2] - 0.15))
            n_est = _unit_safe(_newell([p0, p1, p2, p3]))
            if dot(n_est, hint) < 0.0:
                n_est = (-n_est[0], -n_est[1], -n_est[2])
            mat = _sand_mat(n_est, mid, u_mid)
            _add_quad(b, mat, p0, p1, p2, p3, height_scale=1.35, outward_hint=hint)

    # Cap top ridge along a short elongated spine (3 segments) for a natural desert rock crest
    top_ring = rings[-1]
    tc = _ring_center(top_ring)
    apex = (tc[0], tc[1], tc[2] + 0.07)
    for i in range(segs):
        j = (i + 1) % segs
        _add_poly(b, "nauvis_sand_top", [top_ring[i], top_ring[j], apex], height_scale=1.35, outward_hint=(0.0, 0.0, 1.0))

    # Close base
    bot_ring = rings[0]
    bc = _ring_center(bot_ring)
    for i in range(segs):
        j = (i + 1) % segs
        _add_poly(b, "cliff_cleft", [bot_ring[j], bot_ring[i], bc], height_scale=1.35, outward_hint=(0.0, 0.0, -1.0))

    # Eroded desert ridge outcrops & layered shoulder ledges (key to matching sprite silhouette!)
    outcrops = [
        (-0.56, -0.34, 0.34, 0.24, 0.52, 0.3, (0.16, -0.18), "nauvis_rock_mid", "nauvis_rock_mid"),
        (0.46, 0.34, 0.36, 0.24, 0.58, 0.7, (-0.14, 0.14), "nauvis_rock_mid", "nauvis_rock_mid"),
        (0.14, -0.44, 0.30, 0.20, 0.40, -0.3, (0.12, 0.12), "gleba_rock", "gleba_rock"),
        (-0.24, 0.42, 0.28, 0.22, 0.45, 0.9, (-0.10, -0.16), "gleba_rock", "gleba_rock"),
        (0.76, 0.04, 0.26, 0.22, 0.34, 0.5, (0.12, -0.14), "gleba_rock", "gleba_rock"),
        (-0.78, -0.06, 0.26, 0.20, 0.32, 0.2, (-0.12, 0.10), "gleba_rock", "gleba_rock"),
        (-0.46, -0.66, 0.20, 0.16, 0.20, 0.4, (0.08, 0.10), "gleba_rock", "gleba_rock"),
        (0.60, 0.60, 0.20, 0.16, 0.22, -0.5, (-0.08, 0.06), "gleba_rock", "gleba_rock"),
        (-0.08, -0.60, 0.22, 0.18, 0.26, 0.1, (0.10, 0.08), "gleba_rock", "gleba_rock"),
        (0.26, 0.56, 0.22, 0.18, 0.28, -0.3, (-0.12, 0.10), "gleba_rock", "gleba_rock"),
    ]
    for lx, ly, sx, sy, sz, yaw, tilt, sm, tm in outcrops:
        wx, wy = _rot_xy(lx, ly, rot_ang)
        _rubble_chip(b, wx, wy, -0.04, sx, sy, sz, yaw + rot_ang, tilt, sm, tm, rng, sides=7, height_scale=1.2)

    _center_xy(m)
    _seat_ground(m, -0.06)
    return m


# ---------------------------------------------------------------------------
# 4. sulfuric-acid-geyser (~1.84 x 2.58, h ~0.62, target 1,400-2,200 tris)
# ---------------------------------------------------------------------------

def build_sulfuric_acid_geyser():
    """A round crater of bright sulfur, a tile across, with a dark greenish hole, in a flat yellow stain whose ragged
    fingers mark the spot from afar. Built with planet_stone.py's kit, not this script's: the stain needs a picture with
    holes in it. It thins out into grains, as the leaves do, and lies just over the ground, so it needs no install."""
    from io import BytesIO

    import numpy as np
    from PIL import Image
    from planet_stone import Stone, blend, block, linear, loft, noise, rgb, ring, rough, step

    stone = Stone("sulfuric-acid-geyser", crease=.5, density=.8)
    rng = np.random.default_rng(3304)
    lit, body, foot = rgb((225, 190, 60)), rgb((190, 150, 25)), rgb((150, 112, 22))
    green, hole = rgb((74, 74, 24)), rgb((22, 23, 9))

    # The crater. Its hole ends in a dark floor just over the ground: what lies lower is hidden by the ground itself.
    knobs, n = 9, 36
    a = (np.arange(n) + rng.uniform(-.2, .2, n)) * tau / n
    knob = np.repeat(rng.uniform(-.6, 1.1, knobs), 4) * np.tile([.8, 1., .3, .1], knobs)
    profile = ((.66, -.05, foot, 0.), (.62, .0, foot, 0.), (.575, .09, body, 0.), (.525, .18, body, .2), (.47, .275, body, .6),
               (.42, .325, lit, 1.), (.355, .32, lit, 1.), (.295, .225, body, .5), (.245, .12, green, .1), (.215, .035, hole, 0.))
    rings, colours = [], []
    for r, y, colour, share in profile:
        p = ring(a, r, y)
        out = 1 + .05 * rough(p, 5, 3.) + .07 * share * knob
        rings.append(ring(a, r * out, y + .05 * share * knob + (.012 * rough(p, 9, 6.) if y > .05 else 0.)))
        colours.append(np.clip(colour * (1 + .16 * rough(p, 12, 7.))[:, None], 0., 1.))
    stone.add(loft(np.array(rings)), np.concatenate(colours + [hole[None]]), "sulfur")

    # The stain's picture, three tiles square: how much of the ground the sulfur covers, cut up into grains.
    size = 512
    z, x = (np.indices((size, size)) + .5) / size * 3. - 1.5
    points = np.stack((x.ravel(), np.zeros(size * size), z.ravel()), axis=1)
    angle, far = np.arctan2(-z, x).ravel() + .16 * noise(points * 2.3, 7), np.hypot(x / .99, z / .80).ravel()
    reach = np.full(size * size, .82)
    fingers = 14
    for i in range(fingers):
        at = (i + rng.uniform(-.3, .3)) * tau / fingers
        off = np.abs((angle - at + pi) % tau - pi) * fingers / tau
        reach = np.maximum(reach, .82 + rng.uniform(.08, .34) * np.clip(1.25 - off * rng.uniform(1.3, 2.2), 0., 1.))
    # Two of them run far, north and south.
    for at, long in ((pi * .54, 1.58), (-pi * .47, 1.52)):
        off = np.abs((angle - at + pi) % tau - pi)
        reach = np.maximum(reach, .8 + (long - .8) * step(.62, .10, off))
    reach = reach + .13 * rough(points, 21, 4., 3)
    cover = step(0., .26, reach - far) * (.96 - .34 * step(.18, .02, np.abs(far - .74 - .07 * noise(points * 3., 4))))
    grains = .5 + .5 * np.clip(1.5 * noise(points * 60., 31) + .9 * noise(points * 24., 32), -1., 1.)
    shade = 205 + 18 * noise(points * 9., 33) + 16 * noise(points * 31., 34) - 26 * step(.45, .9, noise(points * 5., 35))
    picture = np.stack((shade, shade, shade, np.where(cover > .04 + .92 * grains, 255., 0.)), axis=1).reshape(size, size, 4)
    picture = np.clip(np.rint(picture / 8) * 8, 0, 255).astype(np.uint8)
    out = BytesIO()
    Image.fromarray(picture).save(out, "PNG", optimize=True)
    mean = linear(picture[..., :3].astype(float) / 255.)[picture[..., 3] > 0].mean(axis=0)

    spokes = 2 * fingers
    a = np.arange(spokes) * tau / spokes
    level = np.where(np.arange(spokes) % 2, .012, .020)
    flat, tones = [], []
    for k, colour in ((.45, body), (.72, rgb((176, 134, 24))), (.90, rgb((186, 146, 30))), (1., rgb((198, 158, 40)))):
        p = ring(a, 1., level) * (.948 * k, 1., 1.294 * k)
        flat.append(p)
        tones.append(np.clip(colour * (1 + .2 * rough(p, 41, 2.5))[:, None], 0., 1.))
    skin, faces = loft(np.array(flat[::-1]), top=False)
    stone.add((skin, faces), np.concatenate(tones[::-1]), "sulfur", cutout=(out.getvalue(), mean), name="sulfur_stain")

    # Crumbs of it on the stain, thickest where a finger ends.
    count = 0
    while count < 60:
        at, d = rng.uniform(0, tau), rng.uniform(.66, 1.12)
        px, pz = d * .92 * cos(at), -d * .78 * sin(at)
        if picture[int((pz + 1.5) / 3 * size), int((px + 1.5) / 3 * size), 3] == 0:
            continue
        r = rng.uniform(.018, .052)
        crumb, sides = block(rng, 8, np.array((1.2, .8, 1.)) * r)
        stone.add((crumb + (px, r * .25, pz), sides), blend(np.broadcast_to(foot, crumb.shape), lit, step(-r, r, crumb[:, 1])), "sulfur")
        count += 1
    stone.drop_below(.001)
    return stone


# ---------------------------------------------------------------------------
# 5. fluorine-vent (~2.20 x 1.96, h ~0.18, target 700-1,200 tris)
# ---------------------------------------------------------------------------

def _ice_slab(part, cx, cy, z_bot, z_top, sx, sy, yaw, tilt, side_mat, top_mat, rng, sides=6):
    """Chunky fractured polygonal glacial ice slab with slight bevel chamfer."""
    bot = []
    mid = []
    top = []
    for i in range(sides):
        a = tau * i / sides + rng.uniform(-0.18, 0.18)
        rm = 0.88 + rng.uniform(-0.14, 0.18)
        lx, ly = cos(a) * sx * rm, sin(a) * sy * rm
        b_pt = _rot_3d((lx * 1.05, ly * 1.05, z_bot), (tilt[0], tilt[1], yaw))
        m_pt = _rot_3d((lx * 1.02, ly * 1.02, _lerp(z_bot, z_top, 0.72)), (tilt[0], tilt[1], yaw))
        t_pt = _rot_3d((lx * 0.88, ly * 0.88, z_top + rng.uniform(-0.012, 0.012)), (tilt[0], tilt[1], yaw))
        bot.append((cx + b_pt[0], cy + b_pt[1], b_pt[2]))
        mid.append((cx + m_pt[0], cy + m_pt[1], m_pt[2]))
        top.append((cx + t_pt[0], cy + t_pt[1], t_pt[2]))

    ctr = (cx, cy, _lerp(z_bot, z_top, 0.45))
    for i in range(sides):
        j = (i + 1) % sides
        ml = ((bot[i][0] + mid[j][0]) * 0.5, (bot[i][1] + mid[j][1]) * 0.5, (bot[i][2] + mid[j][2]) * 0.5)
        _add_quad(part, side_mat, bot[i], bot[j], mid[j], mid[i], height_scale=0.35, outward_hint=sub(ml, ctr))
        mh = ((mid[i][0] + top[j][0]) * 0.5, (mid[i][1] + top[j][1]) * 0.5, (mid[i][2] + top[j][2]) * 0.5)
        _add_quad(part, top_mat, mid[i], mid[j], top[j], top[i], height_scale=0.35, outward_hint=sub(mh, ctr))
    tc = _ring_center(top)
    for i in range(sides):
        j = (i + 1) % sides
        _add_poly(part, top_mat, [top[i], top[j], tc], height_scale=0.35, outward_hint=(0.0, 0.0, 1.0))
    bc = _ring_center(bot)
    for i in range(sides):
        j = (i + 1) % sides
        _add_poly(part, side_mat, [bot[j], bot[i], bc], height_scale=0.35, outward_hint=(0.0, 0.0, -1.0))


def build_fluorine_vent():
    """A broken wall of glacial ice round a recessed pit of brine, shards leaning into it."""
    m = Model("fluorine-vent")
    b = m.body
    rng = random.Random(3305)

    # Recessed glossy icy-teal brine floor framed inside the jagged ice ring
    segs = 18
    pool_rx, pool_ry = 0.78, 0.66
    pool_outer = []
    pool_inner = []
    for i in range(segs):
        a = tau * i / segs
        lobe = 1.0 + 0.08 * sin(a * 3.0 + 0.4) + 0.05 * cos(a * 5.0)
        pool_outer.append((cos(a) * pool_rx * lobe, sin(a) * pool_ry * lobe, 0.015))
        pool_inner.append((cos(a) * pool_rx * 0.52 * lobe, sin(a) * pool_ry * 0.52 * lobe, 0.008))
    center_pt = (0.0, 0.0, 0.004)
    for i in range(segs):
        j = (i + 1) % segs
        _add_quad(b, "fluorine_pool", pool_outer[i], pool_outer[j], pool_inner[j], pool_inner[i],
                  height_scale=0.25, outward_hint=(0.0, 0.0, 1.0))
        _add_poly(b, "fluorine_pool", [pool_inner[i], pool_inner[j], center_pt],
                  height_scale=0.25, outward_hint=(0.0, 0.0, 1.0))

    # A broken wall of ice round the pit: wedges of unlike size, their bright lips turned inward.
    angles = [0.05, 0.52, 1.20, 1.62, 2.30, 2.95, 3.38, 4.05, 4.80, 5.22, 5.85]
    for i, a in enumerate(angles):
        gap = (angles[(i + 1) % len(angles)] - a) % tau
        mid = a + gap * 0.5
        lip = 0.60 + rng.uniform(-0.09, 0.08)
        far = 0.92 + rng.uniform(-0.08, 0.16)
        half = gap * 0.47
        z_top = rng.uniform(0.09, 0.155)

        def at(r, ang, z):
            return (cos(ang) * r, sin(ang) * r * 0.86, z)

        foot = [at(lip * 0.72, mid - half * 0.8, -0.012), at(lip * 0.72, mid + half * 0.8, -0.012)]
        crest = [at(lip, mid - half, z_top), at(lip * 0.88, mid + half * rng.uniform(-0.3, 0.3), z_top * 0.9),
                 at(lip, mid + half, z_top * rng.uniform(0.7, 1.0))]
        back = [at(far, mid + half * 0.9, z_top * 0.42), at(far * rng.uniform(0.9, 1.08), mid - half * 0.7,
                                                            z_top * rng.uniform(0.3, 0.6))]
        toe = [at(far * 1.04, mid + half, -0.012), at(far * 1.04, mid - half, -0.012)]
        up = (0.0, 0.0, 1.0)
        # Pit wall in two facets, the rim's lit edge, the top plate and the outer slope.
        _add_quad(b, "fluorine_ice_deep", foot[0], foot[1], crest[1], crest[0], height_scale=0.3,
                  outward_hint=(-cos(mid), -sin(mid), 0.8))
        _add_poly(b, "fluorine_ice_deep", [foot[1], crest[2], crest[1]], height_scale=0.3,
                  outward_hint=(-cos(mid), -sin(mid), 0.8))
        rim = [at(lip * 1.09, mid - half, z_top * 0.86), at(lip * 1.02, mid, z_top * 0.80),
               at(lip * 1.09, mid + half, z_top * 0.74)]
        for j in range(2):
            _add_quad(b, "fluorine_ice", crest[j], crest[j + 1], rim[j + 1], rim[j], height_scale=0.3,
                      outward_hint=up)
        _add_poly(b, "fluorine_ice_deep", [rim[0], rim[1], back[1]], height_scale=0.3, outward_hint=up)
        _add_quad(b, "fluorine_ice_deep", rim[1], rim[2], back[0], back[1], height_scale=0.3, outward_hint=up)
        _add_quad(b, "fluorine_ice_deep", back[1], back[0], toe[0], toe[1], height_scale=0.3,
                  outward_hint=(cos(mid), sin(mid), 1.0))
        for side, hint in ((0, -1.0), (-1, 1.0)):
            f, c = foot[side], crest[side]
            _add_poly(b, "fluorine_ice_deep", [f, c, rim[side], back[1 + side if side else 1], toe[1 + side if side else 1]],
                      height_scale=0.3, outward_hint=(-sin(mid) * hint, cos(mid) * hint, 0.2))

    # Angular shards leaning into the pit and slabs cracked off outside the wall.
    for sa, r, sx, sy, z in ((0.35, 0.40, 0.24, 0.09, 0.11), (1.75, 0.42, 0.20, 0.10, 0.09),
                             (2.75, 0.34, 0.22, 0.08, 0.075), (4.10, 0.43, 0.25, 0.11, 0.12),
                             (5.45, 0.36, 0.18, 0.08, 0.085), (0.95, 1.04, 0.15, 0.09, 0.05),
                             (2.60, 1.08, 0.18, 0.10, 0.045), (4.50, 1.02, 0.14, 0.09, 0.05),
                             (5.95, 1.10, 0.16, 0.08, 0.04), (3.70, 1.06, 0.13, 0.08, 0.04)):
        tilt = (sin(sa) * 0.11, -cos(sa) * 0.11)
        _ice_slab(b, cos(sa) * r, sin(sa) * r * 0.86, -0.012, z, sx=sx, sy=sy,
                  yaw=sa + pi + rng.uniform(-0.18, 0.18), tilt=tilt,
                  side_mat="fluorine_ice_deep", top_mat="fluorine_ice", rng=rng, sides=4)

    _center_xy(m)
    _seat_ground(m, -0.02)
    _fit(m, 1.093, 0.958, 0.161)
    return m


# ---------------------------------------------------------------------------
# The Placeholders pack's Nauvis rocks: clusters of broken columns, as in Factorio's pictures
# (several of each rock: a family, not one picture). They keep the shipped rocks' stone maps,
# pigments, names and bounds (tools/models/nature/surface_rocks.py), so pack.json's tones fit.
# ---------------------------------------------------------------------------

# (x east, z south, radius x, radius z, height, height of the foot)
_HUGE_COLUMNS = (
    (.22, -.42, .42, .38, 2.40, 0.), (-.30, -.30, .36, .34, 2.02, 0.), (-.78, -.38, .30, .30, 1.55, 0.),
    (.66, -.52, .30, .28, 1.62, 0.), (-.18, .30, .33, .31, 1.62, 0.), (-.72, .20, .31, .30, 1.10, 0.),
    (.33, .14, .28, .28, 1.30, 0.), (.76, -.04, .32, .30, 1.00, 0.), (-.46, .02, .24, .24, 1.34, 0.),
    (.88, .42, .30, .27, .56, 0.), (.28, .62, .32, .27, .58, 0.), (-.38, .70, .29, .25, .42, 0.),
    (1.08, -.42, .25, .24, .68, 0.), (-1.04, .02, .26, .28, .56, 0.), (.02, .48, .22, .21, .92, 0.),
)
_BIG_COLUMNS = (
    (.02, -.24, .38, .36, 1.35, 0.), (-.42, -.04, .32, .31, 1.02, 0.), (.42, -.30, .29, .29, 1.10, 0.),
    (-.06, .28, .33, .29, .84, 0.), (.45, .22, .31, .30, .66, 0.), (-.56, -.46, .27, .26, .72, 0.),
    (.08, -.66, .30, .25, .86, 0.), (-.52, .44, .29, .26, .48, 0.), (.72, -.04, .24, .26, .46, 0.),
    (.14, .70, .28, .23, .34, 0.), (-.76, .06, .22, .24, .42, 0.),
    # Knobs broken off on top and wedged against the taller blocks.
    (-.28, .16, .20, .18, .30, .72), (.24, .06, .19, .18, .30, .76), (.34, .44, .17, .16, .24, .48),
)


def _columns(m, columns, core, bed, skin, crest):
    rand = m.rng.uniform
    for i, (x, z, rx, rz, h, foot) in enumerate(columns):
        # A joint crosses every other column: a narrow shadowed step part of the way up.
        joint = rand(.42, .70)
        rings = [(0., .96, core), (.14, 1.05, bed), (.88, .93, skin if i % 3 else bed), (1., .70, crest)]
        if i % 2:
            rings[2:2] = [(joint, .98, bed), (joint + .025, .90, core), (joint + .05, 1.0, skin)]
        lean = (rand(-.07, .07) + .05 * x, rand(-.05, .07) + .05 * z)
        m.stone((x, foot, z), (rx, rz), h, rings, 6, rand(-.5, .5), lean,
                (rand(-.30, .30) * rx / max(h, .5), rand(-.34, .14) * rz / max(h, .5)), .13,
                weathering=.05)


def _sand(m):
    """A long weathered ridge, high at the north-east end, with ledges and a dark foot."""
    core, bed, skin, crest, olive = "724932", "bf8e56", "e1b776", "f6d499", "9c8a55"
    rand = m.rng.uniform
    masses = (
        (-.86, .46, .40, .34, .48), (-.46, .24, .48, .44, .80), (-.04, .04, .50, .46, 1.02),
        (.36, -.20, .52, .46, 1.35), (.76, -.44, .38, .37, 1.06), (.50, .30, .37, .33, .60),
        (-.30, -.34, .36, .32, .62), (.98, -.06, .24, .28, .42), (-.04, .50, .34, .26, .40),
    )
    for i, (x, z, rx, rz, h) in enumerate(masses):
        ledge = rand(.34, .58)
        top = olive if i % 3 == 1 else skin
        rings = [(0., .98, core), (.14, 1.06, core), (ledge, .92, bed), (ledge + .03, .80, core),
                 (ledge + .08, .93, skin), (.84, .76, top), (1., .42, crest if i % 2 == 0 else skin)]
        m.stone((x, 0., z), (rx, rz), h, rings, 9, rand(-1., 1.), (rand(-.08, .12), rand(-.14, .04)),
                (.10, -.12), .28, weathering=.16)
    # Knuckles of harder stone standing out of the flanks and crest.
    for x, z, r, h, foot in ((.20, -.20, .17, .30, .96), (.58, -.40, .16, .26, .92), (-.22, .12, .17, .24, .76),
                             (-.62, .36, .15, .22, .50), (.14, .28, .18, .34, .46), (.66, .06, .16, .30, .52),
                             (-.10, -.20, .15, .26, .70), (-.52, -.06, .17, .28, .40)):
        m.stone((x, foot, z), (r, r * .86), h, [(0., 1., bed), (.6, .92, skin), (1., .45, crest)],
                7, rand(-1., 1.), (rand(-.06, .06), rand(-.04, .08)), (.3, .16), .3, weathering=.14)
    m.talus(16, bed, .17)


def placeholder_rock(name, directory):
    """Writes the Placeholders pack's textured big-rock, huge-rock or big-sand-rock."""
    nature = ROOT / "tools" / "models" / "nature"
    if str(nature) not in sys.path:
        sys.path.insert(0, str(nature))
    import surface_rocks as outcrop
    from build_nauvis import GLB

    m = outcrop.Crag(name)
    if name == "big-sand-rock":
        _sand(m)
    else:
        core, bed, skin, crest = "5a4030", "8f6a4b", "b18b66", "d2b38a"
        large = name == "huge-rock"
        m.stone((0., 0., .05), (1.16, .92) if large else (.82, .80), .26 if large else .20,
                [(0., 1., core), (.55, .96, bed), (1., .80, bed)], 13, .2, slope=(.2, .1), fracture=.22)
        _columns(m, _HUGE_COLUMNS if large else _BIG_COLUMNS, core, bed, skin, crest)
        m.talus(20 if large else 16, bed, .19 if large else .17)
    shell, _ = m.finish(outcrop.SHAPES[name], "sediment")
    asset = GLB(name)
    asset.doc["asset"]["generator"] = "Zenith / Surface Rocks"
    asset.surface("nauvis-rock", "sediment", shell, outcrop.texture("sediment"))
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    asset.write(directory / (name + ".glb"))
    print(f"{name:22s}  {len(shell):5d} tris (columns, shipped stone maps)")


# ---------------------------------------------------------------------------
# Builders map, validation & CLI entry point
# ---------------------------------------------------------------------------

BUILDERS = {
    "big-rock": build_big_rock,
    "huge-rock": build_huge_rock,
    "big-sand-rock": build_big_sand_rock,
    "sulfuric-acid-geyser": build_sulfuric_acid_geyser,
    "fluorine-vent": build_fluorine_vent,
}


def _measure_model(m):
    xs, ys, zs = [], [], []
    tris = 0
    swatches = set()
    names = [p.name for p in m.parts]
    assert len(names) == len(set(names)), f"duplicate part names in {m.name}: {names}"
    for p in m.parts:
        assert p.groups, f"empty part {p.name} in {m.name}"
        for _, (verts, idxs) in p.groups.items():
            tris += len(idxs) // 3
            for i in range(0, len(idxs), 3):
                a, b, c = [verts[k][0] for k in idxs[i:i + 3]]
                n = cross(sub(b, a), sub(c, a))
                assert dot(n, n) > 1e-20, f"degenerate tri in {m.name}/{p.name}"
            for pos, n, uv in verts:
                assert abs(dot(n, n) - 1.0) < 1e-4, f"non-unit normal in {m.name}/{p.name}"
                assert all(0.0 <= v <= 1.0 for v in uv), f"bad uv in {m.name}/{p.name}: {uv}"
                swatches.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))
                xs.append(pos[0])
                ys.append(pos[1])
                zs.append(pos[2])
    assert len(swatches) <= MAX_SWATCHES, f"{m.name} uses {len(swatches)} swatches (> {MAX_SWATCHES})"
    lo = (min(xs), min(ys), min(zs))
    hi = (max(xs), max(ys), max(zs))
    return tris, len(swatches), lo, hi


def validate():
    results = {}
    for name, fn in BUILDERS.items():
        m = fn()
        tris, sw, lo, hi = _measure_model(m)
        results[name] = {
            "tris": tris,
            "swatches": sw,
            "size": (hi[0] - lo[0], hi[2] - lo[2], hi[1] - lo[1]),
            "y_range": (lo[1], hi[1]),
        }
    return results


def main(out_dir=PACK):
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        m = fn()
        tris, sw, lo, hi = _measure_model(m)
        sx, sz, h = hi[0] - lo[0], hi[2] - lo[2], hi[1] - lo[1]
        lo_t, hi_t = TRI_TARGETS[name]
        out_path = out_dir / f"{name}.glb"
        m.save(out_path)
        print(
            f"{name:22s}  {tris:5d} tris (target {lo_t}-{hi_t})  {sw:2d} swatches  "
            f"bbox={sx:.2f} x {sz:.2f} x {h:.2f}  y=[{lo[1]:.3f}, {hi[1]:.3f}]"
        )


if __name__ == "__main__":
    # `--placeholders DIR`: the textured rocks the Placeholders pack ships.
    if sys.argv[1:2] == ["--placeholders"]:
        for rock in ("big-rock", "huge-rock", "big-sand-rock"):
            placeholder_rock(rock, sys.argv[2])
    else:
        main(Path(sys.argv[1]) if len(sys.argv) > 1 else PACK)
