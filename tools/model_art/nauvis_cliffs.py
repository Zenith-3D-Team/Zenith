"""Batch 024: Nauvis Cliffs (all 14 active GLB pieces, never cliff-*-old).

Builds dramatic, tall, craggy walls of vertical fractured sedimentary sandstone
pillars matching Factorio 2.1's Nauvis cliff sprites:
  - cliff-sides, cliff-sides-1, cliff-sides-2, cliff-sides-3
  - cliff-outer, cliff-outer-1, cliff-outer-2
  - cliff-inner, cliff-inner-1, cliff-inner-2
  - cliff-exit, cliff-exit-1
  - cliff-entrance, cliff-entrance-1

All 14 pieces share an EXACT canonical 14-point cross-section on every connected
cell edge (verified directly in validate() using model_packs_test.gd's _cliffs()
contract) with zero vertices crossing any connected edge plane (beyond < 0.005).

Coordinates (forge.py Z-up):
  x = East (+X Godot), y = North (-Z Godot), z = Up (+Y Godot).
  cliff-sides runs West (x=-2) to East (x=+2) with steep rock face looking South (-y forge = +Z Godot).
"""
from __future__ import annotations

import json
from math import cos, radians, sin, sqrt, tau
from pathlib import Path
import random
import struct
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import finish  # noqa: E402
import forge  # noqa: E402

DEFAULT_OUT = Path(r"I:\Factorio 3D\art-src\model-review\scratch-batch-024")

HEIGHT = 2.58
BUDGET = 3000
MAX_SWATCHES = 16
EDGE_CLEAR = 0.035  # Strict interior margin so non-joint verts never hit abs(d) < 0.002.
JOINT_LEN = 0.14    # Inward length of the shared canonical collar strip.

# Exact canonical 14-point edge cross-section: (offset r towards face, height z in tiles).
# Ordered back (high-ground foot) -> crest -> steep face -> low-ground scree apron toe.
# Shared verbatim by all 14 pieces on every connected edge (abs(r) <= 1.72 < 2.0).
EDGE_PROFILE = (
    (-1.52, 0.00),  # 0: high-ground back toe
    (-1.26, 0.42),  # 1: lower back slope
    (-0.96, 0.96),  # 2: mid back slope
    (-0.68, 1.56),  # 3: upper back rock face
    (-0.46, 2.04),  # 4: back crest shoulder
    (-0.26, 2.26),  # 5: back crest peak
    ( 0.02, 2.18),  # 6: slight crest saddle / flat-top cap
    ( 0.20, 2.24),  # 7: front rim brow
    ( 0.34, 1.84),  # 8: steep upper rock face
    ( 0.44, 1.24),  # 9: mid rock face (slight forward flare)
    ( 0.62, 0.72),  # 10: lower buttress ledge top
    ( 0.72, 0.34),  # 11: lower buttress step
    ( 1.06, 0.10),  # 12: inner scree apron
    ( 1.72, 0.00),  # 13: outer scree apron toe
)
EDGE_SWATCHES = (
    "cliff_scree",  # 0->1 back foot rubble
    "cliff_rock",   # 1->2 lower back slope
    "cliff_rock",   # 2->3 mid back slope
    "cliff_rock",   # 3->4 upper back face
    "cliff_crest",  # 4->5 back crest shoulder
    "cliff_crest",  # 5->6 crest cap
    "cliff_crest",  # 6->7 front brow cap
    "cliff_rock",   # 7->8 upper front face
    "cliff_rock",   # 8->9 mid front face
    "cliff_rock",   # 9->10 lower face
    "cliff_rock",   # 10->11 lower buttress step
    "cliff_scree",  # 11->12 inner scree apron
    "cliff_scree",  # 12->13 outer scree apron toe
)

CLIFF_SPECS = [
    ("cliff-sides", "sides", 0),
    ("cliff-sides-1", "sides", 1),
    ("cliff-sides-2", "sides", 2),
    ("cliff-sides-3", "sides", 3),
    ("cliff-outer", "outer", 0),
    ("cliff-outer-1", "outer", 1),
    ("cliff-outer-2", "outer", 2),
    ("cliff-inner", "inner", 0),
    ("cliff-inner-1", "inner", 1),
    ("cliff-inner-2", "inner", 2),
    ("cliff-exit", "exit", 0),
    ("cliff-exit-1", "exit", 1),
    ("cliff-entrance", "entrance", 0),
    ("cliff-entrance-1", "entrance", 1),
]


# --- Path & edge-plane math (mirrors tools/models/nature/cliffs.py) ----------------

def _smooth(a, b, x):
    t = min(1.0, max(0.0, (x - a) / (b - a)))
    return t * t * (3.0 - 2.0 * t)


def _path_fn(kind):
    """Returns fn(t in 0..1) -> ((px, py), (tx, ty), scale) in forge (x east, y north)."""
    if kind == "sides":
        return lambda t: ((-2.0 + 4.0 * t, 0.0), (1.0, 0.0), 1.0)
    if kind == "outer":
        def outer(t):
            a = radians(-90.0 + 90.0 * t)
            return ((-2.0 + 2.0 * cos(a), 2.0 + 2.0 * sin(a)), (-sin(a), cos(a)), 1.0)
        return outer
    if kind == "inner":
        def inner(t):
            a = radians(90.0 - 90.0 * t)
            return ((-2.0 + 2.0 * cos(a), -2.0 + 2.0 * sin(a)), (sin(a), -cos(a)), 1.0)
        return inner
    if kind == "exit":
        return lambda t: ((-2.0 + 3.0 * t, 0.0), (1.0, 0.0), 1.0 - _smooth(0.32, 1.0, t))
    if kind == "entrance":
        return lambda t: ((-1.0 + 3.0 * t, 0.0), (1.0, 0.0), _smooth(0.0, 0.68, t))
    raise ValueError(f"Unknown cliff kind: {kind}")


def _path_length(kind):
    return {"sides": 4.0, "outer": 3.141592653589793, "inner": 3.141592653589793,
            "exit": 3.0, "entrance": 3.0}[kind]


def _frame(fn, t, r, z):
    p, tang, _ = fn(t)
    rx, ry = tang[1], -tang[0]
    return (p[0] + rx * r, p[1] + ry * r, z)


def _edge_planes(kind):
    """List of (point_xy, inward_xy) for each connected cell edge of `kind`."""
    fn = _path_fn(kind)
    planes = []
    if kind != "entrance":
        p, tang, _ = fn(0.0)
        planes.append((p, tang))
    if kind != "exit":
        p, tang, _ = fn(1.0)
        planes.append((p, (-tang[0], -tang[1])))
    return planes


def _clamp_pt(pt, planes, margin=EDGE_CLEAR):
    """Clamp forge (x, y, z) strictly inside all connected edge planes."""
    x, y, z = pt
    for (px, py), (ix, iy) in planes:
        d = (x - px) * ix + (y - py) * iy
        if d < margin:
            push = margin - d
            x += ix * push
            y += iy * push
    return (x, y, z)


def _inside_xy(xy, planes, margin):
    x, y = xy
    for (px, py), (ix, iy) in planes:
        if (x - px) * ix + (y - py) * iy < margin:
            return False
    return True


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


def _clamp01(v, lo=0.03, hi=0.97):
    return lo if v < lo else (hi if v > hi else v)


