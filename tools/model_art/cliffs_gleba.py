"""Batch 028: Gleba Cliffs (5 Space Age GLB pieces).

Builds damp, mossy, horizontally layered olive-shale ledges wrapped in gnarled,
twisting, branching ochre-orange roots matching Factorio 2.1's Gleba cliff sprites:
  - cliff-gleba-sides
  - cliff-gleba-outer
  - cliff-gleba-inner
  - cliff-gleba-exit
  - cliff-gleba-entrance

All 5 pieces share an EXACT canonical 14-point stepped-shale cross-section on every
connected cell edge (verified directly in validate() using model_packs_test.gd's
_cliffs() edge planes and cross-section contract) with zero vertices crossing any
connected edge plane (max_beyond == 0.0000).

Coordinates (forge.py Z-up):
  x = East (+X Godot), y = North (-Z Godot), z = Up (+Y Godot).
  cliff-gleba-sides runs West (x=-2) to East (x=+2) with stepped shale ledges and
  sprawling root tendrils facing South (-y forge = +Z Godot).
"""
from __future__ import annotations

import json
from math import cos, pi, radians, sin, sqrt, tau
from pathlib import Path
import random
import struct
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import finish  # noqa: E402
import forge  # noqa: E402

DEFAULT_OUT = Path(r"I:\Factorio 3D\art-src\model-review\scratch-batch-028")

HEIGHT = 2.18
BUDGET = 3000
MAX_SWATCHES = 16
EDGE_CLEAR = 0.035  # Strict interior margin so non-joint verts never hit abs(d) < 0.002.
JOINT_LEN = 0.14    # Inward length of the shared canonical collar strip.

# Exact canonical 14-point stepped-shale cross-section: (offset r towards face, height z).
# Broader, lower, horizontally terraced profile distinct from Nauvis's vertical spires.
# Ordered back (high-ground foot) -> mossy crest -> stepped shale shelves -> damp apron toe.
# Shared verbatim by all 5 Gleba pieces on every connected edge (abs(r) <= 1.72 < 2.0).
EDGE_PROFILE = (
    (-1.54, 0.00),  # 0: high-ground mossy back toe
    (-1.26, 0.34),  # 1: lower back slope
    (-0.96, 0.80),  # 2: back shelf riser
    (-0.70, 1.32),  # 3: upper back shale step
    (-0.46, 1.76),  # 4: back crest shoulder
    (-0.22, 1.94),  # 5: mossy back crest hump
    ( 0.04, 1.88),  # 6: slight crest saddle
    ( 0.24, 1.92),  # 7: front mossy rim lip
    ( 0.36, 1.48),  # 8: upper shale ledge undercut
    ( 0.56, 1.04),  # 9: mid shale shelf face
    ( 0.72, 0.60),  # 10: lower shale shelf riser
    ( 0.90, 0.30),  # 11: damp root-mat step
    ( 1.24, 0.10),  # 12: inner wet scree apron
    ( 1.72, 0.00),  # 13: outer wet scree apron toe
)
EDGE_SWATCHES = (
    "cliff_scree",   # 0->1 back damp soil toe
    "rustic_olive",  # 1->2 lower back slope
    "gleba_rock",    # 2->3 back shale riser
    "gleba_rock",    # 3->4 upper back step
    "moss",          # 4->5 back mossy shoulder
    "moss",          # 5->6 mossy crest cap
    "rustic_olive",  # 6->7 front mossy rim
    "gleba_rock",    # 7->8 upper shale face
    "gleba_rock",    # 8->9 mid shale shelf
    "gleba_cleft",   # 9->10 shadowed lower shelf riser
    "gleba_rock",    # 10->11 lower damp step
    "rustic_olive",  # 11->12 damp olive apron transition
    "cliff_scree",   # 12->13 outer wet scree toe
)

CLIFF_SPECS = [
    ("cliff-gleba-sides", "sides", 0),
    ("cliff-gleba-outer", "outer", 0),
    ("cliff-gleba-inner", "inner", 0),
    ("cliff-gleba-exit", "exit", 0),
    ("cliff-gleba-entrance", "entrance", 0),
]


# --- Path & edge-plane math (mirrors nauvis_cliffs.py / tools/models/nature/cliffs.py) ---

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
        return lambda t: ((-2.0 + 3.0 * t, 0.0), (1.0, 0.0), 1.0 - _smooth(0.28, 1.0, t))
    if kind == "entrance":
        return lambda t: ((-1.0 + 3.0 * t, 0.0), (1.0, 0.0), _smooth(0.0, 0.72, t))
    raise ValueError(f"Unknown cliff kind: {kind}")


def _path_length(kind):
    return {"sides": 4.0, "outer": pi, "inner": pi, "exit": 3.0, "entrance": 3.0}[kind]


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


def _clamp_pt(pt, planes, margin=EDGE_CLEAR, max_extent=2.28):
    """Clamp forge (x, y, z) strictly inside connected edge planes & cell overhang bounds."""
    x, y, z = pt
    for (px, py), (ix, iy) in planes:
        d = (x - px) * ix + (y - py) * iy
        if d < margin:
            push = margin - d
            x += ix * push
            y += iy * push
    if x < -max_extent:
        x = -max_extent
    elif x > max_extent:
        x = max_extent
    if y < -max_extent:
        y = -max_extent
    elif y > max_extent:
        y = max_extent
    return (x, y, max(0.0, z))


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
    """World-aligned UVs keeping horizontal shale strata horizontal & damp cracks vertical."""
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
    spanz = max(0.45, maxz - minz)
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
    """Add polygon with clean unit normals and non-degenerate triangles."""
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


def _add_quad(part, mat, a, b, c, d, normals=None, uvs=None):
    """Emit quad (a,b,c,d) as 2 non-degenerate triangles."""
    if normals is not None:
        na, nb, nc, nd = normals
        if _tri_area2(a, b, c) >= 1e-6 and _tri_area2(a, c, d) >= 1e-6:
            n1 = _unit_safe(_newell([a, b, c]))
            uv = uvs if uvs is not None else _strata_uv([a, b, c, d], n1)
            part.face(mat, [a, b, c], uv=[uv[0], uv[1], uv[2]], normals=[na, nb, nc])
            part.face(mat, [a, c, d], uv=[uv[0], uv[2], uv[3]], normals=[na, nc, nd])
            return
        if _tri_area2(a, b, c) >= 1e-6:
            n1 = _unit_safe(_newell([a, b, c]))
            uv = _strata_uv([a, b, c], n1)
            part.face(mat, [a, b, c], uv=uv, normals=[na, nb, nc])
        if _tri_area2(a, c, d) >= 1e-6:
            n2 = _unit_safe(_newell([a, c, d]))
            uv = _strata_uv([a, c, d], n2)
            part.face(mat, [a, c, d], uv=uv, normals=[na, nc, nd])
        return
    if _tri_area2(a, b, c) >= 1e-6:
        _add_face(part, mat, [a, b, c], uvs=uvs[:3] if uvs else None)
    if _tri_area2(a, c, d) >= 1e-6:
        _add_face(part, mat, [a, c, d], uvs=[uvs[0], uvs[2], uvs[3]] if uvs else None)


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


