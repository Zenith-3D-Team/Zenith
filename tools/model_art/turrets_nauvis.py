"""Nauvis turrets and land mine for the Foundry 3D pack (Batch 016 rework).

Matched to Factorio 2.1 real in-game entity sprites (NOT inventory icons):
  - laser-turret:        open X/A-frame skeletal steel base with twin side
                         capacitor drums (verdigris + copper), low swivel yoke,
                         slim dog-leg articulated arm, curved rear power cable,
                         sleek white/enamel-and-amber laser head with slotted
                         cooling louvers, side sensor pod (green LED), and
                         4-prong open emitter tip.
  - flamethrower-turret: low compact horizontal pipe header between twin Zenith
                         couplings, sloped dark-iron valve plate + open gauge
                         bay, splayed rust-iron Y-frame front stabilizer legs,
                         curved corrugated supply hose + twin black side lines,
                         elevated (~30 deg) cylindrical cannon with silver-grey
                         riveted breech sleeve, coiled underside hose,
                         perforated muzzle heat shroud, and hanging glowing
                         pilot igniter pod.
  - artillery-turret:    low octagonal weathered dark-steel base with yellow
                         corner buttresses and crisp hazard trim strips, smooth
                         concave cast-gunmetal bowl collar + NE valve wheel,
                         low-slung exposed cast-steel breech carriage with
                         curved horseshoe rear bumper (twin red lamps), coiled
                         copper springs/hoses, and a very long thick smooth-
                         tapered steel howitzer barrel elevated at 26 deg with
                         a crisp matte-black mid-barrel recoil slot/step.
  - land-mine:           low weathered olive-brown/rusty steel disc, 12 short
                         curved beveled outer rim fins, dark recessed annular
                         moat, and textured warm cast-iron diamond/waffle-grid
                         pressure plate (no lime-green tabs or white plate).

Blender coordinates: Z up, +Y north, -Y south.
Exports via forge.Model -> Godot Y-up, -Z north (godot((x,y,z)) = (x,z,-y)).
"""
from math import cos, pi, radians, sin, sqrt, tau

import finish
from fittings import coupling
from forge import Model, X, Y, Z, add, basis, cross, dot, godot, mul, sub, unit
from mechanisms import corrugated_hose, curved_pipe

LASER_PIVOT = (0.0, 0.0, 0.45)
FLAME_PIVOT = (0.0, 0.19, 0.86)
ARTY_PIVOT = (0.0, 0.0, 1.44)

FLAME_PORTS = (
    ((-1.0, -1.0), (-1, 0)),
    ((1.0, -1.0), (1, 0)),
)


# =============================================================================
# Shared Geometry Helpers
# =============================================================================

def _bolt_ring(part, center, axis, radius, count, mat="rustic_steel", head_r=0.020, height=0.024):
    """Ring of hexagonal bolt heads seated on a plane perpendicular to `axis`."""
    w = unit(axis)
    u, v = basis(w)
    for i in range(count):
        a = i * tau / count
        off = add(mul(u, radius * cos(a)), mul(v, radius * sin(a)))
        p0 = add(center, off)
        part.cyl(mat, p0, add(p0, mul(w, height)), head_r, 6)


def _rivet_line(part, p0, p1, normal, count, mat="rustic_steel", r=0.015, h=0.016):
    """Row of small stud rivets along segment p0..p1 protruding along `normal`."""
    n = unit(normal)
    for i in range(count):
        t = 0.5 if count == 1 else i / (count - 1)
        pos = add(mul(p0, 1.0 - t), mul(p1, t))
        part.cyl(mat, pos, add(pos, mul(n, h)), r, 6)


def _lathe(part, mat, profile_rz, n=20, center_xy=(0.0, 0.0), closed=True, smooth=True):
    """Revolve an (r, z) polyline around vertical axis through `center_xy`.

    Profile points should run CCW in the (r, z) plane for outward normals when
    closed=True; each segment normal is derived from the edge tangent so smooth
    shading never points inward on concave bowls or domes.
    """
    cx, cy = center_xy
    pts = list(profile_rz)
    seg_count = len(pts) if closed else len(pts) - 1
    rings = []
    for r, z in pts:
        rings.append([
            (cx + r * cos(tau * i / n), cy + r * sin(tau * i / n), z)
            for i in range(n)
        ])

    for k in range(seg_count):
        k2 = (k + 1) % len(pts)
        r0, z0 = pts[k]
        r1, z1 = pts[k2]
        dr = r1 - r0
        dz = z1 - z0
        seg_len = sqrt(dr * dr + dz * dz)
        if seg_len < 1e-8 or (r0 < 1e-6 and r1 < 1e-6):
            continue
        # Outward radial/vertical normal for CCW (r, z) profile.
        nr = dz / seg_len
        nz = -dr / seg_len
        ring0, ring1 = rings[k], rings[k2]
        for i in range(n):
            j = (i + 1) % n
            a0 = tau * i / n
            a1 = tau * j / n
            if smooth:
                n0 = unit((nr * cos(a0), nr * sin(a0), nz))
                n1 = unit((nr * cos(a1), nr * sin(a1), nz))
                norms = [n0, n1, n1, n0]
            else:
                am = 0.5 * (a0 + a1)
                if j == 0:
                    am = a0 + pi / n
                nm = unit((nr * cos(am), nr * sin(am), nz))
                norms = [nm, nm, nm, nm]
            if r0 < 1e-6:
                part.face(mat, [ring0[0], ring1[j], ring1[i]], [(0.5, 0), (1, 1), (0, 1)],
                          [norms[0], norms[2], norms[3]] if smooth else norms[:3])
            elif r1 < 1e-6:
                part.face(mat, [ring0[i], ring0[j], ring1[0]], [(0, 0), (1, 0), (0.5, 1)],
                          [norms[0], norms[1], norms[2]] if smooth else norms[:3])
            else:
                part.face(mat, [ring0[i], ring0[j], ring1[j], ring1[i]],
                          [(0, 0), (1, 0), (1, 1), (0, 1)], norms)


def _curved_fin(part, mat, angle, profile_rz, thickness=0.030):
    """Extrude a vertical beveled (r, z) fin profile centered on azimuth `angle`."""
    c, s = cos(angle), sin(angle)
    yh = thickness * 0.5
    pts = [(r * c + yh * s, r * s - yh * c, z) for r, z in profile_rz]
    offset = (-s * thickness, c * thickness, 0.0)
    part.prism(mat, pts, offset)


def _orient_point(origin, u, v, w, x, y, z):
    """Local (u, v, w) frame point -> world Blender coordinates."""
    return add(origin, add(add(mul(u, x), mul(v, y)), mul(w, z)))


