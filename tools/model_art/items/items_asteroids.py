"""Wave 2 Foundry 3D PBR builders for the 4 Space Age asteroid chunk items.

Exports:
  - carbonic-asteroid-chunk
  - metallic-asteroid-chunk
  - oxide-asteroid-chunk
  - promethium-asteroid-chunk
"""
from __future__ import annotations

import math
from math import cos, pi, sin, tau
from pathlib import Path
import random
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, O, Z, add, cross, dot, mul, rotate, sub, unit  # noqa: E402

REPO_ROOT = HERE.parents[2]
OUT_DIR = REPO_ROOT / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Faceted geometry helpers (flat-shaded crisp triangulation)
# ---------------------------------------------------------------------------

def _emit_tri(m: ItemModel, mat: str, p0, p1, p2, ref_center, uv=None) -> None:
    """Emit a single flat-shaded triangle oriented outward from `ref_center`."""
    c = (
        (p0[0] + p1[0] + p2[0]) / 3.0,
        (p0[1] + p1[1] + p2[1]) / 3.0,
        (p0[2] + p1[2] + p2[2]) / 3.0,
    )
    n = cross(sub(p1, p0), sub(p2, p0))
    if dot(n, sub(c, ref_center)) < 0.0:
        p1, p2 = p2, p1
    if uv is None:
        uv = ((0.18, 0.22), (0.84, 0.26), (0.50, 0.86))
    m.face(mat, [p0, p1, p2], uv=uv)


def _tri_info(p0, p1, p2, ref_center):
    """Return (centroid, outward_unit_normal) for a triangle."""
    c = (
        (p0[0] + p1[0] + p2[0]) / 3.0,
        (p0[1] + p1[1] + p2[1]) / 3.0,
        (p0[2] + p1[2] + p2[2]) / 3.0,
    )
    n = cross(sub(p1, p0), sub(p2, p0))
    if dot(n, sub(c, ref_center)) < 0.0:
        n = mul(n, -1.0)
    return c, unit(n)


def _faceted_lump(
    m: ItemModel,
    center,
    radii,
    seed: int,
    segs: int,
    rings: int,
    mat_fn,
    rot=O,
    flat_bottom: float = 0.0,
    rough_amp: float = 0.24,
    angularity: float = 0.0,
) -> None:
    """Staggered-ring triangulated faceted asteroid/nodule polyhedron."""
    rng = random.Random(seed)
    rx, ry, rz = radii
    p1 = rng.uniform(0.0, tau)
    p2 = rng.uniform(0.0, tau)
    p3 = rng.uniform(0.0, tau)
    half_step = 0.5 * tau / segs

    def xform(pt):
        return add(center, rotate(pt, rot))

    rows = []
    for ir in range(rings):
        t = (ir + 0.5) / rings
        phi = -0.44 * pi + 0.88 * pi * t
        stagger = half_step if (ir % 2 == 1) else 0.0
        row = []
        for s in range(segs):
            ang = tau * s / segs + stagger + rng.uniform(-0.18, 0.18) * (tau / segs)
            wave = (
                rough_amp * 0.55 * sin(2.0 * ang + p1 + t * 2.1)
                + rough_amp * 0.35 * cos(3.0 * ang - p2 + t * 3.0)
                + rough_amp * 0.25 * sin(5.0 * ang + p3 - t * 2.5)
            )
            if angularity > 0.0:
                wave += angularity * (1.0 if ((s + ir) % 2 == 0) else -0.75) * 0.18
            scale = 0.88 + wave + rng.uniform(-rough_amp * 0.32, rough_amp * 0.32)
            cr = cos(phi) * scale
            sz = sin(phi) * (1.0 + rng.uniform(-rough_amp * 0.36, rough_amp * 0.36))
            if flat_bottom > 0.0 and sz < -flat_bottom:
                sz = -flat_bottom
            local_p = (cr * rx * cos(ang), cr * ry * sin(ang), sz * rz)
            row.append((xform(local_p), local_p))
        rows.append(row)

    top_local = (
        rng.uniform(-0.14, 0.14) * rx,
        rng.uniform(-0.14, 0.14) * ry,
        rz * rng.uniform(0.84, 1.08),
    )
    bot_z = -flat_bottom * 1.03 if flat_bottom > 0.0 else -rng.uniform(0.82, 1.04)
    bot_local = (
        rng.uniform(-0.10, 0.10) * rx,
        rng.uniform(-0.10, 0.10) * ry,
        rz * bot_z,
    )
    p_top = xform(top_local)
    p_bot = xform(bot_local)

    def emit(pa, pb, pc, la, lb, lc):
        c_w, n_w = _tri_info(pa, pb, pc, center)
        c_l = (
            (la[0] + lb[0] + lc[0]) / 3.0,
            (la[1] + lb[1] + lc[1]) / 3.0,
            (la[2] + lb[2] + lc[2]) / 3.0,
        )
        n_l = _tri_info(la, lb, lc, O)[1]
        mat = mat_fn(c_w, n_w, c_l, n_l)
        uv = (
            (rng.uniform(0.08, 0.34), rng.uniform(0.08, 0.34)),
            (rng.uniform(0.66, 0.92), rng.uniform(0.10, 0.38)),
            (rng.uniform(0.32, 0.68), rng.uniform(0.66, 0.94)),
        )
        _emit_tri(m, mat, pa, pb, pc, center, uv=uv)

    for ir in range(rings - 1):
        r0, r1 = rows[ir], rows[ir + 1]
        for s in range(segs):
            s2 = (s + 1) % segs
            p00, l00 = r0[s]
            p01, l01 = r0[s2]
            p10, l10 = r1[s]
            p11, l11 = r1[s2]
            if ir % 2 == 0:
                emit(p00, p01, p10, l00, l01, l10)
                emit(p01, p11, p10, l01, l11, l10)
            else:
                emit(p00, p01, p11, l00, l01, l11)
                emit(p00, p11, p10, l00, l11, l10)

    top_row = rows[-1]
    bot_row = rows[0]
    for s in range(segs):
        s2 = (s + 1) % segs
        emit(top_row[s][0], top_row[s2][0], p_top, top_row[s][1], top_row[s2][1], top_local)
        emit(bot_row[s2][0], bot_row[s][0], p_bot, bot_row[s2][1], bot_row[s][1], bot_local)


