"""Wave 2 Foundry PBR 3D items: Space Age Vulcanus & Fulgora materials (8 items).

Builds:
  - calcite
  - carbon
  - carbon-fiber
  - tungsten-ore
  - tungsten-carbide
  - tungsten-plate
  - scrap
  - holmium-ore

Pure Python + Pillow via `item_forge.py`. Run directly to export GLBs into
`model-packs/foundry/items/<name>.glb`.
"""
from __future__ import annotations

from math import cos, pi, radians, sin, sqrt, tau
from pathlib import Path
import random
import sys

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent.parent
OUT_DIR = REPO / "model-packs" / "foundry" / "items"

if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, O, Z, add, cross, dot, mul, rotate, sub, unit  # noqa: E402


# ---------------------------------------------------------------------------
# Shared geometry helpers (watertight outward-wound meshes)
# ---------------------------------------------------------------------------

def _bridge(target, mat, lo, hi, mat_list=None, uv_mode="quad"):
    """Connect two equal-length CCW loops with outward-wound quads."""
    n = len(lo)
    for i in range(n):
        j = (i + 1) % n
        m_use = mat_list[i] if mat_list is not None else mat
        if uv_mode == "strip":
            u0, u1 = i / n, (i + 1) / n
            uv = ((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0))
        else:
            uv = ((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0))
        target.face(m_use, [lo[i], lo[j], hi[j], hi[i]], uv=uv)


def _cap_fan(target, mat, ring, center, up=True):
    """Triangulate a planar or slightly cupped ring around `center`."""
    n = len(ring)
    c_uv = (0.5, 0.5)
    nrm = (0.0, 0.0, 1.0 if up else -1.0)
    for i in range(n):
        j = (i + 1) % n
        a0, a1 = tau * i / n, tau * j / n
        u0 = (0.5 + 0.45 * cos(a0), 0.5 + 0.45 * sin(a0))
        u1 = (0.5 + 0.45 * cos(a1), 0.5 + 0.45 * sin(a1))
        if up:
            target.face(mat, [ring[i], ring[j], center], uv=(u0, u1, c_uv), normals=[nrm, nrm, nrm])
        else:
            target.face(mat, [ring[j], ring[i], center], uv=(u1, u0, c_uv), normals=[nrm, nrm, nrm])


def _crystal_shard(
    target,
    base_mat,
    body_mat,
    tip_mat,
    origin,
    rot,
    r_base,
    h_body,
    h_tip,
    n=5,
    taper=0.78,
    asym=0.16,
    tip_off=(0.0, 0.0),
    seed=1,
    tip_alt_mat=None,
):
    """Faceted sharp pointed crystal shard rooted at local z=0, pointing toward +Z."""
    rng = random.Random(seed)
    xf = target.xf(origin=origin, rot=rot)
    phase = rng.uniform(0.0, tau)
    lo, hi = [], []
    for i in range(n):
        ang = phase + tau * i / n + rng.uniform(-0.14, 0.14)
        rr = r_base * (1.0 + rng.uniform(-asym, asym))
        sx, sy = cos(ang), sin(ang)
        lo.append((rr * sx, rr * sy, 0.0))
        hr = rr * taper * rng.uniform(0.90, 1.12)
        hz = h_body * rng.uniform(0.84, 1.16)
        hi.append((hr * sx, hr * sy, hz))
    apex = (tip_off[0], tip_off[1], h_body + h_tip)

    # Bottom cap (outward -Z)
    xf.face(base_mat, lo[::-1], normals=[(0.0, 0.0, -1.0)] * n)

    # Shaft quads
    for i in range(n):
        j = (i + 1) % n
        m_side = body_mat if (tip_alt_mat is None or i % 2 == 0) else base_mat
        xf.face(m_side, [lo[i], lo[j], hi[j], hi[i]], uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)))

    # Pointed faceted crown
    for i in range(n):
        j = (i + 1) % n
        m_top = tip_mat if (tip_alt_mat is None or i % 2 == 0) else tip_alt_mat
        xf.face(m_top, [hi[i], hi[j], apex], uv=((0.1, 0.1), (0.9, 0.1), (0.5, 0.9)))