def _oriented_box(part, mat, origin, u, v, w, center_local, size_local):
    """Axis-aligned box in arbitrary orthonormal frame (u, v, w)."""
    cx, cy, cz = center_local
    hx, hy, hz = size_local[0] * 0.5, size_local[1] * 0.5, size_local[2] * 0.5

    def p(sx, sy, sz):
        return _orient_point(origin, u, v, w, cx + sx * hx, cy + sy * hy, cz + sz * hz)

    faces = [
        (p(-1, -1, -1), p(1, -1, -1), p(1, -1, 1), p(-1, -1, 1)),
        (p(1, 1, -1), p(-1, 1, -1), p(-1, 1, 1), p(1, 1, 1)),
        (p(1, -1, -1), p(1, 1, -1), p(1, 1, 1), p(1, -1, 1)),
        (p(-1, 1, -1), p(-1, -1, -1), p(-1, -1, 1), p(-1, 1, 1)),
        (p(-1, -1, 1), p(1, -1, 1), p(1, 1, 1), p(-1, 1, 1)),
        (p(-1, 1, -1), p(1, 1, -1), p(1, -1, -1), p(-1, -1, -1)),
    ]
    mid = _orient_point(origin, u, v, w, cx, cy, cz)
    for f in faces:
        pts = list(f)
        if dot(cross(sub(pts[1], pts[0]), sub(pts[2], pts[0])), sub(pts[0], mid)) < 0:
            pts.reverse()
        part.face(mat, pts)


def _oriented_cyl(part, mat, origin, u, v, w, s0, s1, r, n=16, r2=None, lat=0.0, lift=0.0, caps=True):
    """Cylinder aligned along local +v axis."""
    p0 = _orient_point(origin, u, v, w, lat, s0, lift)
    p1 = _orient_point(origin, u, v, w, lat, s1, lift)
    part.cyl(mat, p0, p1, r, n, r2=r2, caps=caps)


def _oriented_ring(part, mat, origin, u, v, w, s0, s1, outer, inner, n=16, lat=0.0, lift=0.0):
    """Hollow ring aligned along local +v axis."""
    p0 = _orient_point(origin, u, v, w, lat, s0, lift)
    p1 = _orient_point(origin, u, v, w, lat, s1, lift)
    part.ring(mat, p0, p1, outer, inner, n)


def _capacitor_drum(part, center, axis, radius, length, body_mat, cap_mat="rustic_brass"):
    """Compact horizontal capacitor drum with domed end caps, clamp straps, and terminals."""
    w = unit(axis)
    half = length * 0.5
    p0 = add(center, mul(w, -half))
    p1 = add(center, mul(w, half))
    part.cyl(body_mat, p0, p1, radius, 14)
    for sgn in (-1.0, 1.0):
        end = add(center, mul(w, sgn * half))
        part.cyl(cap_mat, end, add(end, mul(w, sgn * 0.045)), radius * 0.90, 12, r2=radius * 0.54)
        b0 = add(end, mul(w, sgn * 0.045))
        b1 = add(end, mul(w, sgn * 0.095))
        part.cyl("charcoal", b0, b1, radius * 0.30, 8)
    for t in (-0.34, 0.34):
        sc = add(center, mul(w, t * length))
        part.cyl("iron", add(sc, mul(w, -0.024)), add(sc, mul(w, 0.024)), radius * 1.10, 12)


def _arc_beam(part, mat, center, r, z, a0, a1, width, height, segs=16):
    """Curved horizontal arc beam swept between angles a0 and a1 (radians, 0 = +X)."""
    for i in range(segs):
        t0 = a0 + (a1 - a0) * (i / segs)
        t1 = a0 + (a1 - a0) * ((i + 1) / segs)
        p0 = (center[0] + r * cos(t0), center[1] + r * sin(t0), z)
        p1 = (center[0] + r * cos(t1), center[1] + r * sin(t1), z)
        part.beam(mat, p0, p1, width, height, up=Z)


def _coil_spring(part, mat, p0, p1, radius, turns=5, wire_r=0.018, segs_per_turn=8):
    """Compact helical spring built from short cylinder links between p0 and p1."""
    axis_v = sub(p1, p0)
    length = sqrt(dot(axis_v, axis_v))
    if length < 1e-6:
        return
    w = mul(axis_v, 1.0 / length)
    u, v = basis(w)
    total = turns * segs_per_turn
    pts = []
    for i in range(total + 1):
        t = i / total
        ang = t * turns * tau
        c = add(p0, mul(axis_v, t))
        pts.append(add(c, add(mul(u, radius * cos(ang)), mul(v, radius * sin(ang)))))
    for i in range(total):
        part.cyl(mat, pts[i], pts[i + 1], wire_r, 6, caps=False)


# =============================================================================
# 1. Laser Turret (2x2, overhang 0.3, budget <= 10,000)
# =============================================================================

