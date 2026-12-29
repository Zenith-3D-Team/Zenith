"""Wave 5 Foundry PBR 3D items: electric poles, pipes, pumps, tank, pumpjack (10 items).

Exports Factorio 2.1 miniatures into `model-packs/foundry/items/<name>.glb`:
  1. small-electric-pole
  2. medium-electric-pole
  3. big-electric-pole
  4. substation
  5. pipe
  6. pipe-to-ground
  7. pump
  8. offshore-pump
  9. storage-tank
  10. pumpjack

Authoring coordinates are Z-up (+X east, +Y north, +Z up) with every item's
front facing -Y (Godot +Z, toward the preview camera, matching items_modules.py).
item_forge.py maps Z-up -> Godot Y-up (+X east, +Y up, -Z north), grounds y_min=0,
and centres XZ.
"""
from __future__ import annotations

from math import cos, pi, sin, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import (  # noqa: E402
    ItemModel,
    O,
    X,
    Y,
    Z,
    add,
    basis,
    cross,
    dot,
    length,
    mul,
    rotate,
    sub,
    unit,
)

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Closed watertight geometry helpers (outward CCW winding)
# ---------------------------------------------------------------------------

def _tri_strut(target, mat: str, a, b, w: float, h: float | None = None, up=Z) -> None:
    """Closed triangular-section strut from `a` to `b` (8 tris, saves 33% over beam)."""
    axis = sub(b, a)
    ln = length(axis)
    if ln < 1e-9:
        return
    d = mul(axis, 1.0 / ln)
    u, v = basis(d, up)
    hw = w * 0.5
    hh = (w if h is None else h) * 0.5
    # Equilateral-ish triangle in (u, v) oriented CCW around +d
    offs = (
        add(mul(u, -hw), mul(v, -hh * 0.7)),
        add(mul(u, hw), mul(v, -hh * 0.7)),
        mul(v, hh * 1.15),
    )
    r0 = [add(a, o) for o in offs]
    r1 = [add(b, o) for o in offs]
    for i in range(3):
        j = (i + 1) % 3
        target.face(mat, [r0[i], r0[j], r1[j], r1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    target.face(mat, r0[::-1], normals=[mul(d, -1.0)] * 3)
    target.face(mat, r1, normals=[d] * 3)


def _swept_tube(
    target,
    mat: str,
    pts,
    r: float,
    n: int = 8,
    radii=None,
    caps: bool = True,
    smooth: bool = True,
) -> None:
    """Closed parallel-transported swept circular tube along polyline `pts`."""
    m = len(pts)
    if m < 2:
        return
    tans = []
    for i in range(m):
        if i == 0:
            tans.append(unit(sub(pts[1], pts[0])))
        elif i == m - 1:
            tans.append(unit(sub(pts[-1], pts[-2])))
        else:
            t0 = unit(sub(pts[i], pts[i - 1]))
            t1 = unit(sub(pts[i + 1], pts[i]))
            s = add(t0, t1)
            tans.append(unit(s) if length(s) > 1e-6 else t1)

    u, v = basis(tans[0])
    rings = []
    nrm_rings = []
    for i in range(m):
        ti = tans[i]
        if i > 0:
            # Parallel-transport u orthogonal to current tangent ti
            proj = sub(u, mul(ti, dot(u, ti)))
            if length(proj) < 1e-6:
                u, v = basis(ti)
            else:
                u = unit(proj)
                v = unit(cross(ti, u))
        ri = radii[i] if radii is not None else r
        ring_p, ring_n = [], []
        for s in range(n):
            th = tau * s / n
            d = add(mul(u, cos(th)), mul(v, sin(th)))
            ring_p.append(add(pts[i], mul(d, ri)))
            ring_n.append(unit(d))
        rings.append(ring_p)
        nrm_rings.append(ring_n)

    for i in range(m - 1):
        lo, hi = rings[i], rings[i + 1]
        n0, n1 = nrm_rings[i], nrm_rings[i + 1]
        v0, v1 = i / (m - 1), (i + 1) / (m - 1)
        for s in range(n):
            s2 = (s + 1) % n
            u0, u1 = s / n, (s + 1) / n
            nrms = [n0[s], n0[s2], n1[s2], n1[s]] if smooth else None
            target.face(
                mat,
                [lo[s], lo[s2], hi[s2], hi[s]],
                uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)),
                normals=nrms,
            )

    if caps:
        target.face(mat, rings[0][::-1], normals=[mul(tans[0], -1.0)] * n)
        target.face(mat, rings[-1], normals=[tans[-1]] * n)


