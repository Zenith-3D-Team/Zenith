"""Wave 1 hero intermediate 3D PBR items for Zenith Foundry pack.

Builds:
  - battery
  - electric-engine-unit
  - explosives
  - flying-robot-frame
  - low-density-structure

Run standalone to export GLBs into model-packs/foundry/items/<name>.glb.
"""
from __future__ import annotations

from math import cos, pi, radians, sin, sqrt, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
OUT_DIR = ROOT / "model-packs" / "foundry" / "items"

if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import (  # noqa: E402
    ItemModel,
    Z,
    add,
    basis,
    dot,
    mul,
    sub,
    unit,
)


# ---------------------------------------------------------------------------
# Local geometry helpers
# ---------------------------------------------------------------------------

def _stadium_pts(half_straight: float, radius: float, segs_arc: int = 5):
    """Counter-clockwise stadium (pill) perimeter in XY."""
    pts = []
    # Right semicircle (+X): -pi/2 -> +pi/2
    for i in range(segs_arc + 1):
        a = -0.5 * pi + pi * (i / segs_arc)
        pts.append((half_straight + radius * cos(a), radius * sin(a)))
    # Left semicircle (-X): +pi/2 -> +3*pi/2
    for i in range(segs_arc + 1):
        a = 0.5 * pi + pi * (i / segs_arc)
        pts.append((-half_straight + radius * cos(a), radius * sin(a)))
    return pts


def _extrude_loop(m: ItemModel, mat: str, lo_pts, hi_pts, normals=None, flip=False):
    """Connect two equal-length closed 3D loops with quads."""
    n = len(lo_pts)
    for i in range(n):
        j = (i + 1) % n
        u0, u1 = i / n, (i + 1) / n
        if flip:
            quad = [lo_pts[j], lo_pts[i], hi_pts[i], hi_pts[j]]
            ns = [normals[j], normals[i], normals[i], normals[j]] if normals else None
        else:
            quad = [lo_pts[i], lo_pts[j], hi_pts[j], hi_pts[i]]
            ns = [normals[i], normals[j], normals[j], normals[i]] if normals else None
        m.face(mat, quad, uv=((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)), normals=ns)


def _frustum(m: ItemModel, mat: str, a, b, r1, r2, n=10, top_cap=True, bot_cap=False, cap_mat=None):
    """Smooth frustum with optional top/bottom caps to avoid hidden faces."""
    axis = sub(b, a)
    h = sqrt(dot(axis, axis))
    if h < 1e-9:
        return
    w = mul(axis, 1.0 / h)
    u, v = basis(w)
    slope = (r1 - r2) / h
    dirs = [add(mul(u, cos(tau * i / n)), mul(v, sin(tau * i / n))) for i in range(n)]
    lo = [add(a, mul(d, r1)) for d in dirs]
    hi = [add(b, mul(d, r2)) for d in dirs]
    ns = [unit(add(d, mul(w, slope))) for d in dirs]
    _extrude_loop(m, mat, lo, hi, normals=ns)
    cm = cap_mat or mat
    if bot_cap:
        m.face(cm, lo[::-1], normals=[mul(w, -1.0)] * n)
    if top_cap:
        m.face(cm, hi, normals=[w] * n)


def _revolve_x(m: ItemModel, rings, n=10, phase=0.0, cap_lo=None, cap_hi=None):
    """Revolve profile along X: rings = [(x, r), ...] and seg mats supplied via pairs.

    `rings` is a list of (x, r, mat_to_next) tuples; last item's mat is ignored.
    """
    ang = [phase + tau * i / n for i in range(n)]
    yz = [(cos(a), sin(a)) for a in ang]
    loops = [[(x, r * cy, r * sz) for cy, sz in yz] for x, r, _ in rings]
    for k in range(len(rings) - 1):
        x0, r0, mat = rings[k]
        x1, r1, _ = rings[k + 1]
        dx = x1 - x0
        dr = r1 - r0
        ln = sqrt(dx * dx + dr * dr)
        if ln < 1e-9:
            continue
        nx_c = -dr / ln
        nr_c = dx / ln
        ns = [unit((nx_c, nr_c * cy, nr_c * sz)) for cy, sz in yz]
        # Winding: loop advances +angle in (Y,Z) around +X, so outward normal matches (lo[i], lo[j], hi[j], hi[i]) -> flip check
        p0, p1 = loops[k], loops[k + 1]
        for i in range(n):
            j = (i + 1) % n
            u0, u1 = i / n, (i + 1) / n
            m.face(
                mat,
                [p0[i], p0[j], p1[j], p1[i]],
                uv=((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)),
                normals=[ns[i], ns[j], ns[j], ns[i]],
            )
    if cap_lo is not None:
        m.face(cap_lo, loops[0][::-1], normals=[(-1.0, 0.0, 0.0)] * n)
    if cap_hi is not None:
        m.face(cap_hi, loops[-1], normals=[(1.0, 0.0, 0.0)] * n)


