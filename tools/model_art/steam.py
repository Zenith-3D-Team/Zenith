"""Three-drum steam engine. Distances in tiles, authored Z up.

The end ports supply a common header. The west steam chest drives a horizontal
crosshead and the rod turns a spoked wheel. Its rim drives the dynamo at twice
crank speed. Three timed rockers lift the valve stems at the steam plume anchors.
"""
from math import asin, cos, hypot, pi, sin, sqrt, tau

from forge import Model
from fittings import coupling

AXLE = (1, 0, 0)
ZERO = (0, 0, 0)
CY, CZ, THROW, ROD = 0.245, 0.91, 0.21, 0.89
MODULE = 0.045
WHEEL, PINION = 24, 12
PITCH = 0.5 * MODULE * (WHEEL + PINION)
GY = CY + PITCH
SLIDER = CY - ROD
PIN_X = -1.339
ROD_X = -1.19
FRAMES = 32  # One turn of the horizontal engine sheet at full activity.
DRUMS = (-1.55, 0.0, 1.65)


def _pose(t):
    angle = tau * t - pi / 2
    dy, dz = THROW * cos(angle), THROW * sin(angle)
    slide = dy + ROD - sqrt(ROD**2 - dz**2)
    return (dy, dz), asin(dz / ROD), slide


def _teeth(n):
    # Short, relieved trapezoidal teeth. Narrow the tips on both gears and
    # leave backlash for linear interpolation of the rigid animation samples.
    r = n * MODULE / 2
    for i in range(n):
        for addendum, side in ((-0.91, -1), (0.68, -1), (0.68, 1), (-0.91, 1)):
            a = i * tau / n + side * (0.89 * pi / (2 * n) - addendum * 0.68 / n)
            yield a, r + MODULE * addendum


def _rim(p, n, y, bore):
    outer = list(_teeth(n))

    def vertex(x, a, r):
        return (x, y + r * cos(a), CZ + r * sin(a))

    for (a, ra), (b, rb) in zip(outer, outer[1:] + outer[:1]):
        f1, f2 = vertex(-1.17, a, ra), vertex(-1.17, b, rb)
        b1, b2 = vertex(-1.045, a, ra), vertex(-1.045, b, rb)
        fi, fj = vertex(-1.17, a, bore), vertex(-1.17, b, bore)
        bi, bj = vertex(-1.045, a, bore), vertex(-1.045, b, bore)
        p.face("rustic_steel", [f1, f2, b2, b1])
        p.face("iron", [fj, fi, bi, bj])
        p.face("rustic_brass", [f1, fi, fj, f2])
        p.face("patina", [b1, b2, bj, bi])


def _axle(p, y, z, start, end, r, mat, n=10):
    p.cyl(mat, (start, y, z), (end, y, z), r, n)