def _shale_swatch(pts, tang_xy, is_cap=False, undercut=False, prefer_moss=False):
    """Assign Gleba damp mossy shale swatches physically from true facet orientation."""
    n = _unit_safe(_newell(pts))
    if undercut or n[2] < -0.18:
        return "gleba_cleft"
    if n[2] >= 0.62:
        if prefer_moss:
            return "moss"
        return "rustic_olive"
    if is_cap and n[2] >= 0.44:
        return "moss" if prefer_moss else "rustic_olive"
    rx, ry = tang_xy[1], -tang_xy[0]
    face_dot = n[0] * rx + n[1] * ry
    side_dot = abs(n[0] * tang_xy[0] + n[1] * tang_xy[1])
    if side_dot > 0.66 and n[2] < 0.42:
        return "gleba_cleft"
    if face_dot < 0.14 and n[2] < 0.46:
        return "gleba_cleft"
    if n[2] > 0.36:
        return "rustic_olive"
    return "gleba_rock"


def _add_ear_clipped_cap(part, ring_pts, outward_normal, mat="gleba_cleft"):
    """Triangulate the concave EDGE_PROFILE polygon via forge.triangulate(), strictly outward."""
    pts = list(ring_pts)
    nn = _newell(pts)
    if nn[0] * outward_normal[0] + nn[1] * outward_normal[1] + nn[2] * outward_normal[2] < 0.0:
        pts.reverse()
    tris = forge.triangulate(pts, outward_normal)
    for i0, i1, i2 in tris:
        a, b, c = pts[i0], pts[i1], pts[i2]
        if _tri_area2(a, b, c) >= 1e-6:
            _add_face(part, mat, [a, b, c], normals=[outward_normal] * 3)


# --- Art-directed Gleba profiles & surface height estimate -------------------------

def _variant_profile(kind):
    if kind == "sides":
        return dict(
            seed=2801,
            env=[(0.0, 0.88), (0.16, 1.00), (0.34, 0.90), (0.50, 1.02),
                 (0.66, 0.82), (0.82, 0.98), (1.0, 0.88)],
            clefts=[(0.34, 0.08, 0.32), (0.66, 0.09, 0.38)],
            # (t, r, z_top, span_t, depth_r, thickness, tilt_r, moss_top)
            slabs=[
                # Tier 1: interlocking upper crest mossy shale caps fused deep into core
                (0.14, -0.10, 1.94, 1.18, 1.28, 0.56, 0.06, True),
                (0.39, -0.04, 2.02, 1.26, 1.32, 0.60, 0.08, True),
                (0.64, -0.12, 1.92, 1.20, 1.24, 0.54, 0.06, False),
                (0.87, -0.06, 1.96, 1.14, 1.22, 0.56, 0.07, True),
                # Tier 2: wide interlocking overhanging mid shale ledges
                (0.12, 0.24, 1.50, 1.12, 1.14, 0.48, 0.10, False),
                (0.33, 0.32, 1.42, 1.18, 1.16, 0.46, 0.11, True),
                (0.55, 0.26, 1.56, 1.24, 1.20, 0.52, 0.09, False),
                (0.76, 0.30, 1.44, 1.16, 1.14, 0.48, 0.10, True),
                (0.92, 0.22, 1.48, 0.96, 1.04, 0.46, 0.08, False),
                # Tier 3: broad interlocking lower stepped shale shelves
                (0.18, 0.54, 0.98, 1.22, 1.18, 0.48, 0.08, True),
                (0.46, 0.60, 0.90, 1.30, 1.22, 0.50, 0.09, False),
                (0.72, 0.56, 1.00, 1.22, 1.16, 0.48, 0.08, True),
                (0.90, 0.48, 0.92, 0.96, 1.04, 0.44, 0.07, False),
                # Tier 4: apron shale outcrops stepping into wet scree
                (0.16, 0.84, 0.46, 0.98, 0.92, 0.34, 0.06, False),
                (0.42, 0.92, 0.42, 1.00, 0.90, 0.32, 0.06, True),
                (0.68, 0.88, 0.46, 1.02, 0.94, 0.34, 0.05, False),
                (0.88, 0.80, 0.42, 0.84, 0.82, 0.32, 0.06, True),
            ],
            stones=[(0.18, 7), (0.44, 8), (0.70, 8), (0.89, 5)],
        )
    if kind == "outer":
        return dict(
            seed=2819,
            env=[(0.0, 0.88), (0.20, 0.98), (0.44, 1.04), (0.64, 0.88),
                 (0.84, 0.96), (1.0, 0.88)],
            clefts=[(0.32, 0.08, 0.30), (0.66, 0.09, 0.34)],
            slabs=[
                # Tier 1: mossy convex prow crest (fused deep into core)
                (0.18, -0.10, 1.94, 1.12, 1.24, 0.54, 0.07, True),
                (0.48, -0.02, 2.04, 1.26, 1.32, 0.60, 0.09, True),
                (0.80, -0.10, 1.92, 1.10, 1.22, 0.52, 0.07, True),
                # Tier 2: interlocking stepped corner shelves
                (0.17, 0.26, 1.46, 1.04, 1.12, 0.48, 0.10, False),
                (0.45, 0.34, 1.54, 1.18, 1.18, 0.52, 0.11, True),
                (0.74, 0.28, 1.42, 1.06, 1.12, 0.48, 0.10, False),
                # Tier 3: broad protruding lower apron shelves
                (0.22, 0.58, 0.94, 1.10, 1.14, 0.46, 0.09, True),
                (0.51, 0.64, 0.88, 1.22, 1.20, 0.48, 0.09, False),
                (0.78, 0.56, 0.92, 1.08, 1.12, 0.46, 0.08, True),
                # Tier 4: outer corner scree ledges
                (0.27, 0.92, 0.44, 0.92, 0.88, 0.32, 0.06, False),
                (0.54, 0.98, 0.40, 1.00, 0.92, 0.32, 0.06, True),
                (0.79, 0.90, 0.42, 0.88, 0.84, 0.30, 0.06, False),
            ],
            stones=[(0.24, 8), (0.50, 10), (0.76, 8)],
        )
    if kind == "inner":
        return dict(
            seed=2837,
            env=[(0.0, 0.88), (0.20, 0.98), (0.44, 0.86), (0.64, 1.02),
                 (0.84, 0.94), (1.0, 0.88)],
            clefts=[(0.42, 0.09, 0.38), (0.74, 0.08, 0.30)],
            slabs=[
                # Tier 1: concave mossy rim
                (0.20, -0.14, 1.94, 1.08, 1.20, 0.54, 0.06, True),
                (0.50, -0.08, 2.00, 1.18, 1.24, 0.58, 0.07, True),
                (0.80, -0.14, 1.92, 1.06, 1.18, 0.52, 0.06, True),
                # Tier 2: interlocking concave rock ledges
                (0.20, 0.24, 1.46, 0.98, 1.02, 0.46, 0.09, False),
                (0.48, 0.28, 1.40, 1.04, 1.06, 0.48, 0.09, True),
                (0.78, 0.24, 1.48, 0.96, 1.00, 0.46, 0.09, False),
                # Tier 3: lower amphitheater steps
                (0.24, 0.50, 0.94, 0.98, 1.02, 0.44, 0.08, True),
                (0.52, 0.54, 0.88, 1.06, 1.06, 0.46, 0.08, False),
                (0.78, 0.48, 0.94, 0.94, 0.98, 0.44, 0.08, True),
                # Tier 4: bay floor outcrops
                (0.32, 0.80, 0.42, 0.80, 0.82, 0.32, 0.05, False),
                (0.62, 0.78, 0.44, 0.84, 0.82, 0.32, 0.06, True),
            ],
            stones=[(0.26, 7), (0.52, 9), (0.76, 7)],
        )
    if kind == "exit":
        return dict(
            seed=2857,
            env=[(0.0, 0.88), (0.18, 0.98), (0.38, 0.88), (0.56, 0.62),
                 (0.74, 0.34), (0.90, 0.12), (1.0, 0.0)],
            clefts=[(0.30, 0.08, 0.34), (0.56, 0.09, 0.36)],
            slabs=[
                # West full height stepping down toward open east root-tangle nose
                (0.16, -0.04, 1.96, 1.12, 1.24, 0.54, 0.07, True),
                (0.38, 0.00, 1.62, 1.06, 1.14, 0.48, 0.08, True),
                (0.16, 0.28, 1.46, 1.06, 1.10, 0.46, 0.10, False),
                (0.37, 0.30, 1.20, 1.02, 1.04, 0.44, 0.10, True),
                (0.58, 0.18, 0.92, 0.92, 0.96, 0.40, 0.08, False),
                (0.20, 0.60, 0.92, 1.08, 1.10, 0.44, 0.08, True),
                (0.44, 0.52, 0.70, 1.04, 1.02, 0.40, 0.08, False),
                (0.68, 0.28, 0.54, 0.88, 0.86, 0.34, 0.07, True),
                (0.24, 0.90, 0.42, 0.90, 0.86, 0.32, 0.06, False),
                (0.54, 0.70, 0.36, 0.84, 0.78, 0.30, 0.06, True),
            ],
            stones=[(0.22, 7), (0.52, 8), (0.80, 11)],
        )
    if kind == "entrance":
        return dict(
            seed=2879,
            env=[(0.0, 0.0), (0.12, 0.14), (0.28, 0.38), (0.46, 0.66),
                 (0.64, 0.92), (0.82, 1.00), (1.0, 0.88)],
            clefts=[(0.44, 0.09, 0.34), (0.72, 0.08, 0.34)],
            slabs=[
                # Rising stepped nose climbing from open west root-tangle into east wall
                (0.84, -0.04, 1.96, 1.12, 1.24, 0.54, 0.07, True),
                (0.62, 0.00, 1.64, 1.06, 1.14, 0.48, 0.08, True),
                (0.84, 0.28, 1.48, 1.06, 1.10, 0.46, 0.10, False),
                (0.63, 0.30, 1.22, 1.02, 1.04, 0.44, 0.10, True),
                (0.42, 0.18, 0.92, 0.92, 0.96, 0.40, 0.08, False),
                (0.80, 0.60, 0.94, 1.08, 1.10, 0.44, 0.08, True),
                (0.56, 0.52, 0.72, 1.04, 1.02, 0.40, 0.08, False),
                (0.32, 0.28, 0.54, 0.88, 0.86, 0.34, 0.07, True),
                (0.76, 0.90, 0.42, 0.90, 0.86, 0.32, 0.06, False),
                (0.46, 0.70, 0.36, 0.84, 0.78, 0.30, 0.06, True),
            ],
            stones=[(0.18, 11), (0.48, 8), (0.78, 7)],
        )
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
            dip = max(dip, d * 0.60 * k)
            rec = max(rec, d * k)
    return dip, rec