def _strata_uv(pts, n):
    """World-aligned UVs keeping vertical fissures vertical and bedding strata horizontal."""
    if abs(n[2]) >= 0.68:
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        minx, maxx = min(xs), max(xs)
        miny, maxy = min(ys), max(ys)
        sx = max(0.32, maxx - minx)
        sy = max(0.32, maxy - miny)
        return [(_clamp01(0.06 + (p[0] - minx) / sx * 0.88),
                 _clamp01(0.06 + (p[1] - miny) / sy * 0.88)) for p in pts]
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
    spanz = max(0.60, maxz - minz)
    out = []
    for p, u_raw in zip(pts, us):
        u = _clamp01(0.06 + (u_raw - minu) / spanu * 0.88)
        if spanu < 1.1:
            v = _clamp01((p[2] / HEIGHT) * 0.90 + 0.05)
        else:
            v = _clamp01(0.06 + (p[2] - minz) / spanz * 0.88)
        out.append((u, v))
    return out


def _add_face(part, mat, pts, normals=None, uvs=None):
    """Add flat-faceted or custom-normal polygon, emitting clean non-degenerate triangles."""
    if len(pts) < 3:
        return False
    cleaned = []
    for v in pts:
        if not cleaned or sum((v[i] - cleaned[-1][i]) ** 2 for i in range(3)) > 1e-10:
            cleaned.append(v)
    if len(cleaned) >= 2 and sum((cleaned[0][i] - cleaned[-1][i]) ** 2 for i in range(3)) <= 1e-10:
        cleaned.pop()
    if len(cleaned) < 3:
        return False
    nn = _newell(cleaned)
    if nn[0] * nn[0] + nn[1] * nn[1] + nn[2] * nn[2] < 1e-12:
        return False
    n = _unit_safe(nn)
    if normals is not None and len(normals) == len(cleaned):
        norms = [_unit_safe(nv, n) for nv in normals]
    else:
        norms = [n] * len(cleaned)
    uv_list = uvs if (uvs is not None and len(uvs) == len(cleaned)) else _strata_uv(cleaned, n)
    if len(cleaned) == 3:
        if _tri_area2(cleaned[0], cleaned[1], cleaned[2]) >= 1e-6:
            part.face(mat, cleaned, uv=uv_list, normals=norms)
        return True
    for i in range(2, len(cleaned)):
        if _tri_area2(cleaned[0], cleaned[i - 1], cleaned[i]) >= 1e-6:
            part.face(mat, [cleaned[0], cleaned[i - 1], cleaned[i]],
                      uv=[uv_list[0], uv_list[i - 1], uv_list[i]],
                      normals=[norms[0], norms[i - 1], norms[i]])
    return True


def _add_quad(part, mat, a, b, c, d, normals=None):
    """Emit quad (a,b,c,d) as 2 non-degenerate triangles."""
    if normals is not None:
        na, nb, nc, nd = normals
        if _tri_area2(a, b, c) >= 1e-6 and _tri_area2(a, c, d) >= 1e-6:
            n1 = _unit_safe(_newell([a, b, c]))
            uv = _strata_uv([a, b, c, d], n1)
            part.face(mat, [a, b, c], uv=[uv[0], uv[1], uv[2]], normals=[na, nb, nc])
            part.face(mat, [a, c, d], uv=[uv[0], uv[2], uv[3]], normals=[na, nc, nd])
            return
    if _tri_area2(a, b, c) >= 1e-6:
        _add_face(part, mat, [a, b, c])
    if _tri_area2(a, c, d) >= 1e-6:
        _add_face(part, mat, [a, c, d])


def _edge_ring_normals(kind, t):
    """Continuous seam normals on the canonical edge profile (strictly in (right, z) plane)."""
    fn = _path_fn(kind)
    _, tang, _ = fn(t)
    rx, ry = tang[1], -tang[0]
    m = len(EDGE_PROFILE)
    norms = []
    for k in range(m):
        if k == 0:
            dr = EDGE_PROFILE[1][0] - EDGE_PROFILE[0][0]
            dz = EDGE_PROFILE[1][1] - EDGE_PROFILE[0][1]
        elif k == m - 1:
            dr = EDGE_PROFILE[-1][0] - EDGE_PROFILE[-2][0]
            dz = EDGE_PROFILE[-1][1] - EDGE_PROFILE[-2][1]
        else:
            dr = EDGE_PROFILE[k + 1][0] - EDGE_PROFILE[k - 1][0]
            dz = EDGE_PROFILE[k + 1][1] - EDGE_PROFILE[k - 1][1]
        nr, nz = -dz, dr
        if k in (0, m - 1):
            nr, nz = -dz * 0.65, max(0.35, dr)
        norms.append(_unit_safe((rx * nr, ry * nr, nz)))
    return norms


def _facet_swatch(pts, tang_xy, default_mat="cliff_rock", is_cap=False):
    """Physically assign cliff_crest / cliff_rock / cliff_cleft based on true facet orientation!
    Guarantees zero painted 'frosting stripes' — bright sandy crest only on genuinely upward faces,
    deep dark espresso clefts on shadowed steep side flanks facing into crevices."""
    n = _unit_safe(_newell(pts))
    if n[2] >= 0.62:
        return "cliff_crest"
    if is_cap and n[2] >= 0.45:
        return "cliff_crest"
    # Right vector points outward over the low ground (sunlit cliff face direction).
    rx, ry = tang_xy[1], -tang_xy[0]
    face_dot = n[0] * rx + n[1] * ry
    side_dot = abs(n[0] * tang_xy[0] + n[1] * tang_xy[1])
    # Steep side walls turning sharply away from face -> deep vertical cleft shadow!
    if side_dot > 0.66 and n[2] < 0.42:
        return "cliff_cleft"
    if face_dot < 0.15 and n[2] < 0.48:
        return "cliff_cleft"
    return default_mat


def _add_oriented_quad(part, a, b, c, d, tang_xy, default_mat="cliff_rock", is_cap=False):
    mat = _facet_swatch([a, b, c, d], tang_xy, default_mat=default_mat, is_cap=is_cap)
    _add_quad(part, mat, a, b, c, d)


def _add_oriented_tri(part, a, b, c, tang_xy, default_mat="cliff_rock", is_cap=False):
    mat = _facet_swatch([a, b, c], tang_xy, default_mat=default_mat, is_cap=is_cap)
    _add_face(part, mat, [a, b, c])


# --- Curated art-directed variant profiles (inspired directly by nauvis-cliff-refs.png) ---