def build_laser_turret():
    """Open X/A-frame skeletal steel base, slim dog-leg arm, white/amber laser head."""
    m = Model("laser-turret")
    b = m.body

    # Four open trestles, with a cross-tie between the shoes of each pair.
    # The inner rails carry the rotary bearing, the two outriggers carry capacitors.
    b.cyl("charcoal", (0, 0, 0), (0, 0, 0.10), 0.27, 8)
    b.cyl("black", (0, 0, 0.08), (0, 0, 0.42), 0.20, 12, r2=0.25)
    b.ring("charcoal", (0, 0, 0.39), LASER_PIVOT, 0.32, 0.21, 12)
    for x in (-1, 1):
        for y in (-1, 1):
            finish_mat = "enamel" if x == y == -1 else "iron"
            shoes, shoulders = [], []
            for i in (0, 1):
                shoe = (x * (0.56 + 0.26*i), y * (0.57 - 0.18*i) + (0.33 if y == 1 else 0), 0.046)
                joint = (x * (0.14 + 0.23*i), y * (0.34 - 0.16*i), 0.58 if y == 1 else 0.48)
                shoes.append(shoe)
                shoulders.append(joint)
                b.beam(finish_mat, shoe, joint, 0.060, 0.052)
                b.beam("charcoal", (0, 0, 0.03), shoe, 0.048, 0.042)
                b.box("iron", (shoe[0], shoe[1], 0.037), (0.094, 0.094, 0.074))
                for pt in (shoe, joint):
                    b.cyl("rustic_copper", add(pt, (0, 0, 0.018)), add(pt, (0, 0, 0.065)), 0.029, 6)
            b.beam("iron", *shoes, 0.055, 0.054)
            b.beam(finish_mat, *shoulders, 0.09, 0.057)
            b.beam("rustic_steel", shoulders[1], (x * 0.30, 0, 0.42), 0.057)
            b.beam("iron", shoulders[0], (0, y * 0.31, 0.40), 0.055)

    # The cable runs inside the foot pads, between the two drum terminals.
    for sign, mat in ((1, "verdigris"), (-1, "rustic_copper")):
        _capacitor_drum(b, (0.46*sign, -0.17*sign, 0.395),
                        (0.84*sign, -0.52*sign, -0.12), 0.130, 0.30, mat, "gunmetal")
        b.beam("iron", (0.33*sign, 0, 0.38), (0.58*sign, -0.21*sign, 0.19), 0.086)
        curved_pipe(b, "rubber", [(0.65*sign, -0.29*sign, 0.36), (0.69*sign, -0.44*sign, 0.12),
                    (0.22*sign, -0.56*sign, 0.067), (-0.24*sign, -0.43*sign, 0.115),
                    (-0.38*sign, 0.11*sign, 0.30)], 0.029, n=8, bend_r=0.13, flanges=False)

    # The client lowers the whole moving assembly by 55% of its height.
    # The socket stays on the base, allowing the narrow central slide to nest.
    b.cyl("charcoal", (0, 0, 0.42), (0, 0, 0.58), 0.26, 12, r2=0.19)
    for x in (-0.18, 0.18):
        b.box("rustic_brass", (x, 0, 0.59), (0.10, 0.24, 0.20), bevel=0.025)
        b.cyl("rustic_copper", (x, 0, 0.61), (x*1.4, 0, 0.61), 0.052, 8)
    b.ring("iron", (0, 0, 0.54), (0, 0, 0.98), 0.133, 0.101, 12)
    h = m.part("anim_turret_head", pivot=LASER_PIVOT)
    h.cyl("gunmetal", (0, 0, 0.91), (0, 0, 1.12), 0.092, 10)
    knee = (0, 0.29, 1.49)
    for x in (-0.071, 0.071):
        h.beam("charcoal", (x, 0, 1.06), add(knee, (x, 0, 0)), 0.071, 0.104, up=Y)
        h.beam("iron", add(knee, (x, 0, 0)), (x, -0.18, 2.00), 0.067, 0.11, up=Y)
    for _, y, z in ((0, 0, 1.08), knee, (0, -0.18, 1.99)):
        h.cyl("iron", (-0.12, y, z), (0.12, y, z), 0.083, 10)
        h.cyl("rustic_copper", (-0.14, y, z), (0.14, y, z), 0.043, 8)
    h.box("charcoal", (0, -0.14, 2.04), (0.31, 0.31, 0.14), bevel=0.022)
    curved_pipe(h, "rubber", [(0, 0, 1.08), (-0.09, -0.29, 1.06), (-0.11, -0.55, 1.60),
                (-0.13, -0.92, 1.65), (0.045, -0.97, 1.88), (0, -0.76, 2.21), (0, -0.51, 2.285)],
                0.035, n=8, bend_r=0.16, flanges=False)

    head_o = (0, 0.048, 2.285)
    u_c, v_c, w_c = X, Y, Z

    def cp(s, lat=0.0, lift=0.0):
        return _orient_point(head_o, u_c, v_c, w_c, lat, s, lift)

    # The three vents cross the shoulders of the housing. A thin central
    # spine leaves the dark slots visible from above as well as the sides.
    h.box("black", cp(-0.31), (0.31, 0.49, 0.31), bevel=0.04)
    h.box("gunmetal", cp(-0.55), (0.37, 0.075, 0.37), bevel=0.03)
    for x in (-0.109, 0.109):
        for z in (-0.108, 0.108):
            h.cyl("rustic_copper", cp(-0.587, x, z), cp(-0.628, x, z), 0.035, 6)
    h.cyl("charcoal", cp(-0.56), cp(-0.63), 0.061, 10)
    for y in (-0.475, -0.345, -0.215, -0.085):
        h.box("enamel", cp(y), (0.415, 0.077, 0.41), bevel=0.032)
    h.box("enamel", cp(-0.30, 0, 0.188), (0.094, 0.48, 0.044), bevel=0.016)
    for side in (-1, 1):
        x = side*0.208
        h.box("rustic_brass", cp(-0.23, x, -0.145), (0.07, 0.28, 0.106), bevel=0.021)
        for y in (-0.30, -0.16):
            h.cyl("rustic_copper", cp(y, x, -0.145), cp(y, side*0.264, -0.145), 0.035, 8)
        h.box("enamel", cp(0.145, side*0.162, -0.155), (0.047, 0.50, 0.066))

    h.cyl("ochre", cp(-0.078), cp(0.31), 0.16, 16)
    for y in (-0.04, 0.23):
        h.cyl("rustic_brass", cp(y), cp(y+0.032), 0.172, 16)
    # Offset rangefinder on the right-hand rail, with a forward green lens.
    h.box("rustic_brass", cp(0.133, 0.205, 0.097), (0.16, 0.087, 0.08))
    h.box("ochre", cp(0.173, 0.275, 0.137), (0.145, 0.25, 0.16), bevel=0.023)
    h.cyl("charcoal", cp(0.289, 0.275, 0.137), cp(0.312, 0.275, 0.137), 0.062, 8)
    h.cyl("lime", cp(0.311, 0.275, 0.137), cp(0.319, 0.275, 0.137), 0.043, 8)
    h.box("ceramic", cp(0.455), (0.49, 0.25, 0.43), bevel=0.074)
    h.cyl("charcoal", cp(0.56), cp(0.59), 0.169, 12)
    h.ring("rustic_brass", cp(0.585), cp(0.61), 0.091, 0.062, 12)
    h.cyl("black", cp(0.585), cp(0.596), 0.064, 12)

    # Four struts suspend the exit pupil in front of the hood.
    tip_s = 0.77
    _oriented_ring(h, "gunmetal", head_o, u_c, v_c, w_c, tip_s - 0.03, tip_s + 0.03, 0.085, 0.048, 10)
    _oriented_cyl(h, "rustic_copper", head_o, u_c, v_c, w_c, tip_s - 0.045, tip_s - 0.015, 0.072, 10)
    _oriented_cyl(h, "black", head_o, u_c, v_c, w_c, tip_s - 0.02, tip_s + 0.032, 0.048, 10)
    for a_deg in (45, 135, 225, 315):
        a = radians(a_deg)
        p_base = cp(0.55, 0.155 * cos(a), 0.155 * sin(a))
        p_tip = cp(tip_s, 0.072 * cos(a), 0.072 * sin(a))
        h.beam("rustic_steel", p_base, p_tip, 0.024, 0.024, up=w_c)
        # Tiny copper collar where prong meets hood.
        h.cyl("rustic_copper", p_base, add(p_base, mul(unit(sub(p_tip, p_base)), 0.045)), 0.022, 6)

    return m


# =============================================================================
# 2. Flamethrower Turret (2x3, overhang 0.4, budget <= 10,000)
# =============================================================================

def _flame_shield(h, point):
    """Wrap three rows of open vents round the black fuel lance."""
    h.cyl("black", point(0.19), point(0.83), 0.112, 16)
    for row in range(3):
        center = 0.30 + row * 0.20
        for k in range(6):
            angle = (k + (row % 2) * 0.5) * tau / 6

            def surface(ds, da, radius):
                return point(center + ds, radius * cos(angle + da), radius * sin(angle + da))

            # Four edges of the unrolled cell, with a vertex at every midpoint.
            # Half-cell staggering gives matching boundaries on adjacent rows.
            outer, inner, rim, bore = [], [], [], []
            for j in range(8):
                c, v = cos(j * pi/4), sin(j * pi/4)
                outer.append(surface(round(c)*0.10, round(v)*pi/6, 0.179))
                inner.append(surface(round(c)*0.10, round(v)*pi/6, 0.159))
                rim.append(surface(c*0.065, v*0.38, 0.179))
                bore.append(surface(c*0.062, v*0.36, 0.159))
            for i in range(8):
                h.face("rustic_sienna", [outer[i-1], outer[i], rim[i], rim[i-1]])
                h.face("iron", [rim[i-1], rim[i], bore[i], bore[i-1]])
                h.face("charcoal", [inner[i], inner[i-1], bore[i-1], bore[i]])


