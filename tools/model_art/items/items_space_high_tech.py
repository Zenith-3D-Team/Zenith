"""Wave 2 Foundry PBR item builders: Space Age high-tech & Aquilo items.

Exports:
  - holmium-plate
  - supercapacitor
  - superconductor
  - quantum-processor
  - lithium
  - lithium-plate
  - ice
"""
from __future__ import annotations

import math
import random
from math import cos, pi, radians, sin, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, Z, add, mul, rotate, sub, unit  # noqa: E402

REPO_ROOT = HERE.parents[2]
OUT_DIR = REPO_ROOT / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Shared geometry helpers
# ---------------------------------------------------------------------------

def _chamfer_rect_2d(hx: float, hy: float, c: float, corner_steps: int = 1):
    """CCW rounded/chamfered rectangle loop in XY."""
    pts = []
    corners = (
        (hx - c, -hy + c, -pi * 0.5, 0.0),
        (hx - c, hy - c, 0.0, pi * 0.5),
        (-hx + c, hy - c, pi * 0.5, pi),
        (-hx + c, -hy + c, pi, pi * 1.5),
    )
    for cx, cy, a0, a1 in corners:
        for i in range(corner_steps + 1):
            a = a0 + (a1 - a0) * (i / max(1, corner_steps))
            pts.append((cx + c * cos(a), cy + c * sin(a)))
    return pts


def _loft_rings(target, rings, strip_mats, cap_bot=None, cap_top=None, smooth_sides=False):
    """Loft a closed stack of equal-length 3D rings (CCW viewed from +Z)."""
    n = len(rings[0])
    for k in range(len(rings) - 1):
        r0, r1 = rings[k], rings[k + 1]
        mat = strip_mats[k]
        for i in range(n):
            j = (i + 1) % n
            u0, u1 = i / n, (i + 1) / n
            normals = None
            if smooth_sides:
                c0 = mul(add(r0[i], r0[j]), 0.5)
                c1 = mul(add(r1[i], r1[j]), 0.5)
                d0 = unit((r0[i][0], r0[i][1], 0.0))
                d1 = unit((r0[j][0], r0[j][1], 0.0))
                # Blend radial normal with vertical slope for crisp cylindrical shading.
                dz = c1[2] - c0[2]
                dr0 = math.hypot(r0[i][0], r0[i][1]) - math.hypot(r1[i][0], r1[i][1])
                ln = max(1e-9, math.hypot(dz, dr0))
                nr_w = dz / ln
                nz_w = dr0 / ln
                n0 = unit((d0[0] * nr_w, d0[1] * nr_w, nz_w))
                n1 = unit((d1[0] * nr_w, d1[1] * nr_w, nz_w))
                normals = [n0, n1, n1, n0]
            target.face(
                mat,
                [r0[i], r0[j], r1[j], r1[i]],
                uv=((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)),
                normals=normals,
            )
    if cap_bot is not None:
        target.face(cap_bot, rings[0][::-1], normals=[(0.0, 0.0, -1.0)] * n)
    if cap_top is not None:
        target.face(cap_top, rings[-1], normals=[(0.0, 0.0, 1.0)] * n)


def _lathe_z(target, profile, n: int, cap_bot=None, cap_top=None, smooth: bool = True):
    """Body of revolution around +Z. `profile`: list of (z, r, mat_to_next)."""
    rings = [
        [(r * cos(tau * i / n), r * sin(tau * i / n), z) for i in range(n)]
        for z, r, _ in profile
    ]
    mats = [p[2] for p in profile[:-1]]
    for k in range(len(profile) - 1):
        z0, r0, mat = profile[k]
        z1, r1, _ = profile[k + 1]
        dz = z1 - z0
        dr = r0 - r1
        ln = max(1e-9, math.hypot(dz, dr))
        nr_w, nz_w = dz / ln, dr / ln
        p0, p1 = rings[k], rings[k + 1]
        for i in range(n):
            j = (i + 1) % n
            t0, t1 = tau * i / n, tau * j / n
            normals = None
            if smooth:
                ni = unit((nr_w * cos(t0), nr_w * sin(t0), nz_w))
                nj = unit((nr_w * cos(t1), nr_w * sin(t1), nz_w))
                normals = [ni, nj, nj, ni]
            u0, u1 = i / n, (i + 1) / n
            target.face(mat, [p0[i], p0[j], p1[j], p1[i]],
                        uv=((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)), normals=normals)
    if cap_bot is not None:
        target.face(cap_bot, rings[0][::-1], normals=[(0.0, 0.0, -1.0)] * n)
    if cap_top is not None:
        target.face(cap_top, rings[-1], normals=[(0.0, 0.0, 1.0)] * n)