def _variant_profile(kind, variant):
    if kind == "sides":
        profiles = [
            # 0: High twin shoulders, dramatic deep V-notch left-of-center, broad tall right bastion
            dict(
                seed=101, n_pillars=14,
                env=[(0.0, 0.87), (0.14, 1.03), (0.28, 0.94), (0.39, 0.56),
                     (0.52, 0.94), (0.68, 1.07), (0.85, 0.98), (1.0, 0.87)],
                clefts=[(0.39, 0.10, 0.48), (0.60, 0.06, 0.28), (0.82, 0.06, 0.26)],
                spurs=[(0.18, 0.58, 1.14, 0.64), (0.49, 0.42, 0.98, 0.42),
                       (0.71, 0.64, 1.24, 0.72), (0.88, 0.46, 1.06, 0.48)],
                scree_clusters=[(0.38, 8), (0.63, 7), (0.14, 5), (0.88, 6)],
            ),
            # 1: Deep central-right arch/notch, steep jagged left wall & narrow tall right tower
            dict(
                seed=203, n_pillars=13,
                env=[(0.0, 0.87), (0.17, 1.05), (0.32, 0.98), (0.46, 0.84),
                     (0.58, 0.50), (0.72, 0.92), (0.84, 1.07), (1.0, 0.87)],
                clefts=[(0.25, 0.06, 0.28), (0.58, 0.11, 0.54), (0.76, 0.07, 0.30)],
                spurs=[(0.15, 0.50, 1.08, 0.58), (0.35, 0.56, 1.20, 0.68),
                       (0.81, 0.54, 1.18, 0.64), (0.61, 0.36, 0.90, 0.34)],
                scree_clusters=[(0.24, 6), (0.57, 9), (0.82, 9)],
            ),
            # 2: Sweeping stepped ridge rising left-to-right to lofty asymmetric right-center crest
            dict(
                seed=307, n_pillars=14,
                env=[(0.0, 0.87), (0.14, 0.74), (0.28, 0.88), (0.42, 0.62),
                     (0.56, 0.98), (0.69, 1.08), (0.84, 0.92), (1.0, 0.87)],
                clefts=[(0.22, 0.07, 0.30), (0.42, 0.09, 0.44), (0.79, 0.07, 0.30)],
                spurs=[(0.20, 0.52, 1.12, 0.52), (0.49, 0.62, 1.22, 0.62),
                       (0.70, 0.56, 1.18, 0.70), (0.89, 0.44, 1.00, 0.44)],
                scree_clusters=[(0.18, 7), (0.44, 7), (0.75, 8), (0.90, 5)],
            ),
            # 3: Commanding central monolith flanked by twin sharp notches & guard columns
            dict(
                seed=409, n_pillars=15,
                env=[(0.0, 0.87), (0.14, 0.98), (0.27, 0.58), (0.43, 1.08),
                     (0.56, 1.04), (0.73, 0.56), (0.87, 0.98), (1.0, 0.87)],
                clefts=[(0.27, 0.09, 0.44), (0.50, 0.06, 0.28), (0.73, 0.09, 0.46)],
                spurs=[(0.14, 0.46, 1.04, 0.50), (0.46, 0.66, 1.26, 0.74),
                       (0.61, 0.42, 1.08, 0.48), (0.86, 0.48, 1.06, 0.56)],
                scree_clusters=[(0.27, 8), (0.49, 7), (0.73, 8), (0.12, 4)],
            ),
        ]
        return profiles[variant]

    if kind == "outer":
        profiles = [
            # 0: Broad corner prow with tall central tower, wing notches & SE scree fan
            dict(
                seed=511, n_pillars=12,
                env=[(0.0, 0.87), (0.20, 0.98), (0.36, 0.66), (0.52, 1.07),
                     (0.68, 0.98), (0.82, 0.78), (1.0, 0.87)],
                clefts=[(0.36, 0.09, 0.40), (0.64, 0.07, 0.28)],
                spurs=[(0.22, 0.48, 1.08, 0.54), (0.50, 0.60, 1.26, 0.70),
                       (0.76, 0.48, 1.08, 0.52)],
                scree_clusters=[(0.32, 7), (0.52, 10), (0.75, 7)],
            ),
            # 1: Split-twin tower corner with diagonal cleft & scattered SE boulder trail
            dict(
                seed=613, n_pillars=12,
                env=[(0.0, 0.87), (0.22, 1.04), (0.46, 0.56), (0.64, 1.06),
                     (0.84, 0.96), (1.0, 0.87)],
                clefts=[(0.46, 0.11, 0.50), (0.74, 0.06, 0.28)],
                spurs=[(0.20, 0.48, 1.10, 0.60), (0.59, 0.56, 1.24, 0.68),
                       (0.82, 0.44, 1.06, 0.46)],
                scree_clusters=[(0.22, 6), (0.48, 11), (0.78, 8)],
            ),
            # 2: Armored diagonal bastion with sweeping spire & lower stepped terraces
            dict(
                seed=719, n_pillars=13,
                env=[(0.0, 0.87), (0.18, 0.84), (0.38, 1.00), (0.58, 1.08),
                     (0.76, 0.68), (1.0, 0.87)],
                clefts=[(0.26, 0.07, 0.30), (0.75, 0.09, 0.42)],
                spurs=[(0.24, 0.52, 1.14, 0.56), (0.49, 0.58, 1.24, 0.68),
                       (0.72, 0.48, 1.12, 0.48)],
                scree_clusters=[(0.24, 7), (0.54, 9), (0.78, 7)],
            ),
        ]
        return profiles[variant]

    if kind == "inner":
        profiles = [
            # 0: Concave amphitheater with sharp inward shadows & compact bay scree
            dict(
                seed=821, n_pillars=12,
                env=[(0.0, 0.87), (0.20, 0.98), (0.36, 0.64), (0.52, 1.06),
                     (0.70, 0.98), (0.85, 0.88), (1.0, 0.87)],
                clefts=[(0.36, 0.09, 0.38), (0.62, 0.08, 0.34)],
                spurs=[(0.22, 0.44, 1.02, 0.56), (0.50, 0.50, 1.12, 0.68),
                       (0.76, 0.42, 1.00, 0.50)],
                scree_clusters=[(0.30, 6), (0.52, 8), (0.74, 6)],
            ),
            # 1: Stepped twin-wing bay with dramatic central cleft & mid ledges
            dict(
                seed=929, n_pillars=11,
                env=[(0.0, 0.87), (0.22, 1.04), (0.48, 0.54), (0.72, 1.03),
                     (1.0, 0.87)],
                clefts=[(0.48, 0.11, 0.48), (0.78, 0.07, 0.28)],
                spurs=[(0.22, 0.44, 1.04, 0.60), (0.64, 0.48, 1.10, 0.64),
                       (0.84, 0.36, 0.94, 0.42)],
                scree_clusters=[(0.26, 6), (0.50, 8), (0.76, 6)],
            ),
            # 2: Steep craggy vertical inner wall with narrow splinter columns
            dict(
                seed=1031, n_pillars=13,
                env=[(0.0, 0.87), (0.18, 0.90), (0.34, 1.05), (0.50, 0.72),
                     (0.68, 1.06), (0.86, 0.92), (1.0, 0.87)],
                clefts=[(0.24, 0.07, 0.30), (0.51, 0.09, 0.42), (0.78, 0.07, 0.28)],
                spurs=[(0.26, 0.40, 1.02, 0.52), (0.48, 0.42, 1.06, 0.44),
                       (0.72, 0.46, 1.08, 0.62)],
                scree_clusters=[(0.28, 6), (0.52, 8), (0.72, 6)],
            ),
        ]
        return profiles[variant]

    if kind == "exit":
        profiles = [
            # 0: Full west wall tapering into jagged descending crag spur + boulders
            dict(
                seed=1151, n_pillars=11,
                env=[(0.0, 0.87), (0.18, 1.05), (0.36, 0.96), (0.54, 0.66),
                     (0.70, 0.46), (0.86, 0.22), (1.0, 0.0)],
                clefts=[(0.26, 0.08, 0.36), (0.52, 0.09, 0.40)],
                spurs=[(0.18, 0.52, 1.14, 0.64), (0.44, 0.48, 1.08, 0.50),
                       (0.68, 0.40, 0.86, 0.34)],
                scree_clusters=[(0.22, 6), (0.52, 8), (0.84, 11)],
            ),
            # 1: Notched mid-drop rising briefly into splinter tooth before crumbling to rubble
            dict(
                seed=1259, n_pillars=11,
                env=[(0.0, 0.87), (0.16, 1.02), (0.38, 0.54), (0.56, 0.82),
                     (0.74, 0.42), (0.90, 0.16), (1.0, 0.0)],
                clefts=[(0.38, 0.11, 0.48), (0.64, 0.09, 0.34)],
                spurs=[(0.20, 0.48, 1.08, 0.58), (0.54, 0.46, 1.02, 0.48),
                       (0.74, 0.36, 0.78, 0.30)],
                scree_clusters=[(0.36, 7), (0.62, 8), (0.88, 12)],
            ),
        ]
        return profiles[variant]

    if kind == "entrance":
        profiles = [
            # 0: Low rising prow & scattered scree climbing steeply into canonical east edge
            dict(
                seed=1361, n_pillars=11,
                env=[(0.0, 0.0), (0.14, 0.22), (0.30, 0.48), (0.48, 0.78),
                     (0.66, 0.98), (0.84, 1.05), (1.0, 0.87)],
                clefts=[(0.48, 0.09, 0.36), (0.74, 0.08, 0.36)],
                spurs=[(0.32, 0.40, 0.84, 0.34), (0.56, 0.48, 1.08, 0.52),
                       (0.80, 0.52, 1.14, 0.64)],
                scree_clusters=[(0.14, 11), (0.42, 8), (0.74, 6)],
            ),
            # 1: Double-stepped flat-top terrace ascent into bold vertical east wall
            dict(
                seed=1471, n_pillars=11,
                env=[(0.0, 0.0), (0.12, 0.18), (0.28, 0.44), (0.44, 0.76),
                     (0.62, 0.56), (0.80, 1.04), (1.0, 0.87)],
                clefts=[(0.36, 0.09, 0.34), (0.62, 0.11, 0.48)],
                spurs=[(0.26, 0.38, 0.80, 0.30), (0.46, 0.46, 1.04, 0.48),
                       (0.82, 0.52, 1.14, 0.64)],
                scree_clusters=[(0.14, 12), (0.40, 7), (0.64, 8)],
            ),
        ]
        return profiles[variant]

    raise ValueError(f"Unknown cliff kind: {kind}")


