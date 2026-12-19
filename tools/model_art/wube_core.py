"""Batch 012 — Wube Core generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched models in Z-up tile space (+X east, +Y north, +Z up):
  - wooden-chest         (1x1, <= 900 tris, timber plank crate, mitered gable lid, iron straps)
  - iron-chest           (1x1, <= 1,000 tris, tapered riveted iron box, recessed lid, bail handle)
  - steel-chest          (1x1, <= 1,100 tris, ribbed steel strongbox, corner armor, brass latch)
  - small-electric-pole  (1x1, <= 1,200 tris, weathered timber pole, exact wires.gd POLE_POINTS)
  - stone-furnace        (2x2, <= 2,800 tris, tapered masonry kiln, south firebox, ember glow)
"""
from math import atan2, cos, radians, sin, sqrt, tau
from pathlib import Path

from forge import Model, O, Z, add, basis, cross, dot, mul, rotate, sub, unit

# Exact Z-up wire attachment points from client/scripts/world/wires.gd POLE_POINTS
# Conversion: godot(x, y, z) = (x, z, -y) -> Z-up (x, -z_g, y_g)
SMALL_POLE_WIRES = {
    "w": (0.02, 0.18, 3.98),
    "r": (0.46, 0.18, 3.98),
    "g": (-0.38, 0.18, 3.98),
}


# ---------------------------------------------------------------------------
# Shared geometry helpers (pure forge + math, <= 16 swatches per model)
# ---------------------------------------------------------------------------

def _frustum_rect(part, mat, z0, z1, x0_min, x0_max, y0_min, y0_max,
                  x1_min, x1_max, y1_min, y1_max, bottom=True, top=True):
    """Axis-aligned tapered rectangular frustum with outward normals."""
    b = [
        (x0_min, y0_min, z0),
        (x0_max, y0_min, z0),
        (x0_max, y0_max, z0),
        (x0_min, y0_max, z0),
    ]
    t = [
        (x1_min, y1_min, z1),
        (x1_max, y1_min, z1),
        (x1_max, y1_max, z1),
        (x1_min, y1_max, z1),
    ]
    for i in range(4):
        j = (i + 1) % 4
        part.face(mat, [b[i], b[j], t[j], t[i]])
    if bottom:
        part.face(mat, [b[3], b[2], b[1], b[0]])
    if top:
        part.face(mat, [t[0], t[1], t[2], t[3]])


def _hollow_frustum_rect(part, mat, z0, z1, ox0, oy0, ix0, iy0, ox1, oy1, ix1, iy1,
                         cap_top=True, cap_bot=False):
    """Tapered square chimney wall (outer frustum + inner flue + rim lip)."""
    bo = [(-ox0, -oy0, z0), (ox0, -oy0, z0), (ox0, oy0, z0), (-ox0, oy0, z0)]
    to = [(-ox1, -oy1, z1), (ox1, -oy1, z1), (ox1, oy1, z1), (-ox1, oy1, z1)]
    bi = [(-ix0, -iy0, z0), (ix0, -iy0, z0), (ix0, iy0, z0), (-ix0, iy0, z0)]
    ti = [(-ix1, -iy1, z1), (ix1, -iy1, z1), (ix1, iy1, z1), (-ix1, iy1, z1)]
    for i in range(4):
        j = (i + 1) % 4
        part.face(mat, [bo[i], bo[j], to[j], to[i]])
        part.face("charcoal", [bi[j], bi[i], ti[i], ti[j]])
        if cap_top:
            part.face(mat, [to[i], to[j], ti[j], ti[i]])
        if cap_bot:
            part.face(mat, [bo[j], bo[i], bi[i], bi[j]])


def _oriented_slab(part, mat, p00, p10, p11, p01, thick, n_hint=None):
    """Quad slab extruded outward along its face normal (skipping hidden back face)."""
    e1 = sub(p10, p00)
    e2 = sub(p01, p00)
    n = unit(cross(e1, e2))
    if n_hint is not None and dot(n, n_hint) < 0:
        p00, p10, p11, p01 = p00, p01, p11, p10
        n = mul(n, -1.0)
    q00 = add(p00, mul(n, thick))
    q10 = add(p10, mul(n, thick))
    q11 = add(p11, mul(n, thick))
    q01 = add(p01, mul(n, thick))
    part.face(mat, [q00, q10, q11, q01])
    part.face(mat, [p00, p10, q10, q00])
    part.face(mat, [p10, p11, q11, q10])
    part.face(mat, [p11, p01, q01, q11])
    part.face(mat, [p01, p00, q00, q01])


