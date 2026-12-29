"""Wave 2 Foundry PBR 3D items: Gleba bio, eggs & bacteria (8 items).

Builds:
  - bioflux
  - bioplastic
  - biosulfur
  - biter-egg
  - pentapod-egg
  - iron-bacteria
  - copper-bacteria
  - nutrients

Models the clean hero object for every item (no recipe inset icons behind
bioplastic or biosulfur). Pure Python + Pillow via `item_forge.py`. Run
directly to export GLBs into `model-packs/foundry/items/<name>.glb`.
"""
from __future__ import annotations

from math import cos, hypot, pi, radians, sin, sqrt, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent.parent
OUT_DIR = REPO / "model-packs" / "foundry" / "items"

if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from items_gleba_produce import _bumps  # noqa: E402
from item_forge import ItemModel, add, basis, cross, dot, mul, rotate, sub, unit  # noqa: E402


# ---------------------------------------------------------------------------
# Shared geometry helpers (watertight CCW outward winding in Z-up)
# ---------------------------------------------------------------------------

def _revolve_z(target, profile_rz, seg_mats, n=12, smooth_segs=None, wobble=None, cap_normals=True):
    """Revolve an open `(r, z)` profile bottom->outside->top around local +Z.

    `seg_mats` has length `len(profile_rz) - 1`. Faces are wound CCW outward.
    Optional `wobble(k, theta) -> float` scales radius at ring `k`, angle `theta`.
    """
    smooth_segs = set() if smooth_segs is None else set(smooth_segs)
    thetas = [tau * i / n for i in range(n)]
    rings = []
    n_rings = []
    for k, (r, z) in enumerate(profile_rz):
        pts = []
        rads = []
        for th in thetas:
            rr = r * (1.0 + wobble(k, th) if wobble is not None else 1.0)
            pts.append((rr * cos(th), rr * sin(th), z))
            rads.append((cos(th), sin(th)))
        rings.append(pts)
        n_rings.append(rads)

    # Precompute smooth vertex normals per ring (averaged segment normals).
    seg_nr = []
    seg_nz = []
    for k in range(len(profile_rz) - 1):
        r0, z0 = profile_rz[k]
        r1, z1 = profile_rz[k + 1]
        dr, dz = r1 - r0, z1 - z0
        ln = hypot(dr, dz)
        if ln < 1e-9:
            seg_nr.append(0.0)
            seg_nz.append(1.0)
        else:
            seg_nr.append(dz / ln)
            seg_nz.append(-dr / ln)

    total = max(1, len(profile_rz) - 1)
    for k in range(len(profile_rz) - 1):
        r0, z0 = profile_rz[k]
        r1, z1 = profile_rz[k + 1]
        if hypot(r1 - r0, z1 - z0) < 1e-9:
            continue
        mat = seg_mats[k]
        p0, p1 = rings[k], rings[k + 1]
        is_smooth = k in smooth_segs
        v0, v1 = k / total, (k + 1) / total

        if is_smooth:
            if k > 0 and (k - 1) in smooth_segs:
                nr0 = seg_nr[k - 1] + seg_nr[k]
                nz0 = seg_nz[k - 1] + seg_nz[k]
            else:
                nr0, nz0 = seg_nr[k], seg_nz[k]
            if k + 1 < len(seg_nr) and (k + 1) in smooth_segs:
                nr1 = seg_nr[k] + seg_nr[k + 1]
                nz1 = seg_nz[k] + seg_nz[k + 1]
            else:
                nr1, nz1 = seg_nr[k], seg_nz[k]
            n0 = [unit((nr0 * cx, nr0 * cy, nz0)) for cx, cy in n_rings[k]]
            n1 = [unit((nr1 * cx, nr1 * cy, nz1)) for cx, cy in n_rings[k + 1]]
        else:
            n0 = n1 = None

        if r0 <= 1e-6:
            apex = (0.0, 0.0, z0)
            for i in range(n):
                j = (i + 1) % n
                u0, u1 = i / n, (i + 1) / n
                ns = [n1[j], n1[i], (0.0, 0.0, -1.0)] if (is_smooth and cap_normals) else None
                target.face(mat, [p1[j], p1[i], apex], uv=((u1, v1), (u0, v1), (0.5 * (u0 + u1), v0)), normals=ns)
        elif r1 <= 1e-6:
            apex = (0.0, 0.0, z1)
            for i in range(n):
                j = (i + 1) % n
                u0, u1 = i / n, (i + 1) / n
                ns = [n0[i], n0[j], (0.0, 0.0, 1.0)] if (is_smooth and cap_normals) else None
                target.face(mat, [p0[i], p0[j], apex], uv=((u0, v0), (u1, v0), (0.5 * (u0 + u1), v1)), normals=ns)
        else:
            for i in range(n):
                j = (i + 1) % n
                u0, u1 = i / n, (i + 1) / n
                ns = [n0[i], n0[j], n1[j], n1[i]] if is_smooth else None
                target.face(
                    mat,
                    [p0[i], p0[j], p1[j], p1[i]],
                    uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)),
                    normals=ns,
                )


