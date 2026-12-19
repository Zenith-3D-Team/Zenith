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
                         tapered steel howitzer barrel elevated at ~33 deg with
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
    # Swatches (14 <= 16):
    # charcoal, iron, steel, enamel, ceramic, ochre, copper, brass,
    # verdigris, rubber, black, gunmetal, tarnish, lime
    m = Model("laser-turret")
    b = m.body

    # --- Open skeletal steel base (low, wide, see-through like laser-turret-base.png) ---
    # Slim central hub column rising from flat ground cross-plate.
    b.cyl("charcoal", (0.0, 0.0, 0.0), (0.0, 0.0, 0.055), 0.28, 8)
    b.cyl("iron", (0.0, 0.0, 0.055), (0.0, 0.0, 0.36), 0.21, 10)
    b.cyl("gunmetal", (0.0, 0.0, 0.28), (0.0, 0.0, 0.40), 0.26, 8)
    # Open octagonal upper frame ring (raised around hub, supported by splayed legs).
    ring_r = 0.43
    ring_z = 0.38
    ring_angles = [radians(a) for a in (0, 45, 90, 135, 180, 225, 270, 315)]
    for i in range(8):
        a0 = ring_angles[i]
        a1 = ring_angles[(i + 1) % 8]
        p0 = (ring_r * cos(a0), ring_r * sin(a0), ring_z)
        p1 = (ring_r * cos(a1), ring_r * sin(a1), ring_z)
        b.beam("rustic_steel", p0, p1, 0.070, 0.065, up=Z)
    # Central cross-platform connecting hub to upper ring at cardinal axes.
    for a_deg in (0, 90, 180, 270):
        a = radians(a_deg)
        b.beam("iron", (0.18 * cos(a), 0.18 * sin(a), 0.35),
               (ring_r * cos(a), ring_r * sin(a), 0.35), 0.10, 0.055, up=Z)
    # Flat skeletal X/spider ground cross-bars anchored to the ground (z = 0.025).
    for a_deg in (0, 45, 90, 135, 180, 225, 270, 315):
        a = radians(a_deg)
        reach = 0.90 if a_deg in (30, 45, 135, 225, 315) else 0.78
        b.beam("charcoal", (0.20 * cos(a), 0.20 * sin(a), 0.026),
               (reach * cos(a), reach * sin(a), 0.026), 0.075, 0.052, up=Z)

    # Outer octagonal ground rim ties connecting spider tips.
    rim_angles = [radians(a) for a in (0, 45, 90, 135, 180, 225, 270, 315)]
    for i in range(8):
        a0, a1 = rim_angles[i], rim_angles[(i + 1) % 8]
        r0 = 0.88 if i % 2 == 1 else 0.78
        r1 = 0.88 if ((i + 1) % 8) % 2 == 1 else 0.78
        b.beam("iron", (r0 * cos(a0), r0 * sin(a0), 0.026),
               (r1 * cos(a1), r1 * sin(a1), 0.026), 0.055, 0.048, up=Z)

    # Four wide splayed outrigger legs (E/W/NE/NW) as slim flat-topped trusses.
    for a_deg in (12, 168, 192, 348):
        a = radians(a_deg)
        c, s = cos(a), sin(a)
        foot = (0.94 * c, 0.94 * s, 0.042)
        hip = (0.43 * c, 0.43 * s, 0.36)
        b.box("charcoal", (foot[0], foot[1], 0.042), (0.14, 0.14, 0.084), rot=(0.0, 0.0, a))
        b.cyl("rustic_copper", (foot[0], foot[1], 0.082), (foot[0], foot[1], 0.112), 0.024, 6)
        b.beam("tarnish", (foot[0] * 0.96, foot[1] * 0.96, 0.075), hip, 0.072, 0.064, up=Z)
        b.beam("iron", (foot[0] * 0.86, foot[1] * 0.86, 0.045),
               (0.45 * c, 0.45 * s, 0.16), 0.050, 0.048, up=Z)

    # Signature open twin-rail light-steel/enamel A-frame legs (front-left/right & rear-left/right).
    # In ref-north/ref-3q: wide white-enamel ladder-like A-frames with big hollow cutout & copper bolts.
    for a_deg in (242, 298, 62, 118):
        a = radians(a_deg)
        c, s = cos(a), sin(a)
        tx, ty = -s, c
        is_front_left = (a_deg == 242)
        leg_mat = "rustic_enamel" if a_deg in (242, 62) else "rustic_steel"
        foot_r = 0.88
        hip_r = 0.42
        # Twin grounded foot pads.
        for side in (-0.11, 0.11):
            fx = foot_r * c + tx * side
            fy = foot_r * s + ty * side
            b.box("charcoal", (fx, fy, 0.042), (0.12, 0.11, 0.084), rot=(0.0, 0.0, a))
            b.cyl("rustic_copper", (fx, fy, 0.082), (fx, fy, 0.110), 0.020, 6)
            hx = hip_r * c + tx * (side * 0.72)
            hy = hip_r * s + ty * (side * 0.72)
            b.beam(leg_mat, (fx, fy, 0.065), (hx, hy, 0.40), 0.052, 0.046, up=Z)
        # Upper gusset cap plate tying the twin rails together with two copper bolts.
        cap_x, cap_y = 0.46 * c, 0.46 * s
        b.box(leg_mat, (cap_x, cap_y, 0.37), (0.13, 0.24, 0.048), rot=(0.0, 0.0, a))
        for side in (-0.075, 0.075):
            bx, by = cap_x + tx * side, cap_y + ty * side
            b.cyl("rustic_copper", (bx, by, 0.390), (bx, by, 0.420), 0.022, 6)
        if is_front_left:
            # Extra lower rung matching the open rectangular frame on the front-left leg.
            b.beam("rustic_steel", (0.76 * c - tx * 0.10, 0.76 * s - ty * 0.10, 0.14),
                   (0.76 * c + tx * 0.10, 0.76 * s + ty * 0.10, 0.14), 0.042, 0.040, up=Z)

    # Small side capacitor drums tucked right under the octagonal shoulder (exact Factorio colors!).
    # East/front-right drum: subtle green-verdigris capacitor! West/rear-left drum: warm copper-amber!
    _capacitor_drum(b, (0.48, -0.26, 0.25), (0.86, -0.50, -0.10), 0.125, 0.32,
                    body_mat="verdigris", cap_mat="rustic_brass")
    _capacitor_drum(b, (-0.48, 0.26, 0.25), (-0.86, 0.50, -0.10), 0.125, 0.32,
                    body_mat="rustic_copper", cap_mat="rustic_brass")
    # Small low mounting cradle beneath each capacitor drum.
    for sx, sy in ((0.46, -0.25), (-0.46, 0.25)):
        b.box("charcoal", (sx, sy, 0.085), (0.18, 0.16, 0.17), rot=(0.0, 0.0, -0.52))

    # Sweeping thick black rubber power cables weaving through the open frame base.
    curved_pipe(
        b, "rubber",
        [(0.64, -0.35, 0.19), (0.56, -0.66, 0.09), (0.14, -0.68, 0.08),
         (-0.22, -0.58, 0.10), (-0.54, -0.62, 0.09), (-0.64, -0.22, 0.16),
         (-0.42, 0.14, 0.26)],
        0.032, n=8, bend_r=0.10, flanges=False,
    )
    curved_pipe(
        b, "rubber",
        [(-0.64, 0.35, 0.19), (-0.52, 0.66, 0.09), (0.0, 0.68, 0.08),
         (0.48, 0.60, 0.09), (0.42, 0.20, 0.26)],
        0.032, n=8, bend_r=0.10, flanges=False,
    )

    # Central swivel bearing ring at LASER_PIVOT z = 0.45.
    b.cyl("iron", (0.0, 0.0, 0.38), (0.0, 0.0, 0.45), 0.30, 14)
    b.ring("rustic_steel", (0.0, 0.0, 0.41), (0.0, 0.0, 0.47), 0.32, 0.21, 14)

    # --- Articulated rotating turret head (faces +Y north, pivot = (0, 0, 0.45)) ---
    h = m.part("anim_turret_head", pivot=LASER_PIVOT, axis=Z, motion=None)

    # Low compact swivel gearbox yoke seated right on top of the ring (NO chunky tower!).
    h.cyl("gunmetal", (0.0, 0.0, 0.45), (0.0, 0.0, 0.56), 0.25, 12)
    h.box("tarnish", (0.0, -0.02, 0.60), (0.42, 0.32, 0.16), bevel=0.02)
    for sx in (-0.18, 0.18):
        h.box("rustic_yellow", (sx, 0.0, 0.64), (0.08, 0.22, 0.20), bevel=0.015)
        h.cyl("rustic_copper", (sx - 0.045, 0.0, 0.66), (sx + 0.045, 0.0, 0.66), 0.048, 8)
    # Rear small cable clamp collar.
    h.box("iron", (0.0, -0.22, 0.58), (0.16, 0.12, 0.12))

    # Signature SLIM Z/dog-leg pivoting neck/arm matching ref-east.png / ref-west.png:
    # Lower link leans FORWARD (+Y) to the elbow hinge, upper link angles BACK (-Y) to cannon!
    elbow_z = 1.06
    elbow_y = 0.18
    for sx in (-0.075, 0.075):
        h.beam("charcoal", (sx, -0.04, 0.66), (sx, elbow_y, elbow_z), 0.068, 0.095, up=Y)
        h.beam("iron", (sx, elbow_y, elbow_z), (sx, -0.08, 1.46), 0.062, 0.085, up=Y)
    # Elbow cross-pin and copper pivot bolt.
    h.cyl("gunmetal", (-0.13, elbow_y, elbow_z), (0.13, elbow_y, elbow_z), 0.068, 10)
    h.cyl("rustic_copper", (-0.145, elbow_y, elbow_z), (0.145, elbow_y, elbow_z), 0.036, 8)
    # Small under-cannon cradle saddle atop the slim arm.
    h.box("charcoal", (0.0, -0.04, 1.45), (0.28, 0.34, 0.08))
    h.cyl("rustic_copper", (-0.16, -0.08, 1.44), (0.16, -0.08, 1.44), 0.034, 8)

    # Iconic sweeping black power cable looping behind the arm into rear of laser cannon!
    curved_pipe(
        h, "rubber",
        [(0.0, -0.28, 0.58), (0.0, -0.62, 0.64), (0.0, -0.84, 0.96),
         (0.0, -0.78, 1.38), (0.0, -0.58, 1.62)],
        0.034, n=8, bend_r=0.14, flanges=False,
    )

    # --- Sleek angled white/light-enamel & amber laser cannon head (facing +Y north) ---
    # Tilted very slightly upward (3 deg) for an alert Factorio turret stance.
    head_o = (0.0, 0.0, 1.66)
    elev = radians(3.0)
    u_c = X
    v_c = unit((0.0, cos(elev), sin(elev)))
    w_c = unit(cross(u_c, v_c))

    def cp(s, lat=0.0, lift=0.0):
        return _orient_point(head_o, u_c, v_c, w_c, lat, s, lift)

    # 1. Rear slotted white/light-enamel cooling shroud (s = -0.58 .. -0.06).
    # Built with chamfered octagonal body profile (enamel/ceramic) + dark recessed inner core.
    _oriented_box(h, "black", head_o, u_c, v_c, w_c, (0.0, -0.32, 0.0), (0.31, 0.44, 0.31))
    # Rear solid end cap with 4 copper corner bolts and cable grommet.
    _oriented_box(h, "rustic_enamel", head_o, u_c, v_c, w_c, (0.0, -0.55, 0.0), (0.36, 0.06, 0.36))
    for sx in (-0.11, 0.11):
        for sz in (-0.11, 0.11):
            _oriented_cyl(h, "rustic_copper", head_o, u_c, v_c, w_c, -0.58, -0.61, 0.026, 6, lat=sx, lift=sz)
    _oriented_cyl(h, "charcoal", head_o, u_c, v_c, w_c, -0.57, -0.61, 0.052, 8)
    # 4 raised light-enamel shroud ribs separated by 3 crisp dark vertical cooling slots!
    for sy in (-0.47, -0.35, -0.23, -0.11):
        _oriented_box(h, "rustic_enamel", head_o, u_c, v_c, w_c, (0.0, sy, 0.0), (0.38, 0.065, 0.38))
    # Continuous solid top spine bridging louver ribs + beveled upper/lower chamfers.
    _oriented_box(h, "rustic_enamel", head_o, u_c, v_c, w_c, (0.0, -0.30, 0.18), (0.24, 0.50, 0.05))
    _oriented_box(h, "rustic_enamel", head_o, u_c, v_c, w_c, (0.0, -0.30, -0.18), (0.24, 0.50, 0.05))
    # Side lower amber/copper terminal blocks mounted below the rear louvers.
    for sx in (-0.21, 0.21):
        _oriented_box(h, "rustic_yellow", head_o, u_c, v_c, w_c, (sx, -0.22, -0.14), (0.075, 0.26, 0.11))
        for ry in (-0.29, -0.15):
            _oriented_cyl(h, "rustic_copper", head_o, u_c, v_c, w_c, ry, ry + 0.02, 0.032, 6, lat=sx * 1.12, lift=-0.14)

    # 2. Exposed warm yellow/amber/copper middle coil chamber (s = -0.06 .. +0.28).
    _oriented_cyl(h, "rustic_yellow", head_o, u_c, v_c, w_c, -0.08, 0.28, 0.155, 14)
    _oriented_cyl(h, "rustic_brass", head_o, u_c, v_c, w_c, 0.04, 0.16, 0.172, 12)
    _oriented_cyl(h, "rustic_copper", head_o, u_c, v_c, w_c, -0.08, -0.02, 0.170, 12)
    # Thin white/steel lower side rail bars connecting rear shroud to front hood.
    for sx in (-0.165, 0.165):
        _oriented_box(h, "rustic_enamel", head_o, u_c, v_c, w_c, (sx, 0.12, -0.155), (0.045, 0.42, 0.06))
    # Signature boxy side sensor/optics pod on the west (-X) side with tiny green LED!
    _oriented_box(h, "rustic_yellow", head_o, u_c, v_c, w_c, (-0.23, 0.10, 0.04), (0.12, 0.22, 0.14))
    _oriented_box(h, "rustic_brass", head_o, u_c, v_c, w_c, (-0.23, 0.10, 0.04), (0.13, 0.16, 0.08))
    _oriented_box(h, "charcoal", head_o, u_c, v_c, w_c, (-0.23, 0.215, 0.04), (0.085, 0.02, 0.085))
    _oriented_cyl(h, "lime", head_o, u_c, v_c, w_c, 0.215, 0.240, 0.030, 10, lat=-0.23, lift=0.04)

    # 3. Chamfered octagonal white/light-enamel front focusing hood (s = +0.28 .. +0.58).
    _oriented_cyl(h, "rustic_enamel", head_o, u_c, v_c, w_c, 0.26, 0.56, 0.235, 8)
    _oriented_box(h, "rustic_enamel", head_o, u_c, v_c, w_c, (0.0, 0.36, -0.16), (0.32, 0.34, 0.09))
    # Recessed dark inner optical aperture inside the front hood.
    _oriented_cyl(h, "charcoal", head_o, u_c, v_c, w_c, 0.52, 0.575, 0.145, 10)
    _oriented_cyl(h, "black", head_o, u_c, v_c, w_c, 0.55, 0.585, 0.085, 10)

    # 4. Narrow open 4-prong emitter tip floating just ahead of the focusing hood!
    tip_s = 0.72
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