def _beam_open(m: ItemModel, mat: str, a, b, w, h, up=Z, cap_a=False, cap_b=False):
    """Rectangular bar with optional end caps."""
    axis = sub(b, a)
    ln = sqrt(dot(axis, axis))
    if ln < 1e-9:
        return
    d = mul(axis, 1.0 / ln)
    u, v = basis(d, up)
    hw, hh = w * 0.5, h * 0.5

    def ring_at(p):
        return [
            add(p, add(mul(u, -hw), mul(v, -hh))),
            add(p, add(mul(u, hw), mul(v, -hh))),
            add(p, add(mul(u, hw), mul(v, hh))),
            add(p, add(mul(u, -hw), mul(v, hh))),
        ]

    r0, r1 = ring_at(a), ring_at(b)
    _extrude_loop(m, mat, r0, r1)
    if cap_a:
        m.face(mat, r0[::-1], normals=[mul(d, -1.0)] * 4)
    if cap_b:
        m.face(mat, r1, normals=[d] * 4)


# ---------------------------------------------------------------------------
# 1. battery (~0.24 x 0.14 x 0.155)
# ---------------------------------------------------------------------------

def build_battery() -> ItemModel:
    m = ItemModel("battery")
    m.mat("case", "#4c545a", metallic=0.66, roughness=0.40, kind="metal")
    m.mat("case_dark", "#282d33", metallic=0.48, roughness=0.54, kind="iron")
    m.mat("rim", "#747670", metallic=0.74, roughness=0.32, kind="metal")
    m.mat("plate", "#889fae", metallic=0.40, roughness=0.40, kind="painted")
    m.mat("plate_rib", "#677c8a", metallic=0.48, roughness=0.44, kind="painted")
    m.mat("red", "#e21e14", metallic=0.06, roughness=0.32, kind="painted")
    m.mat("blue", "#1e90ec", metallic=0.06, roughness=0.32, kind="painted")
    m.mat("brass", "#e8a836", metallic=0.90, roughness=0.24, kind="metal")

    half_s = 0.050
    r_out = 0.064
    # A tall can lying on the diagonal, red terminal front-left and blue back-right, as the icon's.
    xf = m.xf(rot=(0.0, 0.0, radians(36.0)))

    p_bot = [(x, y, 0.0) for x, y in _stadium_pts(half_s, r_out - 0.005, 5)]
    p_lo = [(x, y, 0.010) for x, y in _stadium_pts(half_s, r_out, 5)]
    p_hi = [(x, y, 0.152) for x, y in _stadium_pts(half_s, r_out, 5)]
    p_rim_o = [(x, y, 0.164) for x, y in _stadium_pts(half_s, r_out - 0.005, 5)]
    p_rim_i = [(x, y, 0.164) for x, y in _stadium_pts(half_s, r_out - 0.016, 5)]
    p_well = [(x, y, 0.153) for x, y in _stadium_pts(half_s, r_out - 0.016, 5)]

    n_side = [unit((x - (half_s if x > half_s else (-half_s if x < -half_s else x)), y, 0.0)) for x, y, _ in p_lo]
    _extrude_loop(xf, "case_dark", p_bot, p_lo, normals=n_side)
    xf.face("case_dark", p_bot[::-1], normals=[(0.0, 0.0, -1.0)] * len(p_bot))
    _extrude_loop(xf, "case", p_lo, p_hi, normals=n_side)
    n_bev = [unit((nx * 0.7, ny * 0.7, 0.7)) for nx, ny, _ in n_side]
    _extrude_loop(xf, "rim", p_hi, p_rim_o, normals=n_bev)
    _extrude_loop(xf, "rim", p_rim_o, p_rim_i, normals=[(0.0, 0.0, 1.0)] * len(p_rim_o))
    n_in = [mul(nn, -1.0) for nn in n_side]
    _extrude_loop(xf, "case_dark", p_well, p_rim_i, normals=n_in, flip=True)
    xf.face("plate", p_well, normals=[(0.0, 0.0, 1.0)] * len(p_well))

    # Subtle raised center bridge/rib between the two terminals
    xf.box("plate_rib", (0.0, 0.0, 0.156), (0.056, 0.032, 0.006))

    # Two coloured terminal collars (red positive left -X, blue negative right +X) + brass posts
    for tx, col in ((-0.056, "red"), (0.056, "blue")):
        # Lower flared base flange
        _frustum(xf, col, (tx, 0.0, 0.153), (tx, 0.0, 0.160), 0.039, 0.036, n=10, top_cap=False)
        # Main rounded collar puck
        _frustum(xf, col, (tx, 0.0, 0.160), (tx, 0.0, 0.172), 0.036, 0.029, n=10, top_cap=True)
        # Protruding brass/copper terminal post with top chamfer
        _frustum(xf, "brass", (tx, 0.0, 0.172), (tx, 0.0, 0.190), 0.017, 0.016, n=10, top_cap=False)
        _frustum(xf, "brass", (tx, 0.0, 0.190), (tx, 0.0, 0.195), 0.016, 0.012, n=10, top_cap=True)

    return m