def _rounded_rect_pts(hx, hy, r, segs=3):
    """CCW rounded rectangle 2D perimeter."""
    r = min(r, hx * 0.9, hy * 0.9)
    cx, cy = hx - r, hy - r
    corners = (
        (cx, cy, 0.0),
        (-cx, cy, pi * 0.5),
        (-cx, -cy, pi),
        (cx, -cy, pi * 1.5),
    )
    pts = []
    for ox, oy, a0 in corners:
        for i in range(segs + 1):
            a = a0 + (pi * 0.5) * (i / segs)
            pts.append((ox + r * cos(a), oy + r * sin(a)))
    return pts


def _faceted_spire(target, origin, rot, sections, tip_offset, mats, n=6, phase=0.0, cap_base=True, flat_scale=None):
    """Build a tapered faceted crystal/coral spire from stacked `(r, z)` sections to a pointed tip.

    `sections`: list of `(r, z)` tuples (length >= 2).
    `mats`: list of material names length `len(sections)` (last one used for tip pyramid).
    `flat_scale`: optional `(sx, sy)` to flatten into a coral petal or monoclinic blade.
    """
    sx, sy = (1.0, 1.0) if flat_scale is None else flat_scale
    xf = target.xf(origin=origin, rot=rot)
    rings = []
    for idx, (r, z) in enumerate(sections):
        # Slight alternating angular twist/asymmetry for organic crystal facets
        ph = phase + (0.04 if idx == len(sections) - 1 else 0.0)
        ring = []
        for i in range(n):
            th = ph + tau * i / n
            ring.append((r * sx * cos(th), r * sy * sin(th), z))
        rings.append(ring)

    if cap_base:
        xf.face(mats[0], rings[0][::-1], normals=[(0.0, 0.0, -1.0)] * n)

    for k in range(len(rings) - 1):
        r0, r1 = rings[k], rings[k + 1]
        mat = mats[k]
        v0 = k / len(rings)
        v1 = (k + 1) / len(rings)
        for i in range(n):
            j = (i + 1) % n
            u0, u1 = i / n, (i + 1) / n
            xf.face(mat, [r0[i], r0[j], r1[j], r1[i]], uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)))

    tip_mat = mats[-1]
    top_r = rings[-1]
    for i in range(n):
        j = (i + 1) % n
        u0, u1 = i / n, (i + 1) / n
        xf.face(tip_mat, [top_r[i], top_r[j], tip_offset], uv=((u0, 0.72), (u1, 0.72), (0.5 * (u0 + u1), 1.0)))


def _surface_bump(target, center, normal, r, h, mat, n=5):
    """Low embedded outward-facing smooth dome bump on a surface point."""
    w = unit(normal)
    u, v = basis(w)
    ring = [add(center, mul(add(mul(u, cos(tau * i / n)), mul(v, sin(tau * i / n))), r)) for i in range(n)]
    apex = add(center, mul(w, h))
    rn = [unit(add(mul(add(mul(u, cos(tau * i / n)), mul(v, sin(tau * i / n))), 0.8), mul(w, 0.6))) for i in range(n)]
    for i in range(n):
        j = (i + 1) % n
        u0, u1 = i / n, (i + 1) / n
        target.face(
            mat,
            [ring[i], ring[j], apex],
            uv=((u0, 0.2), (u1, 0.2), (0.5 * (u0 + u1), 0.9)),
            normals=[rn[i], rn[j], w],
        )