def _drive(m):
    for n, y, bore, name in ((WHEEL, CY, 0.378, "Crank wheel"), (PINION, GY, 0.156, "Dynamo pinion")):
        big = n == WHEEL
        phase = -pi / 2 if big else pi / n + pi
        speed = 1 if big else -WHEEL / PINION
        gear = m.part(name, pivot=(0, y, CZ), axis=AXLE,
                      motion=lambda t, phase=phase, speed=speed: (ZERO, phase + tau * t * speed))
        _rim(gear, n, y, bore)
        count = 6 if big else 4
        for i in range(count):
            a = i * tau / count
            gear.beam("rustic_brass", (-1.11, y, CZ),
                      (-1.11, y + (bore + 0.02) * cos(a), CZ + (bore + 0.02) * sin(a)),
                      0.083 if big else 0.055, 0.085, up=AXLE)
        _axle(gear, y, CZ, -1.213, -1.028, 0.123 if big else 0.088, "iron")
        _axle(gear, y, CZ, -1.235, -0.923, 0.069 if big else 0.05, "rustic_steel", 8)
        if big:
            gear.box("patina", (-1.16, CY + THROW / 2, CZ), (0.095, THROW, 0.129))
            _axle(gear, CY + THROW, CZ, -1.44, -1.135, 0.058, "rustic_chrome")
            _axle(gear, CY + THROW, CZ, -1.452, -1.4, 0.068, "rustic_brass", 6)
            gear.box("iron", (-1.169, CY - 0.295, CZ), (0.08, 0.143, 0.263))

    rod = m.part("Connecting rod", pivot=(PIN_X, CY, CZ), axis=AXLE,
                 motion=lambda t: ((0, *_pose(t)[0]), _pose(t)[1]))
    rod.box("rustic_steel", (PIN_X, CY - ROD / 2, CZ), (0.076, ROD, 0.104))
    rod.box("iron", (PIN_X - 0.039, CY - ROD / 2, CZ), (0.008, ROD - 0.23, 0.042))
    for y in (CY, SLIDER):
        _axle(rod, y, CZ, PIN_X - 0.056, PIN_X + 0.056, 0.105, "rustic_steel", 12)
        _axle(rod, y, CZ, PIN_X - 0.064, PIN_X - 0.056, 0.079, "black", 10)
    head = m.part("Crosshead", motion=lambda t: ((0, _pose(t)[2], 0), 0))
    head.box("rustic_brass", (ROD_X, SLIDER, CZ), (0.147, 0.151, 0.223))
    head.cyl("rustic_chrome", (ROD_X, SLIDER, CZ), (ROD_X, SLIDER - 0.85, CZ), 0.055, 10)
    # The piston and its packing ring travel on the same rigid rod, inside the bore.
    y = SLIDER - 0.85
    head.cyl("iron", (ROD_X, y - .021, CZ), (ROD_X, y + .021, CZ), .205, 12)
    head.cyl("rustic_brass", (ROD_X, y - .009, CZ), (ROD_X, y + .009, CZ), .211, 12)
    _axle(head, SLIDER, CZ, -1.45, ROD_X, 0.055, "iron", 8)
    _axle(head, SLIDER, CZ, -1.46, -1.425, 0.062, "rustic_brass", 6)


