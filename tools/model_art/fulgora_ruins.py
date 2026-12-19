"""Batch 023 — Fulgora Major Ruins for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched environmental landmark models in Z-up tile coordinates
(+X east, +Y north, +Z up) and exports ground-centred glTF 2.0 binaries (-Z north):
  - fulgoran-ruin-vault      (budget 20,000, ~14.2 x 12.2 x 5.9, static body)
  - fulgoran-ruin-attractor  (budget  8,000, ~ 2.3 x  2.0 x 6.1, static body)
  - fulgoran-ruin-stonehenge (budget  8,000, ~ 3.2 x  6.2 x 5.1, static body)
  - fulgoran-ruin-colossal   (budget  8,000, ~12.0 x  8.6 x 2.8, static body)
  - fulgoran-ruin-huge       (budget  8,000, ~ 6.3 x  6.4 x 3.8, static body)

Palette stays strictly ancient alien-brutalist: muted dusty terracotta/rust-umber
carved masonry paired with oxidized verdigris/pewter/bronze-oxide machinery and
weathered slate-grey conduit pipes. Zero bright sci-fi glow and zero corrugated
texture striping on smooth hulls or stone.
"""
from math import cos, pi, radians, sin, sqrt, tau
from pathlib import Path
import random

import finish
from forge import Model, O, X, Y, Z, add, basis, cross, dot, mul, rotate, sub, unit

ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"

# Per-model budgets matching tools/models/specs.py
BUDGETS = {
    "fulgoran-ruin-vault": 20000,
    "fulgoran-ruin-attractor": 8000,
    "fulgoran-ruin-stonehenge": 8000,
    "fulgoran-ruin-colossal": 8000,
    "fulgoran-ruin-huge": 8000,
}

# 15 cohesive non-corrugated swatches matching Factorio's muted dusty Fulgora ruins.
# Avoids 'hose_crimson'/'rib'/'conduit' on smooth hulls because finish.py paints
# horizontal corrugation stripes on those swatches.
STONE_WARM = ("rustic_terracotta", "rustic_terracotta", "rustic_sienna", "pole_rust", "rustic_sienna", "brown", "pole_rust")
MACH_ANCIENT = ("patina", "patina", "tarnish", "rustic_sienna")
PIPE_SLATE = ("pylon_steel", "fulgora_blue")


# ---------------------------------------------------------------------------
# Pure math + organic ancient-masonry helpers (<= 16 swatches per model)
# ---------------------------------------------------------------------------

def _lerp(a, b, t):
    return tuple(x + (y - x) * t for x, y in zip(a, b))