# ---------------------------------------------------------------------------
# 2. electric-engine-unit (~0.26 x 0.18 x 0.17)
# ---------------------------------------------------------------------------

def build_electric_engine_unit() -> ItemModel:
    m = ItemModel("electric-engine-unit")
    m.mat("stator", "#747770", metallic=0.74, roughness=0.38, kind="metal")
    m.mat("rib", "#4d5250", metallic=0.70, roughness=0.48, kind="iron")
    m.mat("bell_dark", "#44474c", metallic=0.66, roughness=0.46, kind="iron")
    m.mat("red", "#d43028", metallic=0.10, roughness=0.34, kind="painted")
    m.mat("steel_bright", "#c0c4be", metallic=0.90, roughness=0.22, kind="metal")
    m.mat("foot", "#3a3e44", metallic=0.56, roughness=0.56, kind="iron")
    m.mat("jbox", "#7c7d74", metallic=0.68, roughness=0.38, kind="metal")

    zc = 0.080
    # The motor lies diagonally, its shaft to the front-left, as the icon draws it.
    body = m.xf(rot=(0.0, 0.0, radians(32.0)))
    # Revolved motor profile along X (shifted up by zc)
    m_local = [
        (-0.104, 0.044, "bell_dark"),
        (-0.084, 0.076, "red"),
        (-0.064, 0.078, "stator"),
        (-0.058, 0.068, "stator"),
        (0.058, 0.068, "stator"),
        (0.064, 0.078, "red"),
        (0.084, 0.074, "bell_dark"),
        (0.100, 0.044, "bell_dark"),
    ]
    n = 10
    phase = pi / n
    ang = [phase + tau * i / n for i in range(n)]
    yz = [(cos(a), sin(a)) for a in ang]
    loops = [[(x, r * cy, zc + r * sz) for cy, sz in yz] for x, r, _ in m_local]
    for k in range(len(m_local) - 1):
        x0, r0, mat = m_local[k]
        x1, r1, _ = m_local[k + 1]
        dx = x1 - x0
        dr = r1 - r0
        ln = sqrt(dx * dx + dr * dr)
        nx_c = -dr / ln
        nr_c = dx / ln
        ns = [unit((nx_c, nr_c * cy, nr_c * sz)) for cy, sz in yz]
        _extrude_loop(body, mat, loops[k], loops[k + 1], normals=ns, flip=False)
    body.face("bell_dark", loops[0][::-1], normals=[(-1.0, 0.0, 0.0)] * n)
    body.face("bell_dark", loops[-1], normals=[(1.0, 0.0, 0.0)] * n)

    # Cooling fins running along the barrel, over its top and sides.
    for deg in (-10.0, 22.0, 54.0, 90.0, 126.0, 158.0, 190.0):
        a = radians(deg)
        body.box("rib", (0.0, 0.072 * cos(a), zc + 0.072 * sin(a)), (0.114, 0.016, 0.014), rot=(a - radians(90.0), 0.0, 0.0))

    # Protruding machined front drive shaft + pulley collar at -X (total X = 0.256)
    _frustum(body, "bell_dark", (-0.104, 0.0, zc), (-0.120, 0.0, zc), 0.030, 0.027, n=8, top_cap=True)
    _frustum(body, "steel_bright", (-0.120, 0.0, zc), (-0.156, 0.0, zc), 0.015, 0.014, n=8, top_cap=True)

    # Wide industrial mounting foot resting flat on ground z=0 (reaches into barrel underside)
    body.box("foot", (0.0, 0.0, 0.012), (0.136, 0.178, 0.024))

    # Compact top terminal/junction box
    body.bevel_box("jbox", (0.0, 0.0, zc + 0.075), (0.068, 0.078, 0.032), bevel=0.006, top_mat="stator")

    return m