def _curved_tube(part, mat, pts, r, segs=6):
    """Smooth parallel-transport jumper wire / tube (avoids miter blowups at bends)."""
    tangents = []
    for i in range(len(pts)):
        if i == 0:
            t = sub(pts[1], pts[0])
        elif i == len(pts) - 1:
            t = sub(pts[-1], pts[-2])
        else:
            t = sub(pts[i + 1], pts[i - 1])
        tangents.append(unit(t))
    u, v = basis(tangents[0])
    prev_t = tangents[0]
    rings = []
    for pt, t in zip(pts, tangents):
        axis = cross(prev_t, t)
        al = sqrt(dot(axis, axis))
        if al > 1e-6:
            ang = atan2(al, max(-1.0, min(1.0, dot(prev_t, t))))
            ax = mul(axis, 1.0 / al)
            c, s = cos(ang), sin(ang)
            u = unit(add(add(mul(u, c), mul(cross(ax, u), s)),
                         mul(ax, dot(ax, u) * (1.0 - c))))
            v = unit(cross(t, u))
        prev_t = t
        ring = []
        norms = []
        for s_i in range(segs):
            a = tau * s_i / segs
            d = add(mul(u, cos(a)), mul(v, sin(a)))
            ring.append(add(pt, mul(d, r)))
            norms.append(d)
        rings.append((ring, norms))
    for i in range(len(rings) - 1):
        r0, n0 = rings[i]
        r1, n1 = rings[i + 1]
        for s_i in range(segs):
            sn = (s_i + 1) % segs
            part.face(mat, [r0[s_i], r0[sn], r1[sn], r1[s_i]],
                      [(s_i / segs, 0.0), ((s_i + 1) / segs, 0.0),
                       ((s_i + 1) / segs, 1.0), (s_i / segs, 1.0)],
                      [n0[s_i], n0[sn], n1[sn], n1[s_i]])
    part.face(mat, rings[0][0][::-1])
    part.face(mat, rings[-1][0])


def _quad_curve(p0, p1, p2, steps=8):
    out = []
    for i in range(steps + 1):
        t = i / steps
        u = 1.0 - t
        out.append((
            u * u * p0[0] + 2.0 * u * t * p1[0] + t * t * p2[0],
            u * u * p0[1] + 2.0 * u * t * p1[1] + t * t * p2[1],
            u * u * p0[2] + 2.0 * u * t * p1[2] + t * t * p2[2],
        ))
    return out


def _rivet_hex(part, mat, center, normal, r=0.022, h=0.016, segs=5):
    """Outward-only low-poly rivet cap protruding along normal (no buried back face)."""
    n = unit(normal)
    u, v = basis(n)
    r2 = r * 0.74
    top_c = add(center, mul(n, h))
    bot, top = [], []
    for i in range(segs):
        a = tau * i / segs
        d = add(mul(u, cos(a)), mul(v, sin(a)))
        bot.append(add(center, mul(d, r)))
        top.append(add(top_c, mul(d, r2)))
    for i in range(segs):
        j = (i + 1) % segs
        part.face(mat, [bot[i], bot[j], top[j], top[i]])
    part.face(mat, top)


def _lathe_z(part, mat, x, y, profile, segs=10, cap_bot=True, cap_top=True):
    """Revolve [(z, r), ...] around vertical axis at (x, y) with smooth side normals."""
    rings = []
    n_p = len(profile)
    for k, (z, r) in enumerate(profile):
        if k == 0:
            dz, dr = profile[1][0] - z, profile[1][1] - r
        elif k == n_p - 1:
            dz, dr = z - profile[k - 1][0], r - profile[k - 1][1]
        else:
            dz, dr = profile[k + 1][0] - profile[k - 1][0], profile[k + 1][1] - profile[k - 1][1]
        # Outward radial/vertical normal from tangent (dr, dz) -> (dz, -dr).
        nl = sqrt(dz * dz + dr * dr) or 1.0
        nr, nz = dz / nl, -dr / nl
        ring, norms = [], []
        for s in range(segs):
            a = tau * s / segs
            ca, sa = cos(a), sin(a)
            ring.append((x + r * ca, y + r * sa, z))
            norms.append((nr * ca, nr * sa, nz))
        rings.append((ring, norms))
    for k in range(n_p - 1):
        r0, n0 = rings[k]
        r1, n1 = rings[k + 1]
        v0, v1 = k / (n_p - 1), (k + 1) / (n_p - 1)
        for s in range(segs):
            sn = (s + 1) % segs
            part.face(mat, [r0[s], r0[sn], r1[sn], r1[s]],
                      [(s / segs, v0), ((s + 1) / segs, v0),
                       ((s + 1) / segs, v1), (s / segs, v1)],
                      [n0[s], n0[sn], n1[sn], n1[s]])
    if cap_bot and profile[0][1] > 1e-5:
        part.face(mat, rings[0][0][::-1])
    if cap_top and profile[-1][1] > 1e-5:
        part.face(mat, rings[-1][0])


# ---------------------------------------------------------------------------
# 1. Wooden chest (1x1, <= 900 tris)
# ---------------------------------------------------------------------------