def _crystal_shard(
    m: ItemModel,
    origin,
    rot,
    length_y: float,
    rx: float,
    rz: float,
    sides: int,
    ring_fracs,
    ring_scales,
    tip_neg: float,
    tip_pos: float,
    seed: int,
    mat_fn,
    skew_neg=(0.0, 0.0),
    skew_pos=(0.0, 0.0),
    twist: float = 0.0,
) -> None:
    """Elongated double-terminated faceted crystal prism aligned along local +Y."""
    rng = random.Random(seed)
    hy = length_y * 0.5
    phase = rng.uniform(0.0, tau)
    rad_j = [rng.uniform(0.84, 1.18) for _ in range(sides)]

    def xform(pt):
        return add(origin, rotate(pt, rot))

    rows = []
    for ir, (frac, sc) in enumerate(zip(ring_fracs, ring_scales)):
        yy = (frac * 2.0 - 1.0) * hy
        stagger = (0.5 * tau / sides if (ir % 2 == 1) else 0.0) + twist * (frac - 0.5)
        sx_sc, sz_sc = sc if isinstance(sc, tuple) else (sc, sc)
        row = []
        for s in range(sides):
            ang = phase + stagger + tau * s / sides + rng.uniform(-0.08, 0.08)
            rj = rad_j[s] * rng.uniform(0.92, 1.08)
            lp = (
                cos(ang) * rx * sx_sc * rj,
                yy + rng.uniform(-0.04, 0.04) * hy,
                sin(ang) * rz * sz_sc * rj,
            )
            row.append((xform(lp), lp))
        rows.append(row)

    neg_local = (skew_neg[0] * rx, -(hy + tip_neg), skew_neg[1] * rz)
    pos_local = (skew_pos[0] * rx, +(hy + tip_pos), skew_pos[1] * rz)
    p_neg = xform(neg_local)
    p_pos = xform(pos_local)

    def emit(pa, pb, pc, la, lb, lc, is_tip=False):
        c_w, n_w = _tri_info(pa, pb, pc, origin)
        c_l = (
            (la[0] + lb[0] + lc[0]) / 3.0,
            (la[1] + lb[1] + lc[1]) / 3.0,
            (la[2] + lb[2] + lc[2]) / 3.0,
        )
        n_l = _tri_info(la, lb, lc, O)[1]
        mat = mat_fn(c_w, n_w, c_l, n_l, is_tip)
        uv = (
            (rng.uniform(0.08, 0.30), rng.uniform(0.08, 0.30)),
            (rng.uniform(0.70, 0.92), rng.uniform(0.10, 0.36)),
            (rng.uniform(0.32, 0.68), rng.uniform(0.68, 0.92)),
        )
        _emit_tri(m, mat, pa, pb, pc, origin, uv=uv)

    for ir in range(len(rows) - 1):
        r0, r1 = rows[ir], rows[ir + 1]
        for s in range(sides):
            s2 = (s + 1) % sides
            p00, l00 = r0[s]
            p01, l01 = r0[s2]
            p10, l10 = r1[s]
            p11, l11 = r1[s2]
            if ir % 2 == 0:
                emit(p00, p01, p10, l00, l01, l10, is_tip=False)
                emit(p01, p11, p10, l01, l11, l10, is_tip=False)
            else:
                emit(p00, p01, p11, l00, l01, l11, is_tip=False)
                emit(p00, p11, p10, l00, l11, l10, is_tip=False)

    r_neg = rows[0]
    r_pos = rows[-1]
    for s in range(sides):
        s2 = (s + 1) % sides
        emit(r_neg[s2][0], r_neg[s][0], p_neg, r_neg[s2][1], r_neg[s][1], neg_local, is_tip=True)
        emit(r_pos[s][0], r_pos[s2][0], p_pos, r_pos[s][1], r_pos[s2][1], pos_local, is_tip=True)