def build_flamethrower_turret():
    """Compact pipe header, splayed rust Y-frame legs, elevated perforated nozzle."""
    # Swatches (15 <= 16):
    # iron, steel, black, rubber (fittings.coupling),
    # charcoal, gunmetal, rust, tank_steel, hose_brown, brass, copper,
    # enamel, signal_red, lamp, orange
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
    b.box("gunmetal", (0.0, -1.02, 0.38), (0.76, 0.68, 0.58), bevel=0.03)
    # Sloped riveted steel rear/south service face plate (-Y side, visible in ref-north.png).
    rear_plate = [
        (-0.38, -1.36, 0.06),
        (0.38, -1.36, 0.06),
        (0.30, -1.26, 0.66),
        (-0.30, -1.26, 0.66),
    ]
    b.prism("rustic_steel", rear_plate, (0.0, 0.14, 0.0))
    # Dark recessed inspection cutout and small valve handwheel seated proud of sloped face.
    b.box("black", (-0.06, -1.335, 0.28), (0.20, 0.05, 0.22))
    b.box("iron", (-0.06, -1.365, 0.40), (0.24, 0.04, 0.04))
    _rivet_line(b, (-0.28, -1.355, 0.14), (0.28, -1.355, 0.14), (0, -1, 0), 5, mat="charcoal")
    b.ring("rustic_steel", (0.18, -1.345, 0.26), (0.18, -1.395, 0.26), 0.105, 0.078, 10)
    b.cyl("iron", (0.18, -1.33, 0.26), (0.18, -1.405, 0.26), 0.026, 6)
    for k in range(4):
        a = k * pi * 0.5 + 0.4
        b.cyl("rustic_steel", (0.18, -1.375, 0.26),
              (0.18 + 0.088 * cos(a), -1.375, 0.26 + 0.088 * sin(a)), 0.014, 6)

    # Low open recessed top manifold bay framed in weathered rust steel (NOT a giant brick).
    b.box("charcoal", (0.0, -0.96, 0.66), (0.62, 0.44, 0.10))
    for sx in (-0.30, 0.30):
        b.box("rustic_sienna", (sx, -0.96, 0.72), (0.08, 0.48, 0.12))
    b.box("rustic_sienna", (0.0, -1.16, 0.72), (0.64, 0.08, 0.12))
    b.box("rustic_sienna", (0.0, -0.76, 0.72), (0.64, 0.08, 0.12))
    # Tiny recessed pressure gauge with white dial + red needle inside the top bay.
    b.cyl("iron", (-0.08, -0.96, 0.70), (-0.08, -0.96, 0.78), 0.075, 12)
    b.cyl("rustic_enamel", (-0.08, -0.96, 0.775), (-0.08, -0.96, 0.790), 0.058, 12)
    b.beam("signal_red", (-0.08, -0.96, 0.796), (-0.04, -0.92, 0.796), 0.014, 0.010)
    # Curved small dark internal elbow pipe beside gauge.
    curved_pipe(
        b, "rustic_steel",
        [(-0.20, -0.98, 0.72), (-0.16, -0.86, 0.76), (0.08, -0.86, 0.76), (0.14, -0.98, 0.72)],
        0.026, n=6, bend_r=0.05, flanges=False,
    )
    # Tiny green/dark indicator pin.
    b.cyl("charcoal", (0.18, -0.96, 0.70), (0.18, -0.96, 0.77), 0.036, 8)
    b.cyl("signal_red", (0.18, -0.96, 0.765), (0.18, -0.96, 0.790), 0.024, 8)

    # Central sleek iron fuel spine running forward from manifold to turret pedestal (open flanks!).
    b.cyl("iron", (0.0, -0.70, 0.36), (0.0, 0.38, 0.36), 0.165, 12)
    b.box("charcoal", (0.0, -0.18, 0.14), (0.28, 0.96, 0.28))
    b.cyl("rustic_sienna", (0.0, 0.19, 0.22), (0.0, 0.19, 0.68), 0.24, 12)
    b.ring("iron", (0.0, 0.19, 0.64), (0.0, 0.19, 0.76), 0.31, 0.20, 14)
    b.ring("rustic_steel", (0.0, 0.19, 0.74), (0.0, 0.19, 0.86), 0.33, 0.22, 16)
    b.cyl("black", (0.0, 0.19, 0.76), (0.0, 0.19, 0.82), 0.22, 12)
    _bolt_ring(b, (0.0, 0.19, 0.86), Z, 0.275, 8, mat="rustic_steel", head_r=0.018, height=0.022)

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
        b.box("gunmetal", (sgn * 0.68, 1.08, 0.24), (0.24, 0.20, 0.08), rot=(0.0, 0.0, -sgn * 0.65))
        _rivet_line(b, (sgn * 0.60, 1.00, 0.28), (sgn * 0.76, 1.16, 0.28), Z, 2, mat="rustic_steel", r=0.022, h=0.022)
        # Angled iron ankle strut down to grounded footpad.
        b.beam("iron", (sgn * 0.72, 1.12, 0.19), (sgn * 0.84, 1.26, 0.05), 0.09, 0.10, up=Z)
        b.box("charcoal", (sgn * 0.84, 1.26, 0.045), (0.22, 0.22, 0.09), rot=(0.0, 0.0, -sgn * 0.65))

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
    _oriented_box(h, "rustic_steel", trun_o, u_b, v_b, w_b, (-0.21, -0.10, 0.0), (0.09, 0.24, 0.14))
    _oriented_box(h, "iron", trun_o, u_b, v_b, w_b, (0.0, -0.02, -0.22), (0.28, 0.34, 0.10))
    # Rear dark elbow manifold for hanging braided hose.
    _oriented_box(h, "gunmetal", trun_o, u_b, v_b, w_b, (0.0, 0.18, -0.22), (0.24, 0.18, 0.14))

    # Signature coiled corrugated braided fuel hose curving underneath the breech!
    corrugated_hose(
        h, "hose_brown",
        [bp(-0.46, 0.0, -0.08), bp(-0.48, -0.06, -0.34), bp(-0.14, 0.06, -0.44),
         bp(0.18, 0.06, -0.30)],
        0.044, segs=8, ring_step=0.075, rib_mat="iron",
    )

    # 2. Perforated dark-iron/rusted muzzle heat shroud (s = +0.20 .. +0.84).
    _oriented_cyl(h, "rustic_sienna", trun_o, u_b, v_b, w_b, 0.20, 0.80, 0.172, 16)
    _oriented_cyl(h, "iron", trun_o, u_b, v_b, w_b, 0.78, 0.86, 0.184, 16)
    # 3 staggered rows of crisp recessed matte-black circular vents around the shroud!
    for r_idx, s_pos in enumerate((0.34, 0.50, 0.66)):
        ang_off = (r_idx % 2) * (pi / 6.0)
        for k in range(6):
            a = k * tau / 6.0 + ang_off
            dir_v = add(mul(u_b, cos(a)), mul(w_b, sin(a)))
            p_in = add(bp(s_pos), mul(dir_v, 0.158))
            p_out = add(bp(s_pos), mul(dir_v, 0.182))
            h.cyl("black", p_in, p_out, 0.044, 8)
    # Warm glowing orange muzzle rim & deep dark interior bore.
    _oriented_ring(h, "rustic_copper", trun_o, u_b, v_b, w_b, 0.84, 0.90, 0.186, 0.132, 16)
    _oriented_cyl(h, "black", trun_o, u_b, v_b, w_b, 0.66, 0.87, 0.132, 14)

    # 3. Signature hanging amber/orange pilot igniter pod right below the muzzle tip!
    pod_c0 = bp(0.84, 0.0, -0.25)
    pod_c1 = bp(0.96, 0.0, -0.21)
    h.cyl("rustic_copper", pod_c0, pod_c1, 0.064, 10)
    h.cyl("rustic_brass", bp(0.94, 0.0, -0.21), bp(0.99, 0.0, -0.19), 0.056, 10)
    h.cyl("lamp", bp(0.96, 0.0, -0.18), bp(1.00, 0.0, -0.09), 0.044, 10, r2=0.024)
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
    # Swatches (14 <= 16):
    # charcoal, iron, steel, gunmetal, tarnish, ochre, hazard,
    # brass, copper, chrome, black, signal_red, hose_brown, grille
    m = Model("artillery-turret")
    b = m.body

    # --- Low octagonal weathered dark-steel turret base (z = 0.0 .. 1.02) ---
    # Grounded dark octagonal plinth (NO oversized bright white concrete apron!).
    b.cyl("charcoal", (0.0, 0.0, 0.0), (0.0, 0.0, 0.14), 1.40, 8)
    b.cyl("iron", (0.0, 0.0, 0.14), (0.0, 0.0, 0.86), 1.30, 8)
    b.cyl("charcoal", (0.0, 0.0, 0.82), (0.0, 0.0, 0.94), 1.32, 8)

    # Eight chunky yellow/ochre angled corner buttresses with crisp hazard strips!
    for i in range(8):
        a = (i + 0.5) * pi * 0.25
        c, s = cos(a), sin(a)
        bx, by = 1.24 * c, 1.24 * s
        b.box("rustic_yellow", (bx, by, 0.48), (0.30, 0.30, 0.66), bevel=0.02, rot=(0.0, 0.0, a))
        # Dark steel toe clamp & mid brace bar wrapping each corner.
        b.box("charcoal", (1.33 * c, 1.33 * s, 0.17), (0.24, 0.32, 0.22), rot=(0.0, 0.0, a))
        b.box("iron", (1.28 * c, 1.28 * s, 0.54), (0.24, 0.32, 0.12), rot=(0.0, 0.0, a))
        b.box("gunmetal", (1.16 * c, 1.16 * s, 0.82), (0.30, 0.28, 0.14), rot=(0.0, 0.0, a))
        # Crisp yellow/black hazard trim strips tucked around alternating outer corners.
        if i in (0, 2, 3, 5, 6, 7):
            b.box("rustic_hazard", (1.395 * c, 1.395 * s, 0.48), (0.032, 0.18, 0.52), rot=(0.0, 0.0, a))

    # Recessed dark ammo/service bays centered on the 4 cardinal faces (N, E, S, W).
    for a_deg in (0, 90, 180, 270):
        a = radians(a_deg)
        c, s = cos(a), sin(a)
        b.box("rustic_yellow", (1.16 * c, 1.16 * s, 0.42), (0.22, 0.72, 0.56), rot=(0.0, 0.0, a))
        b.box("charcoal", (1.25 * c, 1.25 * s, 0.38), (0.12, 0.52, 0.44), rot=(0.0, 0.0, a))
        b.box("black", (1.29 * c, 1.29 * s, 0.36), (0.06, 0.40, 0.32), rot=(0.0, 0.0, a))
        # Horizontal dark steel latch bar / feeder shoe inside each recess.
        b.box("gunmetal", (1.30 * c, 1.30 * s, 0.36), (0.10, 0.18, 0.14), rot=(0.0, 0.0, a))
        _rivet_line(
            b,
            (1.30 * c - 0.22 * s, 1.30 * s + 0.22 * c, 0.18),
            (1.30 * c + 0.22 * s, 1.30 * s - 0.22 * c, 0.18),
            (c, s, 0.0), 4, mat="iron", r=0.020, h=0.022,
        )
        # Small dark vent grille flanking the right side of the bay.
        tx, ty = -s, c
        b.box("grille", (1.23 * c - 0.48 * tx, 1.23 * s - 0.48 * ty, 0.48),
              (0.08, 0.20, 0.22), rot=(0.0, 0.0, a))

    # Thin copper hydraulic oil line curving along the SE corner.
    curved_pipe(
        b, "rustic_copper",
        [(0.48, -1.24, 0.34), (0.64, -1.24, 0.34), (0.72, -1.16, 0.62)],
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
    _lathe(b, "gunmetal", bowl_profile, n=28, closed=True, smooth=True)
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
    h.cyl("charcoal", (0.0, 0.0, 1.06), (0.0, 0.0, 1.26), 0.82, 18)
    h.cyl("iron", (0.0, 0.0, 1.26), (0.0, 0.0, 1.42), 0.72, 16)

    # Signature curved horseshoe rear bumper / rail wrapping the south (-Y) half!
    # Arc from -170 deg (west) through -90 deg (south/rear) to -10 deg (east).
    _arc_beam(h, "gunmetal", (0.0, -0.06, 1.38), 0.92, 1.38, radians(-168), radians(-12), 0.16, 0.18, segs=18)
    _arc_beam(h, "iron", (0.0, -0.06, 1.26), 0.96, 1.26, radians(-160), radians(-20), 0.12, 0.10, segs=16)
    # Two iconic tiny glowing red warning lights on the rear left/right shoulders of the bumper!
    for sx in (-0.64, 0.64):
        h.cyl("charcoal", (sx, -0.68, 1.46), (sx, -0.68, 1.52), 0.056, 8)
        h.cyl("signal_red", (sx, -0.68, 1.51), (sx, -0.68, 1.56), 0.038, 10)

    # Compact rounded cast-steel mechanical breech & trunnion cheeks (NO square toaster box!).
    trun_o = (0.0, 0.22, 1.72)
    elev = radians(33.0)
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
            (sx, 0.56, 1.74),
            (sx, 0.12, 1.94),
            (sx, -0.44, 1.80),
        ]
        h.prism("gunmetal", cheek_poly, (0.11 if sx > 0 else -0.11, 0.0, 0.0))
        # Exposed trunnion pivot bearing cap on each cheek.
        h.cyl("rustic_steel", (sx - 0.10, trun_o[1], trun_o[2]), (sx + 0.10, trun_o[1], trun_o[2]), 0.145, 14)
        h.cyl("charcoal", (sx - 0.13, trun_o[1], trun_o[2]), (sx + 0.13, trun_o[1], trun_o[2]), 0.075, 10)

    # Rounded low-slung cast-steel breech housing sitting cleanly between the cheeks.
    _oriented_cyl(h, "gunmetal", trun_o, u_b, v_b, w_b, -0.96, 0.12, 0.34, 16)
    _oriented_box(h, "iron", trun_o, u_b, v_b, w_b, (0.0, -0.52, 0.04), (0.64, 0.68, 0.46))
    _oriented_box(h, "tarnish", trun_o, u_b, v_b, w_b, (0.0, -0.44, 0.28), (0.48, 0.46, 0.12))
    # Rear rounded loading cylinder and copper spring coil visible inside the horseshoe arch!
    _oriented_cyl(h, "charcoal", trun_o, u_b, v_b, w_b, -1.24, -0.92, 0.20, 12)
    _coil_spring(h, "rustic_copper", bp(-1.12, -0.22, -0.18), bp(-0.74, -0.22, -0.18), 0.095, turns=4, wire_r=0.020)
    _coil_spring(h, "rustic_brass", bp(-1.12, 0.22, -0.18), bp(-0.74, 0.22, -0.18), 0.095, turns=4, wire_r=0.020)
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

    # --- Very long, thick, clean smooth-tapered steel howitzer barrel (~33 deg elevation) ---
    # Heavy bolted trunnion sleeve collar (s = -0.04 .. +0.52).
    _oriented_cyl(h, "gunmetal", trun_o, u_b, v_b, w_b, -0.04, 0.48, 0.30, 18, r2=0.255)
    _oriented_cyl(h, "iron", trun_o, u_b, v_b, w_b, 0.44, 0.56, 0.268, 18)
    # Smooth thick outer steel barrel jacket (s = +0.54 .. +2.38).
    _oriented_cyl(h, "rustic_steel", trun_o, u_b, v_b, w_b, 0.54, 2.38, 0.250, 20, r2=0.232)
    # Crisp matte-black mid-barrel recoil slot / telescoping step collar (s = +2.02 .. +2.44)!
    # Outer jacket lip + dark recessed step around the narrower inner barrel tube.
    _oriented_cyl(h, "black", trun_o, u_b, v_b, w_b, 2.00, 2.42, 0.238, 20)
    # Clean long smooth narrower forward barrel tube protruding to muzzle (s = +2.36 .. +3.86)!
    # (NO giant slatted muzzle brake box — Factorio's artillery barrel ends in a clean smooth tube!)
    _oriented_cyl(h, "rustic_steel", trun_o, u_b, v_b, w_b, 2.36, 3.86, 0.175, 20, r2=0.165)
    # Clean beveled muzzle crown + deep hollow matte-black rifled bore recess.
    _oriented_ring(h, "rustic_steel", trun_o, u_b, v_b, w_b, 3.80, 3.90, 0.166, 0.118, 20)
    _oriented_cyl(h, "black", trun_o, u_b, v_b, w_b, 3.55, 3.82, 0.118, 16)

    return m


