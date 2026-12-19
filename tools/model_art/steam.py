"""Three-drum steam engine. Distances in tiles, authored Z up.

The end ports supply a common header. The west steam chest drives a horizontal
crosshead and the rod turns a spoked wheel. Its rim drives the dynamo at twice
crank speed. Relief stacks are static at the client's three steam plume anchors.
"""
from math import asin, cos, hypot, pi, sin, sqrt, tau

from forge import Model
from fittings import coupling

AXLE = (1, 0, 0)
ZERO = (0, 0, 0)
CY, CZ, THROW, ROD = -0.22, 0.815, 0.21, 0.89
MODULE = 0.045
WHEEL, PINION = 24, 12
PITCH = 0.5 * MODULE * (WHEEL + PINION)
GY = CY + PITCH
SLIDER = CY - ROD
PIN_X = -1.339
ROD_X = -1.19
DRUMS = (-1.55, 0.0, 1.65)


def _pose(t):
    angle = tau * t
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
        p.face("gunmetal", [f1, fi, fj, f2])
        p.face("patina", [b1, b2, bj, bi])


def _axle(p, y, z, start, end, r, mat, n=10):
    p.cyl(mat, (start, y, z), (end, y, z), r, n)


def _drive(m):
    for n, y, bore, name in ((WHEEL, CY, 0.378, "Crank wheel"), (PINION, GY, 0.156, "Dynamo pinion")):
        big = n == WHEEL
        phase = 0 if big else pi / n
        speed = 1 if big else -WHEEL / PINION
        gear = m.part(name, pivot=(0, y, CZ), axis=AXLE,
                      motion=lambda t, phase=phase, speed=speed: (ZERO, phase + tau * t * speed))
        _rim(gear, n, y, bore)
        count = 6 if big else 4
        for i in range(count):
            a = i * tau / count
            gear.beam("iron", (-1.11, y, CZ),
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
    _axle(head, SLIDER, CZ, -1.45, ROD_X, 0.055, "iron", 8)
    _axle(head, SLIDER, CZ, -1.46, -1.425, 0.062, "rustic_brass", 6)


def _power_unit(p):
    # Low beam under both pillow blocks. Keep the swept volume of the crank open.
    p.box("iron", (-0.773, 0, 0.189), (0.462, 2.20, 0.275))
    p.box("patina", (-0.825, CY, 0.494), (0.349, 0.291, 0.622))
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
    p.box("iron", (-0.801, 1.057, 0.763), (0.386, 0.246, 0.363), bevel=0.028)
    p.box("grille", (-1.0, 1.057, 0.763), (0.018, 0.187, 0.272))
    # Steam chest, gland and crosshead rails.
    p.box("patina", (ROD_X, -1.844, 0.286), (0.448, 0.73, 0.375))
    p.box("iron", (ROD_X, -1.844, 0.496), (0.507, 0.729, 0.182))
    p.cyl("grey", (ROD_X, -2.27, CZ), (ROD_X, -1.48, CZ), 0.253, 12)
    for y in (-2.271, -1.54):
        p.cyl("iron", (ROD_X, y, CZ), (ROD_X, y + 0.071, CZ), 0.292, 12)
    p.cyl("rustic_brass", (ROD_X, -1.47, CZ), (ROD_X, -1.44, CZ), 0.119, 10)
    for s in (-1, 1):
        p.box("iron", (ROD_X, -1.15, CZ + s * 0.161), (0.159, 0.667, 0.088))
        p.box("rustic_steel", (ROD_X, -1.15, CZ + s * 0.161), (0.17, 0.633, 0.028))
    p.box("patina", (-1.041, -0.951, CZ), (0.149, 0.166, 0.409))
    p.box("black", (ROD_X, -1.853, 1.089), (0.264, 0.59, 0.13))
    p.pipe("rustic_steel", [(ROD_X, -1.812, 1.129), (ROD_X, -1.812, 1.475),
                     (-0.667, -1.812, 1.475), (-0.667, -1.812, 1.36)], 0.062)


def _drum(p, y):
    x = 0.12
    # Uncapped faces at intersections keep the contact collars cheap.
    for z1, z2, r1, r2, mat in (
        (0.72, 0.96, 0.527, 0.686, "iron"),
        (0.96, 1.073, 0.716, 0.716, "patina"),
        (1.073, 1.989, 0.656, 0.656, "jacket"),
        (1.989, 2.027, 0.67, 0.67, "scale"),
        (2.027, 2.125, 0.656, 0.571, "jacket"),
        (2.125, 2.175, 0.571, 0.301, "jacket"),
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
    p.cyl("iron", (x, y, 2.49), (x, y, 2.70), 0.079, 8)
    p.cyl("black", (x, y, 2.698), (x, y, 2.703), 0.06, 8)
    for sign in (-1, 1):
        p.box("rustic_steel", (x + sign * 0.19, y, 2.478), (0.067, 0.10, 0.421))
    _axle(p, y, 2.64, x - 0.24, x + 0.24, 0.039, "rustic_steel", 6)
    p.pipe("rustic_steel", [(x - 0.14, y + 0.14, 2.154), (-0.402, y + 0.14, 2.14),
                     (-0.667, y + 0.14, 1.876), (-0.667, y + 0.14, 1.36)], 0.051, 6)


def _foundation(p, profile, east):
    p.box("iron", (0.10, 0.0, 0.468), (1.452, 4.357, 0.614))
    p.box("patina", (0.10, 0.0, 0.698), (1.566, 4.419, 0.12))
    for y in (-1.804, 0.0, 1.804):
        p.box("iron", (-0.27, y, 0.083), (2.312, 0.235, 0.166))
        for s in (-1, 1):
            p.beam("patina", (0.784, y, 0.72), (1.357, y + s * 0.286, 0.063), 0.126, 0.144)
    # Tie the exposed west feet to the frame without crossing the drive.
    p.beam("patina", (-1.289, 1.804, 0.118), (-0.561, 1.591, 0.692), 0.137, 0.161)
    p.beam("patina", (-1.289, 1.804, 0.118), (-0.787, 1.065, 0.42), 0.137, 0.161)
    p.box("iron", (1.312, 0.0, 0.08), (0.231, 4.304, 0.16))
    for s in (-1, 1):
        p.box("iron", (0, 2.105 * s, 0.401), (0.961, 0.464, 0.802))
        coupling(p, (0, 2.5*s), (0,s), profile, east)
        p.pipe("iron", [(0.367, s * 2.12, 0.524), (0.975, s * 2.12, 0.524),
                          (0.975, s * 2.12, 1.222), (0.463, s * 1.897, 1.222)], 0.068, 6)
    # Pressure header and a service drain on the eastern bank.
    p.cyl("iron", (-0.667, -1.95, 1.36), (-0.667, 1.93, 1.36), 0.086)
    p.cyl("rustic_steel", (0.975, -2.122, 1.116), (0.975, 2.122, 1.116), 0.069, 8)
    p.cyl("rustic_steel", (0.975, 0, 1.116), (0.702, 0, 1.116), 0.069, 8)
    p.box("charcoal", (0.954, 0.27, 0.81), (0.417, 0.713, 0.531))
    p.cyl("iron", (0.984, -1.155, 0.445), (0.984, -1.155, 1.472), 0.205)
    p.cyl("rustic_steel", (0.984, -1.155, 1.469), (0.984, -1.155, 1.565), 0.205, r2=0.108)
    p.cyl("patina", (0.984, -1.155, 1.56), (0.984, -1.155, 2.285), 0.078)
    p.cyl("black", (0.984, -1.155, 2.284), (0.984, -1.155, 2.292), 0.056, 8)


def build(profile="zenith", east=False):
    m = Model("steam-engine", seconds=1.4)
    _foundation(m.body, profile, east)
    for y in DRUMS:
        _drum(m.body, y)
    _power_unit(m.body)
    _drive(m)
    if east:
        # Anisotropic pipe kits need their own east/west ring. Rotate the
        # whole machine, including the local axes of all four rigid tracks.
        def turn(v):
            return (v[1],-v[0],v[2])
        def turn_export(v):
            return (-v[2],v[1],v[0])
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
        # Also check 60 Hz clip interpolation away from the 84 export keys.
        frame = i * 84 / 720
        base = min(int(frame), 83)
        u = frame - base
        (y0, z0), a0, d0 = _pose(base / 84)
        (y1, z1), a1, d1 = _pose((base + 1) / 84)
        y, z = y0 + (y1 - y0) * u, z0 + (z1 - z0) * u
        a = a0 + (a1 - a0) * u
        d = d0 + (d1 - d0) * u
        baked_error = max(baked_error, hypot(y - dy, z - dz),
                          hypot(CY + y - ROD * cos(a) - SLIDER - d, z - ROD * sin(a)))
        piston = SLIDER + slide - 0.85
        piston_travel = min(piston_travel, piston + 2.2, -1.54 - piston)
        gland_margin = min(gland_margin, SLIDER + slide - 0.105 + 1.44)
    gap = min(_min_gap(WHEEL, PINION, -WHEEL / PINION, 0, pi / PINION),
              _min_gap(PINION, WHEEL, -PINION / WHEEL, pi / PINION, 0))
    assert baked_error < 0.0002
    assert gap > 0 and piston_travel > 0 and gland_margin > 0 and length_error < 1e-9
    return {"max_rod_joint_error": length_error, "max_baked_joint_error": baked_error,
            "min_piston_end_clearance": piston_travel,
            "min_gland_clearance": gland_margin, "min_radial_tooth_gap": gap,
            "stroke": 2 * THROW, "pinion_turns_per_crank": -WHEEL / PINION}