# ---------------------------------------------------------------------------
# 3. explosives (~0.25 x 0.18 x 0.11)
# ---------------------------------------------------------------------------

def _tnt_stick(m: ItemModel, cy: float, cz: float, length: float, radius: float, yaw: float):
    """Single cylindrical TNT stick oriented along X, then rotated by yaw."""
    xf = m.xf(rot=(0.0, 0.0, yaw))
    n = 7
    x0, x1 = -length * 0.5, length * 0.5
    ang = [tau * i / n for i in range(n)]
    yz = [(cos(a), sin(a)) for a in ang]
    lo = [(x0, cy + radius * c, cz + radius * s) for c, s in yz]
    hi = [(x1, cy + radius * c, cz + radius * s) for c, s in yz]
    ns = [(0.0, c, s) for c, s in yz]
    for i in range(n):
        j = (i + 1) % n
        u0, u1 = i / n, (i + 1) / n
        xf.face("tnt_red", [lo[i], lo[j], hi[j], hi[i]], uv=((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)), normals=[ns[i], ns[j], ns[j], ns[i]])
    # Rear crimped red cap
    xf.face("tnt_dark", hi, normals=[(1.0, 0.0, 0.0)] * n)
    # Front dark hollow blasting core surrounded by crimson rim
    inner = [(x0, cy + radius * 0.68 * c, cz + radius * 0.68 * s) for c, s in yz]
    for i in range(n):
        j = (i + 1) % n
        xf.face("tnt_red", [inner[i], inner[j], lo[j], lo[i]], normals=[(-1.0, 0.0, 0.0)] * 4)
    xf.face("tnt_core", inner[::-1], normals=[(-1.0, 0.0, 0.0)] * n)


def _bundle_strap_loop(radius_pad: float, r_stick: float):
    """8-vertex rounded convex wrap hugging bottom row of 3 + top row of 2 sticks."""
    r = r_stick + radius_pad
    z_bot = r_stick
    z_top = r_stick + 2.0 * r_stick * 0.866
    d = 2.0 * r_stick
    pts = [
        (-d, z_bot - r),
        (d, z_bot - r),
        (d + r, z_bot - r * 0.15),
        (d + r * 0.82, z_bot + r * 0.65),
        (0.5 * d + r * 0.45, z_top + r),
        (-0.5 * d - r * 0.45, z_top + r),
        (-d - r * 0.82, z_bot + r * 0.65),
        (-d - r, z_bot - r * 0.15),
    ]
    return pts


