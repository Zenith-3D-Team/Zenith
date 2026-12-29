"""Wave 2 Foundry PBR 3D items: Gleba produce, pulp, seeds & spoilage (8 items).

Builds:
  - spoilage
  - yumako
  - yumako-mash
  - yumako-seed
  - jellynut
  - jelly
  - jellynut-seed
  - tree-seed

Pure Python + Pillow via `item_forge.py`. Run directly to export GLBs into
`model-packs/foundry/items/<name>.glb`.
"""
from __future__ import annotations

from math import cos, pi, radians, sin, tau, sqrt
from pathlib import Path
import random
import sys

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent.parent
OUT_DIR = REPO / "model-packs" / "foundry" / "items"

if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, add, basis, mul, sub, unit  # noqa: E402


# ---------------------------------------------------------------------------
# Shared organic geometry helpers (outward CCW winding in Z-up coords)
# ---------------------------------------------------------------------------

def _organic_lump(target, center, radii, seed=1, segs=8, rings=4, mat="body",
                  top_mat=None, flat_bottom=True, bump=0.11, smooth=True):
    """Smooth irregular organic mound/glob with optional flat grounded base."""
    rng = random.Random(seed)
    rx, ry, rz = radii
    p1, p2, p3 = rng.uniform(0, tau), rng.uniform(0, tau), rng.uniform(0, tau)
    rows = []
    n_rows = []
    for ir in range(rings):
        t = (ir + 0.5) / rings
        phi = -0.44 * pi + 0.88 * pi * t
        cp, sp = cos(phi), sin(phi)
        row = []
        nrow = []
        for s in range(segs):
            ang = tau * s / segs + rng.uniform(-0.03, 0.03)
            w = (
                1.0
                + bump * sin(2.0 * ang + p1) * cp
                + bump * 0.55 * cos(3.0 * ang - p2 + t * 2.0)
                + bump * 0.35 * sin(t * pi * 2.0 + p3)
            )
            cr = cp * w
            sz = sp * (1.0 + bump * 0.25 * cos(2.0 * ang + p3))
            if flat_bottom and sz < -0.58:
                sz = -0.58
            dx, dy, dz = cr * rx * cos(ang), cr * ry * sin(ang), sz * rz
            row.append(add(center, (dx, dy, dz)))
            if flat_bottom and ir == 0 and sz <= -0.57:
                nrow.append(unit((dx * 0.45, dy * 0.45, -rz)))
            else:
                nrow.append(unit((dx / max(1e-6, rx * rx), dy / max(1e-6, ry * ry), dz / max(1e-6, rz * rz))))
        rows.append(row)
        n_rows.append(nrow)

    p_top = add(center, (rng.uniform(-0.08, 0.08) * rx, rng.uniform(-0.08, 0.08) * ry, rz * rng.uniform(0.92, 1.06)))
    p_bot = add(center, (0.0, 0.0, (-0.60 if flat_bottom else -0.94) * rz))
    mt = top_mat or mat

    for ir in range(rings - 1):
        r0, r1 = rows[ir], rows[ir + 1]
        n0, n1 = n_rows[ir], n_rows[ir + 1]
        fm = mt if ir >= rings - 2 else mat
        for s in range(segs):
            s2 = (s + 1) % segs
            ns = [n0[s], n0[s2], n1[s2], n1[s]] if smooth else None
            target.face(
                fm,
                [r0[s], r0[s2], r1[s2], r1[s]],
                uv=((s / segs, ir / rings), ((s + 1) / segs, ir / rings),
                    ((s + 1) / segs, (ir + 1) / rings), (s / segs, (ir + 1) / rings)),
                normals=ns,
            )
    top_n = (0.0, 0.0, 1.0)
    bot_n = (0.0, 0.0, -1.0)
    for s in range(segs):
        s2 = (s + 1) % segs
        ns_t = [n_rows[-1][s], n_rows[-1][s2], top_n] if smooth else None
        ns_b = [n_rows[0][s2], n_rows[0][s], bot_n] if smooth else None
        target.face(mt, [rows[-1][s], rows[-1][s2], p_top], uv=((0.2, 0.7), (0.8, 0.7), (0.5, 0.9)), normals=ns_t)
        target.face(mat, [rows[0][s2], rows[0][s], p_bot], uv=((0.8, 0.3), (0.2, 0.3), (0.5, 0.1)), normals=ns_b)


