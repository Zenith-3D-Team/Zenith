"""Wave 3 Foundry PBR 3D items: 4 chunky tile cubes.

Exports Factorio 2.1 / Space Age placeable foundation/tile cubes into
model-packs/foundry/items/:
  - landfill
  - space-platform-foundation
  - foundation
  - ice-platform
"""
from __future__ import annotations

import math
from pathlib import Path
import random
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, Z, add, basis, length, mul, rotate, sub  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


def _square_ring_pts(half_w: float, z: float, segs: int = 4) -> list[tuple[float, float, float]]:
    """CCW perimeter ring around a square centred at (0, 0) at height z (4 * segs verts)."""
    pts: list[tuple[float, float, float]] = []
    # Front (y = -h, x: -h -> +h)
    for i in range(segs):
        t = i / segs
        pts.append((-half_w + 2.0 * half_w * t, -half_w, z))
    # Right (x = +h, y: -h -> +h)
    for i in range(segs):
        t = i / segs
        pts.append((half_w, -half_w + 2.0 * half_w * t, z))
    # Back (y = +h, x: +h -> -h)
    for i in range(segs):
        t = i / segs
        pts.append((half_w - 2.0 * half_w * t, half_w, z))
    # Left (x = -h, y: +h -> -h)
    for i in range(segs):
        t = i / segs
        pts.append((-half_w, half_w - 2.0 * half_w * t, z))
    return pts