def _bevel_slab(
    m: ItemModel,
    center,
    size,
    rot,
    seed: int,
    mat_fn,
    bevel: float = 0.24,
    jitter: float = 0.14,
) -> None:
    """Crisp angular cleaved crystal block with chamfered top & bottom bevels (28 tris)."""
    rng = random.Random(seed)
    hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
    bx = hx * bevel
    by = hy * bevel
    bz = hz * bevel

    def j(v, amt):
        return v * (1.0 + rng.uniform(-amt, amt))

    def ring(rx, ry, z_val, z_jit):
        pts = [
            (-j(rx, jitter), -j(ry, jitter), z_val + rng.uniform(-z_jit, z_jit)),
            (+j(rx, jitter), -j(ry, jitter), z_val + rng.uniform(-z_jit, z_jit)),
            (+j(rx, jitter), +j(ry, jitter), z_val + rng.uniform(-z_jit, z_jit)),
            (-j(rx, jitter), +j(ry, jitter), z_val + rng.uniform(-z_jit, z_jit)),
        ]
        return [(add(center, rotate(p, rot)), p) for p in pts]

    bot_cap = ring(hx - bx * 1.15, hy - by * 1.15, -hz, bz * 0.25)
    bot_mid = ring(hx, hy, -hz + bz, bz * 0.22)
    top_mid = ring(hx, hy, +hz - bz, bz * 0.22)
    top_cap = ring(hx - bx, hy - by, +hz, bz * 0.30)

    def emit(pa, pb, pc, la, lb, lc, kind_tag):
        c_w, n_w = _tri_info(pa, pb, pc, center)
        c_l = (
            (la[0] + lb[0] + lc[0]) / 3.0,
            (la[1] + lb[1] + lc[1]) / 3.0,
            (la[2] + lb[2] + lc[2]) / 3.0,
        )
        n_l = _tri_info(la, lb, lc, O)[1]
        mat = mat_fn(c_w, n_w, c_l, n_l, kind_tag)
        uv = ((0.12, 0.14), (0.88, 0.18), (0.50, 0.88))
        _emit_tri(m, mat, pa, pb, pc, center, uv=uv)

    def emit_band(r0, r1, tag):
        for i in range(4):
            k = (i + 1) % 4
            emit(r0[i][0], r0[k][0], r1[k][0], r0[i][1], r0[k][1], r1[k][1], tag)
            emit(r0[i][0], r1[k][0], r1[i][0], r0[i][1], r1[k][1], r1[i][1], tag)

    emit_band(bot_cap, bot_mid, "bevel_bot")
    emit_band(bot_mid, top_mid, "side")
    emit_band(top_mid, top_cap, "bevel_top")

    # Top and bottom caps
    emit(top_cap[0][0], top_cap[1][0], top_cap[2][0], top_cap[0][1], top_cap[1][1], top_cap[2][1], "top")
    emit(top_cap[0][0], top_cap[2][0], top_cap[3][0], top_cap[0][1], top_cap[2][1], top_cap[3][1], "top")
    emit(bot_cap[0][0], bot_cap[2][0], bot_cap[1][0], bot_cap[0][1], bot_cap[2][1], bot_cap[1][1], "bot")
    emit(bot_cap[0][0], bot_cap[3][0], bot_cap[2][0], bot_cap[0][1], bot_cap[3][1], bot_cap[2][1], "bot")


