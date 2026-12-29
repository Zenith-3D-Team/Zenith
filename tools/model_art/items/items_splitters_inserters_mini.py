"""Wave 4 Foundry PBR 3D items: miniature splitters (4) & inserters (6).

Exports Factorio 2.1 transport splitters and inserters into
`model-packs/foundry/items/<name>.glb`:
  Splitters:
    - splitter
    - fast-splitter
    - express-splitter
    - turbo-splitter
  Inserters:
    - burner-inserter
    - inserter
    - long-handed-inserter
    - fast-inserter
    - bulk-inserter
    - stack-inserter

Authoring coordinates are Z-up (+X east, +Y north, +Z up).
item_forge.py maps Z-up -> Godot Y-up (+X east, +Y up, -Z north), grounds y_min=0,
and centres XZ.
"""
from __future__ import annotations

from math import cos, sin, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import (  # noqa: E402
    ItemModel,
    O,
    Z,
    add,
    cross,
    dot,
    mix_hex,
    mul,
    sub,
    tint_hex,
    unit,
)

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Small watertight geometry helpers (strict outward CCW winding)
# ---------------------------------------------------------------------------

def _oriented_quad(m: ItemModel, mat: str, p0, p1, p2, p3, outward_hint, uv=((0, 0), (1, 0), (1, 1), (0, 1))) -> None:
    """Emit a quad oriented so its geometric normal agrees with `outward_hint`."""
    n = cross(sub(p1, p0), sub(p2, p0))
    if dot(n, outward_hint) < 0.0:
        m.face(mat, [p0, p3, p2, p1], uv=(uv[0], uv[3], uv[2], uv[1]))
    else:
        m.face(mat, [p0, p1, p2, p3], uv=uv)


def _hex_box(m: ItemModel, mat: str, bot, top, top_mat: str | None = None, skip_bottom: bool = False) -> None:
    """Closed hexahedron from 4 bottom corners and 4 matching top corners.

    Automatically enforces outward winding for all 6 faces using centroid checks.
    """
    cx = sum(p[0] for p in bot + top) / 8.0
    cy = sum(p[1] for p in bot + top) / 8.0
    cz = sum(p[2] for p in bot + top) / 8.0
    ctr = (cx, cy, cz)

    def emit(fmat: str, quad) -> None:
        fc = (
            (quad[0][0] + quad[1][0] + quad[2][0] + quad[3][0]) * 0.25,
            (quad[0][1] + quad[1][1] + quad[2][1] + quad[3][1]) * 0.25,
            (quad[0][2] + quad[1][2] + quad[2][2] + quad[3][2]) * 0.25,
        )
        _oriented_quad(m, fmat, quad[0], quad[1], quad[2], quad[3], sub(fc, ctr))

    emit(top_mat or mat, top)
    if not skip_bottom:
        emit(mat, bot[::-1])
    for i in range(4):
        j = (i + 1) % 4
        emit(mat, (bot[i], bot[j], top[j], top[i]))


def _open_box(m: ItemModel, mat: str, center, size, top_mat: str | None = None) -> None:
    """Axis-aligned box omitting its buried bottom face (10 tris)."""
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
    _hex_box(m, mat, bot, top, top_mat=top_mat, skip_bottom=True)


def _disk(m: ItemModel, mat: str, center, r: float, n: int = 8, up: bool = True) -> None:
    cx, cy, cz = center
    pts = [(cx + r * cos(tau * i / n), cy + r * sin(tau * i / n), cz) for i in range(n)]
    if not up:
        pts.reverse()
    m.face(mat, pts, normals=[(0.0, 0.0, 1.0 if up else -1.0)] * n)