def _surface_z(prof, fn, kind, t, r):
    """Approximate upper surface height of the core + stepped shale face at (t, r),
    so draping ochre roots hug and cling convincingly over rock shelves."""
    s = fn(t)[2]
    env_m = _interp_env(prof["env"], t)
    dip, _ = _cleft_factor(prof["clefts"], t)
    h_scale = (env_m / 0.88) if kind not in ("exit", "entrance") else max(0.0, s) * (0.75 + 0.25 * env_m / 0.88)
    h_scale = max(0.08, h_scale - dip * 0.55)
    reach = (0.28 + 0.72 * s) if kind in ("exit", "entrance") else 1.0
    r_eff = r / max(0.25, reach)
    if r_eff <= EDGE_PROFILE[0][0]:
        return 0.0
    if r_eff >= EDGE_PROFILE[-1][0]:
        return 0.0
    for (r0, z0), (r1, z1) in zip(EDGE_PROFILE, EDGE_PROFILE[1:]):
        if r0 <= r_eff <= r1:
            u = (r_eff - r0) / max(1e-6, r1 - r0)
            return max(0.0, (z0 + (z1 - z0) * u) * h_scale)
    return 0.0


# --- Core watertight ridge body ----------------------------------------------------

def _build_core_body(part, kind, prof, rng, planes):
    """Swept watertight stepped-shale ridge body matching EDGE_PROFILE verbatim on edges."""
    fn = _path_fn(kind)
    L = _path_length(kind)
    has_start = kind != "entrance"
    has_end = kind != "exit"
    t_joint_s = JOINT_LEN / L if has_start else 0.0
    t_joint_e = 1.0 - JOINT_LEN / L if has_end else 1.0

    n_mid = 10
    ts = []
    ts.append(0.0)
    if has_start:
        ts.append(t_joint_s)
    for i in range(1, n_mid):
        ts.append(t_joint_s + (t_joint_e - t_joint_s) * i / n_mid)
    if has_end:
        ts.append(t_joint_e)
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
        shelf_h = max(0.45, (env_mul - dip * 0.90) / 0.88)
        reach = (0.28 + 0.72 * s) if kind in ("exit", "entrance") else 1.0

        ring = []
        for k, (r_base, z_base) in enumerate(EDGE_PROFILE):
            if on_edge:
                pt = _frame(fn, t, r_base, z_base)
            elif is_open_tip:
                pt = _clamp_pt(_frame(fn, t, r_base * 0.18, 0.0), planes, EDGE_CLEAR)
            else:
                r = r_base * reach
                z = z_base
                if 3 <= k <= 10:
                    r += wob * rng.uniform(-0.08, 0.06)
                    if 7 <= k <= 10:
                        # Tuck core face slightly behind the overhanging layered shale shelves!
                        r -= wob * (0.14 + rec * 0.55)
                    tuck = 1.0 - 0.10 * wob if k in (4, 5, 6, 7) else 1.0
                    z_target = z_base * (1.0 + wob * (shelf_h - 1.0) * 0.82) * tuck
                    if kind in ("exit", "entrance"):
                        z_target = z_base * max(0.0, s) * (0.74 + 0.26 * shelf_h)
                    z_target *= (1.0 + wob * rng.uniform(-0.04, 0.04))
                    z = min(HEIGHT * 0.95, max(0.06, z_target))
                elif k in (1, 2):
                    r += wob * rng.uniform(-0.08, 0.08)
                    z = z_base * (s if kind in ("exit", "entrance") else (1.0 + wob * (shelf_h - 1.0) * 0.55))
                    z *= (1.0 + wob * rng.uniform(-0.06, 0.06))
                elif k in (11, 12):
                    r += wob * rng.uniform(-0.10, 0.12)
                    z = z_base * (0.45 + 0.55 * s)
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
            if 1 <= i < len(rings) - 2 and 7 <= k <= 10 and rec > 0.12:
                mat = "gleba_cleft"
            elif 1 <= i < len(rings) - 2 and 4 <= k <= 6 and rec > 0.24:
                mat = "rustic_olive"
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

    if has_start:
        _, tang, _ = fn(0.0)
        _add_ear_clipped_cap(part, rings[0], (-tang[0], -tang[1], 0.0), mat="gleba_cleft")
    if has_end:
        _, tang, _ = fn(1.0)
        _add_ear_clipped_cap(part, rings[-1], (tang[0], tang[1], 0.0), mat="gleba_cleft")