# ---------------------------------------------------------------------------
# 1. carbonic-asteroid-chunk
# ---------------------------------------------------------------------------

def build_carbonic_asteroid_chunk() -> ItemModel:
    m = ItemModel("carbonic-asteroid-chunk")
    char_deep = m.mat("char_deep", "#222020", metallic=0.0, roughness=0.93, kind="rock")
    char_core = m.mat("char_core", "#363434", metallic=0.0, roughness=0.89, kind="rock")
    char_mid = m.mat("char_mid", "#4b4846", metallic=0.0, roughness=0.87, kind="rock")
    char_hi = m.mat("char_hi", "#625e58", metallic=0.0, roughness=0.84, kind="rock")
    sulf_dark = m.mat("sulf_dark", "#786e28", metallic=0.0, roughness=0.90, kind="rock")
    sulf_mid = m.mat("sulf_mid", "#9e9234", metallic=0.0, roughness=0.88, kind="rock")
    sulf_hi = m.mat("sulf_hi", "#c2b64e", metallic=0.0, roughness=0.85, kind="rock")

    def core_mat(_cw, nw, cl, _nl):
        # Rim/perimeter sulfur crust patches hugging the dark charcoal boulder.
        radial = math.hypot(cl[0] / 0.102, cl[1] / 0.095)
        patch = sin(cl[0] * 34.0 + 0.6) * cos(cl[1] * 30.0 - 0.5) + 0.45 * sin(cl[2] * 38.0)
        if radial > 0.66 and patch > 0.18 and nw[2] > -0.35:
            return sulf_hi if nw[2] > 0.42 else sulf_mid
        if radial > 0.72 and patch > -0.10 and nw[2] > -0.25:
            return sulf_dark
        if nw[2] < -0.25:
            return char_deep
        if nw[2] > 0.55 and patch > -0.15:
            return char_hi
        if nw[2] > 0.15:
            return char_mid
        return char_core

    def sulf_mat(_cw, nw, _cl, _nl):
        if nw[2] > 0.48:
            return sulf_hi
        if nw[2] < -0.20:
            return sulf_dark
        return sulf_mid

    def char_bump_mat(_cw, nw, _cl, _nl):
        if nw[2] < -0.20:
            return char_deep
        if nw[2] > 0.52:
            return char_hi
        return char_core if nw[2] < 0.2 else char_mid

    # Main craggy dark charcoal-black space rock (80 tris).
    _faceted_lump(
        m, (0.0, 0.0, 0.070), (0.106, 0.100, 0.078),
        seed=401, segs=10, rings=4, mat_fn=core_mat,
        flat_bottom=0.66, rough_amp=0.22, angularity=0.45,
    )

    # Chunky olive-yellow sulfur nodules tightly encrusted into the rim (6 * 24 = 144 tris).
    sulfur_nodules = [
        ((-0.068, +0.032, 0.066), (0.044, 0.040, 0.034), (0.20, -0.25, 0.40), 411),
        ((+0.020, +0.072, 0.080), (0.050, 0.038, 0.032), (-0.15, 0.20, -0.35), 412),
        ((+0.076, +0.016, 0.058), (0.040, 0.044, 0.030), (0.12, 0.30, 0.65), 413),
        ((+0.050, -0.064, 0.052), (0.044, 0.036, 0.030), (-0.28, -0.10, 0.90), 414),
        ((-0.048, -0.062, 0.052), (0.046, 0.038, 0.032), (0.24, 0.18, -0.50), 415),
        ((-0.024, +0.056, 0.104), (0.038, 0.030, 0.024), (0.10, -0.18, 0.22), 416),
    ]
    for pos, rad, rot, seed in sulfur_nodules:
        _faceted_lump(
            m, pos, rad, seed=seed, segs=6, rings=2,
            mat_fn=sulf_mat, rot=rot, rough_amp=0.22, angularity=0.40,
        )

    # Secondary charcoal crag ridges on the upper face for chunky silhouette (2 * 24 = 48 tris).
    _faceted_lump(
        m, (-0.008, -0.006, 0.112), (0.058, 0.052, 0.034),
        seed=421, segs=6, rings=2, mat_fn=char_bump_mat,
        rot=(0.18, -0.12, 0.45), rough_amp=0.22, angularity=0.45,
    )
    _faceted_lump(
        m, (0.044, -0.016, 0.094), (0.042, 0.038, 0.028),
        seed=422, segs=6, rings=2, mat_fn=char_bump_mat,
        rot=(-0.14, 0.22, -0.35), rough_amp=0.22, angularity=0.40,
    )
    return m