def _loft_x(target, rings_data, ring_mats, p_lo, p_hi, lo_mat, hi_mat,
            segs, uv_rows=None, smooth=True):
    """Loft a closed horizontal oval/seed profile along local X.

    Each entry in `rings_data` is a list of `segs` `(x, y, z)` points ordered
    CCW when viewed from `+X` (i.e. advancing from `+Y` toward `+Z`).
    `ring_mats[k]` may be a swatch string or a list of length `segs` per quad.
    """
    n_rings = len(rings_data)
    if uv_rows is None:
        uv_rows = [k / max(1, n_rings - 1) for k in range(n_rings)]

    # Compute smooth per-vertex normals from adjacent rings when requested.
    centres = []
    for ring in rings_data:
        cx = sum(p[0] for p in ring) / segs
        cy = sum(p[1] for p in ring) / segs
        cz = sum(p[2] for p in ring) / segs
        centres.append((cx, cy, cz))

    # Outward normals from radial offset plus axial blend for ends.
    v_nrms = []
    for k, ring in enumerate(rings_data):
        cx, cy, cz = centres[k]
        ax_bias = -0.35 if k == 0 else (0.35 if k == n_rings - 1 else 0.0)
        row = []
        for s in range(segs):
            p = ring[s]
            row.append(unit((p[0] - cx + ax_bias * 0.04, p[1] - cy, p[2] - cz)))
        v_nrms.append(row)

    for k in range(n_rings - 1):
        r0, r1 = rings_data[k], rings_data[k + 1]
        n0, n1 = v_nrms[k], v_nrms[k + 1]
        m_spec = ring_mats[k]
        v0, v1 = uv_rows[k], uv_rows[k + 1]
        for s in range(segs):
            s2 = (s + 1) % segs
            mat = m_spec[s] if isinstance(m_spec, (list, tuple)) else m_spec
            u0, u1 = s / segs, (s + 1) / segs
            ns = [n0[s], n0[s2], n1[s2], n1[s]] if smooth else None
            target.face(mat, [r0[s], r0[s2], r1[s2], r1[s]],
                        uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)), normals=ns)

    # -X tip fan and +X tip fan (outward CCW).
    lo_m_list = lo_mat if isinstance(lo_mat, (list, tuple)) else [lo_mat] * segs
    hi_m_list = hi_mat if isinstance(hi_mat, (list, tuple)) else [hi_mat] * segs
    n_lo_tip = (-1.0, 0.0, 0.0)
    n_hi_tip = (1.0, 0.0, 0.0)
    for s in range(segs):
        s2 = (s + 1) % segs
        ns_lo = [n_lo_tip, v_nrms[0][s2], v_nrms[0][s]] if smooth else None
        ns_hi = [v_nrms[-1][s], v_nrms[-1][s2], n_hi_tip] if smooth else None
        target.face(lo_m_list[s], [p_lo, rings_data[0][s2], rings_data[0][s]],
                    uv=((0.5, 0.0), ((s + 1) / segs, 0.15), (s / segs, 0.15)), normals=ns_lo)
        target.face(hi_m_list[s], [rings_data[-1][s], rings_data[-1][s2], p_hi],
                    uv=((s / segs, 0.85), ((s + 1) / segs, 0.85), (0.5, 1.0)), normals=ns_hi)


def _spore_tuft(target, base, direction, length, r_base, mat):
    """Tiny 4-sided tapered mold spore tuft (open bottom, 4 tris)."""
    d = unit(direction)
    u, v = basis(d)
    tip = add(base, mul(d, length))
    pts = [
        add(base, mul(u, r_base)),
        add(base, mul(v, r_base)),
        add(base, mul(u, -r_base)),
        add(base, mul(v, -r_base)),
    ]
    for i in range(4):
        j = (i + 1) % 4
        target.face(mat, [pts[i], pts[j], tip], uv=((i * 0.25, 0.0), ((i + 1) * 0.25, 0.0), (0.5, 1.0)))


# ---------------------------------------------------------------------------
# 1. spoilage
# ---------------------------------------------------------------------------

def _ray_far(o, d, tris):
    """Distance to the outermost triangle along the ray (0 when none)."""
    def sb(a, b):
        return (a[0] - b[0], a[1] - b[1], a[2] - b[2])

    def cr(a, b):
        return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])

    def dt(a, b):
        return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]

    far = 0.0
    for a, b, c in tris:
        e1, e2 = sb(b, a), sb(c, a)
        h = cr(d, e2)
        det = dt(e1, h)
        if abs(det) < 1e-12:
            continue
        t0 = sb(o, a)
        u = dt(t0, h) / det
        q = cr(t0, e1)
        v = dt(d, q) / det
        if u >= 0 and v >= 0 and u + v <= 1:
            far = max(far, dt(e2, q) / det)
    return far