def _bevel_ring(
    m: ItemModel,
    wall_mat: str,
    rim_mat: str,
    inner_mat: str,
    cx: float,
    cy: float,
    z_bot: float,
    z_top: float,
    r_out: float,
    r_in: float,
    n: int = 8,
    phase: float = tau / 16.0,
) -> None:
    """Raised hollow turbine rim with outer wall, flat top lip, and inner well wall (6*n tris)."""
    dirs = [(cos(phase + tau * i / n), sin(phase + tau * i / n)) for i in range(n)]
    lo_o = [(cx + dx * r_out, cy + dy * r_out, z_bot) for dx, dy in dirs]
    hi_o = [(cx + dx * r_out, cy + dy * r_out, z_top) for dx, dy in dirs]
    lo_i = [(cx + dx * r_in, cy + dy * r_in, z_bot) for dx, dy in dirs]
    hi_i = [(cx + dx * r_in, cy + dy * r_in, z_top) for dx, dy in dirs]
    for i in range(n):
        j = (i + 1) % n
        u0, u1 = i / n, (i + 1) / n
        no = [(dirs[i][0], dirs[i][1], 0.0), (dirs[j][0], dirs[j][1], 0.0)]
        ni = [(-dirs[j][0], -dirs[j][1], 0.0), (-dirs[i][0], -dirs[i][1], 0.0)]
        m.face(
            wall_mat,
            [lo_o[i], lo_o[j], hi_o[j], hi_o[i]],
            uv=((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)),
            normals=[no[0], no[1], no[1], no[0]],
        )
        m.face(
            inner_mat,
            [lo_i[j], lo_i[i], hi_i[i], hi_i[j]],
            uv=((u1, 0.0), (u0, 0.0), (u0, 1.0), (u1, 1.0)),
            normals=[ni[0], ni[1], ni[1], ni[0]],
        )
        m.face(
            rim_mat,
            [hi_o[i], hi_o[j], hi_i[j], hi_i[i]],
            uv=((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)),
            normals=[Z] * 4,
        )


def _loft_quad_rings(m: ItemModel, mat: str, rings, cap_start: bool = True, cap_end: bool = True) -> None:
    """Loft a sequence of 4-vertex cross-section rings with guaranteed outward winding."""
    k = len(rings)
    for idx in range(k - 1):
        r0, r1 = rings[idx], rings[idx + 1]
        seg_c = mul(add(
            tuple(sum(p[a] for p in r0) * 0.25 for a in range(3)),
            tuple(sum(p[a] for p in r1) * 0.25 for a in range(3)),
        ), 0.5)
        for i in range(4):
            j = (i + 1) % 4
            quad = (r0[i], r0[j], r1[j], r1[i])
            fc = tuple(sum(p[a] for p in quad) * 0.25 for a in range(3))
            _oriented_quad(m, mat, quad[0], quad[1], quad[2], quad[3], sub(fc, seg_c))
    if cap_start:
        c0 = tuple(sum(p[a] for p in rings[0]) * 0.25 for a in range(3))
        c1 = tuple(sum(p[a] for p in rings[1]) * 0.25 for a in range(3))
        _oriented_quad(m, mat, rings[0][0], rings[0][1], rings[0][2], rings[0][3], sub(c0, c1))
    if cap_end:
        c0 = tuple(sum(p[a] for p in rings[-2]) * 0.25 for a in range(3))
        c1 = tuple(sum(p[a] for p in rings[-1]) * 0.25 for a in range(3))
        _oriented_quad(m, mat, rings[-1][0], rings[-1][1], rings[-1][2], rings[-1][3], sub(c1, c0))


def _cyl_cap_disc(m: ItemModel, mat: str, center, axis_dir, r: float, n: int = 6) -> None:
    """Thin flat polygonal disc facing along `axis_dir`."""
    w = unit(axis_dir)
    ref = Z if abs(w[2]) < 0.9 else (1.0, 0.0, 0.0)
    u = unit(cross(ref, w))
    v = cross(w, u)
    pts = [
        add(center, add(mul(u, r * cos(tau * i / n)), mul(v, r * sin(tau * i / n))))
        for i in range(n)
    ]
    m.face(mat, pts, normals=[w] * n)


# ---------------------------------------------------------------------------
# Splitters (4 tiers)
# ---------------------------------------------------------------------------