def _lathe_x(target, profile, n: int, cap_start=None, cap_end=None, smooth: bool = True):
    """Body of revolution around +X. `profile`: list of (x, r, mat_to_next)."""
    rings = [
        [(x, r * cos(tau * i / n), r * sin(tau * i / n)) for i in range(n)]
        for x, r, _ in profile
    ]
    for k in range(len(profile) - 1):
        x0, r0, mat = profile[k]
        x1, r1, _ = profile[k + 1]
        dx = x1 - x0
        dr = r0 - r1
        ln = max(1e-9, math.hypot(dx, dr))
        nx_w, nr_w = dr / ln, dx / ln
        p0, p1 = rings[k], rings[k + 1]
        for i in range(n):
            j = (i + 1) % n
            t0, t1 = tau * i / n, tau * j / n
            normals = None
            if smooth:
                ni = unit((nx_w, nr_w * cos(t0), nr_w * sin(t0)))
                nj = unit((nx_w, nr_w * cos(t1), nr_w * sin(t1)))
                normals = [ni, nj, nj, ni]
            u0, u1 = i / n, (i + 1) / n
            target.face(mat, [p0[i], p0[j], p1[j], p1[i]],
                        uv=((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)), normals=normals)
    if cap_start is not None:
        target.face(cap_start, rings[0][::-1], normals=[(-1.0, 0.0, 0.0)] * n)
    if cap_end is not None:
        target.face(cap_end, rings[-1], normals=[(1.0, 0.0, 0.0)] * n)


