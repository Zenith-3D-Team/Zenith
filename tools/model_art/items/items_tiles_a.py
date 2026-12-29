"""Wave 3 Foundry PBR 3D items: concrete tile blocks (4 items).

Builds solid chunky 3D masonry/concrete cubes matching Factorio's icons in Z-up
tile coords via item_forge.ItemModel and exports glTF 2.0 binaries to
model-packs/foundry/items/:
  - concrete
  - hazard-concrete
  - refined-concrete
  - refined-hazard-concrete
"""
from __future__ import annotations

from math import radians, sqrt, pi
from pathlib import Path
import random
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, Z, _clamp  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"

# Slight isometric yaw matching Factorio's tile-item icon orientation.
# From Godot's south camera (-Y in Z-up), +0.45 rad shows the front corner
# slightly left of center, a narrower left face, and a wider right face.
BLOCK_YAW = 0.45

# Shared cube proportions (~0.21 x 0.21 x 0.19 height).
CONC_HALF = 0.106
CONC_H = 0.186

# Refined interlocking plus/notched-corner proportions.
REF_OUTER = 0.110
REF_INNER = 0.068  # notch depth = 0.042 per corner, tab width = 0.136 (~62%)
REF_H = 0.188

# Unit diagonal normal pointing from back-left (-X, +Y) toward front-right (+X, -Y)
# so stripes run parallel to the front-left -> back-right diagonal (-X,-Y -> +X,+Y).
_INV_SQRT2 = 1.0 / sqrt(2.0)
STRIPE_NX = _INV_SQRT2
STRIPE_NY = -_INV_SQRT2

# Asymmetric interlocking ashlar paver layout inside [-0.098, +0.098]^2
# Format: (x0, y0, x1, y1, top_z, shade_key)
_ASHLAR_SLABS = (
    # Back row (y = +0.036 .. +0.098)
    (-0.098, 0.036, 0.020, 0.098, 0.189, "mid"),
    (0.028, 0.036, 0.098, 0.098, 0.187, "lo"),
    # Middle row (y = -0.034 .. +0.028): 3 pavers with proud square center tile
    (-0.098, -0.034, -0.032, 0.028, 0.187, "lo"),
    (-0.024, -0.034, 0.036, 0.028, 0.192, "hi"),
    (0.044, -0.034, 0.098, 0.028, 0.188, "mid"),
    # Front row (y = -0.098 .. -0.042)
    (-0.098, -0.098, 0.008, -0.042, 0.190, "hi"),
    (0.016, -0.098, 0.098, -0.042, 0.188, "mid"),
)


# ---------------------------------------------------------------------------
# 2D Geometry & Polygon Clipping Helpers
# ---------------------------------------------------------------------------

def _square_pts(h: float):
    """CCW square footprint centered at origin."""
    return [(-h, -h), (h, -h), (h, h), (-h, h)]


def _plus_pts(outer: float, inner: float):
    """CCW 12-vertex interlocking plus/notched-corner footprint."""
    h, i = outer, inner
    return [
        (-i, -h), (i, -h), (i, -i), (h, -i),
        (h, i), (i, i), (i, h), (-i, h),
        (-i, i), (-h, i), (-h, -i), (-i, -i),
    ]


def _plus_rects(outer: float, inner: float):
    """Exact decomposition of notched plus into 3 non-overlapping CCW rectangles."""
    h, i = outer, inner
    return (
        (-i, -h, i, -i),  # bottom tab
        (-h, -i, h, i),   # center horizontal bar
        (-i, i, i, h),    # top tab
    )


def _rect_pts(x0: float, y0: float, x1: float, y1: float):
    return [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]


def _top_uvs(pts_xy, extent: float):
    """Uniform planar UV mapping over [-extent, +extent]^2 for consistent grain scale."""
    span = max(1e-6, 2.0 * extent)
    return [
        (_clamp(0.04 + 0.92 * (x + extent) / span, 0.0, 1.0),
         _clamp(0.04 + 0.92 * (y + extent) / span, 0.0, 1.0))
        for x, y in pts_xy
    ]


def _poly_area2(pts):
    n = len(pts)
    return sum(pts[i][0] * pts[(i + 1) % n][1] - pts[(i + 1) % n][0] * pts[i][1] for i in range(n))


def _dedup_poly(pts, eps: float = 1e-6):
    out = []
    for p in pts:
        if not out or abs(p[0] - out[-1][0]) > eps or abs(p[1] - out[-1][1]) > eps:
            out.append(p)
    if len(out) > 1 and abs(out[0][0] - out[-1][0]) <= eps and abs(out[0][1] - out[-1][1]) <= eps:
        out.pop()
    return out