def build_explosives() -> ItemModel:
    m = ItemModel("explosives")
    m.mat("tnt_red", "#cf371e", metallic=0.04, roughness=0.58, kind="painted")
    m.mat("tnt_dark", "#842012", metallic=0.04, roughness=0.70, kind="painted")
    m.mat("tnt_core", "#232a2d", metallic=0.14, roughness=0.78, kind="rubber")
    m.mat("strap", "#94989c", metallic=0.78, roughness=0.34, kind="metal")
    m.mat("strap_edge", "#525a60", metallic=0.68, roughness=0.46, kind="iron")
    m.mat("fuse", "#262321", metallic=0.0, roughness=0.86, kind="rubber")

    r_s = 0.027
    l_s = 0.210
    yaw = 0.42  # diagonal presentation (~24 deg) matching the Factorio icon
    d = 2.0 * r_s
    z_bot = r_s
    z_top = r_s + d * 0.866

    # Bottom row of 3 sticks + top row of 2 sticks
    centers = [
        (-d, z_bot),
        (0.0, z_bot),
        (d, z_bot),
        (-0.5 * d, z_top),
        (0.5 * d, z_top),
    ]
    for cy, cz in centers:
        _tnt_stick(m, cy, cz, l_s, r_s, yaw)

    # Two metallic strap bands tightly binding the bundle
    xf = m.xf(rot=(0.0, 0.0, yaw))
    loop_yz = _bundle_strap_loop(0.0045, r_s)
    loop_in = _bundle_strap_loop(-0.001, r_s)
    m_len = len(loop_yz)
    for sx in (-0.052, 0.052):
        w = 0.026
        x0, x1 = sx - w * 0.5, sx + w * 0.5
        o0 = [(x0, y, z) for y, z in loop_yz]
        o1 = [(x1, y, z) for y, z in loop_yz]
        i0 = [(x0, y, z) for y, z in loop_in]
        i1 = [(x1, y, z) for y, z in loop_in]
        for k in range(m_len):
            q = (k + 1) % m_len
            xf.face("strap", [o0[k], o0[q], o1[q], o1[k]])
            xf.face("strap_edge", [i0[k], i0[q], o0[q], o0[k]])
            xf.face("strap_edge", [o1[k], o1[q], i1[q], i1[k]])

    # Dark curved fuse cords converging out the front ends (-X)
    gather = (-0.132, 0.0, z_bot + 0.020)
    for cy, cz in centers[:3]:
        xf.cyl("fuse", (-l_s * 0.5 + 0.004, cy, cz), gather, 0.0044, n=4, caps=False)
    tail = [
        gather,
        (-0.150, -0.014, z_bot + 0.008),
        (-0.168, -0.006, z_bot + 0.016),
        (-0.180, -0.024, z_bot + 0.006),
    ]
    for a, b in zip(tail[:-2], tail[1:-1]):
        xf.cyl("fuse", a, b, 0.0050, n=4, caps=False)
    xf.cyl("fuse", tail[-2], tail[-1], 0.0050, n=4, caps=True)

    return m


# ---------------------------------------------------------------------------
# 4. flying-robot-frame (~0.21 x 0.21 x 0.20)
# ---------------------------------------------------------------------------