def build_wooden_chest():
    """Factorio 2.1 HR wooden crate: mitered twin framed plank lid & iron corner straps."""
    m = Model("wooden-chest")
    b = m.body

    # Solid dark recessed inner plank backing box (keeps seams crisp).
    b.box("brown", (0.0, 0.0, 0.27), (0.80, 0.80, 0.46))

    # Bottom timber skid / plinth frame sitting squarely on ground z = 0.0.
    b.box("brown", (0.0, 0.0, 0.03), (0.84, 0.84, 0.06))

    # Horizontal crate slats on all 4 vertical walls (3 courses of weathered wood).
    slat_mats = ("wood", "rustic_yellow", "wood")
    for k, zc in enumerate((0.14, 0.27, 0.40)):
        mat = slat_mats[k]
        for sy in (-1, 1):
            b.box(mat, (0.0, sy * 0.405, zc), (0.76, 0.032, 0.105))
        for sx in (-1, 1):
            b.box(mat, (sx * 0.405, 0.0, zc), (0.032, 0.76, 0.105))

    # Heavy corner timber framing posts.
    for sx in (-1, 1):
        for sy in (-1, 1):
            b.box("wood", (sx * 0.39, sy * 0.39, 0.26), (0.10, 0.10, 0.52))

    # Iron corner straps/bands wrapping upper & lower corners with rivets.
    for z_band in (0.10, 0.44):
        for sx in (-1, 1):
            for sy in (-1, 1):
                b.box("iron", (sx * 0.402, sy * 0.402, z_band), (0.116, 0.116, 0.042))
                # Corner bolt heads on outer faces.
                b.box("rustic_steel", (sx * 0.464, sy * 0.388, z_band), (0.012, 0.022, 0.022))
                b.box("rustic_steel", (sx * 0.388, sy * 0.464, z_band), (0.022, 0.012, 0.022))

    # Subtle low-pitched twin framed mitered lid matching Factorio's wooden-chest sprite.
    # Two rectangular plank bays (north & south) with gentle pitch.
    z_eave, z_ridge = 0.49, 0.52
    for sy in (-1, 1):
        y_eave = sy * 0.44
        y_mid = sy * 0.005
        # Solid pitched deck slab under slats.
        p0 = (-0.43, y_eave, z_eave) if sy < 0 else (-0.43, y_mid, z_ridge)
        p1 = (0.43, y_eave, z_eave) if sy < 0 else (0.43, y_mid, z_ridge)
        p2 = (0.43, y_mid, z_ridge) if sy < 0 else (0.43, y_eave, z_eave)
        p3 = (-0.43, y_mid, z_ridge) if sy < 0 else (-0.43, y_eave, z_eave)
        _oriented_slab(b, "brown", p0, p1, p2, p3, 0.020, n_hint=(0, sy * 0.12, 1))

        # Helper to interpolate z along the sloped lid leaf.
        def z_lid(yv):
            t = (abs(yv) - 0.005) / (0.44 - 0.005)
            return z_ridge + (z_eave - z_ridge) * t

        # 4 horizontal recessed plank slats across the leaf.
        for k in range(4):
            ya = sy * (0.078 + k * 0.075)
            yb = sy * (0.078 + k * 0.075 + 0.062)
            ym, yn = (ya, yb) if ya < yb else (yb, ya)
            s_mat = "brown" if (k + (sy > 0)) % 2 == 0 else "wood"
            _oriented_slab(
                b, s_mat,
                (-0.34, ym, z_lid(ym) + 0.016),
                (0.34, ym, z_lid(ym) + 0.016),
                (0.34, yn, z_lid(yn) + 0.016),
                (-0.34, yn, z_lid(yn) + 0.016),
                0.018,
                n_hint=(0, sy * 0.12, 1),
            )

        # Thick raised perimeter frame rails (eave, ridge, west, east).
        for y_a, y_b in ((0.005, 0.072), (0.378, 0.445)):
            ya, yb = sy * y_a, sy * y_b
            ym, yn = (ya, yb) if ya < yb else (yb, ya)
            _oriented_slab(
                b, "wood" if y_b > 0.2 else "brown",
                (-0.445, ym, z_lid(ym) + 0.016),
                (0.445, ym, z_lid(ym) + 0.016),
                (0.445, yn, z_lid(yn) + 0.016),
                (-0.445, yn, z_lid(yn) + 0.016),
                0.038,
                n_hint=(0, sy * 0.12, 1),
            )
        for sx in (-1, 1):
            xa, xb = sx * 0.345, sx * 0.445
            xm, xn = (xa, xb) if xa < xb else (xb, xa)
            ya, yb = sy * 0.072, sy * 0.378
            ym, yn = (ya, yb) if ya < yb else (yb, ya)
            _oriented_slab(
                b, "wood",
                (xm, ym, z_lid(ym) + 0.016),
                (xn, ym, z_lid(ym) + 0.016),
                (xn, yn, z_lid(yn) + 0.016),
                (xm, yn, z_lid(yn) + 0.016),
                0.038,
                n_hint=(0, sy * 0.12, 1),
            )

    # Center iron ridge hinges (2 barrels joining the two lid panels).
    for hx in (-0.24, 0.24):
        b.cyl("iron", (hx - 0.055, 0.0, 0.556), (hx + 0.055, 0.0, 0.556), 0.016, 6)

    # Front riveted iron latch clasp on the south face.
    b.box("iron", (0.0, -0.435, 0.44), (0.14, 0.032, 0.11))
    b.box("rustic_brass", (0.0, -0.456, 0.425), (0.055, 0.022, 0.042))
    b.box("rustic_steel", (-0.046, -0.454, 0.47), (0.016, 0.014, 0.016))
    b.box("rustic_steel", (0.046, -0.454, 0.47), (0.016, 0.014, 0.016))
    return m


# ---------------------------------------------------------------------------
# 2. Iron chest (1x1, <= 1,000 tris)
# ---------------------------------------------------------------------------

