"""Batch 029: Fulgora Cliffs (5 GLB pieces).

Builds dusty rose-terracotta layered desert mesa cliffs matching Factorio 2.1's
Fulgora cliff sprites and harmonizing with Batch 023's rustic Fulgora ruins:
  - cliff-fulgora-sides
  - cliff-fulgora-outer
  - cliff-fulgora-inner
  - cliff-fulgora-exit
  - cliff-fulgora-entrance

Geological language (distinct from Nauvis vertical sandstone pillars):
  - Bold blocky stepped horizontal sandstone/shale mesa slabs (fulgora_rock, rustic_terracotta)
  - Sharp fractured cantilevered overhangs with dark horizontal undercut fissures (rustic_sienna, cliff_cleft)
  - Pale dusty rose-sandstone flat mesa cap ledges & perched rim shards (fulgora_crest)
  - Sharp fallen tabular slab shards & angular boulders resting on the low-ground apron (+Z face side)

All 5 pieces share the EXACT canonical 14-point cross-section on every connected
cell edge (verified directly in validate() using model_packs_test.gd's _cliffs()
contract) with max_beyond == 0.0000 and ear-clipped outward end caps.

Coordinates (forge.py Z-up):
  x = East (+X Godot), y = North (-Z Godot), z = Up (+Y Godot).
  cliff-fulgora-sides runs West (x=-2) to East (x=+2) with steep rock face looking South (-y forge = +Z Godot).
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

DEFAULT_OUT = Path(r"I:\Factorio 3D\art-src\model-review\scratch-batch-029")

HEIGHT = 2.54
BUDGET = 3000
MAX_SWATCHES = 16
EDGE_CLEAR = 0.036  # Strict interior margin so non-joint verts never cross or hit abs(d) < 0.002.
JOINT_LEN = 0.14    # Inward length of the shared canonical collar strip.

# Exact canonical 14-point edge cross-section matching model_packs_test.gd _cliffs() parity:
# (offset r towards low-ground face, height z in tiles).
# Shared verbatim by all 5 Fulgora pieces on every connected edge (abs(r) <= 1.72 < 2.0).
EDGE_PROFILE = (
    (-1.52, 0.00),  # 0: high-ground back toe
    (-1.26, 0.42),  # 1: lower back slope
    (-0.96, 0.96),  # 2: mid back slope
    (-0.68, 1.56),  # 3: upper back rock face
    (-0.46, 2.04),  # 4: back crest shoulder
    (-0.26, 2.26),  # 5: back crest peak
    ( 0.02, 2.18),  # 6: slight crest saddle / flat-top mesa cap
    ( 0.20, 2.24),  # 7: front mesa rim brow
    ( 0.34, 1.84),  # 8: steep upper rock face
    ( 0.44, 1.24),  # 9: mid rock face (slight forward ledge flare)
    ( 0.62, 0.72),  # 10: lower buttress ledge top
    ( 0.72, 0.34),  # 11: lower buttress step
    ( 1.06, 0.10),  # 12: inner scree apron
    ( 1.72, 0.00),  # 13: outer scree apron toe
)
EDGE_SWATCHES = (
    "rustic_terracotta",  # 0->1 back foot rubble
    "fulgora_rock",       # 1->2 lower back slope
    "fulgora_rock",       # 2->3 mid back slope
    "rustic_terracotta",  # 3->4 upper back shale band
    "fulgora_crest",      # 4->5 back crest shoulder
    "fulgora_crest",      # 5->6 flat mesa crest cap
    "fulgora_crest",      # 6->7 front brow cap
    "fulgora_rock",       # 7->8 upper front face
    "rustic_terracotta",  # 8->9 mid shale face
    "fulgora_rock",       # 9->10 lower sandstone ledge
    "rustic_terracotta",  # 10->11 lower buttress step
    "rustic_terracotta",  # 11->12 inner scree apron
    "rustic_terracotta",  # 12->13 outer scree apron toe
)

CLIFF_SPECS = [
    ("cliff-fulgora-sides", "sides", 0),
    ("cliff-fulgora-outer", "outer", 0),
    ("cliff-fulgora-inner", "inner", 0),
    ("cliff-fulgora-exit", "exit", 0),
    ("cliff-fulgora-entrance", "entrance", 0),
]

ALLOWED_SWATCHES = ("fulgora_rock", "fulgora_crest", "rustic_terracotta", "rustic_sienna", "cliff_cleft")


# --- Path & edge-plane math (exact model_packs_test.gd _cliffs() conventions) -------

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
    return {
        "sides": 4.0,
        "outer": 3.141592653589793,
        "inner": 3.141592653589793,
        "exit": 3.0,
        "entrance": 3.0,
    }[kind]


def _frame(fn, t, r, z):
    p, tang, _ = fn(t)
    rx, ry = tang[1], -tang[0]
    return (p[0] + rx * r, p[1] + ry * r, z)


def _edge_pt_exact(kind, edge_idx, r, z):
    """Exact snapped seam vertex coordinates so float32 max_beyond is strictly 0.0000."""
    if edge_idx == 0:  # start edge: x = -2.0, facing +x inward
        if kind in ("sides", "exit"):
            return (-2.0, -r, z)
        if kind == "outer":
            return (-2.0, -r, z)
        if kind == "inner":
            return (-2.0, -r, z)
    else:  # end edge
        if kind in ("sides", "entrance"):
            return (2.0, -r, z)
        if kind == "outer":
            return (r, 2.0, z)
        if kind == "inner":
            return (-r, -2.0, z)
    raise ValueError(f"No edge {edge_idx} for {kind}")


def _edge_planes(kind):
    """List of (point_xy, inward_xy) for each connected cell edge of `kind`."""
    planes = []
    if kind != "entrance":
        planes.append(((-2.0, 0.0), (1.0, 0.0)))
    if kind in ("sides", "entrance"):
        planes.append(((2.0, 0.0), (-1.0, 0.0)))
    elif kind == "outer":
        planes.append(((0.0, 2.0), (0.0, -1.0)))
    elif kind == "inner":
        planes.append(((0.0, -2.0), (0.0, 1.0)))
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


def _clamp01(v, lo=0.04, hi=0.96):
    return lo if v < lo else (hi if v > hi else v)


def _strata_uv(pts, n, v_shift=0.0):
    """World-aligned UVs keeping sedimentary sandstone bedding strictly horizontal.
    Per-slab v_shift/u jitter prevents identical vertical fissure streaks aligning across tiers."""
    if abs(n[2]) >= 0.66:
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
    spanu = max(0.32, maxu - minu)
    out = []
    for p, u_raw in zip(pts, us):
        u_base = (u_raw - minu) / spanu
        u = _clamp01(0.08 + ((u_base + v_shift * 0.37) % 1.0) * 0.84)
        # Keep horizontal bedding layers crisp & continuous with gentle per-slab variation.
        v_raw = (p[2] / HEIGHT) * 0.76 + 0.10 + (v_shift % 0.14)
        out.append((u, _clamp01(v_raw)))
    return out


def _add_face(part, mat, pts, normals=None, uvs=None, v_shift=0.0):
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
    uv_list = uvs if (uvs is not None and len(uvs) == len(cleaned)) else _strata_uv(cleaned, n, v_shift=v_shift)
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


def _add_quad(part, mat, a, b, c, d, normals=None, v_shift=0.0):
    """Emit quad (a,b,c,d) as 2 non-degenerate triangles."""
    if normals is not None:
        na, nb, nc, nd = normals
        if _tri_area2(a, b, c) >= 1e-6 and _tri_area2(a, c, d) >= 1e-6:
            n1 = _unit_safe(_newell([a, b, c]))
            uv = _strata_uv([a, b, c, d], n1, v_shift=v_shift)
            part.face(mat, [a, b, c], uv=[uv[0], uv[1], uv[2]], normals=[na, nb, nc])
            part.face(mat, [a, c, d], uv=[uv[0], uv[2], uv[3]], normals=[na, nc, nd])
            return
    if _tri_area2(a, b, c) >= 1e-6:
        _add_face(part, mat, [a, b, c], v_shift=v_shift)
    if _tri_area2(a, c, d) >= 1e-6:
        _add_face(part, mat, [a, c, d], v_shift=v_shift)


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


def _mesa_swatch(pts, tang_xy, lit_mat="fulgora_rock", is_cap=False, is_undercut=False):
    """Physically assign Fulgora sandstone/shale swatches by true outward facet normal.
    - Pale dusty rose-sandstone (fulgora_crest) on genuine flat mesa ledges & caps
    - Deep dark espresso (cliff_cleft) under overhanging ledges & deep vertical breaks
    - Shadowed sienna (rustic_sienna) on steep side fracture flanks
    - Warm rose-terracotta (fulgora_rock) or darker shale (rustic_terracotta) on lit faces
    """
    n = _unit_safe(_newell(pts))
    if is_undercut or n[2] <= -0.18:
        return "cliff_cleft"
    if n[2] >= 0.60:
        return "fulgora_crest"
    if is_cap and n[2] >= 0.42:
        return "fulgora_crest"
    rx, ry = tang_xy[1], -tang_xy[0]
    face_dot = n[0] * rx + n[1] * ry
    side_dot = abs(n[0] * tang_xy[0] + n[1] * tang_xy[1])
    if side_dot > 0.62 and n[2] < 0.48:
        return "cliff_cleft" if n[2] < 0.14 else "rustic_sienna"
    if face_dot < 0.08 and n[2] < 0.46:
        return "rustic_sienna"
    if face_dot < -0.25:
        return "cliff_cleft"
    return lit_mat


def _add_mesa_quad(part, a, b, c, d, tang_xy, lit_mat="fulgora_rock", is_cap=False, is_undercut=False, v_shift=0.0):
    mat = _mesa_swatch([a, b, c, d], tang_xy, lit_mat=lit_mat, is_cap=is_cap, is_undercut=is_undercut)
    _add_quad(part, mat, a, b, c, d, v_shift=v_shift)


def _add_mesa_tri(part, a, b, c, tang_xy, lit_mat="fulgora_rock", is_cap=False, is_undercut=False, v_shift=0.0):
    mat = _mesa_swatch([a, b, c], tang_xy, lit_mat=lit_mat, is_cap=is_cap, is_undercut=is_undercut)
    _add_face(part, mat, [a, b, c], v_shift=v_shift)


# --- Art-directed Fulgora mesa profiles (directly referencing wave-c-cliffs-refs.png) ---

def _mesa_profile(kind):
    if kind == "sides":
        # Bold craggy layered desert mesa spanning X=-2..+2 with uneven broken horizontal ledges,
        # dramatic dark undercut shale seams, central overhanging brow & active rose slab talus.
        return dict(
            seed=2901,
            env=[(0.0, 0.88), (0.14, 1.00), (0.30, 0.90), (0.46, 0.72),
                 (0.62, 1.02), (0.78, 0.96), (0.91, 0.89), (1.0, 0.88)],
            clefts=[(0.31, 0.08, 0.34), (0.47, 0.09, 0.44), (0.74, 0.07, 0.30)],
            # Horizontal course tiers: (z0_frac, z1_frac, r_back, r_front_base, overhang, lit_mat, spans)
            tiers=[
                # Base shale shelf anchoring mesa solidly to low-ground apron
                (0.00, 0.25, -0.35, 0.88, 0.05, "rustic_terracotta",
                 [(0.02, 0.28), (0.32, 0.56), (0.59, 0.82), (0.84, 0.98)]),
                # Lower-mid stepped rose sandstone terrace
                (0.22, 0.46, -0.45, 0.78, 0.16, "fulgora_rock",
                 [(0.02, 0.23), (0.26, 0.44), (0.47, 0.70), (0.73, 0.98)]),
                # Mid thin protruding shale cornice rib for sharp horizontal fissure contrast!
                (0.43, 0.58, -0.46, 0.72, 0.20, "rustic_terracotta",
                 [(0.04, 0.34), (0.38, 0.61), (0.65, 0.96)]),
                # Upper-mid recessed fractured sandstone wall
                (0.55, 0.77, -0.50, 0.62, 0.12, "fulgora_rock",
                 [(0.02, 0.26), (0.30, 0.49), (0.53, 0.76), (0.79, 0.98)]),
                # Upper hero overhanging dusty rose-terracotta mesa cap brow!
                (0.74, 0.98, -0.60, 0.74, 0.26, "fulgora_rock",
                 [(0.02, 0.25), (0.28, 0.45), (0.49, 0.73), (0.76, 0.98)]),
            ],
            caps=[(0.05, 0.26, -0.54, 0.52, 2.34), (0.29, 0.46, -0.56, 0.38, 2.12),
                  (0.52, 0.74, -0.56, 0.58, 2.48), (0.77, 0.96, -0.54, 0.44, 2.32)],
            scree_clusters=[(0.16, 8), (0.44, 12), (0.72, 10), (0.89, 7)],
            rim_shards=11,
            back_terraces=6,
        )

    if kind == "outer":
        # Dramatic convex mesa corner prow wrapping SE with bold stepped ledges & active slab talus fan.
        return dict(
            seed=2902,
            env=[(0.0, 0.88), (0.18, 1.00), (0.38, 0.86), (0.56, 1.04),
                 (0.78, 0.94), (1.0, 0.88)],
            clefts=[(0.35, 0.08, 0.36), (0.65, 0.07, 0.32)],
            tiers=[
                (0.00, 0.25, -0.32, 0.94, 0.06, "rustic_terracotta",
                 [(0.03, 0.33), (0.36, 0.67), (0.70, 0.97)]),
                (0.22, 0.45, -0.44, 0.86, 0.18, "fulgora_rock",
                 [(0.03, 0.28), (0.31, 0.58), (0.61, 0.97)]),
                (0.42, 0.58, -0.46, 0.78, 0.20, "rustic_terracotta",
                 [(0.05, 0.39), (0.43, 0.72), (0.75, 0.96)]),
                (0.55, 0.77, -0.50, 0.66, 0.12, "fulgora_rock",
                 [(0.03, 0.31), (0.35, 0.62), (0.66, 0.97)]),
                (0.74, 0.99, -0.58, 0.78, 0.26, "fulgora_rock",
                 [(0.03, 0.32), (0.36, 0.64), (0.68, 0.97)]),
            ],
            caps=[(0.07, 0.31, -0.52, 0.48, 2.34), (0.36, 0.65, -0.56, 0.60, 2.48),
                  (0.68, 0.94, -0.52, 0.46, 2.30)],
            scree_clusters=[(0.24, 9), (0.50, 14), (0.78, 10)],
            rim_shards=9,
            back_terraces=5,
        )

    if kind == "inner":
        # Concave stepped canyon corner with bold horizontal rock shelves & recessed dark clefts.
        return dict(
            seed=2903,
            env=[(0.0, 0.88), (0.20, 0.98), (0.47, 0.76), (0.70, 1.02), (1.0, 0.88)],
            clefts=[(0.47, 0.09, 0.40), (0.75, 0.08, 0.32)],
            tiers=[
                (0.00, 0.25, -0.34, 0.78, 0.06, "rustic_terracotta",
                 [(0.03, 0.42), (0.50, 0.97)]),
                (0.22, 0.45, -0.44, 0.70, 0.15, "fulgora_rock",
                 [(0.03, 0.33), (0.36, 0.61), (0.65, 0.97)]),
                (0.42, 0.58, -0.46, 0.64, 0.18, "rustic_terracotta",
                 [(0.04, 0.44), (0.48, 0.78), (0.81, 0.96)]),
                (0.55, 0.77, -0.50, 0.56, 0.12, "fulgora_rock",
                 [(0.03, 0.38), (0.44, 0.72), (0.76, 0.97)]),
                (0.74, 0.98, -0.58, 0.64, 0.22, "fulgora_rock",
                 [(0.03, 0.38), (0.46, 0.73), (0.76, 0.97)]),
            ],
            caps=[(0.06, 0.36, -0.52, 0.42, 2.34), (0.45, 0.72, -0.54, 0.46, 2.42),
                  (0.75, 0.95, -0.50, 0.38, 2.26)],
            scree_clusters=[(0.24, 8), (0.50, 11), (0.76, 9)],
            rim_shards=9,
            back_terraces=5,
        )

    if kind == "exit":
        # Full west mesa wall (x=-2) stepping eastward in crisp horizontal rock terraces to rubble tip.
        return dict(
            seed=2904,
            env=[(0.0, 0.88), (0.18, 0.99), (0.42, 0.82), (0.62, 0.54),
                 (0.80, 0.26), (1.0, 0.0)],
            clefts=[(0.28, 0.08, 0.34), (0.54, 0.09, 0.38)],
            tiers=[
                (0.00, 0.25, -0.34, 0.86, 0.06, "rustic_terracotta",
                 [(0.02, 0.30), (0.33, 0.64), (0.67, 0.88)]),
                (0.22, 0.46, -0.42, 0.76, 0.16, "fulgora_rock",
                 [(0.02, 0.27), (0.30, 0.54), (0.58, 0.76)]),
                (0.42, 0.58, -0.44, 0.70, 0.19, "rustic_terracotta",
                 [(0.03, 0.33), (0.37, 0.62)]),
                (0.55, 0.76, -0.48, 0.62, 0.13, "fulgora_rock",
                 [(0.02, 0.29), (0.33, 0.52)]),
                (0.73, 0.97, -0.56, 0.70, 0.24, "fulgora_rock",
                 [(0.02, 0.26), (0.29, 0.46)]),
            ],
            caps=[(0.05, 0.29, -0.52, 0.50, 2.34), (0.31, 0.49, -0.48, 0.42, 2.00),
                  (0.50, 0.67, -0.38, 0.36, 1.38)],
            scree_clusters=[(0.20, 8), (0.52, 11), (0.82, 14)],
            rim_shards=8,
            back_terraces=5,
        )

    if kind == "entrance":
        # Low rising rubble prow ascending eastward through bold stepped sandstone ledges to exact X=+2 seam.
        return dict(
            seed=2905,
            env=[(0.0, 0.0), (0.20, 0.26), (0.38, 0.54), (0.58, 0.82),
                 (0.80, 0.99), (1.0, 0.88)],
            clefts=[(0.44, 0.08, 0.38), (0.72, 0.07, 0.34)],
            tiers=[
                (0.00, 0.25, -0.34, 0.86, 0.06, "rustic_terracotta",
                 [(0.12, 0.34), (0.37, 0.68), (0.71, 0.98)]),
                (0.22, 0.46, -0.42, 0.76, 0.16, "fulgora_rock",
                 [(0.24, 0.43), (0.46, 0.71), (0.74, 0.98)]),
                (0.42, 0.58, -0.44, 0.70, 0.19, "rustic_terracotta",
                 [(0.38, 0.64), (0.68, 0.97)]),
                (0.55, 0.76, -0.48, 0.62, 0.13, "fulgora_rock",
                 [(0.48, 0.68), (0.72, 0.98)]),
                (0.73, 0.97, -0.56, 0.70, 0.24, "fulgora_rock",
                 [(0.54, 0.72), (0.75, 0.98)]),
            ],
            caps=[(0.33, 0.50, -0.38, 0.36, 1.38), (0.51, 0.70, -0.48, 0.44, 2.04),
                  (0.72, 0.95, -0.54, 0.50, 2.34)],
            scree_clusters=[(0.16, 14), (0.48, 11), (0.80, 8)],
            rim_shards=8,
            back_terraces=5,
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
            dip = max(dip, d * 0.56 * k)
            rec = max(rec, d * k)
    return dip, rec


# --- Geometry builders -------------------------------------------------------------

def _add_ear_clipped_cap(part, ring_pts, outward_normal, mat="cliff_cleft"):
    """Triangulate concave EDGE_PROFILE 2D polygon cleanly via forge.triangulate()."""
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
    """Swept watertight ridge core matching EDGE_PROFILE verbatim on connected edges.
    Tucks gently behind overhanging horizontal mesa slab tiers so undercuts read dark & crisp."""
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
        notch_h = max(0.46, (env_mul - dip * 0.90) / 0.88)
        reach = 0.28 + 0.72 * s if kind in ("exit", "entrance") else 1.0
        ring = []
        for k, (r_base, z_base) in enumerate(EDGE_PROFILE):
            if on_start_edge:
                pt = _edge_pt_exact(kind, 0, r_base, z_base)
            elif on_end_edge:
                pt = _edge_pt_exact(kind, 1, r_base, z_base)
            elif is_open_tip:
                pt = _clamp_pt(_frame(fn, t, r_base * 0.24, 0.0), planes, EDGE_CLEAR)
            else:
                r = r_base * reach
                z = z_base
                if 3 <= k <= 10:
                    # Tuck core face slightly behind the overhanging horizontal mesa slabs.
                    if 6 <= k <= 10:
                        r -= wob * (0.14 + rec * 0.72)
                    else:
                        r += wob * rng.uniform(-0.06, 0.05)
                    tuck = 1.0 - 0.10 * wob if k in (4, 5, 6, 7) else 1.0
                    z_target = z_base * (1.0 + wob * (notch_h - 1.0) * 0.78) * tuck
                    if kind in ("exit", "entrance"):
                        z_target = z_base * max(0.0, s) * (0.76 + 0.24 * notch_h)
                    z = min(HEIGHT * 0.92, max(0.08, z_target * (1.0 + wob * rng.uniform(-0.04, 0.04))))
                elif k in (1, 2):
                    r += wob * rng.uniform(-0.08, 0.08)
                    z = z_base * (s if kind in ("exit", "entrance") else (1.0 + wob * (notch_h - 1.0) * 0.45))
                    z *= (1.0 + wob * rng.uniform(-0.06, 0.06))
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
            elif 1 <= i < len(rings) - 2 and 7 <= k <= 9:
                # Deep recessed bedding core darkens gaps between overhanging slabs.
                mat = "rustic_sienna"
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
        _add_ear_clipped_cap(part, rings[0], (-tang[0], -tang[1], 0.0), mat="cliff_cleft")
    if has_end:
        _, tang, _ = fn(1.0)
        _add_ear_clipped_cap(part, rings[-1], (tang[0], tang[1], 0.0), mat="cliff_cleft")


def _add_mesa_slab(part, fn, L, t0, t1, r_back, r_front, z_bot, z_top, overhang,
                   lit_mat, rng, planes, is_cap=False):
    """Build one craggy, fractured horizontal sandstone/shale mesa slab with:
    - recessed dark undercut bevel along the bottom lip (crisp horizontal fissure shadows!)
    - jagged faceted front rock face with stepped wind-eroded offsets & angled top break
    - dusty rose-sandstone upper shelf (fulgora_crest)
    - per-slab UV phase shift so adjacent strata never display aligned repeating streaks.
    """
    if t1 - t0 < 0.04 or z_top - z_bot < 0.12:
        return
    n_seg = 4 if (t1 - t0) > 0.25 else 3
    stations = [t0 + (t1 - t0) * i / n_seg for i in range(n_seg + 1)]
    r_lip = r_front + overhang
    r_under = max(r_back + 0.14, r_front - max(0.08, overhang * 0.62))
    h = z_top - z_bot
    z_lip_base = z_bot + h * rng.uniform(0.16, 0.28) if overhang > 0.05 else z_bot
    # Subtle natural bedding tilt so slabs never read as level concrete bricks.
    bed_tilt = rng.uniform(-0.08, 0.08)
    v_shift = rng.uniform(0.0, 1.0)
    # Slight diagonal fracture bevel on ends so vertical breaks feel naturally cleaved.
    end_shear_l = rng.uniform(-0.02, 0.04)
    end_shear_r = rng.uniform(-0.04, 0.02)

    def pt_at(t, r, z):
        return _clamp_pt(_frame(fn, t, r, max(0.0, z)), planes, EDGE_CLEAR)

    rings = []
    tangs = []
    for idx, t in enumerate(stations):
        _, tang_xy, _ = fn(t)
        tangs.append(tang_xy)
        u = idx / n_seg
        mid_w = 1.0 if (0 < idx < n_seg) else 0.35
        rf_j = rng.uniform(-0.12, 0.14) * mid_w
        zt_j = bed_tilt * (u - 0.5) + rng.uniform(-0.06, 0.07) * mid_w
        zb_j = bed_tilt * 0.5 * (u - 0.5) + (rng.uniform(-0.04, 0.04) * mid_w if z_bot > 0.02 else 0.0)
        t_bot = min(0.97, max(0.03, t + (end_shear_l * 0.35 if idx == 0 else (end_shear_r * 0.35 if idx == n_seg else 0.0))))
        z0 = max(0.0, z_bot + zb_j)
        z1 = max(z0 + 0.04, z_lip_base + zb_j * 0.5 + rng.uniform(-0.02, 0.03))
        z3 = max(z1 + 0.08, z_top + zt_j)
        z2 = max(z1 + 0.04, z3 - (z3 - z0) * rng.uniform(0.14, 0.24))
        rings.append([
            pt_at(t_bot, r_back, z0),
            pt_at(t_bot, r_under, z0),
            pt_at(t, r_lip + rf_j, z1),
            pt_at(t, r_lip + rf_j - rng.uniform(0.01, 0.08), z2),
            pt_at(t, r_lip + rf_j - rng.uniform(0.09, 0.16), z3),
            pt_at(t, r_back, z3 - rng.uniform(-0.02, 0.04)),
        ])

    for i in range(n_seg):
        a, b = rings[i], rings[i + 1]
        tm = tangs[i]
        vs = v_shift + i * 0.19
        _add_mesa_quad(part, a[1], b[1], b[2], a[2], tm, lit_mat="cliff_cleft",
                       is_undercut=(overhang > 0.05), v_shift=vs)
        _add_mesa_quad(part, a[2], b[2], b[3], a[3], tm, lit_mat=lit_mat, v_shift=vs)
        _add_mesa_quad(part, a[3], b[3], b[4], a[4], tm, lit_mat=lit_mat, is_cap=is_cap, v_shift=vs)
        _add_mesa_quad(part, a[4], b[4], b[5], a[5], tm, lit_mat="fulgora_crest", is_cap=True, v_shift=vs)
        if z_bot > 0.04:
            _add_mesa_quad(part, a[0], b[0], b[1], a[1], tm, lit_mat="cliff_cleft",
                           is_undercut=True, v_shift=vs)

    r0 = rings[0]
    _add_mesa_quad(part, r0[5], r0[4], r0[3], r0[0], tangs[0], lit_mat="rustic_sienna", v_shift=v_shift)
    _add_mesa_quad(part, r0[3], r0[2], r0[1], r0[0], tangs[0], lit_mat="cliff_cleft", v_shift=v_shift)
    r1 = rings[-1]
    _add_mesa_quad(part, r1[0], r1[3], r1[4], r1[5], tangs[-1], lit_mat="rustic_sienna", v_shift=v_shift + 0.3)
    _add_mesa_quad(part, r1[0], r1[1], r1[2], r1[3], tangs[-1], lit_mat="cliff_cleft", v_shift=v_shift + 0.3)


def _add_slab_shard(part, center, sx, sy, sz, yaw, rng, planes, cap_mat="fulgora_crest", base_mat="rustic_terracotta"):
    """Sharp flat-broken tabular mesa slab fragment / angular boulder (18–20 tris).
    Wide and flat-topped like real cleaved desert sandstone flakes."""
    cx, cy, cz = center
    c, s = cos(yaw), sin(yaw)
    n_sides = 5

    def xform(lx, ly, lz):
        wx = cx + (lx * c - ly * s)
        wy = cy + (lx * s + ly * c)
        wz = max(0.0, cz + lz)
        return _clamp_pt((wx, wy, wz), planes, EDGE_CLEAR)

    bot, top = [], []
    tilt_x = rng.uniform(-0.14, 0.14) * sz
    tilt_y = rng.uniform(-0.14, 0.14) * sz
    for i in range(n_sides):
        a = tau * i / n_sides + rng.uniform(-0.24, 0.24)
        rb = rng.uniform(0.78, 1.18)
        rt = rb * rng.uniform(0.78, 1.04)
        lx, ly = cos(a) * sx, sin(a) * sy
        dz_t = tilt_x * cos(a) + tilt_y * sin(a)
        bot.append(xform(lx * rb, ly * rb, -sz * 0.10))
        top.append(xform(lx * rt, ly * rt, sz * rng.uniform(0.84, 1.08) + dz_t))

    for i in range(n_sides):
        j = (i + 1) % n_sides
        side_mat = "rustic_sienna" if (i % 2 == 0) else base_mat
        _add_quad(part, side_mat, bot[i], bot[j], top[j], top[i])
    tc = xform(rng.uniform(-0.14, 0.14) * sx, rng.uniform(-0.14, 0.14) * sy,
               sz * rng.uniform(0.95, 1.12))
    for i in range(n_sides):
        j = (i + 1) % n_sides
        tn = _unit_safe(_newell([tc, top[i], top[j]]))
        tmat = cap_mat if tn[2] >= 0.52 else base_mat
        _add_face(part, tmat, [tc, top[i], top[j]])


def _add_back_terrace(part, fn, t, r_back, r_front, w_t, z_bot, z_top, rng, planes):
    """Broad stepped horizontal shale ledge wrapping the high-ground back slope."""
    t0 = max(0.03, t - w_t * 0.5)
    t1 = min(0.97, t + w_t * 0.5)
    if t1 - t0 < 0.05:
        return
    p0, tang, _ = fn(t0)
    p1, _, _ = fn(t1)
    _, tang_m, _ = fn(t)
    def pt_at(tt, r, z):
        return _clamp_pt(_frame(fn, tt, r, max(0.0, z)), planes, EDGE_CLEAR)
    b0 = pt_at(t0, r_back, z_bot)
    b1 = pt_at(t1, r_back, z_bot)
    b2 = pt_at(t1, r_front, z_bot)
    b3 = pt_at(t0, r_front, z_bot)
    u0 = pt_at(t0, r_back + 0.08, z_top)
    u1 = pt_at(t1, r_back + 0.08, z_top)
    u2 = pt_at(t1, r_front - 0.04, z_top + rng.uniform(-0.04, 0.06))
    u3 = pt_at(t0, r_front - 0.04, z_top + rng.uniform(-0.04, 0.06))
    # Back outward wall (b1 -> b0 -> u0 -> u1 faces -r)
    _add_quad(part, "rustic_terracotta", b1, b0, u0, u1)
    # Top dusty rose mesa step
    _add_quad(part, "fulgora_crest", u3, u2, u1, u0)
    # Flank walls
    _add_quad(part, "rustic_sienna", b0, b3, u3, u0)
    _add_quad(part, "rustic_sienna", b2, b1, u1, u2)


# --- Top-level builder -------------------------------------------------------------

def build_cliff(kind, variant=0):
    """Build one Fulgora mesa cliff piece as a forge.Model."""
    if kind not in ("sides", "outer", "inner", "exit", "entrance"):
        raise ValueError(f"Unknown cliff kind: {kind}")
    name = f"cliff-fulgora-{kind}"
    prof = _mesa_profile(kind)
    rng = random.Random(prof["seed"] + variant * 17)
    fn = _path_fn(kind)
    L = _path_length(kind)
    planes = _edge_planes(kind)

    model = forge.Model(name)
    body = model.body

    # 1. Watertight core ridge body matching exact canonical edge cross-sections.
    _build_core_body(body, kind, prof, rng, planes)

    # 2. Hero stacked horizontal sandstone/shale mesa slab tiers with sharp overhangs & undercuts.
    has_start = kind != "entrance"
    has_end = kind != "exit"
    t_pad_s = (EDGE_CLEAR + 0.03) / L if has_start else 0.06
    t_pad_e = 1.0 - (EDGE_CLEAR + 0.03) / L if has_end else 0.94

    for z0_f, z1_f, r_back, r_front_base, overhang, lit_mat, spans in prof["tiers"]:
        for t0_raw, t1_raw in spans:
            t0 = max(t_pad_s, t0_raw)
            t1 = min(t_pad_e, t1_raw)
            if t1 - t0 < 0.04:
                continue
            tm = 0.5 * (t0 + t1)
            sc = fn(tm)[2]
            if kind in ("exit", "entrance") and sc < 0.16:
                continue
            env_m = _interp_env(prof["env"], tm)
            dip, rec = _cleft_factor(prof["clefts"], tm)
            reach = (0.30 + 0.70 * sc) if kind in ("exit", "entrance") else 1.0
            h_scale = env_m if kind in ("exit", "entrance") else max(0.54, env_m - dip * 0.55)
            z_bot = HEIGHT * z0_f * h_scale
            z_top = HEIGHT * z1_f * h_scale + rng.uniform(-0.04, 0.05)
            if kind in ("exit", "entrance"):
                z_top = min(HEIGHT * 0.98, z_top)
            # Keep edge-abutting upper slabs framed nicely into canonical edge height (~2.24).
            if ((has_start and t0 <= t_pad_s + 0.02) or (has_end and t1 >= t_pad_e - 0.02)) and z1_f > 0.8:
                z_top = min(2.38, max(2.14, z_top))
            rf = (r_front_base + rng.uniform(-0.06, 0.07) - rec * 0.34) * reach
            rb = r_back * reach
            ov = overhang * rng.uniform(0.85, 1.18) * reach
            _add_mesa_slab(body, fn, L, t0, t1, rb, rf, z_bot, z_top, ov,
                           lit_mat, rng, planes, is_cap=(z1_f > 0.90))

    # 3. Bold cantilevered flat-top mesa cap ledges along the upper brow.
    for t0_raw, t1_raw, r_back, r_front, z_cap in prof["caps"]:
        t0 = max(t_pad_s, t0_raw)
        t1 = min(t_pad_e, t1_raw)
        if t1 - t0 < 0.05:
            continue
        tm = 0.5 * (t0 + t1)
        sc = fn(tm)[2]
        if kind in ("exit", "entrance") and sc < 0.25:
            continue
        reach = (0.34 + 0.66 * sc) if kind in ("exit", "entrance") else 1.0
        zc = min(2.52, z_cap + rng.uniform(-0.06, 0.06))
        thick = rng.uniform(0.22, 0.30)
        _add_mesa_slab(body, fn, L, t0, t1, r_back * reach, r_front * reach,
                       max(0.18, zc - thick), zc, rng.uniform(0.12, 0.22) * reach,
                       "fulgora_rock", rng, planes, is_cap=True)

    # 3b. Chunky fractured sandstone buttresses fusing horizontal shelf courses naturally.
    n_ribs = 3 if kind == "sides" else (0 if kind == "inner" else 2)
    for rib_idx in range(n_ribs):
        tr = 0.18 + 0.64 * (rib_idx + rng.uniform(0.25, 0.75)) / n_ribs
        sc = fn(tr)[2]
        if sc < 0.42:
            continue
        reach = (0.34 + 0.66 * sc) if kind in ("exit", "entrance") else 1.0
        env_m = _interp_env(prof["env"], tr)
        w_r = rng.uniform(0.13, 0.18)
        t0 = max(t_pad_s, tr - w_r * 0.5)
        t1 = min(t_pad_e, tr + w_r * 0.5)
        z_top_r = min(2.26, HEIGHT * env_m * rng.uniform(0.60, 0.78))
        rf_r = rng.uniform(0.68, 0.80) * reach
        _add_mesa_slab(body, fn, L, t0, t1, -0.32 * reach, rf_r,
                       0.0, z_top_r, rng.uniform(0.04, 0.08) * reach,
                       "rustic_terracotta" if (rib_idx % 2 == 0) else "fulgora_rock", rng, planes)

    # 4. Grounded flat dusty rose-sandstone shards perched along the mesa rim (matching sprite).
    n_rim = prof["rim_shards"]
    for i in range(n_rim):
        tr = 0.09 + 0.82 * (i + rng.uniform(0.15, 0.85)) / n_rim
        sc = fn(tr)[2]
        if sc < 0.30:
            continue
        env_m = _interp_env(prof["env"], tr)
        if env_m < 0.42:
            continue
        reach = (0.34 + 0.66 * sc) if kind in ("exit", "entrance") else 1.0
        r_c = rng.uniform(-0.52, 0.16) * reach
        sx = rng.uniform(0.16, 0.30)
        sy = rng.uniform(0.13, 0.24)
        sz = rng.uniform(0.10, 0.19)
        z_c = min(2.38, HEIGHT * env_m * rng.uniform(0.76, 0.88)) - sz * 0.25
        pos = _frame(fn, tr, r_c, max(0.0, z_c))
        if _inside_xy((pos[0], pos[1]), planes, max(sx, sy) * 1.15 + EDGE_CLEAR):
            _add_slab_shard(body, pos, sx, sy, sz, rng.uniform(0.0, tau), rng, planes,
                            cap_mat="fulgora_crest", base_mat="fulgora_rock")

    # 5. Stepped horizontal shale terraces on the high-ground back slope (360-degree solidity).
    n_back_t = prof["back_terraces"]
    for i in range(n_back_t):
        tr = 0.12 + 0.76 * (i + rng.uniform(0.18, 0.82)) / n_back_t
        sc = fn(tr)[2]
        if sc < 0.34:
            continue
        env_m = _interp_env(prof["env"], tr)
        if env_m < 0.38:
            continue
        w_t = rng.uniform(0.12, 0.20)
        r_mid = -1.16 if kind != "inner" else -1.04
        if _inside_xy(_frame(fn, tr, r_mid, 0.0)[:2], planes, 0.32 + EDGE_CLEAR):
            _add_back_terrace(body, fn, tr, -1.34, -0.58, w_t, 0.0,
                              HEIGHT * env_m * rng.uniform(0.38, 0.56), rng, planes)
            if env_m > 0.65:
                _add_back_terrace(body, fn, tr, -0.96, -0.44, w_t * 0.82,
                                  HEIGHT * env_m * 0.34, HEIGHT * env_m * rng.uniform(0.62, 0.76), rng, planes)

    # 6. Fallen sharp tabular sandstone slab shards & boulders on the low-ground apron (+Z face).
    for tc, count in prof["scree_clusters"]:
        for _ in range(count):
            t = min(0.96, max(0.04, tc + rng.uniform(-0.12, 0.12)))
            sc = fn(t)[2]
            if kind in ("exit", "entrance") and sc < 0.16:
                r = rng.uniform(-0.34, 1.04)
            else:
                r_max = 1.64 if kind != "inner" else 1.54
                r = rng.uniform(0.86, r_max) * ((0.35 + 0.65 * sc) if kind in ("exit", "entrance") else 1.0)
            sx = rng.uniform(0.11, 0.28)
            sy = rng.uniform(0.09, 0.24)
            sz = rng.uniform(0.06, 0.18)  # Flatter tabular fallen mesa slabs!
            pos = _frame(fn, t, r, 0.0)
            if _inside_xy((pos[0], pos[1]), planes, max(sx, sy) * 1.25 + EDGE_CLEAR):
                bmat = "fulgora_rock" if rng.random() < 0.58 else "rustic_terracotta"
                cmat = "fulgora_crest" if (rng.random() < 0.72) else bmat
                _add_slab_shard(body, pos, sx, sy, sz, rng.uniform(0.0, tau), rng, planes,
                                cap_mat=cmat, base_mat=bmat)

    # Sparse high-ground back rubble chips so top-down and rear views feel natural.
    n_back_r = 5 if kind == "sides" else 4
    for i in range(n_back_r):
        tb = 0.10 + 0.80 * (i + rng.uniform(0.15, 0.85)) / n_back_r
        sc = fn(tb)[2]
        if sc < 0.30:
            continue
        sx = rng.uniform(0.11, 0.22)
        sy = rng.uniform(0.09, 0.19)
        sz = rng.uniform(0.06, 0.14)
        pos = _frame(fn, tb, rng.uniform(-1.42, -1.04), 0.0)
        if _inside_xy((pos[0], pos[1]), planes, max(sx, sy) * 1.25 + EDGE_CLEAR):
            _add_slab_shard(body, pos, sx, sy, sz, rng.uniform(0.0, tau), rng, planes,
                            cap_mat="fulgora_crest", base_mat="rustic_terracotta")

    return model


def build_all_cliffs():
    """Return list of all 5 Fulgora cliff forge.Models."""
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
    palette_names = list(finish.PALETTE)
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
                        dot_out = na[0] * out_n[0] + na[1] * out_n[1] + na[2] * out_n[2]
                        assert dot_out > 0.99, (
                            f"Flipped edge cap normal in {m.name} plane ({axis}={pval}): n={na}, want={out_n}"
                        )
            for pos, n, uv in verts:
                assert abs(n[0] * n[0] + n[1] * n[1] + n[2] * n[2] - 1.0) < 1e-4, \
                    f"non-unit normal in {m.name}/{p.name}: {n}"
                assert 0.0 <= uv[0] <= 1.0 and 0.0 <= uv[1] <= 1.0, \
                    f"bad uv in {m.name}/{p.name}: {uv}"
                sw_idx = int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1])
                swatches.add(palette_names[sw_idx])
    assert len(swatches) <= MAX_SWATCHES, f"{m.name} uses {len(swatches)} swatches (> {MAX_SWATCHES})"
    assert tris <= BUDGET, f"{m.name} has {tris} tris (> budget {BUDGET})"
    return tris, sorted(swatches)


def validate(out_dir=DEFAULT_OUT, export=True):
    """Build (and optionally export) all 5 Fulgora cliff GLBs and verify geometry + EXACT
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
        tris, sw_list = _verify_model(m, kind)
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
            "swatches": len(sw_list),
            "swatch_names": sw_list,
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
        print(f"{name:24s}  {info['tris']:4d}/{BUDGET} tris  {info['swatches']:2d} sw  "
              f"y=[{info['min_y']:+.3f},{info['max_y']:.2f}]  "
              f"seam={info['edge_pts']}  beyond={info['max_beyond']:.4f}  "
              f"mats={info['swatch_names']}")
    print(f"OK: 5 Fulgora cliffs exported to {out_dir} | canonical seam={report['canonical_count']} pts | "
          f"max_beyond={report['max_beyond']:.4f}")
    print("Canonical:", report["canonical"])


if __name__ == "__main__":
    main()