def _power_unit(p):
    # Low beam under both pillow blocks. Keep the swept volume of the crank open.
    p.box("iron", (-0.773, CY, 0.189), (0.462, 2.20, 0.275))
    p.box("patina", (-0.825, CY, 0.54), (0.349, 0.291, 0.714))
    _axle(p, CY, CZ, -1.013, -0.565, 0.187, "iron", 12)
    _axle(p, CY, CZ, -1.023, -0.987, 0.106, "rustic_brass")
    # Copper-wound dynamo in a ribbed housing.
    _axle(p, GY, CZ, -0.977, -0.569, 0.378, "patina", 14)
    for x in (-1.006, -0.728):
        _axle(p, GY, CZ, x, x + 0.096, 0.412, "iron", 14)
    for i in range(12):
        a = i * tau / 12
        p.box("rustic_steel", (-0.8, GY + 0.38 * cos(a), CZ + 0.38 * sin(a)),
              (0.31, 0.063, 0.061), rot=(a, 0, 0))
    p.box("charcoal", (-0.799, GY, 0.366), (0.404, 0.53, 0.239))
    _axle(p, GY, CZ, -1.022, -0.977, 0.146, "rustic_steel", 12)
    p.box("iron", (-0.801, GY + .47, CZ - .052), (0.386, 0.246, 0.363), bevel=0.028)
    p.box("grille", (-1.0, GY + .47, CZ - .052), (0.018, 0.187, 0.272))
    # Steam chest, gland and crosshead rails.
    p.box("patina", (ROD_X, CY - 1.624, 0.286), (0.448, 0.73, 0.375))
    p.box("iron", (ROD_X, CY - 1.624, 0.58), (0.507, 0.729, 0.182))
    p.ring("gunmetal", (ROD_X, CY - 2.05, CZ), (ROD_X, CY - 1.26, CZ), 0.253, 0.22, 12)
    for y in (CY - 2.051, CY - 1.32):
        p.ring("iron", (ROD_X, y, CZ), (ROD_X, y + 0.071, CZ), 0.292, 0.07, 12)
    p.ring("rustic_brass", (ROD_X, CY - 1.25, CZ), (ROD_X, CY - 1.22, CZ), 0.119, .06, 10)
    for s in (-1, 1):
        p.box("iron", (ROD_X, CY - 0.93, CZ + s * 0.161), (0.159, 0.667, 0.088))
        p.box("rustic_steel", (ROD_X, CY - 0.93, CZ + s * 0.161), (0.17, 0.633, 0.028))
    p.box("patina", (-1.041, CY - 0.731, CZ), (0.149, 0.166, 0.409))
    p.box("black", (ROD_X, CY - 1.633, CZ + .274), (0.264, 0.59, 0.13))
    p.pipe("rustic_steel", [(ROD_X, CY - 1.592, CZ + .314), (ROD_X, CY - 1.592, 1.475),
                     (-0.667, CY - 1.592, 1.475), (-0.667, CY - 1.592, 1.36)], 0.062)

    p.cyl("patina", (ROD_X, CY - 2.07, CZ), (ROD_X, CY - 2.04, CZ), .23, 12)
    for i in range(8):
        a = i * tau / 8
        u, v = ROD_X + .25*cos(a), CZ + .25*sin(a)
        p.cyl("rustic_chrome", (u, CY-2.08, v), (u, CY-2.045, v), .028, 6)

    # Return bends over the ribbed end of the generator, outside the pinion sweep.
    for x in (-1.39, -1.23, -1.07):
        p.pipe("gunmetal", [(x, GY+.38, .59), (x, GY+.38, 1.18),
                            (x, GY+.49, 1.30), (x, GY+.78, 1.30),
                            (x, GY+.88, 1.17), (x, GY+.88, .58)], .038, 7)
    p.cyl("iron", (-1.05,GY+.33,CZ), (-1.05,GY+.93,CZ), .374, 16)
    for y in (GY+.34, GY+.86):
        p.cyl("scale", (-1.05,y,CZ), (-1.05,y+.061,CZ), .40, 16)
        for k in range(6):
            a = k*pi/5
            x, z = -1.05+.357*cos(a), CZ+.357*sin(a)
            p.cyl("rustic_chrome", (x,y-.018,z), (x,y+.07,z), .025, 6)
    p.box("patina", (-1.04,GY+.64,.35), (.55,.60,.5), .045)
    p.pipe("gunmetal", [(-1.05, GY+.62, 1.2), (-1.05, GY+.62, 1.51),
                        (-.96, GY+.62, 1.60), (-.67, GY+.62, 1.60),
                        (-.67, GY+.62, 1.36)], .078, 8)