def _interp_env(env, t):
    if t <= env[0][0]:
        return env[0][1]
    if t >= env[-1][0]:
        return env[-1][1]
    for (t0, h0), (t1, h1) in zip(env, env[1:]):
        if t0 <= t <= t1:
            u = (t - t0) / max(1e-6, t1 - t0)
            u = u * u * (3.0 - 2.0 * u)
            return h0 + (h1 - h0) * u
    return env[-1][1]


def _cleft_factor(clefts, t):
    dip = 0.0
    rec = 0.0
    for tc, w, d in clefts:
        dist = abs(t - tc)
        if dist < w:
            k = 1.0 - dist / w
            k = k * k * (3.0 - 2.0 * k)
            dip = max(dip, d * 0.68 * k)
            rec = max(rec, d * k)
    return dip, rec


# --- Geometry builders -------------------------------------------------------------

def _add_ear_clipped_cap(part, ring_pts, outward_normal, mat="cliff_cleft"):
    """Triangulate the concave EDGE_PROFILE 2D polygon cleanly via forge.triangulate()
    so every triangle faces strictly outward with ZERO folded concave slivers!"""
    pts = list(ring_pts)
    nn = _newell(pts)
    if nn[0] * outward_normal[0] + nn[1] * outward_normal[1] + nn[2] * outward_normal[2] < 0.0:
        pts.reverse()
    tris = forge.triangulate(pts, outward_normal)
    for i0, i1, i2 in tris:
        a, b, c = pts[i0], pts[i1], pts[i2]
        if _tri_area2(a, b, c) >= 1e-6:
            _add_face(part, mat, [a, b, c], normals=[outward_normal] * 3)


def _build_core_body(part, kind, prof, rng, planes):
    """Swept watertight ridge body matching EDGE_PROFILE verbatim at connected edges.
    Dips sharply at curated notches so the tall sculpted pillars dominate the skyline."""
    fn = _path_fn(kind)
    L = _path_length(kind)
    has_start = kind != "entrance"
    has_end = kind != "exit"
    t_joint_s = JOINT_LEN / L if has_start else 0.0
    t_joint_e = 1.0 - JOINT_LEN / L if has_end else 1.0

    n_mid = 10
    ts = []
    if has_start:
        ts.append(0.0)
        ts.append(t_joint_s)
    else:
        ts.append(0.0)
    for i in range(1, n_mid):
        ts.append(t_joint_s + (t_joint_e - t_joint_s) * i / n_mid)
    if has_end:
        ts.append(t_joint_e)
        ts.append(1.0)
    else:
        ts.append(1.0)

    rings = []
    ring_seam_info = []
    for idx, t in enumerate(ts):
        on_start_edge = has_start and idx == 0
        on_end_edge = has_end and idx == len(ts) - 1
        on_edge = on_start_edge or on_end_edge
        is_open_tip = (not has_start and idx == 0) or (not has_end and idx == len(ts) - 1)
        s = fn(t)[2]
        if is_open_tip:
            s = 0.0
        if has_start and has_end:
            wob = _smooth(t_joint_s, t_joint_s + 0.14, t) * _smooth(t_joint_e, t_joint_e - 0.14, t)
        elif has_start:
            wob = _smooth(t_joint_s, t_joint_s + 0.14, t)
        else:
            wob = _smooth(t_joint_e, t_joint_e - 0.14, t)

        env_mul = _interp_env(prof["env"], t)
        dip, rec = _cleft_factor(prof["clefts"], t)
        # Drop the core crest noticeably inside deep notches so sky carves real V-notches!
        notch_h = max(0.38, (env_mul - dip * 1.15) / 0.87)
        reach = 0.26 + 0.74 * s if kind in ("exit", "entrance") else 1.0
        ring = []
        for k, (r_base, z_base) in enumerate(EDGE_PROFILE):
            if on_edge:
                pt = _frame(fn, t, r_base, z_base)
            elif is_open_tip:
                pt = _clamp_pt(_frame(fn, t, r_base * 0.22, 0.0), planes, EDGE_CLEAR)
            else:
                r = r_base * reach
                z = z_base
                if 3 <= k <= 10:
                    r += wob * rng.uniform(-0.08, 0.06)
                    if 6 <= k <= 10:
                        r -= wob * rec * 0.85
                    # Tuck core height cleanly inside pillar silhouette and carve notches down.
                    tuck = 1.0 - 0.14 * wob if k in (4, 5, 6, 7) else 1.0
                    z_target = z_base * (1.0 + wob * (notch_h - 1.0) * 0.85) * tuck
                    if kind in ("exit", "entrance"):
                        z_target = z_base * max(0.0, s) * (0.72 + 0.28 * notch_h)
                    z_target *= (1.0 + wob * rng.uniform(-0.05, 0.05))
                    z = min(HEIGHT * 0.94, max(0.08, z_target))
                elif k in (1, 2):
                    r += wob * rng.uniform(-0.09, 0.09)
                    z = z_base * (s if kind in ("exit", "entrance") else (1.0 + wob * (notch_h - 1.0) * 0.55))
                    z *= (1.0 + wob * rng.uniform(-0.08, 0.08))
                elif k in (11, 12):
                    r += wob * rng.uniform(-0.10, 0.12)
                    z = z_base * (0.55 + 0.45 * s)
                else:
                    z = 0.0
                    r += wob * rng.uniform(-0.07, 0.08)
                pt = _clamp_pt(_frame(fn, t, r, max(0.0, z)), planes, EDGE_CLEAR)
            ring.append(pt)
        rings.append(ring)
        if on_start_edge:
            ring_seam_info.append(_edge_ring_normals(kind, 0.0))
        elif on_end_edge:
            ring_seam_info.append(_edge_ring_normals(kind, 1.0))
        else:
            ring_seam_info.append(None)

    m = len(EDGE_PROFILE)
    for i in range(len(rings) - 1):
        a, b = rings[i], rings[i + 1]
        na_ring, nb_ring = ring_seam_info[i], ring_seam_info[i + 1]
        tm = 0.5 * (ts[i] + ts[i + 1])
        _, rec = _cleft_factor(prof["clefts"], tm)
        for k in range(m - 1):
            mat = EDGE_SWATCHES[k]
            if 1 <= i < len(rings) - 2 and 7 <= k <= 10 and rec > 0.10:
                mat = "cliff_cleft"
            elif 1 <= i < len(rings) - 2 and 4 <= k <= 6 and rec > 0.22:
                mat = "cliff_rock"
            q0, q1, q2, q3 = a[k], a[k + 1], b[k + 1], b[k]
            if na_ring is not None or nb_ring is not None:
                fn1 = _unit_safe(_newell([q0, q1, q2, q3]))
                n0 = na_ring[k] if na_ring is not None else fn1
                n1 = na_ring[k + 1] if na_ring is not None else fn1
                n2 = nb_ring[k + 1] if nb_ring is not None else fn1
                n3 = nb_ring[k] if nb_ring is not None else fn1
                _add_quad(part, mat, q0, q1, q2, q3, normals=(n0, n1, n2, n3))
            else:
                _add_quad(part, mat, q0, q1, q2, q3)

    # Strictly outward ear-clipped edge caps (zero folded concave slivers!).
    if has_start:
        _, tang, _ = fn(0.0)
        out_n = (-tang[0], -tang[1], 0.0)
        _add_ear_clipped_cap(part, rings[0], out_n, mat="cliff_cleft")
    if has_end:
        _, tang, _ = fn(1.0)
        out_n = (tang[0], tang[1], 0.0)
        _add_ear_clipped_cap(part, rings[-1], out_n, mat="cliff_cleft")


