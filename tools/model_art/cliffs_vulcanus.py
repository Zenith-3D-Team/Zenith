"""Batch 027: Vulcanus Cliffs (all 5 active GLB pieces).

Builds dry volcanic basalt layered-slab cliffs matching Factorio 2.1's Vulcanus cliff
sprites (wave-c-cliffs-refs.png, top row):
  - cliff-vulcanus-sides
  - cliff-vulcanus-outer
  - cliff-vulcanus-inner
  - cliff-vulcanus-exit
  - cliff-vulcanus-entrance

Key geology (contrasted with Nauvis vertical sandstone pillars):
  - Dramatic horizontal stepped dark-basalt strata shelves (vulcanus_rock) with wavy
    pahoehoe folds sweeping along each cliff run.
  - Razor-sharp obsidian-charcoal recessed overhangs & horizontal fissures (vulcanus_cleft).
  - Ash-grey cooled lava-crust rims & flat stepped top ledges (vulcanus_crest).
  - Subtle broken volcanic slate shear edges (charcoal) — strictly dry basalt, NO glow.
  - Jagged angular basalt talus boulders & flat broken lava shards on the low-ground apron.

All 5 pieces share an EXACT canonical 15-point stepped-basalt cross-section on every
connected cell edge (verified directly in validate() using model_packs_test.gd's _cliffs()
contract) with zero vertices crossing any connected edge plane (max_beyond == 0.0000).

Coordinates (forge.py Z-up):
  x = East (+X Godot), y = North (-Z Godot), z = Up (+Y Godot).
  cliff-vulcanus-sides runs West (x=-2) to East (x=+2) with steep basalt shelves facing
  South (-y forge = +Z Godot).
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

DEFAULT_OUT = Path(r"I:\Factorio 3D\art-src\model-review\scratch-batch-027")

HEIGHT = 2.40
BUDGET = 3000
MAX_SWATCHES = 16
EDGE_CLEAR = 0.035  # Strict interior margin so non-joint verts never hit abs(d) < 0.002.
JOINT_LEN = 0.12    # Inward length of the shared canonical seam collar strip.

# Exact canonical 15-point stepped-basalt edge cross-section: (offset r toward face, height z).
# Ordered high-ground back toe -> stepped back slope -> flat mesa top -> cantilevered shelves
# with sharp recessed undercuts -> low-ground talus apron toe.
# Strictly simple (back z strictly increases, front z strictly decreases, back r < front r)
# so forge.triangulate() ear-clips cleanly with zero self-intersection.
# Shared verbatim by all 5 Vulcanus cliff pieces on every connected edge (abs(r) <= 1.72 < 2.0).
EDGE_PROFILE = (
    (-1.58, 0.00),  # 0: high-ground back ash toe
    (-1.28, 0.42),  # 1: lower back basalt step
    (-1.00, 0.64),  # 2: back shelf tread
    (-0.78, 1.24),  # 3: mid back riser
    (-0.54, 1.50),  # 4: upper back shelf
    (-0.32, 2.08),  # 5: back mesa shoulder
    (-0.08, 2.24),  # 6: flat mesa top back
    ( 0.30, 2.20),  # 7: cantilevered upper brow rim
    ( 0.22, 1.76),  # 8: recessed upper fissure undercut
    ( 0.50, 1.54),  # 9: mid-upper basalt shelf brow
    ( 0.38, 1.12),  # 10: recessed mid fissure undercut
    ( 0.70, 0.84),  # 11: jutting lower basalt shelf brow
    ( 0.58, 0.42),  # 12: recessed lower fissure undercut
    ( 0.94, 0.22),  # 13: broken basal apron ledge
    ( 1.72, 0.00),  # 14: outer talus apron toe
)
EDGE_SWATCHES = (
    "vulcanus_rock",   # 0->1 lower back step riser
    "vulcanus_crest",  # 1->2 back shelf tread
    "vulcanus_rock",   # 2->3 mid back riser
    "vulcanus_crest",  # 3->4 upper back shelf tread
    "vulcanus_rock",   # 4->5 upper back shoulder
    "vulcanus_crest",  # 5->6 mesa crest bevel
    "vulcanus_crest",  # 6->7 flat mesa top cap
    "vulcanus_cleft",  # 7->8 upper overhang undercut
    "vulcanus_crest",  # 8->9 mid-upper shelf tread
    "vulcanus_cleft",  # 9->10 mid overhang undercut
    "vulcanus_crest",  # 10->11 lower shelf tread
    "vulcanus_cleft",  # 11->12 lower overhang undercut
    "vulcanus_rock",   # 12->13 basal apron step
    "vulcanus_rock",   # 13->14 outer talus apron
)

CLIFF_SPECS = [
    ("cliff-vulcanus-sides", "sides", 0),
    ("cliff-vulcanus-outer", "outer", 0),
    ("cliff-vulcanus-inner", "inner", 0),
    ("cliff-vulcanus-exit", "exit", 0),
    ("cliff-vulcanus-entrance", "entrance", 0),
]


# --- Path & edge-plane math (mirrors tools/models/nature/cliffs.py & nauvis_cliffs.py) ---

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
        return lambda t: ((-2.0 + 3.0 * t, 0.0), (1.0, 0.0), 1.0 - _smooth(0.30, 1.0, t))
    if kind == "entrance":
        return lambda t: ((-1.0 + 3.0 * t, 0.0), (1.0, 0.0), _smooth(0.0, 0.70, t))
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


def _clamp01(v, lo=0.04, hi=0.96):
    return lo if v < lo else (hi if v > hi else v)


def _strata_uv(pts, n):
    """World-aligned UVs keeping finish.py volcanic bedding bands strictly horizontal."""
    if abs(n[2]) >= 0.65:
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
    spanu = max(0.36, maxu - minu)
    out = []
    for p, u_raw in zip(pts, us):
        u = _clamp01(0.06 + (u_raw - minu) / spanu * 0.88)
        v = _clamp01(0.06 + (p[2] / HEIGHT) * 0.88)
        out.append((u, v))
    return out


def _add_face(part, mat, pts, normals=None, uvs=None):
    """Add flat-faceted or explicit-normal polygon as clean non-degenerate triangles."""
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
    """Emit quad (a,b,c,d) as 2 flat-faceted (or explicit-normal) non-degenerate triangles."""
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
    """Continuous seam normals strictly in the (right, z) plane matching across joined edges."""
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
            nr, nz = -dz * 0.60, max(0.40, dr)
        norms.append(_unit_safe((rx * nr, ry * nr, nz)))
    return norms


def _basalt_swatch(pts, tang_xy, role="slab", rng=None):
    """Physically shade Vulcanus basalt faces from their true outward normal.
    - Upward shelf treads & flat mesa rims -> ash-grey cooled crust (vulcanus_crest).
    - Downward overhangs & deep recessed undercuts -> obsidian-charcoal (vulcanus_cleft).
    - Steep broken flank fractures -> deep dark cleft or slate charcoal accent.
    - Sunlit vertical basalt risers -> dark basalt (vulcanus_rock).
    """
    n = _unit_safe(_newell(pts))
    if role == "underside":
        return "vulcanus_cleft"
    if role == "top":
        return "vulcanus_crest" if n[2] >= 0.25 else "vulcanus_rock"
    if n[2] <= -0.14:
        return "vulcanus_cleft"
    if n[2] >= 0.50:
        return "vulcanus_crest"
    rx, ry = tang_xy[1], -tang_xy[0]
    face_dot = n[0] * rx + n[1] * ry
    side_dot = abs(n[0] * tang_xy[0] + n[1] * tang_xy[1])
    if side_dot > 0.72 and n[2] < 0.35:
        return "vulcanus_cleft"
    if face_dot < 0.08 and n[2] < 0.42:
        return "vulcanus_cleft"
    if role == "front" and n[2] < 0.22 and rng is not None and rng.random() < 0.16:
        return "charcoal"
    return "vulcanus_rock"


def _add_oriented_quad(part, a, b, c, d, tang_xy, role="slab", rng=None):
    mat = _basalt_swatch([a, b, c, d], tang_xy, role=role, rng=rng)
    _add_quad(part, mat, a, b, c, d)


def _add_oriented_tri(part, a, b, c, tang_xy, role="slab", rng=None):
    mat = _basalt_swatch([a, b, c], tang_xy, role=role, rng=rng)
    _add_face(part, mat, [a, b, c])


def _add_ear_clipped_cap(part, ring_pts, outward_normal, mat="vulcanus_cleft"):
    """Triangulate a concave profile polygon strictly via forge.triangulate() facing outward."""
    pts = list(ring_pts)
    nn = _newell(pts)
    if nn[0] * outward_normal[0] + nn[1] * outward_normal[1] + nn[2] * outward_normal[2] < 0.0:
        pts.reverse()
    tris = forge.triangulate(pts, outward_normal)
    for i0, i1, i2 in tris:
        a, b, c = pts[i0], pts[i1], pts[i2]
        if _tri_area2(a, b, c) >= 1e-6:
            _add_face(part, mat, [a, b, c], normals=[outward_normal] * 3)


# --- Curated wavy basalt strata profiles per cliff piece ---------------------------

def _wave_offset(t, waves):
    """Smooth sum of pahoehoe strata fold waves along cliff parameter t in [0, 1]."""
    val = 0.0
    for freq, amp, phase in waves:
        val += amp * sin(tau * freq * t + phase)
    return val


def _piece_profile(kind):
    if kind == "sides":
        return dict(
            seed=2701, n_mid=13,
            env=[(0.0, 1.00), (0.18, 1.05), (0.38, 0.95), (0.58, 1.07), (0.78, 0.96), (1.0, 1.00)],
            z_waves=[(1.4, 0.11, 0.4), (3.1, 0.06, 1.9)],
            r_waves=[(1.2, 0.15, 0.2), (2.7, 0.10, 2.3)],
            tier_counts=(5, 6, 6, 5, 5),
            overhang_ts=(0.16, 0.36, 0.56, 0.76, 0.90),
            cap_count=7, back_count=7,
            scree_clusters=[(0.10, 7), (0.32, 8), (0.54, 8), (0.76, 7), (0.91, 6)],
            back_rubble=6,
        )
    if kind == "outer":
        return dict(
            seed=2713, n_mid=11,
            env=[(0.0, 1.00), (0.24, 1.05), (0.52, 1.09), (0.78, 0.97), (1.0, 1.00)],
            z_waves=[(1.3, 0.11, 1.1), (2.6, 0.06, 0.5)],
            r_waves=[(1.1, 0.16, 0.8), (2.4, 0.09, 2.6)],
            tier_counts=(5, 5, 5, 4, 4),
            overhang_ts=(0.18, 0.44, 0.68, 0.86),
            cap_count=7, back_count=6,
            scree_clusters=[(0.16, 7), (0.44, 9), (0.70, 8), (0.90, 7)],
            back_rubble=6,
        )
    if kind == "inner":
        return dict(
            seed=2729, n_mid=11,
            env=[(0.0, 1.00), (0.25, 0.97), (0.50, 1.07), (0.76, 0.96), (1.0, 1.00)],
            z_waves=[(1.2, 0.10, 2.2), (2.5, 0.06, 0.9)],
            r_waves=[(1.0, 0.11, 1.6), (2.3, 0.07, 0.4)],
            tier_counts=(5, 5, 5, 5, 4),
            overhang_ts=(0.20, 0.46, 0.70, 0.86),
            cap_count=7, back_count=7,
            scree_clusters=[(0.20, 8), (0.50, 9), (0.78, 8)],
            back_rubble=6,
        )
    if kind == "exit":
        return dict(
            seed=2741, n_mid=10,
            env=[(0.0, 1.00), (0.20, 1.04), (0.42, 0.86), (0.64, 0.58), (0.84, 0.28), (1.0, 0.0)],
            z_waves=[(1.3, 0.09, 0.6), (2.4, 0.05, 1.8)],
            r_waves=[(1.1, 0.12, 0.9), (2.2, 0.07, 2.1)],
            tier_counts=(5, 5, 5, 4, 4),
            overhang_ts=(0.18, 0.38, 0.58, 0.72),
            cap_count=6, back_count=5,
            scree_clusters=[(0.16, 7), (0.44, 9), (0.74, 12), (0.91, 9)],
            back_rubble=6,
        )
    if kind == "entrance":
        return dict(
            seed=2753, n_mid=10,
            env=[(0.0, 0.0), (0.16, 0.26), (0.36, 0.56), (0.58, 0.86), (0.80, 1.04), (1.0, 1.00)],
            z_waves=[(1.3, 0.09, 1.5), (2.4, 0.05, 0.2)],
            r_waves=[(1.1, 0.12, 2.0), (2.2, 0.07, 0.7)],
            tier_counts=(5, 5, 5, 4, 4),
            overhang_ts=(0.30, 0.48, 0.66, 0.84),
            cap_count=6, back_count=5,
            scree_clusters=[(0.08, 9), (0.24, 12), (0.52, 9), (0.82, 7)],
            back_rubble=6,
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


# --- Geometry builders -------------------------------------------------------------

def _build_core_body(part, kind, prof, rng, planes):
    """Watertight stepped-basalt core body matching canonical EDGE_PROFILE at connected edges.
    Subtly recesses inside the front hero cantilevered slabs so deep horizontal crevices read crisp."""
    fn = _path_fn(kind)
    L = _path_length(kind)
    has_start = kind != "entrance"
    has_end = kind != "exit"
    t_joint_s = JOINT_LEN / L if has_start else 0.0
    t_joint_e = 1.0 - JOINT_LEN / L if has_end else 1.0

    n_mid = prof["n_mid"]
    ts = []
    if has_start:
        ts.extend((0.0, t_joint_s))
    else:
        ts.append(0.0)
    for i in range(1, n_mid):
        ts.append(t_joint_s + (t_joint_e - t_joint_s) * i / n_mid)
    if has_end:
        ts.extend((t_joint_e, 1.0))
    else:
        ts.append(1.0)

    rings = []
    ring_seam_normals = []
    for idx, t in enumerate(ts):
        on_start = has_start and idx == 0
        on_end = has_end and idx == len(ts) - 1
        on_edge = on_start or on_end
        is_open_tip = (not has_start and idx == 0) or (not has_end and idx == len(ts) - 1)
        s_scale = 0.0 if is_open_tip else fn(t)[2]

        if has_start and has_end:
            wob = _smooth(t_joint_s, t_joint_s + 0.14, t) * _smooth(t_joint_e, t_joint_e - 0.14, t)
        elif has_start:
            wob = _smooth(t_joint_s, t_joint_s + 0.14, t)
        else:
            wob = _smooth(t_joint_e, t_joint_e - 0.14, t)

        env_mul = _interp_env(prof["env"], t)
        zw = _wave_offset(t, prof["z_waves"]) * wob
        rw = _wave_offset(t, prof["r_waves"]) * wob
        reach = (0.28 + 0.72 * s_scale) if kind in ("exit", "entrance") else 1.0

        ring = []
        for k, (r_base, z_base) in enumerate(EDGE_PROFILE):
            if on_edge:
                pt = _frame(fn, t, r_base, z_base)
            elif is_open_tip:
                pt = _clamp_pt(_frame(fn, t, r_base * 0.22, 0.0), planes, EDGE_CLEAR)
            else:
                r = r_base * reach
                z = z_base
                if 1 <= k <= 5:
                    # Back slope undulating basalt steps.
                    r += rw * 0.75 + wob * rng.uniform(-0.07, 0.07)
                    z_tgt = z_base * (env_mul if kind in ("exit", "entrance") else (1.0 + wob * (env_mul - 1.0) * 0.75))
                    z = max(0.05, z_tgt + zw * (0.45 + 0.12 * k))
                elif 6 <= k <= 7:
                    # Mesa top tucked slightly below top crust plates.
                    r += rw * 0.65 + wob * rng.uniform(-0.06, 0.06)
                    z_tgt = z_base * (env_mul if kind in ("exit", "entrance") else (1.0 + wob * (env_mul - 1.0) * 0.80))
                    z = max(0.06, min(HEIGHT * 0.94, z_tgt + zw * 0.85 - wob * 0.06))
                elif 8 <= k <= 12:
                    # Slight wavy recession behind sculpted cantilevered basalt slabs while
                    # keeping connected edge shelves flush across piece joints.
                    shelf_push = 0.04 if k in (9, 11) else -0.06
                    r += rw * 1.05 + wob * shelf_push + wob * rng.uniform(-0.06, 0.04)
                    z_tgt = z_base * (env_mul if kind in ("exit", "entrance") else (1.0 + wob * (env_mul - 1.0) * 0.70))
                    z = max(0.05, min(HEIGHT * 0.90, z_tgt + zw * 1.15))
                elif k == 13:
                    r += rw * 0.50 + wob * rng.uniform(-0.10, 0.12)
                    z = max(0.02, z_base * (0.50 + 0.50 * s_scale))
                else:
                    # Ground anchor toes at z == 0.0.
                    r += rw * 0.35 + wob * rng.uniform(-0.08, 0.09)
                    z = 0.0
                pt = _clamp_pt(_frame(fn, t, r, z), planes, EDGE_CLEAR)
            ring.append(pt)
        rings.append(ring)
        if on_start:
            ring_seam_normals.append(_edge_ring_normals(kind, 0.0))
        elif on_end:
            ring_seam_normals.append(_edge_ring_normals(kind, 1.0))
        else:
            ring_seam_normals.append(None)

    m = len(EDGE_PROFILE)
    for i in range(len(rings) - 1):
        a, b = rings[i], rings[i + 1]
        na_ring, nb_ring = ring_seam_normals[i], ring_seam_normals[i + 1]
        for k in range(m - 1):
            mat = EDGE_SWATCHES[k]
            q0, q1, q2, q3 = a[k], a[k + 1], b[k + 1], b[k]
            if na_ring is not None or nb_ring is not None:
                fn1 = _unit_safe(_newell([q0, q1, q2, q3]))
                n0 = na_ring[k] if na_ring is not None else fn1
                n1 = na_ring[k + 1] if na_ring is not None else fn1
                n2 = nb_ring[k + 1] if nb_ring is not None else fn1
                n3 = nb_ring[k] if nb_ring is not None else fn1
                _add_quad(part, mat, q0, q1, q2, q3, normals=(n0, n1, n2, n3))
            else:
                # Subtle dark charcoal rock variation along interior basal risers.
                if 12 <= k <= 13 and rng.random() < 0.25:
                    mat = "vulcanus_cleft"
                _add_quad(part, mat, q0, q1, q2, q3)

    # Strictly outward ear-clipped edge caps (zero folded concave slivers!).
    if has_start:
        _, tang, _ = fn(0.0)
        _add_ear_clipped_cap(part, rings[0], (-tang[0], -tang[1], 0.0), mat="vulcanus_cleft")
    if has_end:
        _, tang, _ = fn(1.0)
        _add_ear_clipped_cap(part, rings[-1], (tang[0], tang[1], 0.0), mat="vulcanus_cleft")


def _add_basalt_slab(part, fn, L, s0, s1, r_back, r_front, z_bot, z_top,
                     z_wave_amp, r_wave_amp, phase, rng, planes,
                     is_overhang=False, ground_anchor=False,
                     edge_blend_s=False, edge_blend_e=False,
                     edge_z_bot=None, edge_z_top=None, edge_r_front=None):
    """Sculpt one cantilevered, wavy-edged Vulcanus basalt strata slab.

    Uses 3 longitudinal stations (s0, sm, s1) with a 6-point cross-section wrapping:
      0: back bottom -> 1: back top -> 2: front crest rim -> 3: jutting prow ->
      4: undercut chin -> 5: recessed underside throat.
    When edge_blend_s/e is True, the outer station smoothly meets the canonical EDGE_PROFILE
    shelf elevation & overhang so joined cliff pieces flow seamlessly across the edge plane.
    """
    if s1 - s0 < 0.14 or z_top - z_bot < 0.12:
        return
    t_mid = min(1.0, max(0.0, 0.5 * (s0 + s1) / L))
    _, tang_xy, _ = fn(t_mid)

    def pt_at(s, r, z):
        t = min(1.0, max(0.0, s / L))
        return _clamp_pt(_frame(fn, t, r, max(0.0, z)), planes, EDGE_CLEAR)

    sm = 0.5 * (s0 + s1) + rng.uniform(-0.14, 0.14) * (s1 - s0)
    stations = (s0, sm, s1)
    rings = []
    for idx, s in enumerate(stations):
        at_edge = (idx == 0 and edge_blend_s) or (idx == 2 and edge_blend_e)
        end_k = 0.78 if idx in (0, 2) else 1.0
        wave_u = sin(phase + idx * 1.75)
        zw = 0.0 if at_edge else wave_u * z_wave_amp + (rng.uniform(-0.04, 0.04) if idx == 1 else rng.uniform(-0.02, 0.02))
        rw = 0.0 if at_edge else cos(phase * 0.8 + idx * 1.55) * r_wave_amp

        if at_edge and edge_z_bot is not None and edge_z_top is not None:
            zb = edge_z_bot
            zt = edge_z_top
            thick = max(0.14, zt - zb)
            rf = edge_r_front if edge_r_front is not None else r_front
            rf_rim = rf - 0.10
            rf_belly = rf + 0.02
            rf_under = max(r_back + 0.10, rf - 0.16)
        else:
            thick = max(0.14, (z_top - z_bot) * (0.88 if idx in (0, 2) else 1.10))
            zb = 0.0 if ground_anchor else max(0.04, z_bot + zw - (0.04 if idx == 1 else 0.0))
            zt = zb + thick
            if is_overhang:
                zt = min(HEIGHT * 1.02, zt + 0.04 * (1.0 if idx == 1 else 0.0))
            rf = r_front + rw + (0.14 if (is_overhang and idx == 1) else 0.0)
            rf = r_back + (rf - r_back) * (0.84 + 0.16 * end_k)
            rf_rim = rf - rng.uniform(0.06, 0.14)
            rf_belly = rf + rng.uniform(0.03, 0.10)  # Slight protruding jagged basalt lip.
            rf_under = max(r_back + 0.10, rf - rng.uniform(0.18, 0.34))

        z_lip = zt - thick * (0.16 if at_edge else rng.uniform(0.18, 0.30))
        z_prow = z_lip - thick * (0.34 if at_edge else rng.uniform(0.28, 0.42))
        z_throat = zb + thick * (0.10 if not ground_anchor else 0.0)

        ring = [
            pt_at(s, r_back, zb),              # 0: back bottom (buried in core)
            pt_at(s, r_back, zt + 0.01),       # 1: back top (buried in core)
            pt_at(s, rf_rim, zt),              # 2: ash-grey shelf rim back/edge
            pt_at(s, rf_belly, z_lip),         # 3: jutting basalt brow lip
            pt_at(s, rf - 0.04, z_prow),       # 4: lower stepped riser cheek
            pt_at(s, rf_under, z_throat),      # 5: sharp recessed undercut throat
        ]
        rings.append(ring)

    # Emit quads along the 2 spans: strictly outward winding (k -> k+1, span i -> i+1).
    roles = ("top", "front", "front", "underside", "underside")
    for i in range(2):
        a, b = rings[i], rings[i + 1]
        for k in range(5):
            # Skip buried back seam face (k == 5 -> 0) and bottom face if ground-anchored.
            if k == 4 and ground_anchor:
                continue
            _add_oriented_quad(part, a[k], a[k + 1], b[k + 1], b[k],
                               tang_xy, role=roles[k], rng=rng)

    # Broken angular shear end-caps (ear-clipped strictly outward).
    t0 = min(1.0, max(0.0, s0 / L))
    t1 = min(1.0, max(0.0, s1 / L))
    _, tang0, _ = fn(t0)
    _, tang1, _ = fn(t1)
    _add_ear_clipped_cap(part, rings[0], (-tang0[0], -tang0[1], 0.0), mat="vulcanus_cleft")
    _add_ear_clipped_cap(part, rings[-1], (tang1[0], tang1[1], 0.0), mat="vulcanus_cleft")


def _add_mesa_cap_plate(part, center, sx, sy, sz, yaw, tilt, rng, planes, tang_xy):
    """Broken flat-top cooled basalt mesa plate capping the cliff rim."""
    cx, cy, cz = center
    c, s = cos(yaw), sin(yaw)
    n_sides = 6
    bot, top = [], []
    for i in range(n_sides):
        a = tau * i / n_sides + rng.uniform(-0.18, 0.18)
        rad = rng.uniform(0.76, 1.18)
        lx, ly = cos(a) * sx * rad, sin(a) * sy * rad
        wx = cx + (lx * c - ly * s)
        wy = cy + (lx * s + ly * c)
        z_t = tilt * (lx / max(0.1, sx))
        bot.append(_clamp_pt((wx, wy, max(0.0, cz - sz * 0.85)), planes, EDGE_CLEAR))
        top.append(_clamp_pt((wx * 0.96 + cx * 0.04, wy * 0.96 + cy * 0.04,
                              max(0.06, cz + sz * rng.uniform(0.55, 0.92) + z_t)),
                             planes, EDGE_CLEAR))
    for i in range(n_sides):
        j = (i + 1) % n_sides
        _add_oriented_quad(part, bot[i], bot[j], top[j], top[i], tang_xy, role="front", rng=rng)
    tc = _clamp_pt((cx, cy, max(0.08, cz + sz * 0.88)), planes, EDGE_CLEAR)
    for i in range(n_sides):
        j = (i + 1) % n_sides
        _add_oriented_tri(part, tc, top[i], top[j], tang_xy, role="top", rng=rng)


def _add_back_step(part, fn, t, r_back, r_front, w, z_bot, z_top, rng, planes):
    """Stepped horizontal basalt terrace ledge on the high-ground back slope (360-deg detail)."""
    p, tang, _ = fn(t)
    rx, ry = tang[1], -tang[0]
    tx, ty = tang[0] * w * 0.5, tang[1] * w * 0.5
    c0x, c0y = p[0] + rx * r_back, p[1] + ry * r_back
    c1x, c1y = p[0] + rx * r_front, p[1] + ry * r_front

    def c_pt(px, py, z):
        return _clamp_pt((px, py, max(0.0, z)), planes, EDGE_CLEAR)

    # Back-side ledge looks toward -right (North); build outward-facing stepped slab.
    b_l = c_pt(c0x - tx * 0.92, c0y - ty * 0.92, z_bot)
    b_m = c_pt(c0x - rx * rng.uniform(0.10, 0.22), c0y - ry * rng.uniform(0.10, 0.22), z_bot)
    b_r = c_pt(c0x + tx * 0.92, c0y + ty * 0.92, z_bot)
    t_l = c_pt(c0x - tx * 0.78 + rx * 0.14, c0y - ty * 0.78 + ry * 0.14, z_top * 0.90)
    t_m = c_pt(c0x - rx * 0.04, c0y - ry * 0.04, z_top)
    t_r = c_pt(c0x + tx * 0.78 + rx * 0.14, c0y + ty * 0.78 + ry * 0.14, z_top * 0.92)
    f_l = c_pt(c1x - tx * 0.74, c1y - ty * 0.74, z_top * 0.94)
    f_r = c_pt(c1x + tx * 0.74, c1y + ty * 0.74, z_top * 0.96)

    # Outer rear basalt risers facing away from low ground (-right).
    _add_quad(part, "vulcanus_rock", b_r, b_m, t_m, t_r)
    _add_quad(part, "vulcanus_rock", b_m, b_l, t_l, t_m)
    # Flat cooled ash-grey top terrace tread.
    _add_face(part, "vulcanus_crest", [t_l, t_m, t_r])
    _add_face(part, "vulcanus_crest", [t_l, t_r, f_r, f_l])
    # Dark side fracture cheeks.
    _add_face(part, "vulcanus_cleft", [b_r, t_r, f_r])
    _add_face(part, "vulcanus_cleft", [b_l, f_l, t_l])


def _add_basalt_boulder(part, center, rx, ry, rz, rng, planes):
    """Sharp flat-faceted angular volcanic basalt boulder (18 tris), ground anchored."""
    cx, cy, cz = center
    yaw = rng.uniform(0.0, tau)
    cyw, syw = cos(yaw), sin(yaw)

    def xform(lx, ly, lz):
        wx = cx + (lx * cyw - ly * syw)
        wy = cy + (lx * syw + ly * cyw)
        wz = max(0.0, cz + lz)
        return _clamp_pt((wx, wy, wz), planes, EDGE_CLEAR)

    n_sides = 6
    bot_ring, mid_ring = [], []
    for i in range(n_sides):
        a = tau * i / n_sides + rng.uniform(-0.22, 0.22)
        rb = rng.uniform(0.76, 1.15)
        rm = rng.uniform(0.82, 1.20)
        bot_ring.append(xform(cos(a) * rx * rb, sin(a) * ry * rb, 0.0))
        mid_ring.append(xform(cos(a) * rx * rm, sin(a) * ry * rm, rz * rng.uniform(0.38, 0.72)))
    top_pt = xform(rng.uniform(-0.22, 0.22) * rx, rng.uniform(-0.22, 0.22) * ry, rz)

    for i in range(n_sides):
        j = (i + 1) % n_sides
        side_mat = "vulcanus_cleft" if (i % 3 == 0) else ("charcoal" if (i == 4 and rng.random() < 0.35) else "vulcanus_rock")
        _add_quad(part, side_mat, bot_ring[i], bot_ring[j], mid_ring[j], mid_ring[i])
        top_n = _unit_safe(_newell([mid_ring[i], mid_ring[j], top_pt]))
        tmat = "vulcanus_crest" if (top_n[2] > 0.62 and rng.random() < 0.68) else "vulcanus_rock"
        _add_face(part, tmat, [mid_ring[i], mid_ring[j], top_pt])


def _add_lava_shard(part, center, sx, sy, sz, rng, planes):
    """Flat broken angular cooled-lava crust flake scattered on the apron (10 tris)."""
    cx, cy, cz = center
    yaw = rng.uniform(0.0, tau)
    cyw, syw = cos(yaw), sin(yaw)
    tilt = rng.uniform(-0.04, 0.04)

    def xform(lx, ly, lz):
        wx = cx + (lx * cyw - ly * syw)
        wy = cy + (lx * syw + ly * cyw)
        return _clamp_pt((wx, wy, max(0.0, cz + lz)), planes, EDGE_CLEAR)

    n_sides = 5
    bot, top = [], []
    for i in range(n_sides):
        a = tau * i / n_sides + rng.uniform(-0.24, 0.24)
        rad = rng.uniform(0.70, 1.24)
        lx, ly = cos(a) * sx * rad, sin(a) * sy * rad
        bot.append(xform(lx, ly, 0.0))
        top.append(xform(lx * 0.88, ly * 0.88, max(0.03, sz + tilt * lx)))

    for i in range(n_sides):
        j = (i + 1) % n_sides
        _add_face(part, "vulcanus_cleft" if i % 2 == 0 else "vulcanus_rock",
                  [bot[i], bot[j], top[j], top[i]])
    top_mat = "vulcanus_crest" if rng.random() < 0.55 else "vulcanus_rock"
    _add_face(part, top_mat, top)


def build_cliff(kind, variant=0):
    """Build one Vulcanus cliff piece as a forge.Model."""
    if kind not in ("sides", "outer", "inner", "exit", "entrance"):
        raise ValueError(f"Unknown cliff kind: {kind}")
    if variant != 0:
        raise ValueError(f"Vulcanus cliffs have single canonical variant 0, got {variant}")
    name = f"cliff-vulcanus-{kind}"
    prof = _piece_profile(kind)
    rng = random.Random(prof["seed"])
    fn = _path_fn(kind)
    L = _path_length(kind)
    planes = _edge_planes(kind)

    model = forge.Model(name)
    body = model.body

    # 1. Watertight stepped-basalt core body matching exact canonical edge cross-sections.
    _build_core_body(body, kind, prof, rng, planes)

    # 2. Five stacked wavy horizontal cantilevered basalt strata tiers.
    #    (z_bot, z_top, r_back, r_front_base, z_wave_amp, r_wave_amp, ground_anchor, edge_r)
    tiers = (
        (0.00, 0.44,  0.14, 0.92, 0.06, 0.15, True,  0.90),  # 0: basal stepped plinth shelves
        (0.40, 0.86, -0.02, 0.74, 0.10, 0.18, False, 0.70),  # 1: jutting lower shelf brow
        (0.84, 1.32, -0.14, 0.56, 0.11, 0.17, False, 0.52),  # 2: mid-wall wavy basalt band
        (1.30, 1.78, -0.24, 0.48, 0.10, 0.15, False, 0.46),  # 3: upper cantilevered shelf band
        (1.76, 2.24, -0.44, 0.34, 0.07, 0.12, False, 0.30),  # 4: high mesa rim basalt cap tier
    )
    has_start = kind != "entrance"
    has_end = kind != "exit"
    s_start = EDGE_CLEAR + 0.004 if has_start else 0.24
    s_end = L - (EDGE_CLEAR + 0.004) if has_end else L - 0.24
    span = s_end - s_start

    for ti, ((zb, zt, rb, rf, zw_a, rw_a, g_anc, edge_r), count) in enumerate(zip(tiers, prof["tier_counts"])):
        # Alternate longitudinal offset per tier for authentic interlocking running-bond strata.
        phase_base = ti * 1.45 + rng.uniform(0.0, tau)
        weights = [rng.uniform(0.75, 1.35) for _ in range(count)]
        w_sum = sum(weights)
        s_cur = s_start
        for si, w in enumerate(weights):
            seg = span * w / w_sum
            s0 = s_cur - (rng.uniform(0.04, 0.12) if si > 0 else 0.0)
            s1 = s_cur + seg + (rng.uniform(0.04, 0.12) if si < count - 1 else 0.0)
            s_cur += seg
            s0 = max(s_start, s0)
            s1 = min(s_end, s1)
            tm = 0.5 * (s0 + s1) / L
            sc = fn(tm)[2]
            env_m = _interp_env(prof["env"], tm)
            if kind in ("exit", "entrance") and env_m < (zb / HEIGHT) + 0.08:
                continue
            reach = (0.30 + 0.70 * sc) if kind in ("exit", "entrance") else 1.0
            h_shift = _wave_offset(tm, prof["z_waves"]) * 0.85
            if kind in ("exit", "entrance"):
                tier_z_top = min(HEIGHT * env_m * 1.05, zt + h_shift)
                tier_z_bot = max(0.0, min(tier_z_top - 0.16, zb + h_shift))
            else:
                tier_z_bot = max(0.0, zb + h_shift + rng.uniform(-0.04, 0.05))
                tier_z_top = min(HEIGHT * 1.03, zt + h_shift + rng.uniform(-0.04, 0.06))
            r_shift = _wave_offset(tm, prof["r_waves"]) * 0.65
            slab_rf = (rf + r_shift + rng.uniform(-0.07, 0.09)) * reach
            slab_rb = rb * reach
            eb_s = has_start and (si == 0)
            eb_e = has_end and (si == count - 1)
            _add_basalt_slab(body, fn, L, s0, s1, slab_rb, slab_rf,
                             tier_z_bot, tier_z_top, zw_a, rw_a,
                             phase_base + si * 2.1, rng, planes,
                             is_overhang=False, ground_anchor=g_anc,
                             edge_blend_s=eb_s, edge_blend_e=eb_e,
                             edge_z_bot=zb, edge_z_top=zt, edge_r_front=edge_r)

    # 3. Bold cantilevered overhang ledges projecting out over recessed shadow crevices.
    for oi, t_o in enumerate(prof["overhang_ts"]):
        sc = fn(t_o)[2]
        if sc < 0.25:
            continue
        env_m = _interp_env(prof["env"], t_o)
        reach = (0.30 + 0.70 * sc) if kind in ("exit", "entrance") else 1.0
        half_w = rng.uniform(0.32, 0.50)
        s0 = max(s_start + 0.04, t_o * L - half_w)
        s1 = min(s_end - 0.04, t_o * L + half_w)
        z_lvl = rng.choice((0.76, 1.18, 1.56, 1.88)) * (env_m if kind in ("exit", "entrance") else 1.0)
        if z_lvl < 0.26:
            continue
        thick = rng.uniform(0.24, 0.34)
        rf_ov = (rng.uniform(0.62, 0.86) + (0.14 if z_lvl < 1.25 else 0.0)) * reach
        _add_basalt_slab(body, fn, L, s0, s1, 0.02 * reach, rf_ov,
                         z_lvl - thick * 0.5, z_lvl + thick * 0.5,
                         0.06, 0.12, oi * 2.3 + rng.uniform(0.0, 1.2), rng, planes,
                         is_overhang=True, ground_anchor=False)

    # 4. Flat-top cooled ash-grey mesa crust cap plates along the high-ground brow.
    n_caps = prof["cap_count"]
    for i in range(n_caps):
        tc = 0.08 + 0.84 * (i + rng.uniform(0.15, 0.85)) / n_caps
        sc = fn(tc)[2]
        env_m = _interp_env(prof["env"], tc)
        if sc < 0.30 or env_m < 0.36:
            continue
        reach = (0.30 + 0.70 * sc) if kind in ("exit", "entrance") else 1.0
        r_c = rng.uniform(-0.56, 0.02) * reach
        z_c = min(HEIGHT * 0.96, 2.18 * env_m + _wave_offset(tc, prof["z_waves"]) * 0.65)
        sx = rng.uniform(0.28, 0.44)
        sy = rng.uniform(0.22, 0.34)
        sz = rng.uniform(0.12, 0.22)
        pos = _frame(fn, tc, r_c, z_c)
        if _inside_xy((pos[0], pos[1]), planes, max(sx, sy) * 1.15 + EDGE_CLEAR):
            _add_mesa_cap_plate(body, pos, sx, sy, sz, rng.uniform(0.0, tau),
                                rng.uniform(-0.07, 0.07), rng, planes, fn(tc)[1])

    # 5. Stepped basalt back-slope terrace ledges so rear/high-ground views match 360 deg.
    n_back = prof["back_count"]
    for i in range(n_back):
        tr = 0.12 + 0.76 * (i + rng.uniform(0.15, 0.85)) / n_back
        sc = fn(tr)[2]
        env_m = _interp_env(prof["env"], tr)
        if sc < 0.35 or env_m < 0.42:
            continue
        w_r = rng.uniform(0.56, 0.88)
        if _inside_xy(_frame(fn, tr, -1.16, 0.0)[:2], planes, w_r * 0.55 + EDGE_CLEAR):
            tier_choice = 0 if (i % 2 == 0) else 1
            zb = 0.0 if tier_choice == 0 else 0.56 * env_m
            zt = (0.72 if tier_choice == 0 else 1.48) * env_m
            rb = -1.32 if tier_choice == 0 else -1.04
            rf = -0.78 if tier_choice == 0 else -0.52
            _add_back_step(body, fn, tr, rb, rf, w_r, zb, zt, rng, planes)

    # 6. Jagged angular basalt talus boulders & flat cooled-lava shards across the apron.
    for tc, count in prof["scree_clusters"]:
        for _ in range(count):
            t = min(0.97, max(0.03, tc + rng.uniform(-0.10, 0.10)))
            sc = fn(t)[2]
            if kind in ("exit", "entrance") and sc < 0.18:
                r = rng.uniform(-0.46, 1.12)
            else:
                r_max = 1.66 if kind != "inner" else 1.56
                r = rng.uniform(0.86, r_max) * ((0.35 + 0.65 * sc) if kind in ("exit", "entrance") else 1.0)
            size = rng.uniform(0.09, 0.24)
            pos = _frame(fn, t, r, 0.0)
            if _inside_xy((pos[0], pos[1]), planes, size * 1.30 + EDGE_CLEAR):
                if rng.random() < 0.38:
                    _add_lava_shard(body, pos, size * rng.uniform(1.05, 1.55),
                                    size * rng.uniform(0.78, 1.22),
                                    size * rng.uniform(0.28, 0.48),
                                    rng, planes)
                else:
                    _add_basalt_boulder(body, pos, size * rng.uniform(0.95, 1.38),
                                        size * rng.uniform(0.80, 1.26),
                                        size * rng.uniform(0.54, 1.08),
                                        rng, planes)

    # Sparse basalt chunks on the high-ground back ash rim.
    n_br = prof["back_rubble"]
    for i in range(n_br):
        tb = 0.10 + 0.80 * (i + rng.uniform(0.10, 0.90)) / n_br
        sc = fn(tb)[2]
        if sc < 0.28:
            continue
        size = rng.uniform(0.09, 0.19)
        pos = _frame(fn, tb, rng.uniform(-1.46, -1.08), 0.0)
        if _inside_xy((pos[0], pos[1]), planes, size * 1.30 + EDGE_CLEAR):
            _add_basalt_boulder(body, pos, size * 1.32, size * 1.06, size * 0.64, rng, planes)

    return model


def build_all_cliffs():
    """Return list of all 5 Vulcanus cliff forge.Models."""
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
    # Expected outward cap normals in Godot coords (x east, y up, z south).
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
                swatches.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))
    assert len(swatches) <= MAX_SWATCHES, f"{m.name} uses {len(swatches)} swatches (> {MAX_SWATCHES})"
    assert tris <= BUDGET, f"{m.name} has {tris} tris (> budget {BUDGET})"
    return tris, len(swatches)


def validate(out_dir=DEFAULT_OUT, export=True):
    """Build (and optionally export) all 5 Vulcanus cliff GLBs and verify geometry + EXACT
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
        assert lo_y >= -0.08, f"{name} dips below -0.08 (min_y={lo_y:.4f})"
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
        print(f"{name:24s}  {info['tris']:4d}/{BUDGET} tris  {info['swatches']:2d} sw  "
              f"y=[{info['min_y']:+.3f},{info['max_y']:.2f}]  "
              f"seam={info['edge_pts']}  beyond={info['max_beyond']:.4f}")
    print(f"OK: 5 Vulcanus cliffs exported to {out_dir} | canonical seam={report['canonical_count']} pts | "
          f"max_beyond={report['max_beyond']:.4f}")
    print("Canonical:", report["canonical"])


if __name__ == "__main__":
    main()
