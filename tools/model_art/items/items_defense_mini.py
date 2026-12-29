"""Wave 3 Foundry PBR 3D items: miniature turrets & fortifications (5 items).

Exports Factorio 2.1 defense miniatures into `model-packs/foundry/items/<name>.glb`:
  - gun-turret
  - laser-turret
  - flamethrower-turret
  - stone-wall
  - gate

Authoring coordinates are Z-up (+X east, +Y north, +Z up) with every item's
front facing -Y (Godot +Z, toward the preview camera, matching items_modules.py).
item_forge.py maps Z-up -> Godot Y-up (+X east, +Y up, -Z north), grounds y_min=0,
and centres XZ.
"""
from __future__ import annotations

from math import radians, cos, pi, sin, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from items_gleba_produce import _ray_far  # noqa: E402
from item_forge import ItemModel, O, Z, add, cross, dot, mul, rotate, sub, unit  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Small geometry helpers (zero overlapping faces, outward CCW winding)
# ---------------------------------------------------------------------------

def _open_box(target, mat: str, center, size, rot=O, top_mat=None, skip_bottom: bool = False) -> None:
    """Box with optional skipped bottom face to trim buried triangles."""
    hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
    cs = [
        (-hx, -hy, -hz), (hx, -hy, -hz), (hx, hy, -hz), (-hx, hy, -hz),
        (-hx, -hy, hz), (hx, -hy, hz), (hx, hy, hz), (-hx, hy, hz),
    ]
    pts = [add(center, rotate(p, rot)) for p in cs]
    faces = [
        ((4, 5, 6, 7), top_mat or mat),
        ((0, 1, 5, 4), mat),
        ((2, 3, 7, 6), mat),
        ((1, 2, 6, 5), mat),
        ((3, 0, 4, 7), mat),
    ]
    if not skip_bottom:
        faces.append(((3, 2, 1, 0), mat))
    for idxs, m in faces:
        target.face(m, [pts[i] for i in idxs], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _beam_no_caps(target, mat: str, a, b, w: float, h: float, up=Z) -> None:
    """Rectangular bar connecting `a` to `b` without end caps (8 tris vs 12)."""
    axis = sub(b, a)
    ln = dot(axis, axis) ** 0.5
    if ln < 1e-9:
        return
    d = mul(axis, 1.0 / ln)
    if abs(dot(d, up)) > 0.9999:
        up = (0.0, 1.0, 0.0) if abs(d[1]) < 0.99 else (1.0, 0.0, 0.0)
    u = unit(cross(up, d))
    v = cross(d, u)
    hw, hh = w * 0.5, h * 0.5
    r0 = [
        add(a, add(mul(u, -hw), mul(v, -hh))),
        add(a, add(mul(u, hw), mul(v, -hh))),
        add(a, add(mul(u, hw), mul(v, hh))),
        add(a, add(mul(u, -hw), mul(v, hh))),
    ]
    r1 = [
        add(b, add(mul(u, -hw), mul(v, -hh))),
        add(b, add(mul(u, hw), mul(v, -hh))),
        add(b, add(mul(u, hw), mul(v, hh))),
        add(b, add(mul(u, -hw), mul(v, hh))),
    ]
    for i in range(4):
        j = (i + 1) % 4
        target.face(mat, [r0[i], r0[j], r1[j], r1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _frustum_quad_wedge(target, mat: str, p0, p1, w0: float, w1: float, h0: float, h1: float) -> None:
    """Tapered rectangular wedge from `p0` (bottom/outer) to `p1` (top/inner), grounded flat."""
    d = unit(sub((p1[0], p1[1], 0.0), (p0[0], p0[1], 0.0)))
    side = (-d[1], d[0], 0.0)
    hw0, hw1 = w0 * 0.5, w1 * 0.5
    b0 = add(p0, mul(side, -hw0))
    b1 = add(p0, mul(side, hw0))
    b2 = add(p1, mul(side, hw1))
    b3 = add(p1, mul(side, -hw1))
    t0 = (b0[0], b0[1], b0[2] + h0)
    t1 = (b1[0], b1[1], b1[2] + h0)
    t2 = (b2[0], b2[1], b2[2] + h1)
    t3 = (b3[0], b3[1], b3[2] + h1)
    # Check XY winding so top faces +Z and sides point outward.
    if cross(sub(b1, b0), sub(b2, b0))[2] < 0.0:
        b0, b1, b2, b3 = b3, b2, b1, b0
        t0, t1, t2, t3 = t3, t2, t1, t0
    bot = [b0, b1, b2, b3]
    top = [t0, t1, t2, t3]
    target.face(mat, top, uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    target.face(mat, bot[::-1], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    for i in range(4):
        j = (i + 1) % 4
        target.face(mat, [bot[i], bot[j], top[j], top[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _clip_halfplane(poly, a: float, b: float, c: float):
    """Sutherland-Hodgman clip of 2D (x, z) polygon to `a*x + b*z >= c`."""
    if not poly:
        return []
    out = []
    n = len(poly)
    for i in range(n):
        p0 = poly[i - 1]
        p1 = poly[i]
        d0 = a * p0[0] + b * p0[1] - c
        d1 = a * p1[0] + b * p1[1] - c
        in0 = d0 >= -1e-9
        in1 = d1 >= -1e-9
        if in1:
            if not in0:
                t = d0 / (d0 - d1)
                out.append((p0[0] + t * (p1[0] - p0[0]), p0[1] + t * (p1[1] - p0[1])))
            out.append(p1)
        elif in0:
            t = d0 / (d0 - d1)
            out.append((p0[0] + t * (p1[0] - p0[0]), p0[1] + t * (p1[1] - p0[1])))
    return out


def _clean_poly_2d(poly, eps: float = 1e-6):
    """Remove duplicate consecutive vertices from a clipped 2D polygon."""
    res = []
    for p in poly:
        if not res or abs(p[0] - res[-1][0]) > eps or abs(p[1] - res[-1][1]) > eps:
            res.append(p)
    if len(res) > 1 and abs(res[0][0] - res[-1][0]) <= eps and abs(res[0][1] - res[-1][1]) <= eps:
        res.pop()
    return res


def _hazard_panel_y(
    m: ItemModel,
    mat_a: str,
    mat_b: str,
    x0: float,
    x1: float,
    z0: float,
    z1: float,
    y_val: float,
    face_neg_y: bool,
    stripe_w: float = 0.032,
    phase: float = 0.0,
) -> None:
    """Partition a vertical XZ rectangle at `y_val` into razor-sharp diagonal hazard stripes.

    Uses `x - z = const` so stripes slope bottom-left to top-right when viewed from -Y
    (matching the Factorio gate icon). Zero overlap, zero z-fighting.
    """
    base_rect = [(x0, z0), (x1, z0), (x1, z1), (x0, z1)]
    c_min = x0 - z1
    c_max = x1 - z0
    idx = int((c_min - phase) // stripe_w) - 1
    while True:
        lo = phase + idx * stripe_w
        hi = lo + stripe_w
        if lo > c_max + 1e-6:
            break
        if hi > c_min - 1e-6:
            poly = _clip_halfplane(base_rect, 1.0, -1.0, lo)
            poly = _clip_halfplane(poly, -1.0, 1.0, -hi)
            poly = _clean_poly_2d(poly)
            if len(poly) >= 3:
                # Area in (x, z): >0 means CCW in (x, z) -> normal (0, -1, 0).
                area2 = sum(
                    poly[i][0] * poly[(i + 1) % len(poly)][1] - poly[(i + 1) % len(poly)][0] * poly[i][1]
                    for i in range(len(poly))
                )
                if abs(area2) > 1e-7:
                    if area2 < 0.0:
                        poly.reverse()
                    if not face_neg_y:
                        poly.reverse()
                    nrm = (0.0, -1.0, 0.0) if face_neg_y else (0.0, 1.0, 0.0)
                    pts3 = [(px, y_val, pz) for px, pz in poly]
                    uvs = [((px - x0) / max(1e-6, x1 - x0), (pz - z0) / max(1e-6, z1 - z0)) for px, pz in poly]
                    m.face(mat_a if (idx % 2 == 0) else mat_b, pts3, uv=uvs, normals=[nrm] * len(poly))
        idx += 1


# ---------------------------------------------------------------------------
# 1. gun-turret
# ---------------------------------------------------------------------------

def gun_turret() -> ItemModel:
    m = ItemModel("gun-turret")
    gunmetal_dk = m.mat("gunmetal_dk", "#46423e", metallic=0.80, roughness=0.50, kind="iron")
    gunmetal = m.mat("gunmetal", "#6f675d", metallic=0.82, roughness=0.44, kind="metal")
    bronze_dk = m.mat("bronze_dk", "#634e40", metallic=0.76, roughness=0.50, kind="iron")
    bolt = m.mat("bolt", "#b4aea2", metallic=0.90, roughness=0.32, kind="metal")
    ochre = m.mat("ochre", "#c98c24", metallic=0.04, roughness=0.44, kind="painted")
    ochre_dk = m.mat("ochre_dk", "#986316", metallic=0.04, roughness=0.52, kind="painted")
    brass = m.mat("brass", "#d4a634", metallic=0.88, roughness=0.28, kind="metal")
    recess = m.mat("recess", "#201d1a", metallic=0.35, roughness=0.78, kind="iron")

    # 1. Dark weathered circular base plinth + thin ochre-yellow trim collar + turret deck
    m.cyl(gunmetal_dk, (0.0, 0.015, 0.0), (0.0, 0.015, 0.026), 0.110, n=8, r2=0.104, caps=True)
    m.cyl(ochre, (0.0, 0.015, 0.026), (0.0, 0.015, 0.062), 0.100, n=8, r2=0.094, caps=False)
    m.cyl(gunmetal, (0.0, 0.015, 0.062), (0.0, 0.015, 0.086), 0.098, n=8, r2=0.095, caps=False)
    m.face(
        gunmetal_dk,
        [(0.095 * cos(tau * k / 8.0), 0.015 + 0.095 * sin(tau * k / 8.0), 0.086) for k in range(8)],
        normals=[Z] * 8,
    )

    # 2. Four flared bolted steel feet at diagonals around the circular base
    for i in range(4):
        ang = pi * 0.25 + i * pi * 0.5
        ca, sa = cos(ang), sin(ang)
        p_out = (ca * 0.136, 0.015 + sa * 0.136, 0.0)
        p_in = (ca * 0.082, 0.015 + sa * 0.082, 0.0)
        _frustum_quad_wedge(m, gunmetal, p_out, p_in, 0.042, 0.026, 0.018, 0.072)
        # Foot bolt head (flat hex disc on sloped foot pad)
        bx, by = ca * 0.116, 0.015 + sa * 0.116
        bpts = [(bx + 0.009 * cos(tau * k / 6.0), by + 0.009 * sin(tau * k / 6.0), 0.029) for k in range(6)]
        m.face(bolt, bpts, normals=[Z] * 6)

    # 3. Turret pedestal neck + warm ochre-yellow boxy rotating head
    _open_box(m, gunmetal_dk, (0.0, 0.018, 0.110), (0.092, 0.106, 0.056), skip_bottom=True)
    # Main ochre upper turret shroud (chamfered boxy hood)
    m.bevel_box(ochre_dk, (0.0, 0.018, 0.168), (0.118, 0.128, 0.084), bevel=0.016, top_mat=ochre)
    # Sloped ochre front brow cowl
    _open_box(m, ochre, (0.0, -0.045, 0.166), (0.108, 0.032, 0.058), rot=(-0.38, 0.0, 0.0), skip_bottom=True)

    # Side trunnion pivot plates with bolt cap
    for sx in (-1.0, 1.0):
        _open_box(m, gunmetal, (sx * 0.064, 0.010, 0.148), (0.022, 0.066, 0.058), skip_bottom=True)
        bpts = [
            (sx * 0.076, 0.010 + 0.012 * cos(tau * k / 6.0), 0.156 + 0.012 * sin(tau * k / 6.0))
            for k in range(6)
        ]
        if sx < 0:
            bpts.reverse()
        m.face(bolt, bpts, normals=[(sx, 0.0, 0.0)] * 6)

    # 4. Rear ammo receiver box & top sight plate
    m.bevel_box(bronze_dk, (0.0, 0.088, 0.184), (0.110, 0.064, 0.068), bevel=0.008, top_mat=gunmetal)
    _open_box(m, gunmetal, (0.0, 0.012, 0.214), (0.058, 0.050, 0.016), skip_bottom=True)

    # 5. Dark multi-barrel rotary gun housing pointing forward (-Y)
    bz = 0.150
    # Rear heavy breech barrel collar (front face visible; rear buried in turret head)
    m.cyl(bronze_dk, (0.0, -0.038, bz), (0.0, -0.064, bz), 0.046, n=8, caps=False)
    m.face(
        bronze_dk,
        [(0.046 * cos(tau * k / 8.0), -0.064, bz + 0.046 * sin(tau * k / 8.0)) for k in range(8)],
        normals=[(0.0, -1.0, 0.0)] * 8,
    )
    # Dark inner core cylinder (hidden rear, front cap shows dark recessed interior)
    m.cyl(recess, (0.0, -0.062, bz), (0.0, -0.146, bz), 0.025, n=6, caps=False)
    m.face(
        recess,
        [(0.027 * cos(tau * k / 6.0), -0.146, bz + 0.027 * sin(tau * k / 6.0)) for k in range(6)],
        normals=[(0.0, -1.0, 0.0)] * 6,
    )
    # 6 slim rotary barrels arranged around the axis (4-sided with front cap only = ultra clean!)
    for i in range(6):
        ang = tau * i / 6.0
        ox = cos(ang) * 0.026
        oz = sin(ang) * 0.026
        bmat = bolt if (i % 2 == 0) else gunmetal
        m.cyl(bmat, (ox, -0.060, bz + oz), (ox, -0.154, bz + oz), 0.0098, n=4, caps=False)
        # Front tip ring face with dark bore illusion
        tpts = [(ox + 0.0098 * cos(tau * k / 4.0), -0.154, bz + oz + 0.0098 * sin(tau * k / 4.0)) for k in range(4)]
        m.face(recess, tpts, normals=[(0.0, -1.0, 0.0)] * 4)
    # Front muzzle clamp collar ring (8-seg outer rim + front face)
    m.cyl(bronze_dk, (0.0, -0.130, bz), (0.0, -0.150, bz), 0.044, n=8, caps=False)
    m.face(
        bronze_dk,
        [(0.044 * cos(tau * k / 8.0), -0.150, bz + 0.044 * sin(tau * k / 8.0)) for k in range(8)],
        normals=[(0.0, -1.0, 0.0)] * 8,
    )

    # 6. Curved brass-gold side ammo feed chute looping from right rear receiver into breech
    chute_pts = [
        (0.056, 0.088, 0.190),
        (0.098, 0.072, 0.180),
        (0.118, 0.044, 0.162),
        (0.114, 0.012, 0.146),
        (0.092, -0.010, 0.138),
        (0.058, -0.016, 0.138),
    ]
    for idx_s, (a, b) in enumerate(zip(chute_pts[:-1], chute_pts[1:])):
        _beam_no_caps(m, brass if (idx_s % 2 == 0) else recess, a, b, 0.032, 0.022, up=Z)

    return m


# ---------------------------------------------------------------------------
# 2. laser-turret
# ---------------------------------------------------------------------------

def laser_turret() -> ItemModel:
    m = ItemModel("laser-turret")
    ochre = m.mat("ochre", "#c98c24", metallic=0.04, roughness=0.42, kind="painted")
    ochre_dk = m.mat("ochre_dk", "#8f6a28", metallic=0.06, roughness=0.50, kind="painted")
    steel = m.mat("steel", "#7c7870", metallic=0.80, roughness=0.44, kind="metal")
    steel_dk = m.mat("steel_dk", "#47433e", metallic=0.78, roughness=0.54, kind="iron")
    sleeve = m.mat("sleeve", "#aaa498", metallic=0.86, roughness=0.34, kind="metal")
    recess = m.mat("recess", "#1c1a17", metallic=0.32, roughness=0.78, kind="iron")
    lens_red = m.mat("lens_red", "#ff6430", metallic=0.0, roughness=0.18, kind="emissive", glow=(0.45, 0.16, 0.04))
    lens_hot = m.mat("lens_hot", "#f2c040", metallic=0.0, roughness=0.16, kind="emissive", glow=(0.40, 0.28, 0.04))

    # 1. Boxy ochre-yellow/dark-grey pedestal base with corner bolted feet
    m.bevel_box(ochre_dk, (0.0, 0.005, 0.034), (0.196, 0.196, 0.068), bevel=0.008, top_mat=steel_dk)
    # Recessed dark interior deck panel
    m.face(recess, [(-0.072, -0.068, 0.069), (0.072, -0.068, 0.069), (0.072, 0.078, 0.069), (-0.072, 0.078, 0.069)], normals=[Z] * 4)
    # Front pedestal louver/vent housing block
    _open_box(m, steel, (0.0, -0.102, 0.036), (0.072, 0.028, 0.066), skip_bottom=True)
    m.face(recess, [(-0.024, -0.117, 0.018), (0.024, -0.117, 0.018), (0.024, -0.117, 0.056), (-0.024, -0.117, 0.056)], normals=[(0, -1, 0)] * 4)
    # Raised corner feet lugs + steel rim rails
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            p_out = (sx * 0.116, 0.005 + sy * 0.116, 0.0)
            p_in = (sx * 0.076, 0.005 + sy * 0.076, 0.0)
            _frustum_quad_wedge(m, steel, p_out, p_in, 0.038, 0.030, 0.024, 0.044)
        # Side recessed base vents
        m.face(recess, [
            (sx * 0.099, -0.030, 0.020), (sx * 0.099, 0.040, 0.020),
            (sx * 0.099, 0.040, 0.048), (sx * 0.099, -0.030, 0.048),
        ] if sx > 0 else [
            (sx * 0.099, 0.040, 0.020), (sx * 0.099, -0.030, 0.020),
            (sx * 0.099, -0.030, 0.048), (sx * 0.099, 0.040, 0.048),
        ], normals=[(sx, 0.0, 0.0)] * 4)

    # 2. Twin angled gunmetal neck arms rising from base rear-centre to emitter head
    for sx in (-0.022, 0.022):
        m.beam(steel, (sx, -0.022, 0.062), (sx, 0.052, 0.172), 0.020, 0.022, up=(0.0, 1.0, 0.0))
    # Rear lower yoke bracket on base
    _open_box(m, steel_dk, (0.0, -0.020, 0.078), (0.072, 0.044, 0.026), skip_bottom=True)

    # 3. Boxy elevated laser emitter head (oriented along Y, front emitter at -Y)
    hz = 0.205
    # Rear ochre cooling fin block (slightly chunky like Factorio icon)
    m.bevel_box(ochre_dk, (0.0, 0.064, hz), (0.092, 0.106, 0.078), bevel=0.010, top_mat=ochre)
    # 3 crisp dark vertical cooling vent slots on BOTH sides of rear housing
    for sx in (-1.0, 1.0):
        px = sx * 0.0468
        for vy in (0.036, 0.064, 0.092):
            pts = [
                (px, vy - 0.008, hz - 0.024),
                (px, vy + 0.008, hz - 0.024),
                (px, vy + 0.008, hz + 0.020),
                (px, vy - 0.008, hz + 0.020),
            ]
            if sx < 0:
                pts.reverse()
            m.face(recess, pts, normals=[(sx, 0.0, 0.0)] * 4)
    # Lower mounting saddle beneath rear housing
    _open_box(m, steel_dk, (0.0, 0.048, hz - 0.042), (0.064, 0.064, 0.016))

    # Brushed steel mid barrel sleeve + top capacitor drum
    m.cyl(sleeve, (0.0, 0.014, hz), (0.0, -0.042, hz), 0.034, n=8, caps=False)
    m.cyl(steel, (0.0, -0.014, hz + 0.026), (0.0, -0.014, hz + 0.060), 0.022, n=8, caps=True, cap_mat=sleeve)

    # Front boxy ochre emitter hood
    m.bevel_box(ochre_dk, (0.0, -0.068, hz), (0.088, 0.056, 0.074), bevel=0.012, top_mat=ochre)

    # Dark recessed front bezel plate
    m.cyl(steel_dk, (0.0, -0.094, hz), (0.0, -0.106, hz), 0.030, n=8, caps=True, cap_mat=recess)

    # Bright glowing red/yellow-white front emitter lens (facing -Y)
    m.cyl(lens_red, (0.0, -0.104, hz), (0.0, -0.118, hz), 0.022, n=8, caps=True, cap_mat=lens_hot)
    # Forward projecting glowing focal tip (+Z dome rotated +pi/2 around X -> -Y)
    m.xf((0.0, -0.118, hz), rot=(pi * 0.5, 0.0, 0.0)).dome(
        lens_hot, (0.0, 0.0, 0.0), 0.014, ry=0.014, rz=0.018, segs=6, rings=2, bottom=False
    )
    for sx in (-1.0, 1.0):
        m.beam(steel, (sx * 0.032, -0.090, hz), (sx * 0.014, -0.140, hz), 0.008, 0.010, up=Z)
    # Tiny dark focus ring around prong tips
    m.cyl(steel_dk, (0.0, -0.138, hz), (0.0, -0.148, hz), 0.019, n=6, caps=False)
    m.face(
        lens_red,
        [(0.013 * cos(tau * k / 6.0), -0.148, hz + 0.013 * sin(tau * k / 6.0)) for k in range(6)],
        normals=[(0.0, -1.0, 0.0)] * 6,
    )

    # Small curved power cable from rear pedestal up into back of laser head
    cable_pts = [
        (0.052, 0.088, 0.052),
        (0.078, 0.116, 0.088),
        (0.072, 0.134, 0.150),
        (0.024, 0.120, 0.194),
    ]
    for a, b in zip(cable_pts[:-1], cable_pts[1:]):
        m.cyl(recess, a, b, 0.0065, n=4, caps=False)

    return m


# ---------------------------------------------------------------------------
# 3. flamethrower-turret
# ---------------------------------------------------------------------------

def flamethrower_turret() -> ItemModel:
    """The icon's parts: a thick bronze barrel over a heavy round tank, on a dark base."""
    m = ItemModel("flamethrower-turret")
    base = m.mat("base", "#3a332e", metallic=0.65, roughness=0.60, kind="iron")
    base_hi = m.mat("base_hi", "#665a50", metallic=0.70, roughness=0.50, kind="iron")
    bronze = m.mat("bronze", "#a87c4c", metallic=0.80, roughness=0.38, kind="metal")
    bronze_dk = m.mat("bronze_dk", "#6c4a30", metallic=0.76, roughness=0.50, kind="iron")
    tank = m.mat("tank", "#8a8058", metallic=0.66, roughness=0.42, kind="metal")
    jacket = m.mat("jacket", "#c8b488", metallic=0.70, roughness=0.38, kind="metal")
    recess = m.mat("recess", "#1c1612", metallic=0.30, roughness=0.80, kind="iron")
    flame = m.mat("flame", "#ff9c28", metallic=0.0, roughness=0.18, kind="emissive", glow=(0.85, 0.36, 0.04))
    hot = m.mat("flame_hot", "#ffe07a", metallic=0.0, roughness=0.16, kind="emissive", glow=(0.95, 0.62, 0.14))

    m.bevel_box(base, (0.0, 0.0, 0.020), (0.220, 0.180, 0.040), bevel=0.010, top_mat=base_hi)
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            _open_box(m, base_hi, (sx * 0.112, sy * 0.082, 0.012), (0.040, 0.040, 0.024), skip_bottom=True)
    # Cradle: two cheeks under the breech.
    _open_box(m, base, (-0.012, 0.030, 0.092), (0.074, 0.084, 0.112), skip_bottom=True, top_mat=base_hi)
    # Round tank, front right, with a domed end cap and hub.
    m.cyl(tank, (0.066, 0.040, 0.094), (0.066, -0.080, 0.094), 0.058, n=10, caps=True, cap_mat=bronze_dk)
    m.cyl(bronze_dk, (0.066, -0.040, 0.094), (0.066, -0.058, 0.094), 0.063, n=10, caps=False)
    m.cyl(jacket, (0.066, -0.078, 0.094), (0.066, -0.098, 0.094), 0.036, n=8, caps=True, cap_mat=tank)
    # Thick barrel rising to the upper left.
    a, b, c = (0.090, 0.060, 0.162), (-0.030, 0.008, 0.204), (-0.098, -0.022, 0.228)
    m.cyl(jacket, a, b, 0.047, n=10, caps=True, cap_mat=bronze_dk)
    m.cyl(bronze, b, c, 0.043, n=10, caps=False)
    m.cyl(bronze_dk, b, (-0.044, 0.002, 0.209), 0.052, n=10, caps=False)
    m.cyl(bronze, c, (-0.122, -0.032, 0.236), 0.057, n=10, caps=True, cap_mat=recess)
    m.sphere(flame, (-0.138, -0.039, 0.242), 0.020, ry=0.020, rz=0.026, segs=6, rings=3)
    m.sphere(hot, (-0.140, -0.046, 0.244), 0.012, ry=0.012, rz=0.016, segs=5, rings=2)
    # Feed hose from the tank up to the breech.
    m.cyl(recess, (0.066, -0.020, 0.146), (0.052, 0.030, 0.176), 0.012, n=5, caps=False)
    return m


# ---------------------------------------------------------------------------
# 4. stone-wall
# ---------------------------------------------------------------------------

def stone_wall() -> ItemModel:
    m = ItemModel("stone-wall")
    stone = m.mat("stone", "#605634", metallic=0.0, roughness=0.88, kind="rock")
    stone_lt = m.mat("stone_lt", "#96927e", metallic=0.0, roughness=0.84, kind="concrete")
    stone_dk = m.mat("stone_dk", "#2e2816", metallic=0.0, roughness=0.92, kind="rock")
    rust = m.mat("rust", "#6c3c14", metallic=0.0, roughness=0.86, kind="rock")
    recess = m.mat("recess", "#2c261c", metallic=0.0, roughness=0.95, kind="rock")
    bracket = m.mat("bracket", "#4a4232", metallic=0.45, roughness=0.68, kind="iron")

    # 1. Darker weathered base grime plinth (grounded at z=0)
    m.box(stone_dk, (0.0, 0.0, 0.024), (0.244, 0.194, 0.048))

    # 2. Main battered stone masonry core (wider at bottom, slightly tapered inward at top)
    hw_b, hd_b = 0.120, 0.094
    hw_t, hd_t = 0.116, 0.080
    z0, z1 = 0.048, 0.208
    b = [(-hw_b, -hd_b, z0), (hw_b, -hd_b, z0), (hw_b, hd_b, z0), (-hw_b, hd_b, z0)]
    t = [(-hw_t, -hd_t, z1), (hw_t, -hd_t, z1), (hw_t, hd_t, z1), (-hw_t, hd_t, z1)]
    for i in range(4):
        j = (i + 1) % 4
        m.face(stone, [b[i], b[j], t[j], t[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(stone_lt, t, uv=((0, 0), (1, 0), (1, 1), (0, 1)))

    # 3. Raised chamfered top coping lip + iconic central keystone crest
    m.bevel_box(stone_lt, (0.0, 0.0, 0.222), (0.240, 0.168, 0.032), bevel=0.010, top_mat=stone_lt)
    # Central raised trapezoidal keystone cap
    m.bevel_box(stone_lt, (0.0, 0.0, 0.240), (0.082, 0.176, 0.026), bevel=0.008, top_mat=stone_lt)

    # 4. Corner vertical stone pilasters for crisp chunky Factorio silhouette
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            m.box(stone_dk, (sx * 0.116, sy * 0.084, 0.126), (0.022, 0.022, 0.156))

    # 5. Side interlocking wall connector nubs (seen on left/right edges of icon)
    for sx in (-1.0, 1.0):
        m.bevel_box(bracket, (sx * 0.130, 0.0, 0.126), (0.022, 0.084, 0.068), bevel=0.006, top_mat=stone_lt)

    # 6. Front (-Y) and Back (+Y) iconic trapezoidal central buttress ribs + drain slots + rust streaks
    for sy in (-1.0, 1.0):
        # Tapered central trapezoidal rib proud of the battered wall face
        y_in_b = sy * 0.086
        y_in_t = sy * 0.074
        y_out_b = sy * 0.114
        y_out_t = sy * 0.094
        rb = [
            (-0.044, y_in_b, 0.048), (0.044, y_in_b, 0.048),
            (0.038, y_out_b, 0.048), (-0.038, y_out_b, 0.048),
        ]
        rt = [
            (-0.022, y_in_t, 0.204), (0.022, y_in_t, 0.204),
            (0.018, y_out_t, 0.204), (-0.018, y_out_t, 0.204),
        ]
        if sy > 0:
            rb = [rb[1], rb[0], rb[3], rb[2]]
            rt = [rt[1], rt[0], rt[3], rt[2]]
        # Front sloped face, left side, right side, top lip
        m.face(stone_lt, [rb[3], rb[2], rt[2], rt[3]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        m.face(stone, [rb[0], rb[3], rt[3], rt[0]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        m.face(stone, [rb[2], rb[1], rt[1], rt[2]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        m.face(stone_lt, [rt[3], rt[2], rt[1], rt[0]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))

        # Two lower dark recessed drainage notches flanking the central buttress
        for sx in (-1.0, 1.0):
            m.box(recess, (sx * 0.068, sy * 0.095, 0.024), (0.038, 0.010, 0.032))
            # Small weathered dark tie-bolt hole + vertical rust stain streak underneath
            # Placed cleanly proud of the battered wall face (wall Y goes from 0.094@0.048 to 0.080@0.208).
            y_hole = sy * 0.089
            y_str_bot = sy * 0.094
            y_str_top = sy * 0.088
            nrm = (0.0, sy, 0.0)
            cx = sx * 0.064
            hp = [(cx - 0.006, y_hole, 0.142), (cx + 0.006, y_hole, 0.142),
                  (cx + 0.006, y_hole, 0.156), (cx - 0.006, y_hole, 0.156)]
            sp = [(cx - 0.005, y_str_bot, 0.072), (cx + 0.005, y_str_bot, 0.072),
                  (cx + 0.005, y_str_top, 0.142), (cx - 0.005, y_str_top, 0.142)]
            if sy > 0:
                hp.reverse()
                sp.reverse()
            m.face(recess, hp, normals=[nrm] * 4)
            m.face(rust, sp, normals=[nrm] * 4)

    moss = m.mat("moss", "#4e5618", metallic=0.0, roughness=0.95, kind="rock")
    _stain(m, moss, ((-0.085, 0.040, 0.034, 0.022), (0.070, 0.070, 0.026, 0.030), (-0.050, 0.150, 0.018, 0.020),
                     (0.095, 0.180, 0.024, 0.014), (-0.110, 0.110, 0.014, 0.030), (0.030, 0.030, 0.030, 0.014)))
    _stain(m, rust, ((-0.070, 0.110, 0.009, 0.050), (0.052, 0.140, 0.008, 0.056), (0.102, 0.100, 0.010, 0.040),
                     (-0.020, 0.196, 0.022, 0.012), (-0.104, 0.180, 0.012, 0.022), (0.070, 0.030, 0.012, 0.020)))
    return m


# ---------------------------------------------------------------------------
# 5. gate
# ---------------------------------------------------------------------------

def _stain(m, mat, patches):
    """Thin patches on the front (-Y) face: (x, z, width, height), laid on whatever is there."""
    tris = [[(v[0], -v[2], v[1]) for v in (verts[i][0] for i in idx[k:k + 3])]
            for verts, idx in m._groups.values() for k in range(0, len(idx), 3)]
    for x, z, w, h in patches:
        far = _ray_far((x, 0.0, z), (0.0, -1.0, 0.0), tris)
        if far:
            y = -far - 0.0008
            m.face(mat, [(x - w, y, z), (x, y, z - h), (x + w * 0.7, y, z), (x, y, z + h * 0.6)])


def gate() -> ItemModel:
    m = ItemModel("gate")
    frame_dk = m.mat("frame_dk", "#2a2826", metallic=0.78, roughness=0.52, kind="iron")
    frame_mid = m.mat("frame_mid", "#45413b", metallic=0.80, roughness=0.44, kind="metal")
    frame_lt = m.mat("frame_lt", "#64605a", metallic=0.84, roughness=0.36, kind="metal")
    bumper = m.mat("bumper", "#58483c", metallic=0.62, roughness=0.62, kind="iron")
    haz_y = m.mat("haz_y", "#b08618", metallic=0.04, roughness=0.50, kind="painted")
    haz_b = m.mat("haz_b", "#2c2e32", metallic=0.08, roughness=0.64, kind="painted")
    recess = m.mat("recess", "#1b1d1f", metallic=0.32, roughness=0.72, kind="iron")
    lamp_g = m.mat("lamp_g", "#28e838", metallic=0.0, roughness=0.18, kind="emissive", glow=(0.06, 0.34, 0.06))

    # 1. Sturdy dark base sill spanning full width (grounded at z=0)
    m.box(frame_dk, (0.0, 0.0, 0.015), (0.256, 0.162, 0.030))

    # 2. Recessed vertical sliding door core (edges + top/bottom concealed inside frame)
    door_w = 0.172
    door_d = 0.104
    door_z0 = 0.028
    door_z1 = 0.214
    hx, hy = door_w * 0.5, door_d * 0.5
    # Top/bottom/side door caps are mostly enclosed, emit crisp front & back hazard faces directly
    _hazard_panel_y(m, haz_y, haz_b, -hx, hx, door_z0, door_z1, -hy, face_neg_y=True, stripe_w=0.042, phase=0.010)
    _hazard_panel_y(m, haz_y, haz_b, -hx, hx, door_z0, door_z1, hy, face_neg_y=False, stripe_w=0.042, phase=0.010)

    # 3. Outer dark gunmetal side frame posts + curved/flared armor ribs
    for sx in (-1.0, 1.0):
        px = sx * 0.102
        _open_box(m, frame_dk, (px, 0.0, 0.122), (0.044, 0.146, 0.214), skip_bottom=True, top_mat=frame_mid)
        # Flared mid-height side armor gusset (matches gate icon curved side cheeks)
        m.bevel_box(frame_mid, (sx * 0.124, 0.0, 0.146), (0.022, 0.118, 0.142), bevel=0.008, top_mat=frame_lt)
        # Front & back narrow vertical hazard trim bands on the inner face of each post
        tx0 = sx * 0.080
        tx1 = sx * 0.104
        if tx0 > tx1:
            tx0, tx1 = tx1, tx0
        _hazard_panel_y(m, haz_y, haz_b, tx0, tx1, 0.028, 0.200, -0.074, face_neg_y=True, stripe_w=0.042, phase=0.004)
        _hazard_panel_y(m, haz_y, haz_b, tx0, tx1, 0.028, 0.200, 0.074, face_neg_y=False, stripe_w=0.042, phase=0.004)

    # 4. Top gunmetal header lintel beam + tiny recessed latch notches
    m.bevel_box(frame_mid, (0.0, 0.0, 0.220), (0.194, 0.148, 0.034), bevel=0.006, top_mat=frame_lt)
    for sy in (-1.0, 1.0):
        nrm = (0.0, sy, 0.0)
        for sx in (-0.026, 0.026):
            np = [
                (sx - 0.009, sy * 0.075, 0.204), (sx + 0.009, sy * 0.075, 0.204),
                (sx + 0.009, sy * 0.075, 0.217), (sx - 0.009, sy * 0.075, 0.217),
            ]
            if sy > 0:
                np.reverse()
            m.face(recess, np, normals=[nrm] * 4)

    # 5. Rounded green lamps standing on top of the two posts.
    for sx in (-1.0, 1.0):
        lx = sx * 0.104
        m.cyl(frame_lt, (lx, 0.0, 0.226), (lx, 0.0, 0.244), 0.030, n=8, caps=True, cap_mat=recess)
        m.dome(lamp_g, (lx, 0.0, 0.243), 0.025, ry=0.025, rz=0.030, segs=8, rings=2, bottom=False)

    # 6. Central dark weathered trapezoidal bumper/stop rib at base of the sliding door (front & back)
    for sy in (-1.0, 1.0):
        y_in = sy * 0.052
        y_out = sy * 0.082
        rb = [(-0.028, y_in, 0.020), (0.028, y_in, 0.020), (0.022, y_out, 0.020), (-0.022, y_out, 0.020)]
        rt = [(-0.016, y_in, 0.098), (0.016, y_in, 0.098), (0.012, y_out * 0.86, 0.098), (-0.012, y_out * 0.86, 0.098)]
        if sy > 0:
            rb = [rb[1], rb[0], rb[3], rb[2]]
            rt = [rt[1], rt[0], rt[3], rt[2]]
        m.face(bumper, [rb[3], rb[2], rt[2], rt[3]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        m.face(frame_dk, [rb[0], rb[3], rt[3], rt[0]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        m.face(frame_dk, [rb[2], rb[1], rt[1], rt[2]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        m.face(frame_mid, [rt[3], rt[2], rt[1], rt[0]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))

    rust_g = m.mat("rust", "#6c3c14", metallic=0.2, roughness=0.90, kind="rock")
    _stain(m, rust_g, ((-0.112, 0.180, 0.012, 0.034), (-0.096, 0.070, 0.010, 0.024), (0.110, 0.120, 0.012, 0.030),
                       (0.094, 0.050, 0.014, 0.018), (-0.050, 0.220, 0.022, 0.010), (0.040, 0.222, 0.018, 0.009),
                       (-0.045, 0.060, 0.012, 0.022), (0.050, 0.170, 0.009, 0.026)))
    return m


def _turned(m, deg):
    """Turn the finished item about its upright axis (verts are in Godot coords), to the icon's angle."""
    from math import cos, radians, sin
    c, s = cos(radians(deg)), sin(radians(deg))
    for verts, _ in m._groups.values():
        verts[:] = [((p[0] * c + p[2] * s, p[1], p[2] * c - p[0] * s), (n[0] * c + n[2] * s, n[1], n[2] * c - n[0] * s), uv)
                    for p, n, uv in verts]
    return m


BUILDERS = {
    "gun-turret": lambda: _turned(gun_turret(), -62),
    "laser-turret": lambda: _turned(laser_turret(), -68),
    "flamethrower-turret": flamethrower_turret,
    "stone-wall": stone_wall,
    "gate": gate,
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
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} "
            f"y_min={st['y_min']:.4f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