# ---------------------------------------------------------------------------
# 2. metallic-asteroid-chunk
# ---------------------------------------------------------------------------

def build_metallic_asteroid_chunk() -> ItemModel:
    m = ItemModel("metallic-asteroid-chunk")
    rust_deep = m.mat("rust_deep", "#522514", metallic=0.0, roughness=0.92, kind="rock")
    rust_core = m.mat("rust_core", "#8a4224", metallic=0.0, roughness=0.86, kind="rock")
    rust_warm = m.mat("rust_warm", "#b05a2e", metallic=0.0, roughness=0.82, kind="rock")
    iron_dark = m.mat("iron_dark", "#365674", metallic=0.88, roughness=0.45, kind="metal")
    iron_core = m.mat("iron_core", "#5682a8", metallic=0.86, roughness=0.40, kind="metal")
    iron_hi = m.mat("iron_hi", "#86b2d6", metallic=0.90, roughness=0.28, kind="metal")
    iron_slate = m.mat("iron_slate", "#667890", metallic=0.82, roughness=0.48, kind="metal")

    def boulder_mat(_cw, nw, cl, _nl):
        # Diagonal bands of exposed shiny blue-steel cutting through oxidized rust rock.
        vein1 = cl[0] * -1.0 + cl[1] * 0.55 + cl[2] * 0.40 + 0.028 * sin(cl[1] * 38.0 + cl[2] * 26.0)
        vein2 = abs((cl[0] - 0.02) * 0.72 + (cl[1] + 0.01) * 0.68 - 0.032)
        if vein1 > 0.042 or vein2 < 0.018:
            if nw[2] > 0.50:
                return iron_hi
            if nw[2] < -0.25:
                return iron_dark
            return iron_core
        if vein1 > 0.016 and nw[2] > -0.12:
            return iron_slate
        if nw[2] < -0.22:
            return rust_deep
        if nw[2] > 0.46:
            return rust_warm
        return rust_core

    def iron_rib_mat(_cw, nw, _cl, _nl, tag="side"):
        if tag in ("top", "bevel_top") or nw[2] > 0.52:
            return iron_hi
        if tag in ("bot", "bevel_bot") or nw[2] < -0.25:
            return iron_dark
        return iron_core if nw[0] < 0.35 else iron_slate

    def iron_lump_mat(_cw, nw, _cl, _nl):
        if nw[2] > 0.50:
            return iron_hi
        if nw[2] < -0.22:
            return iron_dark
        return iron_core

    def rust_lump_mat(_cw, nw, _cl, _nl):
        if nw[2] < -0.22:
            return rust_deep
        if nw[2] > 0.44:
            return rust_warm
        return rust_core

    # Heavy angular boulder core (80 tris).
    _faceted_lump(
        m, (0.0, 0.0, 0.076), (0.110, 0.102, 0.084),
        seed=501, segs=10, rings=4, mat_fn=boulder_mat,
        rot=(0.06, -0.08, 0.15), flat_bottom=0.64,
        rough_amp=0.18, angularity=0.45,
    )

    # Exposed shiny blue-steel metallic slabs / ribs embedded into the boulder (2 * 28 = 56 tris).
    _bevel_slab(
        m, (-0.048, +0.018, 0.088), (0.078, 0.114, 0.056),
        rot=(0.18, 0.28, -0.36), seed=511, mat_fn=iron_rib_mat,
        bevel=0.28, jitter=0.10,
    )
    _bevel_slab(
        m, (-0.006, +0.044, 0.116), (0.086, 0.064, 0.044),
        rot=(-0.18, 0.16, 0.32), seed=512, mat_fn=iron_rib_mat,
        bevel=0.30, jitter=0.10,
    )

    # Secondary blue-steel iron nodules flanking the front/bottom-left rim (2 * 24 = 48 tris).
    _faceted_lump(
        m, (-0.062, -0.046, 0.058), (0.048, 0.044, 0.038),
        seed=513, segs=6, rings=2, mat_fn=iron_lump_mat,
        rot=(0.12, -0.20, 0.40), rough_amp=0.18, angularity=0.45,
    )
    _faceted_lump(
        m, (+0.024, -0.018, 0.120), (0.046, 0.034, 0.028),
        seed=514, segs=6, rings=2, mat_fn=iron_lump_mat,
        rot=(-0.14, 0.22, -0.50), rough_amp=0.16, angularity=0.45,
    )

    # Angular oxidized rust-brown crag lobes on the right/rear (2 * 24 = 48 tris).
    _faceted_lump(
        m, (+0.066, -0.022, 0.066), (0.052, 0.048, 0.042),
        seed=521, segs=6, rings=2, mat_fn=rust_lump_mat,
        rot=(-0.12, 0.20, 0.24), rough_amp=0.20, angularity=0.42,
    )
    _faceted_lump(
        m, (+0.048, +0.052, 0.072), (0.046, 0.044, 0.038),
        seed=522, segs=6, rings=2, mat_fn=rust_lump_mat,
        rot=(0.18, -0.12, -0.28), rough_amp=0.20, angularity=0.40,
    )

    # Small gleaming steel rib nugget on lower-right face (20 tris).
    _faceted_lump(
        m, (+0.030, -0.072, 0.054), (0.034, 0.028, 0.028),
        seed=523, segs=5, rings=2, mat_fn=iron_lump_mat,
        rot=(0.24, 0.10, -0.22), rough_amp=0.16, angularity=0.45,
    )
    return m


