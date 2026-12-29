"""Open-frame assemblers for Foundry and the built-in model pack.

The local drive plane is spanned by RUN and Z. All axles point along SHAFT.
One turn of the exposed wheel is a complete press cycle. Work, speed and
fluid covers are controlled by the client. Coordinates are in tiles, Z up.
"""
from math import atan2, cos, dist, hypot, pi, sin, tau

from forge import Model, O, Z, add, basis, mul, sub, unit
from mechanisms import check_gear_mesh, crank_slider, gear_wheel, verify_crank_slider

MODULE = .032
PINION, WHEEL = 12, 24
CENTRES = (PINION + WHEEL) * MODULE / 2
CRANK = .14
DURATION = 64 / 60

RUN = (0.8, 0.6, 0.0)
SHAFT = (0.6, -0.8, 0.0)
WHEEL_CENTRE = (-0.465, -0.620, 0.82)
YAW = atan2(RUN[1], RUN[0])
ROD = 0.90
GUIDE = 0.204
REAR = -0.206
# Integer tooth offsets put valleys at both contact points at rest.
PRIMARY_ANGLE = 4 * tau / WHEEL
AUX_ANGLE = tau / WHEEL
CAST = "rustic_cast"
CASE = "rustic_drive_case"
PAINT = {2: "rustic_assembly_blue", 3: "rustic_assembly_green"}
# Only the perimeter rises. The gear train and its bed stay referenced to the floor.
WALL_BASE = 0.11
WALL_HEIGHT = 1.22 - WALL_BASE
DIE_FACE = 1.2335
STOCK = 0.064
ROCKER = 0.50


def _point(run=0.0, depth=0.0, rise=0.0):
    return add(WHEEL_CENTRE, add(mul(RUN, run), add(mul(SHAFT, depth), mul(Z, rise))))


def _journal(p, mat, x, y, low, high, radius, sides=10):
    p.cyl(mat, (x, y, low), (x, y, high), radius, sides)


def _sleeve(p, mat, a, b, radius, n=12):
    """Wrap a single worn finish around a tube between two end fittings."""
    u, v = basis(unit(sub(b, a)))
    normals = [add(mul(u, cos(i * tau / n)), mul(v, sin(i * tau / n))) for i in range(n)]
    for i in range(n):
        l, r = normals[i], normals[(i + 1) % n]
        pts = [add(c, mul(d, radius)) for c, d in ((a, l), (a, r), (b, r), (b, l))]
        p.face(mat, pts, [(0, i/n), (0, (i+1)/n), (1, (i+1)/n), (1, i/n)], [l, r, r, l])
    p.face(mat, [add(a, mul(d, radius)) for d in reversed(normals)])
    p.face(mat, [add(b, mul(d, radius)) for d in normals])


def _outline(r, corner):
    return [(r, -corner), (r, corner), (corner, r), (-corner, r),
            (-r, corner), (-r, -corner), (-corner, -r), (corner, -r)]


def fastener(p, center, normal):
    # Six flat shoulders and a burnished head, omitting the embedded cap.
    x, y, z = center
    nx, ny, slope = normal
    up_scale = 1 / hypot(1, slope)
    def ring(d, r):
        points = []
        for j in range(6):
            a = j * tau / 6
            up = r * sin(a) * up_scale
            radial = d - up * slope
            points.append((x + nx*radial - ny*r*cos(a),
                           y + ny*radial + nx*r*cos(a),
                           z + d*slope + up))
        return points

    base, head = ring(.043, .045), ring(.074, .031)
    for i in range(6):
        p.face("black", [base[i-1], base[i], head[i], head[i-1]])
    p.face("rustic_chrome", head)