def build_flamethrower_turret():
    """Compact pipe header, splayed rust Y-frame legs, elevated perforated nozzle."""
    m = Model("flamethrower-turret")
    b = m.body

    # Exact twin Zenith pipe couplings flush at tile boundaries x = +-1.0, y = -1.0.
    for face, normal in FLAME_PORTS:
        coupling(b, face, normal, "zenith", horizontal=True)

    # Compact low horizontal pipe header bridging west and east couplings.
    b.cyl("tank_steel", (-0.80, -1.0, 0.50), (0.80, -1.0, 0.50), 0.28, 16)
    for sx in (-0.72, -0.44, 0.44, 0.72):
        b.cyl("iron", (sx - 0.026, -1.0, 0.50), (sx + 0.026, -1.0, 0.50), 0.305, 16)
    # Compact dark-steel mounting feet beneath the manifold collar.
    for sx in (-0.54, 0.54):
        b.box("charcoal", (sx, -1.0, 0.14), (0.14, 0.46, 0.28))

    # Compact low riveted central valve saddle box (NO oversized boxy orange top slab!).
    b.box("gunmetal", (0.0, -0.998, 0.34), (0.76, 0.54, 0.64), bevel=0.03)
    # Sloped riveted steel rear/south service face plate (-Y side, visible in ref-north.png).
    rear_plate = [
        (-0.49, -1.49, 0.012),
        (0.49, -1.49, 0.012),
        (0.365, -1.272, 0.68),
        (-0.365, -1.272, 0.68),
    ]
    b.prism("rustic_steel", rear_plate, (0.0, 0.14, 0.0))
    # Dark recessed inspection cutout and small valve handwheel seated proud of sloped face.
    b.box("black", (-0.108, -1.419, 0.27), (0.24, 0.06, 0.22), rot=(-0.316, 0, 0))
    b.box("iron", (-0.108, -1.394, 0.40), (0.24, 0.04, 0.04))
    _rivet_line(b, (-0.28, -1.45, 0.14), (0.28, -1.45, 0.14), (0, -1, 0), 5, mat="charcoal")
    b.ring("rustic_steel", (0.18, -1.416, 0.26), (0.18, -1.468, 0.26), 0.105, 0.078, 10)
    b.cyl("iron", (0.18, -1.33, 0.26), (0.18, -1.480, 0.26), 0.026, 6)
    for k in range(4):
        a = k * pi * 0.5 + 0.4
        b.cyl("rustic_steel", (0.18, -1.445, 0.26),
              (0.18 + 0.088 * cos(a), -1.445, 0.26 + 0.088 * sin(a)), 0.014, 6)

    # Low open recessed top manifold bay framed in weathered rust steel (NOT a giant brick).
    b.box("black", (0.0, -0.96, 0.626), (0.62, 0.44, 0.10))
    for sx in (-0.30, 0.30):
        b.box("rustic_sienna", (sx, -0.96, 0.72), (0.08, 0.48, 0.12))
    b.box("rustic_sienna", (0.0, -1.16, 0.72), (0.64, 0.08, 0.12))
    b.box("rustic_sienna", (0.0, -0.76, 0.72), (0.64, 0.08, 0.12))
    # Tiny recessed pressure gauge with white dial + red needle inside the top bay.
    b.cyl("iron", (-0.08, -0.96, 0.65), (-0.08, -0.96, 0.78), 0.075, 12)
    b.cyl("rustic_enamel", (-0.08, -0.96, 0.775), (-0.08, -0.96, 0.790), 0.058, 12)
    b.beam("signal_red", (-0.08, -0.96, 0.796), (-0.04, -0.92, 0.796), 0.014, 0.010)
    # Curved small dark internal elbow pipe beside gauge.
    curved_pipe(
        b, "rustic_steel",
        [(-0.20, -0.98, 0.72), (-0.16, -0.86, 0.76), (0.08, -0.86, 0.76), (0.14, -0.98, 0.72)],
        0.026, n=6, bend_r=0.05, flanges=False,
    )
    # Tiny green/dark indicator pin.
    b.cyl("charcoal", (0.18, -0.96, 0.65), (0.18, -0.96, 0.77), 0.036, 8)
    b.cyl("signal_red", (0.18, -0.96, 0.765), (0.18, -0.96, 0.790), 0.024, 8)

    for side in (-1, 1):
        b.cyl("rustic_sienna", (0.383*side, -1, 0.50), (0.44*side, -1, 0.50), 0.352, 16)
        _bolt_ring(b, (0.448*side, -1, 0.50), (side, 0, 0), 0.319, 10, head_r=0.024)
        b.beam("iron", (side*0.455, -1.455, 0.04), (side*0.35, -1.247, 0.68), 0.045)

    # Central sleek iron fuel spine running forward from manifold to turret pedestal (open flanks!).
    b.cyl("iron", (0.0, -0.70, 0.36), (0.0, 0.38, 0.36), 0.165, 12)
    b.box("charcoal", (0.0, -0.18, 0.14), (0.28, 0.96, 0.28))
    b.cyl("rustic_sienna", (0.0, 0.19, 0.22), (0.0, 0.19, 0.68), 0.24, 12)
    b.ring("iron", (0.0, 0.19, 0.64), (0.0, 0.19, 0.76), 0.31, 0.20, 14)
    b.ring("rustic_steel", (0.0, 0.19, 0.74), (0.0, 0.19, 0.86), 0.33, 0.22, 16)
    b.cyl("black", (0.0, 0.19, 0.76), (0.0, 0.19, 0.82), 0.22, 12)
    _bolt_ring(b, (0.0, 0.19, 0.86), Z, 0.275, 8, mat="rustic_steel", head_r=0.018, height=0.022)

    # The pressed web bridges the two outriggers below the swivel.
    b.prism("rustic_sienna", [(0, 0.39, 0.235), (0.62, 1.14, 0.235),
            (0, 0.98, 0.235), (-0.62, 1.14, 0.235)], (0, 0, 0.049))
    # Iconic splayed diagonal rust-iron Y-frame stabilizer legs (opposite the twin pipe couplings!).
    # Matches ref-north/ref-east/ref-south/ref-west: clean thin triangular wing gusset + two bolted feet.
    for sgn in (-1.0, 1.0):
        wing = [
            (0.0, 0.30, 0.16),
            (sgn * 0.22, 0.30, 0.16),
            (sgn * 0.86, 1.16, 0.14),
            (sgn * 0.60, 1.24, 0.14),
            (0.0, 0.74, 0.16),
        ]
        b.prism("rustic_sienna", wing, (0.0, 0.0, 0.10))
        # Diagonal stiffening rib beam running down the spine of each leg.
        b.beam("iron", (sgn * 0.16, 0.36, 0.28), (sgn * 0.74, 1.14, 0.22), 0.085, 0.065, up=Z)
        # Bolted steel clamp collar near outer end of each wing.
        b.box("charcoal", (sgn * 0.68, 1.08, 0.24), (0.24, 0.20, 0.08), rot=(0.0, 0.0, -sgn * 0.65))
        _rivet_line(b, (sgn * 0.60, 1.00, 0.28), (sgn * 0.76, 1.16, 0.28), Z, 2, mat="rustic_steel", r=0.022, h=0.022)
        # Angled iron ankle strut down to grounded footpad.
        b.beam("iron", (sgn * 0.72, 1.12, 0.19), (sgn * 0.79, 1.16, 0.05), 0.09, 0.10, up=Z)
        b.box("charcoal", (sgn * 0.79, 1.16, 0.045), (0.17, 0.20, 0.09), rot=(0.0, 0.0, -sgn * 0.65))

    # Signature thick ribbed corrugated supply hose sweeping along the west (-X) side!
    corrugated_hose(
        b, "hose_brown",
        [(-0.24, -0.72, 0.64), (-0.42, -0.34, 0.44), (-0.36, 0.08, 0.50), (-0.22, 0.20, 0.72)],
        0.072, segs=10, ring_step=0.10, rib_mat="iron",
    )
    # Twin thin dark braided/rubber side fuel hoses looping along the east (+X) side!
    for dx, dz in ((0.0, 0.0), (0.065, -0.045)):
        curved_pipe(
            b, "rubber",
            [(0.24 + dx, -0.74, 0.64 + dz), (0.36 + dx, -0.30, 0.34 + dz),
             (0.36 + dx, 0.14, 0.34 + dz), (0.22 + dx, 0.22, 0.70 + dz)],
            0.022, n=6, bend_r=0.09, flanges=False,
        )

    # --- Rotating elevated cylindrical flamethrower cannon (pivot = (0, 0.19, 0.86)) ---
    h = m.part("anim_turret_head", pivot=FLAME_PIVOT, axis=Z, motion=None)
    py = FLAME_PIVOT[1]

    # Compact swivel yoke and vertical toothed elevation rack (no boxy orange gun shield!).
    h.cyl("iron", (0.0, py, 0.86), (0.0, py, 0.98), 0.24, 12)
    h.box("gunmetal", (0.0, py + 0.02, 1.08), (0.26, 0.26, 0.24))
    # Small dark ribbed elevation strut right below the breech.
    for z_r in (0.98, 1.04, 1.10, 1.16):
        h.box("charcoal", (0.0, py + 0.16, z_r), (0.12, 0.08, 0.032))
    # Flanking compact trunnion ears.
    for sx in (-0.18, 0.18):
        h.cyl("rustic_steel", (sx - 0.04, py, 1.24), (sx + 0.04, py, 1.24), 0.085, 10)
        h.cyl("iron", (sx - 0.055, py, 1.24), (sx + 0.055, py, 1.24), 0.042, 8)

    # Main cylindrical flamethrower cannon elevated sharply upward (~31 deg facing +Y north)!
    trun_o = (0.0, py, 1.32)
    elev = radians(31.0)
    u_b = X
    v_b = unit((0.0, cos(elev), sin(elev)))
    w_b = unit(cross(u_b, v_b))

    def bp(s, lat=0.0, lift=0.0):
        return _orient_point(trun_o, u_b, v_b, w_b, lat, s, lift)

    # 1. Rear armored silver-grey cylindrical breech sleeve (s = -0.44 .. +0.20).
    _oriented_cyl(h, "rustic_steel", trun_o, u_b, v_b, w_b, -0.40, 0.20, 0.205, 16)
    _oriented_cyl(h, "iron", trun_o, u_b, v_b, w_b, -0.48, -0.40, 0.145, 14)
    _oriented_cyl(h, "charcoal", trun_o, u_b, v_b, w_b, -0.53, -0.48, 0.115, 12)
    # Clamping ribs & side rectangular feed housing on the silver sleeve.
    for s_rib in (-0.36, -0.02, 0.17):
        _oriented_cyl(h, "gunmetal", trun_o, u_b, v_b, w_b, s_rib - 0.025, s_rib + 0.025, 0.222, 16)
    _oriented_box(h, "iron", trun_o, u_b, v_b, w_b, (0.0, -0.02, -0.22), (0.28, 0.34, 0.10))
    # Rear dark elbow manifold for hanging braided hose.
    _oriented_box(h, "gunmetal", trun_o, u_b, v_b, w_b, (0.0, 0.18, -0.22), (0.24, 0.18, 0.14))

    # Signature coiled corrugated braided fuel hose curving underneath the breech!
    corrugated_hose(
        h, "hose_brown",
        [bp(-0.48), bp(-0.62, 0.15, -0.07), bp(-0.49, 0.27, -0.27), bp(-0.14, 0.27, -0.35),
         bp(0.18, 0.06, -0.30)],
        0.055, segs=8, ring_step=0.065, rib_mat="iron",
    )

    # Paired bolted inspection plates and a raised sight on the breech.
    for side in (-1, 1):
        _oriented_box(h, "iron", trun_o, u_b, v_b, w_b, (0.205*side, -0.195, 0), (0.073, 0.24, 0.14))
        for distance in (-0.275, -0.122):
            h.cyl("gunmetal", bp(distance, 0.223*side), bp(distance, 0.26*side), 0.031, 6)
    _oriented_box(h, "gunmetal", trun_o, u_b, v_b, w_b, (-0.075, -0.18, 0.195), (0.103, 0.22, 0.059))
    for d in (-0.25, -0.11):
        h.cyl("iron", bp(d, -0.075, 0.217), bp(d, -0.075, 0.242), 0.024, 6)
    # 2. Perforated dark-iron/rusted muzzle heat shroud (s = +0.20 .. +0.84).
    _flame_shield(h, bp)
    h.ring("iron", bp(0.782), bp(0.865), 0.194, 0.124, 16)
    # Warm glowing orange muzzle rim & deep dark interior bore.
    _oriented_ring(h, "rustic_copper", trun_o, u_b, v_b, w_b, 0.84, 0.90, 0.186, 0.132, 16)
    _oriented_cyl(h, "black", trun_o, u_b, v_b, w_b, 0.66, 0.80, 0.132, 14)

    # 3. Signature hanging amber/orange pilot igniter pod right below the muzzle tip!
    pod_c0 = bp(0.84, 0.0, -0.25)
    pod_c1 = bp(0.96, 0.0, -0.21)
    h.cyl("rustic_copper", pod_c0, pod_c1, 0.079, 10)
    h.cyl("rustic_brass", bp(0.94, 0.0, -0.21), bp(0.99, 0.0, -0.19), 0.068, 10)
    h.cyl("lamp", bp(0.96, 0.0, -0.18), bp(1.00, 0.0, -0.09), 0.063, 10, r2=0.043)
    # Thin bracket struts and black curved igniter fuel tube linking back under shroud.
    for sx in (-0.045, 0.045):
        h.beam("iron", bp(0.80, sx, -0.14), bp(0.86, sx, -0.22), 0.018, 0.018, up=w_b)
    curved_pipe(
        h, "rubber",
        [bp(0.84, 0.0, -0.26), bp(0.64, 0.0, -0.32), bp(0.38, 0.0, -0.26), bp(0.24, 0.0, -0.18)],
        0.020, n=6, bend_r=0.08, flanges=False,
    )

    return m


