"""Batch 034 — Gleba & Aquilo Resources + Crude Oil (5 Foundry GLB models).

Builds 5 Factorio 2.1 HR-matched natural resource models in Z-up tile coordinates
(+X east, +Y north, +Z up) and exports ground-centred glTF 2.0 binaries (-Z north):
  - iron-stromatolite    (~1.59 x 1.37 x 1.24, ~1,000-1,600 tris, budget 8,000)
  - copper-stromatolite  (~1.55 x 1.18 x 0.86, ~1,000-1,600 tris, budget 8,000)
  - lithium-iceberg-big  (2.10 x 1.70 x 1.45, budget 3,000) and two more shapes of it, -1 and -2
  - lithium-iceberg-huge (4.63 x 3.40 x 3.30, budget 3,000) and two more shapes of it, -1 and -2
  - crude-oil            (~1.91 x 1.59 x 0.12, ~  500-  900 tris, budget 3,000)

Uses only existing swatches in finish.py (<= 16 swatches per GLB) with full PBR
glTF 2.0 textures (baseColor sRGB, metallicRoughness ORM, occlusion, GL normal). The icebergs
are made with planet_stone.py's kit instead and have their own colours; write all six, the plain
two into Foundry as well, with

    python tools/model_art/gleba_aquilo_nature.py --icebergs
"""
from __future__ import annotations

from math import atan2, cos, pi, sin, sqrt, tau
from pathlib import Path
import random
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import finish  # noqa: E402
from forge import Model, add, cross, dot, mul, sub, unit  # noqa: E402

ROOT = HERE.parents[1]
PACK = ROOT / "model-packs" / "foundry"

MAX_SWATCHES = 16
BUDGETS = {
    "iron-stromatolite": 8000,
    "copper-stromatolite": 8000,
    "lithium-iceberg-big": 3000,
    "lithium-iceberg-huge": 3000,
    "crude-oil": 3000,
}

# NOTE: Do NOT bake directional sun bias into material swatches — Godot PBR lights every
# side in real time. Swatch selection uses only intrinsic geometry (height, nz, groove, crease).


# ---------------------------------------------------------------------------
# Pure math & safe triangle helpers
# ---------------------------------------------------------------------------