def _angular_crystal_block(
    target,
    dark_mat,
    body_mat,
    bevel_mat,
    top_mat,
    origin,
    rot,
    rx,
    ry,
    h,
    bevel=0.011,
    n=6,
    tilt_x=0.0,
    tilt_y=0.0,
    seed=1,
):
    """Chunky bevelled flat-topped angular metallic crystal block (grounded at local z=0)."""
    rng = random.Random(seed)
    xf = target.xf(origin=origin, rot=rot)
    phase = rng.uniform(0.0, tau)
    pts_2d = []
    for i in range(n):
        ang = phase + tau * i / n + rng.uniform(-0.10, 0.10)
        sc = rng.uniform(0.86, 1.14)
        pts_2d.append((rx * sc * cos(ang), ry * sc * sin(ang)))

    def top_z(x, y, base_z):
        return base_z + x * tilt_x + y * tilt_y

    bot = [(x * 0.94, y * 0.94, 0.0) for x, y in pts_2d]
    mid_lo = [(x, y, min(h * 0.22, bevel * 0.9)) for x, y in pts_2d]
    mid_hi = [(x * 0.97, y * 0.97, top_z(x, y, max(h * 0.65, h - bevel))) for x, y in pts_2d]
    top_scale = max(0.42, 1.0 - bevel / max(0.025, min(rx, ry)))
    top = [(x * top_scale, y * top_scale, top_z(x * top_scale, y * top_scale, h)) for x, y in pts_2d]

    xf.face(dark_mat, bot[::-1], normals=[(0.0, 0.0, -1.0)] * n)
    _bridge(xf, dark_mat, bot, mid_lo)

    side_mats = [body_mat if i % 3 != 0 else dark_mat for i in range(n)]
    _bridge(xf, body_mat, mid_lo, mid_hi, mat_list=side_mats)

    bev_mats = [bevel_mat if i % 2 == 0 else top_mat for i in range(n)]
    _bridge(xf, bevel_mat, mid_hi, top, mat_list=bev_mats)

    xf.face(top_mat, top)


def _thick_ribbon(target, mat_top, mat_bot, mat_edge, spine_xz, width, thick, rot=O, origin=O, weave_mats=None, nw=1):
    """Extrude a smooth thick ribbon along a 2D polyline `(x, z)` centered on Y=0."""
    xf = target.xf(origin=origin, rot=rot)
    ns = len(spine_xz)
    half_w = width * 0.5
    half_t = thick * 0.5

    # Compute smooth normals along spine in XZ plane
    normals = []
    for i in range(ns):
        if i == 0:
            dx = spine_xz[1][0] - spine_xz[0][0]
            dz = spine_xz[1][1] - spine_xz[0][1]
        elif i == ns - 1:
            dx = spine_xz[-1][0] - spine_xz[-2][0]
            dz = spine_xz[-1][1] - spine_xz[-2][1]
        else:
            dx = spine_xz[i + 1][0] - spine_xz[i - 1][0]
            dz = spine_xz[i + 1][1] - spine_xz[i - 1][1]
        ln = sqrt(dx * dx + dz * dz) or 1.0
        # Normal pointing "up/left" when moving along +X: (-dz, dx)
        normals.append((-dz / ln, dx / ln))

    ys = [-half_w + width * k / nw for k in range(nw + 1)]
    top_grid = []
    bot_grid = []
    for i in range(ns):
        px, pz = spine_xz[i]
        nx, nz = normals[i]
        row_t, row_b = [], []
        for y in ys:
            row_t.append((px + nx * half_t, y, pz + nz * half_t))
            row_b.append((px - nx * half_t, y, pz - nz * half_t))
        top_grid.append(row_t)
        bot_grid.append(row_b)

    # Top face (normal ~ +n; with tangent T=(dx,0,dz), Y=(0,1,0), cross(Y, T) = (dz,0,-dx) = -n,
    # so cross(T, Y) = (-dz, 0, dx) = +n! Thus quad [t[i][k], t[i+1][k], t[i+1][k+1], t[i][k+1]] is CCW outward.)
    for i in range(ns - 1):
        for k in range(nw):
            m_use = mat_top
            if weave_mats is not None:
                m_use = weave_mats[(i + k) % len(weave_mats)]
            xf.face(
                m_use,
                [top_grid[i][k], top_grid[i + 1][k], top_grid[i + 1][k + 1], top_grid[i][k + 1]],
                uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)),
            )

    # Bottom face (single strip or nw=1 fast winding for lower tris; outward = -n)
    for i in range(ns - 1):
        xf.face(
            mat_bot,
            [bot_grid[i][nw], bot_grid[i + 1][nw], bot_grid[i + 1][0], bot_grid[i][0]],
            uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)),
        )

    # Side walls at Y = -half_w (outward -Y) and Y = +half_w (outward +Y)
    for i in range(ns - 1):
        # -Y edge: cross(T, +n) = cross((dx,0,dz), (-dz,0,dx)) = (0, -(dx^2+dz^2), 0) = -Y
        xf.face(
            mat_edge,
            [bot_grid[i][0], bot_grid[i + 1][0], top_grid[i + 1][0], top_grid[i][0]],
            uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)),
        )
        # +Y edge: opposite winding
        xf.face(
            mat_edge,
            [top_grid[i][nw], top_grid[i + 1][nw], bot_grid[i + 1][nw], bot_grid[i][nw]],
            uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)),
        )

    # Start cap (outward -T): [bot[0][0], top[0][0], top[0][nw], bot[0][nw]]
    xf.face(
        mat_edge,
        [bot_grid[0][0], top_grid[0][0], top_grid[0][nw], bot_grid[0][nw]],
        uv=((0.0, 0.0), (0.0, 1.0), (1.0, 1.0), (1.0, 0.0)),
    )
    # End cap (outward +T)
    xf.face(
        mat_edge,
        [bot_grid[-1][nw], top_grid[-1][nw], top_grid[-1][0], bot_grid[-1][0]],
        uv=((0.0, 0.0), (0.0, 1.0), (1.0, 1.0), (1.0, 0.0)),
    )