# =============================================================================
# 3. Artillery Turret (3x3, overhang 3.0, centre 0.5, budget <= 10,000)
# =============================================================================

def build_artillery_turret():
    """Low octagonal hazard-corner bunker base, cast concave bowl, long sleek howitzer."""
    m = Model("artillery-turret")
    b = m.body

    # Clipped square plinth under the round bearing. Keep the heavy outer
    # socket on the ground when the client kicks the head back on firing.
    for z, height, width, cut, mat in ((0, 0.14, 1.49, 0.78, "black"),
                                      (0.135, 0.68, 1.435, 0.83, "charcoal"),
                                      (0.81, 0.12, 1.41, 0.81, "iron")):
        outline = [(width, cut), (cut, width), (-cut, width), (-width, cut),
                   (-width, -cut), (-cut, -width), (cut, -width), (width, -cut)]
        b.prism(mat, [(x, y, z) for x, y in outline], (0, 0, height))
    for x in (-1, 1):
        for y in (-1, 1):
            b.box("warning_yellow", (1.27*x, 1.055*y, 0.51), (0.46, 0.35, 0.89), bevel=0.065)
            b.box("black", (1.29*x, 1.09*y, 0.53), (0.45, 0.35, 0.21), bevel=0.035)
            b.box("iron", (1.25*x, 1.035*y, 0.92), (0.36, 0.33, 0.14), bevel=0.028)
            for side in (-1, 1):
                v = (1.25*x + side*0.107, 1.04*y, 0.985)
                b.cyl("black", v, add(v, (0, 0, 0.043)), 0.037, 6)
    # Eight chunky yellow/ochre angled corner buttresses with crisp hazard strips!
    for i in range(8):
        a = (i + 0.5) * pi * 0.25
        c, s = cos(a), sin(a)
        bx, by = 1.445 * c, 1.445 * s
        b.box("warning_yellow", (bx, by, 0.48), (0.30, 0.30, 0.66), bevel=0.02, rot=(0.0, 0.0, a))
        # Dark steel toe clamp & mid brace bar wrapping each corner.
        b.box("charcoal", (1.47 * c, 1.47 * s, 0.17), (0.24, 0.32, 0.22), rot=(0.0, 0.0, a))
        b.box("iron", (1.45 * c, 1.45 * s, 0.54), (0.24, 0.32, 0.12), rot=(0.0, 0.0, a))
        b.box("gunmetal", (1.445 * c, 1.445 * s, 0.82), (0.30, 0.28, 0.14), rot=(0.0, 0.0, a))
        # Crisp yellow/black hazard trim strips tucked around alternating outer corners.
        if i in (0, 2, 3, 5, 6, 7):
            b.box("hazard", (1.595 * c, 1.595 * s, 0.48), (0.032, 0.18, 0.52), rot=(0.0, 0.0, a))

    # Recessed dark ammo/service bays centered on the 4 cardinal faces (N, E, S, W).
    for a_deg in (0, 90, 180, 270):
        a = radians(a_deg)
        c, s = cos(a), sin(a)
        b.box("warning_yellow", (1.445 * c, 1.445 * s, 0.42), (0.22, 1.06, 0.66), rot=(0.0, 0.0, a))
        b.box("charcoal", (1.515 * c, 1.515 * s, 0.38), (0.12, 0.52, 0.44), rot=(0.0, 0.0, a))
        b.box("black", (1.553 * c, 1.553 * s, 0.36), (0.06, 0.40, 0.32), rot=(0.0, 0.0, a))
        # Horizontal dark steel latch bar / feeder shoe inside each recess.
        b.box("gunmetal", (1.564 * c, 1.564 * s, 0.36), (0.10, 0.18, 0.14), rot=(0.0, 0.0, a))
        _rivet_line(
            b,
            (1.564 * c - 0.22 * s, 1.564 * s + 0.22 * c, 0.18),
            (1.564 * c + 0.22 * s, 1.564 * s - 0.22 * c, 0.18),
            (c, s, 0.0), 4, mat="iron", r=0.020, h=0.022,
        )
        # Small dark vent grille flanking the right side of the bay.
        tx, ty = -s, c
        b.box("grille", (1.495 * c - 0.48 * tx, 1.495 * s - 0.48 * ty, 0.48),
              (0.08, 0.20, 0.22), rot=(0.0, 0.0, a))

    # Thin copper hydraulic oil line curving along the SE corner.
    curved_pipe(
        b, "rustic_copper",
        [(0.48, -1.53, 0.34), (0.64, -1.54, 0.34), (0.72, -1.46, 0.62)],
        0.022, n=6, bend_r=0.05, flange_mat="rustic_brass",
    )

    # Smooth concave flared cast-gunmetal bowl/collar dish (signature artillery-turret ring!).
    bowl_profile = [
        (0.86, 0.88),
        (1.32, 0.88),
        (1.34, 1.00),
        (1.26, 1.22),
        (1.16, 1.34),
        (1.06, 1.34),
        (0.96, 1.18),
        (0.86, 0.96),
    ]
    _lathe(b, "iron", bowl_profile, n=28, closed=True, smooth=True)
    # Recessed dark inner bowl well so exposed carriage sits cleanly inside a hollow crater.
    b.cyl("black", (0.0, 0.0, 0.86), (0.0, 0.0, 0.98), 0.92, 20)
    # Subtle outer rim seam ring and rivets.
    b.ring("tarnish", (0.0, 0.0, 1.24), (0.0, 0.0, 1.31), 1.22, 1.10, 24)
    _bolt_ring(b, (0.0, 0.0, 1.34), Z, 1.11, 12, mat="rustic_steel", head_r=0.022, height=0.024)

    # Manual traverse valve handwheel perched cleanly on the NE back-right shoulder.
    b.cyl("iron", (0.94, 0.84, 0.88), (0.94, 0.84, 1.26), 0.19, 12)
    b.cyl("tarnish", (0.94, 0.84, 1.22), (0.94, 0.84, 1.34), 0.14, 12)
    b.cyl("rustic_brass", (0.94, 0.84, 1.32), (0.94, 0.84, 1.44), 0.036, 8)
    b.ring("rustic_steel", (0.94, 0.84, 1.42), (0.94, 0.84, 1.46), 0.18, 0.145, 14)
    for k in range(4):
        a = k * pi * 0.5
        b.cyl("rustic_steel", (0.94, 0.84, 1.44),
              (0.94 + 0.16 * cos(a), 0.84 + 0.16 * sin(a), 1.44), 0.016, 6)

    # Low concealed slewing hub at ARTY_PIVOT z = 1.44.
    b.cyl("iron", (0.0, 0.0, 0.96), (0.0, 0.0, 1.44), 0.62, 16)

    # --- Low-slung exposed cast-steel cannon carriage + long smooth barrel (pivot = (0,0,1.44)) ---
    h = m.part("anim_turret_head", pivot=ARTY_PIVOT, axis=Z, motion=None)

    # Low circular turntable floor inside the concave bowl.
    b.cyl("charcoal", (0.0, 0.0, 1.06), (0.0, 0.0, 1.26), 0.82, 18)
    b.cyl("iron", (0.0, 0.0, 1.26), (0.0, 0.0, 1.42), 0.72, 16)

    # A low shoe stays supported over the fixed socket for the 0.30 tile recoil.
    h.box("charcoal", (0, -0.05, 1.49), (1.14, 1.23, 0.17), bevel=0.064)
    for side in (-1, 1):
        x = side*0.56
        h.box("iron", (x, -0.18, 1.55), (0.15, 1.37, 0.20), bevel=0.036)
        h.cyl("rustic_steel", (x, -0.54, 1.67), (x, 0.46, 1.67), 0.068, 10)
        curved_pipe(h, "rustic_steel", [(x, -0.61, 1.60), (x, -0.61, 1.97),
                    (x, -0.14, 2.17), (x, 0.02, 1.85)], 0.024, n=6, bend_r=0.07, flanges=False)
        h.cyl("iron", (x, -0.40, 1.65), (x, -0.40, 1.90), 0.092, 10)
        _bolt_ring(h, (x, -0.4, 1.90), Z, 0.062, 5, head_r=0.015)
    # Signature curved horseshoe rear bumper / rail wrapping the south (-Y) half!
    # Arc from -170 deg (west) through -90 deg (south/rear) to -10 deg (east).
    _arc_beam(h, "gunmetal", (0.0, -0.06, 1.38), 0.92, 1.38, radians(-168), radians(-12), 0.16, 0.18, segs=18)
    _arc_beam(h, "iron", (0.0, -0.06, 1.26), 0.96, 1.26, radians(-160), radians(-20), 0.12, 0.10, segs=16)
    # Two iconic tiny glowing red warning lights on the rear left/right shoulders of the bumper!
    for sx in (-0.64, 0.64):
        h.cyl("charcoal", (sx, -0.68, 1.46), (sx, -0.68, 1.52), 0.056, 8)
        h.cyl("signal_red", (sx, -0.68, 1.51), (sx, -0.68, 1.56), 0.038, 10)

    # Compact rounded cast-steel mechanical breech & trunnion cheeks (NO square toaster box!).
    trun_o = (0.0, 0.22, 2.13)
    elev = radians(26.0)
    u_b = X
    v_b = unit((0.0, cos(elev), sin(elev)))  # Long barrel forward axis (+Y, +Z).
    w_b = unit(cross(u_b, v_b))               # Barrel local up axis.

    def bp(s, lat=0.0, lift=0.0):
        return _orient_point(trun_o, u_b, v_b, w_b, lat, s, lift)

    # Flanking diagonal cast-steel cheek plates cradling the trunnion hinge.
    for sx in (-0.42, 0.42):
        cheek_poly = [
            (sx, -0.58, 1.28),
            (sx, 0.48, 1.38),
            (sx, 0.56, 2.07),
            (sx, 0.12, 2.34),
            (sx, -0.44, 2.05),
        ]
        h.prism("iron", cheek_poly, (0.11 if sx > 0 else -0.11, 0.0, 0.0))
        # Exposed trunnion pivot bearing cap on each cheek.
        h.cyl("rustic_steel", (sx - 0.10, trun_o[1], trun_o[2]), (sx + 0.10, trun_o[1], trun_o[2]), 0.145, 14)
        h.cyl("charcoal", (sx - 0.13, trun_o[1], trun_o[2]), (sx + 0.13, trun_o[1], trun_o[2]), 0.075, 10)

        _bolt_ring(h, (sx*1.25, trun_o[1], trun_o[2]), (1 if sx>0 else -1, 0, 0),
                   0.113, 8, head_r=0.022, height=0.035)

    # Rounded low-slung cast-steel breech housing sitting cleanly between the cheeks.
    _oriented_cyl(h, "gunmetal", trun_o, u_b, v_b, w_b, -0.96, 0.12, 0.34, 16)
    _oriented_box(h, "iron", trun_o, u_b, v_b, w_b, (0.0, -0.52, 0.04), (0.64, 0.68, 0.46))
    _oriented_box(h, "tarnish", trun_o, u_b, v_b, w_b, (0.0, -0.44, 0.28), (0.48, 0.46, 0.12))
    # Rear rounded loading cylinder and copper spring coil visible inside the horseshoe arch!
    _oriented_cyl(h, "charcoal", trun_o, u_b, v_b, w_b, -1.24, -0.92, 0.20, 12)
    _coil_spring(h, "rustic_copper", bp(-1.12, -0.22, 0.11), bp(-0.74, -0.22, 0.11), 0.095, turns=4, wire_r=0.020)
    _coil_spring(h, "rustic_brass", bp(-1.12, 0.22, 0.11), bp(-0.74, 0.22, 0.11), 0.095, turns=4, wire_r=0.020)
    # Compact hydraulic recoil cylinder + chrome piston on the upper-left breech shoulder.
    h.cyl("iron", bp(-0.56, -0.28, 0.28), bp(0.02, -0.28, 0.28), 0.11, 12)
    h.cyl("rustic_chrome", bp(-0.02, -0.28, 0.28), bp(0.24, -0.28, 0.28), 0.055, 8)
    # Bent dark braided hose curving along right cheek into the breech.
    corrugated_hose(
        h, "hose_brown",
        [(0.34, -0.58, 1.46), (0.46, -0.22, 1.66), bp(-0.18, 0.28, 0.24)],
        0.044, segs=8, ring_step=0.08, rib_mat="rustic_copper",
    )
    # Thin bent steel grab handle hoop perched on top of the rear breech (matches ref-east/south!).
    curved_pipe(
        h, "rustic_steel",
        [bp(-0.72, -0.14, 0.30), bp(-0.72, -0.14, 0.48), bp(-0.42, -0.14, 0.48), bp(-0.42, -0.14, 0.30)],
        0.018, n=6, bend_r=0.05, flanges=False,
    )

    for d in (-0.62, -0.32):
        for x in (-0.17, 0.17):
            h.cyl("iron", bp(d, x, 0.337), bp(d, x, 0.38), 0.035, 6)
    h.cyl("charcoal", bp(-0.085, 0.262, 0.17), bp(-0.085, 0.262, 0.485), 0.123, 12)
    h.cyl("gunmetal", bp(-0.085, 0.262, 0.48), bp(-0.085, 0.262, 0.51), 0.135, 12)
    _bolt_ring(h, bp(0.53), v_b, 0.256, 10, head_r=0.024, height=0.06)
    # Barrel and breech share the one aim and recoil transform for placed guns.
    # Heavy bolted trunnion sleeve collar (s = -0.04 .. +0.52).
    _oriented_cyl(h, "gunmetal", trun_o, u_b, v_b, w_b, -0.04, 0.48, 0.30, 18, r2=0.255)
    _oriented_cyl(h, "iron", trun_o, u_b, v_b, w_b, 0.44, 0.56, 0.268, 18)
    h.cyl("steel", bp(0.54), bp(2.47), 0.252, 24, r2=0.236)
    h.cyl("black", bp(2.46), bp(2.96), 0.214, 24)
    h.cyl("steel", bp(2.95), bp(4.06), 0.199, 24, r2=0.184)
    h.ring("gunmetal", bp(4.055), bp(4.16), 0.185, 0.136, 24)
    h.cyl("black", bp(4.04), bp(4.066), 0.137, 24)

    return m