def _clamp(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


def _lerp(a, b, t):
    return a + (b - a) * t


def _hash2(x, y, seed=0):
    """Deterministic pseudo-noise in [-1, 1] without external deps."""
    v = sin(x * 12.9898 + y * 78.233 + seed * 37.719) * 43758.5453
    f = v - int(v)
    if f < 0.0:
        f += 1.0
    return f * 2.0 - 1.0


def _uv_safe(u, v):
    return (_clamp(u, 0.06, 0.94), _clamp(v, 0.06, 0.94))


def _safe_unit(v, fallback=(0.0, 0.0, 1.0)):
    ll = v[0] * v[0] + v[1] * v[1] + v[2] * v[2]
    if ll < 1e-16:
        return fallback
    inv = 1.0 / sqrt(ll)
    return (v[0] * inv, v[1] * inv, v[2] * inv)


def _blend_norm(face_n, smooth_n, weight):
    if weight <= 0.0:
        return face_n
    return _safe_unit((
        face_n[0] * (1.0 - weight) + smooth_n[0] * weight,
        face_n[1] * (1.0 - weight) + smooth_n[1] * weight,
        face_n[2] * (1.0 - weight) + smooth_n[2] * weight,
    ), face_n)


def _tri(part, mat, a, b, c, out_dir, uvs=None, normals=None):
    """Emit one non-degenerate triangle oriented outward along out_dir."""
    e1 = sub(b, a)
    e2 = sub(c, a)
    n_raw = cross(e1, e2)
    ll = dot(n_raw, n_raw)
    if ll < 1e-14:
        return 0
    if dot(n_raw, out_dir) < 0.0:
        b, c = c, b
        n_raw = mul(n_raw, -1.0)
        if uvs is not None:
            uvs = (uvs[0], uvs[2], uvs[1])
        if normals is not None:
            normals = (normals[0], normals[2], normals[1])
    if uvs is None:
        uvs = ((0.18, 0.22), (0.82, 0.22), (0.50, 0.80))
    else:
        uvs = tuple(_uv_safe(u, v) for u, v in uvs)
    if normals is not None:
        normals = [_safe_unit(nm, _safe_unit(n_raw)) for nm in normals]
    part.face(mat, [a, b, c], uv=list(uvs), normals=normals)
    return 1


def _quad(part, mat_fn, a, b, c, d, out_dir, uvs=None, normals=None):
    """Emit a quad split into 2 non-degenerate triangles, material chosen per triangle."""
    if uvs is None:
        uvs = ((0.15, 0.15), (0.85, 0.15), (0.85, 0.85), (0.15, 0.85))
    # Split along the shorter diagonal for cleaner triangulation on curved strips.
    d_ac = dot(sub(c, a), sub(c, a))
    d_bd = dot(sub(d, b), sub(d, b))
    tris = 0
    if d_ac <= d_bd:
        tris_spec = ((a, b, c, (uvs[0], uvs[1], uvs[2]),
                      (normals[0], normals[1], normals[2]) if normals else None),
                     (a, c, d, (uvs[0], uvs[2], uvs[3]),
                      (normals[0], normals[2], normals[3]) if normals else None))
    else:
        tris_spec = ((a, b, d, (uvs[0], uvs[1], uvs[3]),
                      (normals[0], normals[1], normals[3]) if normals else None),
                     (b, c, d, (uvs[1], uvs[2], uvs[3]),
                      (normals[1], normals[2], normals[3]) if normals else None))
    for p0, p1, p2, tuv, tnm in tris_spec:
        n_raw = cross(sub(p1, p0), sub(p2, p0))
        if dot(n_raw, n_raw) < 1e-14:
            continue
        if dot(n_raw, out_dir) < 0.0:
            p1, p2 = p2, p1
            n_raw = mul(n_raw, -1.0)
            tuv = (tuv[0], tuv[2], tuv[1])
            if tnm is not None:
                tnm = (tnm[0], tnm[2], tnm[1])
        fn = _safe_unit(n_raw)
        center = ((p0[0] + p1[0] + p2[0]) / 3.0,
                  (p0[1] + p1[1] + p2[1]) / 3.0,
                  (p0[2] + p1[2] + p2[2]) / 3.0)
        mat = mat_fn(center, fn) if callable(mat_fn) else mat_fn
        final_nm = [_blend_norm(fn, nm, 0.52) for nm in tnm] if tnm is not None else None
        tris += _tri(part, mat, p0, p1, p2, fn, tuv, final_nm)
    return tris


def _smooth_step(a, b, x):
    t = _clamp((x - a) / max(1e-8, b - a), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


# ---------------------------------------------------------------------------
# Stromatolite mound builder (layered cauliflower microbial domes)
# ---------------------------------------------------------------------------

def _stromatolite_mound(part, cx, cy, z_base, rx, ry, height, *,
                        n_lon=11, n_lat=5, strata_freq=3.5, strata_amp=0.14,
                        lobe_freq=5, lobe_amp=0.20, lean=(0.0, 0.0),
                        seed=0, mat_fn=None, cap_style="pillow"):
    """Build one closed, grounded, stratified microbial mound with cauliflower lobes.

    Returns triangle count emitted.
    """
    rng = random.Random(seed)
    p1 = rng.uniform(0.0, tau)
    p2 = rng.uniform(0.0, tau)
    p3 = rng.uniform(0.0, tau)
    p4 = rng.uniform(0.0, tau)
    lobe2 = lobe_freq + 2
    phase_z = rng.uniform(0.0, tau)

    # Ring profile from grounded base (t=0) up to dome crown (t=1).
    rings = []
    ring_meta = []  # (t_frac, groove_depth)
    for j in range(n_lat):
        t = j / float(n_lat)
        # Steep bulbous side profile that flares subtly at the base and crowns flat-rounded.
        if j == 0:
            rad_env = 1.04
            zf = 0.0
            groove = -0.35
        else:
            if cap_style == "tower":
                # Taller columnar stromatolite with terraced tiers.
                rad_env = (1.0 - 0.62 * (t ** 1.75)) * (0.94 + 0.10 * sin(t * pi))
                zf = t ** 0.88
            else:
                # Broad bulbous dome pillow.
                rad_env = sqrt(max(0.06, 1.0 - ((t - 0.10) / 0.96) ** 2)) if t > 0.10 else 1.03
                rad_env = max(0.24, rad_env * (1.0 - 0.12 * t))
                zf = sin(t * pi * 0.5) ** 0.86
            strata_wave = sin(t * strata_freq * tau + phase_z)
            # Sharper pinched horizontal grooves between rounded mineral cushions.
            pinch = strata_amp * (strata_wave - 0.25 * (1.0 - abs(strata_wave)))
            rad_env *= (1.0 + pinch)
            groove = strata_wave
        z_local = z_base + zf * height
        ox = cx + lean[0] * t
        oy = cy + lean[1] * t
        pts = []
        nms = []
        for i in range(n_lon):
            ang = tau * i / n_lon
            # Multi-lobe cauliflower irregularity; pinches deeper in clefts between lobes.
            w1 = cos(lobe_freq * ang + p1 + t * 1.1)
            w2 = sin(lobe2 * ang + p2 - t * 0.8)
            w3 = cos(2 * ang + p3)
            w4 = sin(3 * ang + p4 + t * 1.7)
            lobes = lobe_amp * (0.55 * w1 + 0.30 * w2 + 0.22 * w3 + 0.16 * w4)
            # Slightly accentuate vertical creases between cauliflower nodules.
            crease = max(0.0, -w1) * 0.10 * (0.4 + 0.6 * sin(t * pi))
            rm = max(0.18, rad_env * (1.0 + lobes - crease))
            px = ox + cos(ang) * rx * rm
            py = oy + sin(ang) * ry * rm
            # Gentle vertical lump modulation on upper tiers (keep base strictly grounded!).
            if j == 0:
                pz = z_base
            else:
                nodule_z = height * 0.055 * (w1 * 0.6 + w2 * 0.4) * sin(t * pi)
                pz = max(z_base + 0.02, z_local + nodule_z)
            pts.append((px, py, pz))
            # Soft radial outward normal biased upward on higher tiers.
            up_bias = 0.12 + 0.68 * (t ** 1.2)
            rn = _safe_unit((cos(ang) / max(0.2, rx),
                             sin(ang) / max(0.2, ry),
                             up_bias / max(0.2, height)))
            nms.append(rn)
        rings.append(pts)
        ring_meta.append((t, groove))

    # Apex ring + crown vertex (two-tier rounded pillow cap avoids flat pie-slice cones).
    crown_ring = []
    t_c = 0.94
    r_c = 0.34
    z_c = z_base + height * (0.945 if cap_style == "tower" else 0.962)
    ox_c = cx + lean[0] * t_c
    oy_c = cy + lean[1] * t_c
    for i in range(n_lon):
        ang = tau * i / n_lon
        rm = r_c * (1.0 + lobe_amp * 0.40 * cos(lobe_freq * ang + p1 + 1.0))
        px = ox_c + cos(ang) * rx * rm
        py = oy_c + sin(ang) * ry * rm
        pz = z_c + height * 0.018 * sin(3 * ang + p2)
        crown_ring.append((px, py, pz))

    apex_off_x = lean[0] + 0.03 * rx * sin(p1)
    apex_off_y = lean[1] + 0.03 * ry * cos(p2)
    apex = (cx + apex_off_x, cy + apex_off_y, z_base + height * (1.00 + 0.015 * sin(p3)))
    apex_nm = _safe_unit((0.06 * sin(p1), 0.06 * cos(p2), 1.0))

    # Base cap centre (strictly closed bottom at z_base)
    base_ctr = (cx, cy, z_base)

    # Emit side quads
    tris = 0
    for j in range(n_lat - 1):
        r0, r1 = rings[j], rings[j + 1]
        t0, g0 = ring_meta[j]
        t1, g1 = ring_meta[j + 1]
        t_mid = 0.5 * (t0 + t1)
        g_mid = 0.5 * (g0 + g1)
        for i in range(n_lon):
            k = (i + 1) % n_lon
            a, b, c, d = r0[i], r0[k], r1[k], r1[i]
            out = _safe_unit((
                0.25 * (a[0] + b[0] + c[0] + d[0]) - (cx + lean[0] * t_mid),
                0.25 * (a[1] + b[1] + c[1] + d[1]) - (cy + lean[1] * t_mid),
                0.22 * t_mid,
            ))
            u0 = 0.10 + 0.80 * (i / n_lon)
            u1 = 0.10 + 0.80 * ((i + 1) / n_lon)
            v0 = 0.10 + 0.80 * t0
            v1 = 0.10 + 0.80 * t1
            # Slight angular crease factor so crevices between cauliflower nodules darken into moss/cleft.
            ang_m = tau * (i + 0.5) / n_lon
            crease_m = 0.5 * (cos(lobe_freq * ang_m + p1 + t_mid * 1.1) +
                              0.55 * sin(lobe2 * ang_m + p2 - t_mid * 0.8))
            nms_q = None
            if j > 0:
                nms_q = (
                    _safe_unit((a[0] - (cx + lean[0] * t0), a[1] - (cy + lean[1] * t0), height * (0.18 + 0.45 * t0))),
                    _safe_unit((b[0] - (cx + lean[0] * t0), b[1] - (cy + lean[1] * t0), height * (0.18 + 0.45 * t0))),
                    _safe_unit((c[0] - (cx + lean[0] * t1), c[1] - (cy + lean[1] * t1), height * (0.18 + 0.45 * t1))),
                    _safe_unit((d[0] - (cx + lean[0] * t1), d[1] - (cy + lean[1] * t1), height * (0.18 + 0.45 * t1))),
                )
            def _pick(center, fn, _t=t_mid, _g=g_mid, _cr=crease_m):
                return mat_fn(center, fn, _t, _g, _cr)
            tris += _quad(part, _pick, a, b, c, d, out,
                          ((u0, v0), (u1, v0), (u1, v1), (u0, v1)), nms_q)

    # Emit upper shoulder collar (top side ring -> inner crown ring) for rounded dome tops.
    top_ring = rings[-1]
    t_top, g_top = ring_meta[-1]
    cap_ctr = (ox_c, oy_c, z_base + height * 0.96)
    cap_mat = mat_fn(cap_ctr, (0.0, 0.0, 1.0), 0.96, 0.5, 0.4)
    for i in range(n_lon):
        k = (i + 1) % n_lon
        a, b, c, d = top_ring[i], top_ring[k], crown_ring[k], crown_ring[i]
        out = _safe_unit((0.25 * (a[0] + b[0] + c[0] + d[0]) - ox_c,
                          0.25 * (a[1] + b[1] + c[1] + d[1]) - oy_c, 0.72))
        nms_q = (
            _safe_unit((a[0] - ox_c, a[1] - oy_c, height * 0.80)),
            _safe_unit((b[0] - ox_c, b[1] - oy_c, height * 0.80)),
            _safe_unit((c[0] - ox_c, c[1] - oy_c, height * 1.45)),
            _safe_unit((d[0] - ox_c, d[1] - oy_c, height * 1.45)),
        )
        u0 = 0.25 + 0.50 * (0.5 + 0.5 * cos(tau * i / n_lon))
        v0 = 0.25 + 0.50 * (0.5 + 0.5 * sin(tau * i / n_lon))
        u1 = 0.25 + 0.50 * (0.5 + 0.5 * cos(tau * k / n_lon))
        v1 = 0.25 + 0.50 * (0.5 + 0.5 * sin(tau * k / n_lon))
        def _cap_pick(ctr, fn, _cm=cap_mat):
            return _cm
        tris += _quad(part, _cap_pick, a, b, c, d, out,
                      ((u0, v0), (u1, v0), (0.5 + 0.22 * cos(tau * k / n_lon), 0.5 + 0.22 * sin(tau * k / n_lon)),
                       (0.5 + 0.22 * cos(tau * i / n_lon), 0.5 + 0.22 * sin(tau * i / n_lon))), nms_q)

    # Emit coherent crown cap fan (inner crown ring -> apex) with unified swatch (no pie slices!).
    for i in range(n_lon):
        k = (i + 1) % n_lon
        a, b = crown_ring[i], crown_ring[k]
        out = (0.0, 0.0, 1.0)
        fn_raw = _safe_unit(cross(sub(b, a), sub(apex, a)))
        if fn_raw[2] < 0.0:
            fn_raw = mul(fn_raw, -1.0)
        u0 = 0.5 + 0.24 * cos(tau * i / n_lon)
        v0 = 0.5 + 0.24 * sin(tau * i / n_lon)
        u1 = 0.5 + 0.24 * cos(tau * k / n_lon)
        v1 = 0.5 + 0.24 * sin(tau * k / n_lon)
        nms_t = (
            _blend_norm(fn_raw, _safe_unit((a[0] - ox_c, a[1] - oy_c, height * 1.6)), 0.65),
            _blend_norm(fn_raw, _safe_unit((b[0] - ox_c, b[1] - oy_c, height * 1.6)), 0.65),
            _blend_norm(fn_raw, apex_nm, 0.65),
        )
        tris += _tri(part, cap_mat, a, b, apex, out, ((u0, v0), (u1, v1), (0.5, 0.5)), nms_t)

    # Bottom cap (closes mound cleanly at z_base)
    bot_ring = rings[0]
    bot_mat = mat_fn(base_ctr, (0.0, 0.0, -1.0), 0.0, -1.0, -1.0)
    for i in range(n_lon):
        k = (i + 1) % n_lon
        tris += _tri(part, bot_mat, bot_ring[k], bot_ring[i], base_ctr, (0.0, 0.0, -1.0))

    return tris


def _iron_stroma_mat(center, fn, t, groove, crease):
    """Cohesive cool olive-grey iron microbial domes with dark olive base collars & crevices."""
    nz = fn[2]
    if t < 0.16 or nz < -0.05:
        return "gleba_cleft"
    if groove < -0.34 or (crease < -0.36 and t < 0.65):
        return "gleba_cleft"
    if t > 0.62 and nz > 0.35:
        return "stroma_iron_cap"
    return "stroma_iron"


def _copper_stroma_mat(center, fn, t, groove, crease):
    """Cohesive deep burnt-amber copper domes with dark olive-bronze lower flanks."""
    nz = fn[2]
    if t < 0.16 or nz < -0.05:
        return "gleba_cleft"
    if t < 0.30 or nz < 0.08:
        return "stroma_copper"
    return "stroma_copper_cap"


def build_iron_stromatolite():
    """Clustered bulbous blue-slate microbial mounds in dark mossy crevices (~1.59 x 1.37 x 1.24)."""
    m = Model("iron-stromatolite")
    p = m.body
    # Grounded slightly at z=-0.02 (within spec sink=0.2) for rock-solid terrain seating.
    zb = -0.02
    specs = [
        # (cx, cy, rx, ry, height, n_lon, n_lat, s_freq, s_amp, l_freq, l_amp, lean, seed, style)
        # Tallest back-center/right spire dome
        (0.16, 0.24, 0.37, 0.35, 1.24, 12, 6, 4.0, 0.14, 5, 0.20, (0.04, 0.03), 101, "tower"),
        # Mid diagonal saddle bridge connecting tall dome toward front-left pillar
        (-0.08, -0.04, 0.29, 0.28, 0.94, 11, 5, 3.5, 0.15, 5, 0.18, (-0.03, -0.02), 102, "tower"),
        # Prominent front-left terraced column mound
        (-0.28, -0.35, 0.30, 0.30, 0.86, 12, 5, 3.5, 0.15, 4, 0.20, (-0.04, -0.05), 103, "tower"),
        # Back-left shoulder dome
        (-0.45, 0.16, 0.29, 0.27, 0.78, 11, 5, 3.0, 0.14, 5, 0.18, (-0.06, 0.03), 104, "pillow"),
        # Broad low front-right apron lobe (matches mossy cushion in sprite right-foreground)
        (0.37, -0.27, 0.34, 0.31, 0.44, 11, 4, 2.5, 0.13, 5, 0.22, (0.05, -0.04), 105, "pillow"),
        # Small front-left outer spur nodule
        (-0.55, -0.19, 0.22, 0.20, 0.47, 10, 4, 2.5, 0.13, 4, 0.20, (-0.05, -0.03), 106, "pillow"),
        # Right rear flank nodule
        (0.46, 0.20, 0.23, 0.22, 0.55, 10, 4, 2.5, 0.12, 4, 0.18, (0.04, 0.03), 107, "pillow"),
        # Small rear-center crown collar nodule
        (-0.04, 0.41, 0.22, 0.20, 0.59, 10, 4, 2.5, 0.12, 4, 0.18, (0.0, 0.04), 108, "pillow"),
        # Upper crest cap bulb on main tower for unmistakable stratified crown silhouette
        (0.14, 0.22, 0.22, 0.20, 0.32, 9, 3, 2.0, 0.10, 5, 0.16, (0.02, 0.01), 109, "pillow"),
        # Front-center tiny crust blister grounding the saddle base
        (0.08, -0.40, 0.18, 0.17, 0.28, 8, 3, 2.0, 0.10, 4, 0.16, (0.01, -0.03), 110, "pillow"),
    ]
    for cx, cy, rx, ry, h, nl, nt, sf, sa, lf, la, lean, sd, st in specs:
        z0 = zb + 0.90 if sd == 109 else zb
        _stromatolite_mound(
            p, cx, cy, z0, rx, ry, h,
            n_lon=nl, n_lat=nt, strata_freq=sf, strata_amp=sa,
            lobe_freq=lf, lobe_amp=la, lean=lean, seed=sd,
            mat_fn=_iron_stroma_mat, cap_style=st,
        )
    return m


def build_copper_stromatolite():
    """Clustered bulbous ochre/copper/verdigris microbial domes (~1.55 x 1.18 x 0.86)."""
    m = Model("copper-stromatolite")
    p = m.body
    zb = -0.02
    specs = [
        # Two big twin domes side-by-side at the back (left taller, right broader)
        (-0.26, 0.17, 0.34, 0.31, 0.86, 13, 6, 3.0, 0.14, 5, 0.21, (-0.04, 0.02), 201, "pillow"),
        (0.28, 0.13, 0.37, 0.32, 0.79, 13, 6, 3.0, 0.14, 5, 0.21, (0.04, 0.02), 202, "pillow"),
        # Far-left crusty flange lobe jutting outward
        (-0.55, -0.02, 0.24, 0.21, 0.40, 10, 4, 2.5, 0.14, 4, 0.22, (-0.07, -0.02), 203, "pillow"),
        # Front-left smaller copper nodule
        (-0.38, -0.28, 0.22, 0.20, 0.36, 10, 4, 2.5, 0.12, 4, 0.20, (-0.03, -0.04), 204, "pillow"),
        # Broad low front-right foreground dome
        (0.16, -0.31, 0.32, 0.27, 0.39, 12, 5, 2.5, 0.13, 5, 0.22, (0.03, -0.04), 205, "pillow"),
        # Central low bridge cushion tying the main cluster cleanly
        (-0.01, -0.06, 0.25, 0.23, 0.50, 10, 4, 2.5, 0.12, 4, 0.18, (0.0, -0.01), 206, "pillow"),
        # Rear-center saddle filler hump
        (0.02, 0.32, 0.23, 0.20, 0.53, 10, 4, 2.5, 0.12, 4, 0.18, (0.0, 0.03), 207, "pillow"),
        # Upper-right side wart nodule for rich cauliflower silhouette
        (0.51, -0.04, 0.21, 0.19, 0.36, 9, 4, 2.0, 0.12, 4, 0.20, (0.05, -0.02), 208, "pillow"),
        # Small upper-left & mid-right secondary microbial buds
        (-0.22, 0.14, 0.19, 0.18, 0.28, 8, 3, 2.0, 0.10, 4, 0.16, (-0.02, 0.01), 209, "pillow"),
        (0.29, 0.10, 0.20, 0.18, 0.26, 8, 3, 2.0, 0.10, 4, 0.16, (0.02, 0.01), 210, "pillow"),
    ]
    for cx, cy, rx, ry, h, nl, nt, sf, sa, lf, la, lean, sd, st in specs:
        z0 = zb + 0.56 if sd == 209 else (zb + 0.50 if sd == 210 else zb)
        _stromatolite_mound(
            p, cx, cy, z0, rx, ry, h,
            n_lon=nl, n_lat=nt, strata_freq=sf, strata_amp=sa,
            lobe_freq=lf, lobe_amp=la, lean=lean, seed=sd,
            mat_fn=_copper_stroma_mat, cap_style=st,
        )
    return m


# ---------------------------------------------------------------------------
# Lithium icebergs
# ---------------------------------------------------------------------------

# The icebergs, built with planet_stone.py's kit (their colours are its own, not swatches of finish.py). Factorio's are
# craggy old ice: slate blue at the foot, cyan towards the tips, mottled, with pale veins and grey patches low down.
ICE_FOOT, ICE_LOW, ICE_MID, ICE_TOP, ICE_SNOW = (78, 100, 138), (100, 132, 170), (108, 158, 190), (122, 202, 214), (206, 220, 234)
ICE_GREEN, ICE_VEIN, ICE_GREY = (96, 194, 206), (186, 236, 242), (146, 164, 184)


def _crag(stone, seed, amount, triangles=2900):
    """The faces broken up: the longest edges split until there are nearly `triangles`, then every point moved by a
    noise of its place alone, so that shared edges stay closed."""
    import numpy as np
    from planet_stone import rough
    tris, colours = stone.all()
    kinds = stone._kinds

    def cut(longest):
        out_t, out_c = [], []
        todo = [(t, c) for t, c in zip(tris, colours)]
        while todo:
            t, c = todo.pop()
            edges = np.linalg.norm(t - np.roll(t, -1, axis=0), axis=1)
            k = int(edges.argmax())
            if edges[k] <= longest or len(out_t) + len(todo) > 2 * triangles:
                out_t.append(t)
                out_c.append(c)
                continue
            i, j, m = k, (k + 1) % 3, (k + 2) % 3
            mid_t, mid_c = (t[i] + t[j]) / 2, (c[i] + c[j]) / 2
            todo.append((np.array((t[i], mid_t, t[m])), np.array((c[i], mid_c, c[m]))))
            todo.append((np.array((mid_t, t[j], t[m])), np.array((mid_c, c[j], c[m]))))
        return np.array(out_t), np.array(out_c)

    short, long = .03, 3.
    for _ in range(14):
        middle = (short + long) / 2
        if len(cut(middle)[0]) > triangles:
            short = middle
        else:
            long = middle
    new, shade = cut(long)
    points = new.reshape(-1, 3)
    move = np.stack([rough(points, seed + 41 + k, 3.4, 2) for k in range(3)], axis=1)
    points = points + amount * move * (1, .7, 1)
    stone._put(points.reshape(new.shape), shade, [kinds[0]] * len(new))


def _ice_paint(stone, height, seed, green):
    """Colour by height, slope and grooves only; no light (see the note at the head)."""
    import numpy as np
    from planet_stone import blend, rgb, rough, step
    foot, low, middle, top, snow, deep, vein, grey = (rgb(c) for c in (ICE_FOOT, ICE_LOW, ICE_MID, ICE_TOP, ICE_SNOW,
                                                                       ICE_GREEN, ICE_VEIN, ICE_GREY))

    def paint(p, n, c):
        grit = rough(p, seed, 2.2)
        t = p[:, 1] / height + .10 * grit
        out = blend(np.broadcast_to(foot, p.shape), low, step(-.04, .22, t))
        out = blend(out, middle, step(.18, .52, t))
        out = blend(out, blend(np.broadcast_to(top, p.shape), deep, green * step(-.3, .7, rough(p, seed + 5, 1.1))), step(.30, .80, t))
        out = blend(out, grey, .75 * step(.05, .45, rough(p, seed + 31, 2.4)) * step(.62, .15, t))
        line = step(.16, 0., np.abs(rough(p * (1.6, .7, 1.6), seed + 21, 1.6, 1)))
        out = blend(out, vein, .62 * line * step(.05, .35, t))
        out = out * (1 + .24 * rough(p, seed + 9, 4.5))[:, None] * c
        flat = step(.90, .985, n[:, 1]) * step(-.25, .35, rough(p, seed + 13, 2.7)) * step(.12, .3, t)
        return blend(out, snow, .8 * flat)

    stone.tint(paint)


def _iceberg_big(name, seed, height, cuts, lumps):
    """A rounded broken block about as wide as high: a body of few big flat faces, a lump or two against it."""
    import numpy as np
    from planet_stone import Stone, block, cut, rough, split, turn
    stone = Stone(name, crease=.93, density=.55)
    rng = np.random.default_rng(seed)
    white = np.ones(3)

    def lump(corners, radii, at, planes, fine, tilt):
        points, faces = split(*block(rng, corners, np.array(radii), .3), fine)
        points = cut(points, planes)
        if planes:  # as wide as it was before the cuts, or the crumbs round it would take up half of its box
            points *= np.array(radii) / np.abs(points).max(axis=0) * (1, 0, 1) + (0, 1, 0)
        # A chipped skin, not enough to round the faces off.
        points = points * (1 + .052 * rough(points, rng.integers(1 << 20), 4.2))[:, None]
        points = turn(points, rng.uniform(0, tau), rng.uniform(-tilt, tilt), rng.uniform(-tilt, tilt)) + at
        stone.add((points, faces), white, "berg")

    # No cut faces downwards: the block would stand on a narrower foot than its middle.
    planes = [((cos(b), rng.uniform(.15, .9), sin(b)), rng.uniform(.62, .80)) for b in rng.uniform(0, tau, cuts)]
    lump(17, (.86, .92, .80), (0., .22, 0.), planes, 3, .2)
    for i in range(lumps):
        b = rng.uniform(0, tau) + i * 2.6
        r = rng.uniform(.34, .48)
        lump(11, (r, r * rng.uniform(.8, 1.15), r * .9), (.56 * cos(b), .12, .52 * sin(b)), [], 3, .4)
    for i in range(5):  # crumbs at the foot
        b = i * tau / 5 + rng.uniform(-.4, .4)
        r = rng.uniform(.07, .13)
        lump(8, (r, r * .7, r * .8), (rng.uniform(.84, .92) * cos(b), .02, rng.uniform(.8, .88) * sin(b)), [], 1, .4)
    # Drawn up to a peak off the middle, as Factorio's are.
    tris, colours = stone.all()
    tris = tris.copy()
    t = np.clip(tris[:, :, 1] / tris[:, :, 1].max(), 0., 1.) ** 1.4
    peak = rng.uniform(0, tau)
    tris[:, :, 0] = tris[:, :, 0] * (1 - .58 * t) + .32 * cos(peak) * t
    tris[:, :, 2] = tris[:, :, 2] * (1 - .58 * t) + .28 * sin(peak) * t
    tris[:, :, 1] *= 1 + .3 * t
    stone._put(tris, colours, stone._kinds)
    _crag(stone, seed, .075)
    stone.drop_below(-.02)
    stone.fit(2.10, height, 1.70, .025)  # longer east to west, as Factorio's box of 2 x 1.5 tiles
    _ice_paint(stone, height, seed, .35)
    return stone


def build_lithium_iceberg_big():
    """A broken block, 1.45 high (Factorio's stand 0.6 to 1.5 high, going by the space they take in the picture)."""
    return _iceberg_big("lithium-iceberg-big", 341, 1.45, 5, 1)


def build_lithium_iceberg_big_1():
    return _iceberg_big("lithium-iceberg-big-1", 358, 1.30, 5, 2)


def build_lithium_iceberg_big_2():
    return _iceberg_big("lithium-iceberg-big-2", 367, 1.60, 4, 2)


# The horn's spine: x, z (south), height, half width along x and along z.
HORN = ((.34, .0, .0, 1.80, 1.46), (.34, .0, .50, 1.56, 1.22), (.32, .0, 1.05, 1.30, 1.00), (.27, -.02, 1.65, 1.08, .82),
        (.18, -.05, 2.25, .89, .68), (.04, -.08, 2.85, .72, .56), (-.18, -.11, 3.45, .57, .45), (-.48, -.14, 4.02, .43, .35),
        (-.86, -.17, 4.52, .30, .25), (-1.26, -.20, 4.94, .18, .15), (-1.62, -.22, 5.24, .02, .02))
TWIN = ((.62, .04, .0, 1.32, 1.36), (.64, .04, .55, 1.16, 1.12), (.66, .02, 1.10, .96, .90), (.68, 0., 1.65, .78, .70),
        (.69, -.03, 2.20, .62, .55), (.67, -.05, 2.75, .47, .42), (.63, -.07, 3.25, .33, .30), (.58, -.09, 3.68, .20, .18),
        (.52, -.10, 4.00, .03, .03))
TOOTH = ((-1.02, .10, .0, 1.00, 1.16), (-1.10, .08, .50, .84, .92), (-1.20, .05, 1.00, .62, .68), (-1.29, .02, 1.50, .43, .47),
         (-1.36, 0., 1.95, .28, .30), (-1.42, -.02, 2.35, .15, .16), (-1.50, -.04, 2.64, .02, .02))
WEDGE = ((.10, .0, .0, 1.86, 1.44), (.02, 0., .50, 1.62, 1.20), (-.10, -.02, 1.00, 1.36, .98), (-.24, -.04, 1.50, 1.12, .79),
         (-.38, -.06, 2.00, .90, .62), (-.52, -.08, 2.50, .69, .48), (-.66, -.10, 3.00, .50, .36), (-.80, -.12, 3.42, .31, .24),
         (-.92, -.13, 3.72, .03, .03))


def _iceberg_huge(name, seed, spines, height, skirt=.13):
    """Leaning horns of old ice on one broad foot that slopes out to the ground, with long shallow grooves that follow
    the horn round its bend."""
    import numpy as np
    from planet_stone import Stone, block, loft, noise, ring, rough, split, turn
    stone = Stone(name, crease=.93, density=.36)
    rng = np.random.default_rng(seed)

    top = max(row[2] for spine in spines for row in spine)
    for which, spine in enumerate(spines):
        spine = np.array(spine) * (1, 1, height / top, 1, 1)
        n = 30 if which == 0 else 22
        a0 = (np.arange(n) + rng.uniform(-.25, .25, n)) * tau / n
        side = rng.uniform(.86, 1.12, 5)
        grooves, s = 7 if which == 0 else 5, [int(v) for v in rng.integers(1 << 20, size=4)]
        rows, tones = [], []
        # Twice as many rings as the spine has points, the ones between them on its curve.
        at = np.linspace(0, len(spine) - 1, 2 * len(spine) - 1)
        spine = np.stack([np.interp(at, np.arange(len(spine)), spine[:, k]) for k in range(5)], axis=1)
        for x, z, y, rx, rz in spine:
            t = y / spine[-1, 2]
            a = a0 + .9 * t  # the grooves wind
            # Broad flat sides, so it is a broken body and no cone.
            edges = np.arange(5) * tau / 5 + .5 + .4 * t
            flat = np.minimum((side / np.maximum(np.cos(a[:, None] - edges), .05)).min(axis=1), 1.14)
            groove = np.maximum(0., np.sin(grooves * a0 + 1.7 * noise(ring(a0, 1.1, 2.4 * t), s[0]))) ** 2
            out = 1 + skirt * np.exp(-y / .26) * (.65 + .6 * noise(ring(a, 1.6, 0.), s[1]))
            p = ring(a, 1., 0.)
            r = flat * out * (1 - .115 * groove * (1 - .5 * t)) * (1 + .10 * rough(p * (1.5, 1, 1.5) + (0, 1.6 * y, 0), s[2], 2.))
            row = np.stack((x + rx * r * np.cos(a), np.full(n, y), z - rz * r * np.sin(a)), axis=1)
            if 0 < t < 1:
                row[:, 1] += .16 * rough(row, s[3], 1.3) * min(1., 3 * t)
            rows.append(row)
            tones.append(np.repeat((1 - .17 * groove)[:, None], 3, axis=1))
        stone.add(loft(np.array(rows)), np.concatenate(tones + [np.ones((1, 3))]), "berg")
    for i in range(9):  # blocks that broke off it, sunk into the slope and the ground round it
        b = (i + rng.uniform(-.3, .3)) * tau / 9
        r = rng.uniform(.16, .36)
        points, faces = split(*block(rng, 11, np.array((r, r * .8, r * .85))), 2)
        points = points * (1 + .04 * rough(points, i, 4.))[:, None]
        away = rng.uniform(1.36, 1.60) * (1 - .3 * r)
        points = turn(points, b, rng.uniform(-.4, .4), rng.uniform(-.4, .4)) + (.05 + 1.12 * away * cos(b), r * .15, .84 * away * sin(b))
        stone.add((points, faces), np.ones(3), "berg")
    _crag(stone, seed, .09)
    stone.drop_below(-.02)
    stone.fit(4.63, height, 3.40, .025)
    _ice_paint(stone, height, seed, 1.)
    return stone


def build_lithium_iceberg_huge():
    """The curved horn. Factorio's picture of one is about as high as it is wide, the depth of its foot in it: 3 to 3.4 tiles."""
    return _iceberg_huge("lithium-iceberg-huge", 401, (HORN,), 3.30)


def build_lithium_iceberg_huge_1():
    """A blunter horn and a tooth beside it on one foot."""
    return _iceberg_huge("lithium-iceberg-huge-1", 419, (TWIN, TOOTH), 3.05)


def build_lithium_iceberg_huge_2():
    """A leaning wedge."""
    return _iceberg_huge("lithium-iceberg-huge-2", 433, (WEDGE,), 2.80)


# ---------------------------------------------------------------------------
# Crude oil seep builder (glossy pitch-black tar pool + damp gravel rim berm)
# ---------------------------------------------------------------------------

def build_crude_oil():
    """Low-profile scalloped glossy tar pool ringed by damp dark gravel berm (~1.92 x 1.60 x 0.12)."""
    m = Model("crude-oil")
    p = m.body

    n_lon = 28
    # Radial profile from pool center (r=0) out to feathered ground edge (r=1.0).
    # (rx_scale, ry_scale, z_base, kind)
    # Pool stays flat & glossy at z~0.025..0.032 (above ground tile so zero z-fighting).
    # Rim swells cleanly to ~0.10-0.125 so pumpjacks sit cleanly over it.
    ring_defs = (
        (0.20, 0.20, 0.026, "tar"),
        (0.38, 0.38, 0.027, "tar"),
        (0.54, 0.54, 0.028, "tar"),
        (0.64, 0.64, 0.032, "tar_edge"),
        (0.74, 0.74, 0.068, "inner_lip"),
        (0.86, 0.86, 0.088, "berm_crest"),
        (1.00, 1.00, 0.000, "outer_toe"),
    )
    rx_max, ry_max = 0.89, 0.79  # Total outer footprint ~1.93 x 1.59 (passes specs fill>=1.50).

    def scallop(ang):
        # Organic oval-hexagonal perimeter wobble matching the 6-lobed reference rim.
        return 1.0 + 0.075 * cos(6 * ang + 0.45) + 0.055 * sin(3 * ang - 0.30) + 0.035 * cos(2 * ang + 0.9)

    def berm_bump(ang):
        # 5-6 distinct lumpy damp dark-grey mounded rim bumps visible around the sprite pool.
        b = 0.55 + 0.45 * sin(5 * ang + 0.8)
        b += 0.28 * cos(7 * ang - 0.6)
        b = _clamp(b, 0.25, 1.25)
        return b

    rings = []
    ring_nms = []
    for r_i, (srx, sry, zb, kind) in enumerate(ring_defs):
        pts = []
        nms = []
        for i in range(n_lon):
            ang = tau * i / n_lon
            sc = scallop(ang)
            # Inner tar surface uses a gentler scalloped shoreline.
            w_sc = 0.65 * sc + 0.35 if kind in ("tar", "tar_edge") else sc
            px = cos(ang) * rx_max * srx * w_sc
            py = sin(ang) * ry_max * sry * w_sc
            if kind == "tar":
                # Subtle organic oil-ripple relief for rich specular shimmer on roughness=0.14.
                pz = zb + 0.003 * sin(px * 9.0 + py * 5.0) * cos(py * 8.0 - px * 4.0)
                nx = -0.055 * cos(px * 9.0 + py * 5.0)
                ny = 0.055 * sin(py * 8.0 - px * 4.0)
                nms.append(_safe_unit((nx, ny, 1.0)))
            elif kind == "tar_edge":
                pz = zb + 0.004 * sin(3 * ang + 0.4)
                nms.append(_safe_unit((-0.08 * cos(ang), -0.08 * sin(ang), 1.0)))
            elif kind == "inner_lip":
                pz = zb * (0.72 + 0.40 * berm_bump(ang))
                nms.append(_safe_unit((-0.45 * cos(ang), -0.45 * sin(ang), 0.89)))
            elif kind == "berm_crest":
                pz = zb * (0.66 + 0.56 * berm_bump(ang))
                nms.append(_safe_unit((0.28 * cos(ang), 0.28 * sin(ang), 0.96)))
            else:
                pz = 0.0
                nms.append(_safe_unit((0.52 * cos(ang), 0.52 * sin(ang), 0.85)))
            pts.append((px, py, pz))
        rings.append(pts)
        ring_nms.append(nms)

    center = (0.0, 0.0, 0.025)
    center_nm = (0.0, 0.0, 1.0)

    # Inner tar pool fan
    for i in range(n_lon):
        k = (i + 1) % n_lon
        a, b = rings[0][i], rings[0][k]
        uvs = (
            (0.5, 0.5),
            (0.5 + 0.20 * cos(tau * i / n_lon), 0.5 + 0.20 * sin(tau * i / n_lon)),
            (0.5 + 0.20 * cos(tau * k / n_lon), 0.5 + 0.20 * sin(tau * k / n_lon)),
        )
        _tri(p, "crude_tar", center, a, b, (0.0, 0.0, 1.0), uvs,
             (center_nm, ring_nms[0][i], ring_nms[0][k]))

    # Concentric rings from inner oil pool across damp rim berm to grounded outer toe.
    for r_i in range(len(ring_defs) - 1):
        r0, r1 = rings[r_i], rings[r_i + 1]
        n0, n1 = ring_nms[r_i], ring_nms[r_i + 1]
        kind1 = ring_defs[r_i + 1][3]
        for i in range(n_lon):
            k = (i + 1) % n_lon
            a, b, c, d = r0[i], r0[k], r1[k], r1[i]
            u0 = 0.08 + 0.84 * (i / n_lon)
            u1 = 0.08 + 0.84 * ((i + 1) / n_lon)
            v0 = 0.10 + 0.80 * (r_i / len(ring_defs))
            v1 = 0.10 + 0.80 * ((r_i + 1) / len(ring_defs))
            ang_m = tau * (i + 0.5) / n_lon
            bump = berm_bump(ang_m)

            if kind1 in ("tar", "tar_edge"):
                mat_fn = "crude_tar"
                # Keep tar smooth & ripple-shaded.
                nms_q = (n0[i], n0[k], n1[k], n1[i])
            elif kind1 == "inner_lip":
                # Wet dark oil-stained earth rim right where tar meets dark charcoal gravel.
                mat_fn = "vulcanus_cleft"
                nms_q = None
            elif kind1 == "berm_crest":
                def _crest_mat(ctr, fn, _b=bump):
                    return "vulcanus_basalt" if _b > 0.85 else "vulcanus_cleft"
                mat_fn = _crest_mat
                nms_q = (n0[i], n0[k], n1[k], n1[i])
            else:
                def _outer_mat(ctr, fn, _b=bump):
                    return "vulcanus_basalt" if _b > 0.88 else "vulcanus_cleft"
                mat_fn = _outer_mat
                nms_q = (n0[i], n0[k], n1[k], n1[i])
            _quad(p, mat_fn, a, b, c, d, (0.0, 0.0, 1.0),
                  ((u0, v0), (u1, v0), (u1, v1), (u0, v1)), nms_q)

    # Low stepped oil-stained rim pebbles framing the oil pool (height strictly <= 0.125).
    pebble_specs = [
        # (ang, dist_scale, rx, ry, h, mat_top)
        (0.55, 0.82, 0.19, 0.15, 0.115, "vulcanus_basalt"),
        (1.48, 0.80, 0.21, 0.14, 0.108, "vulcanus_basalt"),
        (2.42, 0.84, 0.18, 0.14, 0.112, "vulcanus_cleft"),
        (3.52, 0.81, 0.23, 0.16, 0.122, "vulcanus_basalt"),
        (4.56, 0.80, 0.17, 0.13, 0.100, "vulcanus_cleft"),
        (5.58, 0.83, 0.21, 0.15, 0.116, "vulcanus_basalt"),
    ]
    for idx, (ang, dsc, prx, pry, ph, pmat) in enumerate(pebble_specs):
        sc = scallop(ang)
        px = cos(ang) * rx_max * dsc * sc
        py = sin(ang) * ry_max * dsc * sc
        def _peb_mat(ctr, fn, t, g, cr, _pm=pmat):
            if t < 0.25 or fn[2] < 0.25:
                return "vulcanus_cleft"
            return _pm
        _stromatolite_mound(
            p, px, py, 0.00, prx, pry, ph,
            n_lon=7, n_lat=2, strata_freq=1.5, strata_amp=0.06,
            lobe_freq=3, lobe_amp=0.14, lean=(0.0, 0.0), seed=500 + idx * 7,
            mat_fn=_peb_mat, cap_style="pillow",
        )

    return m


ICEBERGS = {
    "lithium-iceberg-big": build_lithium_iceberg_big,
    "lithium-iceberg-big-1": build_lithium_iceberg_big_1,
    "lithium-iceberg-big-2": build_lithium_iceberg_big_2,
    "lithium-iceberg-huge": build_lithium_iceberg_huge,
    "lithium-iceberg-huge-1": build_lithium_iceberg_huge_1,
    "lithium-iceberg-huge-2": build_lithium_iceberg_huge_2,
}
BUILDERS = {
    "iron-stromatolite": build_iron_stromatolite,
    "copper-stromatolite": build_copper_stromatolite,
    "lithium-iceberg-big": build_lithium_iceberg_big,
    "lithium-iceberg-huge": build_lithium_iceberg_huge,
    "crude-oil": build_crude_oil,
}


def _verify_model(m):
    tris = 0
    swatches = set()
    for part in m.parts:
        for _, (verts, idxs) in part.groups.items():
            tris += len(idxs) // 3
            for pos, n, uv in verts:
                assert abs(dot(n, n) - 1.0) < 1e-3, f"non-unit normal in {m.name}/{part.name}: {n}"
                assert 0.0 <= uv[0] <= 1.0 and 0.0 <= uv[1] <= 1.0, f"bad uv in {m.name}: {uv}"
                swatches.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))
    assert len(swatches) <= MAX_SWATCHES, f"{m.name} uses {len(swatches)} swatches (> {MAX_SWATCHES})"
    budget = BUDGETS.get(m.name, 3000)
    assert tris <= budget, f"{m.name} has {tris} tris (> budget {budget})"
    return tris, len(swatches)