# --- Layered horizontal mossy shale slabs & outcrops -------------------------------

def _add_shale_slab(part, fn, t, r_center, z_top, span_t, depth_r, thickness, tilt_r,
                    moss_top, rng, planes):
    """Broad 6-sided layered horizontal shale ledge with recessed dark undercut skirt
    and subtly tilted mossy flat top."""
    p, tang, _ = fn(t)
    rx, ry = tang[1], -tang[0]
    cx = p[0] + rx * r_center
    cy = p[1] + ry * r_center
    n_sides = 6
    ht = span_t * 0.5
    hr = depth_r * 0.5

    # Local polygon offsets (u along tangent, v along outward right r).
    angles = [tau * i / n_sides + rng.uniform(-0.22, 0.22) for i in range(n_sides)]
    radii = [rng.uniform(0.80, 1.16) for _ in range(n_sides)]
    # Orient outward along path tangent so winding matches outward normals cleanly.
    bot_in, mid_out, top_in = [], [], []
    z_bot_base = max(0.0, z_top - thickness)
    for a, rad in zip(angles, radii):
        lu = cos(a) * ht * rad
        lv = sin(a) * hr * rad
        # Slightly tuck the undercut bottom inward on the face side (+v) for dramatic shelf shadow.
        undercut_v = -0.09 if lv > 0.0 else 0.02
        tilt_dz = -tilt_r * (lv / max(0.1, hr))
        z_lip = max(0.04, z_top - thickness * rng.uniform(0.28, 0.42) + tilt_dz)
        z_cap = max(0.06, z_top + rng.uniform(-0.04, 0.05) + tilt_dz)
        z_bot = max(0.0, z_bot_base + tilt_dz * 0.4)

        wx_b = cx + tang[0] * lu * 0.90 + rx * (lv * 0.88 + undercut_v)
        wy_b = cy + tang[1] * lu * 0.90 + ry * (lv * 0.88 + undercut_v)
        wx_m = cx + tang[0] * lu + rx * lv
        wy_m = cy + tang[1] * lu + ry * lv
        wx_t = cx + tang[0] * lu * 0.93 + rx * lv * 0.92
        wy_t = cy + tang[1] * lu * 0.93 + ry * lv * 0.92

        bot_in.append(_clamp_pt((wx_b, wy_b, z_bot), planes, EDGE_CLEAR))
        mid_out.append(_clamp_pt((wx_m, wy_m, z_lip), planes, EDGE_CLEAR))
        top_in.append(_clamp_pt((wx_t, wy_t, z_cap), planes, EDGE_CLEAR))

    # Undercut recessed dark skirt (gleba_cleft) + stepped rim bevel + flat mossy cap.
    # Note: local (tang, right) is left-handed vs +Z, so j->i gives outward normals!
    for i in range(n_sides):
        j = (i + 1) % n_sides
        q_under = [bot_in[j], bot_in[i], mid_out[i], mid_out[j]]
        _add_quad(part, _shale_swatch(q_under, tang, undercut=True), *q_under)
        q_rim = [mid_out[j], mid_out[i], top_in[i], top_in[j]]
        _add_quad(part, _shale_swatch(q_rim, tang, prefer_moss=moss_top), *q_rim)

    cap_z = max(0.08, z_top + rng.uniform(0.01, 0.06))
    cap_c = _clamp_pt((cx, cy, cap_z), planes, EDGE_CLEAR)
    for i in range(n_sides):
        j = (i + 1) % n_sides
        tri = [cap_c, top_in[j], top_in[i]]
        mat = _shale_swatch(tri, tang, is_cap=True, prefer_moss=moss_top)
        _add_face(part, mat, tri)


def _add_back_shelf(part, fn, t, r_base, r_top, w, h, rng, planes):
    """Low terraced mossy rock rib on the high-ground back slope for 360-degree depth."""
    p, tang, _ = fn(t)
    rx, ry = tang[1], -tang[0]
    cx0, cy0 = p[0] + rx * r_base, p[1] + ry * r_base
    cx1, cy1 = p[0] + rx * r_top, p[1] + ry * r_top
    tx, ty = tang[0] * w * 0.5, tang[1] * w * 0.5
    b_l = _clamp_pt((cx0 - tx, cy0 - ty, 0.0), planes, EDGE_CLEAR)
    b_m = _clamp_pt((cx0 - rx * 0.14, cy0 - ry * 0.14, 0.0), planes, EDGE_CLEAR)
    b_r = _clamp_pt((cx0 + tx, cy0 + ty, 0.0), planes, EDGE_CLEAR)
    t_l = _clamp_pt((cx1 - tx * 0.78, cy1 - ty * 0.78, h * 0.88), planes, EDGE_CLEAR)
    t_m = _clamp_pt((cx1 - rx * 0.06, cy1 - ry * 0.06, h), planes, EDGE_CLEAR)
    t_r = _clamp_pt((cx1 + tx * 0.78, cy1 + ty * 0.78, h * 0.86), planes, EDGE_CLEAR)
    _add_quad(part, "gleba_rock", b_m, b_l, t_l, t_m)
    _add_quad(part, "rustic_olive", b_r, b_m, t_m, t_r)
    _add_face(part, "moss", [t_r, t_m, t_l])
    back_l = _clamp_pt((cx1 - tx * 0.78 - rx * 0.24, cy1 - ty * 0.78 - ry * 0.24, h * 0.45), planes, EDGE_CLEAR)
    back_r = _clamp_pt((cx1 + tx * 0.78 - rx * 0.24, cy1 + ty * 0.78 - ry * 0.24, h * 0.45), planes, EDGE_CLEAR)
    _add_face(part, "gleba_cleft", [b_r, back_r, t_r])
    _add_face(part, "gleba_cleft", [b_l, t_l, back_l])