# =============================================================================
# 4. Land Mine (1x1, fill >= 0.5, budget <= 1,500)
# =============================================================================

def build_land_mine():
    """Low weathered olive-brown steel disc, 12 curved rim fins, waffle pressure plate."""
    m = Model("land-mine")
    b = m.body
    # The stepped flange has a rolled outer lip. The cap rises inside it,
    # leaving the dark groove visible between the twelve radial fins.
    _lathe(b, "brown", [(0, 0), (0.414, 0), (0.422, 0.066), (0.405, 0.106),
                        (0.379, 0.119), (0.368, 0.088)], n=24, closed=False)
    _lathe(b, "patina", [(0.368, 0.088), (0.321, 0.088), (0.326, 0.16)], n=24, closed=False)
    _lathe(b, "rustic_olive", [(0.326, 0.16), (0.319, 0.208), (0.294, 0.25),
                              (0.252, 0.277), (0.225, 0.28)], n=24, closed=False)
    _lathe(b, "black", [(0.225, 0.28), (0.211, 0.26), (0.204, 0.23),
                        (0, 0.23)], n=24, closed=False)
    fin = [(0.292, 0.077), (0.441, 0.033), (0.452, 0.166),
           (0.438, 0.193), (0.36, 0.211), (0.28, 0.245)]
    for i in range(12):
        _curved_fin(b, "rustic_brass", (i + 0.5) * tau / 12, fin, thickness=0.026)

    # Recessed pressure plate with a rounded rim. Stagger the heights of
    # the crossing ribs to avoid coplanar triangles at every intersection.
    _lathe(b, "brown", [(0.152, 0.224), (0.154, 0.279), (0.189, 0.286),
                        (0.204, 0.316), (0.195, 0.341), (0.173, 0.347),
                        (0.168, 0.326)], n=20, closed=False)
    b.cyl("patina", (0, 0, 0.27), (0, 0, 0.33), 0.17, 20)
    for d in (-0.12, -0.06, 0, 0.06, 0.12):
        span = 2*sqrt(0.166**2 - d*d)
        offset = d / sqrt(2)
        b.box("tarnish", (-offset, offset, 0.336), (span, 0.023, 0.021), rot=(0, 0, pi/4))
        b.box("tarnish", (offset, offset, 0.335), (0.023, span, 0.021), rot=(0, 0, pi/4))

    return m