def build_iron_chest():
    """Factorio 2.1 HR iron chest: tapered riveted industrial box with recessed lid & handle."""
    m = Model("iron-chest")
    b = m.body

    # Tapered outer armor shell (wider at base z=0, narrower at top z=0.52).
    _frustum_rect(b, "iron", 0.0, 0.51, -0.45, 0.45, -0.45, 0.45,
                  -0.385, 0.385, -0.385, 0.385)

    # Slightly inset weathered green-iron recessed panels on all 4 sloped faces.
    def lerp_hw(z):
        return 0.45 + (0.385 - 0.45) * (z / 0.51)

    z_lo, z_hi = 0.11, 0.40
    hw_lo, hw_hi = lerp_hw(z_lo) - 0.08, lerp_hw(z_hi) - 0.08
    for sy in (-1, 1):
        p0 = (-hw_lo, sy * lerp_hw(z_lo), z_lo)
        p1 = (hw_lo, sy * lerp_hw(z_lo), z_lo)
        p2 = (hw_hi, sy * lerp_hw(z_hi), z_hi)
        p3 = (-hw_hi, sy * lerp_hw(z_hi), z_hi)
        if sy > 0:
            p0, p1, p2, p3 = p1, p0, p3, p2
        _oriented_slab(b, "patina", p0, p1, p2, p3, 0.018, n_hint=(0, sy, 0.13))
    for sx in (-1, 1):
        p0 = (sx * lerp_hw(z_lo), -hw_lo, z_lo)
        p1 = (sx * lerp_hw(z_lo), hw_lo, z_lo)
        p2 = (sx * lerp_hw(z_hi), hw_hi, z_hi)
        p3 = (sx * lerp_hw(z_hi), -hw_hi, z_hi)
        if sx < 0:
            p0, p1, p2, p3 = p1, p0, p3, p2
        _oriented_slab(b, "patina", p0, p1, p2, p3, 0.018, n_hint=(sx, 0, 0.13))

    # Corner vertical gusset brackets strengthening the tapered corners.
    for sx in (-1, 1):
        for sy in (-1, 1):
            b.beam("gunmetal",
                   (sx * 0.435, sy * 0.435, 0.015),
                   (sx * 0.372, sy * 0.372, 0.505),
                   0.072, 0.072)

    # Signature perimeter rivets: 5 on bottom skirt, 4 on upper bezel, all 4 sides.
    for side in range(4):
        for x_off in (-0.31, -0.155, 0.0, 0.155, 0.31):
            hw = lerp_hw(0.062)
            if side == 0:
                _rivet_hex(b, "rust_smooth", (x_off, -hw, 0.062), (0, -1, 0.12), r=0.024, h=0.018, segs=4)
            elif side == 1:
                _rivet_hex(b, "rust_smooth", (x_off, hw, 0.062), (0, 1, 0.12), r=0.024, h=0.018, segs=4)
            elif side == 2:
                _rivet_hex(b, "rust_smooth", (hw, x_off, 0.062), (1, 0, 0.12), r=0.024, h=0.018, segs=4)
            else:
                _rivet_hex(b, "rust_smooth", (-hw, x_off, 0.062), (-1, 0, 0.12), r=0.024, h=0.018, segs=4)
        for x_off in (-0.23, -0.077, 0.077, 0.23):
            hw = lerp_hw(0.455)
            if side == 0:
                _rivet_hex(b, "tarnish", (x_off, -hw, 0.455), (0, -1, 0.12), r=0.022, h=0.016, segs=4)
            elif side == 1:
                _rivet_hex(b, "tarnish", (x_off, hw, 0.455), (0, 1, 0.12), r=0.022, h=0.016, segs=4)
            elif side == 2:
                _rivet_hex(b, "tarnish", (hw, x_off, 0.455), (1, 0, 0.12), r=0.022, h=0.016, segs=4)
            else:
                _rivet_hex(b, "tarnish", (-hw, x_off, 0.455), (-1, 0, 0.12), r=0.022, h=0.016, segs=4)

    # Thick beveled lid overhanging slightly with recessed square inner tray.
    _frustum_rect(b, "rustic_steel", 0.50, 0.57, -0.405, 0.405, -0.405, 0.405,
                  -0.395, 0.395, -0.395, 0.395)
    # Recessed inner plate sitting inside raised rim frame.
    b.box("tarnish", (0.0, 0.0, 0.574), (0.64, 0.64, 0.018))
    # Four beveled lid rim lips surrounding the recessed top panel.
    for sy in (-1, 1):
        b.box("gunmetal", (0.0, sy * 0.348, 0.594), (0.79, 0.095, 0.058), bevel=0.014)
    for sx in (-1, 1):
        b.box("gunmetal", (sx * 0.348, 0.0, 0.594), (0.095, 0.62, 0.058), bevel=0.014)

    # Signature front-center top U-shaped steel bail handle on dark mounting plate.
    b.box("charcoal", (0.0, -0.06, 0.588), (0.24, 0.10, 0.022))
    handle_pts = (
        _quad_curve((-0.075, -0.06, 0.592), (-0.075, -0.06, 0.635), (-0.04, -0.06, 0.642), 2)
        + _quad_curve((0.04, -0.06, 0.642), (0.075, -0.06, 0.635), (0.075, -0.06, 0.592), 2)
    )
    _curved_tube(b, "rustic_steel", handle_pts, 0.015, segs=5)

    # Subtle front latch catch centered on south lid overhang.
    b.box("charcoal", (0.0, -0.408, 0.535), (0.11, 0.022, 0.052))
    b.box("rustic_steel", (0.0, -0.422, 0.528), (0.068, 0.016, 0.024))
    return m