def _curved_capsule(target, center, yaw, length, rx, rz, bend, mat_body, mat_rim, n=8, spine_steps=5):
    """Smooth curved pill/bean bacterial cell lying along local X, bent in XY."""
    # Spine points from -0.5..+0.5 with gentle C-curve along +Y
    ts = [-0.5 + i / (spine_steps - 1) for i in range(spine_steps)]
    # Profile radii scale along spine for plump rounded bean silhouette
    # Plus two hemispherical cap rings beyond each end.
    samples = []
    # Start hemisphere cap ring
    t_start = -0.5
    samples.append((t_start - 0.085, 0.56, True))
    for t in ts:
        # Gently wider near center, soft taper at ends
        sc = 0.88 + 0.14 * cos(t * pi)
        samples.append((t, sc, False))
    samples.append((0.5 + 0.085, 0.56, True))

    def spine_pos(t):
        x = t * length
        y = bend * (1.0 - 4.0 * t * t)
        return (x, y, rz)

    def spine_tan(t):
        dx = length
        dy = -8.0 * bend * t
        return unit((dx, dy, 0.0))

    xf = target.xf(origin=center, rot=(0.0, 0.0, yaw))
    rings = []
    n_rings = []
    for t, sc, _is_cap in samples:
        p = spine_pos(t)
        tang = spine_tan(t)
        side = unit(cross((0.0, 0.0, 1.0), tang))
        up = (0.0, 0.0, 1.0)
        pts = []
        nms = []
        for i in range(n):
            th = tau * i / n
            cs, sn = cos(th), sin(th)
            # Slightly flatter underside so cell rests cleanly on the ground
            z_off = sn * rz * sc * (0.78 if sn < 0.0 else 1.0)
            pt = add(p, add(mul(side, cs * rx * sc), mul(up, z_off)))
            nm = unit(add(mul(side, cs / max(1e-5, rx)), mul(up, sn / max(1e-5, rz))))
            if _is_cap:
                cap_sign = -1.0 if t < 0.0 else 1.0
                nm = unit(add(mul(nm, 0.72), mul(tang, 0.69 * cap_sign)))
            pts.append(pt)
            nms.append(nm)
        rings.append(pts)
        n_rings.append(nms)

    # Side bands: use rim swatch along the lower-outer edges for crisp membrane read
    for k in range(len(rings) - 1):
        r0, r1 = rings[k], rings[k + 1]
        nm0, nm1 = n_rings[k], n_rings[k + 1]
        v0 = k / max(1, len(rings) - 1)
        v1 = (k + 1) / max(1, len(rings) - 1)
        for i in range(n):
            j = (i + 1) % n
            u0, u1 = i / n, (i + 1) / n
            # Top half gets main body cobalt/blue; outer rim band gets bright cyan membrane
            ang_mid = tau * (i + 0.5) / n
            use_rim = (sin(ang_mid) < 0.35 and sin(ang_mid) > -0.65)
            m = mat_rim if use_rim else mat_body
            # Ring index increases along +X (tangent). With side = Z x tang and increasing theta
            # rotating side -> up, CCW outward winding is [r0[i], r0[j], r1[j], r1[i]].
            xf.face(
                m,
                [r0[i], r0[j], r1[j], r1[i]],
                uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)),
                normals=[nm0[i], nm0[j], nm1[j], nm1[i]],
            )

    # End poles (outward-wound CCW caps)
    p_lo = add(spine_pos(-0.5), mul(spine_tan(-0.5), -0.145 * length))
    p_lo = (p_lo[0], p_lo[1], rz * 0.96)
    p_hi = add(spine_pos(0.5), mul(spine_tan(0.5), 0.145 * length))
    p_hi = (p_hi[0], p_hi[1], rz * 0.96)
    n_lo = mul(spine_tan(-0.5), -1.0)
    n_hi = spine_tan(0.5)
    for i in range(n):
        j = (i + 1) % n
        xf.face(mat_rim, [rings[0][j], rings[0][i], p_lo], uv=((0.2, 0.2), (0.8, 0.2), (0.5, 0.0)),
                normals=[n_rings[0][j], n_rings[0][i], n_lo])
        xf.face(mat_rim, [rings[-1][i], rings[-1][j], p_hi], uv=((0.2, 0.8), (0.8, 0.8), (0.5, 1.0)),
                normals=[n_rings[-1][i], n_rings[-1][j], n_hi])

    return xf, spine_pos, spine_tan


# ---------------------------------------------------------------------------
# 8 Gleba bio/egg/bacteria item builders
# ---------------------------------------------------------------------------