def build_flying_robot_frame() -> ItemModel:
    m = ItemModel("flying-robot-frame")
    m.mat("shroud_blue", "#76b4c6", metallic=0.62, roughness=0.32, kind="metal")
    m.mat("shroud_trim", "#644a3c", metallic=0.58, roughness=0.52, kind="iron")
    m.mat("strut_steel", "#888f91", metallic=0.78, roughness=0.38, kind="metal")
    m.mat("base_dark", "#444749", metallic=0.62, roughness=0.56, kind="iron")
    m.mat("hub_dark", "#3e342f", metallic=0.68, roughness=0.46, kind="iron")
    m.mat("blade_brass", "#c8ab5c", metallic=0.86, roughness=0.28, kind="metal")
    m.mat("blade_steel", "#bcc3c6", metallic=0.86, roughness=0.26, kind="metal")

    n = 10
    # Thin dark steel base ring grounded at z=0
    m.ring("base_dark", (0.0, 0.0, 0.0), (0.0, 0.0, 0.017), r_out=0.095, r_in=0.072, n=n, smooth=True)

    # Upper rotor shroud ring in brushed light steel-blue with warm metallic-brown lower trim band
    z_sh0, z_sh1, z_sh2 = 0.128, 0.148, 0.194
    r_o, r_i = 0.105, 0.088
    dirs = [(cos(tau * i / n), sin(tau * i / n)) for i in range(n)]
    n_out = [(dx, dy, 0.0) for dx, dy in dirs]
    n_in = [(-dx, -dy, 0.0) for dx, dy in dirs]

    lo_o = [(r_o * dx, r_o * dy, z_sh0) for dx, dy in dirs]
    md_o = [(r_o * dx, r_o * dy, z_sh1) for dx, dy in dirs]
    hi_o = [(r_o * dx, r_o * dy, z_sh2) for dx, dy in dirs]
    lo_i = [(r_i * dx, r_i * dy, z_sh0) for dx, dy in dirs]
    hi_i = [(r_i * dx, r_i * dy, z_sh2) for dx, dy in dirs]

    _extrude_loop(m, "shroud_trim", lo_o, md_o, normals=n_out)
    _extrude_loop(m, "shroud_blue", md_o, hi_o, normals=n_out)
    _extrude_loop(m, "base_dark", lo_i, hi_i, normals=n_in, flip=True)
    _extrude_loop(m, "shroud_blue", hi_o, hi_i, normals=[(0.0, 0.0, 1.0)] * n)
    _extrude_loop(m, "shroud_trim", lo_i, lo_o, normals=[(0.0, 0.0, -1.0)] * n)

    # 4 arched steel strut legs connecting base ring to upper shroud
    for k in range(4):
        ang = tau * (k + 0.5) / 4.0
        ca, sa = cos(ang), sin(ang)
        p0 = (0.084 * ca, 0.084 * sa, 0.014)
        pm = (0.101 * ca, 0.101 * sa, 0.072)
        p1 = (0.095 * ca, 0.095 * sa, 0.132)
        _beam_open(m, "strut_steel", p0, pm, 0.018, 0.015, up=(ca, sa, 0.0))
        _beam_open(m, "strut_steel", pm, p1, 0.018, 0.015, up=(ca, sa, 0.0))

    # Cross spider arms supporting the central hub inside the shroud
    _beam_open(m, "hub_dark", (-0.090, 0.0, 0.138), (0.090, 0.0, 0.138), 0.010, 0.010, up=Z)
    _beam_open(m, "hub_dark", (0.0, -0.090, 0.138), (0.0, 0.090, 0.138), 0.010, 0.010, up=Z)

    # Central hub bearing + rounded dome cap
    _frustum(m, "hub_dark", (0.0, 0.0, 0.128), (0.0, 0.0, 0.162), 0.025, 0.028, n=8, top_cap=False, bot_cap=True)
    m.dome("blade_steel", (0.0, 0.0, 0.162), 0.026, 0.026, 0.026, segs=8, rings=2, bottom=False, smooth=True)

    # 4 pitched propeller blades inside the ring (alternating warm brass & brushed steel)
    for k in range(4):
        ang = tau * k / 4.0 + 0.35
        bmat = "blade_brass" if (k % 2 == 0) else "blade_steel"
        pitch = 0.42
        # Local blade along +X, chord along Y, thickness along Z
        root_w, tip_w = 0.010, 0.026
        r0, r1 = 0.022, 0.083
        th = 0.004
        local_bot = [
            (r0, -root_w, -th * 0.5),
            (r1, -tip_w * 0.85, -th * 0.5),
            (r1, tip_w, -th * 0.5),
            (r0, root_w, -th * 0.5),
        ]
        local_top = [(x, y, z + th) for x, y, z in local_bot]
        xf = m.xf(origin=(0.0, 0.0, 0.156), rot=(pitch, 0.0, ang))
        xf.face(bmat, local_top)
        xf.face(bmat, local_bot[::-1])
        for i in range(4):
            j = (i + 1) % 4
            xf.face(bmat, [local_bot[i], local_bot[j], local_top[j], local_top[i]])

    return m


# ---------------------------------------------------------------------------
# 5. low-density-structure (~0.275 x 0.24 x 0.045)
# ---------------------------------------------------------------------------