def _dist(a, b):
    return sqrt((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2)


def _clamp(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


def _stone_mat(rng, height_frac=0.5):
    """Muted dusty terracotta/rust-umber stone matching Factorio 2.1 Fulgora ruins."""
    r = rng.random() + (height_frac - 0.5) * 0.42
    if r > 0.86:
        return "brown"
    if r > 0.68:
        return "rustic_terracotta"
    if r > 0.46:
        return "rustic_sienna"
    if r > 0.28:
        return "rustic_sienna"
    if r > 0.14:
        return "rustic_terracotta"
    return "pole_rust"


def _rim_stone_mat(rng):
    """Slightly warmer wind-scoured rim stone for crowns and arch keystones."""
    r = rng.random()
    if r > 0.72:
        return "pole_rust"
    if r > 0.40:
        return "rustic_terracotta"
    if r > 0.18:
        return "brown"
    return "rustic_sienna"


def _seat_ground(model, target_min_y=-0.05):
    """Ensure model bottom sits firmly grounded without breaching specs.py sink=0.2."""
    min_y = 1e9
    for part in model.parts:
        for verts, _ in part.groups.values():
            for pos, _, _ in verts:
                if pos[1] < min_y:
                    min_y = pos[1]
    if min_y < target_min_y - 0.08 or min_y > 0.01:
        dy = target_min_y - min_y
        for part in model.parts:
            for key, (verts, idxs) in list(part.groups.items()):
                part.groups[key] = (
                    [((p[0], p[1] + dy, p[2]), n, uv) for p, n, uv in verts],
                    idxs,
                )


def _rounded_rect_ring(hx, hy, chamfer, z, rng=None, jitter=0.0):
    """8-point CCW chamfered rectangle ring lying in local XY at height z."""
    c = min(chamfer, hx * 0.48, hy * 0.48)
    pts = [
        (hx - c, -hy), (hx, -hy + c),
        (hx, hy - c), (hx - c, hy),
        (-hx + c, hy), (-hx, hy - c),
        (-hx, -hy + c), (-hx + c, -hy),
    ]
    if rng is not None and jitter > 0.0:
        out = []
        for px, py in pts:
            jx = rng.uniform(-jitter, jitter) * hx
            jy = rng.uniform(-jitter, jitter) * hy
            jz = rng.uniform(-jitter * 0.35, jitter * 0.35) * max(0.25, abs(z))
            out.append((px + jx, py + jy, z + jz))
        return out
    return [(px, py, z) for px, py in pts]


def _carved_block(part, mat, center, size, rot=O, bevel=0.10, taper=0.06,
                  jitter=0.06, rng=None, detail=1, min_z=-0.06):
    """Irregular weathered terracotta masonry block with chamfered rounded edges.

    detail=1 -> 3-ring chamfered block (44 tris), organic carved stone read.
    detail=0 -> compact jittered hexahedron (12 tris), used for small rubble chips.
    """
    sx, sy, sz = size
    hx, hy, hz = sx * 0.5, sy * 0.5, sz * 0.5

    def _xform(p):
        wp = add(center, rotate(p, rot))
        if min_z is not None and wp[2] < min_z:
            return (wp[0], wp[1], min_z)
        return wp

    if detail <= 0:
        corners = []
        for sz_s in (-1.0, 1.0):
            scale = 1.0 - taper if sz_s > 0 else 1.0
            for sx_s, sy_s in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
                jx = rng.uniform(-jitter, jitter) * hx if rng else 0.0
                jy = rng.uniform(-jitter, jitter) * hy if rng else 0.0
                jz = rng.uniform(-jitter * 0.4, jitter * 0.4) * hz if rng else 0.0
                corners.append(_xform((sx_s * hx * scale + jx, sy_s * hy * scale + jy, sz_s * hz + jz)))
        b0, b1, b2, b3, t0, t1, t2, t3 = corners
        part.face(mat, [b3, b2, b1, b0])
        part.face(mat, [t0, t1, t2, t3])
        for i in range(4):
            j = (i + 1) % 4
            part.face(mat, [corners[i], corners[j], corners[4 + j], corners[4 + i]])
        return

    b_xy = min(bevel, hx * 0.42, hy * 0.42)
    b_z = min(bevel * 0.85, hz * 0.38)
    s_top = max(0.55, 1.0 - taper)
    s_bot = max(0.76, 1.0 - b_xy / max(0.05, max(hx, hy)) * 0.35)

    r_bot = _rounded_rect_ring(hx * s_bot, hy * s_bot, b_xy * 0.85, -hz, rng, jitter * 0.55)
    r_mid = _rounded_rect_ring(hx, hy, b_xy, -hz + b_z * 0.7 + (hz - b_z * 0.7) * 0.82, rng, jitter)
    r_top = _rounded_rect_ring(hx * s_top * 0.88, hy * s_top * 0.88, b_xy * 0.9, hz, rng, jitter * 0.65)

    rings = [[_xform(p) for p in r] for r in (r_bot, r_mid, r_top)]
    for k in range(2):
        ra, rb = rings[k], rings[k + 1]
        for i in range(8):
            j = (i + 1) % 8
            # Skip strictly flat degenerate side strips caused by ground clamping
            if _dist(ra[i], rb[i]) < 1e-4 and _dist(ra[j], rb[j]) < 1e-4:
                continue
            part.face(mat, [ra[i], ra[j], rb[j], rb[i]])
    part.face(mat, rings[0][::-1])
    part.face(mat, rings[2])


def _smooth_ellipsoid(part, mat, center, r, segs=18, rings=10, scale=(1.0, 1.0, 1.0),
                      z_clip=None, rot=O):
    """Smooth outward-normal sphere/ellipsoid with triangle-wave mirrored UVs."""
    cx, cy, cz = center
    sx, sy, sz = scale

    def u_tri(idx):
        return 1.0 - abs(2.0 * ((idx * 4.0 / segs) % 1.0) - 1.0)

    lats = []
    for k in range(rings + 1):
        phi = -0.5 * pi + pi * k / rings
        cp, sp = cos(phi), sin(phi)
        row = []
        for s in range(segs):
            th = tau * s / segs
            dx, dy, dz = cp * cos(th), cp * sin(th), sp
            loc = (r * sx * dx, r * sy * dy, r * sz * dz)
            if rot != O:
                loc = rotate(loc, rot)
                nrm = unit(rotate((dx / sx, dy / sy, dz / sz), rot))
            else:
                nrm = unit((dx / sx, dy / sy, dz / sz))
            px, py, pz = cx + loc[0], cy + loc[1], cz + loc[2]
            if z_clip is not None and pz < z_clip:
                pz = z_clip
            row.append(((px, py, pz), nrm))
        lats.append(row)
    for k in range(rings):
        row0, row1 = lats[k], lats[k + 1]
        v0, v1 = k / rings, (k + 1) / rings
        for s in range(segs):
            sn = (s + 1) % segs
            u0, u1 = u_tri(s), u_tri(s + 1)
            p00, n00 = row0[s]
            p10, n10 = row0[sn]
            p11, n11 = row1[sn]
            p01, n01 = row1[s]
            if k == 0:
                if _dist(p11, p01) > 1e-5 and _dist(p00, p01) > 1e-5:
                    part.face(mat, [p00, p11, p01], [(u0, v0), (u1, v1), (u0, v1)], [n00, n11, n01])
            elif k == rings - 1:
                if _dist(p00, p10) > 1e-5 and _dist(p00, p01) > 1e-5:
                    part.face(mat, [p00, p10, p01], [(u0, v0), (u1, v0), (u0, v1)], [n00, n10, n01])
            else:
                if max(_dist(p00, p10), _dist(p01, p11)) > 1e-5 and _dist(p00, p01) > 1e-5:
                    part.face(mat, [p00, p10, p11, p01],
                              [(u0, v0), (u1, v0), (u1, v1), (u0, v1)],
                              [n00, n10, n11, n01])


def _smooth_pipe(part, mat, points, r, n=8, bend_r=0.18, bend_steps=4,
                 collar_mat="patina", collar_at=(), open_start=False, open_end=False):
    """Curved industrial conduit pipe with smooth Bezier bends, collars & hollow ends."""
    if len(points) < 2:
        return
    smooth = [points[0]]
    for i in range(1, len(points) - 1):
        p_prev, p_cur, p_next = points[i - 1], points[i], points[i + 1]
        v1 = sub(p_prev, p_cur)
        v2 = sub(p_next, p_cur)
        l1 = sqrt(dot(v1, v1))
        l2 = sqrt(dot(v2, v2))
        if l1 < 1e-4 or l2 < 1e-4:
            continue
        d1, d2 = mul(v1, 1.0 / l1), mul(v2, 1.0 / l2)
        if dot(d1, d2) < -0.992:
            smooth.append(p_cur)
            continue
        cut = min(bend_r, l1 * 0.44, l2 * 0.44)
        a_pt = add(p_cur, mul(d1, cut))
        b_pt = add(p_cur, mul(d2, cut))
        for k in range(bend_steps + 1):
            t = k / bend_steps
            u = 1.0 - t
            smooth.append((
                u * u * a_pt[0] + 2 * u * t * p_cur[0] + t * t * b_pt[0],
                u * u * a_pt[1] + 2 * u * t * p_cur[1] + t * t * b_pt[1],
                u * u * a_pt[2] + 2 * u * t * p_cur[2] + t * t * b_pt[2],
            ))
    smooth.append(points[-1])
    dedup = [smooth[0]]
    for pt in smooth[1:]:
        if _dist(pt, dedup[-1]) > 1e-3:
            dedup.append(pt)
    if len(dedup) < 2:
        return
    part.pipe(mat, dedup, r, n)

    if collar_at:
        arc = [0.0]
        for a, b in zip(dedup, dedup[1:]):
            arc.append(arc[-1] + _dist(a, b))
        total = max(1e-5, arc[-1])
        for frac in collar_at:
            target = _clamp(frac, 0.03, 0.97) * total
            for i in range(len(arc) - 1):
                if arc[i] <= target <= arc[i + 1]:
                    span = max(1e-5, arc[i + 1] - arc[i])
                    t = (target - arc[i]) / span
                    pos = _lerp(dedup[i], dedup[i + 1], t)
                    axis = unit(sub(dedup[i + 1], dedup[i]))
                    part.cyl(collar_mat, add(pos, mul(axis, -r * 0.44)),
                             add(pos, mul(axis, r * 0.44)), r * 1.34, n)
                    break

    if open_start:
        axis = unit(sub(dedup[0], dedup[1]))
        p0 = dedup[0]
        part.ring(mat, add(p0, mul(axis, -r * 0.15)), add(p0, mul(axis, r * 0.16)),
                  r * 1.14, r * 0.70, n)
        part.cyl("black", add(p0, mul(axis, -r * 0.10)), add(p0, mul(axis, r * 0.08)), r * 0.72, n)
    if open_end:
        axis = unit(sub(dedup[-1], dedup[-2]))
        p1 = dedup[-1]
        part.ring(mat, add(p1, mul(axis, -r * 0.15)), add(p1, mul(axis, r * 0.16)),
                  r * 1.14, r * 0.70, n)
        part.cyl("black", add(p1, mul(axis, -r * 0.10)), add(p1, mul(axis, r * 0.08)), r * 0.72, n)


def _curved_masonry_wall(part, center_xy, radius, thickness, ang0, ang1,
                         height_fn, course_h, block_arc, rng, z_base=-0.04,
                         bevel=0.09, hole_fn=None, mat_override=None,
                         shell_inset=0.08, tilt_out=0.0, taper_top=0.0, detail=1,
                         rim_warm=False):
    """Build a staggered running-bond arc of carved terracotta blocks with recessed backing shell."""
    cx, cy = center_xy
    span = ang1 - ang0
    if span <= 0.01:
        return
    shell_segs = max(4, int(abs(span * radius) / max(0.55, block_arc * 0.9)))
    for i in range(shell_segs):
        a0 = ang0 + span * i / shell_segs
        a1 = ang0 + span * (i + 1) / shell_segs
        am = 0.5 * (a0 + a1)
        h_seg = min(height_fn(a0), height_fn(am), height_fn(a1)) - 0.18
        if h_seg <= 0.25:
            continue
        if hole_fn and (hole_fn(am, z_base + h_seg * 0.5) or hole_fn(am, z_base + h_seg * 0.85)):
            continue
        r_in = radius - thickness * 0.5 + shell_inset
        r_out = radius + thickness * 0.5 - shell_inset
        z_top = z_base + h_seg
        p_i0 = (cx + r_in * cos(a0), cy + r_in * sin(a0), z_base)
        p_i1 = (cx + r_in * cos(a1), cy + r_in * sin(a1), z_base)
        p_o0 = (cx + r_out * cos(a0), cy + r_out * sin(a0), z_base)
        p_o1 = (cx + r_out * cos(a1), cy + r_out * sin(a1), z_base)
        t_i0 = (p_i0[0] + tilt_out * h_seg * cos(a0), p_i0[1] + tilt_out * h_seg * sin(a0), z_top)
        t_i1 = (p_i1[0] + tilt_out * h_seg * cos(a1), p_i1[1] + tilt_out * h_seg * sin(a1), z_top)
        t_o0 = (p_o0[0] + tilt_out * h_seg * cos(a0), p_o0[1] + tilt_out * h_seg * sin(a0), z_top)
        t_o1 = (p_o1[0] + tilt_out * h_seg * cos(a1), p_o1[1] + tilt_out * h_seg * sin(a1), z_top)
        part.face("pole_rust", [p_o0, p_o1, t_o1, t_o0])
        part.face("pole_rust", [p_i1, p_i0, t_i0, t_i1])
        part.face("charcoal", [t_i0, t_i1, t_o1, t_o0])

    max_h = max(height_fn(ang0 + span * k / 32) for k in range(33))
    n_courses = max(1, int(max_h / course_h) + 1)
    for c in range(n_courses):
        zc = z_base + (c + 0.5) * course_h
        h_frac = c / max(1, n_courses - 1)
        r_course = radius + tilt_out * (zc - z_base)
        th_c = thickness * (1.0 - taper_top * h_frac)
        n_blocks = max(2, int(round(span * r_course / block_arc)))
        step = span / n_blocks
        stagger = (0.5 * step) if (c % 2 == 1) else 0.0
        for b in range(n_blocks):
            ang = ang0 + (b + 0.5) * step + stagger
            if ang > ang1 + step * 0.15 or ang < ang0 - step * 0.15:
                continue
            h_lim = height_fn(ang)
            if zc - course_h * 0.42 > h_lim:
                continue
            if hole_fn and hole_fn(ang, zc):
                continue
            is_top = zc + course_h * 0.42 > h_lim
            bh = course_h * rng.uniform(0.92, 1.05)
            if is_top:
                bh = max(0.32, h_lim - (zc - course_h * 0.5) + rng.uniform(-0.08, 0.12))
                zc_use = (zc - course_h * 0.5) + bh * 0.5
            else:
                zc_use = zc + rng.uniform(-0.03, 0.03)
            bw = th_c * rng.uniform(0.94, 1.12)
            bl = step * r_course * rng.uniform(0.92, 1.06)
            rr = r_course + rng.uniform(-0.05, 0.05)
            bx = cx + rr * cos(ang)
            by = cy + rr * sin(ang)
            rot = (rng.uniform(-0.05, 0.05), rng.uniform(-0.05, 0.05), ang + rng.uniform(-0.06, 0.06))
            if mat_override:
                mat = mat_override
            elif rim_warm and is_top:
                mat = _rim_stone_mat(rng)
            else:
                mat = _stone_mat(rng, _clamp(zc_use / max(1.0, max_h), 0.0, 1.0))
            _carved_block(part, mat, (bx, by, zc_use), (bw, bl, bh), rot=rot,
                          bevel=bevel, taper=0.06, jitter=0.05, rng=rng, detail=detail, min_z=-0.05)


def _broken_turbine_casing(part, center, axis, r_out, r_in, length, mat="patina",
                           rng=None, ribs=4):
    """Half-buried ribbed ancient drum/turbine casing with dark hollow interior."""
    u, v = basis(unit(axis))
    w = unit(axis)
    p0 = add(center, mul(w, -length * 0.5))
    p1 = add(center, mul(w, length * 0.5))
    part.ring(mat, p0, p1, r_out, r_in, 12)
    part.cyl("black", add(center, mul(w, -length * 0.36)), add(center, mul(w, length * 0.36)), r_in * 0.98, 10)
    for k in range(ribs):
        ang = k * tau / ribs + (rng.uniform(-0.1, 0.1) if rng else 0.0)
        dr = add(mul(u, cos(ang)), mul(v, sin(ang)))
        pos = add(center, mul(dr, r_out * 0.98))
        part.box("patina" if k % 2 == 0 else "rustic_sienna", pos, (0.09, 0.09, length * 0.85),
                 rot=(0.0, 0.0, ang))
    for end_s in (-1, 1):
        ep = add(center, mul(w, end_s * length * 0.48))
        for k in range(6):
            ang = k * tau / 6
            dr = add(mul(u, cos(ang)), mul(v, sin(ang)))
            bp = add(ep, mul(dr, (r_out + r_in) * 0.5))
            part.cyl("tarnish", add(bp, mul(w, -0.04)), add(bp, mul(w, 0.04)), 0.045, 5)


def _rubble_scatter(part, cx, cy, count, r_min, r_max, size_range, rng,
                    ang0=0.0, ang1=tau, z_base=0.0, detail=0):
    """Scatter grounded weathered terracotta masonry fragments & shards."""
    for _ in range(count):
        ang = rng.uniform(ang0, ang1)
        rr = rng.uniform(r_min, r_max)
        s = rng.uniform(*size_range)
        sx = s * rng.uniform(0.75, 1.45)
        sy = s * rng.uniform(0.65, 1.35)
        sz = s * rng.uniform(0.42, 0.88)
        px = cx + rr * cos(ang)
        py = cy + rr * sin(ang)
        pz = z_base + sz * rng.uniform(0.32, 0.48)
        rot = (rng.uniform(-0.26, 0.26), rng.uniform(-0.26, 0.26), rng.uniform(0, tau))
        mat = _stone_mat(rng, rng.uniform(0.10, 0.72))
        _carved_block(part, mat, (px, py, pz), (sx, sy, sz), rot=rot,
                      bevel=min(0.06, s * 0.2), jitter=0.14, rng=rng, detail=detail, min_z=-0.05)


# ---------------------------------------------------------------------------
# 1. fulgoran-ruin-vault (budget 20,000, ~14.2 x 12.2 x 5.9, static body)
# ---------------------------------------------------------------------------

def build_fulgoran_ruin_vault(profile="zenith"):
    """Giant sunken terracotta masonry vault pit, NW arch, leaning east tower & front-right silo."""
    rng = random.Random(23001)
    m = Model("fulgoran-ruin-vault")
    b = m.body

    # Deep shadowed crater pit floor — kept strictly dark inside central pit!
    b.cyl("black", (-1.05, -0.55, -0.05), (-1.05, -0.55, 0.22), 3.65, 20)
    b.cyl("charcoal", (-1.05, -0.55, 0.14), (-1.05, -0.55, 0.30), 2.85, 18)
    # Recessed lower floor pads under outer west chamber & east terrace only
    b.cyl("rustic_sienna", (-3.55, 1.35, -0.05), (-3.55, 1.35, 0.46), 2.25, 12)
    b.cyl("pole_rust", (3.75, 0.45, -0.05), (3.75, 0.45, 0.62), 2.45, 14)
    # Low shadowed rubble inside pit floor
    _rubble_scatter(b, -1.05, -0.55, 14, 0.4, 2.35, (0.32, 0.72), rng, z_base=0.16, detail=0)

    # Central massive circular sunken vault pit wall (center (-1.05, -0.55), r=3.42)
    def pit_height(a):
        na = a % tau
        base = 2.95 + 1.15 * sin(na - 0.15)
        if radians(60) <= na <= radians(130):
            base += 0.55
        if radians(200) <= na <= radians(310):
            base -= 0.78
        if radians(315) <= na <= radians(360) or na <= radians(25):
            base -= 0.55
        return max(1.15, base + 0.26 * sin(na * 4.7 + 0.6))

    def pit_hole(a, z):
        na = a % tau
        if radians(124) <= na <= radians(166) and z < 2.20:
            return z < 2.15 - 1.25 * ((na - radians(145)) / radians(22)) ** 2
        return False

    _curved_masonry_wall(
        b, (-1.05, -0.55), 3.42, 1.05, radians(0), tau - radians(2),
        pit_height, course_h=0.66, block_arc=1.32, rng=rng,
        z_base=-0.04, bevel=0.11, hole_fn=pit_hole, taper_top=0.10, detail=1, rim_warm=True,
    )

    # Recessed dark archway chamber pocket tucked behind the outer curve of NW jambs
    b.box("black", (-4.18, 1.68, 1.10), (1.05, 1.95, 2.25), rot=(0, 0, radians(145)))
    for ang_j in (radians(124), radians(166)):
        jx, jy = -1.05 + 3.22 * cos(ang_j), -0.55 + 3.22 * sin(ang_j)
        _carved_block(b, "rustic_terracotta", (jx, jy, 1.08), (0.66, 0.58, 2.22),
                      rot=(0, 0, ang_j), bevel=0.07, rng=rng, min_z=-0.05)

    # Prominent curved blue-slate steel conduit pipe sweeping across inner pit wall & down
    _smooth_pipe(
        b, "fulgora_blue",
        [
            (0.95, 1.15, 2.55),
            (0.25, 1.65, 2.25),
            (-0.70, 1.55, 2.02),
            (-1.25, 0.65, 1.30),
            (-1.35, -0.55, 0.22),
        ],
        0.17, n=8, bend_r=0.38, collar_mat="patina", collar_at=(0.24, 0.52, 0.78),
        open_start=True,
    )
    _smooth_pipe(
        b, "pylon_steel",
        [(1.75, -0.45, 1.65), (1.15, -0.60, 1.82), (0.72, -0.92, 1.30)],
        0.12, n=7, bend_r=0.22, collar_mat="iron", collar_at=(0.55,), open_end=True,
    )

    # Outer West / NW sweeping terracotta buttress wall & high broken arch bridge!
    def west_height(a):
        na = a % tau
        if radians(115) <= na <= radians(205):
            t = (na - radians(115)) / radians(90)
            return 2.65 + 2.75 * sin(pi * t)
        if radians(205) < na <= radians(248):
            return max(1.1, 2.65 - (na - radians(205)) * 2.1)
        return 3.1

    def west_hole(a, z):
        na = a % tau
        if radians(130) <= na <= radians(190):
            t = (na - radians(160)) / radians(30)
            arch_top = 3.85 - 1.95 * t * t
            return 0.65 < z < arch_top
        return False

    _curved_masonry_wall(
        b, (-2.65, 0.85), 4.25, 0.92, radians(108), radians(248),
        west_height, course_h=0.68, block_arc=1.28, rng=rng,
        z_base=-0.04, bevel=0.10, hole_fn=west_hole, tilt_out=-0.08, taper_top=0.14,
        detail=1, rim_warm=True,
    )
    for k in range(11):
        t = k / 10.0
        ang = radians(124 + t * 72)
        rr = 3.92
        vz = 3.45 + 1.90 * sin(pi * t)
        vx = -2.65 + rr * cos(ang)
        vy = 0.85 + rr * sin(ang)
        tilt = (t - 0.5) * 0.65
        _carved_block(
            b, _rim_stone_mat(rng), (vx, vy, vz),
            (0.92, 0.98, 0.68),
            rot=(0.0, tilt * cos(ang), ang), bevel=0.10, rng=rng, min_z=-0.05,
        )
    # Thin sagging ancient cable hanging beneath NW arch window
    _smooth_pipe(
        b, "rustic_sienna",
        [(-5.65, 3.05, 4.10), (-5.20, 2.25, 3.35), (-4.75, 1.35, 3.05), (-4.25, 0.55, 3.32)],
        0.045, n=5, bend_r=0.25,
    )
    # Weathered ancient canister boiler tucked along NW rim saddle
    b.cyl("patina", (-2.6, 4.05, 2.75), (-2.6, 4.05, 4.05), 0.52, 10, r2=0.40)
    b.cyl("patina", (-2.6, 4.05, 4.05), (-2.6, 4.05, 4.55), 0.34, 10, r2=0.22)
    b.ring("tarnish", (-2.6, 4.05, 3.45), (-2.6, 4.05, 3.58), 0.55, 0.44, 10)
    b.cyl("black", (-2.42, 3.63, 3.38), (-2.42, 3.50, 3.38), 0.14, 6)

    # Cohesive rear North (+Y) broken rampart wall tying NW arch to NE bastion & tower!
    _curved_masonry_wall(
        b, (0.05, 1.15), 3.65, 0.98, radians(42), radians(128),
        lambda a: 2.35 + 1.45 * max(0.0, sin((a - radians(48)) * 2.1)),
        course_h=0.68, block_arc=1.32, rng=rng,
        z_base=-0.04, bevel=0.10, taper_top=0.10, detail=1, rim_warm=True,
    )
    # Iconic North-East bastion pylon peaking around (0.95, 4.75, 5.45)
    for cx_b, cy_b, h_b, w_b in (
        (0.95, 4.65, 5.35, 1.45),
        (2.35, 4.15, 3.20, 1.32),
        (3.45, 3.55, 2.40, 1.28),
    ):
        nc = max(2, int(h_b / 0.70))
        for c in range(nc):
            zc = -0.04 + (c + 0.5) * 0.70
            sc = 1.0 - 0.12 * (c / max(1, nc))
            mat = _rim_stone_mat(rng) if c == nc - 1 else _stone_mat(rng, c / max(1, nc))
            _carved_block(
                b, mat,
                (cx_b + rng.uniform(-0.12, 0.12), cy_b + rng.uniform(-0.12, 0.12), zc),
                (w_b * sc, w_b * 0.92 * sc, 0.74),
                rot=(rng.uniform(-0.06, 0.06), rng.uniform(-0.06, 0.06), rng.uniform(-0.16, 0.16)),
                bevel=0.10, rng=rng, min_z=-0.05,
            )

    # East (+X) raised curved stone terrace wall supporting manifold & tall leaning tower
    _curved_masonry_wall(
        b, (3.45, -0.35), 2.55, 1.15, radians(-78), radians(115),
        lambda a: 2.42 + 0.62 * sin(a * 2.0 + 0.4),
        course_h=0.66, block_arc=1.24, rng=rng,
        z_base=-0.04, bevel=0.10, taper_top=0.06, detail=1, rim_warm=True,
    )
    for tx, ty, tz, sx, sy in (
        (4.15, 0.55, 2.18, 2.4, 2.6),
        (4.55, -1.05, 1.88, 2.1, 2.1),
        (3.85, 2.15, 2.35, 2.1, 2.0),
    ):
        _carved_block(b, "rustic_terracotta", (tx, ty, tz), (sx, sy, 0.55), bevel=0.10, rng=rng, min_z=-0.05)

    # Tall leaning curved terracotta tower/chimney on East-North-East flank (z -> 5.88)
    tower_pts = [
        (5.45, 2.15, 0.0, 1.38),
        (5.40, 2.20, 1.05, 1.32),
        (5.32, 2.24, 2.10, 1.24),
        (5.26, 2.28, 3.15, 1.16),
        (5.18, 2.32, 4.10, 1.12),
        (4.92, 2.35, 4.92, 1.16),
        (4.42, 2.36, 5.48, 1.10),
    ]
    for idx in range(len(tower_pts)):
        tx, ty, tz, tr = tower_pts[idx]
        ring_n = 6 if idx < 5 else 5
        for k in range(ring_n):
            ang = k * tau / ring_n + idx * 0.45
            bx = tx + tr * 0.58 * cos(ang)
            by = ty + tr * 0.58 * sin(ang)
            mat = _rim_stone_mat(rng) if idx >= 5 else _stone_mat(rng, tz / 5.8)
            _carved_block(
                b, mat, (bx, by, tz + 0.36), (0.94, 0.94, 0.78),
                rot=(rng.uniform(-0.06, 0.06), -0.16 if idx >= 4 else 0.0, ang),
                bevel=0.10, rng=rng, min_z=-0.05,
            )
    for a_p, b_p in zip(tower_pts[:-1], tower_pts[1:]):
        b.cyl("pole_rust", a_p[:3], b_p[:3], min(a_p[3], b_p[3]) * 0.62, 10)
    _carved_block(b, "pole_rust", (4.55, 2.36, 5.56), (1.82, 1.56, 0.64),
                  rot=(0.05, -0.10, 0.14), bevel=0.10, rng=rng, min_z=-0.05)

    # Three-port recessed ancient industrial manifold frame on east terrace
    mf_x, mf_y, mf_z = 4.65, -0.78, 2.18
    b.box("patina", (mf_x, mf_y, mf_z), (1.28, 2.02, 0.42), bevel=0.06, rot=(0, 0, radians(14)))
    b.box("patina", (mf_x, mf_y, mf_z + 0.16), (1.06, 1.82, 0.18), rot=(0, 0, radians(14)))
    for off in (-0.56, 0.0, 0.56):
        ox = mf_x - off * sin(radians(14))
        oy = mf_y + off * cos(radians(14))
        b.ring("tarnish", (ox, oy, mf_z + 0.12), (ox, oy, mf_z + 0.38), 0.28, 0.19, 10)
        b.cyl("black", (ox, oy, mf_z + 0.08), (ox, oy, mf_z + 0.30), 0.19, 10)
    _smooth_pipe(
        b, "pylon_steel",
        [(3.25, 2.55, 2.65), (3.85, 1.65, 2.58), (4.45, 0.62, 2.55), (4.92, 0.25, 2.40)],
        0.09, n=6, bend_r=0.20, collar_mat="iron", collar_at=(0.45,),
    )
    _smooth_pipe(
        b, "patina",
        [(2.65, 2.05, 2.60), (2.95, 2.95, 2.75), (3.85, 3.20, 2.55)],
        0.075, n=6, bend_r=0.18,
    )

    # Front-Right (+X, -Y) tall bulbous riveted ancient silo/boiler drum (non-striped!)
    sx, sy = 3.55, -3.55
    for k in range(8):
        ang = k * tau / 8
        _carved_block(b, _stone_mat(rng, 0.32),
                      (sx + 1.05 * cos(ang), sy + 1.05 * sin(ang), 0.38),
                      (0.95, 0.92, 0.80), rot=(0, 0, ang), bevel=0.10, rng=rng, min_z=-0.05)
    b.cyl("pole_rust", (sx, sy, -0.04), (sx, sy, 0.86), 1.32, 12)
    b.cyl("patina", (sx, sy, 0.72), (sx, sy, 1.08), 1.02, 14, r2=1.08)
    for k in range(8):
        ang = k * tau / 8
        b.box("iron", (sx + 1.04 * cos(ang), sy + 1.04 * sin(ang), 0.90), (0.12, 0.14, 0.42), rot=(0, 0, ang))
    b.cyl("rustic_sienna", (sx, sy, 1.08), (sx, sy, 1.94), 1.08, 16, r2=1.04)
    b.ring("patina", (sx, sy, 1.90), (sx, sy, 2.04), 1.11, 0.94, 16)
    b.cyl("tarnish", (sx, sy, 2.04), (sx, sy, 2.94), 1.04, 16, r2=0.86)
    b.ring("patina", (sx, sy, 2.90), (sx, sy, 3.04), 0.92, 0.76, 16)
    b.cyl("rustic_sienna", (sx, sy, 3.04), (sx, sy, 3.78), 0.86, 14, r2=0.50)
    _smooth_ellipsoid(b, "patina", (sx, sy, 3.84), 0.48, segs=12, rings=6, scale=(1.0, 1.0, 0.65))
    b.cyl("patina", (sx - 0.65, sy - 0.58, 2.72), (sx - 0.98, sy - 0.88, 2.78), 0.30, 10)
    b.cyl("black", (sx - 0.88, sy - 0.78, 2.76), (sx - 1.02, sy - 0.92, 2.80), 0.18, 8)
    _smooth_pipe(
        b, "pylon_steel",
        [(sx + 0.18, sy - 0.25, 4.02), (sx + 0.45, sy - 0.35, 4.58),
         (sx + 0.98, sy - 0.20, 4.42), (sx + 0.92, sy - 0.12, 2.95)],
        0.16, n=8, bend_r=0.25, collar_mat="patina", collar_at=(0.25, 0.65),
    )
    _smooth_pipe(
        b, "fulgora_blue",
        [(sx + 0.82, sy + 0.18, 2.00), (sx + 1.52, sy + 0.05, 1.72),
         (sx + 1.68, sy - 0.48, 0.95), (sx + 1.32, sy - 0.95, 0.42)],
        0.17, n=8, bend_r=0.28, collar_mat="patina", collar_at=(0.40, 0.75),
    )
    _smooth_pipe(b, "rustic_sienna", [(1.78, -3.15, 1.35), (1.78, -3.15, 2.95)], 0.24, n=10, open_end=True)
    _broken_turbine_casing(b, (2.25, -3.72, 1.48), (0.85, 0.2, 0.3), 0.42, 0.22, 0.88, "patina", rng, ribs=3)
    _smooth_pipe(
        b, "pylon_steel",
        [(1.45, -4.45, 0.35), (1.65, -4.55, 0.92), (1.92, -4.35, 1.05)],
        0.12, n=6, bend_r=0.16, open_end=True,
    )

    _curved_masonry_wall(
        b, (1.15, -3.25), 1.45, 0.72, radians(140), radians(340),
        lambda a: 1.85 + 0.35 * sin(a * 2.0), course_h=0.60, block_arc=1.00, rng=rng,
        z_base=-0.04, bevel=0.08, detail=1,
    )

    # Front-Left (-X, -Y) collapsed rubble apron & broken turbine casings
    _rubble_scatter(b, -4.55, -3.35, 22, 0.3, 2.35, (0.32, 0.78), rng, z_base=0.02, detail=1)
    _rubble_scatter(b, -1.85, -4.25, 12, 0.2, 1.75, (0.28, 0.62), rng, z_base=0.02, detail=0)
    _broken_turbine_casing(b, (-4.95, -4.45, 0.56), (0.15, 0.95, 0.22), 0.64, 0.36, 0.74, "patina", rng)
    _broken_turbine_casing(b, (-3.65, -4.58, 0.42), (0.32, 0.12, 0.94), 0.60, 0.34, 0.60, "tarnish", rng)
    _broken_turbine_casing(b, (-2.85, -4.15, 0.42), (0.85, 0.35, 0.38), 0.42, 0.24, 0.54, "patina", rng, ribs=3)
    _smooth_pipe(
        b, "pylon_steel",
        [(-3.75, -3.72, 0.25), (-3.85, -3.55, 0.95), (-4.18, -3.40, 1.18)],
        0.13, n=7, bend_r=0.20, collar_mat="patina", open_end=True,
    )
    b.box("patina", (-5.05, -2.18, 0.32), (1.32, 0.92, 0.16), rot=(0.18, 0.20, radians(28)))
    for kg in range(4):
        b.box("iron", (-5.38 + kg * 0.25, -2.18, 0.40), (0.08, 0.85, 0.08), rot=(0.18, 0.20, radians(28)))

    # Tight grounded rear rubble skirting hugged right against the north/east walls
    _rubble_scatter(b, 0.65, 4.75, 10, 0.6, 1.55, (0.38, 0.82), rng, ang0=0.1, ang1=pi - 0.1, z_base=0.02, detail=0)
    _rubble_scatter(b, 5.45, 0.45, 10, 0.4, 1.25, (0.38, 0.78), rng, ang0=-1.0, ang1=1.0, z_base=0.02, detail=0)

    _seat_ground(m, -0.05)
    return m


# ---------------------------------------------------------------------------
# 2. fulgoran-ruin-attractor (budget 8,000, ~2.3 x 2.0 x 6.1, static body)
# ---------------------------------------------------------------------------

def build_fulgoran_ruin_attractor(profile="zenith"):
    """Tall ancient Fulgoran lightning-attractor pylon with side conduit pipes & bulbous crown."""
    rng = random.Random(23002)
    m = Model("fulgoran-ruin-attractor")
    b = m.body

    # Tight stepped octagonal terracotta masonry collar base (no star gaps!)
    for k in range(8):
        ang = k * tau / 8
        bx = 0.62 * cos(ang)
        by = 0.62 * sin(ang)
        h_blk = 0.66 + (0.28 if -0.4 < ang < 0.7 else 0.0) + rng.uniform(-0.05, 0.10)
        _carved_block(b, _stone_mat(rng, 0.42), (bx, by, h_blk * 0.5),
                      (0.56, 0.62, h_blk), rot=(0, 0, ang), bevel=0.08, rng=rng, min_z=0.0)
    _carved_block(b, "rustic_terracotta", (0.76, -0.05, 0.58), (0.64, 0.72, 1.16),
                  rot=(0.0, 0.0, 0.12), bevel=0.10, rng=rng, min_z=0.0)
    _carved_block(b, "rustic_sienna", (0.72, -0.04, 1.12), (0.54, 0.62, 0.34),
                  rot=(0.0, 0.0, 0.18), bevel=0.08, rng=rng, min_z=0.0)
    b.cyl("pole_rust", (0.0, 0.0, 0.0), (0.0, 0.0, 0.52), 0.78, 14)

    # Lower/mid riveted dusty oxide/tarnish/verdigris column (smooth, zero stripes!)
    b.cyl("rustic_sienna", (0.0, 0.0, 0.48), (0.0, 0.0, 2.52), 0.57, 18)
    b.cyl("patina", (0.0, 0.0, 0.56), (0.0, 0.0, 0.78), 0.61, 18)
    b.ring("patina", (0.0, 0.0, 1.48), (0.0, 0.0, 1.56), 0.60, 0.52, 18)
    b.ring("patina", (0.0, 0.0, 2.38), (0.0, 0.0, 2.48), 0.60, 0.52, 18)
    for k in range(6):
        ang = k * tau / 6 + 0.35
        b.box("tarnish" if k % 2 == 0 else "patina",
              (0.57 * cos(ang), 0.57 * sin(ang), 1.62), (0.06, 0.07, 1.68), rot=(0, 0, ang))
    for ang_d in (-135, -55, 45, 145):
        ra = radians(ang_d)
        b.beam("patina", (0.50 * cos(ra), 0.50 * sin(ra), 0.72),
               (0.64 * cos(ra), 0.64 * sin(ra), 0.38), 0.12, 0.14, up=Z)

    # Smooth domed shoulder tapering up to narrow ribbed neck
    b.cyl("rustic_sienna", (0.0, 0.0, 2.52), (0.0, 0.0, 2.86), 0.57, 18, r2=0.40)
    b.cyl("patina", (0.0, 0.0, 2.86), (0.0, 0.0, 3.04), 0.40, 16, r2=0.30)
    b.cyl("patina", (0.0, 0.0, 3.04), (0.0, 0.0, 3.52), 0.28, 12)
    for k in range(4):
        ang = k * tau / 4 + 0.4
        b.box("tarnish", (0.31 * cos(ang), 0.31 * sin(ang), 3.28), (0.06, 0.08, 0.44), rot=(0, 0, ang))

    # TWO bold curved slate-grey steel conduit pipes looping down WEST (-X) flank
    _smooth_pipe(
        b, "pylon_steel",
        [(-0.36, -0.10, 1.98), (-0.86, -0.24, 2.24), (-1.00, -0.34, 1.48), (-1.02, -0.38, 0.02)],
        0.108, n=10, bend_r=0.22, collar_mat="iron", collar_at=(0.24, 0.88),
    )
    _smooth_pipe(
        b, "fulgora_blue",
        [(-0.42, -0.22, 1.56), (-0.78, -0.36, 1.44), (-0.84, -0.44, 0.85), (-0.82, -0.48, 0.02)],
        0.098, n=10, bend_r=0.20, collar_mat="patina", collar_at=(0.30, 0.86),
    )
    b.ring("tarnish", (-1.02, -0.38, 0.0), (-1.02, -0.38, 0.14), 0.145, 0.09, 10)
    b.ring("tarnish", (-0.82, -0.48, 0.0), (-0.82, -0.48, 0.12), 0.135, 0.08, 10)

    # East (+X) vertical ribbed conduit post & delicate angled antenna arm with tip ball
    b.cyl("patina", (0.66, -0.04, 1.15), (0.66, -0.04, 2.45), 0.098, 10)
    b.ring("rustic_sienna", (0.66, -0.04, 1.58), (0.66, -0.04, 1.66), 0.128, 0.08, 10)
    b.ring("rustic_sienna", (0.66, -0.04, 2.02), (0.66, -0.04, 2.10), 0.128, 0.08, 10)
    b.cyl("rustic_sienna", (0.58, -0.04, 2.18), (0.98, -0.02, 2.86), 0.030, 6)
    _smooth_ellipsoid(b, "patina", (1.02, -0.02, 2.90), 0.072, segs=8, rings=5)

    # Bulky rounded segmented collar drum turret (z = 3.48 .. 4.30)
    b.cyl("tarnish", (0.0, 0.0, 3.48), (0.0, 0.0, 3.66), 0.56, 16, r2=0.68)
    b.cyl("patina", (0.0, 0.0, 3.66), (0.0, 0.0, 4.14), 0.68, 16)
    b.cyl("tarnish", (0.0, 0.0, 4.14), (0.0, 0.0, 4.30), 0.68, 16, r2=0.56)
    for k in range(6):
        ang = k * tau / 6 - 0.55
        px, py = 0.66 * cos(ang), 0.66 * sin(ang)
        b.box("patina", (px, py, 3.90), (0.09, 0.42, 0.36), rot=(0, 0, ang))
        b.box("tarnish", (0.69 * cos(ang), 0.69 * sin(ang), 3.90), (0.05, 0.30, 0.25), rot=(0, 0, ang))
        b.cyl("rustic_sienna", (0.71 * cos(ang), 0.71 * sin(ang), 3.90),
              (0.75 * cos(ang), 0.75 * sin(ang), 3.90), 0.062, 8)
    # Small tilted circular dish reflector on slender curved stalk off upper-west flank
    _smooth_pipe(
        b, "rustic_sienna",
        [(-0.32, -0.22, 3.32), (-0.70, -0.26, 3.55), (-0.84, -0.20, 4.24)],
        0.028, n=6, bend_r=0.14,
    )
    dish_pos = (-0.88, -0.18, 4.32)
    b.cyl("patina", dish_pos, (-0.98, -0.22, 4.40), 0.24, 12, r2=0.18)
    b.ring("pylon_steel", (-0.96, -0.21, 4.38), (-1.01, -0.23, 4.42), 0.24, 0.16, 12)
    b.cyl("tarnish", (-0.99, -0.22, 4.41), (-1.03, -0.24, 4.44), 0.09, 8)

    # Perforated / dimpled conical rose-oxide shroud (clearly visible outward-mounted dark ports!)
    b.cyl("rustic_sienna", (0.0, 0.0, 4.26), (0.0, 0.0, 5.08), 0.49, 20, r2=0.31)
    b.ring("patina", (0.0, 0.0, 4.24), (0.0, 0.0, 4.32), 0.52, 0.42, 18)
    for zr, cnt, phase in ((4.44, 10, 0.0), (4.67, 9, 0.35), (4.90, 8, 0.12)):
        t = (zr - 4.26) / (5.08 - 4.26)
        r_surf = 0.49 + (0.31 - 0.49) * t
        for k in range(cnt):
            ang = phase + k * tau / cnt
            ca, sa = cos(ang), sin(ang)
            # Slightly proud dark recessed port discs flush along cone slope so they never Z-occlude
            p_in = ((r_surf - 0.015) * ca, (r_surf - 0.015) * sa, zr - 0.003)
            p_out = ((r_surf + 0.022) * ca, (r_surf + 0.022) * sa, zr + 0.005)
            b.cyl("black", p_in, p_out, 0.044, 7)

    # Smooth bulbous dusty terracotta/bronze spherical finial bulb at crown (zero stripes!)
    b.ring("patina", (0.0, 0.0, 5.04), (0.0, 0.0, 5.14), 0.34, 0.24, 16)
    _smooth_ellipsoid(b, "rustic_sienna", (0.0, 0.0, 5.58), 0.50, segs=24, rings=16, scale=(0.98, 0.98, 1.02))
    b.ring("patina", (0.0, 0.0, 5.11), (0.0, 0.0, 5.16), 0.30, 0.22, 14)

    _seat_ground(m, 0.0)
    return m


# ---------------------------------------------------------------------------
# 3. fulgoran-ruin-stonehenge (budget 8,000, ~3.2 x 6.2 x 5.1, static body)
# ---------------------------------------------------------------------------

def build_fulgoran_ruin_stonehenge(profile="zenith"):
    """Leaning monolithic terracotta slab megalith with girder harness, bent pipes & cone nose."""
    rng = random.Random(23003)
    m = Model("fulgoran-ruin-stonehenge")
    b = m.body

    lean = -0.18
    for c in range(5):
        zc = 0.42 + c * 0.78
        yc = 0.72 + (zc - 0.42) * (-lean)
        w_core = 2.55 - 0.06 * c
        b.box("pole_rust", (0.0, yc, zc), (w_core, 1.32, 0.80), rot=(lean, 0.0, 0.0))

    course_hs = (0.86, 0.82, 0.78, 0.78, 0.76)
    z_acc = 0.0
    for c, ch in enumerate(course_hs):
        zc = z_acc + ch * 0.5
        z_acc += ch
        yc = 0.72 + (zc - 0.42) * (-lean)
        row_w = 2.98 - c * 0.10
        bw = row_w / 3
        stagger = rng.uniform(-0.10, 0.10) if c % 2 == 1 else 0.0
        for i in range(3):
            bx = -row_w * 0.5 + (i + 0.5) * bw + stagger
            h_var = ch * (1.06 if (c == 4 and i == 1) else rng.uniform(0.95, 1.04))
            bd = rng.uniform(1.62, 1.88) - c * 0.06
            rot = (lean + rng.uniform(-0.04, 0.04), rng.uniform(-0.04, 0.04), rng.uniform(-0.05, 0.05))
            mat = _rim_stone_mat(rng) if c == 4 else _stone_mat(rng, c / 4.0)
            _carved_block(b, mat, (bx, yc + rng.uniform(-0.07, 0.07), zc),
                          (bw * 1.03, bd, h_var), rot=rot, bevel=0.14, taper=0.05,
                          jitter=0.065, rng=rng, min_z=-0.05)
    _carved_block(b, "rustic_terracotta", (1.22, 1.48, 0.68), (0.88, 1.05, 1.38),
                  rot=(0.12, 0.0, 0.08), bevel=0.11, rng=rng, min_z=-0.05)
    _carved_block(b, "rustic_terracotta", (-1.18, 1.42, 0.62), (0.86, 0.98, 1.24),
                  rot=(0.10, 0.0, -0.10), bevel=0.11, rng=rng, min_z=-0.05)

    # Beefier oxidized verdigris/patina girder harness bolted onto SOUTH (-Y) face
    for sx in (-0.82, 0.72):
        b.beam("patina", (sx, -0.28, 0.45), (sx * 0.94, 0.20, 3.08), 0.22, 0.24, up=Y)
        b.beam("patina", (sx, -0.35, 0.45), (sx * 0.94, 0.13, 3.08), 0.10, 0.14, up=Y)
    b.box("patina", (-0.04, -0.10, 2.02), (2.02, 0.26, 0.36), rot=(lean, 0.0, 0.04), bevel=0.04)
    b.box("rustic_sienna", (-0.04, -0.21, 2.02), (1.86, 0.10, 0.18), rot=(lean, 0.0, 0.04))
    b.beam("patina", (-0.78, -0.24, 1.15), (0.68, -0.02, 1.98), 0.11, 0.13, up=Y)
    for rx in (-0.72, -0.36, 0.0, 0.36, 0.64):
        b.cyl("tarnish", (rx, -0.23, 2.02), (rx, -0.30, 2.02), 0.048, 6)

    # Lower protruding oxidized thruster/manifold cone jutting SOUTH (-Y) (non-striped!)
    cone_pts = [
        (-0.22, -0.28, 0.92, 0.68),
        (-0.26, -0.95, 0.72, 0.56),
        (-0.30, -1.52, 0.54, 0.38),
        (-0.32, -1.94, 0.42, 0.22),
    ]
    cone_mats = ("patina", "rustic_sienna", "patina")
    for idx, (a, c) in enumerate(zip(cone_pts[:-1], cone_pts[1:])):
        b.cyl(cone_mats[idx], a[:3], c[:3], a[3], 14, r2=c[3])
    b.ring("patina", (-0.28, -1.16, 0.65), (-0.29, -1.30, 0.60), 0.54, 0.42, 14)
    b.ring("tarnish", (-0.24, -0.58, 0.83), (-0.25, -0.70, 0.79), 0.67, 0.54, 14)
    _smooth_ellipsoid(b, "patina", (-0.33, -2.02, 0.38), 0.22, segs=10, rings=6)

    # Protruding bent slate-steel pipes emerging from lower cone nose
    _smooth_pipe(
        b, "pylon_steel",
        [(-0.75, -0.72, 0.88), (-1.18, -0.92, 0.86), (-1.42, -1.08, 0.58)],
        0.095, n=8, bend_r=0.16, collar_mat="iron", collar_at=(0.45,), open_end=True,
    )
    _smooth_pipe(
        b, "fulgora_blue",
        [(-0.26, -1.02, 1.05), (-0.26, -1.12, 1.48), (-0.26, -1.14, 1.66)],
        0.09, n=8, bend_r=0.16, collar_mat="patina", open_end=True,
    )
    _smooth_pipe(
        b, "pylon_steel",
        [(0.24, -0.76, 0.82), (0.68, -1.06, 0.84), (1.18, -1.26, 0.72)],
        0.10, n=8, bend_r=0.18, collar_mat="patina", collar_at=(0.42, 0.78), open_end=True,
    )

    _smooth_pipe(
        b, "pylon_steel",
        [(-0.98, -0.18, 2.70), (-0.20, -0.18, 2.66), (0.76, -0.16, 2.52), (1.38, -0.58, 2.02)],
        0.118, n=8, bend_r=0.22, collar_mat="iron", collar_at=(0.28, 0.62), open_end=True,
    )

    # TWO iconic tall curved slate-steel pipes towering past monolith crest
    _smooth_pipe(
        b, "pylon_steel",
        [(-0.78, -0.22, 1.98), (-0.82, -0.02, 3.25), (-0.70, 0.25, 4.40), (-0.36, 0.36, 5.04)],
        0.128, n=10, bend_r=0.35, collar_mat="patina", collar_at=(0.25, 0.58), open_end=True,
    )
    _smooth_pipe(
        b, "fulgora_blue",
        [(0.72, -0.18, 2.02), (0.74, 0.08, 3.35), (0.66, 0.06, 4.28), (0.28, -0.45, 4.44), (0.14, -0.86, 3.90)],
        0.132, n=10, bend_r=0.28, collar_mat="patina", collar_at=(0.28, 0.62), open_end=True,
    )

    _rubble_scatter(b, -0.2, -0.4, 14, 0.6, 1.75, (0.22, 0.48), rng, z_base=0.02, detail=0)
    _seat_ground(m, -0.05)
    return m


# ---------------------------------------------------------------------------
# 4. fulgoran-ruin-colossal (budget 8,000, ~12.0 x 8.6 x 2.8, static body)
# ---------------------------------------------------------------------------

def build_fulgoran_ruin_colossal(profile="zenith"):
    """Collapsed sloped dome field of tightly fitted terracotta slabs & toppled colonnade arches."""
    rng = random.Random(23004)
    m = Model("fulgoran-ruin-colossal")
    b = m.body

    # Solid dark recessed under-mound core beneath the fitted slabs
    _smooth_ellipsoid(b, "pole_rust", (-1.15, 0.35, 0.02), 1.0, segs=16, rings=7,
                      scale=(3.50, 2.70, 1.55), z_clip=-0.04)
    b.cyl("black", (-1.15, 0.35, -0.04), (-1.15, 0.35, 0.22), 3.60, 16)

    # Staggered tightly-fitted curved flagstone dome slabs (organic ancient paving read!)
    nx, ny = 6, 5
    for iy in range(ny):
        v = (iy / (ny - 1)) * 2.0 - 1.0
        stagger = 0.48 if (iy % 2 == 1) else 0.0
        for ix in range(nx):
            u = (ix / (nx - 1)) * 2.0 - 1.0
            cx_s = -1.15 + u * 3.05 + stagger + rng.uniform(-0.14, 0.14)
            cy_s = 0.28 + v * 2.38 + rng.uniform(-0.12, 0.12)
            rr = sqrt(((cx_s + 1.15) / 3.65) ** 2 + ((cy_s - 0.28) / 2.95) ** 2)
            if rr > 1.08:
                continue
            if ix == 0 and iy == 0:
                continue
            h_dome = max(0.45, 2.48 * (1.0 - 0.56 * rr * rr) - 0.22 * v + 0.16 * sin(u * 2.2))
            if ix == 3 and iy == 2:
                # Subtle recessed dark socket hole flush inside dome crest (never sticking out!)
                b.cyl("black", (cx_s, cy_s, 0.40), (cx_s, cy_s, h_dome - 0.42), 0.48, 8)
                continue
            tilt_x = v * 0.24 + rng.uniform(-0.07, 0.07)
            tilt_y = -u * 0.22 + rng.uniform(-0.07, 0.07)
            sw = rng.uniform(1.38, 1.66)
            sl = rng.uniform(1.26, 1.56)
            sh = rng.uniform(0.68, 0.92)
            mat = _rim_stone_mat(rng) if h_dome > 2.05 else _stone_mat(rng, _clamp(h_dome / 2.6, 0.0, 1.0))
            _carved_block(
                b, mat,
                (cx_s, cy_s, max(0.32, h_dome - sh * 0.44)),
                (sw, sl, sh),
                rot=(tilt_x, tilt_y, rng.uniform(-0.14, 0.14)),
                bevel=0.14, taper=0.05, jitter=0.065, rng=rng, detail=1, min_z=-0.05,
            )

    # Curved broken outer western masonry wall rim curling around SW -> NW
    _curved_masonry_wall(
        b, (-1.85, 0.55), 3.35, 0.72, radians(108), radians(232),
        lambda a: 1.05 + 0.48 * sin(a * 2.5 + 0.3), course_h=0.52, block_arc=0.88, rng=rng,
        z_base=-0.04, bevel=0.08, detail=1, rim_warm=True,
    )

    # Iconic foreground curved slate-steel pipe emerging from lower-left dome crack & sweeping SE
    _smooth_pipe(
        b, "pylon_steel",
        [(-2.55, -0.35, 2.38), (-3.25, -1.48, 1.96), (-2.85, -2.58, 1.38), (-1.22, -3.05, 0.72)],
        0.18, n=8, bend_r=0.32, collar_mat="patina", collar_at=(0.24, 0.55, 0.80),
        open_start=True,
    )
    _broken_turbine_casing(b, (-2.68, -2.05, 0.38), (0.12, 0.25, 0.96), 0.56, 0.32, 0.55, "patina", rng, ribs=3)
    _smooth_pipe(
        b, "rustic_sienna",
        [(-3.65, 1.85, 0.45), (-3.45, 2.25, 1.22), (-2.95, 2.15, 0.88)],
        0.12, n=7, bend_r=0.22,
    )

    # Bolder corroded verdigris/patina/oxide turbine & girder cluster jutting from East edge
    b.cyl("patina", (1.45, 0.15, 0.72), (3.55, -0.45, 0.86), 0.58, 12, r2=0.44)
    b.ring("rustic_sienna", (2.05, -0.02, 0.76), (2.28, -0.08, 0.78), 0.64, 0.46, 12)
    b.ring("patina", (2.82, -0.25, 0.82), (3.02, -0.31, 0.84), 0.56, 0.40, 12)
    for off_y in (-0.42, 0.28):
        b.beam("patina", (1.95, off_y + 0.1, 0.92), (4.02, off_y - 0.58, 0.58), 0.18, 0.20, up=Z)
    _smooth_pipe(
        b, "fulgora_blue",
        [(2.55, -0.45, 0.86), (3.25, -0.82, 1.32), (3.88, -0.68, 0.68)],
        0.12, n=7, bend_r=0.20, open_end=True,
    )
    _smooth_pipe(
        b, "pylon_steel",
        [(3.25, -0.35, 0.88), (4.15, -0.58, 1.18), (4.48, -0.92, 0.46)],
        0.11, n=7, bend_r=0.18, open_end=True,
    )

    # Toppled shattered terracotta colonnade arcade piers along front-right (+X, -Y)
    arcade_origin = (2.35, -2.55)
    for k in range(3):
        px = arcade_origin[0] + k * 1.56
        py = arcade_origin[1] - k * 0.26
        _carved_block(b, "rustic_terracotta" if k != 1 else "rustic_sienna",
                      (px, py - 0.35, 0.36), (1.02, 1.88, 0.72),
                      rot=(0.12, 0.04, radians(-12)), bevel=0.10, rng=rng, min_z=-0.05)
        _carved_block(b, "rustic_terracotta", (px + 0.12, py + 0.55, 0.44), (0.94, 0.72, 0.80),
                      rot=(0.08, -0.05, radians(-12)), bevel=0.09, rng=rng, min_z=-0.05)
    _carved_block(b, "rustic_terracotta", (3.92, -2.00, 0.46), (4.48, 0.82, 0.72),
                  rot=(0.10, 0.03, radians(-12)), bevel=0.10, rng=rng, min_z=-0.05)

    # Detached small curved oxidized pipe debris lying north-east (non-striped!)
    _smooth_pipe(b, "rustic_sienna", [(0.85, 3.05, 0.22), (1.72, 3.08, 0.24)], 0.16, n=8, open_end=True)
    _broken_turbine_casing(b, (2.42, 2.95, 0.32), (0.2, 0.3, 0.94), 0.44, 0.26, 0.34, "patina", rng, ribs=2)

    _rubble_scatter(b, -3.55, -2.35, 32, 0.2, 2.35, (0.18, 0.48), rng, z_base=0.02, detail=0)
    _rubble_scatter(b, -0.65, -2.65, 16, 0.2, 1.65, (0.16, 0.42), rng, z_base=0.02, detail=0)
    _rubble_scatter(b, -1.25, 3.15, 10, 0.4, 1.95, (0.35, 0.70), rng, ang0=0.4, ang1=2.6, z_base=0.02, detail=0)

    _seat_ground(m, -0.05)
    return m


# ---------------------------------------------------------------------------
# 5. fulgoran-ruin-huge (budget 8,000, ~6.3 x 6.4 x 3.8, static body)
# ---------------------------------------------------------------------------

def build_fulgoran_ruin_huge(profile="zenith"):
    """Circular broken-rim terracotta crater well cradling oxidized curved armor plates & bent pipes."""
    rng = random.Random(23005)
    m = Model("fulgoran-ruin-huge")
    b = m.body

    # Deep dark recessed crater bowl floor (lower so hull looks deeply cradled!)
    b.cyl("black", (0.0, 0.0, -0.05), (0.0, 0.0, 0.28), 2.55, 18)
    b.cyl("pole_rust", (0.0, 0.0, -0.05), (0.0, 0.0, 0.44), 2.92, 18, r2=2.62)

    # Circular broken-rim terracotta masonry wall ring — tallest on W/NW, lower eroded curb front/E
    def huge_height(a):
        na = a % tau
        if radians(95) <= na <= radians(225):
            t = (na - radians(95)) / radians(130)
            return 1.80 + 1.86 * sin(pi * t) + 0.20 * sin(na * 6.5)
        if radians(312) <= na <= radians(348):
            return 0.68  # broken SE notch
        return 1.08 + 0.32 * sin(na * 3.0 + 0.5)

    _curved_masonry_wall(
        b, (-0.08, 0.08), 2.46, 0.88, 0.0, tau - radians(3),
        huge_height, course_h=0.58, block_arc=0.95, rng=rng,
        z_base=-0.04, bevel=0.10, taper_top=0.10, detail=1, rim_warm=True,
    )

    # Jagged crown boulders piled atop the NW wall crest (reaching z ~ 3.74)
    for ang_d, z_top, sz in (
        (126, 3.55, (0.72, 0.78, 0.76)),
        (142, 3.38, (0.82, 0.76, 0.70)),
        (158, 3.12, (0.76, 0.68, 0.66)),
        (178, 2.75, (0.74, 0.72, 0.62)),
        (202, 2.38, (0.70, 0.66, 0.58)),
    ):
        ra = radians(ang_d)
        _carved_block(
            b, _rim_stone_mat(rng),
            (-0.08 + 2.42 * cos(ra), 0.08 + 2.42 * sin(ra), z_top - sz[2] * 0.45),
            sz, rot=(rng.uniform(-0.14, 0.14), rng.uniform(-0.14, 0.14), ra),
            bevel=0.10, rng=rng, min_z=-0.05,
        )

    # Cradled tilted segmented oxidized armor hull (smooth non-striped verdigris/oxide/patina!)
    hull_a = (-0.95, 0.88, 1.55)
    hull_b = (1.18, -1.08, 1.05)
    hull_axis = unit(sub(hull_b, hull_a))
    for i in range(5):
        t0 = i / 5.0
        t1 = (i + 0.88) / 5.0
        p0 = _lerp(hull_a, hull_b, t0)
        p1 = _lerp(hull_a, hull_b, t1)
        r_band = 1.18 + 0.34 * sin(pi * (t0 + 0.09))
        mat = ("patina", "rustic_sienna", "patina", "patina", "patina")[i]
        b.cyl(mat, p0, p1, r_band, 16)
        if i < 4:
            pm = _lerp(hull_a, hull_b, (i + 0.94) / 5.0)
            b.cyl("black", _lerp(hull_a, hull_b, t1), add(pm, mul(hull_axis, 0.04)), r_band * 0.92, 14)
    _smooth_ellipsoid(b, "patina", hull_a, 1.12, segs=14, rings=8, scale=(1.0, 1.0, 0.82))
    for t_r, off_ang, mat_r in (
        (0.28, 0.55, "rustic_sienna"),
        (0.46, 0.25, "tarnish"),
        (0.62, -0.35, "patina"),
        (0.78, 0.45, "rustic_sienna"),
    ):
        pc = _lerp(hull_a, hull_b, t_r)
        b.box(mat_r, (pc[0] + 0.22 * cos(off_ang), pc[1] + 0.22 * sin(off_ang), pc[2] + 1.16),
              (0.68, 0.22, 0.28), rot=(0.2, 0.15, radians(-42)))

    # Bold bent ancient slate-steel conduit pipes curling out of hull & rim
    _smooth_pipe(
        b, "pylon_steel",
        [(0.18, 0.65, 2.38), (0.58, 1.48, 2.95), (1.35, 1.72, 2.68)],
        0.165, n=9, bend_r=0.28, collar_mat="patina", collar_at=(0.30,), open_end=True,
    )
    _smooth_pipe(
        b, "fulgora_blue",
        [(-0.08, -0.10, 2.48), (0.04, 0.15, 3.05), (0.34, 0.08, 3.12)],
        0.145, n=8, bend_r=0.20, open_end=True,
    )
    _smooth_pipe(
        b, "pylon_steel",
        [(0.72, -0.78, 1.88), (1.32, -1.25, 2.28), (1.88, -0.82, 2.02), (2.48, -0.12, 2.15)],
        0.18, n=9, bend_r=0.28, collar_mat="patina", collar_at=(0.22, 0.56), open_end=True,
    )
    _smooth_pipe(
        b, "fulgora_blue",
        [(0.45, -1.25, 1.56), (0.48, -1.68, 2.18), (0.35, -1.78, 2.42)],
        0.155, n=8, bend_r=0.20, open_end=True,
    )
    _smooth_pipe(
        b, "pylon_steel",
        [(-1.72, -1.18, 1.38), (-2.38, -1.62, 1.58), (-2.75, -1.78, 0.85)],
        0.155, n=8, bend_r=0.22, collar_mat="iron", open_end=True,
    )

    _rubble_scatter(b, -0.2, -2.55, 8, 0.2, 1.35, (0.28, 0.58), rng, z_base=0.02, detail=0)
    _carved_block(b, "patina", (1.28, -2.62, 0.44), (0.98, 0.82, 0.88),
                  rot=(0.18, -0.14, 0.55), bevel=0.14, rng=rng, min_z=-0.05)
    _carved_block(b, "patina", (-2.68, 1.15, 0.40), (0.86, 0.72, 0.76),
                  rot=(-0.14, 0.18, -0.45), bevel=0.12, rng=rng, min_z=-0.05)

    _seat_ground(m, -0.05)
    return m


# ---------------------------------------------------------------------------
# Validation & CLI entry point
# ---------------------------------------------------------------------------

def _verify_model(m):
    """Validate zero degenerate tris, unit normals, UVs in [0,1], <=16 swatches & budget."""
    tris = 0
    swatches = set()
    names = [p.name for p in m.parts]
    assert len(names) == len(set(names)), f"duplicate part names in {m.name}: {names}"
    for p in m.parts:
        assert p.groups, f"empty part {p.name} in {m.name}"
        for _, (verts, idxs) in p.groups.items():
            tris += len(idxs) // 3
            for i in range(0, len(idxs), 3):
                a, b, c = [verts[k][0] for k in idxs[i:i + 3]]
                n = cross(sub(b, a), sub(c, a))
                assert dot(n, n) > 1e-20, f"degenerate tri in {m.name}/{p.name}"
            for _, n, uv in verts:
                assert abs(dot(n, n) - 1.0) < 1e-4, f"non-unit normal in {m.name}/{p.name}"
                assert all(0.0 <= v <= 1.0 for v in uv), f"bad uv in {m.name}/{p.name}: {uv}"
                swatches.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))
    assert len(swatches) <= 16, f"{m.name} uses {len(swatches)} swatches (>16)"
    budget = BUDGETS.get(m.name, 8000)
    assert tris <= budget, f"{m.name} has {tris} tris (> budget {budget})"
    return tris, len(swatches)