def _stud(target, mat: str, center, axis, r: float, h: float, n: int = 4) -> None:
    """Short closed rivet/bolt stud extruded from `center` along `axis` (no bottom face)."""
    d = unit(axis)
    u, v = basis(d)
    b = [add(center, mul(add(mul(u, cos(tau * i / n)), mul(v, sin(tau * i / n))), r)) for i in range(n)]
    t = [add(p, mul(d, h)) for p in b]
    for i in range(n):
        j = (i + 1) % n
        target.face(mat, [b[i], b[j], t[j], t[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    target.face(mat, t, normals=[d] * n)


def _cog_disc(target, mat: str, center, r_out: float, r_root: float, thick: float, teeth: int = 6, rot=O) -> None:
    """Compact solid toothed gear wheel (2 pts per tooth for low tri count)."""
    hz = thick * 0.5
    pts_2d = []
    for i in range(teeth * 2):
        ang = tau * i / (teeth * 2)
        rr = r_out if (i % 2 == 0) else r_root
        pts_2d.append((rr * cos(ang), rr * sin(ang)))
    n = len(pts_2d)
    lo = [add(center, rotate((x, y, -hz), rot)) for x, y in pts_2d]
    hi = [add(center, rotate((x, y, hz), rot)) for x, y in pts_2d]
    wn = unit(rotate(Z, rot))
    for i in range(n):
        j = (i + 1) % n
        target.face(mat, [lo[i], lo[j], hi[j], hi[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    # Fan triangulation from center keeps non-convex silhouette exact and clean
    c_hi = add(center, rotate((0.0, 0.0, hz), rot))
    c_lo = add(center, rotate((0.0, 0.0, -hz), rot))
    for i in range(n):
        j = (i + 1) % n
        target.face(mat, [c_hi, hi[i], hi[j]], normals=[wn] * 3)
        target.face(mat, [c_lo, lo[j], lo[i]], normals=[mul(wn, -1.0)] * 3)


def _side_extrude(target, mat: str, pts_xz, y0: float, y1: float) -> None:
    """Extrude a 2D (x, z) polygon along +Y from `y0` to `y1` with outward CCW winding."""
    n = len(pts_xz)
    if n < 3:
        return
    # Compute signed area in (x, z): CCW in (x, z) has normal pointing along -Y
    area2 = 0.0
    for i in range(n):
        x0, z0 = pts_xz[i]
        x1, z1 = pts_xz[(i + 1) % n]
        area2 += x0 * z1 - x1 * z0
    if area2 < 0.0:
        pts_xz = list(reversed(pts_xz))
    front = [(x, y0, z) for x, z in pts_xz]
    back = [(x, y1, z) for x, z in pts_xz]
    # Note: cross((x,0,z) CCW) = (0, -1, 0) = -Y!
    target.face(mat, front, normals=[mul(Y, -1.0)] * n)
    target.face(mat, back[::-1], normals=[Y] * n)
    for i in range(n):
        j = (i + 1) % n
        target.face(mat, [front[i], back[i], back[j], front[j]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _add_insulator(m: ItemModel, stem_mat: str, ceramic_mat: str, base_pt, stem_h: float = 0.010, bulb_r: float = 0.011) -> None:
    """Tiny metal stem + smooth white ceramic ball insulator perched along +Z."""
    top_stem = (base_pt[0], base_pt[1], base_pt[2] + stem_h)
    m.cyl(stem_mat, base_pt, top_stem, bulb_r * 0.42, n=6, caps=False)
    m.sphere(ceramic_mat, (base_pt[0], base_pt[1], top_stem[2] + bulb_r * 0.72), bulb_r, segs=6, rings=3)


# ---------------------------------------------------------------------------
# 1. small-electric-pole
# ---------------------------------------------------------------------------

def small_electric_pole() -> ItemModel:
    m = ItemModel("small-electric-pole")
    wood = m.mat("wood", "#d08a1e", metallic=0.0, roughness=0.80, kind="wood")
    wood_dk = m.mat("wood_dk", "#70431a", metallic=0.0, roughness=0.86, kind="wood")
    steel = m.mat("steel", "#b4c4d0", metallic=0.80, roughness=0.40, kind="metal")
    steel_dk = m.mat("steel_dk", "#7488a0", metallic=0.78, roughness=0.50, kind="metal")
    bolt = m.mat("bolt", "#a4aeb8", metallic=0.88, roughness=0.32, kind="metal")
    ceramic = m.mat("ceramic", "#f0f2f4", metallic=0.0, roughness=0.20, kind="glass")

    px = -0.036
    # Grey-blue steel ground clamp base + diagonal side anchor strut
    m.cyl(steel_dk, (px, 0.0, 0.0), (px, 0.0, 0.012), 0.025, n=8)
    m.cyl(steel, (px, 0.0, 0.012), (px, 0.0, 0.044), 0.020, r2=0.019, n=8, caps=False)
    m.cyl(bolt, (px, 0.0, 0.042), (px, 0.0, 0.052), 0.023, n=8)
    _tri_strut(m, steel, (px + 0.012, 0.0, 0.042), (px + 0.058, 0.0, 0.008), 0.010, 0.010)
    m.cyl(steel_dk, (px + 0.058, 0.0, 0.0), (px + 0.058, 0.0, 0.012), 0.013, n=6)
    m.cyl(bolt, (px + 0.058, 0.0, 0.012), (px + 0.058, 0.0, 0.021), 0.006, n=6)

    # Dark weathered base transition + slim tall wooden pole shaft
    m.cyl(wood_dk, (px, 0.0, 0.050), (px, 0.0, 0.074), 0.0145, r2=0.014, n=8, caps=False)
    m.cyl(wood, (px, 0.0, 0.074), (px, 0.0, 0.236), 0.017, r2=0.015, n=8, caps=True)

    # Upper steel collar + single-side cross-arm extending +X
    m.cyl(steel, (px, 0.0, 0.232), (px, 0.0, 0.248), 0.016, n=8)
    m.beam(steel, (px - 0.016, 0.0, 0.252), (px + 0.104, 0.0, 0.252), 0.012, 0.010)
    _tri_strut(m, steel_dk, (px + 0.004, 0.0, 0.236), (px + 0.068, 0.0, 0.249), 0.008, 0.007)
    _tri_strut(m, steel, (px + 0.100, 0.0, 0.252), (px + 0.108, 0.0, 0.264), 0.009, 0.009)

    # 3 tiny white ceramic insulators along top of cross-arm
    _add_insulator(m, steel_dk, ceramic, (px - 0.002, 0.0, 0.256), stem_h=0.009, bulb_r=0.0105)
    _add_insulator(m, steel_dk, ceramic, (px + 0.052, 0.0, 0.256), stem_h=0.010, bulb_r=0.0105)
    _add_insulator(m, steel_dk, ceramic, (px + 0.106, 0.0, 0.258), stem_h=0.009, bulb_r=0.0105)
    return m


# ---------------------------------------------------------------------------
# 2. medium-electric-pole
# ---------------------------------------------------------------------------

def medium_electric_pole() -> ItemModel:
    m = ItemModel("medium-electric-pole")
    orange = m.mat("orange", "#dc8a20", metallic=0.30, roughness=0.56, kind="painted")
    orange_dk = m.mat("orange_dk", "#a85c18", metallic=0.34, roughness=0.62, kind="iron")
    pale = m.mat("pale", "#c09c80", metallic=0.40, roughness=0.62, kind="iron")
    plate = m.mat("plate", "#f4e6da", metallic=0.05, roughness=0.42, kind="painted")
    brass = m.mat("brass", "#c89c48", metallic=0.70, roughness=0.40, kind="metal")
    ceramic = m.mat("ceramic", "#f0f2f4", metallic=0.0, roughness=0.20, kind="glass")

    h_top = 0.240
    r_bot = 0.048
    r_top = 0.022
    corners = ((-1, -1), (1, -1), (1, 1), (-1, 1))

    def c_pt(i, t):
        sx, sy = corners[i % 4]
        rr = r_bot + (r_top - r_bot) * t
        return (sx * rr, sy * rr, h_top * t)

    for i in range(4):
        _tri_strut(m, pale, c_pt(i, 0.0), c_pt(i, 0.45), 0.014, 0.014)
        _tri_strut(m, orange, c_pt(i, 0.45), c_pt(i, 1.0), 0.013, 0.013)

    tiers = (0.04, 0.25, 0.45, 0.63, 0.80, 0.96)
    for ti in range(len(tiers) - 1):
        t0, t1 = tiers[ti], tiers[ti + 1]
        mat = pale if t0 < 0.4 else orange_dk
        for f in (0, 1, 3):
            if (ti + f) % 2 == 0:
                _tri_strut(m, mat, c_pt(f, t0), c_pt(f + 1, t1), 0.008, 0.008)
            else:
                _tri_strut(m, mat, c_pt(f + 1, t0), c_pt(f, t1), 0.008, 0.008)

    # The pointed orange head ring with the pale box in the middle.
    ring = ((-0.094, 0.0), (-0.040, -0.032), (0.040, -0.032), (0.094, 0.0), (0.040, 0.032), (-0.040, 0.032))
    for i in range(6):
        (x0, y0), (x1, y1) = ring[i], ring[(i + 1) % 6]
        _tri_strut(m, orange, (x0, y0, 0.246), (x1, y1, 0.246), 0.012, 0.012)
    m.bevel_box(plate, (0.0, 0.0, 0.248), (0.070, 0.050, 0.022), bevel=0.005)

    _add_insulator(m, brass, ceramic, (-0.094, 0.0, 0.250), stem_h=0.008, bulb_r=0.0135)
    _add_insulator(m, brass, ceramic, (0.0, 0.030, 0.258), stem_h=0.010, bulb_r=0.0135)
    _add_insulator(m, brass, ceramic, (0.094, 0.0, 0.246), stem_h=0.008, bulb_r=0.0135)
    return m


# ---------------------------------------------------------------------------
# 3. big-electric-pole
# ---------------------------------------------------------------------------

def big_electric_pole() -> ItemModel:
    m = ItemModel("big-electric-pole")
    steel = m.mat("steel", "#7e92a6", metallic=0.78, roughness=0.38, kind="metal")
    steel_lt = m.mat("steel_lt", "#9eb2c4", metallic=0.82, roughness=0.32, kind="metal")
    steel_dk = m.mat("steel_dk", "#485664", metallic=0.76, roughness=0.48, kind="metal")
    rust = m.mat("rust", "#8c5a38", metallic=0.44, roughness=0.72, kind="iron")
    ceramic = m.mat("ceramic", "#f0f3f6", metallic=0.0, roughness=0.20, kind="glass")

    h_body = 0.194
    bx0, by0 = 0.062, 0.046
    bx1, by1 = 0.030, 0.025
    corners = ((-1, -1), (1, -1), (1, 1), (-1, 1))

    def c_pt(i, t):
        sx, sy = corners[i % 4]
        return (sx * (bx0 + (bx1 - bx0) * t), sy * (by0 + (by1 - by0) * t), h_body * t)

    # 4 sturdy tapered legs + rusted base pads
    for i in range(4):
        bp = c_pt(i, 0.0)
        _tri_strut(m, steel, bp, c_pt(i, 1.0), 0.016, 0.016)
        _stud(m, rust, (bp[0], bp[1], 0.0), Z, 0.014, 0.014, n=4)

    # Lattice X-bracing on front & back faces (3 tiers)
    tiers = (0.04, 0.36, 0.68, 0.96)
    for ti in range(len(tiers) - 1):
        t0, t1 = tiers[ti], tiers[ti + 1]
        for f in (0, 2):  # front (-Y) and back (+Y)
            _tri_strut(m, steel_dk, c_pt(f, t0), c_pt(f + 1, t1), 0.009, 0.009)
            _tri_strut(m, steel, c_pt(f + 1, t0), c_pt(f, t1), 0.009, 0.009)
        for f in (1, 3):  # left/right alternating diagonals
            if ti % 2 == 0:
                _tri_strut(m, steel_dk, c_pt(f, t0), c_pt(f + 1, t1), 0.0085, 0.0085)
            else:
                _tri_strut(m, steel_dk, c_pt(f + 1, t0), c_pt(f, t1), 0.0085, 0.0085)

    # Wide twin steel cross-arms (front and back) + tie bars + diagonal knee braces
    arm_x = 0.106
    for sy in (-1.0, 1.0):
        ay = sy * by1
        m.beam(steel_lt, (-arm_x, ay, 0.194), (arm_x, ay, 0.194), 0.014, 0.013)
        _tri_strut(m, steel, (-0.036, ay, 0.148), (-arm_x + 0.006, ay, 0.191), 0.009, 0.009)
        _tri_strut(m, steel, (0.036, ay, 0.148), (arm_x - 0.006, ay, 0.191), 0.009, 0.009)
    # Cross tie bars at outer tips
    for sx in (-1.0, 1.0):
        _tri_strut(m, steel_dk, (sx * arm_x, -by1, 0.194), (sx * arm_x, by1, 0.194), 0.011, 0.011)
        _tri_strut(m, steel_lt, (sx * arm_x, 0.0, 0.194), (sx * arm_x, 0.0, 0.214), 0.010, 0.010)

    # Upper central gantry arch
    for sx in (-1.0, 1.0):
        _tri_strut(m, steel_lt, (sx * 0.024, -0.016, 0.198), (sx * 0.024, -0.016, 0.248), 0.010, 0.010)
        _tri_strut(m, steel, (sx * 0.024, 0.016, 0.198), (sx * 0.024, 0.016, 0.248), 0.010, 0.010)
    m.beam(steel_lt, (-0.028, 0.0, 0.248), (0.028, 0.0, 0.248), 0.016, 0.012)

    # 3 pale ceramic insulators
    _add_insulator(m, steel_dk, ceramic, (-arm_x, 0.0, 0.212), stem_h=0.009, bulb_r=0.012)
    _add_insulator(m, steel_dk, ceramic, (arm_x, 0.0, 0.212), stem_h=0.009, bulb_r=0.012)
    _add_insulator(m, steel_dk, ceramic, (0.0, 0.0, 0.254), stem_h=0.008, bulb_r=0.012)
    return m


# ---------------------------------------------------------------------------
# 4. substation
# ---------------------------------------------------------------------------

def substation() -> ItemModel:
    m = ItemModel("substation")
    blue = m.mat("blue", "#2e6ca2", metallic=0.16, roughness=0.44, kind="painted")
    blue_dk = m.mat("blue_dk", "#1a426a", metallic=0.16, roughness=0.54, kind="painted")
    steel = m.mat("steel", "#d2d6da", metallic=0.82, roughness=0.34, kind="metal")
    steel_dk = m.mat("steel_dk", "#8890a0", metallic=0.76, roughness=0.48, kind="metal")
    dark = m.mat("dark", "#24282e", metallic=0.55, roughness=0.68, kind="iron")
    ceramic = m.mat("ceramic", "#f0f2f5", metallic=0.0, roughness=0.20, kind="glass")
    wire_g = m.mat("wire_g", "#3ca23a", metallic=0.0, roughness=0.52, kind="rubber")
    wire_r = m.mat("wire_r", "#cc4426", metallic=0.0, roughness=0.52, kind="rubber")

    # Plinth base + chunky blue transformer body
    m.bevel_box(steel_dk, (0.0, 0.0, 0.012), (0.128, 0.130, 0.024), bevel=0.005)
    m.bevel_box(blue_dk, (0.0, 0.0, 0.062), (0.112, 0.112, 0.078), bevel=0.010, top_mat=blue)
    m.bevel_box(blue, (0.0, 0.0, 0.106), (0.076, 0.072, 0.020), bevel=0.005)

    # Front recessed dark panel detail
    m.box(dark, (0.0, -0.056, 0.056), (0.060, 0.010, 0.036))

    # Side transformer coolant cylinders + right-side dark junction box
    m.cyl(blue, (-0.060, -0.010, 0.028), (-0.060, -0.010, 0.088), 0.018, n=6, cap_mat=blue_dk)
    m.cyl(blue, (0.060, 0.010, 0.028), (0.060, 0.010, 0.088), 0.018, n=6, cap_mat=blue_dk)
    m.box(dark, (0.052, -0.006, 0.118), (0.034, 0.038, 0.044))

    # Four arched silver steel gantry legs tapering upward
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            p0 = (sx * 0.072, sy * 0.062, 0.000)
            p1 = (sx * 0.034, sy * 0.034, 0.150)
            p2 = (sx * 0.028, sy * 0.022, 0.224)
            _tri_strut(m, steel, p0, p1, 0.013, 0.013)
            _tri_strut(m, steel, p1, p2, 0.012, 0.012)

    # Mid horizontal tie frame
    for sy in (-1.0, 1.0):
        _tri_strut(m, steel, (-0.034, sy * 0.034, 0.150), (0.034, sy * 0.034, 0.150), 0.010, 0.010)
    for sx in (-1.0, 1.0):
        _tri_strut(m, steel_dk, (sx * 0.034, -0.034, 0.150), (sx * 0.034, 0.034, 0.150), 0.010, 0.010)

    # Top flared V-arch & curved overhead wire-arch bar
    _tri_strut(m, steel, (-0.028, 0.0, 0.224), (-0.066, 0.0, 0.258), 0.012, 0.012)
    _tri_strut(m, steel, (0.028, 0.0, 0.224), (0.066, 0.0, 0.258), 0.012, 0.012)
    _tri_strut(m, steel, (-0.030, 0.0, 0.224), (0.030, 0.0, 0.224), 0.011, 0.011)
    _tri_strut(m, steel, (-0.066, 0.0, 0.258), (0.0, 0.0, 0.250), 0.011, 0.011)
    _tri_strut(m, steel, (0.0, 0.0, 0.250), (0.066, 0.0, 0.258), 0.011, 0.011)

    # Colour-coded cable accents hugging inside the gantry
    _tri_strut(m, wire_g, (0.040, -0.052, 0.080), (0.016, -0.028, 0.214), 0.0055, 0.0055)
    _tri_strut(m, wire_r, (0.054, -0.044, 0.080), (0.030, -0.024, 0.214), 0.0055, 0.0055)

    # 3 ceramic insulator knobs on the overhead arch
    _add_insulator(m, steel_dk, ceramic, (-0.066, 0.0, 0.261), stem_h=0.009, bulb_r=0.0115)
    _add_insulator(m, steel_dk, ceramic, (0.0, 0.0, 0.256), stem_h=0.010, bulb_r=0.012)
    _add_insulator(m, steel_dk, ceramic, (0.066, 0.0, 0.261), stem_h=0.009, bulb_r=0.0115)
    return m


# ---------------------------------------------------------------------------
# 5. pipe
# ---------------------------------------------------------------------------

def pipe() -> ItemModel:
    m = ItemModel("pipe")
    steel = m.mat("metal", "#98946c", metallic=0.58, roughness=0.45, kind="metal")
    iron = m.mat("metal_dk", "#6c684a", metallic=0.56, roughness=0.60, kind="iron")
    rust = m.mat("rust", "#8c6038", metallic=0.40, roughness=0.72, kind="iron")
    bolt = m.mat("bolt", "#c2b690", metallic=0.78, roughness=0.38, kind="metal")

    zc = 0.116
    # Main straight horizontal steel barrel along Y (front flange faces -Y)
    m.cyl(steel, (0.0, -0.086, zc), (0.0, 0.086, zc), 0.086, n=12, caps=False)

    # Weathered seam collars hugging inner flange shoulders
    m.cyl(rust, (0.0, -0.088, zc), (0.0, -0.072, zc), 0.092, n=12, caps=False)
    m.cyl(rust, (0.0, 0.072, zc), (0.0, 0.088, zc), 0.092, n=12, caps=False)

    # Bold circular bolted end flanges
    m.cyl(iron, (0.0, -0.108, zc), (0.0, -0.084, zc), 0.116, n=12, cap_mat=steel)
    m.cyl(iron, (0.0, 0.084, zc), (0.0, 0.108, zc), 0.116, n=12, cap_mat=steel)

    # Stepped concentric end cap rings on front (-Y) face
    m.cyl(iron, (0.0, -0.119, zc), (0.0, -0.107, zc), 0.082, n=10)
    m.cyl(steel, (0.0, -0.125, zc), (0.0, -0.118, zc), 0.058, n=8, cap_mat=bolt)
    m.cyl(steel, (0.0, -0.132, zc), (0.0, -0.124, zc), 0.030, n=8, cap_mat=iron)

    # Matching stepped end cap on rear (+Y) face
    m.cyl(steel, (0.0, 0.107, zc), (0.0, 0.120, zc), 0.080, n=10)
    m.cyl(iron, (0.0, 0.119, zc), (0.0, 0.126, zc), 0.048, n=8)

    # Rivet bolts ringing front flange face (8 studs) and rear upper flange (4 studs)
    for i in range(8):
        th = tau * i / 8.0 + 0.2
        bx = 0.098 * cos(th)
        bz = zc + 0.098 * sin(th)
        _stud(m, bolt, (bx, -0.107, bz), (0.0, -1.0, 0.0), 0.0085, 0.009, n=4)
    for i in range(4):
        th = pi * 0.25 + pi * 0.5 * i
        bx = 0.098 * cos(th)
        bz = zc + 0.098 * sin(th)
        _stud(m, bolt, (bx, 0.107, bz), (0.0, 1.0, 0.0), 0.0085, 0.009, n=4)
    return m


# ---------------------------------------------------------------------------
# 6. pipe-to-ground
# ---------------------------------------------------------------------------

def pipe_to_ground() -> ItemModel:
    m = ItemModel("pipe-to-ground")
    bronze = m.mat("bronze", "#9c8a5e", metallic=0.58, roughness=0.44, kind="metal")
    olive_dk = m.mat("olive_dk", "#5a5038", metallic=0.54, roughness=0.60, kind="iron")
    rust = m.mat("rust", "#966034", metallic=0.38, roughness=0.72, kind="iron")
    bolt = m.mat("bolt", "#b6a882", metallic=0.78, roughness=0.38, kind="metal")

    # 90-degree smooth curved elbow sweeping from ground (+Z) to right (+X)
    cx, cz, bend_r = 0.068, 0.020, 0.116
    segs = 6
    pts = []
    for i in range(segs + 1):
        # ang = pi (left/bottom: (-bend_r, 0)) -> pi/2 (top: (0, +bend_r))
        ang = pi - (pi * 0.5) * (i / segs)
        pts.append((cx + bend_r * cos(ang), 0.0, cz + bend_r * sin(ang)))
    pts.append((0.094, 0.0, cz + bend_r))
    _swept_tube(m, bronze, pts, r=0.078, n=10, caps=False, smooth=True)

    # Bottom flat bolted flange resting on ground
    fx = cx - bend_r
    m.cyl(olive_dk, (fx, 0.0, 0.0), (fx, 0.0, 0.022), 0.112, n=12, cap_mat=bronze)

    # Right vertical bold bolted flange plate + stepped cap face
    ez = cz + bend_r
    m.cyl(olive_dk, (0.088, 0.0, ez), (0.112, 0.0, ez), 0.112, n=12, cap_mat=bronze)
    m.cyl(bronze, (0.111, 0.0, ez), (0.123, 0.0, ez), 0.078, n=10)
    m.cyl(rust, (0.074, 0.0, ez), (0.090, 0.0, ez), 0.084, n=10, caps=False)

    # Rivet studs ringing bottom flange (6 visible studs around outer arc)
    for i in range(6):
        th = tau * i / 6.0 + 0.35
        _stud(m, bolt, (fx + 0.096 * cos(th), 0.096 * sin(th), 0.021), Z, 0.0085, 0.009, n=4)
    # Rivet studs ringing right vertical flange (8 studs)
    for i in range(8):
        th = tau * i / 8.0 + 0.2
        _stud(m, bolt, (0.111, 0.096 * cos(th), ez + 0.096 * sin(th)), X, 0.0085, 0.009, n=4)
    return m


# ---------------------------------------------------------------------------
# 7. pump
# ---------------------------------------------------------------------------

def pump() -> ItemModel:
    m = ItemModel("pump")
    copper = m.mat("copper", "#94603c", metallic=0.72, roughness=0.38, kind="metal")
    steel = m.mat("steel", "#8a827a", metallic=0.78, roughness=0.40, kind="metal")
    steel_dk = m.mat("steel_dk", "#565c5e", metallic=0.68, roughness=0.54, kind="iron")
    iron = m.mat("iron", "#3d4240", metallic=0.56, roughness=0.66, kind="iron")
    cog = m.mat("cog", "#626868", metallic=0.70, roughness=0.48, kind="metal")
    brass = m.mat("brass", "#d0b476", metallic=0.80, roughness=0.34, kind="metal")
    flange = m.mat("flange", "#9ea4a2", metallic=0.78, roughness=0.38, kind="metal")

    # Left & right circular steel end flange plates with inner boss caps
    m.cyl(flange, (-0.146, 0.0, 0.072), (-0.126, 0.0, 0.072), 0.068, n=8, cap_mat=steel_dk)
    _stud(m, flange, (-0.145, 0.0, 0.072), (-1.0, 0.0, 0.0), 0.044, 0.007, n=6)
    m.cyl(flange, (0.126, 0.0, 0.072), (0.146, 0.0, 0.072), 0.068, n=8, cap_mat=steel_dk)
    _stud(m, flange, (0.145, 0.0, 0.072), (1.0, 0.0, 0.0), 0.044, 0.007, n=6)

    # Rounded left inlet housing + dark iron lower pump skid base
    m.cyl(steel_dk, (-0.128, 0.0, 0.072), (-0.066, 0.0, 0.072), 0.058, n=8, caps=False)
    m.bevel_box(iron, (0.014, 0.0, 0.036), (0.200, 0.118, 0.064), bevel=0.008)

    # Small side toothed gear wheel + smaller hub wheel on front lower side
    _cog_disc(m, cog, (-0.016, -0.066, 0.044), r_out=0.040, r_root=0.030, thick=0.018, teeth=6, rot=(pi * 0.5, 0.0, 0.0))
    m.cyl(flange, (-0.016, -0.077, 0.044), (-0.016, -0.055, 0.044), 0.014, n=6)
    m.cyl(steel_dk, (0.058, -0.064, 0.046), (0.058, -0.048, 0.046), 0.028, n=6)

    # Twin ribbed grey central pump cylinder barrels with dark rotor bands & brass piston accents
    for sy in (-1.0, 1.0):
        yy = sy * 0.034
        m.cyl(steel, (-0.028, yy, 0.118), (0.070, yy, 0.098), 0.034, n=6)
        m.cyl(iron, (0.006, yy, 0.111), (0.038, yy, 0.105), 0.0365, n=6, caps=False)
        m.box(brass, (0.022, yy + sy * 0.024, 0.108), (0.020, 0.016, 0.022))

    # Twin arched copper-bronze transfer pipes wrapping over left & returning down right
    for sy in (-1.0, 1.0):
        yy = sy * 0.034
        left_arch = [
            (-0.106, yy, 0.088),
            (-0.094, yy, 0.138),
            (-0.060, yy, 0.152),
            (-0.024, yy, 0.122),
        ]
        _swept_tube(m, copper, left_arch, r=0.024, n=6, caps=True, smooth=True)
        right_elbow = [
            (0.064, yy, 0.098),
            (0.098, yy, 0.102),
            (0.114, yy, 0.076),
        ]
        _swept_tube(m, copper, right_elbow, r=0.022, n=6, caps=True, smooth=True)
    return m


# ---------------------------------------------------------------------------
# 8. offshore-pump
# ---------------------------------------------------------------------------

def offshore_pump() -> ItemModel:
    m = ItemModel("offshore-pump")
    yellow = m.mat("yellow", "#d8a624", metallic=0.08, roughness=0.44, kind="painted")
    yellow_dk = m.mat("yellow_dk", "#9c741a", metallic=0.08, roughness=0.56, kind="painted")
    water = m.mat("water", "#2a8eb8", metallic=0.0, roughness=0.18, kind="glass", glow=(0.04, 0.14, 0.22))
    copper = m.mat("copper", "#8c5c42", metallic=0.68, roughness=0.40, kind="metal")
    steel = m.mat("steel", "#827870", metallic=0.76, roughness=0.42, kind="metal")
    steel_dk = m.mat("steel_dk", "#484e52", metallic=0.64, roughness=0.58, kind="iron")
    brass = m.mat("brass", "#d0ae64", metallic=0.80, roughness=0.34, kind="metal")
    iron = m.mat("iron", "#323638", metallic=0.56, roughness=0.68, kind="iron")

    ix = -0.068
    # Lower cyan water intake base grate + dark steel strap band
    m.cyl(water, (ix, 0.0, 0.0), (ix, 0.0, 0.070), 0.066, n=10)
    m.cyl(steel_dk, (ix, 0.0, 0.020), (ix, 0.0, 0.032), 0.070, n=10, caps=False)

    # Bright safety-yellow upper collar housing + top lip rim (yellow_dk recessed collar top)
    m.cyl(yellow, (ix, 0.0, 0.068), (ix, 0.0, 0.146), 0.074, n=10, cap_mat=yellow_dk)
    m.cyl(yellow, (ix, 0.0, 0.140), (ix, 0.0, 0.158), 0.080, n=10, cap_mat=yellow_dk)
    m.cyl(iron, (ix, 0.0, 0.155), (ix, 0.0, 0.161), 0.066, n=10)

    # Chunky grounded lower steel skid housing under angled pump barrels + cog wheel
    m.bevel_box(steel_dk, (0.048, -0.008, 0.036), (0.148, 0.104, 0.072), bevel=0.007)
    # Angled side mounting bracket connecting yellow collar directly down to the skid
    m.beam(steel_dk, (ix + 0.048, -0.048, 0.092), (0.018, -0.066, 0.024), 0.026, 0.022)
    m.box(steel, (0.024, -0.068, 0.014), (0.052, 0.036, 0.028))

    # Twin curved ribbed copper-brown intake pipes + angled twin grey barrels
    for sy in (-1.0, 1.0):
        yy = sy * 0.034
        arch = [
            (ix, yy, 0.146),
            (ix + 0.012, yy, 0.194),
            (ix + 0.056, yy, 0.198),
            (ix + 0.086, yy, 0.162),
        ]
        _swept_tube(m, copper, arch, r=0.024, n=6, caps=True, smooth=True)
        # Subtle ribbed band collar near arch bend
        m.cyl(steel_dk, (ix + 0.068, yy, 0.184), (ix + 0.084, yy, 0.166), 0.028, n=6, caps=False)
        # Angled steel barrel housing + brass piston accent
        m.cyl(steel, (ix + 0.082, yy, 0.164), (ix + 0.180, yy, 0.094), 0.031, n=6)
        m.cyl(brass, (ix + 0.122, yy + sy * 0.016, 0.134), (ix + 0.146, yy + sy * 0.016, 0.117), 0.016, n=6, caps=False)

    # Compact side cog wheel solidly mounted against front skid housing
    _cog_disc(m, steel, (0.034, -0.062, 0.072), r_out=0.032, r_root=0.024, thick=0.016, teeth=6, rot=(pi * 0.5, 0.0, 0.0))

    # Rear-right outlet stub & flange
    m.cyl(steel_dk, (0.104, 0.0, 0.076), (0.144, 0.0, 0.066), 0.044, n=8)
    return m


# ---------------------------------------------------------------------------
# 9. storage-tank
# ---------------------------------------------------------------------------

def storage_tank() -> ItemModel:
    m = ItemModel("storage-tank")
    tan = m.mat("tan", "#a89e82", metallic=0.22, roughness=0.56, kind="painted")
    tan_dk = m.mat("tan_dk", "#6c6450", metallic=0.25, roughness=0.68, kind="iron")
    rust = m.mat("rust", "#8c6036", metallic=0.35, roughness=0.74, kind="iron")
    bolt = m.mat("bolt", "#c2b898", metallic=0.72, roughness=0.40, kind="metal")
    dark = m.mat("dark", "#282a24", metallic=0.52, roughness=0.72, kind="iron")
    steel = m.mat("steel", "#888a7e", metallic=0.66, roughness=0.46, kind="metal")

    # Wide cylindrical tank body + bold dark plinth skirt
    m.cyl(tan_dk, (0.0, 0.0, 0.0), (0.0, 0.0, 0.022), 0.120, n=12, caps=False)
    m.cyl(tan, (0.0, 0.0, 0.0), (0.0, 0.0, 0.136), 0.114, n=12, caps=True, cap_mat=tan_dk)

    # Bold upper shoulder rim collar ring
    m.cyl(rust, (0.0, 0.0, 0.126), (0.0, 0.0, 0.148), 0.126, n=12, cap_mat=tan)

    # Smooth shallow weathered tan domed roof
    m.dome(tan, (0.0, 0.0, 0.146), rx=0.110, ry=0.110, rz=0.044, segs=12, rings=2, bottom=False)

    # Bolted center top hatch lid + raised dome knob
    m.cyl(tan_dk, (0.0, 0.0, 0.182), (0.0, 0.0, 0.198), 0.044, n=10, cap_mat=tan)
    m.cyl(tan, (0.0, 0.0, 0.198), (0.0, 0.0, 0.216), 0.024, r2=0.020, n=8)

    # Seam rivets around upper rim collar (8 studs)
    for i in range(8):
        th = tau * i / 8.0 + 0.2
        _stud(m, bolt, (0.117 * cos(th), 0.117 * sin(th), 0.148), Z, 0.008, 0.008, n=4)

    # Small dark square sight/control valve box on front lower wall
    m.box(steel, (0.036, -0.109, 0.068), (0.048, 0.022, 0.048))
    m.box(dark, (0.036, -0.119, 0.068), (0.030, 0.008, 0.028))

    # Front-left and rear-right corner flanged pipe stubs with bold stepped caps
    for sx, sy in ((-1.0, -1.0), (1.0, 1.0)):
        d = unit((sx, sy, 0.0))
        a = mul(d, 0.096)
        b = mul(d, 0.148)
        f0 = mul(d, 0.134)
        f1 = mul(d, 0.156)
        m.cyl(tan_dk, (a[0], a[1], 0.064), (b[0], b[1], 0.064), 0.036, n=8, caps=False)
        m.cyl(rust, (f0[0], f0[1], 0.064), (f1[0], f1[1], 0.064), 0.052, n=8, cap_mat=tan_dk)
        _stud(m, tan, (f1[0], f1[1], 0.064), d, 0.028, 0.010, n=6)
    return m


# ---------------------------------------------------------------------------
# 10. pumpjack
def _reshaped(m: ItemModel, wide: float, tall: float) -> ItemModel:
    """Scale the finished model's width and height (the file's y is up)."""
    for verts, _ in m._groups.values():
        verts[:] = [((x * wide, y * tall, z * wide), n, uv) for (x, y, z), n, uv in verts]
    return m


# ---------------------------------------------------------------------------

def pumpjack() -> ItemModel:
    m = ItemModel("pumpjack")
    lime = m.mat("lime", "#8ac240", metallic=0.12, roughness=0.40, kind="painted")
    green = m.mat("green", "#648248", metallic=0.20, roughness=0.52, kind="painted")
    green_dk = m.mat("green_dk", "#3e502e", metallic=0.35, roughness=0.66, kind="iron")
    rust = m.mat("rust", "#8c6230", metallic=0.38, roughness=0.72, kind="iron")
    steel = m.mat("steel", "#b4bec6", metallic=0.88, roughness=0.28, kind="metal")
    pipe_lt = m.mat("pipe_lt", "#a4aca2", metallic=0.66, roughness=0.42, kind="metal")
    dark = m.mat("dark", "#282e24", metallic=0.55, roughness=0.70, kind="iron")

    ax = 0.036
    # Compact base skid under A-frame
    m.box(green_dk, (ax, 0.0, 0.010), (0.176, 0.118, 0.020))

    # 4 sturdy angled A-frame tower legs + mid cross-braces
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            m.beam(green, (ax + sx * 0.072, sy * 0.044, 0.018), (ax + sx * 0.006, sy * 0.032, 0.172), 0.017, 0.016)
    for sy in (-1.0, 1.0):
        _tri_strut(m, green_dk, (ax - 0.042, sy * 0.039, 0.088), (ax + 0.042, sy * 0.039, 0.088), 0.011, 0.011)

    # Central pivot saddle + steel axle pin
    m.box(green_dk, (ax, 0.0, 0.172), (0.056, 0.082, 0.028))
    m.cyl(steel, (ax, -0.050, 0.178), (ax, 0.050, 0.178), 0.013, n=6)

    # Pivoting walking beam tilted up toward wellhead (-X) and down toward crank (+X)
    m.bevel_box(green, (0.022, 0.0, 0.188), (0.214, 0.034, 0.030), bevel=0.004, rot=(0.0, 0.36, 0.0), top_mat=lime)

    # Iconic chunky curved lime-green horsehead counterweight at front (-X) tip
    hh_xz = [
        (-0.076, 0.200),
        (-0.054, 0.246),
        (-0.096, 0.268),
        (-0.132, 0.232),
        (-0.138, 0.180),
        (-0.106, 0.170),
    ]
    _side_extrude(m, lime, hh_xz, -0.034, -0.014)
    _side_extrude(m, lime, hh_xz, 0.014, 0.034)
    m.box(green_dk, (-0.096, 0.0, 0.214), (0.048, 0.030, 0.044))
    # Subtle rust pivot bolt dots on front cheek
    _stud(m, rust, (-0.090, -0.033, 0.240), (0.0, -1.0, 0.0), 0.009, 0.006, n=4)
    _stud(m, rust, (-0.114, -0.033, 0.194), (0.0, -1.0, 0.0), 0.009, 0.006, n=4)

    # Vertical polished steel drill rod dropping into green wellhead + small pipe loop
    wx = -0.118
    m.cyl(steel, (wx, 0.0, 0.042), (wx, 0.0, 0.182), 0.0085, n=6)
    m.cyl(green, (wx, 0.0, 0.0), (wx, 0.0, 0.046), 0.025, n=6)
    loop_pts = [
        (wx + 0.016, 0.0, 0.026),
        (wx + 0.054, 0.0, 0.052),
        (wx + 0.038, 0.0, 0.086),
        (wx + 0.010, 0.0, 0.072),
    ]
    _swept_tube(m, pipe_lt, loop_pts, r=0.011, n=6, caps=True, smooth=True)
    m.cyl(green_dk, (wx + 0.026, 0.0, 0.084), (wx + 0.026, 0.0, 0.106), 0.009, n=6)

    # Rear counterweight, pitman arm & crank motor drum
    m.beam(green_dk, (0.120, 0.0, 0.148), (0.112, 0.0, 0.048), 0.014, 0.014)
    m.box(dark, (0.104, -0.032, 0.056), (0.068, 0.022, 0.038))
    m.box(dark, (0.104, 0.032, 0.056), (0.068, 0.022, 0.038))
    m.cyl(green_dk, (0.092, -0.024, 0.040), (0.092, 0.024, 0.040), 0.032, n=8)
    return m


BUILDERS = {
    "small-electric-pole": small_electric_pole,
    "medium-electric-pole": medium_electric_pole,
    "big-electric-pole": lambda: _reshaped(big_electric_pole(), 0.74, 1.05),
    "substation": substation,
    "pipe": pipe,
    "pipe-to-ground": pipe_to_ground,
    "pump": pump,
    "offshore-pump": offshore_pump,
    "storage-tank": storage_tank,
    "pumpjack": pumpjack,
}


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        model = fn()
        out_path = OUT_DIR / f"{name}.glb"
        st = model.save(out_path, strict_size=True)
        sx, sz, h = st["size"]
        kb = out_path.stat().st_size / 1024.0
        print(
            f"{name:22s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} y_min={st['y_min']:.4f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