def build_low_density_structure() -> ItemModel:
    m = ItemModel("low-density-structure")
    m.mat("bronze", "#ae8c60", metallic=0.82, roughness=0.32, kind="metal")
    m.mat("bronze_hi", "#d6b382", metallic=0.88, roughness=0.24, kind="metal")
    m.mat("bronze_dark", "#71593b", metallic=0.72, roughness=0.44, kind="iron")
    m.mat("inner_steel", "#4b4c46", metallic=0.76, roughness=0.42, kind="metal")
    m.mat("inner_dark", "#2d2e29", metallic=0.60, roughness=0.56, kind="iron")

    # 5 interlocking flat-top hollow hexagonal cells meeting seamlessly edge-to-edge (zero overlap)
    r_out = 0.055
    r_bevel = 0.048
    r_lip = 0.039
    r_hole = 0.033
    z_bot = 0.0
    z_mid = 0.037
    z_top = 0.045
    z_cham = 0.033

    d = sqrt(3.0) * r_out
    # 5-cell iconic cluster: center + upper-right, top, lower-right, lower-left
    centers = [
        (0.0, 0.0),
        (0.8660254 * d, 0.5 * d),
        (0.0, d),
        (0.8660254 * d, -0.5 * d),
        (-0.8660254 * d, -0.5 * d),
    ]

    def edge_shared(ci, k):
        """True if edge k (between corner k and k+1) touches another cell in the cluster."""
        cx, cy = centers[ci]
        a_mid = tau * (k + 0.5) / 6.0
        nx = cx + d * cos(a_mid)
        ny = cy + d * sin(a_mid)
        for cj, (ox, oy) in enumerate(centers):
            if cj != ci and (ox - nx) ** 2 + (oy - ny) ** 2 < 1e-6:
                return True
        return False

    def corner_shared(ci, v):
        """True if vertex v belongs to at least one shared interior edge."""
        return edge_shared(ci, v) or edge_shared(ci, (v - 1) % 6)

    for ci, (cx, cy) in enumerate(centers):
        c_ang = [tau * i / 6.0 for i in range(6)]
        p_out_b = [(cx + r_out * cos(a), cy + r_out * sin(a), z_bot) for a in c_ang]
        p_out_m = [(cx + r_out * cos(a), cy + r_out * sin(a), z_mid) for a in c_ang]
        p_top_o = [
            (
                cx + (r_out if corner_shared(ci, i) else r_bevel) * cos(a),
                cy + (r_out if corner_shared(ci, i) else r_bevel) * sin(a),
                z_top,
            )
            for i, a in enumerate(c_ang)
        ]
        p_lip = [(cx + r_lip * cos(a), cy + r_lip * sin(a), z_top) for a in c_ang]
        p_hole_c = [(cx + r_hole * cos(a), cy + r_hole * sin(a), z_cham) for a in c_ang]
        p_hole_b = [(cx + r_hole * cos(a), cy + r_hole * sin(a), z_bot) for a in c_ang]

        for k in range(6):
            q = (k + 1) % 6
            # Skip outer wall & outer chamfer on interior shared seams (zero Z-fighting!)
            if not edge_shared(ci, k):
                m.face("bronze_dark", [p_out_b[k], p_out_b[q], p_out_m[q], p_out_m[k]])
                m.face("bronze_hi", [p_out_m[k], p_out_m[q], p_top_o[q], p_top_o[k]])
            # Top bronze deck ring
            m.face("bronze", [p_top_o[k], p_top_o[q], p_lip[q], p_lip[k]], normals=[Z] * 4)
            # Inner bevelled dark-grey/steel rim accent
            m.face("inner_steel", [p_lip[k], p_lip[q], p_hole_c[q], p_hole_c[k]])
            # Inner hole vertical wall
            m.face("inner_dark", [p_hole_b[q], p_hole_b[k], p_hole_c[k], p_hole_c[q]])
            # Bottom face ring
            m.face("bronze_dark", [p_hole_b[k], p_hole_b[q], p_out_b[q], p_out_b[k]], normals=[(0.0, 0.0, -1.0)] * 4)

    return m


BUILDERS = {
    "battery": build_battery,
    "electric-engine-unit": build_electric_engine_unit,
    "explosives": build_explosives,
    "flying-robot-frame": build_flying_robot_frame,
    "low-density-structure": build_low_density_structure,
}


def main():
    names = sys.argv[1:] or list(BUILDERS.keys())
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for name in names:
        model = BUILDERS[name]()
        out = OUT_DIR / f"{name}.glb"
        st = model.save(out)
        sx, sz, h = st["size"]
        print(
            f"{name:26s} tris={st['tris']:3d}  swatches={st['swatches']:2d}  "
            f"size={sx:.3f}x{sz:.3f}x{h:.3f}  y_min={st['y_min']:.4f}  "
            f"centre=({st['centre'][0]:.4f},{st['centre'][1]:.4f})  -> {out}"
        )


if __name__ == "__main__":
    main()