def _add_splitter_chevron(
    m: ItemModel,
    tier_top: str,
    tier_side: str,
    tier_skirt: str,
    cy: float,
) -> None:
    """One chunky Factorio splitter chevron bumper (`<` pointing toward -X) at Y=`cy`."""
    # Two mirrored swept halves (south half sy=-1, north half sy=+1) give a crisp
    # solid convex decomposition with zero concave ear-clipping artifacts.
    x_in = -0.056
    x_mid = -0.098
    x_skirt = -0.118
    half_y = 0.068
    arm_w = 0.030
    z_base = 0.012
    z_hood_bot = 0.060
    z_hood_top = 0.088

    for sy in (-1.0, 1.0):
        # Upper tier-colored chevron arm prism (pointing left at y=cy).
        # At the vertex (y=cy): x spans [x_mid, x_mid + arm_w]
        # At the outer end (y=cy + sy*half_y): x spans [x_in, x_in + arm_w]
        bot_h = [
            (x_mid, cy, z_hood_bot),
            (x_mid + arm_w, cy, z_hood_bot),
            (x_in + arm_w, cy + sy * half_y, z_hood_bot),
            (x_in, cy + sy * half_y, z_hood_bot),
        ]
        top_h = [
            (x_mid, cy, z_hood_top),
            (x_mid + arm_w, cy, z_hood_top),
            (x_in + arm_w, cy + sy * half_y, z_hood_top),
            (x_in, cy + sy * half_y, z_hood_top),
        ]
        _hex_box(m, tier_side, bot_h, top_h, top_mat=tier_top, skip_bottom=True)

        # Weathered sloped lower bumper skirt dropping outward from the chevron edge.
        bot_s = [
            (x_skirt, cy, z_base),
            (x_mid + arm_w, cy, z_base),
            (x_in + arm_w, cy + sy * half_y, z_base),
            (x_mid + 0.022, cy + sy * half_y, z_base),
        ]
        top_s = [
            (x_mid + 0.002, cy, z_hood_bot),
            (x_mid + arm_w, cy, z_hood_bot),
            (x_in + arm_w, cy + sy * half_y, z_hood_bot),
            (x_in + 0.002, cy + sy * half_y, z_hood_bot),
        ]
        _hex_box(m, tier_skirt, bot_s, top_s, top_mat=tier_skirt, skip_bottom=True)


def _add_splitter_turbine(
    m: ItemModel,
    iron_dk: str,
    steel: str,
    steel_hi: str,
    recess: str,
    cx: float,
    cy: float,
) -> None:
    """Recessed circular turbine/gear drum with radial fins and central hub."""
    # Hollow octagonal raised drum housing.
    _bevel_ring(
        m,
        wall_mat=iron_dk,
        rim_mat=steel_hi,
        inner_mat=recess,
        cx=cx,
        cy=cy,
        z_bot=0.036,
        z_top=0.082,
        r_out=0.058,
        r_in=0.041,
        n=8,
    )
    # Dark recessed floor disk inside the drum.
    _disk(m, recess, (cx, cy, 0.046), r=0.0415, n=8, up=True)

    # Many thin vanes from the hub to the rim, dark between them, as the icon's toothed wheels.
    for k in range(9):
        ang = tau * k / 9.0 + 0.35
        ca, sa = cos(ang), sin(ang)
        px, py = -sa, ca
        _oriented_quad(
            m,
            steel_hi,
            (cx + ca * 0.014 - px * 0.0025, cy + sa * 0.014 - py * 0.0025, 0.074),
            (cx + ca * 0.042 - px * 0.0055, cy + sa * 0.042 - py * 0.0055, 0.074),
            (cx + ca * 0.042 + px * 0.0055, cy + sa * 0.042 + py * 0.0055, 0.074),
            (cx + ca * 0.014 + px * 0.0025, cy + sa * 0.014 + py * 0.0025, 0.074),
            Z,
        )

    # Central raised turbine axle hub + dark slotted cap strip.
    m.cyl(steel, (cx, cy, 0.046), (cx, cy, 0.088), r=0.020, r2=0.018, n=6, caps=True, cap_mat=steel_hi)
    _oriented_quad(
        m,
        recess,
        (cx - 0.013, cy - 0.003, 0.0890),
        (cx + 0.013, cy - 0.003, 0.0890),
        (cx + 0.013, cy + 0.003, 0.0890),
        (cx - 0.013, cy + 0.003, 0.0890),
        Z,
    )