def _bumps(target, center, radii, mats, count, size, lift, seed=1, rot=(0.0, 0.0, 0.0), low=-0.75, hug=False):
    """Four-sided scales spread evenly over an ellipsoid (4 tris each): grain, seeds, speckle."""
    xf = target.xf(origin=center, rot=rot)
    # hug: sit each scale on the lumps already built (ray from the centre), not on the ellipsoid.
    skin = [[(v[0], -v[2], v[1]) for v in (verts[i][0] for i in idx[k:k + 3])]
            for verts, idx in target._groups.values() for k in range(0, len(idx), 3)] if hug else []
    rx, ry, rz = radii
    golden = pi * (3.0 - sqrt(5.0))
    for i in range(count):
        dz = 0.98 - (0.98 - low) * (i + 0.5) / count
        rr = sqrt(max(0.0, 1.0 - dz * dz))
        a = i * golden + seed
        d = (rr * cos(a), rr * sin(a), dz)
        p = (d[0] * rx, d[1] * ry, d[2] * rz)
        if hug:
            far = _ray_far(center, unit(p), skin)
            if far:
                p = tuple(c * far for c in unit(p))
        n = unit((d[0] / rx, d[1] / ry, d[2] / rz))
        u = unit((-n[1], n[0], 0.0)) if abs(n[2]) < 0.99 else (1.0, 0.0, 0.0)
        v = (n[1] * u[2] - n[2] * u[1], n[2] * u[0] - n[0] * u[2], n[0] * u[1] - n[1] * u[0])
        tip = (p[0] + n[0] * lift, p[1] + n[1] * lift, p[2] + n[2] * lift)
        c = [(p[0] + (u[0] * su + v[0] * sv) * size, p[1] + (u[1] * su + v[1] * sv) * size, p[2] + (u[2] * su + v[2] * sv) * size)
             for su, sv in ((1, 0), (0, 1), (-1, 0), (0, -1))]
        for k in range(4):
            xf.face(mats[i % len(mats)], [c[k], c[(k + 1) % 4], tip])


def spoilage():
    """Lumpy rotting brown-olive organic heap with pale blue-grey mold tufts."""
    m = ItemModel("spoilage")
    rot_brown = m.mat("rot_brown", "#6e5630", metallic=0.0, roughness=0.88, kind="organic")
    rot_dark = m.mat("rot_dark", "#4b391e", metallic=0.0, roughness=0.92, kind="organic")
    rot_olive = m.mat("rot_olive", "#7d8442", metallic=0.0, roughness=0.88, kind="organic")
    rot_moss = m.mat("rot_moss", "#5a6430", metallic=0.0, roughness=0.90, kind="organic")
    rot_ochre = m.mat("rot_ochre", "#947a44", metallic=0.0, roughness=0.86, kind="organic")
    mold_pale = m.mat("mold_pale", "#b8c8cc", metallic=0.0, roughness=0.94, kind="organic")
    mold_blue = m.mat("mold_blue", "#78949e", metallic=0.0, roughness=0.92, kind="organic")

    # Central rotting mound (flat-bottomed, warm brown with mossy top).
    _organic_lump(m, (0.0, 0.0, 0.044), (0.094, 0.088, 0.068),
                  seed=101, segs=9, rings=4, mat=rot_brown, top_mat=rot_brown, bump=0.11)

    # Overlapping rounded lumps breaking up the crown in brown, dark rot, olive and ochre.
    lumps = (
        ((-0.050, -0.022, 0.036), (0.056, 0.052, 0.048), rot_dark, rot_brown, 202),
        ((0.052, -0.020, 0.038), (0.054, 0.050, 0.048), rot_brown, rot_ochre, 203),
        ((-0.022, 0.048, 0.044), (0.056, 0.050, 0.052), rot_moss, rot_olive, 204),
        ((0.028, 0.034, 0.064), (0.050, 0.046, 0.044), rot_olive, rot_olive, 205),
    )
    for pos, rad, mat_b, mat_t, sd in lumps:
        _organic_lump(m, pos, rad, seed=sd, segs=6, rings=3, mat=mat_b, top_mat=mat_t, bump=0.12)

    # Tiny pale blue-grey mold cushions dotting the crown (3 x 16 = 48 tris).
    dots = (
        ((-0.032, 0.010, 0.096), (0.022, 0.019, 0.013), 301),
        ((0.032, 0.034, 0.092), (0.020, 0.018, 0.012), 302),
        ((0.006, -0.034, 0.090), (0.020, 0.017, 0.012), 303),
    )
    for pos, rad, sd in dots:
        _organic_lump(m, pos, rad, seed=sd, segs=4, rings=2, mat=mold_blue, top_mat=mold_pale,
                      flat_bottom=True, bump=0.08)

    # Sprouting pale blue-grey mold tufts/spores on top and upper flanks (12 x 4 = 48 tris).
    tufts = (
        ((-0.018, 0.012, 0.104), (-0.25, 0.18, 1.0), 0.040, 0.007, mold_pale),
        ((0.020, 0.026, 0.098), (0.35, 0.22, 1.0), 0.036, 0.006, mold_pale),
        ((0.006, -0.028, 0.094), (0.12, -0.38, 1.0), 0.034, 0.006, mold_blue),
        ((-0.044, -0.008, 0.082), (-0.52, -0.10, 0.85), 0.032, 0.006, mold_pale),
        ((0.052, 0.004, 0.080), (0.58, 0.05, 0.82), 0.030, 0.006, mold_blue),
        ((0.010, 0.062, 0.078), (0.10, 0.55, 0.84), 0.032, 0.006, mold_pale),
        ((-0.036, 0.052, 0.074), (-0.36, 0.48, 0.82), 0.028, 0.005, mold_blue),
        ((0.046, -0.038, 0.070), (0.48, -0.40, 0.78), 0.028, 0.005, mold_pale),
        ((-0.012, -0.054, 0.072), (-0.12, -0.52, 0.82), 0.026, 0.005, mold_pale),
        ((0.068, -0.018, 0.062), (0.72, -0.18, 0.68), 0.026, 0.005, mold_blue),
        ((-0.068, -0.032, 0.060), (-0.70, -0.28, 0.68), 0.024, 0.005, mold_pale),
        ((0.028, 0.002, 0.104), (0.20, -0.10, 1.0), 0.030, 0.005, mold_blue),
    )
    for base, d, ln, rb, mat in tufts:
        _spore_tuft(m, base, d, ln, rb, mat)

    pale = m.mat("mould_pale", "#a8c4c0", metallic=0.0, roughness=0.85, kind="organic")
    rot_orange = m.mat("rot_orange", "#b87828", metallic=0.0, roughness=0.80, kind="organic")
    _bumps(m, (0.0, 0.0, 0.052), (0.096, 0.090, 0.074), (pale, rot_orange, pale), 30, 0.009, 0.009, seed=5, low=-0.2, hug=True)
    return m