# --- Gnarled, twisting, branching ochre-orange root network ------------------------

def _emit_root_tube(part, points, radii, n_sides=5, mat="gleba_root"):
    """Emit a smoothly shaded tapered organic root tube with cylindrical UVs so
    gleba_root's bark fibers run lengthwise along each twisting root."""
    if len(points) < 2:
        return
    # Compute smooth parallel-transport-like frames along the polyline.
    dirs = []
    for i in range(len(points) - 1):
        d = (points[i + 1][0] - points[i][0],
             points[i + 1][1] - points[i][1],
             points[i + 1][2] - points[i][2])
        dirs.append(_unit_safe(d, (0.0, -1.0, 0.0)))

    rings = []
    ring_norms = []
    lengths = [0.0]
    for i in range(len(points) - 1):
        dx = points[i + 1][0] - points[i][0]
        dy = points[i + 1][1] - points[i][1]
        dz = points[i + 1][2] - points[i][2]
        lengths.append(lengths[-1] + sqrt(dx * dx + dy * dy + dz * dz))
    total_len = max(0.05, lengths[-1])

    up_ref = (0.0, 0.0, 1.0)
    prev_u = None
    for i, p in enumerate(points):
        if i == 0:
            tvec = dirs[0]
        elif i == len(points) - 1:
            tvec = dirs[-1]
        else:
            tvec = _unit_safe((dirs[i - 1][0] + dirs[i][0],
                               dirs[i - 1][1] + dirs[i][1],
                               dirs[i - 1][2] + dirs[i][2]), dirs[i])
        if prev_u is None:
            ref = up_ref if abs(tvec[2]) < 0.92 else (1.0, 0.0, 0.0)
            uvec = _unit_safe((
                ref[1] * tvec[2] - ref[2] * tvec[1],
                ref[2] * tvec[0] - ref[0] * tvec[2],
                ref[0] * tvec[1] - ref[1] * tvec[0],
            ), (1.0, 0.0, 0.0))
        else:
            # Project previous U perpendicular to current tangent to avoid twisting pops.
            dot_ut = prev_u[0] * tvec[0] + prev_u[1] * tvec[1] + prev_u[2] * tvec[2]
            uvec = _unit_safe((
                prev_u[0] - tvec[0] * dot_ut,
                prev_u[1] - tvec[1] * dot_ut,
                prev_u[2] - tvec[2] * dot_ut,
            ), prev_u)
        prev_u = uvec
        vvec = _unit_safe((
            tvec[1] * uvec[2] - tvec[2] * uvec[1],
            tvec[2] * uvec[0] - tvec[0] * uvec[2],
            tvec[0] * uvec[1] - tvec[1] * uvec[0],
        ), (0.0, 1.0, 0.0))

        rad = radii[i]
        ring = []
        norms = []
        for s in range(n_sides):
            a = tau * s / n_sides
            ca, sa = cos(a), sin(a)
            nx = uvec[0] * ca + vvec[0] * sa
            ny = uvec[1] * ca + vvec[1] * sa
            nz = uvec[2] * ca + vvec[2] * sa
            nrm = _unit_safe((nx, ny, nz))
            ring.append((p[0] + nrm[0] * rad, p[1] + nrm[1] * rad, max(0.0, p[2] + nrm[2] * rad)))
            norms.append(nrm)
        rings.append(ring)
        ring_norms.append(norms)

    for i in range(len(points) - 1):
        v0 = _clamp01(0.04 + (lengths[i] / total_len) * 0.92)
        v1 = _clamp01(0.04 + (lengths[i + 1] / total_len) * 0.92)
        for s in range(n_sides):
            sn = (s + 1) % n_sides
            u0 = _clamp01(0.04 + (s / n_sides) * 0.92)
            u1 = _clamp01(0.04 + ((s + 1) / n_sides) * 0.92)
            a, b = rings[i][s], rings[i][sn]
            c, d = rings[i + 1][sn], rings[i + 1][s]
            na, nb = ring_norms[i][s], ring_norms[i][sn]
            nc, nd = ring_norms[i + 1][sn], ring_norms[i + 1][s]
            _add_quad(part, mat, a, b, c, d,
                      normals=(na, nb, nc, nd),
                      uvs=((u0, v0), (u1, v0), (u1, v1), (u0, v1)))

    # Close base slightly embedded into the rock so no hollow tube end is ever visible.
    base_n = (-dirs[0][0], -dirs[0][1], -dirs[0][2])
    base_c = points[0]
    for s in range(n_sides):
        sn = (s + 1) % n_sides
        _add_face(part, mat, [base_c, rings[0][sn], rings[0][s]], normals=[base_n] * 3)

    # Tapered sharp root tip cone closing the far end cleanly.
    last_dir = dirs[-1]
    tip_len = max(0.04, radii[-1] * 2.2)
    tip = (
        points[-1][0] + last_dir[0] * tip_len,
        points[-1][1] + last_dir[1] * tip_len,
        max(0.0, points[-1][2] + last_dir[2] * tip_len * 0.5),
    )
    for s in range(n_sides):
        sn = (s + 1) % n_sides
        _add_face(part, mat, [rings[-1][s], rings[-1][sn], tip])