# =============================================================================
# Validation
# =============================================================================

def _model_stats(model, required_head_pivot=None, forbid_anim=False):
    tris = 0
    degen = 0
    used_swatches = set()
    nodes = {}
    for p in model.parts:
        nodes[p.name] = p.pivot
        if forbid_anim and p.name.startswith("anim_"):
            raise AssertionError(f"{model.name}: forbidden anim node {p.name}")
        for key, (verts, idxs) in p.groups.items():
            tris += len(idxs) // 3
            for i in range(0, len(idxs), 3):
                a = verts[idxs[i]][0]
                b_pt = verts[idxs[i + 1]][0]
                c = verts[idxs[i + 2]][0]
                n = cross(sub(b_pt, a), sub(c, a))
                if dot(n, n) <= 1e-20:
                    degen += 1
            for _, norm, (u, v) in verts:
                if not (0.0 <= u <= 1.0 and 0.0 <= v <= 1.0):
                    raise AssertionError(f"{model.name}/{p.name}: UV out of [0,1]: {(u, v)}")
                nlen2 = dot(norm, norm)
                if abs(nlen2 - 1.0) > 1e-2:
                    raise AssertionError(f"{model.name}/{p.name}: non-unit normal len2={nlen2}")
                idx = int(finish.GRID * u) + finish.GRID * int(finish.GRID * v)
                used_swatches.add(idx)
    if len(used_swatches) > 16:
        raise AssertionError(f"{model.name}: uses {len(used_swatches)} swatches (>16 limit)")
    if degen:
        raise AssertionError(f"{model.name}: {degen} degenerate triangles")
    if required_head_pivot is not None:
        if "anim_turret_head" not in nodes:
            raise AssertionError(f"{model.name}: missing anim_turret_head node")
        got = nodes["anim_turret_head"]
        for g, e in zip(got, required_head_pivot):
            if abs(g - e) > 1e-6:
                raise AssertionError(f"{model.name}: pivot {got} != {required_head_pivot}")
    return {
        "tris": tris,
        "degen": degen,
        "swatches": len(used_swatches),
        "nodes": {k: tuple(round(c, 4) for c in v) for k, v in nodes.items()},
        "godot_pivots": {k: tuple(round(c, 4) for c in godot(v)) for k, v in nodes.items()},
    }