# ---------------------------------------------------------------------------
# 3. Steel chest (1x1, <= 1,100 tris)
# ---------------------------------------------------------------------------

def build_steel_chest():
    """Factorio 2.1 HR steel strongbox: heavy corner armor, 5 vertical ribs & brass latch."""
    m = Model("steel-chest")
    b = m.body

    # Solid recessed inner vault core.
    b.box("patina", (0.0, 0.0, 0.31), (0.84, 0.84, 0.58))

    # Heavy bottom perimeter armor skirt sitting flush at z = 0.0.
    b.box("iron", (0.0, 0.0, 0.045), (0.92, 0.92, 0.09))

    # Mid-height waist armor collar separating side ribs from top cradle.
    b.box("rustic_steel", (0.0, 0.0, 0.60), (0.92, 0.92, 0.08))

    # Recessed top deck below side armor ears (dark trough under bright ribs).
    b.box("patina", (0.0, 0.0, 0.642), (0.76, 0.78, 0.028))

    # 5 crisp vertical stiffening ribs across all 4 sides + top lid deck!
    rib_xs = (-0.28, -0.14, 0.0, 0.14, 0.28)
    for rx in rib_xs:
        # South & north wall vertical ribs.
        for sy in (-1, 1):
            b.box("rustic_blue", (rx, sy * 0.435, 0.325), (0.072, 0.042, 0.48))
        # East & west wall vertical ribs.
        for sx in (-1, 1):
            b.box("rustic_blue", (sx * 0.435, rx, 0.325), (0.042, 0.072, 0.48))
        # Top longitudinal stiffening ribs running N-S across the vault roof.
        b.box("rustic_blue", (rx, 0.015, 0.682), (0.072, 0.76, 0.068))

    # Heavy raised side armor walls flanking the top ribbed lid (iconic Factorio cradle ears).
    for sx in (-1, 1):
        b.box("gunmetal", (sx * 0.415, 0.0, 0.688), (0.095, 0.92, 0.116), bevel=0.018)
        # Raised front & back corner armor bumpers rising to z = 0.76!
        for sy in (-1, 1):
            b.box("rustic_steel", (sx * 0.40, sy * 0.40, 0.715), (0.125, 0.125, 0.09), bevel=0.018)
    # Rear upper crossbar lip tying the two north corner armor ears together.
    b.box("gunmetal", (0.0, 0.415, 0.692), (0.74, 0.095, 0.104), bevel=0.016)
    # Lower front south armor bumper lip framing the ribbed roof front edge.
    b.box("rustic_steel", (0.0, -0.415, 0.654), (0.74, 0.092, 0.048), bevel=0.012)

    # Full-height heavy corner armor posts anchoring bottom skirt to top bumpers.
    for sx in (-1, 1):
        for sy in (-1, 1):
            b.box("iron", (sx * 0.41, sy * 0.41, 0.32), (0.11, 0.11, 0.64))
            # Outer bumper corner pads at bottom & mid waist.
            b.box("rustic_steel", (sx * 0.422, sy * 0.422, 0.052), (0.108, 0.108, 0.096))

    # Front brass/copper lock latch centered on the south face.
    b.box("charcoal", (0.0, -0.448, 0.48), (0.19, 0.028, 0.14))
    b.box("rustic_steel", (-0.072, -0.464, 0.50), (0.028, 0.024, 0.092))
    b.box("rustic_steel", (0.072, -0.464, 0.50), (0.028, 0.024, 0.092))
    b.box("rustic_brass", (0.0, -0.472, 0.458), (0.165, 0.030, 0.052))
    b.box("rustic_copper", (0.0, -0.486, 0.458), (0.036, 0.012, 0.028))

    # Small recessed rivet accents along lower skirt corners.
    for sx in (-1, 1):
        for sy in (-1, 1):
            _rivet_hex(b, "rustic_steel", (sx * 0.41, sy * 0.476, 0.05), (0, sy, 0), r=0.018, h=0.012)
            _rivet_hex(b, "rustic_steel", (sx * 0.476, sy * 0.41, 0.05), (sx, 0, 0), r=0.018, h=0.012)
    return m


# ---------------------------------------------------------------------------
# 4. Small electric pole (1x1, <= 1,200 tris, rigid, exact POLE_POINTS)
# ---------------------------------------------------------------------------