def _add_sculpted_pillar(part, fn, L, s0, s1, r_back, r_front, h, lean, rng, planes,
                         is_spur=False):
    """Build a dramatic 7-sided faceted sandstone pillar or tapered rock spur.
    Every face chooses its swatch physically from its true outward normal so sunlit vertical
    columns contrast naturally against deep dark espresso vertical clefts and pale sandy tops."""
    s_mid = 0.5 * (s0 + s1) + rng.uniform(-0.18, 0.18) * (s1 - s0)
    w = max(0.16, s1 - s0)
    t_mid = min(1.0, max(0.0, s_mid / L))
    _, tang_xy, _ = fn(t_mid)

    bulge = rng.uniform(0.09, 0.22) if not is_spur else rng.uniform(0.08, 0.18)
    jaw = rng.uniform(-0.08, 0.08)
    # Taper subtly while keeping flat broken Factorio sandstone tops (never needle spikes).
    ins_top = rng.uniform(0.02, 0.08) * w if not is_spur else rng.uniform(0.09, 0.18) * w
    cham = min(h * 0.12, rng.uniform(0.07, 0.14))
    step_jog = rng.uniform(-0.07, 0.06) if h > 1.0 else rng.uniform(-0.04, 0.04)

    hl = min(2.74, h * rng.uniform(0.88, 1.00))
    hr = min(2.74, h * rng.uniform(0.88, 1.00))
    peak_style = rng.random()
    if peak_style < (0.50 if is_spur else 0.42):
        hm = min(2.76, max(hl, hr) * rng.uniform(1.01, 1.05))
    elif peak_style < 0.82:
        hm = min(2.74, 0.5 * (hl + hr) + rng.uniform(-0.03, 0.06) * h)
    else:
        hm = min(2.74, max(hl, hr) * 0.94 + min(hl, hr) * 0.08)
    hb_mul = rng.uniform(0.92, 1.01)

    def pt_at(s, r, z):
        t = min(1.0, max(0.0, s / L))
        return _clamp_pt(_frame(fn, t, r, z), planes, EDGE_CLEAR)

    sl_b, sr_b = s0, s1
    sl_m, sr_m = s0 + ins_top * 0.30, s1 - ins_top * 0.30
    sl_t, sr_t = s0 + ins_top, s1 - ins_top
    sm_b = s_mid
    sm_m = s_mid + rng.uniform(-0.06, 0.06) * w
    sm_t = s_mid + rng.uniform(-0.08, 0.08) * w

    f_l = r_front - jaw
    f_r = r_front + jaw
    f_m = r_front + bulge
    sh_l = 0.50 * r_back + 0.50 * f_l
    sh_r = 0.50 * r_back + 0.50 * f_r

    # Base flare anchors monolith solidly to the ground (y = 0).
    flare = 0.14 if not is_spur else 0.18
    base = [
        pt_at(sl_b, r_back, 0.0),
        pt_at(sr_b, r_back, 0.0),
        pt_at(sr_b + 0.04, sh_r + 0.04, 0.0),
        pt_at(sr_b, f_r + flare, 0.0),
        pt_at(sm_b, f_m + flare + 0.03, 0.0),
        pt_at(sl_b, f_l + flare, 0.0),
        pt_at(sl_b - 0.04, sh_l + 0.04, 0.0),
    ]
    # Two mid-shaft sedimentary fracture jog tiers for richer faceted vertical rock rhythm.
    z_m1_l, z_m1_r, z_m1_m = hl * rng.uniform(0.30, 0.40), hr * rng.uniform(0.30, 0.40), hm * rng.uniform(0.31, 0.41)
    z_m2_l, z_m2_r, z_m2_m = hl * rng.uniform(0.60, 0.72), hr * rng.uniform(0.60, 0.72), hm * rng.uniform(0.62, 0.74)
    j1 = step_jog * 0.65
    j2 = -step_jog * 0.55
    mid1 = [
        pt_at(sl_m, r_back, min(z_m1_l, z_m1_r) * 0.96),
        pt_at(sr_m, r_back, min(z_m1_l, z_m1_r) * 0.96),
        pt_at(sr_m, sh_r + j1 * 0.5, z_m1_r),
        pt_at(sr_m, f_r - lean * 0.28 + j1, z_m1_r),
        pt_at(sm_m, f_m - lean * 0.24 + j1, z_m1_m),
        pt_at(sl_m, f_l - lean * 0.28 + j1, z_m1_l),
        pt_at(sl_m, sh_l + j1 * 0.5, z_m1_l),
    ]
    mid2 = [
        pt_at(sl_m, r_back, min(z_m2_l, z_m2_r) * 0.96),
        pt_at(sr_m, r_back, min(z_m2_l, z_m2_r) * 0.96),
        pt_at(sr_m, sh_r + j2 * 0.5, z_m2_r),
        pt_at(sr_m, f_r - lean * 0.62 + j2, z_m2_r),
        pt_at(sm_m, f_m - lean * 0.56 + j2, z_m2_m),
        pt_at(sl_m, f_l - lean * 0.62 + j2, z_m2_l),
        pt_at(sl_m, sh_l + j2 * 0.5, z_m2_l),
    ]
    # Spurs lean further back into the wall as they climb so they fuse seamlessly into columns!
    top_lean = lean if not is_spur else lean + (r_front - r_back) * rng.uniform(0.28, 0.46)
    top = [
        pt_at(sl_t, r_back, hl * hb_mul),
        pt_at(sr_t, r_back, hr * hb_mul),
        pt_at(sr_t, sh_r - top_lean * 0.42, hr - cham * 0.55),
        pt_at(sr_t, f_r - top_lean, hr - cham),
        pt_at(sm_t, f_m - top_lean * 0.92, hm - cham),
        pt_at(sl_t, f_l - top_lean, hl - cham),
        pt_at(sl_t, sh_l - top_lean * 0.42, hl - cham * 0.55),
    ]
    cap = [
        pt_at(sl_t, r_back, hl * hb_mul),
        pt_at(sr_t, r_back, hr * hb_mul),
        pt_at(sr_t, sh_r - top_lean * 0.48, hr - cham * 0.14),
        pt_at(sr_t, f_r - top_lean - cham * 0.52, hr),
        pt_at(sm_t, f_m - top_lean * 0.92 - cham * 0.48, hm),
        pt_at(sl_t, f_l - top_lean - cham * 0.52, hl),
        pt_at(sl_t, sh_l - top_lean * 0.48, hl - cham * 0.14),
    ]

    for k in range(7):
        kn = (k + 1) % 7
        _add_oriented_quad(part, base[kn], base[k], mid1[k], mid1[kn], tang_xy)
        _add_oriented_quad(part, mid1[kn], mid1[k], mid2[k], mid2[kn], tang_xy)
        _add_oriented_quad(part, mid2[kn], mid2[k], top[k], top[kn], tang_xy)

    # Slanted chamfered brow — physically shaded (cliff_rock if steep, cliff_crest only if flat!)
    for k in (2, 3, 4, 5):
        kn = (k + 1) % 7
        _add_oriented_quad(part, top[kn], top[k], cap[k], cap[kn], tang_xy)

    cx = sum(p[0] for p in cap) / 7.0
    cy = sum(p[1] for p in cap) / 7.0
    cz = sum(p[2] for p in cap) / 7.0 + rng.uniform(0.01, 0.07) * (1.2 if is_spur else 1.0)
    center = _clamp_pt((cx, cy, cz), planes, EDGE_CLEAR)
    for k in range(7):
        kn = (k + 1) % 7
        _add_oriented_tri(part, center, cap[kn], cap[k], tang_xy,
                          default_mat="cliff_rock", is_cap=True)