def _trace_draping_root(kind, prof, fn, planes, rng, t0, r0, t_end, r_end,
                        r_base, r_tip, n_steps, sway_t, lift_bias, r_min=-0.45, r_max=1.82):
    """Build a surface-hugging twisting gnarled root embedded solidly into the mossy crest
    at u=0 (zero floating pipe elbows!) and draping organically onto the low-ground apron."""
    pts = []
    radii = []
    phase = rng.uniform(0.0, tau)
    freq = rng.uniform(1.3, 2.2)
    for i in range(n_steps + 1):
        u = i / n_steps
        t = t0 + (t_end - t0) * u
        sway = sin(u * tau * freq + phase) * sway_t * sin(u * pi)
        t_cur = min(0.985, max(0.015, t + sway))
        # Smoothly ease r over the mossy brow so the root hugs the rock face instead of kinking.
        r_ease = u * u * (3.0 - 2.0 * u) if r_end > r0 else u
        r_cur = r0 + (r_end - r0) * (0.35 * u + 0.65 * r_ease)
        r_cur += cos(u * tau * freq * 0.9 + phase) * 0.06 * sin(u * pi)
        r_cur = min(r_max, max(r_min, r_cur))
        z_surf = _surface_z(prof, fn, kind, t_cur, r_cur)
        # Organic knotty swell along length (tapers toward tip).
        knot = 1.0 + 0.16 * sin(u * tau * 2.5 + phase) * (1.0 - 0.5 * u)
        rad = (r_base * ((1.0 - u) ** 0.85) + r_tip * u) * knot
        # Embed root origin deep inside the mossy crest / upper shelf; hug tightly down the face!
        if i == 0:
            z = max(rad * 0.5, z_surf - rad * 1.15)
        else:
            embed_in = max(0.0, 1.0 - u * 4.2) * (rad * 1.05)
            hug = lift_bias * sin(min(1.0, u * 1.3) * pi) * (0.55 if r_cur > 1.0 else 1.0)
            # Push slightly proud on the stepped shale face so roots visibly wrap the shelf lips.
            face_bump = 0.16 * sin(u * pi) if (0.14 < u < 0.86) else 0.0
            r_cur = min(r_max, r_cur + face_bump)
            z = max(rad * 0.42, z_surf + hug - embed_in + 0.04 * sin(u * pi))
        pt = _clamp_pt(_frame(fn, t_cur, r_cur, z), planes, EDGE_CLEAR + rad * 1.15)
        if pt[2] < rad * 0.38:
            pt = (pt[0], pt[1], rad * 0.38)
        pts.append(pt)
        radii.append(rad)
    return pts, radii


def _trace_sprawling_root(fn, planes, rng, start_pt, dir_xy, length, r_base, r_tip, n_steps,
                          curl_amp=0.22):
    """Build a gnarled horizontal root creeping outward across wet low-ground mud
    (signature look of cliff-gleba-exit and cliff-gleba-entrance)."""
    pts = [start_pt]
    radii = [r_base]
    dx, dy = _unit_safe((dir_xy[0], dir_xy[1], 0.0), (1.0, 0.0, 0.0))[:2]
    px, py = -dy, dx
    phase = rng.uniform(0.0, tau)
    cur_x, cur_y, cur_z = start_pt
    step_len = length / n_steps
    for i in range(1, n_steps + 1):
        u = i / n_steps
        wiggle = sin(u * tau * 1.45 + phase) * curl_amp * (0.45 + 0.55 * u)
        cur_x += (dx + px * wiggle) * step_len
        cur_y += (dy + py * wiggle) * step_len
        knot = 1.0 + 0.12 * sin(u * tau * 2.2 + phase)
        rad = (r_base * (1.0 - u) + r_tip * u) * knot
        cur_z = max(rad * 0.40, start_pt[2] * ((1.0 - u) ** 1.6) + sin(u * pi * 1.6) * 0.045 * (1.0 - 0.5 * u))
        pt = _clamp_pt((cur_x, cur_y, cur_z), planes, EDGE_CLEAR + rad * 1.15, max_extent=2.18)
        cur_x, cur_y = pt[0], pt[1]
        pts.append(pt)
        radii.append(rad)
    return pts, radii


def _add_branch_fork(part, prof, fn, kind, planes, rng, origin_pt, origin_r, base_dir_xy,
                     length, n_steps=4, r_tip=0.022):
    """Emit a secondary or tertiary forked ochre root tendril clinging outward."""
    ang = rng.uniform(-0.88, 0.88)
    if abs(ang) < 0.28:
        ang = 0.44 if rng.random() < 0.5 else -0.44
    ca, sa = cos(ang), sin(ang)
    bx, by = _unit_safe((base_dir_xy[0], base_dir_xy[1], 0.0), (0.0, -1.0, 0.0))[:2]
    fdx = bx * ca - by * sa
    fdy = bx * sa + by * ca
    pts, radii = _trace_sprawling_root(
        fn, planes, rng, origin_pt, (fdx, fdy), length,
        origin_r * 0.72, r_tip, n_steps=n_steps, curl_amp=0.38,
    )
    _emit_root_tube(part, pts, radii, n_sides=4, mat="gleba_root")
    return pts, radii


