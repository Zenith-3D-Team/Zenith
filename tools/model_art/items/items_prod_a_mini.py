"""Wave 5 Foundry PBR 3D items: production, smelting, mining & assembling miniatures.

Exports 7 Factorio 2.1 miniature items in Z-up tile coords (+X east, +Y north, +Z up)
with the front facing -Y (Godot +Z) into model-packs/foundry/items/<name>.glb:
  - stone-furnace
  - steel-furnace
  - electric-furnace
  - burner-mining-drill
  - electric-mining-drill
  - assembling-machine-1
  - assembling-machine-2
"""
from __future__ import annotations

from math import cos, pi, sin, sqrt, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, Z, add, cross, mul, sub, unit  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Compact geometry helpers (all outward CCW winding in Z-up coords)
# ---------------------------------------------------------------------------

def _taper_box(
    m: ItemModel,
    mat: str,
    z0: float,
    z1: float,
    size0: tuple[float, float],
    size1: tuple[float, float],
    center_xy: tuple[float, float] = (0.0, 0.0),
    offset_top_xy: tuple[float, float] = (0.0, 0.0),
    top_mat: str | None = None,
    bot_mat: str | None = None,
    cap_top: bool = True,
    cap_bot: bool = True,
) -> None:
    """Axis-aligned battered rectangular frustum from z0 to z1."""
    cx, cy = center_xy
    ox, oy = offset_top_xy
    hx0, hy0 = size0[0] * 0.5, size0[1] * 0.5
    hx1, hy1 = size1[0] * 0.5, size1[1] * 0.5
    bot = [
        (cx - hx0, cy - hy0, z0),
        (cx + hx0, cy - hy0, z0),
        (cx + hx0, cy + hy0, z0),
        (cx - hx0, cy + hy0, z0),
    ]
    top = [
        (cx + ox - hx1, cy + oy - hy1, z1),
        (cx + ox + hx1, cy + oy - hy1, z1),
        (cx + ox + hx1, cy + oy + hy1, z1),
        (cx + ox - hx1, cy + oy + hy1, z1),
    ]
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [bot[i], bot[j], top[j], top[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    if cap_top:
        m.face(top_mat or mat, top, uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[Z] * 4)
    if cap_bot:
        m.face(bot_mat or mat, bot[::-1], uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[(0, 0, -1)] * 4)


def _rect_frame_z(
    m: ItemModel,
    mat: str,
    outer: tuple[float, float],
    inner: tuple[float, float],
    z0: float,
    z1: float,
    center_xy: tuple[float, float] = (0.0, 0.0),
    top_mat: str | None = None,
) -> None:
    """Hollow rectangular collar/rim extruded along Z (clean 4-bar mitre-free frame)."""
    cx, cy = center_xy
    ox, oy = outer[0] * 0.5, outer[1] * 0.5
    ix, iy = inner[0] * 0.5, inner[1] * 0.5
    o_b = [(cx - ox, cy - oy, z0), (cx + ox, cy - oy, z0), (cx + ox, cy + oy, z0), (cx - ox, cy + oy, z0)]
    o_t = [(cx - ox, cy - oy, z1), (cx + ox, cy - oy, z1), (cx + ox, cy + oy, z1), (cx - ox, cy + oy, z1)]
    i_b = [(cx - ix, cy - iy, z0), (cx + ix, cy - iy, z0), (cx + ix, cy + iy, z0), (cx - ix, cy + iy, z0)]
    i_t = [(cx - ix, cy - iy, z1), (cx + ix, cy - iy, z1), (cx + ix, cy + iy, z1), (cx - ix, cy + iy, z1)]
    tm = top_mat or mat
    for k in range(4):
        n = (k + 1) % 4
        m.face(mat, [o_b[k], o_b[n], o_t[n], o_t[k]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        m.face(mat, [i_b[n], i_b[k], i_t[k], i_t[n]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        m.face(tm, [o_t[k], o_t[n], i_t[n], i_t[k]], uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[Z] * 4)
        m.face(mat, [i_b[k], i_b[n], o_b[n], o_b[k]], uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[(0, 0, -1)] * 4)


def _pipe_polyline(
    m: ItemModel,
    mat: str,
    pts: list[tuple[float, float, float]] | tuple[tuple[float, float, float], ...],
    r: float,
    n: int = 6,
    cap_start: bool = True,
    cap_end: bool = True,
) -> None:
    """Continuous parallel-transported tube along `pts` (zero interior cap waste)."""
    k = len(pts)
    if k < 2:
        return
    tans = []
    for i in range(k):
        if i == 0:
            tans.append(unit(sub(pts[1], pts[0])))
        elif i == k - 1:
            tans.append(unit(sub(pts[-1], pts[-2])))
        else:
            tans.append(unit(add(unit(sub(pts[i], pts[i - 1])), unit(sub(pts[i + 1], pts[i])))))

    t0 = tans[0]
    ref = (0.0, 0.0, 1.0) if abs(t0[2]) < 0.9 else (1.0, 0.0, 0.0)
    u = unit(cross(ref, t0))
    rings = []
    for p, t in zip(pts, tans):
        proj = sub(u, mul(t, dot_v := (u[0] * t[0] + u[1] * t[1] + u[2] * t[2])))
        u = unit(proj if (proj[0] ** 2 + proj[1] ** 2 + proj[2] ** 2) > 1e-10 else cross(ref, t))
        v = cross(t, u)
        rings.append([
            add(p, add(mul(u, r * cos(tau * s / n)), mul(v, r * sin(tau * s / n))))
            for s in range(n)
        ])

    for i in range(k - 1):
        r0, r1 = rings[i], rings[i + 1]
        for s in range(n):
            s2 = (s + 1) % n
            m.face(mat, [r0[s], r0[s2], r1[s2], r1[s]], uv=((s / n, 0), ((s + 1) / n, 0), ((s + 1) / n, 1), (s / n, 1)))
    if cap_start:
        m.face(mat, rings[0][::-1], normals=[mul(tans[0], -1.0)] * n)
    if cap_end:
        m.face(mat, rings[-1], normals=[tans[-1]] * n)


def _open_front_box(
    m: ItemModel,
    mat: str,
    center: tuple[float, float, float],
    size: tuple[float, float, float],
) -> None:
    """Box facing -Y omitting its buried +Y back face (10 tris)."""
    cx, cy, cz = center
    hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
    p = [
        (cx - hx, cy - hy, cz - hz), (cx + hx, cy - hy, cz - hz),
        (cx + hx, cy + hy, cz - hz), (cx - hx, cy + hy, cz - hz),
        (cx - hx, cy - hy, cz + hz), (cx + hx, cy - hy, cz + hz),
        (cx + hx, cy + hy, cz + hz), (cx - hx, cy + hy, cz + hz),
    ]
    for f in ((0, 1, 5, 4), (4, 5, 6, 7), (3, 2, 1, 0), (1, 2, 6, 5), (3, 0, 4, 7)):
        m.face(mat, [p[i] for i in f], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _front_bezel_frame(
    m: ItemModel,
    mat: str,
    cx: float,
    y_front: float,
    cz: float,
    w_out: float,
    h_out: float,
    w_in: float,
    h_in: float,
    depth: float,
) -> None:
    """Raised rectangular bezel frame facing -Y (front), omitting buried back faces."""
    t_lr = (w_out - w_in) * 0.5
    t_tb = (h_out - h_in) * 0.5
    yc = y_front - depth * 0.5
    _open_front_box(m, mat, (cx, yc, cz + (h_in + t_tb) * 0.5), (w_out, depth, t_tb))
    _open_front_box(m, mat, (cx, yc, cz - (h_in + t_tb) * 0.5), (w_out, depth, t_tb))
    _open_front_box(m, mat, (cx - (w_in + t_lr) * 0.5, yc, cz), (t_lr, depth, h_in))
    _open_front_box(m, mat, (cx + (w_in + t_lr) * 0.5, yc, cz), (t_lr, depth, h_in))


def _sloped_quad_rib(
    m: ItemModel,
    mat: str,
    p0_bot: tuple[float, float, float],
    p1_bot: tuple[float, float, float],
    p0_top: tuple[float, float, float],
    p1_top: tuple[float, float, float],
    out_n: tuple[float, float, float],
    thick: float,
    cap_ends: bool = False,
) -> None:
    """Raised sloped armor rib projecting along `out_n` from a battered wall quad."""
    off = mul(unit(out_n), thick)
    b0, b1, t1, t0 = p0_bot, p1_bot, p1_top, p0_top
    ob0, ob1, ot1, ot0 = add(b0, off), add(b1, off), add(t1, off), add(t0, off)
    # Outer face (CCW matching b0->b1->t1->t0)
    m.face(mat, [ob0, ob1, ot1, ot0], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    # Left and right flanks
    m.face(mat, [b0, ob0, ot0, t0], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(mat, [ob1, b1, t1, ot1], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    if cap_ends:
        m.face(mat, [ot0, ot1, t1, t0], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        m.face(mat, [b0, b1, ob1, ob0], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _auger(
    m: ItemModel,
    ridge_mat: str,
    groove_mat: str,
    z_bot: float,
    z_top: float,
    r_bot: float,
    r_top: float,
    rows: int = 12,
) -> None:
    """One spiral flight round a tapered core, as a single twisted skin: each row turns an
    eighth, so the one raised, bright ridge climbs as an unbroken screw."""
    n = 8
    tip = min(0.034, (z_top - z_bot) * 0.22)
    rings = []
    for j in range(rows + 1):
        t = j / rows
        z = z_bot + tip + (z_top - z_bot - tip) * t
        r = r_bot + (r_top - r_bot) * t
        ring = []
        for i in range(n):
            ang = tau * (i + 1.5 * j) / n
            rr = r * (1.0, 1.0, 0.82, 0.70, 0.68, 0.68, 0.70, 0.82)[i]
            ring.append((rr * cos(ang), rr * sin(ang), z))
        rings.append(ring)
    for j in range(rows):
        lo, hi = rings[j], rings[j + 1]
        for i in range(n):
            k = (i + 1) % n
            # the flight is bright, the rest of the turn dark
            mat = ridge_mat if i in (7, 0, 1) else groove_mat
            m.face(mat, [lo[i], lo[k], hi[k], hi[i]])
    point = (0.0, 0.0, z_bot)
    for i in range(n):
        m.face(groove_mat, [rings[0][(i + 1) % n], rings[0][i], point])


def _crisp_gear(
    m: ItemModel,
    gear_mat: str,
    hole_mat: str,
    center: tuple[float, float, float],
    r_out: float,
    r_root: float,
    r_hole: float,
    thick: float,
    teeth: int = 8,
    phase: float = 0.0,
) -> None:
    """Compact crisp toothed gear with dark recessed center hole (130 tris at 8 teeth)."""
    cx, cy, cz = center
    hz = thick * 0.5
    outer = []
    # 4 pts per tooth: valley-end, tooth-start, tooth-end, valley-start.
    # Centered so tooth 0 peaks at angle `phase`.
    for i in range(teeth * 4):
        a = phase + tau * (i - 1.5) / (teeth * 4)
        rr = r_out if (i % 4) in (1, 2) else r_root
        outer.append((rr * cos(a), rr * sin(a)))
    n = len(outer)
    lo = [(cx + x, cy + y, cz - hz) for x, y in outer]
    hi = [(cx + x, cy + y, cz + hz) for x, y in outer]
    for i in range(n):
        j = (i + 1) % n
        m.face(gear_mat, [lo[i], lo[j], hi[j], hi[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(gear_mat, hi, normals=[Z] * n, concave=True)
    m.face(gear_mat, lo[::-1], normals=[(0, 0, -1)] * n, concave=True)

    # Dark circular recessed axle hole stamped cleanly proud on the top gear face.
    hn = 8
    hz_top = cz + hz + 0.0014
    hole_pts = [(cx + r_hole * cos(tau * i / hn), cy + r_hole * sin(tau * i / hn), hz_top) for i in range(hn)]
    m.face(hole_mat, hole_pts, normals=[Z] * hn)


def _hex_bolt(m: ItemModel, mat: str, cx: float, cy: float, z0: float, r: float, h: float) -> None:
    """Chunky low-poly hexagonal bolt/rivet stud sitting on a deck."""
    pts0 = [(cx + r * cos(tau * i / 6.0), cy + r * sin(tau * i / 6.0), z0) for i in range(6)]
    pts1 = [(cx + r * 0.85 * cos(tau * i / 6.0), cy + r * 0.85 * sin(tau * i / 6.0), z0 + h) for i in range(6)]
    for i in range(6):
        j = (i + 1) % 6
        m.face(mat, [pts0[i], pts0[j], pts1[j], pts1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(mat, pts1, normals=[Z] * 6)


# ---------------------------------------------------------------------------
# 1. stone-furnace
# ---------------------------------------------------------------------------

def stone_furnace() -> ItemModel:
    m = ItemModel("stone-furnace")
    stone_mid = m.mat("stone_mid", "#94866a", metallic=0.0, roughness=0.88, kind="rock")
    stone_lt = m.mat("stone_lt", "#b8a888", metallic=0.0, roughness=0.84, kind="rock")
    stone_dk = m.mat("stone_dk", "#544e42", metallic=0.0, roughness=0.92, kind="rock")
    rib_olive = m.mat("rib_olive", "#c8ae28", metallic=0.0, roughness=0.86, kind="rock")
    soot = m.mat("soot", "#1b1814", metallic=0.0, roughness=0.96, kind="concrete")
    fire = m.mat("fire", "#ff8a20", metallic=0.0, roughness=0.22, kind="emissive", glow=(0.65, 0.24, 0.03))
    flame = m.mat("flame", "#ffd038", metallic=0.0, roughness=0.18, kind="emissive", glow=(0.74, 0.44, 0.07))

    # Grounded rough stone plinth base
    _taper_box(m, stone_dk, 0.000, 0.028, (0.286, 0.278), (0.270, 0.262), top_mat=stone_mid)

    # Battered rough stone masonry kiln body
    _taper_box(m, stone_mid, 0.028, 0.184, (0.252, 0.244), (0.148, 0.144), top_mat=stone_lt)

    # Two horizontal stepped masonry ledges breaking up the slope
    _taper_box(m, stone_dk, 0.074, 0.088, (0.232, 0.224), (0.220, 0.214), cap_bot=False)
    _taper_box(m, stone_lt, 0.128, 0.140, (0.194, 0.188), (0.186, 0.180), cap_bot=False)

    # Faded olive-yellow angled stone buttress ribs along all 4 sides (iconic Factorio cue)
    for sx in (-1.0, 1.0):
        # Side flared olive-yellow stone ribs
        p0b = (sx * 0.122, -0.070, 0.028)
        p1b = (sx * 0.122, 0.070, 0.028)
        p0t = (sx * 0.072, -0.052, 0.172)
        p1t = (sx * 0.072, 0.052, 0.172)
        if sx < 0:
            _sloped_quad_rib(m, rib_olive, p1b, p0b, p1t, p0t, (sx, 0.0, 0.33), 0.015)
        else:
            _sloped_quad_rib(m, rib_olive, p0b, p1b, p0t, p1t, (sx, 0.0, 0.33), 0.015)

        # Front-left / front-right battered olive-yellow pilasters flush with the masonry slope
        m.beam(rib_olive, (sx * 0.088, -0.123, 0.028), (sx * 0.056, -0.076, 0.170), 0.028, 0.012)
        # Rear corner ribs flush with the back slope
        m.beam(rib_olive, (sx * 0.090, 0.123, 0.028), (sx * 0.056, 0.076, 0.170), 0.026, 0.012)

    # Projecting front (-Y) stone hearth apron + firebox mouth
    m.box(stone_lt, (0.0, -0.124, 0.014), (0.114, 0.056, 0.028))
    # Stone hearth jambs & overhanging lintel hood
    m.box(stone_mid, (-0.044, -0.124, 0.060), (0.026, 0.044, 0.070))
    m.box(stone_mid, (0.044, -0.124, 0.060), (0.026, 0.044, 0.070))
    _taper_box(m, stone_lt, 0.088, 0.118, (0.116, 0.048), (0.098, 0.036), center_xy=(0.0, -0.118), offset_top_xy=(0.0, 0.012))

    # Glowing orange-amber firebox mouth recessed behind lintel + brighter inner flame core
    m.box(soot, (0.0, -0.120, 0.056), (0.066, 0.028, 0.058))
    m.box(fire, (0.0, -0.130, 0.055), (0.058, 0.016, 0.052))
    m.box(flame, (0.0, -0.136, 0.049), (0.036, 0.010, 0.034))

    # Sunken dark square top chimney vent collar
    _rect_frame_z(m, stone_lt, (0.146, 0.142), (0.086, 0.082), 0.180, 0.228, top_mat=stone_lt)
    _rect_frame_z(m, stone_dk, (0.156, 0.152), (0.136, 0.132), 0.180, 0.198)
    m.face(
        soot,
        [(-0.044, -0.042, 0.214), (0.044, -0.042, 0.214), (0.044, 0.042, 0.214), (-0.044, 0.042, 0.214)],
        normals=[Z] * 4,
    )
    return m


# ---------------------------------------------------------------------------
# 2. steel-furnace
# ---------------------------------------------------------------------------

def steel_furnace() -> ItemModel:
    m = ItemModel("steel-furnace")
    iron_dk = m.mat("iron_dk", "#6a5c4c", metallic=0.72, roughness=0.58, kind="iron")
    steel_mid = m.mat("steel_mid", "#a09c88", metallic=0.80, roughness=0.46, kind="iron")
    steel_lt = m.mat("steel_lt", "#c8c4b0", metallic=0.86, roughness=0.38, kind="metal")
    brass_pipe = m.mat("brass_pipe", "#c4ac78", metallic=0.78, roughness=0.44, kind="metal")
    soot = m.mat("soot", "#161818", metallic=0.25, roughness=0.90, kind="iron")
    fire = m.mat("fire", "#ff8a20", metallic=0.0, roughness=0.22, kind="emissive", glow=(0.65, 0.24, 0.03))
    flame = m.mat("flame", "#ffd440", metallic=0.0, roughness=0.18, kind="emissive", glow=(0.76, 0.46, 0.08))

    # Grounded heavy cast-iron base plate
    m.bevel_box(iron_dk, (0.0, 0.0, 0.013), (0.264, 0.252, 0.026), bevel=0.006, top_mat=steel_mid)

    # Chunky weathered cast-iron lower furnace block
    m.bevel_box(steel_mid, (0.010, 0.004, 0.068), (0.214, 0.204, 0.092), bevel=0.012, top_mat=steel_mid)

    # Subtle side reinforcing shoulder bulge on right (+X)
    m.cyl(steel_mid, (0.092, 0.012, 0.026), (0.092, 0.012, 0.146), 0.044, n=6, r2=0.036, caps=False)
    m.cyl(iron_dk, (0.092, 0.012, 0.142), (0.092, 0.012, 0.158), 0.040, n=6, r2=0.020, caps=True)

    # Wide glowing orange-amber firebox slot on front face (-Y) with riveted steel bezel
    _front_bezel_frame(m, steel_lt, 0.006, -0.098, 0.056, 0.142, 0.064, 0.114, 0.042, 0.016)
    m.face(fire, [(-0.052, -0.106, 0.036), (0.064, -0.106, 0.036), (0.064, -0.106, 0.076), (-0.052, -0.106, 0.076)],
           normals=[(0.0, -1.0, 0.0)] * 4)
    m.face(flame, [(-0.038, -0.108, 0.042), (0.030, -0.108, 0.042), (0.030, -0.108, 0.068), (-0.038, -0.108, 0.068)],
           normals=[(0.0, -1.0, 0.0)] * 4)

    # Tall tapered cylindrical blast chimney stack (offset slightly right-back, matching icon)
    cx, cy = 0.036, 0.020
    m.cyl(steel_mid, (cx, cy, 0.102), (cx, cy, 0.168), 0.078, n=8, r2=0.062, caps=False)
    m.cyl(steel_lt, (cx, cy, 0.168), (cx, cy, 0.258), 0.060, n=8, r2=0.046, caps=False)
    # Raised iron collar bands around stack
    m.cyl(iron_dk, (cx, cy, 0.160), (cx, cy, 0.172), 0.068, n=8, caps=False)
    m.cyl(iron_dk, (cx, cy, 0.214), (cx, cy, 0.224), 0.057, n=8, caps=False)
    # Hollow dark chimney rim + recessed soot floor
    m.ring(steel_lt, (cx, cy, 0.254), (cx, cy, 0.270), 0.048, 0.034, n=8)
    m.cyl(soot, (cx, cy, 0.248), (cx, cy, 0.254), 0.036, n=8, caps=True)

    # Left vertical exhaust manifold drum + front riser cylinder
    m.cyl(steel_mid, (-0.088, 0.016, 0.024), (-0.088, 0.016, 0.184), 0.044, n=7, r2=0.040, caps=False)
    m.cyl(brass_pipe, (-0.088, 0.016, 0.182), (-0.088, 0.016, 0.204), 0.040, n=7, r2=0.018, caps=True)
    m.cyl(iron_dk, (-0.088, 0.016, 0.130), (-0.088, 0.016, 0.142), 0.048, n=7, caps=False)
    m.cyl(brass_pipe, (-0.100, -0.054, 0.024), (-0.100, -0.054, 0.128), 0.022, n=6, caps=False)
    m.cyl(steel_lt, (-0.100, -0.054, 0.126), (-0.100, -0.054, 0.140), 0.022, n=6, r2=0.010, caps=True)

    # Three iconic curved tubular side exhaust manifolds feeding into the chimney stack
    pipe_paths = (
        (brass_pipe, ((-0.088, 0.016, 0.196), (-0.056, 0.020, 0.236), (cx - 0.034, cy + 0.002, 0.236))),
        (steel_lt, ((-0.088, -0.004, 0.156), (-0.056, -0.012, 0.194), (cx - 0.044, cy - 0.016, 0.194))),
        (brass_pipe, ((-0.100, -0.054, 0.130), (-0.070, -0.048, 0.160), (cx - 0.046, cy - 0.034, 0.154))),
    )
    for pmat, pts in pipe_paths:
        _pipe_polyline(m, pmat, pts, 0.013, n=5, cap_start=False, cap_end=False)

    return m


# ---------------------------------------------------------------------------
# 3. electric-furnace
# ---------------------------------------------------------------------------

def electric_furnace() -> ItemModel:
    m = ItemModel("electric-furnace")
    teal_body = m.mat("teal_body", "#4e6a74", metallic=0.42, roughness=0.48, kind="painted")
    slate_trim = m.mat("slate_trim", "#788c92", metallic=0.72, roughness=0.42, kind="metal")
    iron_dk = m.mat("iron_dk", "#383e42", metallic=0.70, roughness=0.56, kind="iron")
    ceramic = m.mat("ceramic", "#bcc4c8", metallic=0.06, roughness=0.34, kind="concrete")
    rust_band = m.mat("rust_band", "#b27c2e", metallic=0.35, roughness=0.52, kind="painted")
    pipe_lt = m.mat("pipe_lt", "#929a9e", metallic=0.88, roughness=0.32, kind="metal")
    recess = m.mat("recess", "#181d20", metallic=0.30, roughness=0.84, kind="iron")
    glow_org = m.mat("glow_org", "#ff9c28", metallic=0.0, roughness=0.22, kind="emissive", glow=(0.70, 0.34, 0.04))
    glow_yel = m.mat("glow_yel", "#ffd646", metallic=0.0, roughness=0.18, kind="emissive", glow=(0.78, 0.52, 0.08))

    # Grounded heavy dark base skirt
    m.bevel_box(iron_dk, (0.0, 0.0, 0.014), (0.278, 0.266, 0.028), bevel=0.006, top_mat=slate_trim)

    # Chunky teal-grey chamfered furnace body
    m.bevel_box(teal_body, (-0.004, 0.006, 0.092), (0.252, 0.236, 0.132), bevel=0.014, top_mat=teal_body)

    # Left-side curved blue-teal turbine casing bulge
    m.cyl(teal_body, (-0.092, 0.018, 0.028), (-0.092, 0.018, 0.150), 0.056, n=8, caps=False)
    m.cyl(slate_trim, (-0.092, 0.018, 0.146), (-0.092, 0.018, 0.156), 0.052, n=8, caps=True)

    # Front (-Y) bright glowing orange-yellow heating grate window with vertical dark bars
    _front_bezel_frame(m, slate_trim, -0.004, -0.112, 0.068, 0.136, 0.072, 0.108, 0.048, 0.016)
    m.face(glow_org, [(-0.058, -0.120, 0.044), (0.050, -0.120, 0.044), (0.050, -0.120, 0.092), (-0.058, -0.120, 0.092)],
           normals=[(0.0, -1.0, 0.0)] * 4)
    m.face(glow_yel, [(-0.050, -0.122, 0.048), (0.042, -0.122, 0.048), (0.042, -0.122, 0.080), (-0.050, -0.122, 0.080)],
           normals=[(0.0, -1.0, 0.0)] * 4)
    # Vertical heater grate divider bars catching crisp silhouettes over the glow
    for gx in (-0.032, -0.004, 0.024):
        _open_front_box(m, iron_dk, (gx, -0.125, 0.068), (0.008, 0.008, 0.048))

    # Dark circular top recess ring (front-left) with 3-spoke rotor hub
    rcx, rcy = -0.046, -0.016
    m.ring(slate_trim, (rcx, rcy, 0.154), (rcx, rcy, 0.194), 0.048, 0.036, n=8)
    m.face(recess, [(rcx + 0.038 * cos(tau * i / 8), rcy + 0.038 * sin(tau * i / 8), 0.168) for i in range(8)],
           normals=[Z] * 8)
    for k in range(3):
        a = tau * k / 3.0 + 0.3
        m.face(ceramic, [
            (rcx - 0.004 * sin(a), rcy + 0.004 * cos(a), 0.173),
            (rcx + 0.004 * sin(a), rcy - 0.004 * cos(a), 0.173),
            (rcx + 0.032 * cos(a) + 0.003 * sin(a), rcy + 0.032 * sin(a) - 0.003 * cos(a), 0.173),
            (rcx + 0.032 * cos(a) - 0.003 * sin(a), rcy + 0.032 * sin(a) + 0.003 * cos(a), 0.173),
        ], normals=[Z] * 4)

    # Twin pale white-grey ceramic side heater coils/bars on top-right (+X)
    for cy_bar, z_bar, rad in ((-0.030, 0.174, 0.018), (0.022, 0.184, 0.022)):
        m.cyl(ceramic, (0.008, cy_bar, z_bar), (0.098, cy_bar, z_bar), rad, n=6, caps=True)
        m.cyl(rust_band, (0.018, cy_bar, z_bar), (0.032, cy_bar, z_bar), rad * 1.12, n=6, caps=False)
        m.cyl(rust_band, (0.072, cy_bar, z_bar), (0.086, cy_bar, z_bar), rad * 1.12, n=6, caps=False)

    # Curved metallic right-side busbar/pipe connecting coils downward into the casing
    _pipe_polyline(m, pipe_lt, ((0.094, -0.028, 0.174), (0.126, -0.028, 0.162), (0.126, -0.002, 0.162), (0.126, -0.002, 0.086)), 0.013, n=5)
    _pipe_polyline(m, pipe_lt, ((0.094, 0.022, 0.184), (0.126, 0.022, 0.162), (0.126, -0.002, 0.162)), 0.013, n=5, cap_end=False)

    # Rear-left dark vent chimney hood + rear-right angled slate exhaust duct
    _rect_frame_z(m, slate_trim, (0.104, 0.068), (0.078, 0.044), 0.156, 0.214, center_xy=(-0.038, 0.082))
    m.face(recess, [(-0.078, 0.060, 0.204), (0.002, 0.060, 0.204), (0.002, 0.104, 0.204), (-0.078, 0.104, 0.204)],
           normals=[Z] * 4)
    m.box(slate_trim, (0.064, 0.086, 0.184), (0.092, 0.064, 0.056), rot=(0.0, 0.18, 0.0))

    return m


# ---------------------------------------------------------------------------
# 4. burner-mining-drill
# ---------------------------------------------------------------------------

def burner_mining_drill() -> ItemModel:
    m = ItemModel("burner-mining-drill")
    iron_dk = m.mat("iron_dk", "#74667a", metallic=0.72, roughness=0.58, kind="iron")
    iron_lt = m.mat("iron_lt", "#a294a6", metallic=0.78, roughness=0.46, kind="iron")
    hopper = m.mat("hopper", "#b06a2a", metallic=0.38, roughness=0.56, kind="painted")
    auger_dk = m.mat("auger_dk", "#383440", metallic=0.84, roughness=0.44, kind="iron")
    auger_lt = m.mat("auger_lt", "#948a9a", metallic=0.60, roughness=0.40, kind="metal")
    brass = m.mat("brass", "#8c8452", metallic=0.78, roughness=0.44, kind="metal")
    soot = m.mat("soot", "#201c1a", metallic=0.25, roughness=0.88, kind="iron")

    # Flared angled tripod legs (2 bold front legs + 1 solid rear leg)
    leg_anchors = (
        ((-0.048, -0.028, 0.172), (-0.118, -0.098, 0.012)),  # front-left
        ((0.048, -0.028, 0.172), (0.118, -0.098, 0.012)),    # front-right
        ((0.000, 0.052, 0.172), (0.000, 0.122, 0.012)),      # rear center
    )
    for top_p, foot_p in leg_anchors:
        m.beam(iron_dk, top_p, foot_p, 0.032, 0.026)
        m.box(iron_lt, (foot_p[0], foot_p[1], 0.009), (0.042, 0.042, 0.018))

    # Secondary upper rear frame crossbar matching the iconic horizontal silhouette
    m.beam(iron_dk, (-0.108, 0.068, 0.194), (0.108, 0.068, 0.194), 0.024, 0.022)
    m.beam(iron_lt, (-0.096, 0.068, 0.194), (-0.096, 0.068, 0.088), 0.016, 0.016)
    m.beam(iron_dk, (-0.096, 0.068, 0.194), (-0.046, -0.020, 0.176), 0.020, 0.018)
    m.beam(iron_dk, (0.096, 0.068, 0.194), (0.046, -0.020, 0.176), 0.020, 0.018)

    # Compact upper iron gearbox collar & bearing hub
    m.cyl(iron_dk, (0.0, 0.0, 0.158), (0.0, 0.0, 0.200), 0.062, n=8, r2=0.054)
    m.cyl(brass, (-0.034, -0.020, 0.178), (-0.034, -0.020, 0.208), 0.024, n=6)

    # Tiny steam/exhaust stack stub rising on top-right
    m.cyl(iron_lt, (0.026, 0.016, 0.196), (0.026, 0.016, 0.264), 0.018, n=6, r2=0.016, cap_mat=soot)

    # Tiny boxy rust-orange hopper/boiler mounted on the back-right (+X)
    m.bevel_box(hopper, (0.098, 0.020, 0.160), (0.060, 0.072, 0.074), bevel=0.008, top_mat=iron_lt)
    m.face(soot, [(0.129, -0.005, 0.135), (0.129, 0.045, 0.135), (0.129, 0.045, 0.185), (0.129, -0.005, 0.185)],
           normals=[(1.0, 0.0, 0.0)] * 4)

    # Prominent vertical spiral steel auger descending right down the center
    _auger(m.xf((0.0, -0.070, 0.0)), auger_lt, auger_dk, z_bot=0.0, z_top=0.176, r_bot=0.030, r_top=0.050)
    return m


# ---------------------------------------------------------------------------
# 5. electric-mining-drill
# ---------------------------------------------------------------------------

def electric_mining_drill() -> ItemModel:
    m = ItemModel("electric-mining-drill")
    teal = m.mat("teal", "#4c94ac", metallic=0.48, roughness=0.46, kind="painted")
    yellow = m.mat("yellow", "#e0bc20", metallic=0.18, roughness=0.48, kind="painted")
    iron_mid = m.mat("iron_mid", "#6e747a", metallic=0.78, roughness=0.48, kind="iron")
    iron_dk = m.mat("iron_dk", "#3e4248", metallic=0.74, roughness=0.58, kind="iron")
    auger_dk = m.mat("auger_dk", "#383440", metallic=0.84, roughness=0.42, kind="iron")
    auger_lt = m.mat("auger_lt", "#948a9a", metallic=0.60, roughness=0.40, kind="metal")

    # Side ground skids and heavy vertical A-frame support legs
    for sx in (-1.0, 1.0):
        lx = sx * 0.114
        # Horizontal foot skid rail at z=0
        m.box(iron_dk, (lx, 0.0, 0.009), (0.042, 0.196, 0.018))
        # Outer main vertical gantry pillar
        m.box(iron_mid, (lx, 0.0, 0.098), (0.028, 0.040, 0.172))
        # Angled front & rear A-frame triangle struts bracing the column
        m.beam(iron_dk, (lx, -0.078, 0.014), (lx, -0.008, 0.128), 0.020, 0.018)
        m.beam(iron_dk, (lx, 0.078, 0.014), (lx, 0.008, 0.128), 0.020, 0.018)
        # Shoulder bracket housing where gantry wings meet the side leg
        m.box(iron_dk, (lx, 0.0, 0.178), (0.038, 0.090, 0.034))

        # Overhead sloped steel-blue gantry wing beam
        wing_in = (sx * 0.032, 0.030, 0.232)
        wing_out = (sx * 0.122, 0.030, 0.196)
        m.beam(teal, wing_out, wing_in, 0.088, 0.042)
        # Faded safety-yellow top bumper rail crowning each sloped wing
        m.beam(yellow, add(wing_out, (0.0, 0.0, 0.025)), add(wing_in, (0.0, 0.0, 0.025)), 0.056, 0.018)

    # Central gunmetal gearbox housing & safety-yellow bridge crest
    m.bevel_box(iron_dk, (0.0, 0.034, 0.210), (0.092, 0.080, 0.068), bevel=0.010, top_mat=yellow)
    # Bright central vertical drive piston/shaft on the front gable face
    m.cyl(auger_lt, (0.0, -0.046, 0.176), (0.0, -0.046, 0.266), 0.014, n=8)
    m.box(yellow, (0.0, 0.034, 0.250), (0.072, 0.060, 0.018))

    # Rear tie bar uniting upper side legs for solid industrial stance
    m.beam(iron_dk, (-0.114, 0.046, 0.174), (0.114, 0.046, 0.174), 0.024, 0.024)

    # Vertical spiral steel drill auger hanging boldly in the center
    _auger(m.xf((0.0, -0.052, 0.0)), auger_lt, auger_dk, z_bot=0.0, z_top=0.182, r_bot=0.032, r_top=0.054)
    return m


# ---------------------------------------------------------------------------
# 6 & 7. assembling-machine-1 & assembling-machine-2
# ---------------------------------------------------------------------------

def _assembling_machine(
    name: str,
    shell_hex: str,
    rib_hex: str,
    trim_hex: str,
    gear_count: int,
) -> ItemModel:
    m = ItemModel(name)
    shell = m.mat("shell", shell_hex, metallic=0.42, roughness=0.52, kind="painted")
    rib = m.mat("rib", rib_hex, metallic=0.68, roughness=0.54, kind="iron")
    trim = m.mat("trim", trim_hex, metallic=0.76, roughness=0.48, kind="iron")
    deck_dk = m.mat("deck_dk", "#201c1a", metallic=0.35, roughness=0.80, kind="iron")
    plate = m.mat("plate", "#8c5632", metallic=0.48, roughness=0.54, kind="iron")
    bolt = m.mat("bolt", "#6c4830", metallic=0.72, roughness=0.46, kind="iron")
    gear_w = m.mat("gear_w", "#d8dadc", metallic=0.82, roughness=0.26, kind="metal")
    hole = m.mat("hole", "#181a1c", metallic=0.25, roughness=0.88, kind="iron")

    # Heavy square grounded base skirt
    m.box(trim, (0.0, 0.0, 0.009), (0.278, 0.278, 0.018))

    # Chunky chamfered/battered square armor casing
    _taper_box(m, shell, 0.018, 0.130, (0.268, 0.268), (0.236, 0.236), top_mat=deck_dk, bot_mat=trim)

    # Raised 4-sided rim frame surrounding the dark sunken top deck
    _rect_frame_z(m, trim, (0.238, 0.238), (0.204, 0.204), 0.128, 0.146, top_mat=shell)

    # Ribbed armor vertical buttresses on all 4 sloped faces (2 per side -> 3 panels/side)
    offsets = (-0.044, 0.044)
    for off in offsets:
        w = 0.010
        # Front (-Y)
        _sloped_quad_rib(
            m, rib,
            (off - w, -0.134, 0.018), (off + w, -0.134, 0.018),
            (off - w, -0.118, 0.130), (off + w, -0.118, 0.130),
            (0.0, -1.0, 0.14), 0.011,
        )
        # Back (+Y)
        _sloped_quad_rib(
            m, rib,
            (off + w, 0.134, 0.018), (off - w, 0.134, 0.018),
            (off + w, 0.118, 0.130), (off - w, 0.118, 0.130),
            (0.0, 1.0, 0.14), 0.011,
        )
        # Right (+X)
        _sloped_quad_rib(
            m, rib,
            (0.134, off - w, 0.018), (0.134, off + w, 0.018),
            (0.118, off - w, 0.130), (0.118, off + w, 0.130),
            (1.0, 0.0, 0.14), 0.011,
        )
        # Left (-X)
        _sloped_quad_rib(
            m, rib,
            (-0.134, off + w, 0.018), (-0.134, off - w, 0.018),
            (-0.118, off + w, 0.130), (-0.118, off - w, 0.130),
            (-1.0, 0.0, 0.14), 0.011,
        )

    # Dark recessed top deck floor with warm rust-iron 2x2 sub-plates
    m.face(
        deck_dk,
        [(-0.102, -0.102, 0.132), (0.102, -0.102, 0.132), (0.102, 0.102, 0.132), (-0.102, 0.102, 0.132)],
        normals=[Z] * 4,
    )
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            cx, cy = sx * 0.049, sy * 0.049
            m.face(
                plate,
                [(cx - 0.045, cy - 0.045, 0.134), (cx + 0.045, cy - 0.045, 0.134),
                 (cx + 0.045, cy + 0.045, 0.134), (cx - 0.045, cy + 0.045, 0.134)],
                normals=[Z] * 4,
            )

    if gear_count == 1:
        # EXACTLY 1 crisp white-grey gear sitting prominently top-left (-X, +Y)
        _crisp_gear(
            m, gear_w, hole,
            center=(-0.036, 0.036, 0.147),
            r_out=0.064, r_root=0.049, r_hole=0.023,
            thick=0.024, teeth=8, phase=0.0,
        )
        # 3 corner deck bolts filling the remaining 3 quadrants
        for bx, by in ((0.050, 0.050), (-0.050, -0.050), (0.050, -0.050)):
            _hex_bolt(m, bolt, bx, by, 0.134, 0.017, 0.014)
    elif gear_count == 2:
        # EXACTLY 2 crisp white-grey interlocking gears along the diagonal (-X,+Y) -> (+X,-Y)
        _crisp_gear(
            m, gear_w, hole,
            center=(-0.036, 0.036, 0.147),
            r_out=0.057, r_root=0.043, r_hole=0.020,
            thick=0.024, teeth=8, phase=0.0,
        )
        _crisp_gear(
            m, gear_w, hole,
            center=(0.036, -0.036, 0.147),
            r_out=0.057, r_root=0.043, r_hole=0.020,
            thick=0.024, teeth=8, phase=pi / 8.0,
        )
        # 2 corner deck bolts in the empty opposite quadrants
        for bx, by in ((0.058, 0.058), (-0.058, -0.058)):
            _hex_bolt(m, bolt, bx, by, 0.134, 0.015, 0.013)
    else:
        raise ValueError(f"Unsupported gear_count={gear_count}")

    return m


def assembling_machine_1() -> ItemModel:
    return _assembling_machine(
        "assembling-machine-1",
        shell_hex="#7a543c",
        rib_hex="#584a42",
        trim_hex="#404246",
        gear_count=1,
    )


def assembling_machine_2() -> ItemModel:
    return _assembling_machine(
        "assembling-machine-2",
        shell_hex="#3c5e82",
        rib_hex="#586e86",
        trim_hex="#3c4248",
        gear_count=2,
    )


BUILDERS = {
    "stone-furnace": stone_furnace,
    "steel-furnace": steel_furnace,
    "electric-furnace": electric_furnace,
    "burner-mining-drill": burner_mining_drill,
    "electric-mining-drill": electric_mining_drill,
    "assembling-machine-1": assembling_machine_1,
    "assembling-machine-2": assembling_machine_2,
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
            f"{name:24s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} "
            f"y_min={st['y_min']:.4f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