def _add_angular_boulder(part, center, rx, ry, rz, mat, rng, planes, cap_mat=None):
    """Sharp flat-faceted angular rock boulder (18 tris) — never rounded."""
    cx, cy, cz = center
    yaw = rng.uniform(0.0, tau)
    cyw, syw = cos(yaw), sin(yaw)

    def xform(lx, ly, lz):
        wx = cx + (lx * cyw - ly * syw)
        wy = cy + (lx * syw + ly * cyw)
        wz = max(0.0, cz + lz)
        return _clamp_pt((wx, wy, wz), planes, EDGE_CLEAR)

    n_sides = 6
    bot_ring = []
    mid_ring = []
    for i in range(n_sides):
        a = tau * i / n_sides + rng.uniform(-0.22, 0.22)
        rb = rng.uniform(0.75, 1.12)
        rm = rng.uniform(0.84, 1.18)
        bot_ring.append(xform(cos(a) * rx * rb, sin(a) * ry * rb, -rz * 0.06))
        mid_ring.append(xform(cos(a) * rx * rm, sin(a) * ry * rm, rz * rng.uniform(0.42, 0.78)))
    top_pt = xform(rng.uniform(-0.24, 0.24) * rx, rng.uniform(-0.24, 0.24) * ry, rz)

    for i in range(n_sides):
        j = (i + 1) % n_sides
        side_mat = "cliff_cleft" if (i % 3 == 0 and mat == "cliff_rock") else mat
        _add_quad(part, side_mat, bot_ring[i], bot_ring[j], mid_ring[j], mid_ring[i])
        top_n = _unit_safe(_newell([mid_ring[i], mid_ring[j], top_pt]))
        tmat = "cliff_crest" if (top_n[2] > 0.68 and cap_mat == "cliff_crest") else mat
        _add_face(part, tmat, [mid_ring[i], mid_ring[j], top_pt])


def _add_crest_slab(part, center, sx, sy, sz, yaw, tilt, rng, planes, tang_xy):
    """Broken tilted flat-top sandstone slab along the high-ground rim."""
    cx, cy, cz = center
    c, s = cos(yaw), sin(yaw)
    n_sides = 6
    bot, top = [], []
    for i in range(n_sides):
        a = tau * i / n_sides + rng.uniform(-0.18, 0.18)
        rad = rng.uniform(0.78, 1.16)
        lx, ly = cos(a) * sx * rad, sin(a) * sy * rad
        wx = cx + (lx * c - ly * s)
        wy = cy + (lx * s + ly * c)
        z_tilt = tilt * (lx / max(0.1, sx))
        bot.append(_clamp_pt((wx, wy, max(0.0, cz - sz * 0.85)), planes, EDGE_CLEAR))
        top.append(_clamp_pt((wx * 0.99 + cx * 0.01, wy * 0.99 + cy * 0.01,
                              max(0.06, cz + sz * rng.uniform(0.65, 0.96) + z_tilt)),
                             planes, EDGE_CLEAR))
    for i in range(n_sides):
        j = (i + 1) % n_sides
        _add_oriented_quad(part, bot[i], bot[j], top[j], top[i], tang_xy)
    tc = _clamp_pt((cx, cy, max(0.10, cz + sz * 0.94)), planes, EDGE_CLEAR)
    for i in range(n_sides):
        j = (i + 1) % n_sides
        _add_oriented_tri(part, tc, top[i], top[j], tang_xy, default_mat="cliff_crest", is_cap=True)


def _add_back_rib(part, fn, t, r_base, r_top, w, h, rng, planes):
    """Rugged angular rock rib along the high-ground back slope so 360-degree views read rocky."""
    p, tang, _ = fn(t)
    rx, ry = tang[1], -tang[0]
    cx0, cy0 = p[0] + rx * r_base, p[1] + ry * r_base
    cx1, cy1 = p[0] + rx * r_top, p[1] + ry * r_top
    tx, ty = tang[0] * w * 0.5, tang[1] * w * 0.5
    b_l = _clamp_pt((cx0 - tx, cy0 - ty, 0.0), planes, EDGE_CLEAR)
    b_m = _clamp_pt((cx0 + rx * (-0.18), cy0 + ry * (-0.18), 0.0), planes, EDGE_CLEAR)
    b_r = _clamp_pt((cx0 + tx, cy0 + ty, 0.0), planes, EDGE_CLEAR)
    t_l = _clamp_pt((cx1 - tx * 0.72, cy1 - ty * 0.72, h * 0.86), planes, EDGE_CLEAR)
    t_m = _clamp_pt((cx1 + rx * (-0.08), cy1 + ry * (-0.08), h), planes, EDGE_CLEAR)
    t_r = _clamp_pt((cx1 + tx * 0.72, cy1 + ty * 0.72, h * 0.82), planes, EDGE_CLEAR)
    _add_oriented_quad(part, b_l, b_m, t_m, t_l, tang, default_mat="cliff_rock")
    _add_oriented_quad(part, b_m, b_r, t_r, t_m, tang, default_mat="cliff_rock")
    _add_oriented_tri(part, t_l, t_m, t_r, tang, default_mat="cliff_crest", is_cap=True)
    # Close side flanks back into ridge
    _add_face(part, "cliff_cleft", [b_r, t_r, _clamp_pt((cx1 + tx * 0.72 - rx * 0.25, cy1 + ty * 0.72 - ry * 0.25, h * 0.5), planes, EDGE_CLEAR)])
    _add_face(part, "cliff_cleft", [b_l, _clamp_pt((cx1 - tx * 0.72 - rx * 0.25, cy1 - ty * 0.72 - ry * 0.25, h * 0.5), planes, EDGE_CLEAR), t_l])