def _double_shed_insulator(part, x, y, z_wire):
    """Ceramic double-shed pin insulator whose wire-tie groove sits EXACTLY at z_wire."""
    # Iron mounting stem rising from crossarm top (z_wire - 0.22) into bell.
    part.cyl("iron", (x, y, z_wire - 0.22), (x, y, z_wire - 0.13), 0.022, 6, caps=False)
    profile = [
        (z_wire - 0.135, 0.056),
        (z_wire - 0.100, 0.044),
        (z_wire - 0.072, 0.030),
        (z_wire - 0.050, 0.052),
        (z_wire - 0.015, 0.038),
        (z_wire, 0.025),          # EXACT wire-tie groove at z_wire = 3.98!
        (z_wire + 0.025, 0.034),
        (z_wire + 0.054, 0.012),
    ]
    _lathe_z(part, "rustic_enamel", x, y, profile, segs=8, cap_bot=True, cap_top=True)
    # Subtle copper tie-wire collar wrapping the groove at z_wire.
    part.cyl("rustic_copper", (x, y, z_wire - 0.008), (x, y, z_wire + 0.008), 0.031, 6, caps=False)


def build_small_electric_pole():
    """Factorio 2.1 HR small wooden pole with iron base socket & exact wires.gd insulators."""
    m = Model("small-electric-pole")
    b = m.body

    # Shaft center sits slightly south of the north-facing crossarm at y = +0.18.
    px, py = 0.04, -0.02

    # Cast-iron grounded base pad extending west under the gusset brace (matches ref-north).
    b.box("iron", (-0.11, py, 0.028), (0.48, 0.24, 0.056), bevel=0.014)
    # Rounded west anchor toe & anchor bolt heads.
    b.cyl("iron", (-0.34, py, 0.0), (-0.34, py, 0.056), 0.11, 8)
    b.cyl("rustic_steel", (-0.35, py, 0.056), (-0.35, py, 0.088), 0.026, 6)
    b.cyl("rustic_steel", (0.04, py + 0.10, 0.056), (0.04, py + 0.10, 0.082), 0.022, 6)
    b.cyl("rustic_steel", (0.04, py - 0.10, 0.056), (0.04, py - 0.10, 0.082), 0.022, 6)

    # Heavy cast-iron base socket sleeve + upper flare collar clamping the wooden pole.
    _lathe_z(b, "collar", px, py, [
        (0.04, 0.138),
        (0.46, 0.128),
        (0.52, 0.148),
        (0.58, 0.144),
        (0.62, 0.116),
    ], segs=8, cap_bot=False, cap_top=True)
    # Riveted clamping bolt ring on socket collar.
    for a_deg in (0, 90, 180, 270):
        ar = radians(a_deg)
        b.cyl("rustic_steel",
              (px + 0.13 * cos(ar), py + 0.13 * sin(ar), 0.54),
              (px + 0.165 * cos(ar), py + 0.165 * sin(ar), 0.54),
              0.020, 5)

    # Angled west triangular gusset strut bracing the base socket to the anchor foot.
    b.beam("collar", (-0.33, py, 0.045), (px - 0.08, py, 0.50), 0.056, 0.068)
    # Inner web plate filling the triangle cleanly like ref-north.png.
    b.face("iron", [(-0.29, py - 0.022, 0.056), (px - 0.08, py - 0.022, 0.056),
                    (px - 0.08, py - 0.022, 0.44)])
    b.face("iron", [(px - 0.08, py + 0.022, 0.056), (-0.29, py + 0.022, 0.056),
                    (px - 0.08, py + 0.022, 0.44)])

    # Weathered timber pole: charred creosote base -> warm amber-ochre upper trunk.
    b.cyl("charcoal", (px, py, 0.58), (px, py, 1.04), 0.104, 8, r2=0.098, caps=False)
    b.cyl("brown", (px, py, 1.04), (px, py, 1.48), 0.098, 8, r2=0.092, caps=False)
    b.cyl("rustic_yellow", (px, py, 1.48), (px, py, 3.06), 0.092, 8, r2=0.076, caps=False)
    b.cyl("wood", (px, py, 3.06), (px, py, 3.60), 0.076, 8, r2=0.068, caps=True)

    # Top cast-iron bracket collar band gripping upper trunk.
    b.cyl("collar", (px, py, 3.36), (px, py, 3.58), 0.088, 8, r2=0.084, caps=False)
    b.cyl("iron", (px, py, 3.34), (px, py, 3.39), 0.098, 8)
    b.cyl("iron", (px, py, 3.55), (px, py, 3.60), 0.096, 8)

    # Horizontal steel/wood crossarm centered at y = 0.18, z = 3.74 spanning g..r.
    wx, wy, wz = SMALL_POLE_WIRES["w"]
    rx, ry, rz = SMALL_POLE_WIRES["r"]
    gx, gy, gz = SMALL_POLE_WIRES["g"]
    arm_z = wz - 0.22  # 3.76 top surface of crossarm aligns with insulator stems.
    b.beam("iron", (gx - 0.03, wy, arm_z - 0.03), (rx + 0.03, wy, arm_z - 0.03), 0.062, 0.056)
    b.beam("wood", (gx - 0.01, wy - 0.015, arm_z - 0.032), (rx + 0.01, wy - 0.015, arm_z - 0.032),
           0.044, 0.036)

    # Center offset arm + angled twin steel knee braces connecting collar to crossarm.
    b.beam("collar", (px, py + 0.03, 3.54), (wx, wy, arm_z - 0.03), 0.054, 0.058)
    b.beam("rustic_steel", (px - 0.04, py + 0.02, 3.40), (gx + 0.06, wy, arm_z - 0.04), 0.034, 0.034)
    b.beam("rustic_steel", (px + 0.04, py + 0.02, 3.40), (rx - 0.06, wy, arm_z - 0.04), 0.034, 0.034)

    # Three double-shed ceramic insulators anchored strictly at SMALL_POLE_WIRES.
    for pt in (SMALL_POLE_WIRES["g"], SMALL_POLE_WIRES["w"], SMALL_POLE_WIRES["r"]):
        _double_shed_insulator(b, pt[0], pt[1], pt[2])

    # Iconic Factorio under-arm colored jumper cables (green, copper, red).
    _curved_tube(b, "rustic_green", _quad_curve(
        (px - 0.02, py + 0.06, 3.45),
        (-0.26, 0.14, 3.52),
        (gx, gy, arm_z - 0.02),
        steps=5,
    ), 0.017, segs=5)
    _curved_tube(b, "rustic_copper", _quad_curve(
        (px + 0.01, py + 0.06, 3.44),
        (0.02, 0.15, 3.54),
        (wx, wy, arm_z - 0.02),
        steps=5,
    ), 0.017, segs=5)
    _curved_tube(b, "rustic_red", _quad_curve(
        (px + 0.04, py + 0.06, 3.46),
        (0.32, 0.14, 3.52),
        (rx, ry, arm_z - 0.02),
        steps=5,
    ), 0.017, segs=5)
    return m