# ---------------------------------------------------------------------------
# 2. yumako
# ---------------------------------------------------------------------------


def yumako():
    """Glossy crimson oval fruit covered in a diamond pattern of raised scales."""
    m = ItemModel("yumako")
    skin = m.mat("skin", "#a81c1c", metallic=0.0, roughness=0.36, kind="organic")
    scale = m.mat("scale", "#dc3830", metallic=0.0, roughness=0.28, kind="organic")
    hi = m.mat("scale_hi", "#e8584c", metallic=0.0, roughness=0.26, kind="organic")
    tip = m.mat("tip", "#c86848", metallic=0.0, roughness=0.50, kind="organic")
    rot = (0.20, 0.38, 0.0)
    m.xf(origin=(0.0, 0.0, 0.094), rot=rot).sphere(skin, (0.0, 0.0, 0.0), 0.088, 0.088, 0.100, segs=10, rings=7)
    _bumps(m, (0.0, 0.0, 0.094), (0.087, 0.087, 0.099), (scale, scale, hi), 52, 0.027, 0.006, rot=rot)
    m.xf(origin=(0.0, 0.0, 0.094), rot=rot).cyl(tip, (0.0, 0.0, 0.094), (0.0, 0.0, 0.116), 0.016, n=5, r2=0.004, caps=True)
    return m


# ---------------------------------------------------------------------------
# 3. yumako-mash
# ---------------------------------------------------------------------------

