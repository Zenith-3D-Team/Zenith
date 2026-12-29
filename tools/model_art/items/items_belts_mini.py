"""Wave 4 Foundry PBR 3D items: 8 belt & underground-belt miniatures.

Exports into model-packs/foundry/items/:
  - transport-belt
  - fast-transport-belt
  - express-transport-belt
  - turbo-transport-belt
  - underground-belt
  - fast-underground-belt
  - express-underground-belt
  - turbo-underground-belt
"""
from __future__ import annotations

from math import atan2, cos, sin, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, Z, cross, dot, mix_hex, mul, sub, unit  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Transport belt helpers
# ---------------------------------------------------------------------------

def _extrude_yz_profile(m: ItemModel, mat: str, prof_yz, x0: float, x1: float, cap_mat=None) -> None:
    """Extrude a closed 2D (y, z) polygon along +X from x0 to x1 (watertight)."""
    n = len(prof_yz)
    if n < 3 or x1 <= x0:
        return
    # Ensure CCW ordering in (y, z) plane when viewed from +X (normal = +X).
    area = 0.0
    for i in range(n):
        y0, z0 = prof_yz[i]
        y1, z1 = prof_yz[(i + 1) % n]
        area += y0 * z1 - y1 * z0
    if area < 0.0:
        prof_yz = list(reversed(prof_yz))
    lo = [(x0, y, z) for y, z in prof_yz]
    hi = [(x1, y, z) for y, z in prof_yz]
    cm = cap_mat or mat
    m.face(cm, hi, normals=[(1.0, 0.0, 0.0)] * n)
    m.face(cm, lo[::-1], normals=[(-1.0, 0.0, 0.0)] * n)
    for i in range(n):
        j = (i + 1) % n
        m.face(mat, [lo[i], lo[j], hi[j], hi[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _extrude_xz_profile(m: ItemModel, mat: str, prof_xz, y0: float, y1: float, cap_mat=None) -> None:
    """Extrude a closed 2D (x, z) polygon along +Y from y0 to y1 (watertight)."""
    n = len(prof_xz)
    if n < 3 or y1 <= y0:
        return
    # CCW in (x, z) viewed from +Y requires signed area(x, z) < 0 because cross(+X, +Z) = -Y.
    area = 0.0
    for i in range(n):
        x_a, z_a = prof_xz[i]
        x_b, z_b = prof_xz[(i + 1) % n]
        area += x_a * z_b - x_b * z_a
    if area > 0.0:
        prof_xz = list(reversed(prof_xz))
    lo = [(x, y0, z) for x, z in prof_xz]
    hi = [(x, y1, z) for x, z in prof_xz]
    cm = cap_mat or mat
    m.face(cm, hi, normals=[(0.0, 1.0, 0.0)] * n)
    m.face(cm, lo[::-1], normals=[(0.0, -1.0, 0.0)] * n)
    for i in range(n):
        j = (i + 1) % n
        m.face(mat, [lo[i], lo[j], hi[j], hi[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _sprocket_y(
    m: ItemModel,
    mat: str,
    cap_mat: str,
    cx: float,
    y0: float,
    y1: float,
    cz: float,
    r_out: float,
    r_root: float,
    teeth: int = 6,
) -> None:
    """Low-poly toothed roller gear aligned on the Y axis (front-facing)."""
    pts_xz = []
    steps = teeth * 2
    for i in range(steps):
        ang = tau * i / steps + tau / (steps * 2)
        rr = r_out if (i % 2 == 0) else r_root
        pts_xz.append((cx + rr * cos(ang), cz + rr * sin(ang)))
    # Build manually with concave=True cap triangulation for star profile.
    area = 0.0
    for i in range(steps):
        xa, za = pts_xz[i]
        xb, zb = pts_xz[(i + 1) % steps]
        area += xa * zb - xb * za
    if area > 0.0:
        pts_xz.reverse()
    lo = [(x, y0, z) for x, z in pts_xz]
    hi = [(x, y1, z) for x, z in pts_xz]
    m.face(cap_mat, hi, normals=[(0.0, 1.0, 0.0)] * steps, concave=True)
    m.face(cap_mat, lo[::-1], normals=[(0.0, -1.0, 0.0)] * steps, concave=True)
    for i in range(steps):
        j = (i + 1) % steps
        m.face(mat, [lo[i], lo[j], hi[j], hi[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _chevron_xy(cx: float, cy: float, half_w: float, band_h: float, tip_dx: float):
    """6-vertex concave chevron polygon pointing +X."""
    hy = band_h * 0.5
    x_tail = cx - half_w
    x_front = cx + half_w
    return [
        (x_tail, cy - hy),
        (x_tail + tip_dx, cy),
        (x_tail, cy + hy),
        (x_front - tip_dx, cy + hy),
        (x_front, cy),
        (x_front - tip_dx, cy - hy),
    ]


def _build_transport_belt(name: str, tier_hex: str, tier_dk_hex: str) -> ItemModel:
    m = ItemModel(name)

    tier = m.mat("tier", tier_hex, metallic=0.05, roughness=0.40, kind="painted")
    tier_dk = m.mat("tier_dk", tier_dk_hex, metallic=0.08, roughness=0.48, kind="painted")
    tread = m.mat("tread", "#8a7e74", metallic=0.35, roughness=0.62, kind="iron")
    tread_side = m.mat("tread_side", "#54392c", metallic=0.30, roughness=0.74, kind="iron")
    recess = m.mat("recess", "#1c1816", metallic=0.35, roughness=0.84, kind="iron")
    rust = m.mat("rust", "#6a4430", metallic=0.28, roughness=0.76, kind="iron")
    gear_m = m.mat("gear", "#b4b8bc", metallic=0.80, roughness=0.34, kind="metal")
    hub = m.mat("hub", "#5c5e60", metallic=0.75, roughness=0.46, kind="metal")

    # Dark bed under the treads and a rusty sole rail at the front.
    m.box(recess, (0.0, 0.022, 0.050), (0.270, 0.216, 0.066))
    m.box(rust, (0.0, -0.112, 0.008), (0.286, 0.044, 0.016))

    # Three thick chevron treads pointing +X; the outer two carry the tier wedge.
    for i, cx in enumerate((-0.096, 0.000, 0.096)):
        m.prism(tread_side, _chevron_xy(cx, 0.014, half_w=0.052, band_h=0.252, tip_dx=0.050),
                0.082, 0.122, cap_mat=tread, concave=True)
        # Front end of the tread folding down over the gears.
        m.box(tread_side, (cx - 0.027, -0.114, 0.092), (0.052, 0.024, 0.042), top_mat=tread)
        if i != 1:
            m.prism(tier_dk, _chevron_xy(cx + 0.002, 0.018, half_w=0.038, band_h=0.152, tip_dx=0.040),
                    0.122, 0.140, cap_mat=tier, concave=True)

    # Two large bright toothed wheels under the front edge, with dark hubs.
    for gx in (-0.084, 0.084):
        _sprocket_y(m, hub, gear_m, cx=gx, y0=-0.140, y1=-0.104, cz=0.050, r_out=0.050, r_root=0.035, teeth=8)
        m.cyl(recess, (gx, -0.145, 0.050), (gx, -0.139, 0.050), 0.022, n=8, caps=True, cap_mat=recess)
        m.cyl(hub, (gx, -0.150, 0.050), (gx, -0.144, 0.050), 0.010, n=6, caps=True, cap_mat=gear_m)
    # Axle rail joining the wheels.
    m.box(hub, (0.0, -0.116, 0.040), (0.082, 0.020, 0.018), top_mat=gear_m)

    return m


# ---------------------------------------------------------------------------
# Underground belt helpers
# ---------------------------------------------------------------------------

def _hood_curve(s: float) -> tuple[float, float]:
    """(y, z) of the hood: s=0 is the high rear edge, s=1 the low front mouth."""
    y = 0.092 - 0.186 * (s ** 1.7)
    z = 0.246 - 0.176 * (s ** 1.25)
    return (y, z)


def _clip_poly_halfspace(poly, fn):
    """Clip a 2D convex polygon against half-space fn(p) >= 0."""
    if not poly:
        return []
    out = []
    n = len(poly)
    for i in range(n):
        a = poly[i]
        b = poly[(i + 1) % n]
        fa = fn(a)
        fb = fn(b)
        if fa >= -1e-12:
            out.append(a)
            if fb < -1e-12:
                k = fa / (fa - fb)
                out.append((a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k))
        elif fb >= -1e-12:
            k = fa / (fa - fb)
            out.append((a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k))
    return out


def _build_underground_belt(name: str, tier_hex: str, tier_dk_hex: str) -> ItemModel:
    """The hood as the icon shows it: a curved striped sheet between two riveted
    steel rails, chevrons pointing +X, and a dark apron at the front."""
    m = ItemModel(name)

    tier = m.mat("tier", tier_hex, metallic=0.05, roughness=0.42, kind="painted")
    stripe = m.mat("stripe", mix_hex("#5c646a", tier_dk_hex, 0.18), metallic=0.40, roughness=0.58, kind="painted")
    rail = m.mat("rail", "#a09890", metallic=0.72, roughness=0.42, kind="metal")
    rail_side = m.mat("rail_side", "#6e4c38", metallic=0.45, roughness=0.62, kind="iron")
    apron = m.mat("apron", "#4a4a48", metallic=0.55, roughness=0.60, kind="iron")
    skirt = m.mat("skirt", "#4e382c", metallic=0.40, roughness=0.74, kind="iron")
    rivet = m.mat("rivet", "#d0d2d4", metallic=0.88, roughness=0.28, kind="metal")

    half = 0.108
    cuts = (0.0, 0.25, 0.50, 0.75, 1.0)
    chev = 0.070

    def at(x, s):
        y, z = _hood_curve(s)
        return (x, y, z)

    def shift(s):
        return chev * (1.0 - abs(2.0 * s - 1.0))

    # Chevron stripes: bands in u = x - shift(s), linear inside each segment.
    edges = (-0.20, -0.094, -0.052, -0.020, 0.022, 0.054, 0.20)
    mats = (tier, stripe, tier, stripe, tier, stripe)
    for sa, sb in zip(cuts[:-1], cuts[1:]):
        for u0, u1, mat in zip(edges[:-1], edges[1:], mats):
            quad = [(u0 + shift(sa), sa), (u1 + shift(sa), sa), (u1 + shift(sb), sb), (u0 + shift(sb), sb)]
            quad = _clip_poly_halfspace(quad, lambda p: p[0] + half)
            quad = _clip_poly_halfspace(quad, lambda p: half - p[0])
            if len(quad) < 3:
                continue
            pts = [at(x, s) for x, s in quad]
            n = cross(sub(pts[1], pts[0]), sub(pts[2], pts[0]))
            if n[2] - n[1] < 0.0:
                pts.reverse()
            m.face(mat, pts)
            # outward is up and to the front

    # Side walls down to the ground.
    prof = [_hood_curve(s) for s in cuts]
    prof += [(prof[-1][0], 0.0), (prof[0][0], 0.0)]
    _extrude_yz_profile(m, skirt, prof, -half - 0.012, -half)
    _extrude_yz_profile(m, skirt, prof, half, half + 0.012)
    # Back wall.
    y0, z0 = _hood_curve(0.0)
    m.box(skirt, (0.0, y0 - 0.006, z0 * 0.5 - 0.004), (2 * half, 0.012, z0 - 0.008))

    # Riveted rails across the rear and the mouth.
    for s, pad in ((0.0, 0.010), (0.95, 0.018)):
        y, z = _hood_curve(s)
        m.box(rail_side, (0.0, y, z + 0.004), (2 * half + 0.048, 0.030, 0.030), top_mat=rail)
        for x in (-0.108, -0.036, 0.036, 0.108):
            m.box(rivet, (x, y, z + 0.022), (0.016, 0.016, 0.008))

    # Dark apron flaring out in front of the mouth, down to the ground.
    ym, zm = _hood_curve(1.0)
    top = [(-half - 0.012, ym, zm - 0.012), (half + 0.012, ym, zm - 0.012)]
    bot = [(half + 0.034, ym - 0.040, 0.0), (-half - 0.034, ym - 0.040, 0.0)]
    m.face(apron, [bot[1], bot[0], top[1], top[0]])
    m.face(skirt, [bot[1], top[0], (-half - 0.012, ym + 0.03, 0.0)])
    m.face(skirt, [top[1], bot[0], (half + 0.012, ym + 0.03, 0.0)])
    m.box(rail_side, (0.0, ym - 0.040, 0.008), (2 * half + 0.072, 0.014, 0.016), top_mat=rail)

    return m


# ---------------------------------------------------------------------------
# Builders & CLI exporter
# ---------------------------------------------------------------------------

BUILDERS = {
    "transport-belt": lambda: _build_transport_belt("transport-belt", "#e8a81c", "#b88014"),
    "fast-transport-belt": lambda: _build_transport_belt("fast-transport-belt", "#dc3028", "#a4201a"),
    "express-transport-belt": lambda: _build_transport_belt("express-transport-belt", "#26a4f0", "#1c78b4"),
    "turbo-transport-belt": lambda: _build_transport_belt("turbo-transport-belt", "#7ce01e", "#52a012"),
    "underground-belt": lambda: _build_underground_belt("underground-belt", "#e8a81c", "#b88014"),
    "fast-underground-belt": lambda: _build_underground_belt("fast-underground-belt", "#dc3028", "#a4201a"),
    "express-underground-belt": lambda: _build_underground_belt("express-underground-belt", "#26a4f0", "#1c78b4"),
    "turbo-underground-belt": lambda: _build_underground_belt("turbo-underground-belt", "#7ce01e", "#52a012"),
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
            f"{name:26s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} y_min={st['y_min']:.4f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