def _rounded_triangle_ring(r_tri, corner_r, z, per_corner=4):
    """CCW rounded equilateral triangle loop in XY plane (12 vertices when per_corner=4)."""
    pts = []
    # Three corner arc centers at 90, 210, 330 deg
    inner_r = max(0.005, r_tri - corner_r)
    for k in range(3):
        base_ang = radians(90.0 + 120.0 * k)
        cx, cy = inner_r * cos(base_ang), inner_r * sin(base_ang)
        start_ang = base_ang - radians(60.0)
        span_ang = radians(120.0)
        for s in range(per_corner):
            t = s / (per_corner - 1) if per_corner > 1 else 0.5
            a = start_ang + span_ang * t
            pts.append((cx + corner_r * cos(a), cy + corner_r * sin(a), z))
    return pts


def _partial_gear(target, mat, center, r_out, r_root, r_in, thick, start_ang, end_ang, teeth=4, rot=O):
    """Broken partial toothed gear arc lying in local XY, thickness along local Z."""
    xf = target.xf(origin=center, rot=rot)
    hz = thick * 0.5
    steps = teeth * 4
    span = end_ang - start_ang
    outer = []
    inner = []
    for i in range(steps + 1):
        a = start_ang + span * (i / steps)
        rr = r_out if (i % 4) in (1, 2) else r_root
        outer.append((rr * cos(a), rr * sin(a)))
        inner.append((r_in * cos(a), r_in * sin(a)))

    lo_o = [(x, y, -hz) for x, y in outer]
    hi_o = [(x, y, hz) for x, y in outer]
    lo_i = [(x, y, -hz) for x, y in inner]
    hi_i = [(x, y, hz) for x, y in inner]

    for i in range(steps):
        j = i + 1
        # Outer rim wall
        xf.face(mat, [lo_o[i], lo_o[j], hi_o[j], hi_o[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        # Inner bore wall
        xf.face(mat, [lo_i[j], lo_i[i], hi_i[i], hi_i[j]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        # Top face (+Z)
        xf.face(mat, [hi_o[i], hi_o[j], hi_i[j], hi_i[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        # Bottom face (-Z)
        xf.face(mat, [lo_i[i], lo_i[j], lo_o[j], lo_o[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))

    # Snapped break end caps
    xf.face(mat, [lo_i[0], lo_o[0], hi_o[0], hi_i[0]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    xf.face(mat, [lo_o[-1], lo_i[-1], hi_i[-1], hi_o[-1]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


# ---------------------------------------------------------------------------
# Item builders (8 items)
# ---------------------------------------------------------------------------

def calcite():
    """Three separate clumps of chunky grey-white crystal points, as the icon's."""
    m = ItemModel("calcite")
    m_hi = m.mat("bright", "#e2e2e0", metallic=0.0, roughness=0.78, kind="rock")
    m_pale = m.mat("pale", "#c4c4c2", metallic=0.0, roughness=0.82, kind="rock")
    m_mid = m.mat("mid", "#a2a2a0", metallic=0.0, roughness=0.84, kind="rock")
    m_shd = m.mat("shadow", "#7c7c7c", metallic=0.0, roughness=0.86, kind="rock")

    # Each clump: a fat leaning point with two smaller ones against it.
    clumps = (
        ((-0.064, 0.030), 205.0, 301),
        ((0.066, 0.042), 62.0, 302),
        ((0.018, -0.062), 318.0, 303),
    )
    for (cx, cy), heading, seed in clumps:
        h = radians(heading)
        ux, uy = cos(h), sin(h)
        m.rock(m_shd, (cx, cy, 0.018), (0.050, 0.044, 0.030), seed=seed, segs=6, rings=2,
               flat_bottom=True, mat_top=m_mid)
        points = (
            # (along, across, lean_deg, turn_deg, r_base, h_body, h_tip)
            (-0.012, 0.000, 48.0, 0.0, 0.045, 0.044, 0.048),
            (-0.004, 0.026, 62.0, 30.0, 0.029, 0.034, 0.038),
            (-0.006, -0.026, 56.0, -34.0, 0.029, 0.030, 0.036),
        )
        for i, (al, ac, lean, turn, rb, hb, ht) in enumerate(points):
            d = h + radians(turn)
            _crystal_shard(
                m, m_mid, m_pale, m_hi,
                (cx + al * ux - ac * uy, cy + al * uy + ac * ux, 0.014),
                (radians(-lean) * sin(d), radians(lean) * cos(d), 0.0),
                rb, hb, ht, n=5, taper=0.72, asym=0.22, tip_off=(0.004 * ux, 0.004 * uy),
                seed=seed * 5 + i, tip_alt_mat=m_mid,
            )
    return m


def carbon():
    """Single chunky chamfered dark charcoal hexagonal graphite block."""
    m = ItemModel("carbon")
    m_dark = m.mat("dark", "#252527", metallic=0.0, roughness=0.84, kind="rock")
    m_wall = m.mat("wall", "#3a3a3c", metallic=0.0, roughness=0.78, kind="rock")
    m_wall_hi = m.mat("wall_hi", "#47474a", metallic=0.0, roughness=0.78, kind="rock")
    m_rim = m.mat("rim", "#66666a", metallic=0.0, roughness=0.76, kind="rock")
    m_rim_hi = m.mat("rim_hi", "#8e8e92", metallic=0.0, roughness=0.76, kind="rock")

    # 12-vertex chamfered hexagon with subtle organic graphite edge variation
    rng = random.Random(77)
    r_hex = 0.118
    corner_chamfer = 0.019
    inner_r = r_hex - corner_chamfer
    base_xy = []
    for k in range(6):
        ang = radians(14.0 + 60.0 * k)
        jitter = rng.uniform(0.955, 1.045)
        cx, cy = inner_r * jitter * cos(ang), inner_r * jitter * sin(ang)
        for off_deg in (-22.0, 22.0):
            a = ang + radians(off_deg)
            base_xy.append((cx + corner_chamfer * cos(a), cy + corner_chamfer * sin(a)))

    def ring_at(scale, z, rim_jitter=0.0):
        out = []
        for i, (x, y) in enumerate(base_xy):
            jz = rim_jitter * (1.0 if (i % 3 == 0) else -0.5) if rim_jitter else 0.0
            out.append((x * scale, y * scale, z + jz))
        return out

    r_bot = ring_at(0.90, 0.000)
    r_b1 = ring_at(0.99, 0.010)
    r_mid = ring_at(1.015, 0.046, rim_jitter=0.002)
    r_t0 = ring_at(0.985, 0.082, rim_jitter=0.002)
    r_t1 = ring_at(0.905, 0.098, rim_jitter=0.0025)
    r_rim_in = ring_at(0.800, 0.102, rim_jitter=0.002)
    r_well = ring_at(0.560, 0.104, rim_jitter=0.004)

    n = len(base_xy)
    _cap_fan(m, m_dark, r_bot, (0.0, 0.0, 0.000), up=False)
    _bridge(m, m_dark, r_bot, r_b1)
    _bridge(m, m_wall, r_b1, r_mid, mat_list=[m_wall if i % 2 == 0 else m_dark for i in range(n)])
    _bridge(m, m_wall, r_mid, r_t0, mat_list=[m_wall_hi if i in (0, 1, 2, 10, 11) else m_wall for i in range(n)])
    _bridge(m, m_rim, r_t0, r_t1, mat_list=[m_rim_hi if i % 2 == 0 else m_rim for i in range(n)])
    _bridge(m, m_rim_hi, r_t1, r_rim_in, mat_list=[m_rim_hi if i in (0, 1, 2, 3, 10, 11) else m_rim for i in range(n)])
    _bridge(m, m_wall, r_rim_in, r_well, mat_list=[m_wall if i % 3 else m_wall_hi for i in range(n)])
    _cap_fan(m, m_wall, r_well, (0.008, -0.006, 0.108), up=True)

    return m


def carbon_fiber():
    """Rolled woven dark slate-grey carbon fabric mat with hollow end scroll & draped tail."""
    m = ItemModel("carbon-fiber")
    m_core = m.mat("core", "#303236", metallic=0.05, roughness=0.78, kind="rubber")
    m_dark = m.mat("dark", "#62666c", metallic=0.10, roughness=0.66, kind="painted")
    m_mid = m.mat("mid", "#8a8e94", metallic=0.14, roughness=0.56, kind="painted")
    m_light = m.mat("light", "#b4b8be", metallic=0.18, roughness=0.46, kind="painted")
    m_edge = m.mat("edge", "#c8ccd2", metallic=0.18, roughness=0.50, kind="painted")

    # Build spiral scroll centered around (-0.068, 0.049) transitioning over top into flat draped tail
    cx, cz = -0.068, 0.048
    spine = []
    # Spiral from inner hollow start (t=0) outward ~1.62 turns clockwise to top tangent (~95 deg)
    n_spiral = 14
    th_start = radians(95.0) - 1.58 * tau
    th_end = radians(84.0)
    r_inner = 0.017
    r_outer = 0.045
    for i in range(n_spiral):
        t = i / (n_spiral - 1)
        th = th_start + (th_end - th_start) * t
        r = r_inner + (r_outer - r_inner) * t
        # Reverse so increasing index winds outward clockwise from inside up over top
        spine.append((cx + r * cos(th), cz + r * sin(th)))

    # Smooth tangent drape tail extending down-right from top of roll onto floor (z ~ 0.004)
    tail_pts = [
        (-0.036, 0.090),
        (-0.008, 0.079),
        (0.022, 0.056),
        (0.052, 0.028),
        (0.082, 0.010),
        (0.112, 0.006),
        (0.132, 0.009),
    ]
    spine.extend(tail_pts)

    weave_cycle = (m_dark, m_light, m_mid, m_dark, m_mid, m_light)
    _thick_ribbon(
        m,
        m_mid,
        m_mid,
        m_edge,
        spine,
        width=0.172,
        thick=0.0075,
        rot=(0.0, 0.0, radians(32.0)),
        origin=O,
        weave_mats=weave_cycle,
        nw=5,
    )

    return m


def tungsten_ore():
    """Cluster of 3 chunky angular deep violet-purple metallic crystal blocks."""
    m = ItemModel("tungsten-ore")
    m_deep = m.mat("deep", "#2c2448", metallic=0.45, roughness=0.52, kind="metal")
    m_dark = m.mat("dark", "#3e3363", metallic=0.45, roughness=0.50, kind="metal")
    m_body = m.mat("body", "#524478", metallic=0.45, roughness=0.48, kind="metal")
    m_hi = m.mat("hi", "#7868a8", metallic=0.45, roughness=0.44, kind="metal")
    m_glint = m.mat("glint", "#9682c4", metallic=0.45, roughness=0.40, kind="metal")

    # Block 1: Tall left-rear stepped monolith + fused shoulder crystal
    _angular_crystal_block(
        m, m_deep, m_body, m_hi, m_glint,
        (-0.056, 0.032, 0.0), (radians(4), radians(-6), radians(18)),
        rx=0.056, ry=0.052, h=0.150, bevel=0.014, n=6, tilt_x=0.18, tilt_y=-0.12, seed=301,
    )
    _angular_crystal_block(
        m, m_deep, m_dark, m_body, m_hi,
        (-0.088, 0.000, 0.0), (radians(6), radians(-10), radians(42)),
        rx=0.034, ry=0.030, h=0.098, bevel=0.009, n=5, tilt_x=0.12, tilt_y=0.14, seed=302,
    )

    # Block 2: Chunky front-right tilted crystal pillar + fused flank step
    _angular_crystal_block(
        m, m_deep, m_body, m_hi, m_glint,
        (0.058, -0.044, 0.0), (radians(-10), radians(14), radians(-26)),
        rx=0.052, ry=0.046, h=0.128, bevel=0.013, n=6, tilt_x=-0.20, tilt_y=0.10, seed=303,
    )
    _angular_crystal_block(
        m, m_deep, m_dark, m_hi, m_hi,
        (0.022, -0.056, 0.0), (radians(-10), radians(6), radians(15)),
        rx=0.030, ry=0.028, h=0.078, bevel=0.008, n=5, tilt_x=-0.15, tilt_y=-0.10, seed=304,
    )

    # Block 3: Broad rear-right stepped block + fused crystal buttress
    _angular_crystal_block(
        m, m_deep, m_dark, m_body, m_hi,
        (0.054, 0.052, 0.0), (radians(-6), radians(8), radians(54)),
        rx=0.050, ry=0.044, h=0.112, bevel=0.012, n=6, tilt_x=0.16, tilt_y=0.16, seed=305,
    )
    _angular_crystal_block(
        m, m_deep, m_body, m_hi, m_glint,
        (0.020, 0.038, 0.0), (radians(2), radians(-4), radians(-12)),
        rx=0.032, ry=0.030, h=0.088, bevel=0.009, n=5, tilt_x=-0.10, tilt_y=-0.12, seed=306,
    )

    return m


def tungsten_carbide():
    """Single crisp solid chamfered triangular dark violet-silver block (NO hole)."""
    m = ItemModel("tungsten-carbide")
    m_dark = m.mat("dark", "#413950", metallic=0.55, roughness=0.46, kind="metal")
    m_side = m.mat("side", "#584f6a", metallic=0.55, roughness=0.44, kind="metal")
    m_top = m.mat("top", "#6e6480", metallic=0.55, roughness=0.42, kind="metal")
    m_rim = m.mat("rim", "#9a90aa", metallic=0.55, roughness=0.38, kind="metal")
    m_glint = m.mat("glint", "#b8aec8", metallic=0.55, roughness=0.35, kind="metal")

    xf = m.xf(rot=(0.0, 0.0, radians(16.0)))
    r_bot = _rounded_triangle_ring(0.138, 0.020, 0.000, per_corner=4)
    r_b1 = _rounded_triangle_ring(0.148, 0.022, 0.011, per_corner=4)
    r_mid = _rounded_triangle_ring(0.147, 0.022, 0.044, per_corner=4)
    r_t0 = _rounded_triangle_ring(0.143, 0.021, 0.066, per_corner=4)
    r_t1 = _rounded_triangle_ring(0.126, 0.018, 0.082, per_corner=4)
    r_lip = _rounded_triangle_ring(0.114, 0.016, 0.082, per_corner=4)
    r_in = _rounded_triangle_ring(0.106, 0.015, 0.075, per_corner=4)

    n = len(r_bot)
    _cap_fan(xf, m_dark, r_bot, (0.0, 0.0, 0.000), up=False)
    _bridge(xf, m_dark, r_bot, r_b1)
    _bridge(xf, m_side, r_b1, r_mid, mat_list=[m_side if i % 4 != 0 else m_dark for i in range(n)])
    _bridge(xf, m_side, r_mid, r_t0)
    _bridge(xf, m_rim, r_t0, r_t1, mat_list=[m_glint if i in (0, 1, 2, 3, 10, 11) else m_rim for i in range(n)])
    _bridge(xf, m_rim, r_t1, r_lip)
    _bridge(xf, m_dark, r_lip, r_in)
    _cap_fan(xf, m_top, r_in, (0.0, 0.0, 0.075), up=True)

    return m


def tungsten_plate():
    """Sleek dark violet-grey U-channel steel bar with parallel flanged side walls."""
    m = ItemModel("tungsten-plate")
    m_deep = m.mat("deep", "#3a3142", metallic=0.85, roughness=0.48, kind="metal")
    m_trough = m.mat("trough", "#544860", metallic=0.85, roughness=0.44, kind="metal")
    m_body = m.mat("body", "#6a5c76", metallic=0.85, roughness=0.42, kind="metal")
    m_flange = m.mat("flange", "#8d7e9c", metallic=0.85, roughness=0.38, kind="metal")
    m_edge = m.mat("edge", "#b4a4c4", metallic=0.85, roughness=0.34, kind="metal")

    xf = m.xf(rot=(0.0, 0.0, radians(-30.0)))

    # U-channel cross-section in (y, z), CCW viewed from +X
    # Width = 0.136 (+/-0.068), total height = 0.074, floor top = 0.028, trough inner half-width = 0.036
    profile = [
        (-0.060, 0.000),  # 0: bottom-left bevel start
        (0.060, 0.000),   # 1: bottom-right bevel start
        (0.068, 0.009),   # 2: bottom-right bevel end
        (0.068, 0.021),   # 3: lower right outer flange lip
        (0.062, 0.026),   # 4: outer right step in
        (0.062, 0.064),   # 5: right outer wall top
        (0.055, 0.074),   # 6: right top outer bevel
        (0.041, 0.074),   # 7: right top rail inner edge
        (0.035, 0.066),   # 8: right top inner bevel
        (0.032, 0.032),   # 9: right inner wall bottom
        (0.026, 0.027),   # 10: right inner floor fillet
        (-0.026, 0.027),  # 11: left inner floor fillet
        (-0.032, 0.032),  # 12: left inner wall bottom
        (-0.035, 0.066),  # 13: left top inner bevel
        (-0.041, 0.074),  # 14: left top rail inner edge
        (-0.055, 0.074),  # 15: left top outer bevel
        (-0.062, 0.064),  # 16: left outer wall top
        (-0.062, 0.026),  # 17: outer left step in
        (-0.068, 0.021),  # 18: lower left outer flange lip
        (-0.068, 0.009),  # 19: bottom-left bevel end
    ]
    seg_mats = [
        m_deep,    # 0->1 bottom flat
        m_deep,    # 1->2 bottom-right bevel
        m_body,    # 2->3 right flange vertical
        m_flange,  # 3->4 right flange step
        m_body,    # 4->5 right outer wall
        m_edge,    # 5->6 right outer top bevel
        m_edge,    # 6->7 right rail flat top
        m_flange,  # 7->8 right inner top bevel
        m_deep,    # 8->9 right inner trough wall
        m_deep,    # 9->10 right inner fillet
        m_trough,  # 10->11 flat trough floor
        m_deep,    # 11->12 left inner fillet
        m_deep,    # 12->13 left inner trough wall
        m_flange,  # 13->14 left inner top bevel
        m_edge,    # 14->15 left rail flat top
        m_edge,    # 15->16 left outer top bevel
        m_body,    # 16->17 left outer wall
        m_flange,  # 17->18 left flange step
        m_body,    # 18->19 left flange vertical
        m_deep,    # 19->0 bottom-left bevel
    ]

    # End-chamfered extrusion along local X: total length 0.268
    xs = [(-0.134, 0.96), (-0.128, 1.00), (0.128, 1.00), (0.134, 0.96)]
    rings = []
    for x, sc in xs:
        ring = []
        for py, pz in profile:
            # Keep bottom grounded at z=0.0 even when chamfered
            cz = pz if pz <= 0.001 else 0.036 + (pz - 0.036) * sc
            ring.append((x, py * sc, max(0.0, cz)))
        rings.append(ring)

    n = len(profile)
    for b in range(len(rings) - 1):
        r0, r1 = rings[b], rings[b + 1]
        for i in range(n):
            j = (i + 1) % n
            # Profile is CCW in (y, z) viewed from +X: cross(next-cur, r1-r0) points outward.
            # On bottom (0->1, +Y): cross(+Y, +X) = -Z (outward).
            xf.face(seg_mats[i], [r0[i], r0[j], r1[j], r1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))

    # End caps with concave=True (clean U-shape ear-clipping)
    xf.face(m_body, rings[-1], normals=[(1.0, 0.0, 0.0)] * n, concave=True)
    xf.face(m_body, rings[0][::-1], normals=[(-1.0, 0.0, 0.0)] * n, concave=True)

    return m


def scrap():
    """Tangled Fulgora salvage pile: rusted plates, blue-gold circuit shard, broken copper gear."""
    m = ItemModel("scrap")
    m_char = m.mat("charcoal", "#242122", metallic=0.10, roughness=0.88, kind="rock")
    m_iron = m.mat("iron_dark", "#483a36", metallic=0.62, roughness=0.68, kind="iron")
    m_rust = m.mat("rust", "#7a4834", metallic=0.35, roughness=0.78, kind="iron")
    m_red = m.mat("rust_red", "#943b2d", metallic=0.28, roughness=0.62, kind="painted")
    m_steel = m.mat("steel", "#68666a", metallic=0.76, roughness=0.48, kind="metal")
    m_copper = m.mat("copper", "#ba7040", metallic=0.82, roughness=0.40, kind="metal")
    m_pcb = m.mat("pcb_blue", "#2d5594", metallic=0.16, roughness=0.46, kind="painted")
    m_gold = m.mat("gold", "#d8a634", metallic=0.84, roughness=0.34, kind="metal")
    m_cream = m.mat("cream", "#9a826c", metallic=0.18, roughness=0.68, kind="iron")

    # A dark heap; a grey bar standing at the back, a red casing leaning on the right, the
    # blue circuit plate leaning on the left, broken dark parts at the front.
    m.rock(m_char, (-0.004, 0.000, 0.022), (0.108, 0.096, 0.036), seed=401, segs=7, rings=3,
           flat_bottom=True, mat_top=m_iron)
    bar = m.xf(origin=(-0.010, 0.064, 0.088), rot=(radians(-14), radians(8), radians(10)))
    bar.bevel_box(m_steel, (0.0, 0.0, 0.0), (0.056, 0.042, 0.150), bevel=0.010)

    red = m.xf(origin=(0.052, 0.008, 0.078), rot=(radians(34), radians(22), radians(-18)))
    red.bevel_box(m_red, (0.0, 0.0, 0.0), (0.082, 0.112, 0.022), bevel=0.008)
    for dy in (-0.024, 0.020):
        red.box(m_gold, (0.002, dy, 0.012), (0.060, 0.008, 0.004), rot=(0.0, 0.0, radians(18)))

    pcb = m.xf(origin=(-0.056, -0.014, 0.062), rot=(radians(30), radians(-20), radians(16)))
    pcb.bevel_box(m_pcb, (0.0, 0.0, 0.0), (0.096, 0.082, 0.018), bevel=0.006)
    pcb.box(m_gold, (-0.020, 0.006, 0.011), (0.010, 0.056, 0.004))
    pcb.box(m_gold, (0.012, -0.012, 0.011), (0.052, 0.010, 0.004))
    pcb.box(m_gold, (0.016, 0.020, 0.011), (0.036, 0.008, 0.004))

    _partial_gear(
        m, m_copper,
        center=(0.040, -0.060, 0.030),
        r_out=0.042, r_root=0.032, r_in=0.020,
        thick=0.015,
        start_ang=radians(-125.0), end_ang=radians(85.0),
        teeth=4,
        rot=(radians(30), radians(-14), radians(-18)),
    )
    m.cyl(m_steel, (-0.090, -0.050, 0.014), (-0.010, -0.078, 0.034), 0.011, n=6, caps=True)
    m.box(m_cream, (-0.030, -0.050, 0.042), (0.048, 0.030, 0.014), rot=(radians(24), radians(-12), radians(-28)))
    m.box(m_char, (0.004, -0.088, 0.016), (0.050, 0.030, 0.028), rot=(radians(-10), radians(14), radians(28)))

    return m


def _holmium_chunk(target, m_dark, m_crust, m_hi, m_frac, m_vein, origin, rot, radii, seed):
    """Jagged mineral chunk with nested glowing magenta-pink crystal vein shards emerging from top cleft."""
    xf = target.xf(origin=origin, rot=rot)
    rx, ry, rz = radii
    rng = random.Random(seed)
    segs = 7
    rings = 3
    p1, p2 = rng.uniform(0.0, tau), rng.uniform(0.0, tau)
    rows = []
    for ir in range(rings):
        t = (ir + 0.5) / rings
        phi = -0.45 * pi + 0.88 * pi * t
        row = []
        for s in range(segs):
            ang = tau * s / segs + rng.uniform(-0.15, 0.15)
            rad_n = 0.78 + 0.22 * sin(2 * ang + p1) + 0.14 * cos(3 * ang - p2 + t * 1.8) + rng.uniform(-0.09, 0.09)
            cr = cos(phi) * rad_n
            sz = sin(phi) * rng.uniform(0.86, 1.12)
            # Carve a natural fractured notch on the +X/+Z top-inner face so the magenta vein sits embedded inside
            if ir == rings - 1 and cos(ang) > 0.15:
                sz *= 0.68
            if sz < -0.56:
                sz = -0.56
            row.append((cr * rx * cos(ang), cr * ry * sin(ang), (sz + 0.56) * rz))
        rows.append(row)

    p_bot = (0.0, 0.0, 0.0)
    p_top = (-0.18 * rx, 0.0, 1.46 * rz)

    for ir in range(rings - 1):
        r0, r1 = rows[ir], rows[ir + 1]
        for s in range(segs):
            s2 = (s + 1) % segs
            m_use = m_crust if ir == 1 else m_dark
            if ir == 1 and s in (0, 6):
                m_use = m_frac
            xf.face(m_use, [r0[s], r0[s2], r1[s2], r1[s]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))

    for s in range(segs):
        s2 = (s + 1) % segs
        xf.face(m_dark, [rows[0][s2], rows[0][s], p_bot], uv=((0.8, 0.3), (0.2, 0.3), (0.5, 0.1)))
        m_cap = m_frac if s in (0, 6, 1) else (m_hi if s in (2, 3) else m_crust)
        xf.face(m_cap, [rows[-1][s], rows[-1][s2], p_top], uv=((0.2, 0.7), (0.8, 0.7), (0.5, 0.9)))

    # Embedded bold glowing magenta-pink crystalline vein cluster emerging from the fractured notch
    _crystal_shard(
        xf, m_frac, m_vein, m_vein,
        (0.18 * rx, -0.05 * ry, 0.48 * rz),
        (radians(14), radians(44), radians(-10)),
        r_base=0.34 * min(rx, ry), h_body=0.58 * rz, h_tip=0.46 * rz,
        n=5, taper=0.78, asym=0.14, tip_off=(0.005, 0.0), seed=seed + 11,
    )
    _crystal_shard(
        xf, m_frac, m_vein, m_vein,
        (0.06 * rx, 0.20 * ry, 0.54 * rz),
        (radians(-26), radians(32), radians(24)),
        r_base=0.28 * min(rx, ry), h_body=0.50 * rz, h_tip=0.40 * rz,
        n=4, taper=0.72, asym=0.14, tip_off=(0.0, 0.004), seed=seed + 23,
    )
    _crystal_shard(
        xf, m_frac, m_vein, m_vein,
        (-0.08 * rx, -0.14 * ry, 0.68 * rz),
        (radians(22), radians(16), radians(-35)),
        r_base=0.24 * min(rx, ry), h_body=0.42 * rz, h_tip=0.34 * rz,
        n=4, taper=0.70, asym=0.12, tip_off=(-0.003, -0.002), seed=seed + 37,
    )


def holmium_ore():
    """Five separate rounded mauve lumps, broken faces showing pink, as the icon's."""
    m = ItemModel("holmium-ore")
    m_dark = m.mat("crust_dark", "#6a4650", metallic=0.0, roughness=0.88, kind="rock")
    m_crust = m.mat("crust", "#96626e", metallic=0.0, roughness=0.84, kind="rock")
    m_hi = m.mat("crust_hi", "#c08c98", metallic=0.0, roughness=0.80, kind="rock")
    m_frac = m.mat("fracture", "#d0507c", metallic=0.05, roughness=0.44, kind="rock")
    m_pink = m.mat("pink", "#ee8aa8", metallic=0.0, roughness=0.40, kind="rock")

    lumps = (
        # (x, y, radii, seed, side, top)
        (-0.058, 0.068, (0.050, 0.038, 0.042), 601, m_frac, m_pink),
        (0.050, 0.064, (0.050, 0.046, 0.050), 602, m_crust, m_pink),
        (-0.038, -0.004, (0.044, 0.038, 0.036), 603, m_frac, m_pink),
        (0.062, -0.036, (0.054, 0.048, 0.046), 604, m_crust, m_frac),
        (-0.050, -0.070, (0.052, 0.036, 0.034), 605, m_crust, m_frac),
    )
    for x, y, radii, seed, side, top in lumps:
        m.rock(side, (x, y, radii[2] * 0.58), radii, seed=seed, segs=7, rings=3, flat_bottom=True, mat_top=top)
        # A second, smaller knob roughens the outline.
        m.rock(m_crust, (x + radii[0] * 0.45, y - radii[1] * 0.2, radii[2] * 0.62),
               (radii[0] * 0.5, radii[1] * 0.55, radii[2] * 0.55), seed=seed + 50, segs=5, rings=2,
               flat_bottom=True, mat_top=m_hi)
    return m


BUILDERS = {
    "calcite": calcite,
    "carbon": carbon,
    "carbon-fiber": carbon_fiber,
    "tungsten-ore": tungsten_ore,
    "tungsten-carbide": tungsten_carbide,
    "tungsten-plate": tungsten_plate,
    "scrap": scrap,
    "holmium-ore": holmium_ore,
}


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        model = fn()
        out_path = OUT_DIR / f"{name}.glb"
        st = model.save(out_path)
        sx, sz, h = st["size"]
        print(
            f"{name:20s} tris={st['tris']:3d}  mats={st['mats']}  "
            f"swatches={st['swatches']:2d}  size={sx:.3f}x{sz:.3f}x{h:.3f}  "
            f"y_min={st['y_min']:.4f}  -> {out_path}"
        )


if __name__ == "__main__":
    main()