def _build_splitter(name: str, tier_hex: str) -> ItemModel:
    m = ItemModel(name)

    iron_dk = m.mat("iron_dk", "#32353a", metallic=0.80, roughness=0.60, kind="iron")
    iron = m.mat("iron", "#4a4d52", metallic=0.82, roughness=0.52, kind="iron")
    steel = m.mat("steel", "#6e7278", metallic=0.88, roughness=0.38, kind="metal")
    steel_hi = m.mat("steel_hi", "#aaa69c", metallic=0.92, roughness=0.28, kind="metal")
    recess = m.mat("recess", "#181a1e", metallic=0.35, roughness=0.84, kind="iron")
    rust_bar = m.mat("rust_bar", "#6e4d3c", metallic=0.58, roughness=0.70, kind="iron")

    tier_top = m.mat("tier_top", tier_hex, metallic=0.08, roughness=0.38, kind="painted")
    tier_side = m.mat("tier_side", tint_hex(tier_hex, 0.78), metallic=0.08, roughness=0.46, kind="painted")
    tier_skirt = m.mat("tier_skirt", mix_hex(tier_hex, "#36312d", 0.62), metallic=0.26, roughness=0.64, kind="iron")

    # 1. Heavy weathered dark-grey iron base deck (z = 0.000 .. 0.038).
    m.bevel_box(iron_dk, (0.006, 0.0, 0.019), (0.162, 0.284, 0.038), bevel=0.006, top_mat=iron)
    # Front and back low steel bumper lips.
    for sy in (-1.0, 1.0):
        _open_box(m, steel, (0.006, sy * 0.140, 0.015), (0.128, 0.022, 0.030), top_mat=steel_hi)
    # Central iron saddle bridge joining the twin turbine housings.
    _open_box(m, iron, (0.000, 0.0, 0.050), (0.118, 0.028, 0.028), top_mat=steel)

    # 2. Twin recessed top turbine/gear drums.
    drum_x = 0.000
    _add_splitter_turbine(m, iron_dk, steel, steel_hi, recess, drum_x, -0.072)
    _add_splitter_turbine(m, iron_dk, steel, steel_hi, recess, drum_x, 0.072)

    # 3. Right-hand longitudinal guide bar rail + roller rod (matches icon).
    rail_x = 0.072
    _open_box(m, iron_dk, (rail_x, 0.0, 0.052), (0.034, 0.268, 0.032), top_mat=steel)
    # Two raised steel clamping blocks along the guide rail.
    for cy in (-0.074, 0.074):
        _open_box(m, steel, (rail_x, cy, 0.080), (0.044, 0.056, 0.030), top_mat=steel_hi)
    # Exposed weathered inner roller bar running along the guide channel (ends buried inside yokes).
    m.cyl(rust_bar, (rail_x, -0.140, 0.082), (rail_x, 0.140, 0.082), r=0.013, n=6, caps=False)
    # End clamp yokes gripping the roller bar ends.
    for sy in (-1.0, 1.0):
        _open_box(m, iron_dk, (rail_x, sy * 0.136, 0.076), (0.038, 0.020, 0.034), top_mat=steel)

    # 4. Twin tier-colored angled chevron/bumper housings along the -X side edge.
    _add_splitter_chevron(m, tier_top, tier_side, tier_skirt, -0.072)
    _add_splitter_chevron(m, tier_top, tier_side, tier_skirt, 0.072)

    return m


# ---------------------------------------------------------------------------
# Inserters (6 variants)
# ---------------------------------------------------------------------------