def yumako_mash():
    """Irregular lumpy bright orange-amber-red pulpy mound."""
    m = ItemModel("yumako-mash")
    pulp_orange = m.mat("pulp_orange", "#d86c20", metallic=0.0, roughness=0.45, kind="organic")
    pulp_amber = m.mat("pulp_amber", "#e89838", metallic=0.0, roughness=0.40, kind="organic")
    pulp_red = m.mat("pulp_red", "#b83c18", metallic=0.0, roughness=0.46, kind="organic")
    pulp_deep = m.mat("pulp_deep", "#8e2612", metallic=0.0, roughness=0.52, kind="organic")
    pulp_pale = m.mat("pulp_pale", "#edb060", metallic=0.0, roughness=0.38, kind="organic")

    # Central plump wet mashed mound.
    _organic_lump(m, (0.0, 0.0, 0.054), (0.090, 0.086, 0.078),
                  seed=401, segs=9, rings=4, mat=pulp_red, top_mat=pulp_orange, bump=0.11)

    # Overlapping rounded juicy amber, orange, crimson, and pale fleshy pulp globs.
    globs = (
        ((-0.048, -0.024, 0.038), (0.056, 0.052, 0.048), pulp_deep, pulp_red, 402),
        ((0.050, -0.018, 0.036), (0.054, 0.050, 0.046), pulp_red, pulp_orange, 403),
        ((-0.022, 0.046, 0.044), (0.056, 0.050, 0.050), pulp_orange, pulp_amber, 404),
        ((0.036, 0.038, 0.040), (0.050, 0.046, 0.046), pulp_deep, pulp_orange, 405),
        ((0.008, -0.046, 0.036), (0.048, 0.044, 0.044), pulp_red, pulp_amber, 406),
        ((-0.016, 0.006, 0.086), (0.052, 0.048, 0.040), pulp_orange, pulp_amber, 407),
    )
    for pos, rad, mb, mt, sd in globs:
        _organic_lump(m, pos, rad, seed=sd, segs=6, rings=3, mat=mb, top_mat=mt, bump=0.12)

    # Two glistening pale peach-amber highlight pulp dollops on the crown.
    _organic_lump(m, (0.024, 0.018, 0.104), (0.025, 0.022, 0.018),
                  seed=408, segs=4, rings=2, mat=pulp_amber, top_mat=pulp_pale, bump=0.08)
    _organic_lump(m, (-0.022, -0.014, 0.098), (0.023, 0.020, 0.016),
                  seed=409, segs=4, rings=2, mat=pulp_orange, top_mat=pulp_pale, bump=0.08)
    crumb = m.mat("crumb", "#f8d880", metallic=0.0, roughness=0.40, kind="organic")
    _bumps(m, (0.0, 0.0, 0.058), (0.092, 0.088, 0.080), (crumb, pulp_pale, pulp_amber), 34, 0.017, 0.006, seed=3, low=-0.3, hug=True)

    return m


# ---------------------------------------------------------------------------
# 4. yumako-seed
# ---------------------------------------------------------------------------

def _yumako_seed_one(m, center, yaw, sx, sy, sz, seed_red, seed_hi, seed_rib, seed_base):
    """Single lying ribbed crimson-red oval seed along local X."""
    xf = m.xf(origin=center, rot=(0.0, 0.0, yaw))
    segs = 6
    # Cross-section angles around X (CCW from +Y toward +Z), slightly flat on bottom.
    angs = [tau * s / segs for s in range(segs)]
    cs_yz = [(cos(a), sin(a) * (0.72 if sin(a) < 0.0 else 1.05)) for a in angs]

    # 5 interior rings with rounded oval ends and two crisp transverse maroon grooves.
    stations = (
        (-0.80, 0.56),
        (-0.36, 0.85),  # rear transverse groove
        (0.00, 1.02),   # plump middle crest
        (0.36, 0.85),   # front transverse groove
        (0.80, 0.56),
    )
    rings = []
    for x_n, r_n in stations:
        rings.append([(x_n * sx, cy * sy * r_n, cz * sz * r_n) for cy, cz in cs_yz])

    def band_mats(main_mat):
        # Bottom 2 faces use darker base tone; upper faces use ridge/groove mat.
        return [seed_base if s in (3, 4) else main_mat for s in range(segs)]

    ring_mats = (
        band_mats(seed_rib),
        band_mats(seed_hi),
        band_mats(seed_hi),
        band_mats(seed_rib),
    )
    _loft_x(
        xf,
        rings,
        ring_mats,
        p_lo=(-0.95 * sx, 0.0, 0.0),
        p_hi=(0.95 * sx, 0.0, 0.0),
        lo_mat=band_mats(seed_red),
        hi_mat=band_mats(seed_red),
        segs=segs,
        uv_rows=(0.14, 0.36, 0.50, 0.64, 0.86),
        smooth=True,
    )


def yumako_seed():
    """Cluster of 5 small lying ribbed crimson-red oval seeds."""
    m = ItemModel("yumako-seed")
    seed_red = m.mat("seed_red", "#b82e2a", metallic=0.0, roughness=0.52, kind="organic")
    seed_hi = m.mat("seed_hi", "#d64e44", metallic=0.0, roughness=0.46, kind="organic")
    seed_rib = m.mat("seed_rib", "#781c1a", metallic=0.0, roughness=0.60, kind="organic")
    seed_base = m.mat("seed_base", "#8a221e", metallic=0.0, roughness=0.58, kind="organic")

    layout = (
        ((-0.072, 0.044, 0.017), 0.72, 0.040, 0.024, 0.021),
        ((0.028, 0.068, 0.016), -0.35, 0.038, 0.023, 0.020),
        ((-0.012, -0.004, 0.018), 1.15, 0.041, 0.025, 0.022),
        ((0.080, 0.002, 0.017), 0.28, 0.039, 0.023, 0.021),
        ((-0.066, -0.064, 0.016), -0.62, 0.038, 0.023, 0.020),
    )
    for pos, yaw, sx, sy, sz in layout:
        _yumako_seed_one(m, pos, yaw, sx, sy, sz, seed_red, seed_hi, seed_rib, seed_base)

    return m