def _wall(p, i, a, b, c, d, paint):
    """A rolled upper lip and individually bolted trapezoidal access plates."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    length = hypot(dx, dy)
    nx, ny = dy / length, -dx / length
    # The front access apron sits below the shoulders, exposing the flywheel.
    height = 0.80 if i == 6 else WALL_HEIGHT
    normal = (nx, ny, ((a[0] - c[0]) * nx + (a[1] - c[1]) * ny) / height)

    def at(u, v, lift=0.0):
        xy = tuple((1 - v) * ((1 - u) * a[k] + u * b[k]) +
                   v * ((1 - u) * c[k] + u * d[k]) for k in (0, 1))
        return add((*xy, WALL_BASE + v * height), mul(normal, lift))

    p.prism("iron", [at(0, 0), at(1, 0), at(1, 1), at(0, 1)], mul(normal, -0.070))
    p.beam("black", at(0, 0.05), at(1, 0.05), 0.054, 0.064)
    if i == 7:
        # Recessed maintenance steps at the front right corner.
        for u in (0.055, 0.945):
            p.beam(CAST, at(u, 0.03, 0.03), at(u, 1.0, 0.03), 0.069, 0.07)
        for v in (0.30, 0.57, 0.84):
            p.beam("steel", at(0.06, v, 0.05), at(0.94, v, 0.05), 0.068, 0.05)
        return
    count = 1 if i % 2 else 4
    for k in range(count):
        left, right = (k + 0.019) / count, (k + 0.981) / count
        lo = 0.18 if i % 2 else 0.22
        # Leave a dark inset between doors and ease the exposed edges.
        points = [at(left, lo), at(right, lo), at(right, 0.91), at(left, 0.91)]
        raised = [at(left + 0.017 / count, lo + 0.026, 0.045),
                  at(right - 0.017 / count, lo + 0.026, 0.045),
                  at(right - 0.017 / count, 0.884, 0.045),
                  at(left + 0.017 / count, 0.884, 0.045)]
        for j in range(4):
            p.face("iron" if j == 1 else CAST, [points[j-1], points[j], raised[j], raised[j-1]])
        uv = [(0, 0), (1, 0), (1, 1), (0, 1)]
        p.face(paint, raised, uv=uv[::-1] if k % 2 else uv)
        if count == 4:
            for u in (0.15, 0.85):
                for v in (0.33, 0.78):
                    fastener(p, at((k + u) / count, v), normal)
        else:
            for u, v in ((0.28, 0.72), (0.68, 0.30)):
                fastener(p, at(u, v), normal)
    if i == 6:
        for k in range(4):
            p.box(paint, (-0.78 + k * 0.52, -1.39, 0.078), (0.47, 0.15, 0.156))
    _sleeve(p, paint, at(0, 0.983), at(1, 0.983), 0.076, 8)
    if count == 4:
        for u in (0.03, 0.967):
            p.cyl(CAST, at(u - 0.013, 0.983), at(u + 0.013, 0.983), 0.084, 8)


def _shell(p, paint):
    # A thinner liner and shorter corner bevel clear the tier 3 regulator
    # and copper return line without changing the base or the drive bed.
    lo, hi = _outline(1.411, 1.122), _outline(1.185, 0.970)
    p.prism("black", [(*v, 0) for v in lo], (0, 0, 0.127))
    p.prism("black", [(*v, 0.12) for v in _outline(1.185, 0.923)], (0, 0, 0.247))
    for i in range(8):
        j = (i + 1) % 8
        _wall(p, i, lo[i], lo[j], hi[i], hi[j], paint)
    # The cavity must stay below the large wheel's lowest tooth.
    p.box("grille", (0.265, -0.55, 0.382), (1.48, 1.03, 0.036))
    p.box("iron", (0, 0.687, 0.485), (2.14, 0.78, 0.253), 0.042)


def _cycle(t):
    """Short hold at die contact, then ramp the entire transmission together."""
    hold, ramp = 0.035, 0.105
    u = max(0.0, min(t, 1 - t) - hold)
    advance = u*u/(2*ramp) if u < ramp else u - ramp/2
    phase = advance / (1 - 2*hold - ramp)
    return phase if t <= 0.5 else 1 - phase


def _spin(turns):
    return lambda t: (O, tau * turns * _cycle(t))


def _gear_train(m, tier):
    wheel = m.part("crank_wheel_24", WHEEL_CENTRE, SHAFT, _spin(1))
    # Two parallel inputs on tier 3. Stagger the teeth around the common
    # output shaft to leave room for the sliding press and its upper cap.
    stages = [(0, PRIMARY_ANGLE, "pinion_12")]
    if tier == 3:
        stages.append((REAR, AUX_ANGLE, "aux_pinion_12"))
    for station, angle, name in stages:
        centre = _point(CENTRES * cos(angle), station, CENTRES * sin(angle))
        pinion = m.part(name, centre, SHAFT, _spin(-WHEEL / PINION))
        gear_wheel(pinion, centre, SHAFT, PINION, MODULE, 0.098, 0.098, 4,
                   rim_mat="rustic_chrome", face_mat="black", hub_mat="iron", phase=angle + pi / PINION)
        gear_wheel(wheel, _point(depth=station), SHAFT, WHEEL, MODULE, 0.118, 0.274, 6,
                   rim_mat="rustic_chrome", face_mat="black", hub_mat=CASE)
        pinion.cyl("rustic_brass", add(centre, mul(SHAFT, -0.078)), add(centre, mul(SHAFT, 0.08)), 0.061, 8)
        # Bearing blocks on the inboard face carry the small gears.
        bearing = add(centre, mul(SHAFT, -0.105))
        m.body.ring("iron", bearing, add(centre, mul(SHAFT, -0.061)), 0.095, 0.067, 10)
        m.body.beam("iron", bearing, (*bearing[:2], 0.40), 0.088, 0.048, up=SHAFT)
        # A stepped reduction case connects the cantilevered input to the motor.
        base = add(centre, mul(SHAFT, -0.105))
        m.body.cyl(CASE, base, add(base, mul(SHAFT, -0.20)), 0.114, 10, r2=0.149)
        m.body.beam("iron", add(base, mul(SHAFT, -0.20)), (-0.328, 0.46, 1.03),
                    0.127, 0.141)
    wheel.cyl("iron", _point(depth=_barrel_end(tier) + 0.008), _point(depth=0.111), 0.082, 12)
    wheel.cyl("rustic_brass", _point(depth=0.088), _point(depth=0.138), 0.058, 8)
    wheel.beam("iron", _point(depth=0.098), _point(CRANK, 0.098), 0.10, 0.078, up=SHAFT)
    wheel.cyl("steel", _point(CRANK, 0.075), _point(CRANK, GUIDE + 0.064), 0.034, 10)


def _rod_pose(t):
    (dx, dz), angle, _ = crank_slider(_cycle(t), 1, CRANK, ROD)
    return add(mul(RUN, dx), mul(Z, dz)), angle


def _ram_pose(t):
    _, _, displacement = crank_slider(_cycle(t), 1, CRANK, ROD)
    return mul(RUN, displacement), 0.0


def _press_head(m, tier, paint):
    """A cap-and-rod slider in front of the gears, running in two rails."""
    p = m.body
    end = ROD + CRANK
    wrist = _point(end, GUIDE)
    rod = m.part("connecting_rod", _point(CRANK, GUIDE), SHAFT, _rod_pose)
    rod.beam(CAST, _point(CRANK + 0.055, GUIDE), _point(end - 0.055, GUIDE),
             0.103, 0.071, up=SHAFT)
    rod.beam("iron", _point(CRANK + 0.095, GUIDE + 0.035), _point(end - 0.095, GUIDE + 0.035),
             0.044, 0.010, up=SHAFT)
    for s in (CRANK, end):
        rod.ring("steel", _point(s, GUIDE - 0.046), _point(s, GUIDE + 0.046), 0.078, 0.036, 10)

    ram = m.part("crosshead", wrist, Z, _ram_pose)
    ram.cyl("steel", _point(end, GUIDE - 0.11), _point(end, GUIDE + 0.063), 0.034, 10)
    rot = (0, 0, YAW)
    # The tall saddle rides behind the rod's outer eye.
    p.box("iron", _point(0.975, 0.047, -0.305), (0.80, 0.284, 0.288), 0.03, rot)
    for offset in (-0.021, 0.115):
        p.cyl("steel", _point(0.62, offset, -0.130), _point(1.26, offset, -0.130), 0.033, 8)
    ram.box("rustic_steel", _point(end, 0.047), (0.204, 0.193, 0.194), 0.018, rot)
    ram.box(paint, _point(end, 0.047, 0.205), (0.194, 0.191, 0.365), 0.026, rot)
    ram.box("iron", _point(end, 0.047, 0.345), (0.227, 0.218, 0.074), 0.015, rot)
    cap = {1: 0.462, 2: 0.531, 3: 0.635}[tier]
    ram.box(paint, _point(end + 0.052, 0.047, (cap + 0.37) / 2),
            (0.327, 0.234, cap - 0.37), 0.031, rot)
    x, y, _ = _point(end - 0.05, 0.047)
    _sleeve(ram, paint, (x, y, 1.19), (x, y, 0.82 + cap), 0.136, 14)
    _journal(ram, "rustic_brass", x, y, 0.82 + cap, 0.848 + cap, 0.107, 12)
    _journal(ram, "steel", x, y, 0.848 + cap, 0.861 + cap, 0.066, 8)
    _journal(ram, "iron", x, y, 0.861 + cap, 0.874 + cap, 0.034, 6)
    ram.cyl("steel", _point(end + 0.17, 0.047, cap - 0.079),
            _point(end + 0.565, 0.047, cap - 0.079), 0.049, 10)
    nose = DIE_FACE - STOCK
    ram.box("steel", _point(nose - 0.04, 0.047, 0.05), (0.08, 0.092, 0.125), rot=rot)
    # A strip held across the die by its two edge guides. The nose kisses it at TDC.
    p.box("rustic_brass", _point(nose + STOCK/2, 0.047, 0.05), (STOCK, 0.396, 0.177), rot=rot)
    for d in (-0.11, 0.204):
        p.box(CASE, _point(1.23, d, 0.172), (0.171, 0.075, 0.067), rot=rot)
    # Seat the sleeve on the casting without blocking the travelling rod.
    seat = cap - 0.079 - 0.085
    p.box(CAST, _point(1.384, 0.045, (seat - 0.265)/2),
          (0.201, 0.41, seat + 0.265), 0.033, rot)
    p.box("steel", _point(1.258, 0.048, 0.05), (0.049, 0.21, 0.22), rot=rot)
    p.ring(paint, _point(1.295, 0.047, cap - 0.079), _point(1.735, 0.047, cap - 0.079), 0.126, 0.06, 12)
    for s in (1.311, 1.666):
        p.ring("iron", _point(s - 0.03, 0.047, cap - 0.079), _point(s + 0.03, 0.047, cap - 0.079), 0.144, 0.059, 10)
    # (Tier one's page of 16 finishes is full: its ochre there, or it had no room for the status lamp.)
    p.cyl("ochre" if tier == 1 else "yellow", _point(1.337, 0.047, cap - 0.079), _point(1.355, 0.047, cap - 0.079), 0.131, 12, caps=False)
    p.cyl("rustic_steel", _point(1.725, 0.047, cap - 0.079), _point(1.765, 0.047, cap - 0.079),
          0.128, 12, r2=0.096)


def _barrel_end(tier):
    return -0.309 if tier == 3 else -0.105

def _barrel(p, tier):
    """Bolted diagonal gearbox, with its central shaft leading to the big wheel."""
    end = _barrel_end(tier)
    p.box("iron", _point(depth=-0.54, rise=-0.274), (0.438, 0.375, 0.354),
          rot=(0, 0, YAW))
    _sleeve(p, CAST, _point(depth=-0.727), _point(depth=end), 0.294, 16)
    p.cyl("iron", _point(depth=-0.718), _point(depth=-0.774), 0.258, 14, r2=0.18)
    p.ring("iron", _point(depth=end), _point(depth=end + 0.032), 0.242, 0.088, 12)
    for a in (-0.66, end - 0.066):
        p.cyl("rustic_brass", _point(depth=a - 0.024), _point(depth=a + 0.024), 0.312, 16)
    p.beam(CAST, _point(depth=-0.701, rise=0.288), _point(depth=end, rise=0.288),
           0.186, 0.065, up=Z)
    for a in (-0.64, end - 0.054):
        for s in (-0.063, 0.063):
            p.cyl("steel", _point(s, a, 0.32), _point(s, a, 0.345), 0.022, 6)
    # Hardened guard following the lower rim, open where the driving teeth mesh.
    for d in (-0.102, 0.107):
        p.beam("iron", _point(-0.16, d, -0.475), _point(-0.30, d, -0.22), 0.064, 0.06, up=SHAFT)


def _cooler(m, tier):
    """Vented oil cooler above the left-hand end of the drive."""
    p = m.body
    x, y = (-0.889, 0.066) if tier < 3 else (-0.873, 0.112)
    radius = 0.174 if tier < 3 else 0.220
    p.box(CAST, (x, y, 0.876), (0.372, 0.447, 0.47), 0.048)
    _journal(p, "iron", x, y, 1.06, 1.235, radius, 16)
    _journal(p, "black", x, y, 1.229, 1.247, radius, 16)
    p.ring("steel", (x, y, 1.236), (x, y, 1.31), radius, radius - 0.032, 16)
    rotor = m.part("cooling_fan", (x, y, 1.28), Z, lambda t: (O, 2*tau*t))
    _journal(rotor, "rustic_chrome", x, y, 1.25, 1.31, 0.042, 8)
    blades = tier + 2
    for i in range(blades):
        angle = i * tau / blades
        r = (radius - 0.021) / 2
        rotor.box("steel", (x + r * cos(angle), y + r * sin(angle), 1.28),
                  (radius - 0.067, 0.045, 0.015), rot=(0.41, 0, angle))
    p.pipe("rustic_copper", [(x, y, 1.12), (-1.026, -0.16, 1.12), (-1.053, -0.30, 1.045),
                            (-1.053, -0.746, 1.045), (-1.053, -0.81, 0.958),
                            (-1.053, -0.81, 0.82)], 0.036, 8)
    for yy in (-0.391, -0.70):
        p.cyl("steel", (-1.053, yy, 1.045), (-1.053, yy + 0.054, 1.045), 0.053, 8)
    # The outlet stays referenced to the pump even on the larger tier 3 cooler.
    p.cyl("ochre", (-1.054, 0.371, 1.063), (-0.49, 0.371, 1.063), 0.101, 10)
    p.cyl("brass", (-0.752, 0.371, 1.063), (-0.70, 0.371, 1.063), 0.135, 10)


def _rock_angle(t):
    return 0.38 - 0.32 * cos(tau * _cycle(t) + 1.20)


def _feed_pump(m, z):
    """Rockshaft pin slides across the fork as it lifts the pump plunger."""
    x, y = -0.385, 0.399
    px, py = -0.827, 0.525
    pivot = (x, y, z)
    p = m.body
    p.cyl(CASE, (x, y + 0.23, z), (x, y + 0.041, z), 0.090, 10)
    arm = m.part("feed_rocker", pivot, (0, 1, 0), lambda t: (O, _rock_angle(t)))
    for h in (-0.039, 0.039):
        arm.beam("steel", (x, y, z+h), (x-ROCKER, y, z+h), 0.055, 0.035)
    for xx in (x, x-ROCKER):
        arm.cyl(CASE, (xx, y-0.04, z), (xx, y+0.04, z), 0.078, 10)
        end = y + 0.075 if xx == x else py + 0.05
        arm.cyl("steel", (xx, y-0.055, z), (xx, end, z), 0.032, 8)
    piston = m.part("feed_plunger", (px, py, z), Z,
                    lambda t: ((0, 0, ROCKER*sin(_rock_angle(t))), 0))
    for h in (-0.055, 0.055):
        piston.box("rustic_brass", (px, py, z+h), (0.246, 0.083, 0.045))
    for side in (-1, 1):
        piston.box("iron", (px+side*0.108, py, z), (0.030, 0.083, 0.083))
    _journal(piston, "steel", px, py, z-0.53, z-0.07, 0.042, 8)
    p.ring(CASE, (px, py, 0.54), (px, py, z-0.105), 0.133, 0.052, 10)
    p.ring("rustic_brass", (px, py, z-0.12), (px, py, z-0.075), 0.14, 0.052, 10)


def _rear_motor(m, tier, paint):
    """Cast drive and curved feed lines across the rear of the frame."""
    p = m.body
    x, y = -0.171, 0.711
    z = 1.022 if tier < 3 else 1.103
    p.box("iron", (x, y, 0.739), (0.72, 0.693, 0.347), 0.041)
    _sleeve(p, CAST, (x, 0.368, z), (x, 1.036, z), 0.342, 16)
    for start in (0.393, 0.912):
        p.cyl(CASE, (x, start, z), (x, start + 0.066, z), 0.367, 16)
    p.cyl("iron", (x, 0.383, z), (x, 0.263, z), 0.328, 16, r2=0.192)
    p.cyl("steel", (x, 0.276, z), (x, 0.209, z), 0.135, 12)
    p.cyl("iron", (x, 0.208, z), (x, 0.192, z), 0.072, 8)
    p.cyl("iron", (x, 1.032, z), (x, 1.068, z), 0.271, 12, r2=0.235)
    p.cyl("grille", (x, 1.065, z), (x, 1.077, z), 0.196, 12)
    p.box("rustic_brass", (x, y, z + 0.327), (0.37, 0.514, 0.081), 0.033)
    for dx in (-0.108, 0.108):
        for dy in (-0.186, 0.186):
            _journal(p, "steel", x + dx, y + dy, z + 0.363, z + 0.394, 0.035, 6)
    # Its bearing ends under the motor's caps: the machine is no taller for the pump.
    _feed_pump(m, z + 0.351)
    # The right yoke is the stationary brace for the chain housing.
    # (Its end hub no higher than the motor's caps.)
    base = (0.89, 0.755, 1.46 if tier == 3 else 1.339)
    end = (x + 0.282, 0.675, z + 0.266)
    p.box("iron", (base[0], base[1], 0.862), (0.276, 0.303, 0.51), 0.04)
    p.beam(paint, (base[0], base[1], 1.056), base, 0.218, 0.227)
    for c in (base, end):
        _sleeve(p, CASE, add(c, (0, -0.128, 0)), add(c, (0, 0.127, 0)), 0.121)
        p.cyl("steel", add(c, (0, -0.169, 0)), add(c, (0, 0.161, 0)), 0.064, 8)
    for dh in (-0.049, 0.049):
        off = (0, -0.126, dh)
        p.beam("rustic_chrome", add(base, off), add(end, off), 0.053, 0.043)
    p.beam(CASE, (-0.979, 0.81, 0.837), (-0.827, 0.525, 0.837), 0.095)
    for i in range(tier - 1):
        y0 = 0.902 + i * 0.113
        z0 = 1.046 + i * 0.113
        p.pipe("rustic_copper", [(-0.979, 0.81, 0.837), (-0.979, y0, z0), (-0.89, y0, z0 + 0.10),
                                  (0.867, y0, z0 + 0.10), (0.957, y0, z0), (0.957, 0.826, 0.832)], 0.038, 8)
    if tier == 1:
        return
    # Oil-feed line with a tensioned articulated cover spanning two service hubs.
    a, b = (-0.181, 0.159, 1.034), (0.878, 0.526, 1.203)
    if tier == 3:
        a, b = (-0.181, 0.159, 1.144), (0.878, 0.526, 1.365)
    for c in (a, b):
        p.cyl("iron", c, add(c, (0, 0.143, 0)), 0.136, 12)
        p.cyl("steel", c, add(c, (0, -0.023, 0)), 0.069, 8)
        p.cyl("black", c, add(c, (0, -0.032, 0)), 0.034, 6)
    a, b = add(a, (0, 0.045, 0.122)), add(b, (0, 0.045, 0.122))
    p.beam("black", a, b, 0.099, 0.076)
    line = sub(b, a)
    for dh in (-0.041, 0.041):
        off = (0, -0.055, dh)
        p.beam("steel", add(a, off), add(b, off), 0.025, 0.022)
    for i in range(11):
        p.beam("rustic_brass" if tier == 3 else CAST, add(a, mul(line, i / 11)),
               add(a, mul(line, (i + 0.48) / 11)), 0.118, 0.088)


def _services(p, tier, paint):
    """Right-hand regulator, oil reservoir, flexible lines and status lamp."""
    p.box("iron", (0.884, -0.54, 0.679), (0.332, 0.935, 0.627), 0.03)
    p.box(CAST, (0.874, -0.562, 1.005), (0.358, 0.889, 0.155), 0.045)
    p.box("black", (0.87, -0.802, 1.087), (0.236, 0.254, 0.027))
    for i in range(5):
        p.box("steel", (0.877, -0.901 + i * 0.049, 1.107), (0.219, 0.021, 0.026))
    top = {1: 1.152, 2: 1.284, 3: 1.495}[tier]
    _journal(p, "iron", 0.88, -0.412, 1.056, 1.135, 0.153, 12)
    _journal(p, "steel", 0.88, -0.412, 1.135, top, 0.095, 8)
    _journal(p, paint, 0.88, -0.412, top - 0.041, top + 0.059, 0.112, 10)
    _journal(p, "rustic_brass", 0.88, -0.412, top + 0.059, top + 0.083, 0.086, 10)
    _journal(p, "lime", 0.88, -0.412, top + 0.083, top + 0.105, 0.042, 10)
    for i in range(tier - 1):
        xx = 0.984 + i * 0.093
        p.pipe("yellow" if i else "black", [(0.884, -0.413, 1.152), (xx, -0.279, 1.206),
                                            (xx, -0.113, 1.16), (xx, 0.197, 1.12),
                                            (0.908, 0.333, 1.252)], 0.026, 6)
    _sleeve(p, CAST, (0.227, -1.026, 0.813), (0.83, -1.026, 0.813), 0.116)
    for x in (0.276, 0.694):
        p.cyl("iron", (x, -1.026, 0.813), (x + 0.057, -1.026, 0.813), 0.135, 10)
    # Finned return cooler running parallel to the front edge of the frame.
    _sleeve(p, CASE, (0.041, -0.798, 0.63), (0.774, -0.798, 0.63), 0.166)
    for i in range(8):
        x = 0.196 + 0.064 * i
        p.cyl("rustic_brass" if tier == 2 else "rustic_steel", (x, -0.798, 0.63),
              (x + 0.032, -0.798, 0.63), 0.192, 8)
    p.pipe("rustic_copper", [(0.295, -1.026, 0.814), (0.144, -1.026, 0.814),
                              (0.081, -0.973, 0.786), (0.081, -0.798, 0.73)], 0.048, 8)
    # Small junction and wiring in the recess under the rear harness.
    p.box(CASE, (0.436, 0.604, 0.819), (0.414, 0.535, 0.409))
    p.box("grille", (0.435, 0.642, 1.031), (0.313, 0.323, 0.031))
    p.pipe("rustic_copper", [(0.462, 0.463, 0.991), (0.462, 0.463, 1.093),
                              (0.362, 0.562, 1.172), (0.217, 0.791, 1.172),
                              (0.063, 0.791, 1.172)], 0.034, 6)


def _build(tier):
    m = Model(f"assembling-machine-{tier}", seconds=DURATION)
    paint = PAINT[tier]
    _shell(m.body, paint)
    if tier == 3:
        # Raised green inspection cover over the return cooler and rear corner gusset.
        lip = [(-0.48, 0.91), (-0.24, 0.97), (-0.11, 1.055), (0.03, 1.055),
               (0.16, 0.97), (0.48, 0.91)]
        for (x0, h0), (x1, h1) in zip(lip, lip[1:]):
            m.body.beam(paint, (x0, -1.16, h0), (x1, -1.16, h1), 0.123, 0.115)
        m.body.beam(CAST, (-1.16, 0.66, 1.18), (-0.93, 1.04, 1.51), 0.09)
        m.body.beam(CASE, (-0.93, 1.04, 1.51), (-0.93, 1.11, 1.19), 0.11)
    fit_mechanism(m, tier, paint)
    return m


def fit_mechanism(m, tier, paint):
    """Shared reduction, press, pump and maintenance fittings for the three frames."""
    _gear_train(m, tier)
    _press_head(m, tier, paint)
    _barrel(m.body, tier)
    _cooler(m, tier)
    _rear_motor(m, tier, paint)
    _services(m.body, tier, paint)
    # The small movers share one draw; tier one, placed in the greatest numbers, has its pinion with them.
    m.link("small_drives", "cooling_fan", "feed_rocker", "feed_plunger", *(["pinion_12"] if tier == 1 else []))


def build_am2():
    return _build(2)


def build_am3():
    return _build(3)


def validate():
    """Test the same local bases, gear pairs and linkage used to author all three clips."""
    result = verify_crank_slider(1, CRANK, ROD, samples=720)
    for station, angle, label in ((0, PRIMARY_ANGLE, "primary"), (REAR, AUX_ANGLE, "auxiliary")):
        centre = _point(CENTRES * cos(angle), station, CENTRES * sin(angle))
        span = dist(_point(depth=station), centre)
        result[label] = check_gear_mesh(WHEEL, PINION, MODULE, span, 1, -WHEEL / PINION,
                                        phase1=-angle, phase2=pi / PINION)
    error = 0.0
    for i in range(721):
        t = i / 720
        offset, phi = _rod_pose(t)
        pin = add(_point(CRANK, GUIDE), offset)
        wrist = add(pin, add(mul(RUN, ROD * cos(phi)), mul(Z, ROD * sin(phi))))
        error = max(error, dist(wrist, add(_point(ROD + CRANK, GUIDE), _ram_pose(t)[0])))
        assert abs(-0.385 - ROCKER*cos(_rock_angle(t)) + 0.827) + 0.032 < 0.093
        assert ROCKER*sin(_rock_angle(t)) < 0.53 - 0.12
        travel = _ram_pose(t)[0][0] / RUN[0]
        assert -2*CRANK - 1e-9 <= travel <= 1e-9
        assert ROD + CRANK + travel + 0.565 > 1.295
    assert _cycle(0.03) == 0 and _cycle(0.97) == 1
    assert error < 1e-8, error
    result["wrist_error"] = error
    return result