def build_cliff(kind, variant=0):
    """Build one Nauvis cliff piece as a forge.Model."""
    if kind not in ("sides", "outer", "inner", "exit", "entrance"):
        raise ValueError(f"Unknown cliff kind: {kind}")
    name = f"cliff-{kind}" if variant == 0 else f"cliff-{kind}-{variant}"
    prof = _variant_profile(kind, variant)
    rng = random.Random(prof["seed"])
    fn = _path_fn(kind)
    L = _path_length(kind)
    planes = _edge_planes(kind)

    model = forge.Model(name)
    body = model.body

    # 1. Continuous watertight core ridge body matching exact canonical edge cross-sections.
    _build_core_body(body, kind, prof, rng, planes)

    # 2. Hero vertical fractured sandstone pillars standing tightly shoulder-to-shoulder.
    has_start = kind != "entrance"
    has_end = kind != "exit"
    s_start = EDGE_CLEAR + 0.01 if has_start else 0.28
    s_end = L - (EDGE_CLEAR + 0.01) if has_end else L - 0.28
    span = s_end - s_start
    n_p = prof["n_pillars"]
    raw_ws = [rng.uniform(0.62, 1.44) for _ in range(n_p)]
    sum_w = sum(raw_ws)
    s_cursor = s_start
    for i, rw in enumerate(raw_ws):
        pw = span * rw / sum_w
        s0 = s_cursor
        s1 = s_cursor + pw
        s_cursor = s1
        gap = rng.uniform(0.012, 0.048) if i < n_p - 1 else 0.0
        ps0 = s0 + (0.008 if i > 0 else 0.0)
        ps1 = max(ps0 + 0.14, s1 - gap)
        tm = 0.5 * (ps0 + ps1) / L
        scale_t = fn(tm)[2]
        if scale_t < 0.15:
            continue
        env_m = _interp_env(prof["env"], tm)
        dip, rec = _cleft_factor(prof["clefts"], tm)
        h = HEIGHT * max(0.20, (env_m - dip * 0.92) * (0.95 + rng.uniform(-0.08, 0.10)))
        if kind in ("exit", "entrance"):
            h = min(h, HEIGHT * max(0.18, env_m * rng.uniform(0.95, 1.10)))
        # Keep edge-shoulder pillars framing smoothly into the canonical edge height (~2.24).
        if (has_start and i == 0) or (has_end and i == n_p - 1):
            h = min(2.38, max(2.12, h))
        reach = (0.30 + 0.70 * scale_t) if kind in ("exit", "entrance") else 1.0
        r_back = -0.34 * reach
        r_front = (rng.uniform(0.48, 0.72) - rec * 0.50) * reach
        lean = rng.uniform(0.16, 0.30) * reach
        _add_sculpted_pillar(body, fn, L, ps0, ps1, r_back, r_front, h, lean, rng, planes,
                             is_spur=False)

    # 3. Sculpted leaning forward rock spurs/buttresses fused into the main wall.
    for t_b, w_b, r_out, h_frac in prof["spurs"]:
        sc = fn(t_b)[2]
        if sc < 0.22:
            continue
        reach = (0.30 + 0.70 * sc) if kind in ("exit", "entrance") else 1.0
        sb = t_b * L
        ps0 = max(s_start + 0.04, sb - w_b * 0.5)
        ps1 = min(s_end - 0.04, sb + w_b * 0.5)
        if ps1 - ps0 < 0.20:
            continue
        bh = HEIGHT * h_frac * (0.88 + rng.uniform(0.0, 0.18))
        if kind in ("exit", "entrance"):
            bh *= (0.42 + 0.58 * sc)
        _add_sculpted_pillar(body, fn, L, ps0, ps1, 0.16 * reach, r_out * reach, bh,
                             rng.uniform(0.08, 0.16) * reach, rng, planes,
                             is_spur=True)

    # 4. Broken flat-top crest cap slabs along the high-ground rim (r ~ -0.78..-0.28).
    n_crest = 9 if kind == "sides" else 7
    for i in range(n_crest):
        tc = 0.08 + 0.84 * (i + rng.uniform(0.15, 0.85)) / n_crest
        sc = fn(tc)[2]
        if sc < 0.28:
            continue
        env_m = _interp_env(prof["env"], tc)
        dip, _ = _cleft_factor(prof["clefts"], tc)
        if env_m < 0.34 or dip > 0.12:
            continue
        reach = (0.30 + 0.70 * sc) if kind in ("exit", "entrance") else 1.0
        r_c = rng.uniform(-0.74, -0.34) * reach
        z_c = min(2.22, HEIGHT * env_m * rng.uniform(0.52, 0.72) * (0.55 + 0.45 * sc if kind in ("exit", "entrance") else 1.0))
        sx = rng.uniform(0.22, 0.36)
        sy = rng.uniform(0.18, 0.30)
        sz = rng.uniform(0.18, 0.36)
        pos = _frame(fn, tc, r_c, z_c)
        if _inside_xy((pos[0], pos[1]), planes, max(sx, sy) * 0.95 + EDGE_CLEAR):
            _add_crest_slab(body, pos, sx, sy, sz, rng.uniform(0.0, tau),
                            rng.uniform(-0.10, 0.10), rng, planes, fn(tc)[1])

    # 5. Back high-ground rock ribs so rear/high-ground views look sculpted and craggy.
    n_ribs = 6 if kind == "sides" else 4
    for i in range(n_ribs):
        tr = 0.12 + 0.76 * (i + rng.uniform(0.15, 0.85)) / n_ribs
        sc = fn(tr)[2]
        if sc < 0.35:
            continue
        env_m = _interp_env(prof["env"], tr)
        if env_m < 0.35:
            continue
        w_r = rng.uniform(0.42, 0.68)
        if _inside_xy(_frame(fn, tr, -1.25, 0.0)[:2], planes, w_r * 0.5 + EDGE_CLEAR):
            _add_back_rib(body, fn, tr, -1.32, -0.58, w_r, HEIGHT * env_m * rng.uniform(0.50, 0.68), rng, planes)

    # 6. Rich angular talus / scree boulders tumbling onto the low-ground apron (+ back rubble).
    for tc, count in prof["scree_clusters"]:
        for _ in range(count):
            t = min(0.97, max(0.03, tc + rng.uniform(-0.11, 0.11)))
            sc = fn(t)[2]
            if kind in ("exit", "entrance") and sc < 0.14:
                r = rng.uniform(-0.38, 1.05)
            else:
                r_max = 1.64 if kind != "inner" else 1.56
                r = rng.uniform(0.84, r_max) * ((0.35 + 0.65 * sc) if kind in ("exit", "entrance") else 1.0)
            size = rng.uniform(0.09, 0.25)
            pos = _frame(fn, t, r, 0.0)
            if _inside_xy((pos[0], pos[1]), planes, size * 1.25 + EDGE_CLEAR):
                bmat = "cliff_scree" if rng.random() < 0.68 else "cliff_rock"
                cap_m = "cliff_crest" if (size > 0.13 and rng.random() < 0.40) else bmat
                _add_angular_boulder(body, pos, size * rng.uniform(0.95, 1.40),
                                     size * rng.uniform(0.82, 1.28),
                                     size * rng.uniform(0.58, 1.18),
                                     bmat, rng, planes, cap_mat=cap_m)

    n_back = 7 if kind == "sides" else 5
    for i in range(n_back):
        tb = 0.09 + 0.82 * (i + rng.uniform(0.1, 0.9)) / n_back
        sc = fn(tb)[2]
        if sc < 0.28:
            continue
        size = rng.uniform(0.09, 0.19)
        pos = _frame(fn, tb, rng.uniform(-1.42, -1.00), 0.0)
        if _inside_xy((pos[0], pos[1]), planes, size * 1.25 + EDGE_CLEAR):
            _add_angular_boulder(body, pos, size * 1.28, size * 1.06, size * 0.72,
                                 "cliff_scree", rng, planes, cap_mat="cliff_crest")

    return model