def _build_root_network(part, kind, prof, fn, planes, rng):
    """Author gnarled twisting ochre-orange roots tailored to each of the 5 Gleba pieces."""
    r_max = 1.44 if kind == "inner" else 1.72

    if kind == "sides":
        # Crisscrossing tangled ochre web embedded in the mossy crest, wrapping shelves!
        specs = [
            # (t0, r0, t_end, r_end, r_base, r_tip, sway_t)
            (0.09, -0.06, 0.28, 1.56, 0.092, 0.025, 0.09),
            (0.24, -0.02, 0.11, 1.38, 0.078, 0.023, 0.09),
            (0.32, -0.08, 0.50, 1.66, 0.098, 0.025, 0.11),
            (0.46, 0.04, 0.26, 1.28, 0.074, 0.022, 0.09),
            (0.54, -0.06, 0.72, 1.60, 0.096, 0.025, 0.10),
            (0.68, 0.02, 0.48, 1.34, 0.076, 0.023, 0.09),
            (0.76, -0.04, 0.90, 1.56, 0.088, 0.024, 0.09),
            (0.88, 0.00, 0.68, 1.30, 0.074, 0.022, 0.08),
        ]
        n_steps = 7
        for idx, (t0, r0, te, re, rb, rt, sway) in enumerate(specs):
            pts, rads = _trace_draping_root(kind, prof, fn, planes, rng, t0, r0, te, re,
                                            rb, rt, n_steps, sway, lift_bias=0.065, r_max=r_max)
            _emit_root_tube(part, pts, rads, n_sides=5, mat="gleba_root")
            mid_i = 3 if idx % 2 == 0 else 2
            bdir = (pts[mid_i + 1][0] - pts[mid_i][0], pts[mid_i + 1][1] - pts[mid_i][1])
            _add_branch_fork(part, prof, fn, kind, planes, rng, pts[mid_i], rads[mid_i],
                             bdir, rng.uniform(0.48, 0.78), n_steps=3)
            if idx % 2 == 0:
                low_i = 5
                bdir2 = (pts[low_i + 1][0] - pts[low_i][0], pts[low_i + 1][1] - pts[low_i][1])
                _add_branch_fork(part, prof, fn, kind, planes, rng, pts[low_i], rads[low_i],
                                 bdir2, rng.uniform(0.38, 0.58), n_steps=3)

        # Diagonal weaving roots binding the stepped mid-face shale shelves laterally!
        for t0, rm0, t1, rm1 in ((0.12, 0.52, 0.46, 0.94), (0.48, 0.62, 0.86, 0.46), (0.28, 0.96, 0.68, 1.18)):
            pts, rads = _trace_draping_root(kind, prof, fn, planes, rng, t0, rm0, t1, rm1,
                                            0.064, 0.022, 6, 0.05, lift_bias=0.08, r_max=r_max)
            _emit_root_tube(part, pts, rads, n_sides=4, mat="gleba_root")

    elif kind == "outer":
        # Sweeping gnarled roots fanning dramatically outward around the convex SE prow.
        specs = [
            (0.10, -0.04, 0.24, 1.56, 0.090, 0.025, 0.08),
            (0.24, -0.06, 0.36, 1.66, 0.096, 0.025, 0.09),
            (0.36, -0.02, 0.48, 1.72, 0.102, 0.026, 0.10),
            (0.48, -0.06, 0.58, 1.76, 0.104, 0.026, 0.09),
            (0.58, -0.02, 0.70, 1.72, 0.098, 0.025, 0.09),
            (0.70, -0.04, 0.80, 1.64, 0.092, 0.025, 0.09),
            (0.82, -0.02, 0.70, 1.38, 0.078, 0.023, 0.08),
            (0.90, 0.04, 0.78, 1.24, 0.070, 0.022, 0.07),
        ]
        for idx, (t0, r0, te, re, rb, rt, sway) in enumerate(specs):
            pts, rads = _trace_draping_root(kind, prof, fn, planes, rng, t0, r0, te, re,
                                            rb, rt, 7, sway, lift_bias=0.065, r_max=1.78)
            _emit_root_tube(part, pts, rads, n_sides=5, mat="gleba_root")
            mi = 3 if idx % 2 == 0 else 2
            bdir = (pts[mi + 1][0] - pts[mi][0], pts[mi + 1][1] - pts[mi][1])
            _add_branch_fork(part, prof, fn, kind, planes, rng, pts[mi], rads[mi],
                             bdir, rng.uniform(0.50, 0.80), n_steps=4)
            if idx in (2, 3, 4, 5):
                end_d = (pts[-1][0] - pts[-2][0], pts[-1][1] - pts[-2][1])
                _add_branch_fork(part, prof, fn, kind, planes, rng, pts[-2], rads[-2],
                                 end_d, rng.uniform(0.44, 0.68), n_steps=3)

    elif kind == "inner":
        # Roots curling gracefully down into the concave bay and crisscrossing wet inner ledges.
        specs = [
            (0.12, -0.06, 0.28, 1.40, 0.088, 0.025, 0.08),
            (0.28, -0.02, 0.16, 1.34, 0.082, 0.024, 0.08),
            (0.38, -0.06, 0.54, 1.40, 0.094, 0.025, 0.09),
            (0.52, -0.02, 0.36, 1.38, 0.088, 0.024, 0.09),
            (0.62, -0.06, 0.76, 1.40, 0.090, 0.025, 0.08),
            (0.76, -0.02, 0.60, 1.34, 0.082, 0.024, 0.08),
            (0.86, -0.04, 0.80, 1.32, 0.078, 0.023, 0.07),
        ]
        for idx, (t0, r0, te, re, rb, rt, sway) in enumerate(specs):
            pts, rads = _trace_draping_root(kind, prof, fn, planes, rng, t0, r0, te, re,
                                            rb, rt, 7, sway, lift_bias=0.065, r_max=1.46)
            _emit_root_tube(part, pts, rads, n_sides=5, mat="gleba_root")
            mi = 3 if idx % 2 == 0 else 2
            bdir = (pts[mi + 1][0] - pts[mi][0], pts[mi + 1][1] - pts[mi][1])
            _add_branch_fork(part, prof, fn, kind, planes, rng, pts[mi], rads[mi],
                             bdir, rng.uniform(0.42, 0.66), n_steps=3)
            if idx % 2 == 0:
                bdir2 = (pts[5][0] - pts[4][0], pts[5][1] - pts[4][1])
                _add_branch_fork(part, prof, fn, kind, planes, rng, pts[5], rads[5],
                                 bdir2, rng.uniform(0.32, 0.50), n_steps=3)

    else:
        # exit / entrance: dramatic gnarled roots erupting off the tapering nose & sprawling
        # across the wet mud just like cliff-gleba-exit / cliff-gleba-entrance in the ref sheet!
        is_exit = (kind == "exit")
        t_wall = [0.10, 0.24, 0.36, 0.48, 0.60] if is_exit else [0.90, 0.76, 0.64, 0.52, 0.40]
        for idx, t0 in enumerate(t_wall):
            te = t0 + (0.16 if is_exit else -0.16)
            re = 1.50 - 0.14 * idx
            pts, rads = _trace_draping_root(kind, prof, fn, planes, rng, t0, -0.02, te, re,
                                            0.092 - 0.006 * idx, 0.024, 7, 0.08,
                                            lift_bias=0.065, r_max=1.68)
            _emit_root_tube(part, pts, rads, n_sides=5, mat="gleba_root")
            mi = 3 if idx % 2 == 0 else 2
            bdir = (pts[mi + 1][0] - pts[mi][0], pts[mi + 1][1] - pts[mi][1])
            _add_branch_fork(part, prof, fn, kind, planes, rng, pts[mi], rads[mi],
                             bdir, rng.uniform(0.46, 0.76), n_steps=3)

        # Signature sprawling hero roots reaching far out past the open end nose!
        dir_x = 1.0 if is_exit else -1.0
        nose_t = 0.54 if is_exit else 0.46
        sprawl_defs = [
            (nose_t, -0.04, (dir_x * 0.92, -0.38), 1.48, 0.096, 0.024),
            (nose_t,  0.22, (dir_x * 0.76, -0.64), 1.42, 0.090, 0.022),
            (nose_t,  0.38, (dir_x * 0.44, -0.89), 1.28, 0.084, 0.022),
            (nose_t, -0.18, (dir_x * 0.86,  0.44), 1.22, 0.080, 0.022),
            (nose_t + (0.10 if is_exit else -0.10), 0.16, (dir_x * 0.98, -0.12), 1.34, 0.086, 0.022),
        ]
        for st, sr, sdir, slen, sb, stp in sprawl_defs:
            sz = max(sb * 0.55, _surface_z(prof, fn, kind, st, sr) - sb * 0.35)
            origin = _clamp_pt(_frame(fn, st, sr, sz), planes, EDGE_CLEAR + sb * 1.1)
            pts, rads = _trace_sprawling_root(fn, planes, rng, origin, sdir, slen, sb, stp,
                                              n_steps=6, curl_amp=0.40)
            _emit_root_tube(part, pts, rads, n_sides=5, mat="gleba_root")
            _add_branch_fork(part, prof, fn, kind, planes, rng, pts[3], rads[3],
                             sdir, rng.uniform(0.46, 0.74), n_steps=4)
            end_d = (pts[-1][0] - pts[-2][0], pts[-1][1] - pts[-2][1])
            _add_branch_fork(part, prof, fn, kind, planes, rng, pts[4], rads[4],
                             end_d, rng.uniform(0.34, 0.50), n_steps=3)


# --- Wet scree stones & mossy apron rubble -----------------------------------------

