"""Wave 5 Foundry PBR 3D items: 6 miniature production & research buildings.

Builds Factorio 2.1 miniature belt/ground items in Z-up tile coords (+X east,
+Y north, +Z up; front faces -Y -> Godot +Z) via item_forge.ItemModel and exports
glTF 2.0 binaries to model-packs/foundry/items/:
  - assembling-machine-3
  - oil-refinery
  - chemical-plant
  - centrifuge
  - lab
  - beacon
"""
from __future__ import annotations

from math import cos, radians, sin, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import (  # noqa: E402
    ItemModel,
    Z,
    add,
    basis,
    cross,
    dot,
    length,
    mul,
    sub,
    unit,
)

REPO_ROOT = HERE.parents[2]
OUT_DIR = REPO_ROOT / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Compact watertight geometry helpers (positive signed volume, bad_wind == 0)
# ---------------------------------------------------------------------------

def _tri_strut(m: ItemModel, mat: str, a, b, half_w: float, depth: float, outward_hint=Z) -> None:
    """Closed 3-sided prism strut from `a` to `b` (8 tris vs 12 for beam()).

    Base lies slightly recessed along `-outward_hint`; ridge faces `+outward_hint`.
    """
    axis = sub(b, a)
    ln = length(axis)
    if ln < 1e-9:
        return
    d = mul(axis, 1.0 / ln)
    # Build right-handed frame (u, v, d) with v aligned near outward_hint.
    v = sub(outward_hint, mul(d, dot(outward_hint, d)))
    if length(v) < 1e-6:
        u, v = basis(d)
    else:
        v = unit(v)
        u = unit(cross(v, d))

    # CCW triangle around +d: (-u, -0.35*d), (+u, -0.35*d), (0, +depth)
    offsets = (
        add(mul(u, -half_w), mul(v, -depth * 0.45)),
        add(mul(u, half_w), mul(v, -depth * 0.45)),
        mul(v, depth * 0.85),
    )
    r0 = [add(a, o) for o in offsets]
    r1 = [add(b, o) for o in offsets]
    for i in range(3):
        j = (i + 1) % 3
        m.face(mat, [r0[i], r0[j], r1[j], r1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(mat, r0[::-1], normals=[mul(d, -1.0)] * 3)
    m.face(mat, r1, normals=[d] * 3)


def _hollow_taper_casing(
    m: ItemModel,
    side_mat: str,
    rim_mat: str,
    deck_mat: str,
    bot_hx: float,
    bot_hy: float,
    top_hx: float,
    top_hy: float,
    in_hx: float,
    in_hy: float,
    height: float,
    deck_z: float,
) -> None:
    """Watertight tapered square machine casing with recessed flat top deck (28 tris)."""
    bot_o = [(-bot_hx, -bot_hy, 0.0), (bot_hx, -bot_hy, 0.0), (bot_hx, bot_hy, 0.0), (-bot_hx, bot_hy, 0.0)]
    top_o = [(-top_hx, -top_hy, height), (top_hx, -top_hy, height), (top_hx, top_hy, height), (-top_hx, top_hy, height)]
    top_i = [(-in_hx, -in_hy, height), (in_hx, -in_hy, height), (in_hx, in_hy, height), (-in_hx, in_hy, height)]
    deck_i = [(-in_hx, -in_hy, deck_z), (in_hx, -in_hy, deck_z), (in_hx, in_hy, deck_z), (-in_hx, in_hy, deck_z)]

    # Bottom cap (-Z)
    m.face(side_mat, bot_o[::-1], normals=[(0.0, 0.0, -1.0)] * 4)
    # Recessed deck floor (+Z)
    m.face(deck_mat, deck_i, uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[Z] * 4)
    for i in range(4):
        j = (i + 1) % 4
        # Outer tapered wall
        m.face(side_mat, [bot_o[i], bot_o[j], top_o[j], top_o[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        # Top rim strip (+Z)
        m.face(rim_mat, [top_o[i], top_o[j], top_i[j], top_i[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[Z] * 4)
        # Inner cavity wall facing inward
        m.face(rim_mat, [deck_i[j], deck_i[i], top_i[i], top_i[j]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _gear_6(
    m: ItemModel,
    mat: str,
    bore_mat: str,
    center,
    r_out: float,
    r_root: float,
    r_bore: float,
    thick: float,
    phase: float = 0.0,
) -> None:
    """Crisp closed 6-tooth gear (92 tris) + closed hexagonal dark bore disc (20 tris).

    Explicit root-12-gon + 6 tooth-quad cap triangulation guarantees zero ear-clip
    slivers, watertight edges (bad_wind=0), and positive signed volume.
    """
    cx, cy, cz = center
    z0, z1 = cz, cz + thick
    teeth = 6
    # Half angular width of each tooth tip / base (slightly tapered for chunky crispness)
    a_base = tau / (teeth * 4.0) * 1.12
    a_tip = tau / (teeth * 4.0) * 0.90

    ring_xy = []
    # Root 12-gon vertices: 2 per tooth (start, end)
    root_idx = []
    tooth_quads = []  # (i_r0, i_r1, i_t1, i_t0) in outer list
    for k in range(teeth):
        ang = phase + tau * k / teeth
        i_r0 = len(ring_xy)
        ring_xy.append((cx + r_root * cos(ang - a_base), cy + r_root * sin(ang - a_base)))
        i_t0 = len(ring_xy)
        ring_xy.append((cx + r_out * cos(ang - a_tip), cy + r_out * sin(ang - a_tip)))
        i_t1 = len(ring_xy)
        ring_xy.append((cx + r_out * cos(ang + a_tip), cy + r_out * sin(ang + a_tip)))
        i_r1 = len(ring_xy)
        ring_xy.append((cx + r_root * cos(ang + a_base), cy + r_root * sin(ang + a_base)))
        root_idx.extend((i_r0, i_r1))
        tooth_quads.append((i_r0, i_r1, i_t1, i_t0))

    n = len(ring_xy)
    lo = [(x, y, z0) for x, y in ring_xy]
    hi = [(x, y, z1) for x, y in ring_xy]

    # Outer perimeter walls (24 quads = 48 tris)
    for i in range(n):
        j = (i + 1) % n
        m.face(mat, [lo[i], lo[j], hi[j], hi[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))

    # Top & bottom root 12-gon (convex -> 10 tris each)
    m.face(mat, [hi[i] for i in root_idx], normals=[Z] * len(root_idx))
    m.face(mat, [lo[i] for i in reversed(root_idx)], normals=[(0.0, 0.0, -1.0)] * len(root_idx))

    # Top & bottom 6 tooth quads (12 tris each; CCW viewed from outside)
    for i_r0, i_r1, i_t1, i_t0 in tooth_quads:
        m.face(mat, [hi[i_r0], hi[i_t0], hi[i_t1], hi[i_r1]], uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[Z] * 4)
        m.face(mat, [lo[i_r1], lo[i_t1], lo[i_t0], lo[i_r0]], uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[(0.0, 0.0, -1.0)] * 4)

    # Dark recessed center bore disc sitting cleanly above top face (no z-fighting)
    bz0 = z1 - 0.001
    bz1 = z1 + 0.0022
    m.cyl(bore_mat, (cx, cy, bz0), (cx, cy, bz1), r_bore, n=6, caps=True, smooth=False)


# ---------------------------------------------------------------------------
# 1. assembling-machine-3
# ---------------------------------------------------------------------------

def assembling_machine_3() -> ItemModel:
    m = ItemModel("assembling-machine-3")

    moss_side = m.mat("moss_side", "#4e7a34", metallic=0.0, roughness=0.62, kind="painted")
    moss_rim = m.mat("moss_rim", "#648442", metallic=0.0, roughness=0.56, kind="painted")
    armor = m.mat("armor", "#3e463a", metallic=0.55, roughness=0.56, kind="iron")
    deck = m.mat("deck", "#383428", metallic=0.35, roughness=0.70, kind="iron")
    gear_mat = m.mat("gear", "#d8dadc", metallic=0.35, roughness=0.34, kind="metal")
    bore_mat = m.mat("bore", "#1d201c", metallic=0.25, roughness=0.78, kind="iron")
    brass = m.mat("brass", "#a68632", metallic=0.72, roughness=0.38, kind="metal")

    bot_hx, bot_hy = 0.132, 0.130
    top_hx, top_hy = 0.116, 0.114
    in_hx, in_hy = 0.098, 0.096
    h_case = 0.122
    deck_z = 0.094

    # 1. Tapered moss-green chamfered housing with raised rim & dark recessed top deck (28 tris)
    _hollow_taper_casing(
        m, moss_side, moss_rim, deck,
        bot_hx, bot_hy, top_hx, top_hy, in_hx, in_hy,
        h_case, deck_z,
    )

    # 2. Ribbed armor sides: 2 vertical chamfered steel ribs on each of the 4 sloped faces (64 tris)
    for side in range(4):
        for off in (-0.044, 0.044):
            if side == 0:  # front (-Y)
                a = (off, -bot_hy - 0.002, 0.008)
                b = (off * 0.88, -top_hy - 0.002, h_case - 0.006)
                hint = (0.0, -1.0, 0.12)
            elif side == 1:  # back (+Y)
                a = (off, bot_hy + 0.002, 0.008)
                b = (off * 0.88, top_hy + 0.002, h_case - 0.006)
                hint = (0.0, 1.0, 0.12)
            elif side == 2:  # right (+X)
                a = (bot_hx + 0.002, off, 0.008)
                b = (top_hx + 0.002, off * 0.88, h_case - 0.006)
                hint = (1.0, 0.0, 0.12)
            else:  # left (-X)
                a = (-bot_hx - 0.002, off, 0.008)
                b = (-top_hx - 0.002, off * 0.88, h_case - 0.006)
                hint = (-1.0, 0.0, 0.12)
            _tri_strut(m, armor, a, b, half_w=0.011, depth=0.012, outward_hint=hint)

    # 3. EXACTLY 3 crisp white-grey interlocking gears cleanly seated on the dark top deck (336 tris)
    # Equilateral triangle layout (spacing ~0.078) inside +/-0.098 deck cavity.
    # Slight Z height stagger eliminates any coplanar overlap at tooth tips.
    _gear_6(m, gear_mat, bore_mat, (-0.036, 0.036, deck_z), r_out=0.044, r_root=0.030, r_bore=0.015, thick=0.036, phase=0.18)
    _gear_6(m, gear_mat, bore_mat, (-0.036, -0.040, deck_z), r_out=0.044, r_root=0.030, r_bore=0.015, thick=0.040, phase=0.70)
    _gear_6(m, gear_mat, bore_mat, (0.033, -0.002, deck_z), r_out=0.044, r_root=0.030, r_bore=0.015, thick=0.034, phase=0.44)

    # 4. Tiny brass corner indicator stud in the back-right deck corner (12 tris)
    m.box(brass, (0.068, 0.068, deck_z + 0.012), (0.022, 0.022, 0.024))

    return m


# ---------------------------------------------------------------------------
# 2. oil-refinery
# ---------------------------------------------------------------------------

def oil_refinery() -> ItemModel:
    m = ItemModel("oil-refinery")

    base_dk = m.mat("base_dk", "#4a3c34", metallic=0.65, roughness=0.58, kind="iron")
    base_top = m.mat("base_top", "#6a5444", metallic=0.68, roughness=0.50, kind="metal")
    tower = m.mat("tower", "#e4d8c4", metallic=0.12, roughness=0.54, kind="painted")
    tower_hi = m.mat("tower_hi", "#f4ead8", metallic=0.10, roughness=0.50, kind="painted")
    copper = m.mat("copper", "#dc5a14", metallic=0.68, roughness=0.38, kind="metal")
    pipe_mat = m.mat("pipe", "#b4b0a4", metallic=0.78, roughness=0.42, kind="metal")
    flue = m.mat("flue", "#202226", metallic=0.40, roughness=0.78, kind="iron")

    # 1. Heavy dark steel base deck (18 tris)
    m.bevel_box(base_dk, (0.0, 0.0, 0.015), (0.276, 0.252, 0.030), bevel=0.008, top_mat=base_top)

    # 2. Primary tall front-left distillation tower (-0.064, -0.024)
    tx1, ty1 = -0.064, -0.024
    m.cyl(tower, (tx1, ty1, 0.026), (tx1, ty1, 0.088), 0.056, n=8, r2=0.050, smooth=True)
    m.cyl(copper, (tx1, ty1, 0.084), (tx1, ty1, 0.104), 0.053, n=8, r2=0.042, smooth=True)
    m.cyl(tower_hi, (tx1, ty1, 0.100), (tx1, ty1, 0.212), 0.039, n=8, r2=0.036, smooth=True)
    m.cyl(copper, (tx1, ty1, 0.204), (tx1, ty1, 0.228), 0.040, n=8, r2=0.024, cap_mat=flue, smooth=True)

    # 3. Secondary tall front-right distillation tower (+0.058, -0.028)
    tx2, ty2 = 0.058, -0.028
    m.cyl(tower, (tx2, ty2, 0.026), (tx2, ty2, 0.080), 0.048, n=8, r2=0.044, smooth=True)
    m.cyl(copper, (tx2, ty2, 0.076), (tx2, ty2, 0.094), 0.047, n=8, r2=0.038, smooth=True)
    m.cyl(tower_hi, (tx2, ty2, 0.090), (tx2, ty2, 0.194), 0.035, n=8, r2=0.032, smooth=True)
    m.cyl(copper, (tx2, ty2, 0.186), (tx2, ty2, 0.208), 0.036, n=8, r2=0.022, cap_mat=flue, smooth=True)

    # 4. Shorter rear storage cylinder (+0.002, +0.068)
    sx, sy = 0.002, 0.068
    m.cyl(tower, (sx, sy, 0.026), (sx, sy, 0.120), 0.052, n=8, cap_mat=tower_hi, smooth=True)
    m.cyl(copper, (sx, sy, 0.076), (sx, sy, 0.094), 0.055, n=8, smooth=True)
    m.cyl(tower_hi, (sx, sy, 0.118), (sx, sy, 0.144), 0.050, n=8, r2=0.022, smooth=True)

    # 5. Curved grey overhead connecting pipe arcing between the twin towers
    pipe_pts = (
        (tx1, ty1, 0.222),
        (tx1, ty1, 0.264),
        (tx2, ty2, 0.252),
        (tx2, ty2, 0.200),
    )
    for a, b in zip(pipe_pts[:-1], pipe_pts[1:]):
        m.cyl(pipe_mat, a, b, 0.013, n=5, caps=True, smooth=True)
    # Compact lower front manifold pipe linking Tower 1 & Tower 2
    low_pts = (
        (tx1 + 0.018, ty1 - 0.030, 0.062),
        (0.0, -0.096, 0.056),
        (tx2 - 0.014, ty2 - 0.028, 0.060),
    )
    for a, b in zip(low_pts[:-1], low_pts[1:]):
        m.cyl(pipe_mat, a, b, 0.014, n=5, caps=True, smooth=True)

    return m


# ---------------------------------------------------------------------------
# 3. chemical-plant
# ---------------------------------------------------------------------------

def chemical_plant() -> ItemModel:
    m = ItemModel("chemical-plant")

    base = m.mat("base", "#36383c", metallic=0.68, roughness=0.58, kind="iron")
    ochre = m.mat("ochre", "#e4b022", metallic=0.14, roughness=0.46, kind="painted")
    ochre_dk = m.mat("ochre_dk", "#8e6e20", metallic=0.18, roughness=0.56, kind="painted")
    steel = m.mat("steel", "#aaa89c", metallic=0.80, roughness=0.38, kind="metal")
    stack = m.mat("stack", "#8c6c34", metallic=0.72, roughness=0.52, kind="iron")
    flue = m.mat("flue", "#181a1e", metallic=0.25, roughness=0.86, kind="iron")
    valve_red = m.mat("valve_red", "#b8362a", metallic=0.20, roughness=0.50, kind="painted")
    cyan = m.mat("cyan", "#24b4f8", metallic=0.0, roughness=0.14, kind="emissive", glow=(0.06, 0.34, 0.55))

    # 1. Dark steel industrial base deck (18 tris)
    m.bevel_box(base, (0.0, 0.0, 0.014), (0.278, 0.244, 0.028), bevel=0.008)

    # 2. Chunky ochre-yellow main tank housing (18 tris)
    m.bevel_box(ochre_dk, (-0.018, 0.006, 0.086), (0.194, 0.172, 0.120), bevel=0.022, top_mat=ochre)

    # 3. Left rounded ochre auxiliary tank dome & top mounting collar (28 + 28 + 16 = 72 tris)
    m.cyl(ochre, (-0.088, 0.036, 0.028), (-0.088, 0.036, 0.150), 0.052, n=8, smooth=True)
    m.dome(ochre, (-0.088, 0.036, 0.148), rx=0.052, ry=0.052, rz=0.028, segs=8, rings=2, bottom=True, smooth=True)
    m.cyl(stack, (0.004, 0.008, 0.140), (0.004, 0.008, 0.176), 0.040, n=8, cap_mat=steel, smooth=True)

    # 4. Bright glowing cyan-blue glass window/vat on front face (-Y) with steel bezel frame
    vy = -0.083
    m.box(cyan, (-0.018, vy, 0.074), (0.112, 0.014, 0.062))
    m.box(ochre_dk, (-0.018, vy - 0.004, 0.110), (0.132, 0.018, 0.014))  # top bezel
    m.box(ochre_dk, (-0.018, vy - 0.004, 0.038), (0.132, 0.018, 0.014))  # bottom bezel
    m.box(ochre_dk, (-0.078, vy - 0.004, 0.074), (0.014, 0.018, 0.082))  # left bezel
    m.box(ochre_dk, (0.042, vy - 0.004, 0.074), (0.014, 0.018, 0.082))   # right bezel

    # 5. Right short dark chimney stack on flared ochre collar
    cx, cy = 0.094, 0.018
    m.cyl(ochre_dk, (cx, cy, 0.028), (cx, cy, 0.118), 0.048, n=8, r2=0.042, smooth=True)
    m.cyl(stack, (cx, cy, 0.114), (cx, cy, 0.272), 0.032, n=8, r2=0.028, cap_mat=flue, smooth=True)
    m.cyl(steel, (cx, cy, 0.262), (cx, cy, 0.288), 0.036, n=8, cap_mat=flue, smooth=True)

    # 6. Curved steel top pipe connecting left dome to central reactor collar
    top_pipe = (
        (-0.088, 0.036, 0.170),
        (-0.084, 0.030, 0.214),
        (0.002, 0.010, 0.216),
        (0.004, 0.008, 0.172),
    )
    for a, b in zip(top_pipe[:-1], top_pipe[1:]):
        m.cyl(steel, a, b, 0.014, n=6, caps=True, smooth=True)

    # 7. Front-left feed pipe stub + small red valve wheel accent
    m.cyl(steel, (-0.112, -0.056, 0.028), (-0.112, -0.056, 0.106), 0.012, n=6, caps=True, smooth=True)
    m.cyl(steel, (-0.112, -0.056, 0.100), (-0.094, -0.010, 0.116), 0.012, n=6, caps=True, smooth=True)
    m.box(valve_red, (-0.112, -0.072, 0.052), (0.026, 0.014, 0.026))

    return m


# ---------------------------------------------------------------------------
# 4. centrifuge
# ---------------------------------------------------------------------------

def centrifuge() -> ItemModel:
    m = ItemModel("centrifuge")

    base_dk = m.mat("base_dk", "#323638", metallic=0.68, roughness=0.58, kind="iron")
    metal_hi = m.mat("metal_hi", "#dcdecc", metallic=0.30, roughness=0.38, kind="metal")
    metal_dk = m.mat("metal_dk", "#aeb09e", metallic=0.34, roughness=0.48, kind="metal")
    well = m.mat("well", "#1c2020", metallic=0.30, roughness=0.82, kind="iron")
    rotor = m.mat("rotor", "#d8a828", metallic=0.45, roughness=0.40, kind="metal")
    glow_green = m.mat("glow_green", "#38f038", metallic=0.0, roughness=0.18, kind="emissive", glow=(0.08, 0.55, 0.10))

    # 1. Dark steel hexagonal base plinth (20 tris)
    m.cyl(base_dk, (0.0, 0.0, 0.0), (0.0, 0.0, 0.028), 0.146, n=6, smooth=False)

    # 2. Three clustered vertical metallic canisters in a tight triangle (front-left, front-right, back)
    canisters = (
        (-0.068, -0.044, 0.172),  # front-left (slightly lower)
        (0.068, -0.042, 0.186),   # front-right
        (0.000, 0.066, 0.194),    # rear-center (slightly tallest)
    )
    for cx, cy, top_z in canisters:
        band0 = top_z - 0.066
        band1 = top_z - 0.040
        # Pale perforated drum, most of the canister's height
        m.cyl(metal_hi, (cx, cy, 0.024), (cx, cy, band0 + 0.002), 0.066, n=8, caps=False)
        # Its two rows of round holes on the faces the camera sees
        for row, z in enumerate((band0 - 0.022, band0 - 0.054)):
            for face in ((4, 5, 6, 7) if row == 0 else (5, 6)):
                ang = tau * (face + 0.5) / 8.0
                out = (cos(ang), sin(ang), 0.0)
                side = (-sin(ang), cos(ang), 0.0)
                d = 0.066 * cos(tau / 16.0) + 0.0012
                mid = (cx + out[0] * d, cy + out[1] * d, z)
                m.face(well, [(mid[0] - side[0] * 0.011, mid[1] - side[1] * 0.011, z), (mid[0], mid[1], z - 0.011),
                              (mid[0] + side[0] * 0.011, mid[1] + side[1] * 0.011, z), (mid[0], mid[1], z + 0.011)])
        # Glowing green ring near the top, a pale collar over it, the glowing mouth
        m.cyl(glow_green, (cx, cy, band0), (cx, cy, band1), 0.058, n=8, caps=False)
        m.cyl(metal_dk, (cx, cy, band1), (cx, cy, top_z - 0.012), 0.068, n=8, r2=0.062, cap_mat=metal_hi)
        m.cyl(glow_green, (cx, cy, top_z - 0.012), (cx, cy, top_z), 0.044, n=8, r2=0.040, cap_mat=well)
        # Tiny yellow center rotor cap
        m.box(rotor, (cx, cy, top_z + 0.008), (0.028, 0.028, 0.018))

    # 3. Short dark curved pipe joining the two front canister bases
    p_pts = (
        (-0.040, -0.088, 0.042),
        (0.0, -0.112, 0.036),
        (0.040, -0.088, 0.042),
    )
    for a, b in zip(p_pts[:-1], p_pts[1:]):
        m.cyl(metal_dk, a, b, 0.014, n=6, caps=True, smooth=True)

    return m


# ---------------------------------------------------------------------------
# 5. lab
# ---------------------------------------------------------------------------

def lab() -> ItemModel:
    m = ItemModel("lab")

    gun_dk = m.mat("gun_dk", "#545c66", metallic=0.76, roughness=0.48, kind="metal")
    gun_hi = m.mat("gun_hi", "#7c848c", metallic=0.80, roughness=0.38, kind="metal")
    strut_mat = m.mat("strut", "#c0c8d2", metallic=0.78, roughness=0.34, kind="metal")
    dome_lo = m.mat("dome_lo", "#2a6cf0", metallic=0.0, roughness=0.14, kind="emissive", glow=(0.08, 0.22, 0.65))
    dome_hi = m.mat("dome_hi", "#3c9eff", metallic=0.0, roughness=0.12, kind="emissive", glow=(0.10, 0.30, 0.72))

    # 1. Chunky circular weathered gunmetal two-tier ring base (36 + 36 = 72 tris)
    m.cyl(gun_dk, (0.0, 0.0, 0.0), (0.0, 0.0, 0.038), 0.144, n=10, r2=0.136, cap_mat=gun_hi, smooth=True)
    m.cyl(gun_hi, (0.0, 0.0, 0.034), (0.0, 0.0, 0.056), 0.132, n=10, r2=0.126, smooth=True)

    # 2. Faceted glowing blue geodesic dome (segs=8, staggered ring + apex)
    segs = 8
    rx = 0.122
    rz = 0.146
    z_base = 0.052
    phi1 = radians(43.0)
    r0 = [(rx * cos(tau * i / segs), rx * sin(tau * i / segs), z_base) for i in range(segs)]
    r1 = [
        (
            rx * cos(phi1) * cos(tau * (i + 0.5) / segs),
            rx * cos(phi1) * sin(tau * (i + 0.5) / segs),
            z_base + rz * sin(phi1),
        )
        for i in range(segs)
    ]
    apex = (0.0, 0.0, z_base + rz)

    # Closed flat dome bottom cap (-Z)
    m.face(gun_dk, r0[::-1], normals=[(0.0, 0.0, -1.0)] * segs)

    # Geodesic glass triangles (flat-shaded per facet for crisp gem look!)
    for i in range(segs):
        j = (i + 1) % segs
        # Band 0 -> 1: two outward CCW triangles per sector
        m.face(dome_lo, [r0[i], r0[j], r1[i]], uv=((0, 0), (1, 0), (0.5, 1)))
        m.face(dome_lo, [r1[i], r0[j], r1[j]], uv=((0, 1), (0.5, 0), (1, 1)))
        # Band 1 -> Apex: brighter cyan-blue upper crown
        m.face(dome_hi, [r1[i], r1[j], apex], uv=((0, 0), (1, 0), (0.5, 1)))

    # 3. Pale silver-grey geodesic structural strut ribs lying along every dome edge (32 * 8 = 256 tris)
    dome_c = (0.0, 0.0, z_base)
    def _add_rib(pa, pb):
        mid = mul(add(pa, pb), 0.5)
        out = unit(sub(mid, dome_c))
        _tri_strut(m, strut_mat, pa, pb, half_w=0.0095, depth=0.011, outward_hint=out)

    for i in range(segs):
        j = (i + 1) % segs
        _add_rib(r0[i], r1[i])
        _add_rib(r0[j], r1[i])
        _add_rib(r1[i], r1[j])
        _add_rib(r1[i], apex)

    # 4. Small apex cap button closing the top strut intersection cleanly (12 tris)
    m.cyl(strut_mat, (0.0, 0.0, z_base + rz - 0.004), (0.0, 0.0, z_base + rz + 0.014), 0.016, n=6, caps=True, smooth=False)

    return m


# ---------------------------------------------------------------------------
# 6. beacon
# ---------------------------------------------------------------------------

def beacon() -> ItemModel:
    m = ItemModel("beacon")

    frame_dk = m.mat("frame_dk", "#585c62", metallic=0.72, roughness=0.48, kind="metal")
    frame_hi = m.mat("frame_hi", "#84888e", metallic=0.78, roughness=0.38, kind="metal")
    well_dk = m.mat("well_dk", "#282220", metallic=0.40, roughness=0.78, kind="iron")
    coil_cu = m.mat("coil_cu", "#78482c", metallic=0.70, roughness=0.46, kind="metal")
    rib_mat = m.mat("rib", "#a4a6a0", metallic=0.68, roughness=0.40, kind="metal")
    spike_mat = m.mat("spike", "#c8c6bc", metallic=0.22, roughness=0.46, kind="painted")

    # 1. Dark octagonal dish floor & recessed interior coils (28 + 48 = 76 tris)
    m.cyl(well_dk, (0.0, 0.0, 0.0), (0.0, 0.0, 0.032), 0.138, n=8, smooth=False)
    for k in range(4):
        ang = tau * (k + 0.5) / 4.0
        px, py = 0.072 * cos(ang), 0.072 * sin(ang)
        m.box(coil_cu, (px, py, 0.044), (0.042, 0.028, 0.030), rot=(0.0, 0.0, ang))

    # 2. Sturdy hollow octagonal outer rim wall (64 tris)
    m.ring(frame_dk, (0.0, 0.0, 0.026), (0.0, 0.0, 0.090), r_out=0.140, r_in=0.114, n=8, smooth=False)

    # 3. 8 corner lug cap brackets around the octagon rim (64 tris via compact triangular lugs)
    for i in range(8):
        ang = tau * i / 8.0
        r_in_l = 0.112
        r_out_l = 0.148
        pa = (r_in_l * cos(ang), r_in_l * sin(ang), 0.090)
        pb = (r_out_l * cos(ang), r_out_l * sin(ang), 0.090)
        _tri_strut(m, frame_hi, pa, pb, half_w=0.013, depth=0.014, outward_hint=Z)

    # 4. 8 radial iron interior ribs sweeping from outer rim up into the central hub (96 tris)
    for i in range(8):
        ang = tau * i / 8.0
        pa = (0.116 * cos(ang), 0.116 * sin(ang), 0.078)
        pb = (0.038 * cos(ang), 0.038 * sin(ang), 0.104)
        _tri_strut(m, rib_mat, pa, pb, half_w=0.011, depth=0.014, outward_hint=Z)

    # 5. Central mounting collar ring (64 tris)
    m.ring(frame_hi, (0.0, 0.0, 0.074), (0.0, 0.0, 0.110), r_out=0.056, r_in=0.034, n=8, smooth=True)

    # 6. Tall pale cream-grey central antenna spike flaring out cleanly at its base (28 + 28 + 16 = 72 tris)
    m.cyl(spike_mat, (0.0, 0.0, 0.074), (0.0, 0.0, 0.146), 0.044, n=8, r2=0.022, smooth=True)
    m.cyl(spike_mat, (0.0, 0.0, 0.144), (0.0, 0.0, 0.272), 0.022, n=8, r2=0.008, smooth=True)
    m.dome(spike_mat, (0.0, 0.0, 0.270), rx=0.0085, ry=0.0085, rz=0.010, segs=6, rings=2, bottom=True, smooth=True)

    return m


# ---------------------------------------------------------------------------
# Export registry & CLI
# ---------------------------------------------------------------------------

BUILDERS = {
    "assembling-machine-3": assembling_machine_3,
    "oil-refinery": oil_refinery,
    "chemical-plant": chemical_plant,
    "centrifuge": centrifuge,
    "lab": lab,
    "beacon": beacon,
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
