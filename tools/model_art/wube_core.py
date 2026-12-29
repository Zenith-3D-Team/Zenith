"""Batch 012 — Wube Core generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched models in Z-up tile space (+X east, +Y north, +Z up):
  - wooden-chest         (1x1, <= 1,500 tris, timber plank crate, recessed boards and mitred frame)
  - iron-chest           (1x1, <= 1,500 tris, tapered riveted iron box, recessed lid, bail handle)
  - steel-chest          (1x1, <= 1,500 tris, ribbed steel strongbox, corner armor, brass latch)
  - small-electric-pole  (1x1, <= 1,500 tris, weathered timber pole, exact wires.gd POLE_POINTS)
  - stone-furnace        (2x2, <= 10,000 tris, tapered masonry kiln, south firebox, ember glow)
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
# 1. Wooden chest (1x1, <= 1,500 tris)
# ---------------------------------------------------------------------------

def build_wooden_chest():
    """Single rebated lid with four broad boards inside a mitred timber frame."""
    m = Model("wooden-chest")
    b = m.body
    b.box("rustic_flesh_dark", (0, 0, .33), (.83, .64, .65))
    b.box("scale", (0, 0, .038), (.912, .706, .076), bevel=.012)
    for sign in (-1, 1):
        for end in (-1, 1):
            b.box("scale", (sign*.412, end*.308, .337), (.102, .104, .674), bevel=.01)
        for k, mat in enumerate(("rustic_yellow", "wood", "gate", "wood")):
            z = .144 + .14*k
            b.box(mat, (0, sign*.328, z), (.74, .044, .132), bevel=.009)
            b.box(mat, (sign*.427, 0, z), (.043, .525, .132), bevel=.009)

    # The raised frame shades the ends of the boards. Bevel both edges of
    # each rail, keeping its 45 degree joint visible at the corners.
    b.box("rustic_sienna", (0, 0, .642), (.904, .692, .052))
    for k, mat in enumerate(("gate", "ochre", "gate", "rustic_yellow")):
        b.box(mat, (0, (k-1.5)*.129, .674), (.757, .125, .044), bevel=.012)
    for side in range(4):
        w, depth = (.46, .358) if side % 2 == 0 else (.358, .46)
        def rail(inset, z, sign):
            return rotate((sign*(w-inset-.002), inset-depth, z), (0, 0, side*tau/4))
        profile = [(0, .625), (0, .707), (.014, .723), (.072, .723), (.092, .701), (.092, .625)]
        for (i, z), (j, h), mat in zip(profile, profile[1:], ("wood", "gate", "gate", "rustic_yellow", "scale")):
            b.face(mat, [rail(i, z, -1), rail(i, z, 1), rail(j, h, 1), rail(j, h, -1)])
        for sign in (-1, 1):
            end = [rail(i, z, sign) for i, z in profile]
            b.face("scale", end if sign < 0 else end[::-1])
        b.face("scale", [rail(.092, .625, -1), rail(.092, .625, 1), rail(0, .625, 1), rail(0, .625, -1)])
    return m


# ---------------------------------------------------------------------------
# 2. Iron chest (1x1, <= 1,500 tris)
# ---------------------------------------------------------------------------

def build_iron_chest():
    """Rolled rim, riveted skirt and a hinged bail on the forward part of the tray."""
    m = Model("iron-chest")
    b = m.body

    def shell(mat, low, high, extra=0):
        def rect(z):
            w, d = .462-.102*z+extra, .302-.065*z+extra
            return -w, w, -d, d
        _frustum_rect(b, mat, low, high, *rect(low), *rect(high))

    shell("patina", 0, .61)
    shell("black", 0, .103, .01)
    shell("black", .496, .599, .012)
    for sx in (-1, 1):
        for sy in (-1, 1):
            b.beam("pole_rust", (sx*.427, sy*.271, .023), (sx*.369, sy*.234, .597), .081, .075)
        # The upper row is staggered half a pitch relative to the skirt.
        for z, count in ((.052, 5), (.547, 4)):
            for i in range(count):
                t = i - .5*(count-1)
                _rivet_hex(b, "tarnish", (t*.18, sx*(.311-.065*z), z),
                           (0, sx, .065), r=.031, h=.018, segs=6)
                _rivet_hex(b, "rustic_steel", (sx*(.471-.102*z), t*.108, z),
                           (sx, 0, .102), r=.028, h=.017, segs=5)

    # A dark rebate separates the folded edge from the oxidised centre panel.
    b.box("iron", (0, 0, .616), (.824, .556, .067), bevel=.018)
    b.box("black", (0, 0, .652), (.751, .499, .024))
    b.box("tank_steel", (0, 0, .664), (.683, .427, .038), bevel=.016)
    for side in (-1, 1):
        b.box("rail_steel", (0, side*.253, .672), (.79, .055, .078), bevel=.012)
        b.box("rail_steel", (side*.376, 0, .672), (.056, .459, .078), bevel=.012)
        b.box("iron", (side*.094, -.142, .697), (.061, .082, .045), bevel=.008)
        b.cyl("steel", (side*.059, -.136, .719), (side*.12, -.136, .719), .023, 7)
    b.cyl("tarnish", (-.063, -.136, .719), (.063, -.136, .719), .015, 7)
    b.pipe("iron", [(-.078, -.136, .719), (-.078, -.095, .776), (-.062, -.086, .789),
                    (.062, -.086, .789), (.078, -.095, .776), (.078, -.136, .719)], .016, 7)
    return m


# ---------------------------------------------------------------------------
# 3. Steel chest (1x1, <= 1,500 tris)
# ---------------------------------------------------------------------------

def build_steel_chest():
    """Five broad pressed flutes between raised corner ears and a recessed toggle."""
    m = Model("steel-chest")
    b = m.body
    b.box("patina", (0, 0, .34), (.854, .565, .622))
    b.box("pole_rust", (0, 0, .046), (.916, .63, .092), bevel=.014)
    b.box("iron", (0, 0, .613), (.92, .64, .074), bevel=.012)
    b.box("rustic_violet_steel", (0, 0, .661), (.80, .552, .044))
    for side in (-1, 1):
        for i in range(-2, 3):
            x = .151*i
            b.box("iron", (x, side*.291, .332), (.086, .036, .498), bevel=.009)
        for i in range(-1, 2):
            b.box("iron", (side*.432, i*.138, .332), (.032, .082, .498), bevel=.009)
        b.box("rail_steel", (0, side*.291, .678), (.826, .046, .066), bevel=.01)
        b.box("rustic_violet_steel", (side*.427, 0, .658), (.072, .60, .106), bevel=.012)
        for sy in (-1, 1):
            b.box("patina", (side*.425, sy*.279, .335), (.116, .102, .67), bevel=.015)
            # The cradle ears turn inwards at both ends of each side rail.
            b.prism("steel", [(side*x, sy*y, .641) for x, y in
                              ((.354, .318), (.354, .284), (.422, .245), (.432, .153),
                               (.477, .153), (.477, .318))], (0, 0, .108))
    for i in range(-2, 3):
        x = i*.151
        # Folded cheeks stay darker than the worn crown of each pressing.
        _frustum_rect(b, "rustic_violet_steel", .679, .719, x-.069, x+.069, -.264, .264,
                      x-.044, x+.044, -.249, .249, bottom=False, top=False)
        b.face("steel", [(x-.044, -.249, .719), (x+.044, -.249, .719),
                         (x+.044, .249, .719), (x-.044, .249, .719)])
    b.box("black", (0, -.315, .501), (.196, .032, .154), bevel=.01)
    for side in (-1, 1):
        b.box("rustic_brass", (side*.082, -.335, .532), (.026, .028, .108))
    b.cyl("brass", (-.086, -.348, .475), (.086, -.348, .475), .022, 8)
    b.cyl("rustic_steel", (-.09, -.336, .577), (.09, -.336, .577), .014, 6)
    return m


# ---------------------------------------------------------------------------
# 4. Small electric pole (1x1, <= 1,500 tris, rigid, exact POLE_POINTS)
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
    _lathe_z(part, "ceramic", x, y, profile, segs=8, cap_bot=True, cap_top=True)
    # Subtle copper tie-wire collar wrapping the groove at z_wire.
    part.cyl("rustic_copper", (x, y, z_wire - 0.008), (x, y, z_wire + 0.008), 0.031, 6, caps=False)


def build_small_electric_pole():
    """Factorio 2.1 HR small wooden pole with iron base socket & exact wires.gd insulators."""
    m = Model("small-electric-pole")
    b = m.body

    # The timber rises under the right end of the crossarm, not its centre.
    px, py = .343, .155

    # Cast-iron grounded base pad extending west under the gusset brace (matches ref-north).
    b.box("iron", (px-.15, py, .028), (0.48, 0.24, 0.056), bevel=0.014)
    # Rounded west anchor toe & anchor bolt heads.
    b.cyl("iron", (px-.318, py, 0.0), (px-.318, py, 0.063), 0.11, 8)
    b.cyl("rustic_steel", (px-.318, py, 0.063), (px-.318, py, 0.095), 0.026, 6)
    b.cyl("rustic_steel", (px, py + .105, 0.056), (px, py + .105, 0.082), 0.022, 6)
    b.cyl("rustic_steel", (px, py - .105, 0.056), (px, py - .105, 0.082), 0.022, 6)

    # Heavy cast-iron base socket sleeve + upper flare collar clamping the wooden pole.
    _lathe_z(b, "pylon_steel", px, py, [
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
    b.beam("collar", (px-.316, py, .045), (px - 0.08, py, 0.50), 0.056, 0.068)
    # Inner web plate filling the triangle cleanly like ref-north.png.
    b.face("iron", [(px-.29, py - 0.022, 0.056), (px - 0.08, py - 0.022, 0.056),
                    (px - 0.08, py - 0.022, 0.44)])
    b.face("iron", [(px - 0.08, py + 0.022, 0.056), (px-.29, py + 0.022, 0.056),
                    (px - 0.08, py + 0.022, 0.44)])

    # Weathered timber pole: charred creosote base -> warm amber-ochre upper trunk.
    b.cyl("charcoal", (px, py, 0.58), (px, py, 1.04), 0.104, 8, r2=0.098, caps=False)
    b.cyl("brown", (px, py, 1.04), (px, py, 1.48), 0.098, 8, r2=0.092, caps=False)
    b.cyl("ochre_smooth", (px, py, 1.48), (px, py, 3.06), 0.092, 8, r2=0.076, caps=False)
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

    # A short shoe turns out from the top ferrule. The oblique brace
    # carries the longer unsupported end of the arm.
    b.box("pylon_steel", (px, py, 3.648), (.127, .106, .186), bevel=.014)
    b.beam("cap_steel", (px, py, 3.423), (.053, wy, arm_z-.034), .068, .048)
    b.cyl("rail_steel", (px, py-.086, 3.484), (px, py+.086, 3.484), .028, 6)
    for x in (gx, wx, rx):
        b.cyl("iron", (x, wy, 3.732), (x, wy, 3.844), .028, 8)

    # Three double-shed ceramic insulators anchored strictly at SMALL_POLE_WIRES.
    for pt in (SMALL_POLE_WIRES["g"], SMALL_POLE_WIRES["w"], SMALL_POLE_WIRES["r"]):
        _double_shed_insulator(b, pt[0], pt[1], pt[2])

    for x, mat, sag in ((gx, "green", .154), (wx, "copper", .102), (rx, "red", .068)):
        _curved_tube(b, mat, _quad_curve(
            (px, py-.048, 3.688), ((px+x)*.5, wy-.081, 3.744-sag),
            (x, wy-.02, 3.801), steps=6), .015, segs=5)
    return m


# ---------------------------------------------------------------------------
# 5. Stone furnace (2x2, <= 10,000 tris, working_glow aligned)
# ---------------------------------------------------------------------------

def _furnace_block(part, mat, face_idx, z0, z1, t0, t1, hw_fn, proud=0.045):
    """Outward-only masonry block anchored on one sloped kiln wall (face_idx: 0=S,1=E,2=N,3=W)."""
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

    # Splayed joints and chipped edges catch light around the dark mortar.
    outline = ((.07, 0), (.93, 0), (1, .11), (1, .87),
               (.91, 1), (.08, 1), (0, .9), (0, .13))
    def edge(u, v, off):
        z = z0 + (z1-z0)*v
        return pt(s0+(s1-s0)*u, hw_fn(z), z, off)

    rings = [[edge(.5+(u-.5)*k, .5+(v-.5)*k, off) for u,v in outline]
             for k,off in ((1, -.003), (1, proud-.016), (.85, proud))]
    for inner, outer in zip(rings, rings[1:]):
        for j in range(8):
            i = j-1
            part.face(mat, [inner[i], inner[j], outer[j], outer[i]])
    part.face(mat, rings[-1])


def build_stone_furnace():
    """Battered kiln with a continuous opening from the ash lip to the coals."""
    m = Model("stone-furnace")
    b = m.body
    glow = m.part("glow")

    def hw_body(z):
        return .732 - .355*z

    # Three solid walls. Split the front at the actual edges of the hearth
    # so its backing cannot cover the client's working fire at (0,-.74,.30).
    h = .887
    w = hw_body(h)
    corners = ((1,-1), (1,1), (-1,1), (-1,-1))
    for i in range(3):
        a, c = corners[i:i+2]
        b.face("charcoal", [(x*hw_body(z), y*hw_body(z), z)
                             for (x,y),z in ((a,0),(c,0),(c,h),(a,h))])
    for sign in (-1, 1):
        front = [(sign*x, -hw_body(z), z) for x,z in
                 ((.166,0), (.732,0), (w,h), (.166,h))]
        b.face("charcoal", front[::sign])
    b.face("charcoal", [(x, -hw_body(z), z) for x,z in
                         ((-.166,.485),(.166,.485),(.166,h),(-.166,h))])
    _frustum_rect(b, "scale", 0, .065, -.748,.748,-.748,.748,
                  -.728,.728,-.728,.728)
    warm = ("ochre", "rustic_yellow", "crash_ochre", "rustic_yellow")
    ash = ("rustic_ceramic", "concrete", "tarnish", "concrete")
    for row in range(6):
        z = .065 + .137*row
        for side in range(4):
            cuts = (.025,.26,.5,.74,.975) if row >= 4 or row%2 else (.025,.33,.67,.975)
            if side == 0 and row < 4:
                cuts = (.025,.28,.72,.975)
            for j,(lo,hi) in enumerate(zip(cuts,cuts[1:])):
                if side == 0 and row < 4 and j == 1:
                    continue
                pale = row == 5 or (row == 4 and j in (0,len(cuts)-2))
                mat = (ash if pale else warm)[(side+j+row)%4]
                _furnace_block(b, mat, side, z, z+.129, lo+.007, hi-.007,
                               hw_body, proud=.044+.009*((row+j+side)%3))

    for sx in (-1,1):
        for sy in (-1,1):
            b.beam("scale", (sx*.717,sy*.717,.036),
                   (sx*w,sy*w,h), .094,.107)
    _frustum_rect(b, "concrete", h-.007,.935, -w,w,-w,w,
                  -.414,.414,-.414,.414)
    _hollow_frustum_rect(b, "rustic_ceramic", .933,1.203,
                         .398,.398,.27,.27, .315,.315,.239,.239)
    b.box("black", (0,0,.944), (.555,.555,.024))
    for sign in (-1,1):
        b.box("tarnish", (0,sign*.277,1.216), (.628,.083,.048), bevel=.009)
        b.box("tarnish", (sign*.277,0,1.216), (.083,.468,.048), bevel=.009)
        b.box("rustic_ceramic", (sign*.156,-.699,.05), (.304,.274,.1), bevel=.016)
        for row in range(3):
            y = -.820+.027*row
            b.box(("concrete","rustic_ceramic","enamel")[row],
                  (sign*(.241-.005*row), (y-.427)*.5, .164+.129*row),
                  (.149-.01*row,-y-.427,.129), bevel=.016)
        b.box("charcoal", (sign*.173,-.628,.286), (.021,.409,.373))
    _frustum_rect(b, "rustic_ceramic", .482,.604, -.303,.303,-.783,-.413,
                  -.26,.26,-.699,-.413)
    b.box("enamel", (0,-.747,.508), (.551,.078,.063), bevel=.015)
    b.box("black", (0,-.438,.288), (.35,.035,.405))
    b.box("charcoal", (0,-.634,.479), (.33,.401,.018))
    b.box("scale", (0,-.634,.105), (.331,.393,.018))

    # Only the working state shows the hot bed and the embers at its front.
    glow.box("hot", (0,-.62,.123), (.296,.22,.023))
    for j in range(4):
        for i in range(5):
            x = (i-2)*.061 + .006*(j%2)
            y = -.522-j*.068
            size = .049+.006*((i+2*j)%3)
            b.box("charcoal" if (i+j)%3 else "black", (x,y,.129),
                  (size,.061,.041), rot=(.27,.36,.48*i+.07*j))
    # Faceted glowing molten coal lumps on the ember grate.
    for cx, cy, cz, cs in (
        (-0.10, -0.64, 0.165, 0.068),
        (0.0, -0.62, 0.175, 0.082),
        (0.11, -0.65, 0.16, 0.062),
        (-0.04, -0.68, 0.15, 0.052),
        (0.06, -0.67, 0.152, 0.056),
    ):
        glow.box("molten", (cx, cy, cz-.009), (cs*.77, cs*.68, cs*.5), rot=(.25,.35,cx*5))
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