def _clip_halfspace(poly, nx: float, ny: float, c: float):
    """Sutherland-Hodgman clip keeping points with nx*x + ny*y >= c."""
    if not poly:
        return []
    out = []
    n = len(poly)
    eps = 1e-9
    for idx in range(n):
        a = poly[idx]
        b = poly[(idx + 1) % n]
        da = nx * a[0] + ny * a[1] - c
        db = nx * b[0] + ny * b[1] - c
        in_a = da >= -eps
        in_b = db >= -eps
        if in_a and in_b:
            out.append(b)
        elif in_a and not in_b:
            denom = da - db
            if abs(denom) > 1e-12:
                t = da / denom
                out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
        elif not in_a and in_b:
            denom = da - db
            if abs(denom) > 1e-12:
                t = da / denom
                out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
            out.append(b)
    return _dedup_poly(out)


def _clip_stripe(poly, c0: float, c1: float, nx: float = STRIPE_NX, ny: float = STRIPE_NY):
    """Clip CCW 2D polygon to band c0 <= nx*x + ny*y <= c1."""
    res = _clip_halfspace(poly, nx, ny, c0)
    res = _clip_halfspace(res, -nx, -ny, -c1)
    if len(res) < 3 or _poly_area2(res) < 1e-8:
        return []
    return res


def _is_internal_plus_edge(a, b, inner: float, eps: float = 1e-5) -> bool:
    """True if segment lies on one of the two internal seams y = ±inner inside (-inner, inner)."""
    if abs(a[1] - b[1]) > eps:
        return False
    if abs(abs(a[1]) - inner) > eps:
        return False
    return abs(a[0]) <= inner + eps and abs(b[0]) <= inner + eps


def _ring_band(xf, mat: str, ring_lo, z0: float, ring_hi, z1: float, u_scale: float = 1.0):
    """Stitch two matching CCW 2D rings into outward-facing vertical/bevel side quads."""
    n = len(ring_lo)
    for i in range(n):
        j = (i + 1) % n
        a0 = (ring_lo[i][0], ring_lo[i][1], z0)
        b0 = (ring_lo[j][0], ring_lo[j][1], z0)
        b1 = (ring_hi[j][0], ring_hi[j][1], z1)
        a1 = (ring_hi[i][0], ring_hi[i][1], z1)
        u0 = (i / n) * u_scale
        u1 = ((i + 1) / n) * u_scale
        # Keep UVs inside [0, 1] tile
        xf.face(mat, [a0, b0, b1, a1], uv=((u0 % 1.0, 0.0), (u1 % 1.0 if u1 < 1.0 else 1.0, 0.0),
                                           (u1 % 1.0 if u1 < 1.0 else 1.0, 1.0), (u0 % 1.0, 1.0)))


def _add_rect_top(xf, mat: str, x0: float, y0: float, x1: float, y1: float, z: float, extent: float):
    pts_xy = _rect_pts(x0, y0, x1, y1)
    pts = [(x, y, z) for x, y in pts_xy]
    xf.face(mat, pts, uv=_top_uvs(pts_xy, extent), normals=[Z] * 4)


def _add_rect_bot(xf, mat: str, x0: float, y0: float, x1: float, y1: float, z: float, extent: float):
    pts_xy = list(reversed(_rect_pts(x0, y0, x1, y1)))
    pts = [(x, y, z) for x, y in pts_xy]
    xf.face(mat, pts, uv=_top_uvs(pts_xy, extent), normals=[(0.0, 0.0, -1.0)] * 4)


def _add_convex_cap_slab(xf, mat: str, pts_xy, z0: float, z1: float, extent: float, skip_edge_fn=None):
    """Emit outward-facing raised convex polygon slab (top + vertical rim skirts)."""
    n = len(pts_xy)
    if n < 3 or _poly_area2(pts_xy) < 1e-8:
        return
    top_pts = [(x, y, z1) for x, y in pts_xy]
    xf.face(mat, top_pts, uv=_top_uvs(pts_xy, extent), normals=[Z] * n)
    for i in range(n):
        j = (i + 1) % n
        pa, pb = pts_xy[i], pts_xy[j]
        if skip_edge_fn is not None and skip_edge_fn(pa, pb):
            continue
        quad = [(pa[0], pa[1], z0), (pb[0], pb[1], z0), (pb[0], pb[1], z1), (pa[0], pa[1], z1)]
        xf.face(mat, quad, uv=((0.1, 0.2), (0.9, 0.2), (0.9, 0.8), (0.1, 0.8)))