# ---------------------------------------------------------------------------
# 5. jellynut
# ---------------------------------------------------------------------------

def jellynut():
    """Tilted oval pod covered in rows of plump pink-lavender knobs."""
    m = ItemModel("jellynut")
    core = m.mat("core", "#8a3c8c", metallic=0.0, roughness=0.42, kind="organic")
    knob = m.mat("knob", "#cc74c4", metallic=0.0, roughness=0.32, kind="organic")
    hi = m.mat("knob_hi", "#ecb4e4", metallic=0.0, roughness=0.28, kind="organic")
    mid = m.mat("knob_mid", "#b05cb4", metallic=0.0, roughness=0.34, kind="organic")
    rot = (0.0, 1.05, 0.45)
    m.xf(origin=(0.0, 0.0, 0.086), rot=rot).sphere(core, (0.0, 0.0, 0.0), 0.076, 0.076, 0.112, segs=9, rings=6)
    _bumps(m, (0.0, 0.0, 0.086), (0.076, 0.076, 0.112), (knob, hi, knob, mid), 52, 0.030, 0.012, rot=rot, low=-0.9)
    return m


# ---------------------------------------------------------------------------
# 6. jelly
# ---------------------------------------------------------------------------

def _rounded_square_loop(half_w, r_corner):
    """12-vertex rounded-square CCW loop in XY (3 verts per corner)."""
    c = half_w - r_corner
    pts = []
    corners = (
        (c, c, 0.0),
        (-c, c, 0.5 * pi),
        (-c, -c, pi),
        (c, -c, 1.5 * pi),
    )
    for cx, cy, a0 in corners:
        for i in range(3):
            a = a0 + (0.5 * pi) * (i / 2.0)
            pts.append((cx + r_corner * cos(a), cy + r_corner * sin(a)))
    return pts


def jelly():
    """Crisp glowing lime-emerald translucent-feeling cube (~0.18 x 0.18 x 0.16)."""
    m = ItemModel("jelly")
    glow = (0.02, 0.07, 0.02)
    jelly_body = m.mat("jelly_body", "#1e9040", metallic=0.0, roughness=0.14, kind="glass", glow=glow)
    jelly_hi = m.mat("jelly_hi", "#a4cc30", metallic=0.0, roughness=0.14, kind="glass", glow=glow)

    xf = m.xf(origin=(0.0, 0.0, 0.0), rot=(0.0, 0.0, 0.22))

    # Crisp chamfered rounded-edge cube profile (0.18 x 0.18 x 0.16).
    layers = (
        (0.000, 0.078, 0.016, jelly_body),
        (0.014, 0.090, 0.020, jelly_body),
        (0.056, 0.091, 0.020, jelly_body),
        (0.114, 0.090, 0.020, jelly_body),
        (0.146, 0.088, 0.020, jelly_body),
        (0.160, 0.076, 0.016, jelly_hi),
    )
    n_pts = 12
    loops = []
    nrms = []
    for k, (z, hw, rc, _mat) in enumerate(layers):
        pts2d = _rounded_square_loop(hw, rc)
        ring = [(x, y, z) for x, y in pts2d]
        nz = -0.45 if k == 0 else (0.45 if k == len(layers) - 1 else (0.12 if k == 4 else 0.0))
        nrow = [unit((x, y, nz * hw)) for x, y in pts2d]
        loops.append(ring)
        nrms.append(nrow)

    # Side walls + soft upper/lower chamfer bands.
    for k in range(len(layers) - 1):
        r0, r1 = loops[k], loops[k + 1]
        n0, n1 = nrms[k], nrms[k + 1]
        band = k in (0, len(layers) - 2)
        v0 = layers[k][0] / 0.160
        v1 = layers[k + 1][0] / 0.160
        for i in range(n_pts):
            j = (i + 1) % n_pts
            u0, u1 = i / n_pts, (i + 1) / n_pts
            fm = jelly_hi if band or i % 3 != 2 else jelly_body  # bright rims and corner edges
            xf.face(fm, [r0[i], r0[j], r1[j], r1[i]],
                    uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)),
                    normals=[n0[i], n0[j], n1[j], n1[i]])

    # Slightly crowned translucent-feeling inner top panel catching lime glow.
    top_inner = [(x, y, 0.162) for x, y in _rounded_square_loop(0.050, 0.012)]
    top_edge = loops[-1]
    n_up = (0.0, 0.0, 1.0)
    for i in range(n_pts):
        j = (i + 1) % n_pts
        xf.face(jelly_hi, [top_edge[i], top_edge[j], top_inner[j], top_inner[i]],
                uv=((i / n_pts, 0.85), ((i + 1) / n_pts, 0.85), ((i + 1) / n_pts, 0.96), (i / n_pts, 0.96)),
                normals=[nrms[-1][i], nrms[-1][j], n_up, n_up])

    top_center = (0.0, 0.0, 0.163)
    for i in range(n_pts):
        j = (i + 1) % n_pts
        xf.face(jelly_body, [top_inner[i], top_inner[j], top_center],
                uv=((0.3, 0.7), (0.7, 0.7), (0.5, 0.9)),
                normals=[n_up, n_up, n_up])

    # Flat grounded bottom cap.
    bot_n = (0.0, 0.0, -1.0)
    xf.face(jelly_body, loops[0][::-1], normals=[bot_n] * n_pts)
    return m