# ---------------------------------------------------------------------------
# 5. Stone furnace (2x2, <= 2,800 tris, working_glow aligned)
# ---------------------------------------------------------------------------

def _furnace_block(part, mat, face_idx, z0, z1, t0, t1, hw_fn, proud=0.045):
    """Outward-only masonry block anchored on one sloped kiln wall (face_idx: 0=S,1=E,2=N,3=W)."""
    hw0, hw1 = hw_fn(z0), hw_fn(z1)
    # Inset block along edge fraction t0..t1 (0 = -hw, 1 = +hw).
    s0, s1 = -1.0 + 2.0 * t0, -1.0 + 2.0 * t1

    def pt(s, hw, z, off=0.0):
        if face_idx == 0:    # South (-Y)
            return (s * hw, -hw - off, z)
        elif face_idx == 1:  # East (+X)
            return (hw + off, s * hw, z)
        elif face_idx == 2:  # North (+Y)
            return (-s * hw, hw + off, z)
        else:                # West (-X)
            return (-hw - off, -s * hw, z)

    p00 = pt(s0, hw0, z0, 0.0)
    p10 = pt(s1, hw0, z0, 0.0)
    p11 = pt(s1, hw1, z1, 0.0)
    p01 = pt(s0, hw1, z1, 0.0)
    hints = ((0, -1, 0.3), (1, 0, 0.3), (0, 1, 0.3), (-1, 0, 0.3))
    _oriented_slab(part, mat, p00, p10, p11, p01, proud, n_hint=hints[face_idx])