def _add_square_cube_body(xf, mats: dict, h: float = CONC_HALF, top_z: float = 0.178):
    """Watertight chunky concrete cube body with chamfered toe, lower course & top bevel lip."""
    toe = _square_pts(h - 0.004)
    full = _square_pts(h)
    lip = _square_pts(h - 0.005)

    # Bottom cap (grounded at z = 0)
    _add_rect_bot(xf, mats["side_lo"], -(h - 0.004), -(h - 0.004), h - 0.004, h - 0.004, 0.0, h)
    # Grounded shadow toe bevel
    _ring_band(xf, mats["side_lo"], toe, 0.000, full, 0.009)
    # Lower weathered masonry course transitioning subtly into main side wall
    _ring_band(xf, mats["side_lo"], full, 0.009, full, 0.036)
    _ring_band(xf, mats["side_hi"], full, 0.036, full, top_z - 0.007)
    # Clean chamfered concrete upper rim bevel (flush with mortar deck, watertight)
    _ring_band(xf, mats["rim"], full, top_z - 0.007, lip, top_z)
    # Recessed mortar bed top deck inside the lip
    _add_rect_top(xf, mats["mortar"], -(h - 0.005), -(h - 0.005), h - 0.005, h - 0.005, top_z, h)


def _add_plus_cube_body(xf, mats: dict, outer: float, inner: float, top_z: float, bevel: float = 0.006, add_top_cap: bool = False):
    """Watertight chunky interlocking notched-corner cube body with clean bevel lip."""
    toe = _plus_pts(outer - 0.003, inner - 0.003)
    full = _plus_pts(outer, inner)
    top_ring = _plus_pts(outer - bevel, inner - bevel)

    # Bottom cap (3 exact convex rectangles)
    for x0, y0, x1, y1 in _plus_rects(outer - 0.003, inner - 0.003):
        _add_rect_bot(xf, mats["toe"], x0, y0, x1, y1, 0.0, outer)

    # Grounded chamfer toe
    _ring_band(xf, mats["toe"], toe, 0.000, full, 0.009)
    # Smooth poured concrete lower course transitioning cleanly into upper wall
    _ring_band(xf, mats["side_lo"], full, 0.009, full, 0.036)
    _ring_band(xf, mats["side_hi"], full, 0.036, full, top_z - 0.009)
    # Crisp clean top bevel lip around all 12 notched edges
    _ring_band(xf, mats["bevel"], full, top_z - 0.009, top_ring, top_z)

    if add_top_cap:
        for x0, y0, x1, y1 in _plus_rects(outer - bevel, inner - bevel):
            _add_rect_top(xf, mats["top"], x0, y0, x1, y1, top_z, outer)


def _add_bevel_paver_base(xf, side_mat: str, top_mat: str, x0: float, y0: float, x1: float, y1: float,
                          z0: float, z1: float, bevel: float, extent: float, cap_top: bool = True):
    """Open-bottom chamfered concrete paver slab sitting on the mortar bed."""
    b = min(bevel, (x1 - x0) * 0.2, (y1 - y0) * 0.2, (z1 - z0) * 0.55)
    bot = _rect_pts(x0, y0, x1, y1)
    mid = _rect_pts(x0, y0, x1, y1)
    top = _rect_pts(x0 + b, y0 + b, x1 - b, y1 - b)
    _ring_band(xf, side_mat, bot, z0, mid, z1 - b)
    _ring_band(xf, top_mat, mid, z1 - b, top, z1)
    if cap_top:
        _add_rect_top(xf, top_mat, x0 + b, y0 + b, x1 - b, y1 - b, z1, extent)


# ---------------------------------------------------------------------------
# Item Builders
# ---------------------------------------------------------------------------

def concrete() -> ItemModel:
    m = ItemModel("concrete")
    mats = {
        "hi": m.mat("top_hi", "#94989c", metallic=0.0, roughness=0.80, kind="concrete"),
        "mid": m.mat("top_mid", "#8c9094", metallic=0.0, roughness=0.82, kind="concrete"),
        "lo": m.mat("top_lo", "#82868a", metallic=0.0, roughness=0.84, kind="concrete"),
        "rim": m.mat("rim", "#787c80", metallic=0.0, roughness=0.84, kind="concrete"),
        "side_hi": m.mat("side_hi", "#a4a6a2", metallic=0.0, roughness=0.50, kind="emissive"),
        "side_lo": m.mat("side_lo", "#8a8c88", metallic=0.0, roughness=0.50, kind="emissive"),
        "mortar": m.mat("mortar", "#4a4d52", metallic=0.0, roughness=0.94, kind="concrete"),
    }

    xf = m.xf(rot=(0.0, 0.0, BLOCK_YAW))
    bed_z = 0.178
    _add_square_cube_body(xf, mats, h=CONC_HALF, top_z=bed_z)

    # Raised interlocking ashlar paver slabs with crisp dark mortar grooves.
    for x0, y0, x1, y1, top_z, shade_key in _ASHLAR_SLABS:
        _add_bevel_paver_base(
            xf, mats["side_hi"], mats[shade_key],
            x0, y0, x1, y1,
            z0=bed_z, z1=top_z,
            bevel=0.0038, extent=CONC_HALF, cap_top=True,
        )

    return m