def _open_bevel_pad(
    m: ItemModel,
    side_mat: str,
    bevel_mat: str,
    top_mat: str,
    center_xy: tuple[float, float],
    size_xy: tuple[float, float],
    z0: float,
    z1: float,
    bevel_xy: float = 0.008,
    bevel_z: float = 0.009,
    jitter: float = 0.0,
    rng: random.Random | None = None,
    yaw: float = 0.0,
) -> None:
    """Raised chamfered pad with open bottom (18 tris: 4 sides, 4 bevels, 1 top)."""
    cx, cy = center_xy
    hx, hy = size_xy[0] * 0.5, size_xy[1] * 0.5
    bx = min(bevel_xy, hx * 0.42)
    by = min(bevel_xy, hy * 0.42)
    zm = max(z0 + 0.002, z1 - bevel_z)

    def _j(scale: float = 1.0) -> float:
        return rng.uniform(-jitter * scale, jitter * scale) if (rng and jitter > 0.0) else 0.0

    corners = [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)]
    bot, mid, top = [], [], []
    for sx, sy in corners:
        jx, jy = _j(), _j()
        jz_top = _j(0.45)
        bp = (sx * hx + jx, sy * hy + jy, z0)
        mp = (sx * hx + jx * 0.85, sy * hy + jy * 0.85, zm + jz_top * 0.6)
        tp = (sx * (hx - bx) + jx * 0.55, sy * (hy - by) + jy * 0.55, z1 + jz_top)
        if yaw:
            bp = rotate(bp, (0.0, 0.0, yaw))
            mp = rotate(mp, (0.0, 0.0, yaw))
            tp = rotate(tp, (0.0, 0.0, yaw))
        bot.append(add((cx, cy, 0.0), bp))
        mid.append(add((cx, cy, 0.0), mp))
        top.append(add((cx, cy, 0.0), tp))

    for i in range(4):
        j = (i + 1) % 4
        m.face(side_mat, [bot[i], bot[j], mid[j], mid[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        m.face(bevel_mat, [mid[i], mid[j], top[j], top[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(top_mat, top, uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _open_box(m: ItemModel, mat: str, center, size, top_mat: str | None = None, bottom: bool = False) -> None:
    """Axis-aligned box omitting buried bottom (and optional top) faces."""
    cx, cy, cz = center
    hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
    bot = [
        (cx - hx, cy - hy, cz - hz),
        (cx + hx, cy - hy, cz - hz),
        (cx + hx, cy + hy, cz - hz),
        (cx - hx, cy + hy, cz - hz),
    ]
    top = [
        (cx - hx, cy - hy, cz + hz),
        (cx + hx, cy - hy, cz + hz),
        (cx + hx, cy + hy, cz + hz),
        (cx - hx, cy + hy, cz + hz),
    ]
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [bot[i], bot[j], top[j], top[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(top_mat or mat, top, uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    if bottom:
        m.face(mat, bot[::-1], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _open_beam(m: ItemModel, mat: str, a, b, w: float, h: float, up=Z) -> None:
    """Rectangular bar connecting `a` to `b` without buried end caps (8 tris)."""
    axis = sub(b, a)
    ln = length(axis)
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
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [r0[i], r0[j], r1[j], r1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _side_only_box(m: ItemModel, mat: str, hx: float, hy: float, z0: float, z1: float) -> None:
    """Four vertical outer faces of a box (for recessed core bands)."""
    bot = [(-hx, -hy, z0), (hx, -hy, z0), (hx, hy, z0), (-hx, hy, z0)]
    top = [(-hx, -hy, z1), (hx, -hy, z1), (hx, hy, z1), (-hx, hy, z1)]
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [bot[i], bot[j], top[j], top[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _jitter_tapered_cube(
    m: ItemModel,
    rng: random.Random,
    ring_specs: list[tuple[float, float]],
    band_mats: list[str],
    cap_top_mat: str,
    cap_bot_mat: str,
    radial_jitter: float,
    z_jitter: float,
    accent_mat: str | None = None,
    accent_chance: float = 0.0,
    segs: int = 4,
) -> float:
    """Build a battered, organically faceted cube body. Returns nominal top deck z."""
    n = segs * 4
    rings: list[list[tuple[float, float, float]]] = []
    num_rings = len(ring_specs)
    for ri, (hw, z) in enumerate(ring_specs):
        base = _square_ring_pts(hw, z, segs=segs)
        row: list[tuple[float, float, float]] = []
        for idx, (x, y, zz) in enumerate(base):
            # Subtle angular taper & irregular rocky/glacial facets; keep bottom firmly seated.
            r_scale = 1.0 + rng.uniform(-radial_jitter, radial_jitter) * (1.15 if ri in (1, 2) else 0.75)
            nx = x * r_scale + rng.uniform(-0.004, 0.004)
            ny = y * r_scale + rng.uniform(-0.004, 0.004)
            if ri == 0:
                nz = 0.0
            elif ri == num_rings - 1:
                nz = zz + rng.uniform(-z_jitter * 0.45, z_jitter * 0.45)
            else:
                nz = zz + rng.uniform(-z_jitter, z_jitter)
            # Corner pinch on lower ring for a sculpted chunky silhouette like the icons.
            if ri == 0 and (idx % segs) == 0:
                nx *= 0.91
                ny *= 0.91
            row.append((nx, ny, nz))
        rings.append(row)

    for ri in range(num_rings - 1):
        lo, hi = rings[ri], rings[ri + 1]
        base_mat = band_mats[min(ri, len(band_mats) - 1)]
        for i in range(n):
            j = (i + 1) % n
            fmat = base_mat
            if accent_mat is not None and ri >= 1 and rng.random() < accent_chance:
                fmat = accent_mat
            u0, u1 = (i % segs) / segs, ((i % segs) + 1) / segs
            v0, v1 = ri / (num_rings - 1), (ri + 1) / (num_rings - 1)
            m.face(fmat, [lo[i], lo[j], hi[j], hi[i]], uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)))

    # Bottom cap (grounded flat at z=0).
    m.face(cap_bot_mat, rings[0][::-1], normals=[(0.0, 0.0, -1.0)] * n, concave=True)
    # Recessed top trench deck cap.
    m.face(cap_top_mat, rings[-1], normals=[Z] * n, concave=True)
    return ring_specs[-1][1]


def landfill() -> ItemModel:
    """Chunky 3D earthen dirt/rock cube with crisp 3x3 waffle/grid trenches on top."""
    m = ItemModel("landfill")
    soil_deep = m.mat("soil_deep", "#342317", metallic=0.0, roughness=0.95, kind="rock")
    soil_dark = m.mat("soil_dark", "#4b3626", metallic=0.0, roughness=0.92, kind="rock")
    soil_mid = m.mat("soil_mid", "#614630", metallic=0.0, roughness=0.89, kind="rock")
    soil_warm = m.mat("soil_warm", "#7e5f42", metallic=0.0, roughness=0.86, kind="rock")
    soil_ochre = m.mat("soil_ochre", "#a27e54", metallic=0.0, roughness=0.84, kind="rock")
    soil_pebble = m.mat("soil_pebble", "#6d543e", metallic=0.0, roughness=0.88, kind="rock")

    rng = random.Random("foundry:landfill:v1")
    top_z = _jitter_tapered_cube(
        m,
        rng,
        ring_specs=[
            (0.080, 0.000),
            (0.093, 0.056),
            (0.098, 0.118),
            (0.091, 0.156),
        ],
        band_mats=[soil_dark, soil_mid, soil_warm],
        cap_top_mat=soil_deep,
        cap_bot_mat=soil_dark,
        radial_jitter=0.068,
        z_jitter=0.007,
        accent_mat=soil_pebble,
        accent_chance=0.22,
        segs=4,
    )

    # 3x3 raised dusty ochre-brown earthen clod pads separated by crisp dark soil trenches.
    offsets = (-0.068, 0.0, 0.068)
    for ix, ox in enumerate(offsets):
        for iy, oy in enumerate(offsets):
            is_edge = ix in (0, 2) or iy in (0, 2)
            pad_h = 0.022 + rng.uniform(-0.003, 0.004) + (0.002 if not is_edge else 0.0)
            pad_w = 0.057 + rng.uniform(-0.002, 0.002)
            pad_d = 0.057 + rng.uniform(-0.002, 0.002)
            _open_bevel_pad(
                m,
                side_mat=soil_dark,
                bevel_mat=soil_warm,
                top_mat=soil_ochre if (ix + iy) % 2 == 0 or not is_edge else soil_warm,
                center_xy=(ox + rng.uniform(-0.0018, 0.0018), oy + rng.uniform(-0.0018, 0.0018)),
                size_xy=(pad_w, pad_d),
                z0=top_z - 0.004,
                z1=top_z + pad_h,
                bevel_xy=0.0085,
                bevel_z=0.008,
                jitter=0.0032,
                rng=rng,
                yaw=rng.uniform(-0.035, 0.035),
            )
    return m


def space_platform_foundation() -> ItemModel:
    """Chunky 3D steel mechanical cube with silver lattice girders and copper/crimson cables."""
    m = ItemModel("space-platform-foundation")
    core = m.mat("core", "#18191c", metallic=0.60, roughness=0.62, kind="iron")
    gunmetal = m.mat("gunmetal", "#303236", metallic=0.82, roughness=0.46, kind="metal")
    steel_mid = m.mat("steel_mid", "#43464b", metallic=0.86, roughness=0.38, kind="metal")
    steel_hi = m.mat("steel_hi", "#6e7074", metallic=0.90, roughness=0.30, kind="metal")
    steel_bright = m.mat("steel_bright", "#96969a", metallic=0.92, roughness=0.25, kind="metal")
    cable_red = m.mat("cable_red", "#a8321c", metallic=0.0, roughness=0.46, kind="rubber")
    cable_copper = m.mat("cable_copper", "#8c4c2c", metallic=0.88, roughness=0.33, kind="metal")

    # Dark recessed charcoal mechanical core.
    m.box(core, (0.0, 0.0, 0.077), (0.180, 0.180, 0.154))

    # 4 heavy silver/gunmetal corner posts spanning the full height.
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            m.box(gunmetal, (sx * 0.090, sy * 0.090, 0.082), (0.028, 0.028, 0.164), top_mat=steel_bright)

    # Bottom frame girders resting flush on y=0.
    _open_box(m, gunmetal, (0.0, -0.092, 0.008), (0.156, 0.018, 0.016), bottom=True)
    _open_box(m, gunmetal, (0.0, 0.092, 0.008), (0.156, 0.018, 0.016), bottom=True)
    _open_box(m, gunmetal, (-0.092, 0.0, 0.008), (0.018, 0.156, 0.016), bottom=True)
    _open_box(m, gunmetal, (0.092, 0.0, 0.008), (0.018, 0.156, 0.016), bottom=True)

    # Top riveted lattice rim rails.
    _open_box(m, steel_mid, (0.0, -0.092, 0.157), (0.156, 0.020, 0.014), top_mat=steel_hi)
    _open_box(m, steel_mid, (0.0, 0.092, 0.157), (0.156, 0.020, 0.014), top_mat=steel_hi)
    _open_box(m, steel_mid, (-0.092, 0.0, 0.157), (0.020, 0.156, 0.014), top_mat=steel_hi)
    _open_box(m, steel_mid, (0.092, 0.0, 0.157), (0.020, 0.156, 0.014), top_mat=steel_hi)

    # Top intersecting lattice girders (slightly staggered height to prevent z-fighting).
    _open_box(m, steel_mid, (0.0, 0.0, 0.157), (0.168, 0.016, 0.011), top_mat=steel_hi)
    _open_box(m, steel_mid, (0.0, 0.0, 0.159), (0.016, 0.168, 0.011), top_mat=steel_bright)

    # A crowded dark deck: short pipes and blocks at odd angles, red leads between them.
    rng = random.Random("platform-deck")
    for gx in (-0.052, 0.0, 0.052):
        for gy in (-0.052, 0.0, 0.052):
            mat = rng.choice((gunmetal, steel_mid, steel_mid, steel_hi))
            _open_box(m, mat, (gx + rng.uniform(-0.008, 0.008), gy + rng.uniform(-0.008, 0.008), 0.160),
                      (rng.uniform(0.030, 0.050), rng.uniform(0.014, 0.030), rng.uniform(0.012, 0.030)), top_mat=rng.choice((steel_mid, steel_hi)))
    for a, b, mat in (((-0.074, -0.022, 0.172), (0.020, 0.074, 0.172), cable_red), ((-0.020, -0.074, 0.170), (0.074, 0.022, 0.170), cable_red),
                      ((-0.070, 0.050, 0.176), (0.050, -0.070, 0.176), cable_copper), ((0.030, 0.078, 0.172), (0.078, 0.030, 0.172), cable_red)):
        _open_beam(m, mat, a, b, 0.008, 0.008, up=Z)

    # Side truss bracing + vertical mid ribs on all 4 vertical faces (ends tuck into posts).
    _open_beam(m, steel_hi, (-0.078, -0.094, 0.016), (0.078, -0.094, 0.148), 0.014, 0.012, up=(0.0, -1.0, 0.0))
    _open_beam(m, steel_hi, (0.078, 0.094, 0.016), (-0.078, 0.094, 0.148), 0.014, 0.012, up=(0.0, 1.0, 0.0))
    _open_beam(m, steel_mid, (0.094, -0.078, 0.016), (0.094, 0.078, 0.148), 0.014, 0.012, up=(1.0, 0.0, 0.0))
    _open_beam(m, steel_mid, (-0.094, 0.078, 0.016), (-0.094, -0.078, 0.148), 0.014, 0.012, up=(-1.0, 0.0, 0.0))

    # Vertical mid truss ribs (slightly recessed behind diagonals so they cross cleanly).
    _side_only_box(m, steel_mid, 0.010, 0.095, 0.016, 0.150)
    _side_only_box(m, steel_mid, 0.095, 0.010, 0.016, 0.150)

    # Subtle copper and crimson cables tucked inside the side trusses.
    _open_beam(m, cable_red, (-0.052, -0.091, 0.014), (-0.052, -0.091, 0.152), 0.0085, 0.0085, up=(0.0, -1.0, 0.0))
    _open_beam(m, cable_copper, (0.052, -0.091, 0.014), (0.052, -0.091, 0.152), 0.0080, 0.0080, up=(0.0, -1.0, 0.0))
    _open_beam(m, cable_red, (0.091, 0.048, 0.014), (0.091, 0.048, 0.152), 0.0085, 0.0085, up=(1.0, 0.0, 0.0))
    _open_beam(m, cable_copper, (-0.091, -0.048, 0.014), (-0.091, -0.048, 0.152), 0.0080, 0.0080, up=(-1.0, 0.0, 0.0))
    # Tiny crimson/copper jumper bar tucked into top seams.
    _open_beam(m, cable_red, (0.012, 0.074, 0.160), (0.078, 0.074, 0.160), 0.007, 0.007, up=Z)
    _open_beam(m, cable_copper, (-0.078, -0.074, 0.160), (-0.012, -0.074, 0.160), 0.007, 0.007, up=Z)
    return m


def foundation() -> ItemModel:
    """Chunky 3D purple-slate industrial truss cube with diagonal X-bracing and gravel deck."""
    m = ItemModel("foundation")
    joint_dark = m.mat("joint_dark", "#2e2624", metallic=0.0, roughness=0.92, kind="rock")
    deck_base = m.mat("deck_base", "#4e443e", metallic=0.0, roughness=0.88, kind="concrete")
    pad_warm = m.mat("pad_warm", "#78685e", metallic=0.0, roughness=0.85, kind="rock")
    pad_slate = m.mat("pad_slate", "#75617e", metallic=0.14, roughness=0.76, kind="rock")
    truss_dark = m.mat("truss_dark", "#3e3347", metallic=0.52, roughness=0.56, kind="iron")
    truss_mid = m.mat("truss_mid", "#5b4d66", metallic=0.60, roughness=0.46, kind="metal")
    truss_hi = m.mat("truss_hi", "#877596", metallic=0.66, roughness=0.40, kind="metal")

    # Recessed dark core with weathered gravel deck on top.
    m.box(joint_dark, (0.0, 0.0, 0.083), (0.180, 0.180, 0.166), top_mat=deck_base)

    # Stacked dark stone/slate side strata bands peeking behind the X-braces.
    _side_only_box(m, deck_base, 0.092, 0.092, 0.036, 0.064)
    _side_only_box(m, deck_base, 0.092, 0.092, 0.100, 0.128)

    # 4 heavy slate-purple structural corner posts spanning full height.
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            m.box(truss_mid, (sx * 0.090, sy * 0.090, 0.088), (0.028, 0.028, 0.176), top_mat=truss_hi)

    # Bottom and top horizontal purple-slate truss rails.
    _open_box(m, truss_dark, (0.0, -0.092, 0.009), (0.156, 0.018, 0.018), bottom=True)
    _open_box(m, truss_dark, (0.0, 0.092, 0.009), (0.156, 0.018, 0.018), bottom=True)
    _open_box(m, truss_dark, (-0.092, 0.0, 0.009), (0.018, 0.156, 0.018), bottom=True)
    _open_box(m, truss_dark, (0.092, 0.0, 0.009), (0.018, 0.156, 0.018), bottom=True)

    _open_box(m, truss_mid, (0.0, -0.092, 0.165), (0.156, 0.019, 0.016), top_mat=truss_hi)
    _open_box(m, truss_mid, (0.0, 0.092, 0.165), (0.156, 0.019, 0.016), top_mat=truss_hi)
    _open_box(m, truss_mid, (-0.092, 0.0, 0.165), (0.019, 0.156, 0.016), top_mat=truss_hi)
    _open_box(m, truss_mid, (0.092, 0.0, 0.165), (0.019, 0.156, 0.016), top_mat=truss_hi)

    # Diagonal X-bracing trusses on all 4 vertical faces (offset slightly to prevent z-fighting).
    z_lo, z_hi = 0.016, 0.158
    span = 0.078
    _open_beam(m, truss_mid, (-span, -0.095, z_lo), (span, -0.095, z_hi), 0.015, 0.012, up=(0.0, -1.0, 0.0))
    _open_beam(m, truss_dark, (span, -0.093, z_lo), (-span, -0.093, z_hi), 0.015, 0.012, up=(0.0, -1.0, 0.0))

    _open_beam(m, truss_mid, (span, 0.095, z_lo), (-span, 0.095, z_hi), 0.015, 0.012, up=(0.0, 1.0, 0.0))
    _open_beam(m, truss_dark, (-span, 0.093, z_lo), (span, 0.093, z_hi), 0.015, 0.012, up=(0.0, 1.0, 0.0))

    _open_beam(m, truss_mid, (0.095, -span, z_lo), (0.095, span, z_hi), 0.015, 0.012, up=(1.0, 0.0, 0.0))
    _open_beam(m, truss_dark, (0.093, span, z_lo), (0.093, -span, z_hi), 0.015, 0.012, up=(1.0, 0.0, 0.0))

    _open_beam(m, truss_mid, (-0.095, span, z_lo), (-0.095, -span, z_hi), 0.015, 0.012, up=(-1.0, 0.0, 0.0))
    _open_beam(m, truss_dark, (-0.093, -span, z_lo), (-0.093, span, z_hi), 0.015, 0.012, up=(-1.0, 0.0, 0.0))

    # Small purple bracket clamps wrapping the mid-edges of the top rim.
    _open_box(m, truss_mid, (0.0, -0.093, 0.172), (0.024, 0.022, 0.012), top_mat=truss_hi)
    _open_box(m, truss_mid, (0.0, 0.093, 0.172), (0.024, 0.022, 0.012), top_mat=truss_hi)
    _open_box(m, truss_mid, (-0.093, 0.0, 0.172), (0.022, 0.024, 0.012), top_mat=truss_hi)
    _open_box(m, truss_mid, (0.093, 0.0, 0.172), (0.022, 0.024, 0.012), top_mat=truss_hi)

    # Scattered flat angular stone/slate pads on top of the weathered gravel deck.
    top_pads = tuple(
        ((gx * 0.061 + dx, gy * 0.061 + dy), (w, h), tall, yaw, pmat)
        for gx, gy, dx, dy, w, h, tall, yaw, pmat in (
            (-1, -1, 0.000, 0.001, 0.056, 0.052, 0.012, 0.10, pad_slate), (0, -1, 0.002, -0.001, 0.055, 0.050, 0.009, -0.07, pad_warm),
            (1, -1, 0.000, 0.000, 0.053, 0.056, 0.012, -0.12, pad_slate), (-1, 0, -0.001, 0.000, 0.052, 0.055, 0.009, 0.08, pad_warm),
            (0, 0, 0.001, 0.002, 0.058, 0.054, 0.013, 0.14, pad_slate), (1, 0, 0.001, -0.001, 0.054, 0.052, 0.010, 0.05, pad_warm),
            (-1, 1, 0.000, -0.001, 0.055, 0.053, 0.011, -0.09, pad_slate), (0, 1, -0.002, 0.000, 0.052, 0.054, 0.010, 0.11, pad_slate),
            (1, 1, -0.001, 0.000, 0.055, 0.052, 0.012, -0.06, pad_warm)))
    rng = random.Random("foundry:foundation:pads")
    for xy, sz, h, yaw, pmat in top_pads:
        _open_bevel_pad(
            m,
            side_mat=joint_dark,
            bevel_mat=pmat,
            top_mat=pmat,
            center_xy=xy,
            size_xy=sz,
            z0=0.163,
            z1=0.166 + h,
            bevel_xy=0.005,
            bevel_z=0.004,
            jitter=0.002,
            rng=rng,
            yaw=yaw,
        )
    return m


def ice_platform() -> ItemModel:
    """Chunky 3D frosty glacial ice cube scored with crisp diagonal/criss-cross diamond grooves."""
    m = ItemModel("ice-platform")
    # Calibrated so item_forge's crystal/glass variation stays strictly within roughness 0.18..0.32.
    ice_deep = m.mat("ice_deep", "#35638c", metallic=0.05, roughness=0.23, kind="crystal")
    ice_mid = m.mat("ice_mid", "#4e7ea6", metallic=0.05, roughness=0.21, kind="crystal")
    ice_light = m.mat("ice_light", "#76a8cc", metallic=0.05, roughness=0.19, kind="crystal")
    ice_pale = m.mat("ice_pale", "#b8dcf0", metallic=0.04, roughness=0.19, kind="glass")
    ice_frost = m.mat("ice_frost", "#d6ebf8", metallic=0.0, roughness=0.24, kind="crystal")

    rng = random.Random("foundry:ice-platform:v1")
    top_z = _jitter_tapered_cube(
        m,
        rng,
        ring_specs=[
            (0.079, 0.000),
            (0.094, 0.058),
            (0.099, 0.122),
            (0.091, 0.158),
        ],
        band_mats=[ice_deep, ice_mid, ice_light],
        cap_top_mat=ice_deep,
        cap_bot_mat=ice_deep,
        radial_jitter=0.064,
        z_jitter=0.007,
        accent_mat=ice_pale,
        accent_chance=0.14,
        segs=4,
    )

    # 3x3 raised glossy ice diamond pads with frosty bright bevel rims separated by deep blue grooves.
    offsets = (-0.068, 0.0, 0.068)
    for ix, ox in enumerate(offsets):
        for iy, oy in enumerate(offsets):
            pad_h = 0.021 + rng.uniform(-0.002, 0.003) + (0.002 if ix == 1 and iy == 1 else 0.0)
            pad_w = 0.057 + rng.uniform(-0.002, 0.002)
            pad_d = 0.057 + rng.uniform(-0.002, 0.002)
            is_center = (ix == 1 and iy == 1)
            _open_bevel_pad(
                m,
                side_mat=ice_mid,
                bevel_mat=ice_frost,
                top_mat=ice_frost if is_center else ice_pale,
                center_xy=(ox + rng.uniform(-0.0015, 0.0015), oy + rng.uniform(-0.0015, 0.0015)),
                size_xy=(pad_w, pad_d),
                z0=top_z - 0.004,
                z1=top_z + pad_h,
                bevel_xy=0.009,
                bevel_z=0.007,
                jitter=0.0024,
                rng=rng,
                yaw=rng.uniform(-0.028, 0.028),
            )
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
    "landfill": lambda: _turned(landfill(), 28),
    "space-platform-foundation": lambda: _turned(space_platform_foundation(), 28),
    "foundation": lambda: _turned(foundation(), 28),
    "ice-platform": lambda: _turned(ice_platform(), 28),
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
            f"{name:28s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} "
            f"y_min={st['y_min']:.4f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