def validate():
    """Build and validate all 5 Fulgora Major Ruins models, returning summary metrics."""
    builders = (
        build_fulgoran_ruin_vault,
        build_fulgoran_ruin_attractor,
        build_fulgoran_ruin_stonehenge,
        build_fulgoran_ruin_colossal,
        build_fulgoran_ruin_huge,
    )
    results = {}
    for fn in builders:
        m = fn()
        tris, sw = _verify_model(m)
        results[m.name] = {"tris": tris, "swatches": sw, "budget": BUDGETS[m.name]}
    return results


def build_all(out_dir=PACK):
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    all_models = [
        build_fulgoran_ruin_vault(),
        build_fulgoran_ruin_attractor(),
        build_fulgoran_ruin_stonehenge(),
        build_fulgoran_ruin_colossal(),
        build_fulgoran_ruin_huge(),
    ]
    for m in all_models:
        tris, sw = _verify_model(m)
        m.save(out_dir / f"{m.name}.glb")
        print(f"{m.name:28s}  {tris:6d} / {BUDGETS[m.name]:5d} tris  {sw:2d} swatches  parts={[p.name for p in m.parts]}")
    print(f"Exported {len(all_models)} GLBs to {out_dir}")


if __name__ == "__main__":
    import sys
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else PACK
    build_all(out)