def _add_arched_leg(m: ItemModel, mat: str, top_mat: str, base_x: float, angle: float, r_root: float, r_foot: float) -> None:
    """One curved Factorio tripod leg arching outward from the turret down to z=0."""
    ca, sa = cos(angle), sin(angle)
    px, py = -sa, ca

    def ring_at(r: float, z0: float, z1: float, hw: float):
        cx, cy = base_x + ca * r, sa * r
        return [
            (cx - px * hw, cy - py * hw, z0),
            (cx + px * hw, cy + py * hw, z0),
            (cx + px * hw, cy + py * hw, z1),
            (cx - px * hw, cy - py * hw, z1),
        ]

    # Root at turret wall -> curved knee crest -> grounded foot pad.
    rings = [
        ring_at(r_root, 0.016, 0.056, 0.017),
        ring_at((r_root + r_foot) * 0.56, 0.020, 0.048, 0.015),
        ring_at(r_foot, 0.000, 0.020, 0.017),
    ]
    _loft_quad_rings(m, mat, rings, cap_start=False, cap_end=True)
    # Slight bright foot cap bevel on outer end.
    cx, cy = base_x + ca * (r_foot - 0.008), sa * (r_foot - 0.008)
    _oriented_quad(
        m,
        top_mat,
        (cx - px * 0.015, cy - py * 0.015, 0.0205),
        (cx + px * 0.015, cy + py * 0.015, 0.0205),
        (base_x + ca * r_foot + px * 0.016, sa * r_foot + py * 0.016, 0.0205),
        (base_x + ca * r_foot - px * 0.016, sa * r_foot - py * 0.016, 0.0205),
        Z,
    )


def _add_pincer_jaw(m: ItemModel, tip_mat: str, x_back: float, x_tip: float, y_center: float, sy: float, z_mid: float, thick: float, spread: float) -> None:
    """One tapered steel pincer jaw blade facing toward -X."""
    hz = thick * 0.5
    # 5-point jaw silhouette matching the Factorio chamfered pincer claw.
    w_base = 0.017 * spread
    y_out = y_center + sy * w_base
    y_in = y_center - sy * (0.008 * spread)
    y_tip_out = y_center + sy * (0.006 * spread)
    y_tip_in = y_center - sy * (0.009 * spread)
    x_bend = x_back + (x_tip - x_back) * 0.58

    pts_xy = [
        (x_back, y_in),
        (x_back, y_out),
        (x_bend, y_out),
        (x_tip, y_tip_out),
        (x_tip, y_tip_in),
    ]
    m.prism(tip_mat, pts_xy, z_mid - hz, z_mid + hz, cap_mat=tip_mat)