def _open_box(target, mat: str, center, size, top_mat: str | None = None, skip_faces=()):
    """Axis-aligned box with optional face omission ('bot', 'top', '-x', '+x', '-y', '+y')."""
    cx, cy, cz = center
    hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
    p = [
        (cx - hx, cy - hy, cz - hz),
        (cx + hx, cy - hy, cz - hz),
        (cx + hx, cy + hy, cz - hz),
        (cx - hx, cy + hy, cz - hz),
        (cx - hx, cy - hy, cz + hz),
        (cx + hx, cy - hy, cz + hz),
        (cx + hx, cy + hy, cz + hz),
        (cx - hx, cy + hy, cz + hz),
    ]
    faces = (
        ("top", (4, 5, 6, 7), top_mat or mat),
        ("bot", (3, 2, 1, 0), mat),
        ("-y", (0, 1, 5, 4), mat),
        ("+y", (2, 3, 7, 6), mat),
        ("+x", (1, 2, 6, 5), mat),
        ("-x", (3, 0, 4, 7), mat),
    )
    for tag, idxs, fm in faces:
        if tag in skip_faces:
            continue
        target.face(fm, [p[i] for i in idxs], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


# ---------------------------------------------------------------------------
# 1. holmium-plate
# ---------------------------------------------------------------------------

def build_holmium_plate() -> ItemModel:
    """A thin square plate seen on its corner, mottled pink and violet, its edge worn bright."""
    m = ItemModel("holmium-plate")
    side = m.mat("side_dk", "#8a4668", metallic=0.55, roughness=0.42, kind="metal")
    edge = m.mat("bevel", "#eab0c8", metallic=0.55, roughness=0.30, kind="metal")
    rose = m.mat("top_rose", "#c87c9c", metallic=0.45, roughness=0.32, kind="metal")
    violet = m.mat("violet", "#bc80a4", metallic=0.45, roughness=0.36, kind="metal")
    warm = m.mat("top_warm", "#d490a6", metallic=0.45, roughness=0.28, kind="metal")

    xf = m.xf(rot=(0.0, 0.0, radians(36.0)))
    half, inner, h = 0.100, 0.087, 0.040

    def square(r, z):
        return [(-r, -r, z), (r, -r, z), (r, r, z), (-r, r, z)]

    foot, shoulder, top = square(half, 0.0), square(half, h - 0.011), square(inner, h)
    for i in range(4):
        j = (i + 1) % 4
        xf.face(side, [foot[i], foot[j], shoulder[j], shoulder[i]])
        xf.face(edge, [shoulder[i], shoulder[j], top[j], top[i]])
    xf.face(side, foot[::-1])
    mottle = ((rose, violet, rose), (warm, rose, violet), (rose, warm, rose))
    step = inner * 2.0 / 3.0
    for i, row in enumerate(mottle):
        for j, mat in enumerate(row):
            x, y = -inner + i * step, -inner + j * step
            xf.face(mat, [(x, y, h), (x + step, y, h), (x + step, y + step, h), (x, y + step, h)])
    return m


# ---------------------------------------------------------------------------
# 2. supercapacitor
# ---------------------------------------------------------------------------

def build_supercapacitor() -> ItemModel:
    m = ItemModel("supercapacitor")
    body = m.mat("body", "#4a6492", metallic=0.45, roughness=0.40, kind="metal")
    body_hi = m.mat("body_hi", "#6c86b5", metallic=0.52, roughness=0.33, kind="metal")
    band_dk = m.mat("band_dk", "#222a38", metallic=0.16, roughness=0.66, kind="rubber")
    deck = m.mat("deck", "#8c93a5", metallic=0.62, roughness=0.36, kind="metal")
    red = m.mat("red", "#cf3a34", metallic=0.08, roughness=0.38, kind="painted")
    red_dk = m.mat("red_dk", "#8b2222", metallic=0.12, roughness=0.46, kind="painted")
    gold = m.mat("gold", "#dfb02e", metallic=0.82, roughness=0.30, kind="metal")
    gold_dk = m.mat("gold_dk", "#9c741a", metallic=0.76, roughness=0.40, kind="metal")
    pin = m.mat("pin", "#c2cad6", metallic=0.90, roughness=0.26, kind="metal")

    # Tall standing cylindrical steel-blue drum (~0.19 dia x 0.21 tall).
    profile = [
        (0.000, 0.083, band_dk),
        (0.008, 0.095, band_dk),
        (0.028, 0.095, band_dk),
        (0.036, 0.087, band_dk),
        (0.046, 0.095, body),
        (0.144, 0.095, body_hi),
        (0.162, 0.091, body_hi),
        (0.172, 0.086, deck),
        (0.164, 0.077, deck),
    ]
    _lathe_z(m, profile, n=12, cap_bot=band_dk, cap_top=deck, smooth=True)

    # Raised red (+) terminal collar/post on -X side.
    px = -0.035
    red_prof = [
        (0.163, 0.025, red_dk),
        (0.170, 0.023, red),
        (0.186, 0.020, red),
    ]
    xf_p = m.xf(origin=(px, 0.0, 0.0))
    _lathe_z(xf_p, red_prof, n=7, cap_top=red, smooth=True)
    xf_p.cyl(pin, (0.0, 0.0, 0.185), (0.0, 0.0, 0.203), 0.010, n=7, cap_mat=pin)
    _open_box(xf_p, red, (0.0, 0.0, 0.206), (0.022, 0.007, 0.007), skip_faces=("bot",))
    _open_box(xf_p, red, (0.0, 0.0, 0.206), (0.007, 0.022, 0.007), skip_faces=("bot",))

    # Raised yellow/gold (-) terminal collar/post on +X side.
    nx = 0.035
    gold_prof = [
        (0.163, 0.025, gold_dk),
        (0.170, 0.023, gold),
        (0.186, 0.020, gold),
    ]
    xf_n = m.xf(origin=(nx, 0.0, 0.0))
    _lathe_z(xf_n, gold_prof, n=7, cap_top=gold, smooth=True)
    xf_n.cyl(pin, (0.0, 0.0, 0.185), (0.0, 0.0, 0.203), 0.010, n=7, cap_mat=pin)
    _open_box(xf_n, gold, (0.0, 0.0, 0.206), (0.022, 0.007, 0.007), skip_faces=("bot",))

    return m


# ---------------------------------------------------------------------------
# 3. superconductor
# ---------------------------------------------------------------------------

def build_superconductor() -> ItemModel:
    m = ItemModel("superconductor")
    cobalt = m.mat("cobalt", "#3c80dc", metallic=0.16, roughness=0.34, kind="painted")
    cobalt_hi = m.mat("cobalt_hi", "#5c9ef0", metallic=0.22, roughness=0.26, kind="painted")
    cobalt_dk = m.mat("cobalt_dk", "#224c92", metallic=0.18, roughness=0.44, kind="painted")
    copper = m.mat("copper", "#d87d38", metallic=0.92, roughness=0.28, kind="metal")
    copper_hi = m.mat("copper_hi", "#eba468", metallic=0.94, roughness=0.22, kind="metal")

    # Three insulated rods bundled two below and one above, lying diagonally.
    tube_prof = [
        (-0.118, 0.030, cobalt_dk),
        (-0.110, 0.041, cobalt),
        (0.110, 0.041, cobalt_dk),
        (0.118, 0.030, cobalt_dk),
    ]
    for sx, sy, z in ((0.000, -0.040, 0.041), (0.004, 0.040, 0.041), (-0.008, 0.000, 0.108)):
        c, s_ = cos(0.62), sin(0.62)
        xf_t = m.xf(origin=(sx * c - sy * s_, sx * s_ + sy * c, z), rot=(0.0, 0.0, 0.62))
        _lathe_x(xf_t, tube_prof, n=8, cap_start=cobalt_dk, cap_end=cobalt_dk, smooth=True)

        # Protruding copper wire core sticking out both ends with chamfered tip.
        for sgn in (-1.0, 1.0):
            if sgn > 0:
                c_prof = [
                    (0.114, 0.019, copper),
                    (0.144, 0.019, copper_hi),
                    (0.151, 0.013, copper_hi),
                ]
                _lathe_x(xf_t, c_prof, n=6, cap_end=copper_hi, smooth=True)
            else:
                c_prof = [
                    (-0.151, 0.013, copper_hi),
                    (-0.144, 0.019, copper),
                    (-0.114, 0.019, copper),
                ]
                _lathe_x(xf_t, c_prof, n=6, cap_start=copper_hi, smooth=True)

    return m


# ---------------------------------------------------------------------------
# 4. quantum-processor
# ---------------------------------------------------------------------------

def build_quantum_processor() -> ItemModel:
    m = ItemModel("quantum-processor")
    pcb = m.mat("pcb", "#5c2d8a", metallic=0.14, roughness=0.40, kind="painted")
    pcb_dk = m.mat("pcb_dk", "#32154f", metallic=0.20, roughness=0.52, kind="painted")
    pcb_hi = m.mat("pcb_hi", "#8b50c2", metallic=0.28, roughness=0.34, kind="painted")
    gold = m.mat("gold", "#e0b428", metallic=0.88, roughness=0.30, kind="metal")
    chip = m.mat("chip", "#1b1224", metallic=0.34, roughness=0.26, kind="metal")
    chip_bev = m.mat("chip_bev", "#38244a", metallic=0.40, roughness=0.28, kind="metal")
    die_frame = m.mat("die_frame", "#f0e9d2", metallic=0.42, roughness=0.24, kind="metal")

    # Rotate 45 deg so the square processor sits diagonally like the Factorio icon.
    # Outer pin reach (0.123, 0.088) -> rotated span = (0.123 + 0.088) * sqrt(2) = 0.298 <= 0.34.
    xf = m.xf(rot=(0.0, 0.0, pi * 0.25))

    # Bright royal-purple substrate board (bottom edge recessed dark plum).
    xf.bevel_box(pcb_dk, (0.0, 0.0, 0.011), (0.208, 0.208, 0.014), bevel=0.004, top_mat=pcb)
    xf.bevel_box(pcb, (0.0, 0.0, 0.023), (0.206, 0.206, 0.012), bevel=0.005, top_mat=pcb)

    # Subtle bright violet inner trace frame on the substrate deck.
    _open_box(xf, pcb_hi, (0.0, 0.0, 0.0305), (0.162, 0.162, 0.003), skip_faces=("bot",))

    # Crisp bevelled dark obsidian IC chip centered on the board.
    xf.bevel_box(chip, (0.0, 0.0, 0.044), (0.118, 0.118, 0.026), bevel=0.010, top_mat=chip_bev)

    # High-contrast pale cream-gold micro-circuit bezel frame + dark center silicon die.
    bar_r = 0.038
    bar_len = 0.084
    bar_w = 0.010
    _open_box(xf, die_frame, (0.0, bar_r, 0.0585), (bar_len, bar_w, 0.004), skip_faces=("bot",))
    _open_box(xf, die_frame, (0.0, -bar_r, 0.0585), (bar_len, bar_w, 0.004), skip_faces=("bot",))
    _open_box(xf, die_frame, (bar_r, 0.0, 0.0585), (bar_w, bar_len - 2 * bar_w, 0.004), skip_faces=("bot",))
    _open_box(xf, die_frame, (-bar_r, 0.0, 0.0585), (bar_w, bar_len - 2 * bar_w, 0.004), skip_faces=("bot",))
    _open_box(xf, chip, (0.0, 0.0, 0.0580), (0.044, 0.044, 0.003), skip_faces=("bot",))

    # 6 crisp golden-yellow contact pin teeth along each of the 4 edges (24 total).
    offsets = [-0.075 + i * 0.030 for i in range(6)]
    pin_w = 0.016
    pin_len = 0.024
    pin_h = 0.031
    pin_z = pin_h * 0.5
    pin_reach = 0.110  # center of pin; outer tip at 0.122 (overlaps board edge at 0.103).
    for o in offsets:
        _open_box(xf, gold, (pin_reach, o, pin_z), (pin_len, pin_w, pin_h), skip_faces=("-x",))
        _open_box(xf, gold, (-pin_reach, o, pin_z), (pin_len, pin_w, pin_h), skip_faces=("+x",))
        _open_box(xf, gold, (o, pin_reach, pin_z), (pin_w, pin_len, pin_h), skip_faces=("-y",))
        _open_box(xf, gold, (o, -pin_reach, pin_z), (pin_w, pin_len, pin_h), skip_faces=("+y",))

    return m


# ---------------------------------------------------------------------------
# 5. lithium
# ---------------------------------------------------------------------------

def _lithium_pillar(m: ItemModel, cx: float, cy: float, r: float, h: float, sides: int,
                    phase: float, tilt_x: float, tilt_y: float,
                    mat_side: str, mat_bev: str, mat_top: str, seed: int) -> None:
    """Flat-topped irregular polygonal mineral column grounded at z=0."""
    # Deterministic per-vertex radial irregularity without importing random.
    radii_k = [
        0.86 + 0.24 * abs(sin(seed * 1.7 + i * 2.31))
        for i in range(sides)
    ]
    angs = [phase + tau * i / sides + 0.12 * sin(seed * 2.9 + i * 3.1) for i in range(sides)]

    def ring_at(z: float, scale: float):
        tx = tilt_x * (z / max(1e-5, h))
        ty = tilt_y * (z / max(1e-5, h))
        return [
            (
                cx + tx + r * scale * radii_k[i] * cos(angs[i]),
                cy + ty + r * scale * radii_k[i] * sin(angs[i]),
                z,
            )
            for i in range(sides)
        ]

    rings = [
        ring_at(0.0, 1.07),
        ring_at(h * 0.84, 0.96),
        ring_at(h, 0.80),
    ]
    _loft_rings(m, rings, [mat_side, mat_bev], cap_bot=mat_side, cap_top=mat_top, smooth_sides=False)


def build_lithium() -> ItemModel:
    """A heap of rounded grey-green stones, tallest at the back, small ones round the front."""
    m = ItemModel("lithium")
    side_mid = m.mat("side_mid", "#7c846e", metallic=0.0, roughness=0.84, kind="rock")
    side_dk = m.mat("side_dk", "#626a58", metallic=0.0, roughness=0.88, kind="rock")
    bevel = m.mat("bevel", "#9aa28e", metallic=0.0, roughness=0.80, kind="rock")
    top_hi = m.mat("top_hi", "#b0b6a2", metallic=0.0, roughness=0.78, kind="rock")
    top_pale = m.mat("top_pale", "#c4c8b4", metallic=0.0, roughness=0.76, kind="rock")

    pillars = (
        # (cx, cy, r, h, sides, phase, tilt_x, tilt_y, side_mat, top_mat, seed)
        (-0.004, 0.038, 0.052, 0.134, 6, 0.25, 0.006, 0.008, side_mid, top_pale, 1),
        (-0.066, 0.028, 0.041, 0.078, 6, 0.70, -0.012, 0.005, side_dk, top_hi, 2),
        (0.066, 0.030, 0.046, 0.090, 6, 0.15, 0.012, 0.004, side_mid, top_hi, 3),
        (-0.060, -0.036, 0.040, 0.050, 6, 0.42, -0.008, -0.006, side_mid, top_pale, 4),
        (0.008, -0.022, 0.050, 0.092, 6, 0.05, 0.002, -0.006, side_dk, top_hi, 5),
        (0.068, -0.040, 0.037, 0.048, 6, 0.90, 0.009, -0.007, side_mid, top_pale, 6),
    )
    for args in pillars:
        _lithium_pillar(m, *args[:8], args[8], bevel, args[9], args[10])
    return m


# ---------------------------------------------------------------------------
# 6. lithium-plate
# ---------------------------------------------------------------------------

def build_lithium_plate() -> ItemModel:
    m = ItemModel("lithium-plate")
    top_brushed = m.mat("top_brushed", "#96a099", metallic=0.85, roughness=0.38, kind="metal")
    bevel_hi = m.mat("bevel_hi", "#b4bdb6", metallic=0.88, roughness=0.30, kind="metal")
    side_mid = m.mat("side_mid", "#6d7770", metallic=0.84, roughness=0.44, kind="metal")
    side_dk = m.mat("side_dk", "#4b544e", metallic=0.82, roughness=0.50, kind="metal")
    groove = m.mat("groove", "#5a645d", metallic=0.80, roughness=0.48, kind="metal")

    # Clean chamfered circular brushed metallic grey-silver disc (~0.23 dia x 0.05).
    profile = [
        (0.000, 0.102, side_dk),
        (0.009, 0.115, side_mid),
        (0.035, 0.115, bevel_hi),
        (0.043, 0.111, bevel_hi),
        (0.050, 0.101, groove),
        (0.048, 0.089, top_brushed),
        (0.0505, 0.084, top_brushed),
    ]
    _lathe_z(m, profile, n=20, cap_bot=side_dk, cap_top=top_brushed, smooth=True)
    return m


# ---------------------------------------------------------------------------
# 7. ice
# ---------------------------------------------------------------------------

def build_ice() -> ItemModel:
    """A solid, softly rounded block of ice, its frosted faces uneven and one hollow dark."""
    m = ItemModel("ice")
    top_hi = m.mat("frost_hi", "#dceaf2", metallic=0.0, roughness=0.22, kind="crystal")
    top = m.mat("ice_top", "#bcd4e2", metallic=0.0, roughness=0.18, kind="crystal")
    left = m.mat("ice_mid", "#a8c6da", metallic=0.0, roughness=0.16, kind="crystal")
    left_lo = m.mat("ice_low", "#88acc6", metallic=0.0, roughness=0.16, kind="crystal")
    right = m.mat("core_hi", "#6f98b4", metallic=0.0, roughness=0.15, kind="crystal")
    deep = m.mat("core_deep", "#3c5e7a", metallic=0.0, roughness=0.14, kind="crystal")

    rng = random.Random(9)
    n = 4
    half, soft = 0.095, 0.028
    seen = {}

    def point(i, j, k):
        # A lattice point of the cube's surface, pulled onto a rounded box and roughened.
        if (i, j, k) not in seen:
            steps = (-half, -half + soft * 1.25, 0.0, half - soft * 1.25, half)
            p = (steps[i], steps[j], steps[k])
            core = tuple(max(-(half - soft), min(half - soft, v)) for v in p)
            d = unit(tuple(v - w for v, w in zip(p, core)))
            seen[(i, j, k)] = tuple(w + dv * soft + rng.uniform(-0.0045, 0.0045) for w, dv in zip(core, d))
        return seen[(i, j, k)]

    xf = m.xf(origin=(0.0, 0.0, half * 0.94), rot=(0.0, 0.0, 0.40))
    for axis in range(3):
        for side in (0, n):
            for a in range(n):
                for b in range(n):
                    quad = []
                    for da, db in ((0, 0), (1, 0), (1, 1), (0, 1)):
                        ijk = [0, 0, 0]
                        ijk[axis] = side
                        ijk[(axis + 1) % 3] = a + da
                        ijk[(axis + 2) % 3] = b + db
                        quad.append(point(*ijk))
                    if side == 0:
                        quad.reverse()
                    height = (b if axis == 0 else a if axis == 1 else 0)
                    inner = a in (1, 2) and b in (1, 2)
                    if axis == 2:
                        mat = top_hi if side and (a + 2 * b) % 3 == 0 else top
                    elif axis == 1:
                        # axis 1 runs z, x: the front face has the dark hollow of the icon.
                        hollow = side == 0 and a in (1, 2) and b in (2, 3)
                        mat = deep if hollow else right if side == 0 else left_lo
                    else:
                        mat = left if side == 0 and height > 0 else left_lo
                    for tri in ((quad[0], quad[1], quad[2]), (quad[0], quad[2], quad[3])):
                        xf.face(mat, list(tri))
    return m



BUILDERS = {
    "holmium-plate": build_holmium_plate,
    "supercapacitor": build_supercapacitor,
    "superconductor": build_superconductor,
    "quantum-processor": build_quantum_processor,
    "lithium": build_lithium,
    "lithium-plate": build_lithium_plate,
    "ice": build_ice,
}


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        model = fn()
        out_path = OUT_DIR / f"{name}.glb"
        st = model.save(out_path)
        sx, sz, h = st["size"]
        kb = out_path.stat().st_size / 1024.0
        print(
            f"{name:24s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