# ---------------------------------------------------------------------------
# 7. jellynut-seed
# ---------------------------------------------------------------------------

def _jellynut_seed_one(m, center, yaw, sx, sy, sz, cream, cream_shade, seam):
    """Single lying pale cream-white oval split seed with dark purple-brown seam."""
    xf = m.xf(origin=center, rot=(0.0, 0.0, yaw))
    # 9-vertex cross-section CCW from +X view: narrow recessed seam slot on top (2-3-4).
    section_yz = (
        (1.00, 0.00),    # 0: right cheek
        (0.72, 0.72),    # 1: right shoulder
        (0.18, 0.98),    # 2: right seam lip
        (0.00, 0.68),    # 3: recessed seam center
        (-0.18, 0.98),   # 4: left seam lip
        (-0.72, 0.72),   # 5: left shoulder
        (-1.00, 0.00),   # 6: left cheek
        (-0.62, -0.78),  # 7: left flat belly
        (0.62, -0.78),   # 8: right flat belly
    )
    segs = len(section_yz)
    stations = (
        (-0.74, 0.58),
        (0.00, 1.00),
        (0.74, 0.58),
    )
    rings = []
    for x_n, r_n in stations:
        rings.append([(x_n * sx, cy * sy * r_n, cz * sz * r_n) for cy, cz in section_yz])

    quad_mats = [
        cream,        # 0->1
        cream,        # 1->2
        seam,         # 2->3 seam right wall
        seam,         # 3->4 seam left wall
        cream,        # 4->5
        cream,        # 5->6
        cream_shade,  # 6->7
        cream_shade,  # 7->8
        cream_shade,  # 8->0
    ]
    _loft_x(
        xf,
        rings,
        [quad_mats, quad_mats],
        p_lo=(-0.92 * sx, 0.0, 0.0),
        p_hi=(0.92 * sx, 0.0, 0.0),
        lo_mat=quad_mats,
        hi_mat=quad_mats,
        segs=segs,
        uv_rows=(0.18, 0.50, 0.82),
        smooth=True,
    )


def jellynut_seed():
    """Cluster of 5 small pale cream-white oval split seeds with dark seam stripe."""
    m = ItemModel("jellynut-seed")
    cream = m.mat("cream", "#cfc8be", metallic=0.0, roughness=0.62, kind="organic")
    cream_shade = m.mat("cream_shade", "#b2a89c", metallic=0.0, roughness=0.68, kind="organic")
    seam = m.mat("seam", "#683848", metallic=0.0, roughness=0.58, kind="organic")

    layout = (
        ((-0.070, 0.050, 0.020), 0.45, 0.036, 0.029, 0.026),
        ((0.036, 0.068, 0.019), -0.58, 0.035, 0.028, 0.025),
        ((-0.008, -0.004, 0.021), 1.05, 0.038, 0.030, 0.027),
        ((0.078, -0.010, 0.020), 0.18, 0.036, 0.029, 0.026),
        ((-0.060, -0.066, 0.019), -0.35, 0.035, 0.028, 0.025),
    )
    for pos, yaw, sx, sy, sz in layout:
        _jellynut_seed_one(m, pos, yaw, sx, sy, sz, cream, cream_shade, seam)

    return m


# ---------------------------------------------------------------------------
# 8. tree-seed
# ---------------------------------------------------------------------------