def hazard_concrete() -> ItemModel:
    m = ItemModel("hazard-concrete")
    mats = {
        "yellow": m.mat("yellow", "#c49a2c", metallic=0.0, roughness=0.82, kind="concrete"),
        "charcoal": m.mat("charcoal", "#34383c", metallic=0.0, roughness=0.86, kind="concrete"),
        "paver_edge": m.mat("paver_edge", "#5f6368", metallic=0.0, roughness=0.86, kind="concrete"),
        "rim": m.mat("rim", "#7c8084", metallic=0.0, roughness=0.84, kind="concrete"),
        "side_hi": m.mat("side_hi", "#a4a6a2", metallic=0.0, roughness=0.50, kind="emissive"),
        "side_lo": m.mat("side_lo", "#8a8c88", metallic=0.0, roughness=0.50, kind="emissive"),
        "mortar": m.mat("mortar", "#4a4d52", metallic=0.0, roughness=0.94, kind="concrete"),
    }

    xf = m.xf(rot=(0.0, 0.0, BLOCK_YAW))
    bed_z = 0.178
    _add_square_cube_body(xf, mats, h=CONC_HALF, top_z=bed_z)

    # 5 crisp diagonal bands across square diagonal: Y, C, Y, C, Y (matches icon).
    # Along s = (x - y)/sqrt(2), the square spans [-0.150, +0.150].
    bands = (
        (-0.200, -0.088, "yellow", 0.0020),
        (-0.088, -0.030, "charcoal", 0.0009),
        (-0.030, 0.030, "yellow", 0.0020),
        (0.030, 0.088, "charcoal", 0.0009),
        (0.088, 0.200, "yellow", 0.0020),
    )

    # Same interlocking ashlar paver layout as concrete, topped with physical
    # diagonal yellow/charcoal hazard stripe bands clipped cleanly per paver.
    inset = 0.0024
    for x0, y0, x1, y1, top_z, _shade in _ASHLAR_SLABS:
        base_z = top_z - 0.0022
        bot = _rect_pts(x0, y0, x1, y1)
        paver_poly = _rect_pts(x0 + inset, y0 + inset, x1 - inset, y1 - inset)
        # Single tapered masonry skirt band (saves buried vertical+top tris, keeps crisp mortar grooves)
        _ring_band(xf, mats["paver_edge"], bot, bed_z, paver_poly, base_z)
        for c0, c1, mat_key, lift in bands:
            clipped = _clip_stripe(paver_poly, c0, c1)
            if clipped:
                _add_convex_cap_slab(
                    xf, mats[mat_key], clipped,
                    z0=base_z, z1=base_z + lift,
                    extent=CONC_HALF,
                )

    return m


def refined_concrete() -> ItemModel:
    m = ItemModel("refined-concrete")
    mats = {
        "top": m.mat("top", "#969ca0", metallic=0.0, roughness=0.78, kind="concrete"),
        "bevel": m.mat("bevel", "#a0a6aa", metallic=0.0, roughness=0.76, kind="concrete"),
        "side_hi": m.mat("side_hi", "#a8aaa6", metallic=0.0, roughness=0.50, kind="emissive"),
        "side_lo": m.mat("side_lo", "#8e908c", metallic=0.0, roughness=0.50, kind="emissive"),
        "toe": m.mat("toe", "#72746e", metallic=0.0, roughness=0.50, kind="emissive"),
    }

    xf = m.xf(rot=(0.0, 0.0, BLOCK_YAW))
    bevel = 0.0065
    _add_plus_cube_body(xf, mats, REF_OUTER, REF_INNER, top_z=REF_H - 0.002, bevel=bevel, add_top_cap=False)

    # Subtle secondary micro-bevel ring giving smooth poured-concrete top rim highlight.
    inner_bevel = bevel + 0.0045
    r_mid = _plus_pts(REF_OUTER - bevel, REF_INNER - bevel)
    r_top = _plus_pts(REF_OUTER - inner_bevel, REF_INNER - inner_bevel)
    _ring_band(xf, mats["bevel"], r_mid, REF_H - 0.002, r_top, REF_H)
    for x0, y0, x1, y1 in _plus_rects(REF_OUTER - inner_bevel, REF_INNER - inner_bevel):
        _add_rect_top(xf, mats["top"], x0, y0, x1, y1, REF_H, REF_OUTER)

    return m