def bioflux():
    """Cluster of 4 glowing fiery coral-orange-red angled crystal/coral spires."""
    m = ItemModel("bioflux")
    dark = m.mat("root", "#5c0c28", metallic=0.0, roughness=0.46, kind="crystal")
    mid = m.mat("coral", "#b02030", metallic=0.0, roughness=0.34, kind="crystal")
    glow_mid = m.mat("ember", "#d0402c", metallic=0.0, roughness=0.28, kind="emissive", glow=(0.18, 0.05, 0.015))
    tip = m.mat("tip", "#f08468", metallic=0.0, roughness=0.24, kind="emissive", glow=(0.24, 0.08, 0.02))

    # Compact dark crimson root mound so all spires anchor solidly on the ground
    m.rock(dark, (0.0, 0.0, 0.022), (0.082, 0.070, 0.030), seed=14, segs=6, rings=2, flat_bottom=True)

    # 4 primary angled coral-crystal spires flaring outward in a lush cupped cluster
    # Back-left tall spire (+Y, -X -> negative rx, negative ry)
    _faceted_spire(
        m,
        origin=(-0.034, 0.022, 0.010),
        rot=(radians(-6), radians(-8), radians(22)),
        sections=[(0.036, 0.0), (0.052, 0.058), (0.048, 0.118), (0.036, 0.162)],
        tip_offset=(-0.008, 0.006, 0.214),
        mats=[dark, mid, glow_mid, tip],
        n=6,
        phase=0.2,
        flat_scale=(1.12, 0.72),
    )
    # Back-right tall spire (+Y, +X -> negative rx, positive ry)
    _faceted_spire(
        m,
        origin=(0.038, 0.024, 0.010),
        rot=(radians(-7), radians(9), radians(-26)),
        sections=[(0.034, 0.0), (0.048, 0.054), (0.044, 0.112), (0.034, 0.152)],
        tip_offset=(0.010, 0.006, 0.200),
        mats=[dark, mid, glow_mid, tip],
        n=6,
        phase=0.55,
        flat_scale=(1.10, 0.70),
    )
    # Front-left medium flaring spire (-Y, -X -> positive rx, negative ry)
    _faceted_spire(
        m,
        origin=(-0.044, -0.026, 0.008),
        rot=(radians(9), radians(-9), radians(-14)),
        sections=[(0.030, 0.0), (0.044, 0.042), (0.036, 0.088)],
        tip_offset=(-0.012, -0.006, 0.144),
        mats=[dark, glow_mid, tip],
        n=5,
        phase=0.4,
        flat_scale=(1.08, 0.74),
    )
    # Front-right forward-canted hero spire (-Y, +X -> positive rx, positive ry)
    _faceted_spire(
        m,
        origin=(0.026, -0.034, 0.008),
        rot=(radians(9), radians(7), radians(18)),
        sections=[(0.029, 0.0), (0.043, 0.042), (0.035, 0.088)],
        tip_offset=(0.008, -0.008, 0.140),
        mats=[dark, glow_mid, tip],
        n=5,
        phase=0.85,
        flat_scale=(1.06, 0.76),
    )
    return m