# =============================================================================
# 4. Land Mine (1x1, fill >= 0.5, budget <= 1,500)
# =============================================================================

def build_land_mine():
    """Low weathered olive-brown steel disc, 12 curved rim fins, waffle pressure plate."""
    # Swatches (8 <= 16):
    # olive, rust, patina, brown, tarnish, iron, charcoal, black
    m = Model("land-mine")
    b = m.body

    # Smooth lathed warm olive-brown / rusty steel mine body + recessed dark moat.
    # Grounded lower flange ring (rust/brown) -> curved sloped olive dome -> thick dark rim -> moat.
    flange_profile = [
        (0.0, 0.0),
        (0.395, 0.0),
        (0.395, 0.042),
        (0.362, 0.064),
        (0.340, 0.064),
    ]
    _lathe(b, "rustic_sienna", flange_profile, n=20, closed=False, smooth=True)

    dome_profile = [
        (0.345, 0.056),
        (0.332, 0.100),
        (0.305, 0.138),
        (0.268, 0.166),
        (0.236, 0.172),
    ]
    _lathe(b, "rustic_olive", dome_profile, n=20, closed=False, smooth=True)

    # Recessed thick dark-steel rim ring around the moat (patina/iron).
    rim_profile = [
        (0.242, 0.170),
        (0.214, 0.176),
        (0.200, 0.158),
        (0.194, 0.118),
    ]
    _lathe(b, "iron", rim_profile, n=20, closed=False, smooth=True)
    # Deep dark recessed well bed beneath the raised pressure plate.
    b.cyl("black", (0.0, 0.0, 0.110), (0.0, 0.0, 0.128), 0.200, 16)

    # 12 short curved beveled outer rim fins (evenly spaced, two flanking N/S like ref-north.png!).
    fin_profile = [
        (0.285, 0.0),
        (0.468, 0.0),
        (0.468, 0.056),
        (0.440, 0.092),
        (0.355, 0.138),
        (0.285, 0.152),
    ]
    for i in range(12):
        a = (i + 0.5) * tau / 12.0
        _curved_fin(b, "rustic_olive", a, fin_profile, thickness=0.028)

    # Four subtle low spacer pegs inside the dark annular moat.
    for i in range(4):
        a = i * pi * 0.5 + 0.4
        px, py = 0.150 * cos(a), 0.150 * sin(a)
        b.cyl("patina", (px, py, 0.125), (px, py, 0.165), 0.020, 6)

    # Textured warm cast-iron circular waffle/diamond-grid center pressure plate!
    # Outer beveled rim collar in warm patina/brown, recessed dark bed, diagonal waffle ribs.
    b.cyl("patina", (0.0, 0.0, 0.155), (0.0, 0.0, 0.194), 0.188, 18, r2=0.182)
    b.ring("brown", (0.0, 0.0, 0.192), (0.0, 0.0, 0.209), 0.184, 0.162, 18)
    b.cyl("charcoal", (0.0, 0.0, 0.190), (0.0, 0.0, 0.198), 0.164, 16)

    # Cross-hatched diagonal cast-iron diamond waffle ribs rotated 45 deg (flush inside rim lip!).
    plate_r = 0.158
    rot45 = pi * 0.25
    c45, s45 = cos(rot45), sin(rot45)
    for off in (-0.104, -0.052, 0.0, 0.052, 0.104):
        span = 2.0 * sqrt(max(0.0004, plate_r * plate_r - off * off)) - 0.008
        if span < 0.05:
            continue
        p1 = (-off * s45, off * c45, 0.202)
        b.box("tarnish", p1, (span, 0.020, 0.012), rot=(0.0, 0.0, rot45))
        p2 = (off * c45, off * s45, 0.202)
        b.box("tarnish", p2, (0.020, span, 0.012), rot=(0.0, 0.0, rot45))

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