def refined_hazard_concrete() -> ItemModel:
    m = ItemModel("refined-hazard-concrete")
    mats = {
        "yellow": m.mat("yellow", "#c49a2c", metallic=0.0, roughness=0.80, kind="concrete"),
        "charcoal": m.mat("charcoal", "#34383c", metallic=0.0, roughness=0.85, kind="concrete"),
        "bevel": m.mat("bevel", "#888e92", metallic=0.0, roughness=0.78, kind="concrete"),
        "side_hi": m.mat("side_hi", "#a8aaa6", metallic=0.0, roughness=0.50, kind="emissive"),
        "side_lo": m.mat("side_lo", "#8e908c", metallic=0.0, roughness=0.50, kind="emissive"),
        "toe": m.mat("toe", "#72746e", metallic=0.0, roughness=0.50, kind="emissive"),
    }

    xf = m.xf(rot=(0.0, 0.0, BLOCK_YAW))
    bevel = 0.0055
    top_base_z = REF_H - 0.0025
    _add_plus_cube_body(xf, mats, REF_OUTER, REF_INNER, top_z=top_base_z, bevel=bevel, add_top_cap=False)

    # 4 crisp diagonal hazard bands matching refined-hazard-concrete icon:
    # dark charcoal left corner -> wide yellow -> wide charcoal -> yellow right corner.
    o_top = REF_OUTER - bevel
    i_top = REF_INNER - bevel
    bands = (
        (-0.200, -0.060, "charcoal", 0.0012),
        (-0.060, -0.002, "yellow", 0.0026),
        (-0.002, 0.056, "charcoal", 0.0012),
        (0.056, 0.200, "yellow", 0.0026),
    )

    def _skip_internal(a, b):
        return _is_internal_plus_edge(a, b, i_top)

    for rx0, ry0, rx1, ry1 in _plus_rects(o_top, i_top):
        rect_poly = _rect_pts(rx0, ry0, rx1, ry1)
        for c0, c1, mat_key, lift in bands:
            clipped = _clip_stripe(rect_poly, c0, c1)
            if clipped:
                _add_convex_cap_slab(
                    xf, mats[mat_key], clipped,
                    z0=top_base_z, z1=top_base_z + lift,
                    extent=REF_OUTER,
                    skip_edge_fn=_skip_internal,
                )

    return m


def _speckle(m, outer, inner, height, per_face, seed):
    """Light and dark grit on the four sides (2 tris each), so the block reads as cast concrete."""
    rng = random.Random(seed)
    mats = (m.mat("grit_dk", "#62645e", metallic=0.0, roughness=0.92, kind="concrete"),
            m.mat("grit_lt", "#c8cac4", metallic=0.0, roughness=0.85, kind="concrete"))
    xf = m.xf(rot=(0.0, 0.0, BLOCK_YAW))
    for side in range(4):
        face = xf.xf(rot=(0.0, 0.0, side * pi * 0.5))
        for i in range(per_face):
            x = -inner + 2.0 * inner * (i + rng.random()) / per_face
            z = rng.uniform(0.016, height - 0.022)
            w, h = rng.uniform(0.005, 0.011), rng.uniform(0.004, 0.009)
            y = -outer - 0.0006
            face.face(mats[i % 2], [(x - w, y, z), (x, y, z - h), (x + w, y, z + rng.uniform(-0.002, 0.002))])
            face.face(mats[i % 2], [(x + w, y, z), (x, y, z + h), (x - w, y, z)])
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
    "concrete": lambda: _speckle(concrete(), CONC_HALF, CONC_HALF - 0.008, 0.178, 17, 1),
    "hazard-concrete": lambda: _speckle(hazard_concrete(), CONC_HALF, CONC_HALF - 0.008, 0.178, 13, 2),
    "refined-concrete": lambda: _speckle(refined_concrete(), REF_OUTER, REF_INNER - 0.008, REF_H, 16, 3),
    "refined-hazard-concrete": lambda: _speckle(refined_hazard_concrete(), REF_OUTER, REF_INNER - 0.008, REF_H, 16, 4),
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