def validate():
    results = {}
    for name, fn in BUILDERS.items():
        m = fn()
        tris, sw = _verify_model(m)
        pts = [v[0] for pt in m.parts for verts, _ in pt.groups.values() for v in verts]
        lo = [min(v[i] for v in pts) for i in range(3)]
        hi = [max(v[i] for v in pts) for i in range(3)]
        results[name] = {
            "tris": tris,
            "swatches": sw,
            "sx": hi[0] - lo[0],
            "sz": hi[2] - lo[2],
            "h": hi[1] - lo[1],
            "y_min": lo[1],
            "y_max": hi[1],
        }
    return results


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv[:1] == ["--icebergs"]:  # [--out FOLDER] [names]
        import planet_stone
        sys.argv[1:] = argv[1:]
        planet_stone.command(__doc__, ICEBERGS, {name: (planet_stone.FOUNDRY,) for name in BUILDERS})
        return
    out_dir = Path(argv[0]) if argv else PACK
    out_dir.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        m = fn()
        tris, sw = _verify_model(m)
        out_path = out_dir / f"{name}.glb"
        m.save(out_path)
        pts = [v[0] for pt in m.parts for verts, _ in pt.groups.values() for v in verts]
        lo = [min(v[i] for v in pts) for i in range(3)]
        hi = [max(v[i] for v in pts) for i in range(3)]
        print(f"{name:22s}  {tris:5d} tris  {sw:2d} sw  "
              f"sx={hi[0]-lo[0]:.3f} sz={hi[2]-lo[2]:.3f} h={hi[1]-lo[1]:.3f}  "
              f"y=[{lo[1]:+.3f},{hi[1]:.3f}]")
    print(f"Exported {len(BUILDERS)} GLBs to {out_dir}")


if __name__ == "__main__":
    main()