def _add_angular_stone(part, center, rx, ry, rz, mat, rng, planes, cap_mat=None):
    """Low flat-faceted wet shale chip / pebble (15 tris)."""
    cx, cy, cz = center
    yaw = rng.uniform(0.0, tau)
    cyw, syw = cos(yaw), sin(yaw)

    def xform(lx, ly, lz):
        wx = cx + (lx * cyw - ly * syw)
        wy = cy + (lx * syw + ly * cyw)
        wz = max(0.0, cz + lz)
        return _clamp_pt((wx, wy, wz), planes, EDGE_CLEAR)

    n_sides = 5
    bot_ring, mid_ring = [], []
    for i in range(n_sides):
        a = tau * i / n_sides + rng.uniform(-0.24, 0.24)
        rb = rng.uniform(0.76, 1.14)
        rm = rng.uniform(0.84, 1.16)
        bot_ring.append(xform(cos(a) * rx * rb, sin(a) * ry * rb, 0.0))
        mid_ring.append(xform(cos(a) * rx * rm, sin(a) * ry * rm, rz * rng.uniform(0.45, 0.76)))
    top_pt = xform(rng.uniform(-0.20, 0.20) * rx, rng.uniform(-0.20, 0.20) * ry, rz)

    for i in range(n_sides):
        j = (i + 1) % n_sides
        side_mat = "gleba_cleft" if (i % 3 == 0 and mat == "gleba_rock") else mat
        _add_quad(part, side_mat, bot_ring[i], bot_ring[j], mid_ring[j], mid_ring[i])
        top_n = _unit_safe(_newell([mid_ring[i], mid_ring[j], top_pt]))
        tmat = cap_mat if (cap_mat is not None and top_n[2] > 0.65) else mat
        _add_face(part, tmat, [mid_ring[i], mid_ring[j], top_pt])


# --- Main builder ------------------------------------------------------------------

def build_cliff(kind, variant=0):
    """Build one Gleba cliff piece as a forge.Model.
    Accepts either short kind ('sides', 'outer', 'inner', 'exit', 'entrance')
    or full name ('cliff-gleba-sides', ...)."""
    if kind.startswith("cliff-gleba-"):
        kind = kind[len("cliff-gleba-"):]
    if kind not in ("sides", "outer", "inner", "exit", "entrance"):
        raise ValueError(f"Unknown Gleba cliff kind: {kind}")

    name = f"cliff-gleba-{kind}"
    prof = _variant_profile(kind)
    rng = random.Random(prof["seed"])
    fn = _path_fn(kind)
    planes = _edge_planes(kind)

    model = forge.Model(name)
    body = model.body

    # 1. Watertight stepped-shale ridge core matching exact canonical edge cross-sections.
    _build_core_body(body, kind, prof, rng, planes)

    # 2. Layered horizontal mossy shale slabs & overhanging rock shelves.
    for t_s, r_s, z_top, span_t, depth_r, thick, tilt_r, moss_top in prof["slabs"]:
        _add_shale_slab(body, fn, t_s, r_s, z_top, span_t, depth_r, thick, tilt_r,
                        moss_top, rng, planes)

    # 3. Low terraced mossy rock ribs along the high-ground back slope (360-deg depth).
    n_ribs = 5 if kind == "sides" else 3
    for i in range(n_ribs):
        tr = 0.14 + 0.72 * (i + rng.uniform(0.18, 0.82)) / n_ribs
        sc = fn(tr)[2]
        if sc < 0.35:
            continue
        env_m = _interp_env(prof["env"], tr)
        if env_m < 0.34:
            continue
        w_r = rng.uniform(0.46, 0.74)
        if _inside_xy(_frame(fn, tr, -1.25, 0.0)[:2], planes, w_r * 0.5 + EDGE_CLEAR):
            _add_back_shelf(body, fn, tr, -1.32, -0.58, w_r, HEIGHT * env_m * rng.uniform(0.46, 0.62), rng, planes)

    # 4. Signature gnarled, twisting, tapered, branching ochre-orange root network!
    _build_root_network(body, kind, prof, fn, planes, rng)

    # 5. Scattered wet scree stones & mossy shale chips across the low-ground apron (+ back slope).
    r_max_stone = 1.48 if kind == "inner" else 1.66
    for tc, count in prof["stones"]:
        for _ in range(count):
            t = min(0.97, max(0.03, tc + rng.uniform(-0.12, 0.12)))
            sc = fn(t)[2]
            if kind in ("exit", "entrance") and sc < 0.16:
                r = rng.uniform(-0.42, 1.08)
            else:
                r = rng.uniform(0.84, r_max_stone) * ((0.38 + 0.62 * sc) if kind in ("exit", "entrance") else 1.0)
            size = rng.uniform(0.08, 0.22)
            pos = _frame(fn, t, r, 0.0)
            if _inside_xy((pos[0], pos[1]), planes, size * 1.25 + EDGE_CLEAR):
                bmat = rng.choice(("cliff_scree", "cliff_scree", "gleba_rock"))
                cap_m = rng.choice(("moss", "rustic_olive")) if (size > 0.12 and rng.random() < 0.52) else bmat
                _add_angular_stone(body, pos, size * rng.uniform(0.95, 1.45),
                                   size * rng.uniform(0.80, 1.26),
                                   size * rng.uniform(0.42, 0.88),
                                   bmat, rng, planes, cap_mat=cap_m)

    n_back = 5 if kind == "sides" else 3
    for i in range(n_back):
        tb = 0.10 + 0.80 * (i + rng.uniform(0.15, 0.85)) / n_back
        if fn(tb)[2] < 0.30:
            continue
        size = rng.uniform(0.09, 0.17)
        pos = _frame(fn, tb, rng.uniform(-1.42, -1.00), 0.0)
        if _inside_xy((pos[0], pos[1]), planes, size * 1.25 + EDGE_CLEAR):
            _add_angular_stone(body, pos, size * 1.28, size * 1.04, size * 0.56,
                               "cliff_scree", rng, planes, cap_mat="moss")

    return model


def build_all_cliffs():
    """Return list of all 5 Gleba cliff forge.Models."""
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
    """Build (and optionally export) all 5 Gleba cliff GLBs and verify geometry + EXACT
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
        assert lo_y >= -0.08, f"{name} min_y={lo_y:.4f} < -0.08"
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
        print(f"{name:22s}  {info['tris']:4d}/{BUDGET} tris  {info['swatches']:2d} sw  "
              f"y=[{info['min_y']:+.3f},{info['max_y']:.2f}]  "
              f"seam={info['edge_pts']}  beyond={info['max_beyond']:.4f}")
    print(f"OK: 5 Gleba cliffs exported to {out_dir} | canonical seam={report['canonical_count']} pts | "
          f"max_beyond={report['max_beyond']:.4f}")
    print("Canonical:", report["canonical"])


if __name__ == "__main__":
    main()