def build_stone_furnace():
    """Factorio 2.1 HR stone furnace: tapered masonry kiln, south firebox & inner ember glow."""
    m = Model("stone-furnace")
    b = m.body
    glow = m.part("glow")

    def hw_body(z):
        # Tapered pyramid kiln: 0.90 half-width at ground -> 0.56 at chimney shoulder z = 1.04.
        return 0.90 - (0.34 / 1.04) * z

    # Recessed dark mortar core pyramid giving crisp dark stone seams between masonry blocks.
    _frustum_rect(b, "charcoal", 0.0, 1.04, -0.90, 0.90, -0.90, 0.90,
                  -0.56, 0.56, -0.56, 0.56)

    # Low stone footing plinth hugging ground plane z = 0.0.
    _frustum_rect(b, "scale", 0.0, 0.09, -0.94, 0.94, -0.94, 0.94,
                  -0.91, 0.91, -0.91, 0.91, bottom=False, top=True)

    # 5 masonry block courses climbing the tapered pyramid (muted stone + lower moss weathering).
    courses = [
        (0.08, 0.255, (0.04, 0.28, 0.50, 0.72, 0.96), ("moss", "scale", "rustic_olive", "patina")),
        (0.27, 0.445, (0.04, 0.34, 0.66, 0.96), ("scale", "moss", "tarnish")),
        (0.46, 0.635, (0.04, 0.26, 0.50, 0.74, 0.96), ("tarnish", "patina", "scale", "tarnish")),
        (0.65, 0.825, (0.04, 0.34, 0.66, 0.96), ("tarnish", "patina", "scale")),
        (0.84, 1.02, (0.04, 0.30, 0.52, 0.72, 0.96), ("tarnish", "patina", "tarnish", "scale")),
    ]
    for ci, (z0, z1, cuts, palette_cycle) in enumerate(courses):
        for face_idx in range(4):
            for bi in range(len(cuts) - 1):
                t0, t1 = cuts[bi] + 0.014, cuts[bi + 1] - 0.014
                # Keep south face masonry flanking the firebox arch; open only behind the arch itself.
                if face_idx == 0 and ci <= 2 and t1 > 0.30 and t0 < 0.70:
                    continue
                mat = palette_cycle[(bi + face_idx + ci) % len(palette_cycle)]
                proud = 0.042 + 0.010 * ((bi + ci * 2 + face_idx) % 2)
                _furnace_block(b, mat, face_idx, z0, z1, t0, t1, hw_body, proud=proud)

    # Smooth battered corner buttress piers gripping all 4 diagonal hips of the kiln.
    for sx in (-1, 1):
        for sy in (-1, 1):
            b.beam("tarnish" if (sx * sy > 0) else "patina",
                   (sx * 0.89, sy * 0.89, 0.04),
                   (sx * 0.56, sy * 0.56, 1.04),
                   0.16, 0.16)

    # Stepped stone shoulder collar shelf between coursed masonry and battered chimney.
    _frustum_rect(b, "patina", 1.01, 1.08, -0.60, 0.60, -0.60, 0.60,
                  -0.57, 0.57, -0.57, 0.57, bottom=False, top=True)

    # Upper chimney shoulder cap deck & smooth battered stone chimney collar with open flue.
    _hollow_frustum_rect(
        b, "tarnish",
        1.07, 1.54,
        0.56, 0.56, 0.28, 0.28,
        0.44, 0.44, 0.24, 0.24,
        cap_top=True, cap_bot=False,
    )
    # Dark soot floor deep inside chimney flue throat so it never shows through ground.
    b.box("black", (0.0, 0.0, 1.01), (0.58, 0.58, 0.04))
    # Subtle bevel rim around chimney lip.
    for sy in (-1, 1):
        b.box("charcoal", (0.0, sy * 0.34, 1.55), (0.86, 0.18, 0.04))
    for sx in (-1, 1):
        b.box("charcoal", (sx * 0.34, 0.0, 1.55), (0.18, 0.52, 0.04))

    # Projecting stepped south firebox mouth aligned with working_glow.gd Z-up (0.0, -0.74, 0.30).
    # Open mouth spans x in [-0.21, 0.21], y from -0.96 back past -0.74 to -0.46, z in [0.10, 0.54].
    # Flat ashlar stone threshold sill on ground.
    b.box("tarnish", (-0.215, -0.77, 0.05), (0.41, 0.38, 0.10))
    b.box("patina", (0.215, -0.77, 0.05), (0.41, 0.38, 0.10))

    # Left and right stepped stone cheek piers flanking the firebox opening.
    pier_courses = (
        (0.10, 0.25, -0.95, 0.22, "tarnish"),
        (0.25, 0.40, -0.92, 0.20, "patina"),
        (0.40, 0.55, -0.89, 0.19, "tarnish"),
    )
    for sx in (-1, 1):
        for z0, z1, y_front, w, mat in pier_courses:
            b.box(mat, (sx * (0.21 + w * 0.5), 0.5 * (y_front - 0.52), 0.5 * (z0 + z1)),
                  (w, abs(y_front - (-0.52)), z1 - z0 - 0.012))

    # Sloped stone lintel cap / voussoir arch bridging across the top of the firebox mouth.
    _frustum_rect(b, "patina", 0.54, 0.72, -0.41, 0.41, -0.89, -0.48,
                  -0.37, 0.37, -0.82, -0.48)
    # Recessed seam block on front of lintel for authentic Factorio masonry read.
    b.box("tarnish", (-0.19, -0.875, 0.62), (0.35, 0.04, 0.14))
    b.box("patina", (0.19, -0.875, 0.62), (0.35, 0.04, 0.14))

    # Deep dark firebox tunnel back wall & ceiling lining (mouth at (0, -0.74, 0.30) stays wide open!).
    b.box("black", (0.0, -0.52, 0.32), (0.44, 0.08, 0.46))
    b.box("refractory", (0.0, -0.72, 0.105), (0.42, 0.38, 0.02))

    # Gated working glow part deep inside the firebox mouth (behind y = -0.70 so fire sits in front).
    glow.box("hot", (0.0, -0.62, 0.135), (0.36, 0.18, 0.055))
    glow.box("hot", (0.0, -0.57, 0.25), (0.34, 0.04, 0.22))
    # Faceted glowing molten coal lumps on the ember grate.
    for cx, cy, cz, cs in (
        (-0.10, -0.64, 0.165, 0.068),
        (0.0, -0.62, 0.175, 0.082),
        (0.11, -0.65, 0.16, 0.062),
        (-0.04, -0.68, 0.15, 0.052),
        (0.06, -0.67, 0.152, 0.056),
    ):
        glow.box("molten", (cx, cy, cz), (cs, cs * 0.85, cs * 0.68), rot=(0.25, 0.35, cx * 5.0))
    return m


# ---------------------------------------------------------------------------
# Public targets map for tools/model_art/build.py
# ---------------------------------------------------------------------------

BUILDERS = {
    "wooden-chest": build_wooden_chest,
    "iron-chest": build_iron_chest,
    "steel-chest": build_steel_chest,
    "small-electric-pole": build_small_electric_pole,
    "stone-furnace": build_stone_furnace,
}


if __name__ == "__main__":
    out_dir = Path(__file__).resolve().parents[2] / "model-packs" / "foundry"
    for name, fn in BUILDERS.items():
        model = fn()
        out_path = out_dir / f"{name}.glb"
        model.save(out_path)
        print(f"Saved {out_path}")