def _build_inserter(
    name: str,
    body_hex: str,
    dark_hex: str,
    *,
    is_long: bool = False,
    is_bulk: bool = False,
    trim_hex: str | None = None,
    elbow_accent_hex: str = "#5c6066",
) -> ItemModel:
    m = ItemModel(name)

    body_mat = m.mat("body", body_hex, metallic=0.14, roughness=0.44, kind="painted")
    body_dk = m.mat("body_dk", dark_hex, metallic=0.22, roughness=0.52, kind="painted")
    steel_hi = m.mat("steel_hi", "#d0d6dc", metallic=0.92, roughness=0.26, kind="metal")
    joint_steel = m.mat("joint_steel", elbow_accent_hex, metallic=0.86, roughness=0.40, kind="metal")
    joint_dk = m.mat("joint_dk", "#32363c", metallic=0.82, roughness=0.54, kind="iron")
    recess = m.mat("recess", "#181a1e", metallic=0.30, roughness=0.86, kind="iron")
    trim_mat = (
        m.mat("trim", trim_hex, metallic=0.10, roughness=0.38, kind="painted")
        if trim_hex is not None
        else body_mat
    )

    # Proportions tuned per variant while keeping all items cleanly inside bounds.
    base_x = 0.056 if is_long else 0.044
    elbow_x = 0.118 if is_long else 0.098
    elbow_z = 0.214 if is_long else 0.172
    wrist_x = -0.104 if is_long else (-0.088 if is_bulk else -0.078)
    wrist_z = 0.198 if is_long else 0.158
    boom_w = 0.030 if is_bulk else 0.025
    boom_h = 0.026 if is_bulk else 0.022
    claw_scale = 1.18 if is_bulk else 1.00
    jaw_len = 0.058 if is_bulk else 0.052
    jaw_thick = 0.018 if is_bulk else 0.015

    # 1. Flared 3-legged tripod base (matching every Factorio inserter icon).
    # Angles: front-left (-150°), front-right (-35°), back (+82°).
    for ang_deg in (-150.0, -35.0, 82.0):
        _add_arched_leg(m, body_dk, body_mat, base_x, ang_deg * tau / 360.0, r_root=0.046, r_foot=0.098)

    # Central outer base housing cylinder (slightly raised above ground on legs).
    base_top_mat = trim_mat if trim_hex is not None else body_mat
    m.cyl(body_dk, (base_x, 0.0, 0.012), (base_x, 0.0, 0.060), r=0.056, n=10, caps=True, cap_mat=base_top_mat)
    # Recessed dark turntable well + inner steel bearing collar + swivel turret hub.
    _disk(m, recess, (base_x, 0.0, 0.0622), r=0.042, n=10, up=True)
    m.cyl(joint_steel, (base_x, 0.0, 0.061), (base_x, 0.0, 0.071), r=0.030, n=8, caps=True, cap_mat=joint_dk)
    m.cyl(joint_dk, (base_x, 0.0, 0.069), (base_x, 0.0, 0.081), r=0.019, n=8, caps=True, cap_mat=joint_steel)

    if trim_hex is not None:
        # Bright yellow outer rim band wrapping the upper turret base edge.
        m.cyl(trim_mat, (base_x, 0.0, 0.049), (base_x, 0.0, 0.0605), r=0.0575, n=10, caps=False)

    # 2. Angled lower arm boom rising from swivel hub up-right to the elbow.
    lower_a = (base_x + 0.002, 0.0, 0.074)
    lower_b = (elbow_x, 0.0, elbow_z)
    m.beam(body_mat, lower_a, lower_b, w=boom_w, h=boom_h, up=Z)
    if trim_hex is not None:
        # Bright yellow accent stripe along the front/top edge of the lower boom.
        l_dir = unit(sub(lower_b, lower_a))
        l_u = unit(cross(Z, l_dir))
        l_v = cross(l_dir, l_u)
        l_off = add(mul(l_v, boom_h * 0.50), mul(l_u, 0.0))
        m.beam(trim_mat, add(lower_a, l_off), add(lower_b, l_off), w=0.012, h=0.008, up=Z)

    # 3. Circular steel elbow bearing joint (twin flanking discs + inner axle + dark pin holes).
    m.cyl(joint_dk, (elbow_x, -0.022, elbow_z), (elbow_x, 0.022, elbow_z), r=0.017, n=8, caps=False)
    for sy in (-1.0, 1.0):
        y0 = sy * 0.016
        y1 = sy * 0.032
        a, b = (elbow_x, min(y0, y1), elbow_z), (elbow_x, max(y0, y1), elbow_z)
        m.cyl(joint_steel, a, b, r=0.027, n=8, caps=True, cap_mat=joint_steel)
        _cyl_cap_disc(m, recess, (elbow_x, sy * 0.0332, elbow_z), (0.0, sy, 0.0), r=0.012, n=6)

    # 4. Upper forearm boom extending horizontally toward -X.
    upper_a = (elbow_x - 0.008, 0.0, elbow_z - 0.002)
    upper_b = (wrist_x + 0.012, 0.0, wrist_z)
    u_w = boom_w + 0.002
    u_h = boom_h
    m.beam(body_mat, upper_a, upper_b, w=u_w, h=u_h, up=Z)

    # Build exact local frame for the upper forearm boom so cutouts/stripes sit flush with zero clipping.
    u_dir = unit(sub(upper_b, upper_a))
    u_side = unit(cross(Z, u_dir))
    u_up = cross(u_dir, u_side)

    # Twin recessed dark cutout windows along the forearm boom (or yellow rail for stack-inserter).
    if trim_hex is not None:
        s_a = add(add(upper_a, mul(u_dir, 0.014)), mul(u_up, u_h * 0.50))
        s_b = add(add(upper_b, mul(u_dir, -0.012)), mul(u_up, u_h * 0.50))
        m.beam(trim_mat, s_a, s_b, w=0.013, h=0.008, up=Z)
    else:
        for t in (0.34, 0.62):
            wc = add(upper_a, mul(sub(upper_b, upper_a), t))
            hw = u_w * 0.5 + 0.0018
            hh = u_h * 0.5 + 0.0018
            dl = 0.010
            sw = 0.007
            sh = 0.006
            # Top dark hole quad flush with the sloped boom top.
            tc = add(wc, mul(u_up, hh))
            _oriented_quad(
                m,
                recess,
                add(tc, add(mul(u_dir, -dl), mul(u_side, -sw))),
                add(tc, add(mul(u_dir, dl), mul(u_side, -sw))),
                add(tc, add(mul(u_dir, dl), mul(u_side, sw))),
                add(tc, add(mul(u_dir, -dl), mul(u_side, sw))),
                u_up,
            )
            # Flanking side dark hole quads flush with the sloped boom sides.
            for sg in (-1.0, 1.0):
                sc = add(wc, mul(u_side, sg * hw))
                _oriented_quad(
                    m,
                    recess,
                    add(sc, add(mul(u_dir, -dl), mul(u_up, -sh))),
                    add(sc, add(mul(u_dir, dl), mul(u_up, -sh))),
                    add(sc, add(mul(u_dir, dl), mul(u_up, sh))),
                    add(sc, add(mul(u_dir, -dl), mul(u_up, sh))),
                    mul(u_side, sg),
                )

    # 5. Chunky wrist / claw shoulder housing.
    wrist_w = 0.036 * claw_scale
    wrist_d = 0.096 * claw_scale
    wrist_h = 0.036 * claw_scale
    m.bevel_box(body_dk, (wrist_x, 0.0, wrist_z), (wrist_w, wrist_d, wrist_h), bevel=0.006, top_mat=body_mat)

    if trim_hex is not None:
        # Unmistakable bright yellow cheek guards wrapping the outer corners of the stack-inserter wrist.
        for sy in (-1.0, 1.0):
            pts_xy = [
                (wrist_x - 0.021, sy * 0.015),
                (wrist_x + 0.021, sy * 0.044),
                (wrist_x + 0.018, sy * 0.053),
                (wrist_x - 0.021, sy * 0.053),
            ]
            m.prism(trim_mat, pts_xy, wrist_z - 0.020, wrist_z + 0.021, cap_mat=trim_mat)

    # 6. Open twin steel-tipped pincer jaws facing -X.
    x_back = wrist_x - wrist_w * 0.44
    x_tip = x_back - jaw_len
    for sy in (-1.0, 1.0):
        _add_pincer_jaw(
            m,
            steel_hi,
            x_back=x_back,
            x_tip=x_tip,
            y_center=sy * (0.030 * claw_scale),
            sy=sy,
            z_mid=wrist_z,
            thick=jaw_thick,
            spread=claw_scale,
        )

    return m