# ---------------------------------------------------------------------------
# 3. oxide-asteroid-chunk
# ---------------------------------------------------------------------------

def build_oxide_asteroid_chunk() -> ItemModel:
    m = ItemModel("oxide-asteroid-chunk")
    ice_deep = m.mat("ice_deep", "#386a78", metallic=0.0, roughness=0.28, kind="crystal")
    ice_core = m.mat("ice_core", "#5490a0", metallic=0.0, roughness=0.24, kind="crystal")
    ice_mid = m.mat("ice_mid", "#7cb2be", metallic=0.0, roughness=0.22, kind="crystal")
    ice_ridge = m.mat("ice_ridge", "#98cad4", metallic=0.0, roughness=0.19, kind="crystal")
    ice_pale = m.mat("ice_pale", "#c8e4ea", metallic=0.0, roughness=0.17, kind="crystal")
    ice_tip = m.mat("ice_tip", "#e4f4f8", metallic=0.0, roughness=0.15, kind="crystal")

    def ice_mat(_cw, nw, cl, _nl, is_tip):
        if is_tip and nw[2] > 0.30:
            return ice_tip if cl[1] > 0.02 else ice_pale
        if nw[2] > 0.78:
            return ice_tip if cl[1] > 0.03 else ice_pale
        if nw[2] > 0.50:
            return ice_pale if nw[0] < 0.05 else ice_ridge
        if nw[2] > 0.12:
            return ice_ridge if nw[1] > 0.0 else ice_mid
        if nw[2] > -0.28:
            return ice_core
        return ice_deep

    # Primary elongated jagged pale cyan-ice crystal shard angled diagonally (64 tris).
    _crystal_shard(
        m,
        origin=(0.0, 0.0, 0.064),
        rot=(0.14, 0.08, 0.68),
        length_y=0.215,
        rx=0.054,
        rz=0.048,
        sides=8,
        ring_fracs=(0.0, 0.34, 0.68, 1.0),
        ring_scales=((0.82, 0.78), (1.06, 0.98), (0.96, 0.90), (0.72, 0.68)),
        tip_neg=0.046,
        tip_pos=0.056,
        seed=601,
        mat_fn=ice_mat,
        skew_neg=(0.18, -0.14),
        skew_pos=(-0.22, 0.22),
        twist=0.14,
    )

    # Stepped upper-left ice ridge shard hugging the primary crystal (36 tris).
    _crystal_shard(
        m,
        origin=(-0.032, 0.026, 0.086),
        rot=(0.22, -0.14, 0.74),
        length_y=0.126,
        rx=0.034,
        rz=0.028,
        sides=6,
        ring_fracs=(0.0, 0.48, 1.0),
        ring_scales=(0.84, 1.06, 0.74),
        tip_neg=0.028,
        tip_pos=0.036,
        seed=602,
        mat_fn=ice_mat,
        skew_pos=(-0.18, 0.22),
        twist=0.10,
    )

    # Lower-right buttress ice crystal (36 tris).
    _crystal_shard(
        m,
        origin=(0.034, -0.020, 0.048),
        rot=(0.08, 0.18, 0.56),
        length_y=0.128,
        rx=0.034,
        rz=0.026,
        sides=6,
        ring_fracs=(0.0, 0.44, 1.0),
        ring_scales=(0.80, 1.04, 0.72),
        tip_neg=0.030,
        tip_pos=0.028,
        seed=603,
        mat_fn=ice_mat,
        skew_neg=(0.20, -0.16),
        twist=-0.10,
    )

    # Sharp side spur hugging the middle waist (36 tris).
    _crystal_shard(
        m,
        origin=(-0.036, -0.016, 0.052),
        rot=(0.16, 0.12, 0.96),
        length_y=0.086,
        rx=0.024,
        rz=0.022,
        sides=6,
        ring_fracs=(0.0, 0.50, 1.0),
        ring_scales=(0.80, 1.02, 0.68),
        tip_neg=0.020,
        tip_pos=0.026,
        seed=604,
        mat_fn=ice_mat,
        skew_pos=(-0.14, 0.20),
    )

    # Small upper-rear crest splinter & front frost chip (2 * 20 = 40 tris).
    _crystal_shard(
        m,
        origin=(0.016, 0.058, 0.068),
        rot=(0.26, -0.08, 0.50),
        length_y=0.074,
        rx=0.022,
        rz=0.019,
        sides=5,
        ring_fracs=(0.0, 1.0),
        ring_scales=(0.92, 0.70),
        tip_neg=0.018,
        tip_pos=0.026,
        seed=605,
        mat_fn=ice_mat,
    )
    _crystal_shard(
        m,
        origin=(-0.008, -0.056, 0.042),
        rot=(-0.12, 0.18, 0.78),
        length_y=0.068,
        rx=0.022,
        rz=0.018,
        sides=5,
        ring_fracs=(0.0, 1.0),
        ring_scales=(0.88, 0.74),
        tip_neg=0.022,
        tip_pos=0.018,
        seed=606,
        mat_fn=ice_mat,
    )
    return m


