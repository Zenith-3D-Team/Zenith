"""Wave 4 Foundry PBR 3D items: miniature chests (8 items).

Exports Factorio 2.1 chest miniatures into `model-packs/foundry/items/<name>.glb`:
  - wooden-chest
  - iron-chest
  - steel-chest
  - active-provider-chest
  - passive-provider-chest
  - storage-chest
  - buffer-chest
  - requester-chest

Authoring coordinates are Z-up (+X east, +Y north, +Z up) with every item's
front facing -Y (Godot +Z, toward the preview camera, matching items_modules.py).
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

from item_forge import ItemModel, O, Z, add, cross, dot, mul, rotate, sub, unit  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Small geometry helpers (clean outward CCW winding, zero z-fighting)
# ---------------------------------------------------------------------------

def _open_box(m: ItemModel, mat: str, center, size, rot=O, top_mat=None, skip=()) -> None:
    """Box with optional omitted buried face keys ('top','bot','front','back','right','left')."""
    hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
    cs = [
        (-hx, -hy, -hz), (hx, -hy, -hz), (hx, hy, -hz), (-hx, hy, -hz),
        (-hx, -hy, hz), (hx, -hy, hz), (hx, hy, hz), (-hx, hy, hz),
    ]
    pts = [add(center, rotate(p, rot)) for p in cs]
    faces = (
        ("top", (4, 5, 6, 7), top_mat or mat),
        ("bot", (3, 2, 1, 0), mat),
        ("front", (0, 1, 5, 4), mat),
        ("back", (2, 3, 7, 6), mat),
        ("right", (1, 2, 6, 5), mat),
        ("left", (3, 0, 4, 7), mat),
    )
    for key, idxs, fm in faces:
        if key in skip:
            continue
        m.face(fm, [pts[i] for i in idxs], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _frustum_box(
    m: ItemModel,
    mat: str,
    z0: float,
    z1: float,
    hx0: float,
    hy0: float,
    hx1: float,
    hy1: float,
    top_mat=None,
    bot_mat=None,
    skip_top: bool = False,
    skip_bot: bool = False,
) -> None:
    """Axis-aligned tapered box from (hx0, hy0) at z0 to (hx1, hy1) at z1."""
    b = [(-hx0, -hy0, z0), (hx0, -hy0, z0), (hx0, hy0, z0), (-hx0, hy0, z0)]
    t = [(-hx1, -hy1, z1), (hx1, -hy1, z1), (hx1, hy1, z1), (-hx1, hy1, z1)]
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [b[i], b[j], t[j], t[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    if not skip_top:
        m.face(top_mat or mat, t, uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    if not skip_bot:
        m.face(bot_mat or mat, b[::-1], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _stud(m: ItemModel, mat: str, center, normal, half: float, height: float) -> None:
    """Compact 4-sided pyramid rivet/bolt stud pointing along `normal` (4 tris)."""
    n = unit(normal)
    ref = Z if abs(n[2]) < 0.9 else (0.0, 1.0, 0.0)
    u = unit(cross(ref, n))
    v = cross(n, u)
    base = [
        add(center, add(mul(u, -half), mul(v, -half))),
        add(center, add(mul(u, half), mul(v, -half))),
        add(center, add(mul(u, half), mul(v, half))),
        add(center, add(mul(u, -half), mul(v, half))),
    ]
    apex = add(center, mul(n, height))
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [base[i], base[j], apex], uv=((0.0, 0.0), (1.0, 0.0), (0.5, 1.0)))


def _disk(m: ItemModel, mat: str, cx: float, cy: float, z: float, r: float, n: int = 12, up: bool = True) -> None:
    pts = [(cx + r * cos(tau * i / n), cy + r * sin(tau * i / n), z) for i in range(n)]
    if not up:
        pts.reverse()
    m.face(mat, pts, normals=[(0.0, 0.0, 1.0 if up else -1.0)] * n)


def _beam_strip(m: ItemModel, mat: str, a, b, w: float, h: float, up=Z) -> None:
    """Rectangular bar connecting `a` to `b` without buried end caps (8 tris)."""
    axis = sub(b, a)
    ln = dot(axis, axis) ** 0.5
    if ln < 1e-9:
        return
    d = mul(axis, 1.0 / ln)
    ref = up if abs(dot(d, up)) < 0.99 else (0.0, 1.0, 0.0)
    u = unit(cross(ref, d))
    v = cross(d, u)
    hw, hh = w * 0.5, h * 0.5

    def ring(p):
        return [
            add(p, add(mul(u, -hw), mul(v, -hh))),
            add(p, add(mul(u, hw), mul(v, -hh))),
            add(p, add(mul(u, hw), mul(v, hh))),
            add(p, add(mul(u, -hw), mul(v, hh))),
        ]

    r0, r1 = ring(a), ring(b)
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [r0[i], r0[j], r1[j], r1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _square_with_round_hole_deck(
    m: ItemModel,
    top_mat: str,
    side_mat: str,
    hole_mat: str,
    hx: float,
    hy: float,
    r_in: float,
    z_bot: float,
    z_top: float,
    z_hole: float,
    n: int = 12,
) -> None:
    """Square raised deck plate pierced by a circular recessed hatch wall."""
    inner_hi = []
    inner_lo = []
    outer_hi = []
    for i in range(n):
        ang = tau * i / n
        ca, sa = cos(ang), sin(ang)
        inner_hi.append((r_in * ca, r_in * sa, z_top))
        inner_lo.append((r_in * ca, r_in * sa, z_hole))
        # Project ray onto square [-hx, hx] x [-hy, hy]
        tx = hx / abs(ca) if abs(ca) > 1e-8 else 1e9
        ty = hy / abs(sa) if abs(sa) > 1e-8 else 1e9
        t = min(tx, ty)
        outer_hi.append((ca * t, sa * t, z_top))

    # Top flat annular plate (n planar quads around the hole, CCW normal +Z)
    for i in range(n):
        j = (i + 1) % n
        m.face(
            top_mat,
            [inner_hi[i], outer_hi[i], outer_hi[j], inner_hi[j]],
            uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)),
            normals=[Z] * 4,
        )
        # Inner circular hatch wall (normal pointing inward toward hatch axis)
        m.face(
            hole_mat,
            [inner_hi[i], inner_hi[j], inner_lo[j], inner_lo[i]],
            uv=((i / n, 1.0), ((i + 1) / n, 1.0), ((i + 1) / n, 0.0), (i / n, 0.0)),
        )

    # 4 crisp straight outer vertical walls
    ob = [(-hx, -hy, z_bot), (hx, -hy, z_bot), (hx, hy, z_bot), (-hx, hy, z_bot)]
    ot = [(-hx, -hy, z_top), (hx, -hy, z_top), (hx, hy, z_top), (-hx, hy, z_top)]
    for i in range(4):
        j = (i + 1) % 4
        m.face(side_mat, [ob[i], ob[j], ot[j], ot[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


# ---------------------------------------------------------------------------
# 1. wooden-chest
# ---------------------------------------------------------------------------

def wooden_chest() -> ItemModel:
    m = ItemModel("wooden-chest")

    wood_hi = m.mat("wood_hi", "#e0b450", metallic=0.0, roughness=0.72, kind="wood")
    wood_mid = m.mat("wood_mid", "#a87c30", metallic=0.0, roughness=0.76, kind="painted")
    wood_frame = m.mat("wood_frame", "#8a6024", metallic=0.0, roughness=0.80, kind="painted")
    wood_dk = m.mat("wood_dk", "#64481a", metallic=0.0, roughness=0.84, kind="wood")
    seam = m.mat("seam", "#281a0a", metallic=0.0, roughness=0.92, kind="wood")

    # Dark recessed backing core behind all slat grooves (z = 0.014 .. 0.200)
    m.box(seam, (0.0, 0.0, 0.107), (0.208, 0.208, 0.186))

    # Bottom heavy timber plinth (z = 0.000 .. 0.024)
    m.box(wood_dk, (0.0, 0.0, 0.012), (0.232, 0.232, 0.024), top_mat=wood_frame)

    # 4 vertical corner timber posts (z = 0.024 .. 0.214)
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            _open_box(
                m, wood_frame, (sx * 0.100, sy * 0.100, 0.124), (0.036, 0.036, 0.200),
                top_mat=wood_hi, skip=("bot",),
            )

    # Top perimeter frame rails (4 beams framing the recessed slatted lid)
    _open_box(m, wood_frame, (0.0, -0.100, 0.206), (0.172, 0.036, 0.030), top_mat=wood_hi, skip=("bot", "left", "right"))
    _open_box(m, wood_frame, (0.0, 0.100, 0.206), (0.172, 0.036, 0.030), top_mat=wood_hi, skip=("bot", "left", "right"))
    _open_box(m, wood_frame, (-0.100, 0.0, 0.206), (0.036, 0.164, 0.030), top_mat=wood_hi, skip=("bot", "front", "back"))
    _open_box(m, wood_frame, (0.100, 0.0, 0.206), (0.036, 0.164, 0.030), top_mat=wood_hi, skip=("bot", "front", "back"))

    # 4 top horizontal plank slats running along X
    slat_ys = (-0.060, -0.020, 0.020, 0.060)
    for idx, sy in enumerate(slat_ys):
        smat = wood_mid
        _open_box(m, smat, (0.0, sy, 0.2045), (0.164, 0.026, 0.011), top_mat=smat, skip=("bot", "left", "right"))

    # 4 horizontal plank slats on all 4 vertical walls (running across each face)
    slat_zs = (0.044, 0.086, 0.128, 0.170)
    for idx, sz in enumerate(slat_zs):
        smat = wood_mid if idx >= 2 else wood_frame
        top_m = wood_hi if idx >= 1 else wood_mid
        # Front (-Y) and Back (+Y)
        _open_box(m, smat, (0.0, -0.108, sz), (0.164, 0.011, 0.025), top_mat=top_m, skip=("back", "left", "right"))
        _open_box(m, smat, (0.0, 0.108, sz), (0.164, 0.011, 0.025), top_mat=top_m, skip=("front", "left", "right"))
        # Left (-X) and Right (+X)
        _open_box(m, smat, (-0.108, 0.0, sz), (0.011, 0.164, 0.025), top_mat=top_m, skip=("right", "front", "back"))
        _open_box(m, smat, (0.108, 0.0, sz), (0.011, 0.164, 0.025), top_mat=top_m, skip=("left", "front", "back"))

    # Front face frame: a light sill under the lid and along the foot.
    for fz in (0.183, 0.034):
        _open_box(m, wood_hi, (0.0, -0.116, fz), (0.164, 0.012, 0.022), skip=("back", "left", "right"))

    return m


# ---------------------------------------------------------------------------
# 2. iron-chest
# ---------------------------------------------------------------------------

def iron_chest() -> ItemModel:
    m = ItemModel("iron-chest")

    steel_hi = m.mat("steel_hi", "#c8b8a2", metallic=0.62, roughness=0.40, kind="metal")
    steel_rim = m.mat("steel_rim", "#a8937c", metallic=0.68, roughness=0.46, kind="iron")
    iron_body = m.mat("iron_body", "#80664c", metallic=0.60, roughness=0.52, kind="iron")
    rust_lid = m.mat("rust_lid", "#ac8870", metallic=0.30, roughness=0.66, kind="iron")
    rust_panel = m.mat("rust_panel", "#6e6a4a", metallic=0.34, roughness=0.68, kind="iron")
    rust_base = m.mat("rust_base", "#80542e", metallic=0.24, roughness=0.78, kind="iron")
    latch_dk = m.mat("latch_dk", "#242628", metallic=0.65, roughness=0.56, kind="iron")

    # Bottom oxidized rust-brown base skirt (z = 0.000 .. 0.028)
    _frustum_box(m, rust_base, 0.000, 0.028, 0.122, 0.114, 0.120, 0.112, top_mat=steel_rim)

    # Tapered battered main body core (z = 0.028 .. 0.168)
    _frustum_box(m, rust_panel, 0.028, 0.168, 0.112, 0.104, 0.097, 0.091, top_mat=rust_lid, skip_bot=True)

    # 4 slanted steel corner pillars framing the tapered rust-iron walls
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            a = (sx * 0.106, sy * 0.098, 0.026)
            b = (sx * 0.092, sy * 0.086, 0.170)
            _beam_strip(m, iron_body, a, b, 0.028, 0.028, up=(1.0, 0.0, 0.0))

    # Projecting upper rim collar below the lid (z = 0.166 .. 0.192)
    m.bevel_box(steel_rim, (0.0, 0.0, 0.179), (0.206, 0.194, 0.026), bevel=0.006, top_mat=rust_lid)

    # Raised rimmed lid perimeter (4 beams forming recessed rusty top plate)
    _open_box(m, steel_rim, (0.0, -0.079, 0.199), (0.190, 0.024, 0.016), top_mat=steel_hi, skip=("bot",))
    _open_box(m, steel_rim, (0.0, 0.079, 0.199), (0.190, 0.024, 0.016), top_mat=steel_hi, skip=("bot",))
    _open_box(m, steel_rim, (-0.083, 0.0, 0.199), (0.024, 0.134, 0.016), top_mat=steel_hi, skip=("bot", "front", "back"))
    _open_box(m, steel_rim, (0.083, 0.0, 0.199), (0.024, 0.134, 0.016), top_mat=steel_hi, skip=("bot", "front", "back"))

    # Iconic front steel latch clasp + U-handle straddling the lid lip (-Y front)
    _open_box(m, latch_dk, (0.0, -0.056, 0.194), (0.064, 0.028, 0.008), skip=("bot",))
    _open_box(m, steel_hi, (-0.021, -0.056, 0.205), (0.010, 0.012, 0.018), skip=("bot",))
    _open_box(m, steel_hi, (0.021, -0.056, 0.205), (0.010, 0.012, 0.018), skip=("bot",))
    m.box(steel_hi, (0.0, -0.056, 0.215), (0.052, 0.012, 0.010))
    # Front lip clasp hasp dropping over the upper front collar
    _open_box(m, latch_dk, (0.0, -0.099, 0.172), (0.038, 0.010, 0.024), skip=("back",))
    _open_box(m, steel_hi, (0.0, -0.104, 0.175), (0.020, 0.008, 0.014), skip=("back",))

    # Rivet studs along the front and back bottom & upper steel rails
    for rx in (-0.075, -0.038, 0.0, 0.038, 0.075):
        _stud(m, steel_hi, (rx, -0.113, 0.014), (0.0, -1.0, 0.0), 0.011, 0.007)
        _stud(m, steel_hi, (rx, 0.113, 0.014), (0.0, 1.0, 0.0), 0.011, 0.007)
    for rx in (-0.066, -0.022, 0.022, 0.066):
        _stud(m, steel_hi, (rx, -0.0935, 0.150), (0.0, -1.0, 0.0), 0.006, 0.0055)
        _stud(m, steel_hi, (rx, 0.0935, 0.150), (0.0, 1.0, 0.0), 0.006, 0.0055)

    return m


# ---------------------------------------------------------------------------
# 3. steel-chest
# ---------------------------------------------------------------------------

def steel_chest() -> ItemModel:
    m = ItemModel("steel-chest")

    rib_hi = m.mat("rib_hi", "#d8cce4", metallic=0.62, roughness=0.30, kind="metal")
    rib_mid = m.mat("rib_mid", "#a494ac", metallic=0.60, roughness=0.38, kind="metal")
    frame_hi = m.mat("frame_hi", "#a68a74", metallic=0.72, roughness=0.44, kind="metal")
    frame_mid = m.mat("frame_mid", "#8a6648", metallic=0.62, roughness=0.52, kind="iron")
    frame_rust = m.mat("frame_rust", "#9a6830", metallic=0.42, roughness=0.66, kind="iron")
    seam = m.mat("seam", "#4a3830", metallic=0.58, roughness=0.62, kind="iron")
    clasp_brass = m.mat("clasp_brass", "#c4b072", metallic=0.86, roughness=0.30, kind="metal")

    # Recessed dark steel core behind all vertical corrugated ribs
    m.box(seam, (0.0, 0.0, 0.104), (0.214, 0.204, 0.172))

    # Heavy bronze-grey bottom base plinth (z = 0.000 .. 0.024)
    m.box(frame_rust, (0.0, 0.0, 0.012), (0.240, 0.228, 0.024), top_mat=frame_mid)

    # 4 corner vertical posts
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            _open_box(
                m, frame_mid, (sx * 0.106, sy * 0.100, 0.108), (0.028, 0.028, 0.168),
                top_mat=frame_hi, skip=("bot",),
            )

    # Raised left & right lid side bolsters (matching iconic notched U-profile on top)
    for sx in (-1.0, 1.0):
        _open_box(
            m, frame_mid, (sx * 0.106, 0.0, 0.202), (0.028, 0.228, 0.024),
            top_mat=frame_hi, skip=("bot",),
        )

    # Front & back horizontal lid parting rails
    _open_box(m, frame_hi, (0.0, -0.100, 0.184), (0.184, 0.028, 0.020), top_mat=rib_mid, skip=("bot", "left", "right"))
    _open_box(m, frame_hi, (0.0, 0.100, 0.184), (0.184, 0.028, 0.020), top_mat=rib_mid, skip=("bot", "left", "right"))

    # 5 bold vertical corrugated silver-steel slats across the top lid (along Y)
    top_xs = (-0.072, -0.036, 0.0, 0.036, 0.072)
    for idx, rx in enumerate(top_xs):
        rmat = rib_hi if idx % 2 == 0 else rib_mid
        _open_box(
            m, rmat, (rx, 0.0, 0.197), (0.024, 0.204, 0.016),
            top_mat=rib_hi, skip=("bot", "front", "back"),
        )

    wall_rib = m.mat("wall_rib", "#806458", metallic=0.45, roughness=0.60, kind="iron")

    # 5 vertical corrugated ribs on front (-Y) and back (+Y) walls
    for idx, rx in enumerate(top_xs):
        rmat = wall_rib
        _open_box(
            m, rmat, (rx, -0.106, 0.099), (0.022, 0.011, 0.150),
            skip=("back", "top", "bot"),
        )
        _open_box(
            m, rmat, (rx, 0.106, 0.099), (0.022, 0.011, 0.150),
            skip=("front", "top", "bot"),
        )

    # 4 vertical corrugated ribs on left (-X) and right (+X) walls
    side_ys = (-0.060, -0.020, 0.020, 0.060)
    for idx, ry in enumerate(side_ys):
        rmat = rib_mid if idx % 2 == 0 else frame_hi
        _open_box(
            m, rmat, (-0.111, ry, 0.106), (0.011, 0.022, 0.164),
            skip=("right", "top", "bot"),
        )
        _open_box(
            m, rmat, (0.111, ry, 0.106), (0.011, 0.022, 0.164),
            skip=("left", "top", "bot"),
        )

    # Bronze-grey / brass front clasp latch centered below the parting rail (-Y front)
    _open_box(m, seam, (0.0, -0.112, 0.150), (0.056, 0.010, 0.036), skip=("back",))
    _open_box(m, clasp_brass, (0.0, -0.119, 0.152), (0.040, 0.012, 0.016), top_mat=clasp_brass, skip=("back",))
    _open_box(m, frame_mid, (-0.021, -0.117, 0.162), (0.008, 0.010, 0.016), skip=("back",))
    _open_box(m, frame_mid, (0.021, -0.117, 0.162), (0.008, 0.010, 0.016), skip=("back",))

    return m


# ---------------------------------------------------------------------------
# 4-8. Logistic chests (shared iconic Factorio silhouette + circular iris hatch)
# ---------------------------------------------------------------------------

def _logistic_chest(
    name: str,
    tier_top_hex: str,
    tier_main_hex: str,
    tier_dk_hex: str,
    tier_seam_hex: str,
) -> ItemModel:
    m = ItemModel(name)

    tier_top = m.mat("tier_top", tier_top_hex, metallic=0.14, roughness=0.40, kind="painted")
    tier_main = m.mat("tier_main", tier_main_hex, metallic=0.16, roughness=0.46, kind="painted")
    tier_dk = m.mat("tier_dk", tier_dk_hex, metallic=0.18, roughness=0.52, kind="painted")
    tier_seam = m.mat("tier_seam", tier_seam_hex, metallic=0.10, roughness=0.68, kind="painted")

    gun_hi = m.mat("gun_hi", "#7c8076", metallic=0.76, roughness=0.38, kind="metal")
    gun_mid = m.mat("gun_mid", "#565a52", metallic=0.74, roughness=0.46, kind="iron")
    gun_dk = m.mat("gun_dk", "#363834", metallic=0.68, roughness=0.54, kind="iron")
    bolt = m.mat("bolt", "#9a9470", metallic=0.84, roughness=0.34, kind="metal")

    iris_metal = m.mat("iris_metal", "#c2bca0", metallic=0.72, roughness=0.36, kind="metal")
    iris_seam = m.mat("iris_seam", "#38342a", metallic=0.50, roughness=0.62, kind="iron")

    # 1. Bottom gunmetal base skirt (z = 0.000 .. 0.036)
    m.box(gun_dk, (0.0, 0.0, 0.018), (0.240, 0.230, 0.036), top_mat=gun_mid)

    # 4 corner bumper brackets wrapping the bottom corners
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            _open_box(
                m, gun_mid, (sx * 0.106, sy * 0.101, 0.019), (0.036, 0.036, 0.038),
                top_mat=gun_hi, skip=("bot",),
            )
    # Iconic pair of brass/steel rivets on each front corner bumper
    for sx in (-1.0, 1.0):
        for rz in (0.012, 0.027):
            _stud(m, bolt, (sx * 0.104, -0.119, rz), (0.0, -1.0, 0.0), 0.0065, 0.0038)

    # 2. Tapered dark tier seam core body (z = 0.036 .. 0.166)
    _frustum_box(m, tier_seam, 0.036, 0.166, 0.110, 0.105, 0.095, 0.090, skip_bot=True, skip_top=True)

    # 4 horizontal tier-colored ribs wrapping all 4 flanks of the tapered body
    n_ribs = 4
    z_start, z_end = 0.044, 0.158
    step = (z_end - z_start) / n_ribs
    rib_h = step * 0.66
    for k in range(n_ribs):
        rz0 = z_start + k * step
        rz1 = rz0 + rib_h
        t0 = (rz0 - 0.036) / 0.130
        t1 = (rz1 - 0.036) / 0.130
        hx0 = 0.116 + (0.101 - 0.116) * t0
        hy0 = 0.111 + (0.096 - 0.111) * t0
        hx1 = 0.116 + (0.101 - 0.116) * t1
        hy1 = 0.111 + (0.096 - 0.111) * t1
        rmat = tier_main if k >= 1 else tier_dk
        _frustum_box(m, rmat, rz0, rz1, hx0, hy0, hx1, hy1, top_mat=tier_top, bot_mat=tier_dk)

    # 3. 4 slanted gunmetal corner pillars framing the ribbed tier panels
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            a = (sx * 0.107, sy * 0.102, 0.032)
            b = (sx * 0.093, sy * 0.088, 0.172)
            _beam_strip(m, gun_mid, a, b, 0.028, 0.028, up=(1.0, 0.0, 0.0))

    # 4. Beveled gunmetal upper collar (z = 0.164 .. 0.194)
    m.bevel_box(gun_mid, (0.0, 0.0, 0.179), (0.214, 0.204, 0.030), bevel=0.008, top_mat=gun_hi)

    # 5. Raised tier-colored square top deck with recessed 12-sided circular iris hatch
    _square_with_round_hole_deck(
        m,
        top_mat=tier_top,
        side_mat=tier_dk,
        hole_mat=gun_hi,
        hx=0.091,
        hy=0.087,
        r_in=0.056,
        z_bot=0.192,
        z_top=0.214,
        z_hole=0.196,
        n=12,
    )

    # 4 corner bolts on the tier-colored top deck plate
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            _stud(m, bolt, (sx * 0.070, sy * 0.066, 0.214), (0.0, 0.0, 1.0), 0.0075, 0.0045)

    # Recessed metallic circular iris hatch disk + 4 swirling shutter seam vanes
    _disk(m, iris_metal, 0.0, 0.0, 0.198, 0.056, n=12, up=True)
    for k in range(4):
        ang = tau * k / 4.0 + 0.30
        ang_out = ang + 0.42
        p_in = (0.005 * cos(ang), 0.005 * sin(ang), 0.199)
        p_out = (0.054 * cos(ang_out), 0.054 * sin(ang_out), 0.199)
        _beam_strip(m, iris_seam, p_in, p_out, 0.0042, 0.0028, up=Z)
    _stud(m, iris_seam, (0.0, 0.0, 0.1985), (0.0, 0.0, 1.0), 0.0058, 0.0028)

    # 6. Pair of metallic lift-ring handle lugs on left & right upper flanks
    for sx in (-1.0, 1.0):
        _open_box(
            m, gun_hi, (sx * 0.104, 0.0, 0.201), (0.020, 0.048, 0.018),
            top_mat=bolt, skip=("right" if sx < 0 else "left",),
        )

    return m


# ---------------------------------------------------------------------------
# Builders Registry & Exporter
# ---------------------------------------------------------------------------

BUILDERS = {
    "wooden-chest": wooden_chest,
    "iron-chest": iron_chest,
    "steel-chest": steel_chest,
    "active-provider-chest": lambda: _logistic_chest(
        "active-provider-chest", "#ae42d8", "#8a20b8", "#5a147c", "#2c093e"
    ),
    "passive-provider-chest": lambda: _logistic_chest(
        "passive-provider-chest", "#dc3c36", "#b82420", "#7c1816", "#3a0b09"
    ),
    "storage-chest": lambda: _logistic_chest(
        "storage-chest", "#e0be30", "#c8a620", "#8e7216", "#423408"
    ),
    "buffer-chest": lambda: _logistic_chest(
        "buffer-chest", "#3ad052", "#24a83c", "#187428", "#0c3614"
    ),
    "requester-chest": lambda: _logistic_chest(
        "requester-chest", "#3ca4e0", "#2488c8", "#185e8e", "#0a2c44"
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
            f"{name:24s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} "
            f"y_min={st['y_min']:.4f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