# ---------------------------------------------------------------------------
# Builders Registry & Exporter
# ---------------------------------------------------------------------------

BUILDERS = {
    # Splitters (4)
    "splitter": lambda: _build_splitter("splitter", "#e8a81c"),
    "fast-splitter": lambda: _build_splitter("fast-splitter", "#dc3028"),
    "express-splitter": lambda: _build_splitter("express-splitter", "#26a4f0"),
    "turbo-splitter": lambda: _build_splitter("turbo-splitter", "#7ce01e"),
    # Inserters (6)
    "burner-inserter": lambda: _build_inserter(
        "burner-inserter", "#96928c", "#625e5a", elbow_accent_hex="#7c6a5a",
    ),
    "inserter": lambda: _build_inserter(
        "inserter", "#d89a22", "#a47218", elbow_accent_hex="#64686e",
    ),
    "long-handed-inserter": lambda: _build_inserter(
        "long-handed-inserter", "#c82e24", "#922018", is_long=True, elbow_accent_hex="#64686e",
    ),
    "fast-inserter": lambda: _build_inserter(
        "fast-inserter", "#1e96dc", "#146aa8", elbow_accent_hex="#64686e",
    ),
    "bulk-inserter": lambda: _build_inserter(
        "bulk-inserter", "#6cc224", "#4a8a16", is_bulk=True, elbow_accent_hex="#64686e",
    ),
    "stack-inserter": lambda: _build_inserter(
        "stack-inserter", "#d8dadc", "#9ea2a6", trim_hex="#e8c01c", elbow_accent_hex="#6c7076",
    ),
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