# ---------------------------------------------------------------------------
# 4. promethium-asteroid-chunk
# ---------------------------------------------------------------------------

def build_promethium_asteroid_chunk() -> ItemModel:
    m = ItemModel("promethium-asteroid-chunk")
    pm_abyss = m.mat("pm_abyss", "#580c26", metallic=0.0, roughness=0.34, kind="crystal")
    pm_dark = m.mat("pm_dark", "#8a183c", metallic=0.0, roughness=0.28, kind="crystal")
    pm_core = m.mat("pm_core", "#c42856", metallic=0.0, roughness=0.24, kind="crystal")
    pm_mid = m.mat("pm_mid", "#d83e6c", metallic=0.0, roughness=0.21, kind="crystal")
    pm_edge = m.mat("pm_edge", "#e87092", metallic=0.0, roughness=0.18, kind="crystal")
    pm_glow = m.mat(
        "pm_glow", "#cc2c5c", metallic=0.0, roughness=0.22, kind="crystal",
        glow=(0.18, 0.02, 0.07),
    )

    def block_mat(_cw, nw, cl, _nl, tag):
        if tag == "bevel_top":
            return pm_edge if nw[2] > 0.35 else pm_mid
        if tag == "top":
            # Mix vivid glowing crystal heart with crisp darker crimson fracture planes.
            cleave = cl[0] * 14.0 - cl[1] * 11.0 + sin(cl[0] * 42.0) * 0.35
            if cleave > 0.42:
                return pm_edge
            if cleave > -0.18:
                return pm_glow
            return pm_core
        if tag in ("bot", "bevel_bot") or nw[2] < -0.35:
            return pm_abyss if nw[2] < -0.60 else pm_dark
        # Sharp alternating light/dark cleavage planes around sides.
        side_v = nw[0] * 0.72 + nw[1] * 0.55 + nw[2] * 0.42
        if side_v > 0.56:
            return pm_glow
        if side_v > 0.24:
            return pm_mid
        if side_v > -0.10:
            return pm_core
        if side_v > -0.45:
            return pm_dark
        return pm_abyss

    def spur_mat(_cw, nw, _cl, _nl, is_tip):
        if is_tip and nw[2] > 0.20:
            return pm_edge
        if nw[2] > 0.58:
            return pm_edge
        if nw[2] > 0.22:
            return pm_glow
        if nw[2] > -0.15:
            return pm_core
        if nw[2] > -0.45:
            return pm_dark
        return pm_abyss

    # Main sharp blocky cleaved crystalline chunk (28 tris).
    _bevel_slab(
        m, (0.0, 0.0, 0.076), (0.184, 0.168, 0.136),
        rot=(0.06, -0.05, 0.18), seed=701, mat_fn=block_mat,
        bevel=0.18, jitter=0.10,
    )

    # Bold stepped crystal cleavage plates hugging the main block (3 * 28 = 84 tris).
    slabs = [
        ((-0.036, +0.024, 0.104), (0.118, 0.106, 0.088), (-0.08, 0.12, -0.06), 711, 0.22),
        ((+0.042, +0.018, 0.088), (0.098, 0.096, 0.096), (0.10, 0.08, 0.24), 712, 0.20),
        ((+0.016, -0.042, 0.070), (0.114, 0.086, 0.086), (0.12, -0.10, -0.08), 713, 0.20),
    ]
    for pos, sz, rot, seed, bev in slabs:
        _bevel_slab(
            m, pos, sz, rot=rot, seed=seed, mat_fn=block_mat,
            bevel=bev, jitter=0.10,
        )

    # Clean flat upper step facet + subtle corner bevel chips (28 + 2 * 20 = 68 tris).
    _bevel_slab(
        m, (-0.012, -0.008, 0.128), (0.102, 0.086, 0.048),
        rot=(0.14, -0.10, 0.30), seed=721, mat_fn=block_mat,
        bevel=0.28, jitter=0.10,
    )
    _crystal_shard(
        m, origin=(0.074, -0.012, 0.082), rot=(0.12, 0.22, 0.62),
        length_y=0.062, rx=0.028, rz=0.024, sides=5,
        ring_fracs=(0.0, 1.0), ring_scales=(0.94, 0.72),
        tip_neg=0.016, tip_pos=0.022, seed=722, mat_fn=spur_mat,
    )
    _crystal_shard(
        m, origin=(-0.074, -0.018, 0.074), rot=(-0.10, -0.14, 0.28),
        length_y=0.060, rx=0.026, rz=0.022, sides=5,
        ring_fracs=(0.0, 1.0), ring_scales=(0.90, 0.74),
        tip_neg=0.016, tip_pos=0.020, seed=723, mat_fn=spur_mat,
    )
    return m


BUILDERS = {
    "carbonic-asteroid-chunk": build_carbonic_asteroid_chunk,
    "metallic-asteroid-chunk": build_metallic_asteroid_chunk,
    "oxide-asteroid-chunk": build_oxide_asteroid_chunk,
    "promethium-asteroid-chunk": build_promethium_asteroid_chunk,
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
            f"{name:28s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