def validate():
    """Build all 4 models and assert tri budgets, node pivots, UVs, normals, and ports."""
    results = {}

    laser = build_laser_turret()
    ls = _model_stats(laser, required_head_pivot=LASER_PIVOT)
    assert ls["tris"] <= 10000, f"laser-turret tris {ls['tris']} > 10000"
    results["laser-turret"] = ls

    flame = build_flamethrower_turret()
    fs = _model_stats(flame, required_head_pivot=FLAME_PIVOT)
    assert fs["tris"] <= 10000, f"flamethrower-turret tris {fs['tris']} > 10000"
    max_abs_x = max(abs(v[0][0]) for verts, _ in flame.body.groups.values() for v in verts)
    assert max_abs_x <= 1.0001, f"flamethrower-turret body protrudes past pipe face: max |x|={max_abs_x}"
    fs["max_abs_x"] = round(max_abs_x, 5)
    fs["ports"] = FLAME_PORTS
    results["flamethrower-turret"] = fs

    arty = build_artillery_turret()
    as_ = _model_stats(arty, required_head_pivot=ARTY_PIVOT)
    assert as_["tris"] <= 10000, f"artillery-turret tris {as_['tris']} > 10000"
    results["artillery-turret"] = as_

    mine = build_land_mine()
    ms = _model_stats(mine, forbid_anim=True)
    assert ms["tris"] <= 1500, f"land-mine tris {ms['tris']} > 1500"
    results["land-mine"] = ms

    return results