def bioplastic():
    """Clean smooth chamfered pale off-white/grey plastic bar (no recipe insets)."""
    m = ItemModel("bioplastic")
    body = m.mat("plastic", "#d8dadb", metallic=0.0, roughness=0.38, kind="painted")
    top = m.mat("plastic_top", "#e2e4e4", metallic=0.0, roughness=0.34, kind="painted")
    side = m.mat("plastic_side", "#c6cacd", metallic=0.0, roughness=0.42, kind="painted")

    # Rounded molded bar: ~0.26 x 0.13 x 0.07
    outer_xy = _rounded_rect_pts(0.130, 0.065, 0.022, segs=3)  # 16 verts
    n = len(outer_xy)

    # Stacked Z rings: bottom inset -> bottom bevel -> lower wall -> upper wall -> top chamfer -> soft crown
    layers = (
        (0.000, 0.90, side, (0.0, 0.0, -1.0)),
        (0.010, 0.99, side, None),
        (0.022, 1.00, body, None),
        (0.050, 1.00, body, None),
        (0.062, 0.93, top, None),
        (0.070, 0.78, top, None),
    )

    rings = []
    for z, sc, _mat, _nrm in layers:
        rings.append([(x * sc, y * sc, z) for x, y in outer_xy])

    # Outward 2D radial direction for smooth rounded-bar normals
    rad_2d = []
    for i in range(n):
        p_prev = outer_xy[i - 1]
        p_next = outer_xy[(i + 1) % n]
        tx, ty = p_next[0] - p_prev[0], p_next[1] - p_prev[1]
        ln = hypot(tx, ty)
        rad_2d.append((ty / ln, -tx / ln) if ln > 1e-9 else (1.0, 0.0))

    # Bottom cap
    m.face(side, rings[0][::-1], normals=[(0.0, 0.0, -1.0)] * n)

    # Layer-by-layer smooth normal tilt (z component)
    nz_vals = (-0.65, -0.18, 0.0, 0.10, 0.58, 0.88)
    for k in range(len(layers) - 1):
        r0, r1 = rings[k], rings[k + 1]
        mat = layers[k + 1][2]
        nz0, nz1 = nz_vals[k], nz_vals[k + 1]
        xy0 = sqrt(max(0.0, 1.0 - nz0 * nz0))
        xy1 = sqrt(max(0.0, 1.0 - nz1 * nz1))
        for i in range(n):
            j = (i + 1) % n
            u0, u1 = i / n, (i + 1) / n
            nm = [
                unit((rad_2d[i][0] * xy0, rad_2d[i][1] * xy0, nz0)),
                unit((rad_2d[j][0] * xy0, rad_2d[j][1] * xy0, nz0)),
                unit((rad_2d[j][0] * xy1, rad_2d[j][1] * xy1, nz1)),
                unit((rad_2d[i][0] * xy1, rad_2d[i][1] * xy1, nz1)),
            ]
            m.face(mat, [r0[i], r0[j], r1[j], r1[i]], uv=((u0, k / 5.0), (u1, k / 5.0), (u1, (k + 1) / 5.0), (u0, (k + 1) / 5.0)), normals=nm)

    # Top flat cap
    m.face(top, rings[-1], normals=[(0.0, 0.0, 1.0)] * n)
    # Turned to the icon's diagonal (verts are in Godot coords: x, up, -north).
    c, t = cos(radians(-35)), sin(radians(-35))
    for verts, _ in m._groups.values():
        verts[:] = [((q[0] * c + q[2] * t, q[1], q[2] * c - q[0] * t), (w[0] * c + w[2] * t, w[1], w[2] * c - w[0] * t), uv)
                    for q, w, uv in verts]
    return m


def biosulfur():
    """Cluster of 5 sharp bright yellow-chartreuse sulfur crystals (no recipe insets)."""
    m = ItemModel("biosulfur")
    root = m.mat("sulfur_base", "#6b6e10", metallic=0.0, roughness=0.58, kind="rock")
    deep = m.mat("sulfur_dark", "#80700c", metallic=0.0, roughness=0.36, kind="crystal")
    bright = m.mat("sulfur_mid", "#bca810", metallic=0.0, roughness=0.32, kind="crystal")
    tip = m.mat("sulfur_tip", "#e0d028", metallic=0.0, roughness=0.26, kind="crystal")

    # Compact crusty base anchoring all 5 crystal blades
    m.rock(root, (0.0, 0.0, 0.020), (0.088, 0.080, 0.028), seed=7, segs=7, rings=2, flat_bottom=True)

    # Hero central tall sharp blade (slight outward tilt +Y, +X)
    _faceted_spire(
        m,
        origin=(0.010, 0.010, 0.008),
        rot=(radians(-10), radians(12), radians(15)),
        sections=[(0.035, 0.0), (0.043, 0.080), (0.028, 0.168)],
        tip_offset=(0.008, 0.004, 0.228),
        mats=[deep, bright, tip],
        n=6,
        phase=0.1,
        flat_scale=(1.08, 0.82),
    )
    # Left-back leaning medium crystal (+Y, -X -> negative rx, negative ry)
    _faceted_spire(
        m,
        origin=(-0.034, 0.018, 0.008),
        rot=(radians(-16), radians(-26), radians(-18)),
        sections=[(0.029, 0.0), (0.035, 0.064), (0.022, 0.126)],
        tip_offset=(-0.006, 0.004, 0.172),
        mats=[deep, bright, tip],
        n=5,
        phase=0.4,
        flat_scale=(1.05, 0.80),
    )
    # Right-front outward crystal (-Y, +X -> positive rx, positive ry)
    _faceted_spire(
        m,
        origin=(0.042, -0.016, 0.008),
        rot=(radians(16), radians(28), radians(25)),
        sections=[(0.028, 0.0), (0.034, 0.056), (0.020, 0.112)],
        tip_offset=(0.008, -0.004, 0.154),
        mats=[deep, bright, tip],
        n=5,
        phase=0.75,
        flat_scale=(1.04, 0.84),
    )
    # Front-left smaller crystal (-Y, -X -> positive rx, negative ry)
    _faceted_spire(
        m,
        origin=(-0.022, -0.036, 0.008),
        rot=(radians(26), radians(-18), radians(32)),
        sections=[(0.024, 0.0), (0.028, 0.048), (0.018, 0.092)],
        tip_offset=(-0.004, -0.006, 0.126),
        mats=[deep, bright, tip],
        n=5,
        phase=0.25,
    )
    # Back small supporting crystal (+Y -> negative rx)
    _faceted_spire(
        m,
        origin=(-0.006, 0.042, 0.008),
        rot=(radians(-26), radians(-8), radians(-40)),
        sections=[(0.023, 0.0), (0.027, 0.044)],
        tip_offset=(0.002, 0.006, 0.106),
        mats=[deep, tip],
        n=5,
        phase=0.6,
    )
    for (x, y, sz, a, mat) in ((0.066, 0.030, 0.038, 0.5, bright), (-0.064, -0.012, 0.042, 1.1, deep),
                              (0.010, -0.066, 0.034, 0.2, bright), (-0.040, 0.056, 0.032, 0.8, tip)):
        m.box(mat, (x, y, sz * 0.62), (sz, sz, sz), rot=(0.6, 0.5, a), top_mat=tip)
    return m