def _drum(p, y):
    x = 0.12
    # Uncapped faces at intersections keep the contact collars cheap.
    for z1, z2, r1, r2, mat in (
        (0.72, 0.96, 0.527, 0.686, "iron"),
        (0.96, 1.073, 0.716, 0.716, "patina"),
        (1.073, 1.989, 0.656, 0.656, "tank_steel"),
        (1.989, 2.027, 0.67, 0.67, "scale"),
        (2.027, 2.125, 0.656, 0.571, "tank_steel"),
        (2.125, 2.175, 0.571, 0.301, "tank_steel"),
        (2.175, 2.218, 0.301, 0.301, "patina"),
    ):
        p.cyl(mat, (x, y, z1), (x, y, z2), r1, 16, r2=r2, caps=False)
    # Flat annular rims between radius changes.
    for z, outer, inner, mat in ((0.96, 0.716, 0.686, "iron"),
                                 (1.073, 0.716, 0.656, "scale"),
                                 (1.989, 0.67, 0.656, "scale"),
                                 (2.027, 0.67, 0.656, "scale")):
        if z in (0.96, 1.989):
            outer, inner = inner, outer
        for i in range(16):
            p.face(mat, [(x + r * cos(a), y + r * sin(a), z) for r, a in (
                (outer, i * tau / 16), (outer, (i + 1) * tau / 16),
                (inner, (i + 1) * tau / 16), (inner, i * tau / 16))])
    p.cyl("iron", (x, y, 2.217), (x, y, 2.273), 0.305, 12)
    for i in range(4):
        a = tau * (i + 0.5) / 4
        u, v = x + 0.234 * cos(a), y + 0.234 * sin(a)
        p.cyl("rustic_steel", (u, v, 2.271), (u, v, 2.316), 0.036, 6, caps=False)
        p.face("rustic_steel", [(u + 0.036 * cos(k * tau / 6), v + 0.036 * sin(k * tau / 6), 2.316)
                         for k in range(6)])
    p.cyl("iron", (x, y, 2.27), (x, y, 2.432), 0.135, 10)
    p.cyl("gunmetal", (x, y, 2.43), (x, y, 2.496), 0.143, 10)
    p.ring("scale", (x,y,2.155), (x,y,2.18), .35, .299, 16)
    p.ring("scale", (x,y,1.061), (x,y,1.115), .678, .65, 16)
    for i in range(10):
        a = tau*i/10
        u, v = x+.68*cos(a), y+.68*sin(a)
        p.cyl("rustic_steel", (u,v,1.068), (u,v,1.102), .026, 6)
    p.pipe("gunmetal", [(x - 0.14, y + 0.14, 2.154), (-0.402, y + 0.14, 2.14),
                     (-0.667, y + 0.14, 1.876), (-0.667, y + 0.14, 1.36)], 0.063, 8)


def _valve(m, y, index):
    # The pin at the tip rides in the horizontal slot in the valve stem.
    # The three steam admissions follow the crank, a third of a turn apart.
    x, arm, h = .12, .30, 2.70
    pivot = (x+arm, y, h)
    p = m.body
    p.box("iron", (x+.23,y,2.24), (.36,.20,.12), .024)
    for sign in (-1, 1):
        v = y+sign*.078
        p.beam("patina", (x+.255,v,2.27), (x+arm,v,h), .068,.065)
    p.cyl("rustic_chrome", (x+arm,y-.137,h), (x+arm,y+.137,h), .047, 8)

    def rock(t):
        return .44 * sin(tau*(t+index/3))

    rocker = m.part(f"Valve rocker {index}", pivot=pivot, axis=(0,1,0),
                    motion=lambda t: (ZERO, rock(t)))
    rocker.beam("gunmetal", (x,y,h), pivot, .068, .069)
    rocker.cyl("rustic_brass", (x,y-.118,h), (x,y+.118,h), .032, 8)
    stem = m.part(f"Valve stem {index}", pivot=(x,y,h),
                  motion=lambda t: ((0,0,arm*sin(rock(t))), 0))
    stem.cyl("rustic_chrome", (x,y,2.31), (x,y,h-.039), .055, 8)
    # Bridge the two slot cheeks below the pin, seating them on the stem.
    stem.box("iron", (x+.015,y,h-.056), (.13,.174,.025))
    for side in (-.076,.076):
        for sign in (-1,1):
            stem.box("iron", (x+.015,y+side,h+sign*.05), (.144,.034,.026))
            stem.box("iron", (x+.015+sign*.06,y+side,h), (.024,.034,.08))