def _acorn_one(m, center, rot, scale, nut, nut_hi, cap, stem):
    """Single tilted golden-brown acorn (6-sided smooth nut + dark cap + stem nub)."""
    xf = m.xf(origin=center, rot=rot)
    n = 6
    dirs = [(cos(tau * i / n), sin(tau * i / n)) for i in range(n)]

    # Plump rounded nut profile from softly pointed tip to neck under overhanging cap.
    tip = (0.0, 0.0, -0.036 * scale)
    r_nut_lo = [(0.020 * scale * dx, 0.020 * scale * dy, -0.020 * scale) for dx, dy in dirs]
    r_nut_mid = [(0.027 * scale * dx, 0.027 * scale * dy, -0.001 * scale) for dx, dy in dirs]
    r_nut_hi = [(0.024 * scale * dx, 0.024 * scale * dy, 0.013 * scale) for dx, dy in dirs]

    n_tip = (0.0, 0.0, -1.0)
    n_lo = [unit((dx, dy, -0.58)) for dx, dy in dirs]
    n_mid = [unit((dx, dy, 0.02)) for dx, dy in dirs]
    n_hi = [unit((dx, dy, 0.25)) for dx, dy in dirs]

    for i in range(n):
        j = (i + 1) % n
        u0, u1 = i / n, (i + 1) / n
        xf.face(nut, [r_nut_lo[j], r_nut_lo[i], tip],
                uv=((u1, 0.22), (u0, 0.22), (0.5, 0.0)),
                normals=[n_lo[j], n_lo[i], n_tip])
        xf.face(nut, [r_nut_lo[i], r_nut_lo[j], r_nut_mid[j], r_nut_mid[i]],
                uv=((u0, 0.22), (u1, 0.22), (u1, 0.56), (u0, 0.56)),
                normals=[n_lo[i], n_lo[j], n_mid[j], n_mid[i]])
        xf.face(nut_hi, [r_nut_mid[i], r_nut_mid[j], r_nut_hi[j], r_nut_hi[i]],
                uv=((u0, 0.56), (u1, 0.56), (u1, 0.80), (u0, 0.80)),
                normals=[n_mid[i], n_mid[j], n_hi[j], n_hi[i]])

    # Overhanging textured dark brown acorn cap (brim step + rounded dome + flat-ish crown).
    r_cap_out = [(0.030 * scale * dx, 0.030 * scale * dy, 0.013 * scale) for dx, dy in dirs]
    r_cap_top = [(0.020 * scale * dx, 0.020 * scale * dy, 0.028 * scale) for dx, dy in dirs]
    cap_apex = (0.0, 0.0, 0.033 * scale)

    for i in range(n):
        j = (i + 1) % n
        u0, u1 = i / n, (i + 1) / n
        xf.face(cap, [r_nut_hi[i], r_nut_hi[j], r_cap_out[j], r_cap_out[i]],
                uv=((u0, 0.0), (u1, 0.0), (u1, 0.16), (u0, 0.16)))
        xf.face(cap, [r_cap_out[i], r_cap_out[j], r_cap_top[j], r_cap_top[i]],
                uv=((u0, 0.16), (u1, 0.16), (u1, 0.72), (u0, 0.72)))
        xf.face(cap, [r_cap_top[i], r_cap_top[j], cap_apex],
                uv=((u0, 0.72), (u1, 0.72), (0.5, 1.0)))

    # Tiny dark curved stem nub sprouting from the cap crown (4 tris).
    _spore_tuft(xf, (0.0, 0.0, 0.031 * scale), (0.28, 0.10, 1.0), 0.018 * scale, 0.006 * scale, stem)


def tree_seed():
    """Cluster of 5 small tilted golden-brown acorns with darker textured caps."""
    m = ItemModel("tree-seed")
    nut = m.mat("nut", "#b88834", metallic=0.0, roughness=0.38, kind="organic")
    nut_hi = m.mat("nut_hi", "#d6a44c", metallic=0.0, roughness=0.32, kind="organic")
    cap = m.mat("cap", "#644024", metallic=0.0, roughness=0.84, kind="wood")
    stem = m.mat("stem", "#422814", metallic=0.0, roughness=0.88, kind="wood")

    layout = (
        ((-0.072, 0.044, 0.028), (radians(58), radians(16), radians(-35)), 1.00),
        ((0.034, 0.068, 0.029), (radians(-52), radians(22), radians(28)), 0.96),
        ((-0.010, -0.006, 0.030), (radians(48), radians(-26), radians(142)), 1.04),
        ((0.078, -0.012, 0.028), (radians(62), radians(12), radians(-115)), 0.98),
        ((-0.064, -0.064, 0.028), (radians(-56), radians(-18), radians(-148)), 0.96),
    )
    for pos, rot, sc in layout:
        _acorn_one(m, pos, rot, sc, nut, nut_hi, cap, stem)

    return m


# ---------------------------------------------------------------------------
# Registry & CLI export
# ---------------------------------------------------------------------------

BUILDERS = {
    "spoilage": spoilage,
    "yumako": yumako,
    "yumako-mash": yumako_mash,
    "yumako-seed": yumako_seed,
    "jellynut": jellynut,
    "jelly": jelly,
    "jellynut-seed": jellynut_seed,
    "tree-seed": tree_seed,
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