def biter_egg():
    """Tilted ribbed oval organic cocoon/egg with ~4 segmented ridges."""
    m = ItemModel("biter-egg")
    ridge_hi = m.mat("shell_hi", "#e89c34", metallic=0.0, roughness=0.52, kind="organic")
    shell = m.mat("shell", "#efd9a8", metallic=0.0, roughness=0.58, kind="organic")
    band = m.mat("groove", "#7c4012", metallic=0.0, roughness=0.68, kind="organic")
    tip = m.mat("tip", "#f0cb84", metallic=0.0, roughness=0.48, kind="organic")

    # Elongated ribbed ovoid profile along local Z (length ~0.25, radius ~0.088)
    # 4 plump segmented ridge crests separated by recessed dark ring bands
    profile = [
        (0.000, -0.125),
        (0.036, -0.114),
        (0.056, -0.094),   # ridge 1
        (0.046, -0.072),   # groove 1
        (0.076, -0.046),   # ridge 2 (plumpest)
        (0.062, -0.020),   # groove 2
        (0.086,  0.008),   # ridge 3 (widest)
        (0.068,  0.036),   # groove 3
        (0.076,  0.064),   # ridge 4
        (0.054,  0.086),   # groove 4
        (0.050,  0.106),   # cap collar
        (0.028,  0.120),
        (0.000,  0.126),
    ]
    # Each ridge crest (rising face) gets bright amber/gold; recessed trough gets dark brown.
    seg_mats = [band, ridge_hi, shell, band, ridge_hi, shell, ridge_hi, shell, band, shell, tip, tip]
    smooth = set(range(len(seg_mats)))

    # Tilt egg organically diagonally so all 4 segmented ridges read clearly from isometric view
    xf = m.xf(origin=(0.0, 0.0, 0.112), rot=(radians(-6), radians(34), radians(0)))
    _revolve_z(
        xf,
        profile,
        seg_mats,
        n=12,
        smooth_segs=smooth,
        wobble=lambda k, th: 0.04 * sin(th * 2.0 + k * 0.5) if 0 < k < len(profile) - 1 else 0.0,
    )
    return m