def build_all_cliffs():
    """Return list of all 14 Nauvis cliff forge.Models."""
    return [build_cliff(kind, variant) for _, kind, variant in CLIFF_SPECS]


# --- Validation (exact model_packs_test.gd _cliffs() seam parity) ----------------

def _read_glb_points(path):
    raw = Path(path).read_bytes()
    magic, version, _ = struct.unpack_from("<4sII", raw, 0)
    assert magic == b"glTF" and version == 2, f"Bad GLB header in {path}"
    offset = 12
    doc = None
    bin_chunk = b""
    while offset < len(raw):
        size, chunk = struct.unpack_from("<I4s", raw, offset)
        payload = raw[offset + 8:offset + 8 + size]
        if chunk == b"JSON":
            doc = json.loads(payload)
        elif chunk == b"BIN\x00":
            bin_chunk = payload
        offset += 8 + size
    pts = []
    for node in doc["nodes"]:
        if "mesh" not in node:
            continue
        tx, ty, tz = node.get("translation", [0.0, 0.0, 0.0])
        mesh = doc["meshes"][node["mesh"]]
        for prim in mesh["primitives"]:
            acc = doc["accessors"][prim["attributes"]["POSITION"]]
            bv = doc["bufferViews"][acc["bufferView"]]
            start = bv.get("byteOffset", 0) + acc.get("byteOffset", 0)
            count = acc["count"]
            vals = struct.unpack_from(f"<{count * 3}f", bin_chunk, start)
            for i in range(0, len(vals), 3):
                pts.append((vals[i] + tx, vals[i + 1] + ty, vals[i + 2] + tz))
    return pts


def _verify_model(m, kind):
    tris = 0
    swatches = set()
    # Expected outward cap normals in Godot coords (x, y up, z south)
    cap_checks = []
    if kind != "entrance":
        cap_checks.append((0, -2.0, 1.0, (-1.0, 0.0, 0.0)))
    if kind in ("sides", "entrance"):
        cap_checks.append((0, 2.0, -1.0, (1.0, 0.0, 0.0)))
    elif kind == "outer":
        cap_checks.append((2, -2.0, 1.0, (0.0, 0.0, -1.0)))
    elif kind == "inner":
        cap_checks.append((2, 2.0, -1.0, (0.0, 0.0, 1.0)))

    for p in m.parts:
        for verts, idxs in p.groups.values():
            tris += len(idxs) // 3
            for i in range(0, len(idxs), 3):
                a, na, _ = verts[idxs[i]]
                b, nb, _ = verts[idxs[i + 1]]
                c, nc, _ = verts[idxs[i + 2]]
                ux, uy, uz = b[0] - a[0], b[1] - a[1], b[2] - a[2]
                vx, vy, vz = c[0] - a[0], c[1] - a[1], c[2] - a[2]
                cx = uy * vz - uz * vy
                cy = uz * vx - ux * vz
                cz = ux * vy - uy * vx
                area = sqrt(cx * cx + cy * cy + cz * cz)
                assert area > 1e-6, f"degenerate tri in {m.name}/{p.name} (area={area})"
                # Check edge-cap triangles point strictly outward (never hollow/flipped!).
                for axis, pval, _, out_n in cap_checks:
                    if (abs(a[axis] - pval) < 0.002 and abs(b[axis] - pval) < 0.002
                            and abs(c[axis] - pval) < 0.002):
                        dot_out = (na[0] * out_n[0] + na[1] * out_n[1] + na[2] * out_n[2])
                        assert dot_out > 0.99, (
                            f"Flipped edge cap normal in {m.name} plane ({axis}={pval}): n={na}, want={out_n}"
                        )
            for pos, n, uv in verts:
                assert abs(n[0] * n[0] + n[1] * n[1] + n[2] * n[2] - 1.0) < 1e-4, \
                    f"non-unit normal in {m.name}/{p.name}: {n}"
                assert 0.0 <= uv[0] <= 1.0 and 0.0 <= uv[1] <= 1.0, \
                    f"bad uv in {m.name}/{p.name}: {uv}"
                swatches.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))
    assert len(swatches) <= MAX_SWATCHES, f"{m.name} uses {len(swatches)} swatches (> {MAX_SWATCHES})"
    assert tris <= BUDGET, f"{m.name} has {tris} tris (> budget {BUDGET})"
    return tris, len(swatches)


def validate(out_dir=DEFAULT_OUT, export=True):
    """Build (and optionally export) all 14 GLBs and verify geometry + EXACT
    model_packs_test.gd _cliffs() edge-seam parity."""
    out_dir = Path(out_dir)
    if export:
        out_dir.mkdir(parents=True, exist_ok=True)
    starts = (0, -2.0, 1.0, 2, 1.0)
    ends = {
        "sides": (0, 2.0, -1.0, 2, 1.0),
        "entrance": (0, 2.0, -1.0, 2, 1.0),
        "outer": (2, -2.0, 1.0, 0, 1.0),
        "inner": (2, 2.0, -1.0, 0, -1.0),
    }

    models = build_all_cliffs()
    canonical = None
    max_beyond_all = 0.0
    results = {}

    for (name, kind, _), m in zip(CLIFF_SPECS, models):
        assert m.name == name, f"Expected name {name}, got {m.name}"
        tris, sw = _verify_model(m, kind)
        if export:
            glb_path = out_dir / f"{name}.glb"
            m.save(glb_path)
            pts = _read_glb_points(glb_path)
        else:
            pts = [v[0] for p in m.parts for verts, _ in p.groups.values() for v in verts]

        edges = []
        if kind != "entrance":
            edges.append(starts)
        if kind in ends:
            edges.append(ends[kind])
        edge_counts = []
        max_beyond = 0.0
        for e in edges:
            section = set()
            beyond = 0.0
            for v in pts:
                d = (v[e[0]] - e[1]) * e[2]
                if -d > beyond:
                    beyond = -d
                if abs(d) < 0.002:
                    section.add(f"{v[e[3]] * e[4]:.2f},{v[1]:.2f}")
            slist = sorted(section)
            if canonical is None:
                canonical = slist
            assert slist == canonical and len(slist) >= 10, (
                f"Edge seam mismatch on {name} edge={e}: got {len(slist)} pts {slist} vs canonical {canonical}"
            )
            assert beyond < 0.005, f"{name} extends past edge {e} by {beyond:.4f}"
            edge_counts.append(len(slist))
            max_beyond = max(max_beyond, beyond)

        max_beyond_all = max(max_beyond_all, max_beyond)
        lo_y = min(v[1] for v in pts)
        hi_y = max(v[1] for v in pts)
        results[name] = {
            "tris": tris,
            "swatches": sw,
            "edge_pts": edge_counts,
            "max_beyond": max_beyond,
            "min_y": lo_y,
            "max_y": hi_y,
        }

    return {
        "models": results,
        "canonical_count": len(canonical) if canonical else 0,
        "canonical": canonical,
        "max_beyond": max_beyond_all,
    }


def main():
    out_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_OUT
    report = validate(out_dir=out_dir, export=True)
    for name, info in report["models"].items():
        print(f"{name:18s}  {info['tris']:4d}/{BUDGET} tris  {info['swatches']:2d} sw  "
              f"y=[{info['min_y']:+.3f},{info['max_y']:.2f}]  "
              f"seam={info['edge_pts']}  beyond={info['max_beyond']:.4f}")
    print(f"OK: 14 cliffs exported to {out_dir} | canonical seam={report['canonical_count']} pts | "
          f"max_beyond={report['max_beyond']:.4f}")
    print("Canonical:", report["canonical"])


if __name__ == "__main__":
    main()