def _foundation(p, profile, east):
    p.box("iron", (0.10, 0.0, 0.468), (1.452, 4.357, 0.614))
    p.box("patina", (0.10, 0.0, 0.698), (1.566, 4.419, 0.12))
    for y in (-1.804, 0.0, 1.804):
        p.box("iron", (-0.12, y, 0.083), (2.012, 0.188, 0.166))
        for s in (-1, 1):
            p.beam("patina", (0.784, y, 0.72), (1.357, y + s * 0.286, 0.063), 0.126, 0.144)
    # Splayed west trestles support the generator and the two bearing seats.
    for y in (-1.57, -.14, 1.55):
        p.box("iron", (-1.12,y,.17), (.35,.21,.34), .025)
        for sign in (-1,1):
            end = (-1.39, y + sign*.56, .064)
            p.beam("scale", (-1.10,y,.44), end, .098, .113)
            p.box("patina", end, (.175,.17,.128))
        p.beam("iron", (-1.09,y,.37), (-.73,y,.17), .105)
    # Clamped supply loop at the rear of the dynamo.
    p.pipe("rustic_steel", [(-.73,1.52,.91), (-1.34,1.52,.91),
                            (-1.42,1.61,.91), (-1.42,2.03,.91),
                            (-1.32,2.14,.91), (-.58,2.14,.91),
                            (-.46,2.14,.68)], .058, 8)
    p.cyl("tank_steel", (-.86,1.83,1.14), (-.86,1.83,1.74), .147, 10)
    p.cyl("gunmetal", (-.86,1.83,1.74), (-.86,1.83,1.82), .147, 10, r2=.08)
    p.pipe("gunmetal", [(-.86,1.83,1.58),(-.86,1.48,1.58),
                        (-.75,1.38,1.58),(-.67,1.38,1.36)], .061)
    p.box("iron", (1.312, 0.0, 0.08), (0.231, 4.304, 0.16))
    for s in (-1, 1):
        for x in (-.235,.235):
            p.pipe("gunmetal", [(x,s*2.24,.75),(x,s*2.24,.94),
                                (x,s*2.15,1.023),(x,s*1.95,1.023)], .052, 7)
            p.cyl("scale", (x,s*2.24,.799), (x,s*2.24,.86), .08, 8)
        p.box("iron", (0, 2.105 * s, 0.401), (0.961, 0.464, 0.802))
        coupling(p, (0, 2.5*s), (0,s), profile, east)
        p.pipe("iron", [(0.367, s * 2.12, 0.524), (0.975, s * 2.12, 0.524),
                          (0.975, s * 2.12, 1.222), (0.463, s * 1.897, 1.222)], 0.068, 6)
    # Pressure header and a service drain on the eastern bank.
    p.cyl("iron", (-0.667, -1.95, 1.36), (-0.667, 1.93, 1.36), 0.086)
    p.cyl("rustic_steel", (0.975, -2.122, 1.116), (0.975, 2.122, 1.116), 0.069, 8)
    p.cyl("rustic_steel", (0.975, 0, 1.116), (0.702, 0, 1.116), 0.069, 8)
    p.box("charcoal", (0.954, 0.27, 0.81), (0.417, 0.713, 0.531))
    drain_y = 1.45 if east else -1.155
    p.cyl("iron", (0.984, drain_y, 0.445), (0.984, drain_y, 1.472), 0.205)
    p.cyl("rustic_steel", (0.984, drain_y, 1.469), (0.984, drain_y, 1.565), 0.205, r2=0.108)
    p.cyl("patina", (0.984, drain_y, 1.56), (0.984, drain_y, 2.285), 0.078)
    p.ring("rustic_brass", (.984, drain_y, 2.26), (.984, drain_y, 2.30), .088, .055, 8)
    p.cyl("black", (0.984, drain_y, 2.284), (0.984, drain_y, 2.292), 0.056, 8)