def pentapod_egg():
    """Glossy olive-emerald oval egg on subtle root tendrils with glowing lime core bump."""
    m = ItemModel("pentapod-egg")
    shell = m.mat("egg_shell", "#7e8c14", metallic=0.0, roughness=0.22, kind="organic")
    belly = m.mat("egg_dark", "#56620c", metallic=0.0, roughness=0.30, kind="organic")
    root = m.mat("root", "#526a22", metallic=0.0, roughness=0.52, kind="organic")
    core = m.mat("lime_core", "#1e5846", metallic=0.0, roughness=0.18, kind="glass")
    core_rim = m.mat("lime_rim", "#9caa1c", metallic=0.0, roughness=0.24, kind="organic")

    # Plump glossy egg sac profile
    profile = [
        (0.000, 0.000),
        (0.068, 0.006),
        (0.098, 0.036),
        (0.110, 0.082),
        (0.104, 0.132),
        (0.080, 0.172),
        (0.044, 0.194),
        (0.000, 0.200),
    ]
    seg_mats = [belly, belly, shell, shell, shell, core_rim, core]
    _revolve_z(
        m,
        profile,
        seg_mats,
        n=12,
        smooth_segs=set(range(len(seg_mats))),
        wobble=lambda k, th: 0.05 * cos(th * 3.0 + k * 0.4) if 1 <= k <= 4 else 0.0,
    )

    # Glowing pale lime-green embryo/core bump visible on upper-front crown (+rx tilts +Z toward -Y)
    m.dome(core, (0.010, -0.024, 0.160), 0.042, 0.040, 0.034, segs=8, rings=3, bottom=False, smooth=True,
           _rot=(radians(18), radians(8), 0.0))

    # 5 subtle root tendrils gently curving outward to grip the ground
    for i in range(5):
        ang = tau * i / 5.0 + 0.25
        p0 = (0.072 * cos(ang), 0.072 * sin(ang), 0.044)
        p1 = (0.106 * cos(ang + 0.05), 0.106 * sin(ang + 0.05), 0.017)
        p2 = (0.128 * cos(ang + 0.09), 0.128 * sin(ang + 0.09), 0.005)
        m.cyl(root, p0, p1, 0.018, r2=0.013, n=5, caps=False, smooth=True)
        m.cyl(belly, p1, p2, 0.013, r2=0.006, n=5, caps=True, smooth=True)

    return m


def iron_bacteria():
    """Twin curved elongated blue-teal bacterial capsule cells with pale cyan bumps."""
    m = ItemModel("iron-bacteria")
    body = m.mat("cell_blue", "#5464b4", metallic=0.0, roughness=0.38, kind="organic")
    rim = m.mat("cell_teal", "#58bcc0", metallic=0.0, roughness=0.32, kind="organic")
    spot = m.mat("spot_cyan", "#aae8fa", metallic=0.0, roughness=0.28, kind="organic")
    nucleus = m.mat("nucleus", "#28306c", metallic=0.0, roughness=0.42, kind="organic")

    cells = (
        ((-0.022, 0.040, 0.0), radians(48), 0.184, 0.042, 0.038, 0.018),
        ((0.022, -0.040, 0.0), radians(40), 0.180, 0.040, 0.036, -0.017),
    )

    for idx, (ctr, yaw, ln, rx, rz, bend) in enumerate(cells):
        xf, spine_pos, _spine_tan = _curved_capsule(
            m, ctr, yaw, ln, rx, rz, bend, body, rim, n=8, spine_steps=5,
        )
        # 2 darker inner nucleus dots on top of each capsule
        for t in (-0.22, 0.20):
            sp = spine_pos(t)
            _surface_bump(xf, (sp[0], sp[1], sp[2] + rz * 0.88), (0.0, 0.0, 1.0), 0.024, 0.012, nucleus, n=6)
        # 5 tiny pale cyan surface spot bumps dotting top flanks
        bumps = (
            (-0.34, 0.62, 0.66),
            (-0.04, -0.70, 0.60),
            (0.06, 0.72, 0.56),
            (0.32, -0.58, 0.66),
            (0.38, 0.48, 0.58),
        )
        sgn = 1.0 if idx == 0 else -1.0
        for t, sy, sz in bumps:
            sp = spine_pos(t)
            pos = (sp[0], sp[1] + sy * sgn * rx * 0.90, sp[2] + sz * rz * 0.88)
            nrm = (0.0, sy * sgn, sz)
            _surface_bump(xf, pos, nrm, 0.008, 0.006, spot, n=4)
    return m


def copper_bacteria():
    """Cluster of 3 flattened circular warm orange-yellow bacterial cell disks."""
    m = ItemModel("copper-bacteria")
    rim = m.mat("cell_rim", "#9c4e24", metallic=0.0, roughness=0.46, kind="organic")
    body = m.mat("cell_amber", "#d88a30", metallic=0.0, roughness=0.40, kind="organic")
    center = m.mat("cell_core", "#e89880", metallic=0.0, roughness=0.34, kind="organic")
    dot_m = m.mat("cell_dot", "#7c2838", metallic=0.0, roughness=0.44, kind="organic")

    disks = (
        ((-0.056, 0.034, 0.000), 0.068, 0.048, 0.3),
        ((0.058, 0.022, 0.000), 0.062, 0.044, 1.4),
        ((-0.004, -0.054, 0.000), 0.064, 0.046, 2.2),
    )

    for (ox, oy, oz), rad, h, phase in disks:
        profile = [
            (0.000, 0.000),
            (rad * 0.84, 0.000),
            (rad * 1.00, h * 0.36),
            (rad * 0.88, h * 0.72),
            (rad * 0.44, h * 0.86),
            (0.000, h * 1.04),
        ]
        seg_mats = [rim, rim, body, body, center]
        xf = m.xf(origin=(ox, oy, oz))
        _revolve_z(
            xf,
            profile,
            seg_mats,
            n=10,
            smooth_segs=set(range(len(seg_mats))),
            wobble=lambda k, th, ph=phase: 0.07 * sin(th * 3.0 + ph) if k in (1, 2, 3) else 0.0,
        )
        # 2 tiny dark-copper organelle dots near the rim + 1 bright inner bump
        _surface_bump(xf, (rad * 0.36 * cos(phase), rad * 0.36 * sin(phase), h * 0.80), (0.0, 0.0, 1.0), 0.020, 0.014, dot_m, n=4)
        _surface_bump(xf, (rad * 0.42 * cos(phase + 2.4), rad * 0.42 * sin(phase + 2.4), h * 0.78), (0.0, 0.0, 1.0), 0.017, 0.012, dot_m, n=4)
        _surface_bump(xf, (rad * 0.14 * cos(phase + 4.2), rad * 0.14 * sin(phase + 4.2), h * 0.92), (0.0, 0.0, 1.0), 0.018, 0.014, dot_m, n=4)
    return m


def nutrients():
    """Smooth bright cream-white domed powder mound with irregular scalloped base."""
    m = ItemModel("nutrients")
    cream = m.mat("powder_top", "#f2eee4", metallic=0.0, roughness=0.90, kind="concrete")
    mid = m.mat("powder_mid", "#ebe6dc", metallic=0.0, roughness=0.92, kind="concrete")
    skirt = m.mat("powder_base", "#d2cbbd", metallic=0.0, roughness=0.94, kind="concrete")

    # Soft conical-domed heap (~0.24 x 0.24 x 0.10)
    profile = [
        (0.000, 0.000),
        (0.116, 0.000),
        (0.112, 0.016),
        (0.092, 0.040),
        (0.068, 0.066),
        (0.042, 0.086),
        (0.018, 0.098),
        (0.000, 0.102),
    ]
    seg_mats = [skirt, skirt, mid, mid, cream, cream, cream]

    def scallop(k, th):
        # Irregular scalloped skirt fades smoothly toward the soft cream peak
        if k == 0 or k == len(profile) - 1:
            return 0.0
        amp = max(0.0, 0.12 * (1.0 - (k - 1) / 5.5))
        return amp * (0.58 * sin(th * 3.0 + 0.4) + 0.28 * cos(th * 5.0 - 0.8) + 0.14 * sin(th * 7.0 + 1.1))

    _revolve_z(
        m,
        profile,
        seg_mats,
        n=16,
        smooth_segs={1, 2, 3, 4, 5, 6},
        wobble=scallop,
    )

    # 3 soft rounded spilled powder mounds nestled tightly along the scalloped skirt
    tufts = (
        (0.088, -0.042, 0.030, 0.014),
        (-0.078, -0.060, 0.028, 0.013),
        (-0.064, 0.074, 0.026, 0.012),
    )
    for ox, oy, r, h in tufts:
        _surface_bump(m, (ox, oy, 0.000), (0.0, 0.0, 1.0), r, h, skirt, n=7)
    grain = m.mat("powder_grain", "#d8c0b4", metallic=0.0, roughness=0.92, kind="concrete")
    _bumps(m, (0.0, 0.0, 0.030), (0.105, 0.105, 0.072), (grain, cream, mid), 30, 0.010, 0.006, seed=2, low=0.0, hug=True)
    return m


BUILDERS = {
    "bioflux": bioflux,
    "bioplastic": bioplastic,
    "biosulfur": biosulfur,
    "biter-egg": biter_egg,
    "pentapod-egg": pentapod_egg,
    "iron-bacteria": iron_bacteria,
    "copper-bacteria": copper_bacteria,
    "nutrients": nutrients,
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