def build(profile="zenith", east=False):
    m = Model("steam-engine", seconds=FRAMES/60)
    _foundation(m.body, profile, east)
    for i, y in enumerate(DRUMS):
        _drum(m.body, y)
        _valve(m, y, i)
    _power_unit(m.body)
    _drive(m)
    if east:
        # Anisotropic pipe kits need their own east/west ring. Rotate the
        # whole machine, so the drive is visible from the south in the H sprite.
        def turn(v):
            return (-v[1],v[0],v[2])
        def turn_export(v):
            return (v[2],v[1],-v[0])
        m.name += "-east"
        for part in m.parts:
            part.pivot,part.axis = turn(part.pivot),turn(part.axis)
            if part.motion:
                def rotated(t, motion=part.motion):
                    delta,a = motion(t)
                    return turn(delta),a
                part.motion = rotated
            for vertices,_ in part.groups.values():
                vertices[:] = [(turn_export(v),turn_export(n),uv) for v,n,uv in vertices]
    return m


def _min_gap(n, m, speed, phase, other_phase):
    """Radial backlash at every approaching tooth corner over one tooth pass."""
    from math import atan2

    template = list(_teeth(m))[:5]
    gap = 1.0
    for sample in range(121):
        a = tau * sample / (120 * n)
        for angle, r in _teeth(n):
            x = r * cos(angle + phase + a) - PITCH
            z = r * sin(angle + phase + a)
            d = hypot(x, z)
            if d > m * MODULE / 2 + MODULE * 0.85:
                continue
            theta = (atan2(z, x) - other_phase - a * speed - template[0][0]) % (tau / m) + template[0][0]
            for (u, ra), (v, rb) in zip(template, template[1:]):
                if u <= theta <= v:
                    other_r = ra * rb * sin(v - u) / (ra * sin(theta - u) + rb * sin(v - theta))
                    gap = min(gap, d - other_r)
                    break
    return gap


def validate():
    length_error = baked_error = 0.0
    gland_margin = piston_travel = 1.0
    for i in range(721):
        (dy, dz), angle, slide = _pose(i / 720)
        length_error = max(length_error, abs(CY + dy - ROD * cos(angle) - SLIDER - slide),
                           abs(dz - ROD * sin(angle)))
        # Also check 60 Hz clip interpolation away from the export keys.
        frame = i * FRAMES / 720
        base = min(int(frame), FRAMES-1)
        u = frame - base
        (y0, z0), a0, d0 = _pose(base / FRAMES)
        (y1, z1), a1, d1 = _pose((base + 1) / FRAMES)
        y, z = y0 + (y1 - y0) * u, z0 + (z1 - z0) * u
        a = a0 + (a1 - a0) * u
        d = d0 + (d1 - d0) * u
        baked_error = max(baked_error, hypot(y - dy, z - dz),
                          hypot(CY + y - ROD * cos(a) - SLIDER - d, z - ROD * sin(a)))
        piston = SLIDER + slide - 0.85
        piston_travel = min(piston_travel, piston - (CY-1.98) - .021, CY-1.32 - piston - .021)
        gland_margin = min(gland_margin, SLIDER + slide - 0.105 - (CY-1.22))
    gap = min(_min_gap(WHEEL, PINION, -WHEEL / PINION, 0, pi / PINION),
              _min_gap(PINION, WHEEL, -PINION / WHEEL, pi / PINION, 0))
    # Maximum chord error at the midpoint of a sampled crank arc.
    assert baked_error <= THROW * (1 - cos(pi / FRAMES)) + 1e-9
    # Horizontal travel of the rocker tip must leave the pin inside the slot.
    slot_margin = min(.033, .063 - .30*(1-cos(.44))) - .032
    assert slot_margin > 0
    assert gap > 0 and piston_travel > 0 and gland_margin > 0 and length_error < 1e-9
    return {"max_rod_joint_error": length_error, "max_baked_joint_error": baked_error,
            "min_piston_end_clearance": piston_travel,
            "valve_slot_margin": slot_margin, "min_gland_clearance": gland_margin, "min_radial_tooth_gap": gap,
            "stroke": 2 * THROW, "pinion_turns_per_crank": -WHEEL / PINION}
