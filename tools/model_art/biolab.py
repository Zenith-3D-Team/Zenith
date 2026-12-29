"""Foundry biolab. Z up, front at -Y. All motion shares the research clock."""
from math import cos, pi, sin, tau

from forge import Model, O, Y, Z, add, basis, cross, dot, geodesic_cap, mul, rotate, sub, unit

C = (-0.125, -0.055, 1.335)
R = 1.764
FRAME = "rustic_chrome"
CAST = "bio_pewter"
STEEL = "rustic_steel"
RUST = "rustic_copper"
SKIN = "biolab_flesh"
ROOT = "biolab_flesh_dark"
AIR = "biolab_bellows"
INTAKE = unit((0.33, 0.255, 0.91))
START = (0.698, 0.563, 3.206)
PUMP = unit((.79, .55, -.125))
STROKE = 0.20
STEP = 0.228


def _ease(t, a, b):
    u = min(1.,max(0.,(t-a)/(b-a)))
    return u*u*(3-2*u)


def _pressure(t):
    # Thirty-two sprite frames. The pleats remain compressed while the
    # centrifuge is turning, then expand to draw the next sample.
    return _ease(t,.015,.28)-_ease(t,.56,.81)


def _spin(t):
    return tau*_ease(t,.16,.84)


def _probe(t):
    return .29*(1-_ease(t,.01,.14)+_ease(t,.86,.99))


def along(start, direction, distance):
    return add(start, mul(direction, distance))


def drum(p, mat, c, axis, start, end, r, sides=10, tip=None):
    p.cyl(mat, along(c, axis, start), along(c, axis, end), r, sides, tip)


def cushion(p, corners, index):
    """Pressure raises the tissue at each cell centre. Edges stay under the rails."""
    a, b, c = corners
    count = 5
    points = {}
    normals = {}
    tex = {}
    faces = []
    for i in range(count+1):
        for j in range(count+1-i):
            u, v = i/count, j/count
            k = i, j
            d = add(a, add(mul(sub(b, a), u), mul(sub(c, a), v)))
            pressure = max(0., 27*u*v*(1-u-v))
            # Each cell has a different crescent fold, swelling through the
            # same steel frame without moving any of the shared edge points.
            crease = cos(12*u + 2.14*sin(index+4*v) + .87*index)
            folds = .045*sin(11*v-index) - .135*max(0., crease)**2
            raise_by = pressure**.60 * (.224 + .047*sin(2*index) + folds)
            points[k] = add(C, mul(d, R - 0.052 + raise_by))
            normals[k] = O
            tex[k] = (.08 + .73*u + .32*v, .036+.75*v)
    for i in range(count):
        for j in range(count-i):
            faces.append(((i, j), (i+1, j), (i, j+1)))
            if i+j < count-1:
                faces.append(((i+1, j), (i+1, j+1), (i, j+1)))
    for f in faces:
        x, y, z = [points[k] for k in f]
        n = cross(sub(y, x), sub(z, x))
        for k in f:
            normals[k] = add(normals[k], n)
    # Scattered darker tissue between the larger, brighter culture sacs.
    mat = ROOT if index in (5, 10, 17, 20, 25, 30, 37) else SKIN
    for f in faces:
        p.face(mat, [points[k] for k in f], [tex[k] for k in f], [unit(normals[k]) for k in f])


def dome_cap(p, seat, axis, r):
    u, v = basis(axis)
    rim = [add(mul(u, cos(i*tau/10)), mul(v, sin(i*tau/10))) for i in range(10)]
    for i, t in enumerate(rim):
        q = rim[i-1]
        n = [q, t, unit(add(t, axis)), unit(add(q, axis))]
        points = [along(seat, d, r) for d in n]
        p.face("biolab_bulb", points, normals=n)
        p.face("biolab_bulb", [points[3], points[2], along(seat, axis, r)],
               normals=[n[3], n[2], axis])


def dome(model):
    p = model.body
    glow = model.part("anim_glow_biolab")
    rails = set()
    joints = set()
    sacs = {3: .30, 4: .219, 9: .278, 13: .212, 19: .236, 22: .29,
            24: .263, 28: .25, 35: .288, 38: .182}
    for i, tri in enumerate(geodesic_cap(-pi/2)):
        a, b, c = tri
        assert dot(cross(sub(b, a), sub(c, a)), a) > 0
        cushion(p, tri, i)
        joints.update(tri)
        rails.update(tuple(sorted(edge)) for edge in ((a, b), (b, c), (a, c)))
        if i in sacs:
            direction = unit(add(add(a, b), c))
            seat = along(C, direction, R-.092)
            dome_cap(glow, seat, direction, sacs[i])
    for a, b in sorted(rails):
        # Wide load-bearing strips with a raised central wear rib.
        x, y = along(C, a, R), along(C, b, R)
        p.beam(STEEL, x, y, 0.116, 0.071, add(a, b))
        u = mul(unit(add(a, b)), 0.039)
        w = mul(unit(cross(u, sub(y, x))), 0.021)
        x, y = add(x, u), add(y, u)
        p.face(FRAME, [sub(x, w), sub(y, w), add(y, w), add(x, w)])
    for a in sorted(joints):
        if a[2] < 0.01:
            drum(p, CAST, C, a, R-0.12, R+0.076, 0.188, 5, 0.15)
        else:
            drum(p, CAST, C, a, R-0.075, R+0.074, 0.137, 8)
            drum(p, FRAME, C, a, R+0.074, R+0.102, 0.091, 8)
    assert len(rails) == 65 and len(joints) == 26
    drum(p, ROOT, C, Z, -.988, .004, 1.61, 20, R-.034)
    drum(p, CAST, C, Z, -.14, -.072, 1.779, 20)
    # The inlet is sunk into the sloping dome beside the apex. Mount the
    # bellows directly on its hub instead of floating on an arched elbow.
    drum(p, CAST, C, INTAKE, R-.205, R+.095, .48, 16, .566)
    drum(p, "black", C, INTAKE, R+.094, R+.127, .515, 16)
    p.ring(FRAME, along(C, INTAKE, R+.113), along(C, INTAKE, R+.187), .585, .462, 16)
    u, v = basis(INTAKE)
    hub = along(C, INTAKE, R+.156)
    for i in range(8):
        n = add(mul(u, cos(i*tau/8)), mul(v, sin(i*tau/8)))
        p.beam(STEEL, along(hub, n, .151), along(hub, n, .479), .058, .065, INTAKE)
    p.cyl(STEEL, along(C, INTAKE, R+.121), START, .199, 12, .229)


def pump(model):
    """A corrugated sleeve contracts over a rigid core, with a rod in a fixed guide."""
    p = model.body
    end = 5*STEP
    drum(p, STEEL, START, PUMP, -.114, .04, .242, 12, .469)
    drum(p, FRAME, START, PUMP, .04, .088, .486, 12)
    drum(p, AIR, START, PUMP, .087, end-STROKE, .365, 14)
    for i in range(1, 6):
        name = "Bellows" if i == 5 else "Pleat%d" % i
        travel = mul(PUMP, -STROKE*i/5)
        row = model.part(name, pivot=along(START, PUMP, i*STEP),
                         motion=lambda t, d=travel: (mul(d, _pressure(t)), 0.))
        # Two tapered sidewalls close around the central barrel.
        middle = i*STEP
        row.cyl(AIR, along(START, PUMP, middle-0.09), along(START, PUMP, middle),
                .352, 14, .486, caps=False)
        row.cyl(AIR, along(START, PUMP, middle), along(START, PUMP, middle+0.09),
                .486, 14, .352, caps=False)
    row.cyl(AIR, along(START, PUMP, end-0.224), along(START, PUMP, end+0.06),
            .359, 14, caps=False)
    drum(row, CAST, START, PUMP, end+.06, end+.15, .467, 12, .395)
    drum(row, FRAME, START, PUMP, end+0.15, end+0.78, 0.088, 10)
    guide = along(START, PUMP, end+0.44)
    p.ring(CAST, along(guide, PUMP, -0.12), along(guide, PUMP, 0.09), 0.18, 0.110, 12)
    p.ring(FRAME, along(guide, PUMP, -0.16), along(guide, PUMP, -0.12), 0.19, 0.110, 12)
    # Sliding actuator clears the fixed crosshead and carries a square pull.
    u, v = basis(PUMP)
    h = along(START, PUMP, end+.772)
    pulls = [along(h, u, s*.211) for s in (-1, 1)]
    p0, p1 = [along(q, PUMP, .242) for q in pulls]
    corners = [*pulls, p1, p0, pulls[0]]
    for a, b in zip(corners, corners[1:]):
        row.beam(FRAME, a, b, .056, .074, v)
    # Slotted steel guide rails flank the polished piston, with end stops
    # bolted to the fixed compressor casting.
    for side in (-1,1):
        rail = along(guide,u,side*.293)
        p.beam(STEEL,along(rail,PUMP,-.348),along(rail,PUMP,.341),.059,.074,v)
        p.beam(CAST,rail,along(guide,u,side*.135),.059,.112,v)
        drum(p,FRAME,rail,PUMP,.32,.36,.057,6)
    # The stepped compressor housing fills the space beneath the guide.
    p.box(CAST,(1.773,1.379,2.055),(1.156,.988,.81),.076)
    p.box("black",(2.349,1.378,2.052),(.032,.777,.488))
    for j in range(6):
        p.box(STEEL,(2.374,1.066+j*.121,2.055),(.035,.045,.445),rot=(.23,0,0))
    p.pipe(RUST,[(1.36,1.741,2.27),(1.38,1.923,2.501),
                 (2.215,1.923,2.501),(2.315,1.827,2.171)],.052,7)
    # Two steel props anchored to the rear compressor body.
    for sign in (-1, 1):
        base = (guide[0]+0.32*sign, guide[1]-0.24*sign, 1.49)
        p.beam(CAST, base, add(guide, (0, 0, -0.145)), 0.15, 0.15)
        p.beam(STEEL, (base[0]-0.50, base[1]-0.1, 1.5), add(guide, (sign*0.072, -sign*0.054, -0.46)), 0.076)


def sampler(model):
    p = model.body
    # Keep the forward sample clear of the inflated cell at full downstroke.
    post = (-1.49, 1.384, 0)
    drum(p, CAST, post, Z, 1.26, 2.24, .484, 12)
    drum(p, "black", post, Z, 2.24, 2.89, .279, 12)
    for h in (1.61, 2.054, 2.39, 2.832):
        drum(p, STEEL, post, Z, h, h+.068, .51 if h < 2.2 else .305, 12)
    drum(p, FRAME, post, Z, 2.88, 2.96, .256, 12, .198)
    drum(p, CAST, post, Z, 2.96, 3.01, .122, 8)
    # Five raked sample tubes share a rigid carrier. The spindle parks one
    # tube over the retractable sampler between centrifuging runs.
    hub = along(post,Z,2.694)
    rack = model.part("SampleCarousel",pivot=hub,axis=Z,motion=lambda t:(O,_spin(t)))
    drum(rack,STEEL,hub,Z,-.079,.081,.339,14)
    drum(rack,FRAME,hub,Z,.08,.121,.25,12)
    for i in range(5):
        a = tau*i/5 - .7*pi
        radial = (cos(a),sin(a),0)
        axis = unit(add(mul(radial,.85),mul(Z,-.53)))
        joint = along(hub,radial,.276)
        tangent = cross(Z,radial)
        drum(rack,CAST,joint,tangent,-.137,.137,.093,8)
        drum(rack,STEEL,joint,axis,.01,.164,.104,9)
        drum(rack,FRAME,joint,axis,.109,.185,.138,10)
        drum(rack,"biolab_vial",joint,axis,.18,.453,.118,10,.113)
        drum(rack,CAST,joint,axis,.441,.478,.119,10,.099)
        drum(rack,"biolab_vial",joint,axis,.478,.50,.081,9,.062)
        if not i:
            sample = along(joint,axis,.5)
    # Guide and plunger are collinear under the parked vial. Withdraw
    # the plunger below the swept circle before the carrier can move.
    x,y,z = sample
    foot = (x,y,0)
    drum(p,CAST,foot,Z,1.028,1.941,.107,10)
    drum(p,FRAME,foot,Z,1.885,2.035,.137,10)
    p.pipe(RUST,[(x,y,1.656),(-2.214,y,1.656),(-2.215,.733,1.61),
                 (-2.215,.68,1.05)],.044,6)
    q = model.part("SampleProbe",pivot=foot,motion=lambda t:(mul(Z,_probe(t)),0))
    drum(q,FRAME,foot,Z,1.56,z-.389,.055,8)
    drum(q,CAST,foot,Z,z-.397,z-.335,.081,8)
    drum(q,STEEL,foot,Z,z-.34,z-.288,.029,6)
    p.pipe(RUST, [(-1.56, 1.68, 1.822), (-1.85, 1.68, 1.822),
                  (-2.13, 1.52, 1.73), (-2.13, 1.52, 1.29)], 0.055, 6)


def cooler(model):
    p = model.body
    yaw = .382
    offset = (1.761, -1.731, 0.)
    rot = (0., 0., yaw)
    axis = rotate(Y, rot)

    def loc(x, y, z):
        return add(offset, rotate((x, y, z), rot))

    p.box(CAST, loc(0, 0, .71), (1.107, .84, 1.42), .079, rot)
    hub = loc(0, -.51, .80)
    drum(p, "black", hub, axis, .073, .13, .42, 14)
    p.ring(STEEL, along(hub, axis, -.041), along(hub, axis, .116), .421, .36, 16)
    fan = model.part("CoolerFan", pivot=hub, axis=axis, motion=lambda t: (O, 3*tau*t))
    drum(fan, CAST, hub, axis, -.038, .073, .112, 10)
    for i in range(7):
        a = i*tau/7
        d = rotate((sin(a), 0., cos(a)), rot)
        fan.beam(STEEL, along(hub, d, .078), along(hub, d, .329), .097, .032, axis)
    for x in (-.35, .35):
        for z in (0.397, 1.20):
            drum(p, FRAME, loc(x, -.414, z), axis, -.037, .01, .049, 6)
    for i in range(6):
        p.box("black", loc(-.283+i*.113, -.42, .23), (.068, .027, .163), rot=rot)
    p.box("iron", loc(0, 0, 1.426), (.821, .583, .162), .037, rot)
    for s in (-1, 1):
        p.box(STEEL, loc(s*.311, 0, 1.494), (.149, .48, .212), rot=rot)
    # Slant-mounted blue induction motor, axial cooling fins and vented end cap.
    source = (1.072, -1.035, 1.828)
    axis = unit((0.79, -0.75, -0.11))
    drum(p, "rustic_blue", source, axis, 0, 1.037, .374, 12)
    for s in (0.14, 0.846):
        drum(p, STEEL, source, axis, s, s+.085, .411, 12)
    u, v = basis(axis)
    for i in range(8):
        a = i*tau/8
        rib = along(source, add(mul(u, cos(a)), mul(v, sin(a))), .373)
        drum(p, FRAME, rib, axis, 0.121, 0.947, 0.037, 5)
    drum(p, STEEL, source, axis, .99, 1.096, .373, 12, .315)
    drum(p, CAST, source, axis, 1.096, 1.26, .315, 12, .255)
    drum(p, "black", source, axis, 1.26, 1.275, 0.187, 12)
    for i in range(-2, 3):
        z = along(along(source, axis, 1.289), u, i*0.062)
        p.beam(STEEL, along(z, v, -0.18), along(z, v, 0.18), 0.021)


def services(p):
    # Load-bearing sill, short cradle and rear service cabinets.
    p.box("black", (0, 0, .133), (4.05, 4.109, .266), .083)
    drum(p, CAST, C, Z, -1.315, -.921, 1.776, 20)
    for x, width, height in [(-1.263, 2.07, 1.34), (0.572, 1.492, 1.526), (1.9, 1.08, 1.781)]:
        p.box(CAST, (x, 1.743, height/2), (width, 1.249, height), .164)
        p.box("black", (x, 2.37, 0.81), (width-0.28, 0.028, 0.78))
        for k in range(4):
            p.box(STEEL, (x, 2.399, 0.57+k*0.16), (width-0.374, 0.05, 0.064))
    p.box(CAST, (1.99, 0.33, 0.93), (0.844, 1.873, 1.86), .153)
    for i in range(2):
        p.box("black", (2.405, -0.011+i*0.724, 0.96), (0.05, 0.62, 1.37))
        p.box(STEEL, (2.431, -0.011+i*0.724, 0.872), (0.033, 0.54, 1.069))
    for i in range(5):
        p.box("black", (2.01, -0.063+i*0.143, 1.861), (0.539, 0.078, 0.018))
    p.box("black", (2.013, -0.615, 1.09), (0.638, 0.039, 1.14))
    for i in range(4):
        p.box(STEEL, (2.013, -0.648, 1.08+0.145*i), (0.554, 0.078, 0.073))
    p.box(CAST, (-2.02, 0.289, 0.53), (0.74, 1.81, 1.06), .149)
    for i in range(6):
        p.box("black", (-2.03, 0.281+i*0.124, 1.061), (0.452, 0.073, 0.031))
    for i in range(1, 7):
        base = (-1.56+i*0.53, -1.737, 0.5)
        p.box(CAST, base, (0.487, 0.40, 0.798), 0.034)
        p.box("black", add(base, (0, -0.204, 0.074)), (0.33, 0.024, 0.489))
        p.box(STEEL, add(base, (0, -0.211, 0.074)), (0.231, 0.032, 0.39))
    p.box(CAST, (0.534, -2.087, 0.372), (0.701, 0.628, 0.727), 0.048)
    for i in range(5):
        p.box("black", (0.323+i*0.103, -2.123, 0.737), (0.061, 0.328, 0.014))
    for i in range(5):
        a = pi + i*0.688
        x, y = cos(a), sin(a)
        p.pipe(RUST if i%2 else "rubber", [
            along(C, (x, y, 0), 1.59), along(C, (x, y, -0.062), 1.861),
            along(C, (x, y, -0.218), 1.967), along(C, (x, y, -0.473), 2.046)], 0.053, 6)


def armouring(p):
    # Riveted sills leave a clear gap between access hatches.
    p.box("black", (-2.004, -0.14, 0.079), (0.831, 2.71, 0.158))
    p.box(STEEL, (-2.023, -0.115, 0.164), (0.813, 2.643, 0.086))
    p.box("black", (-2.297, 1.69, 0.079), (0.21, 1.31, 0.158))
    for y, height in ((-0.178, 1.04), (0.672, 1.04), (1.755, 1.32)):
        x = -2.39 if y < 1 else -2.298
        p.box("black", (x, y, height*0.55), (0.057, 0.781, height*0.749))
        p.box("iron", (x-0.027, y, height*0.55), (0.041, 0.684, height*0.671))
        for k in (-1, 1):
            p.box(STEEL, (x-0.052, y+k*0.284, height*0.55), (0.051, 0.059, height*0.694))
            drum(p, FRAME, (x-0.058, y+k*0.284, height*0.8), (-1, 0, 0), 0, 0.045, 0.041, 6)
        for k in range(3):
            p.box("black", (x-0.05, y, height*0.45+0.108*k), (0.027, 0.378, 0.046))
    for x in (-1.956, 0.558, 1.998):
        height = 1.348 if x < 0 else 1.535 if x < 1 else 1.79
        drum(p, "black", (x, 1.885, height-0.031), Z, 0, 0.048, 0.268, 10)
        drum(p, STEEL, (x, 1.885, height), Z, 0, 0.061, 0.232, 10)
        p.box(CAST, (x, 1.885, height+0.078), (0.247, 0.082, 0.062))
    p.box("black", (0.534, -2.409, 0.408), (0.554, 0.026, 0.412))
    p.box("iron", (0.534, -2.43, 0.408), (0.482, 0.038, 0.329))
    for x in (0.37, 0.698):
        drum(p, FRAME, (x, -2.45, 0.468), Y, -0.031, 0.01, 0.038, 6)


def tendril(p, mat, path, width):
    """Tapered, curved bundle with a broad root inside the cell wall."""
    ring = []
    for i, pos in enumerate(path):
        axis = unit(sub(path[min(i+1, len(path)-1)], path[max(0, i-1)]))
        if i == 0:
            u, v = basis(axis)
        else:
            v = unit(cross(axis, u))
            u = cross(v, axis)
        k = i/(len(path)-1)
        radius = width*(1.09 - .52*k + .104*sin(i*4.5))
        row = []
        for j in range(9):
            a = tau*j/8
            normal = add(mul(u, cos(a)), mul(v, sin(a)))
            r = radius*(1+.146*sin(3*a+i*.92))
            row.append((along(pos, normal, r), (j/8, k), normal))
        if ring:
            for j in range(8):
                p.face(mat, *zip(ring[j], ring[j+1], row[j+1], row[j]))
        ring = row


def culture(p):
    # Vertical flasks, each with two clamps, a neck and a return line.
    for i, (x, y, h) in enumerate([(-0.817, -2.096, 1.42), (-2.136, -0.991, 1.016), (1.103, -2.203, 0.81)]):
        foot = (x, y, 0.004)
        r = 0.243 if i < 2 else 0.161
        drum(p, "verdigris" if i < 2 else "rustic_blue", foot, Z, 0, h, r, 10)
        for s in (0.115, h-0.193):
            drum(p, CAST, foot, Z, s, s+0.087, r+0.027, 10)
        drum(p, STEEL, foot, Z, h, h+0.112, r, 10, r*0.59)
        drum(p, RUST, foot, Z, h+0.112, h+0.182, r*0.48, 8)
        if i < 2:
            p.pipe("rubber", [(x, y, h+.16), (x, y, h+.478),
                              (x*.974, y*.974, h+.621), (x*.906, y*.906, h+.706),
                              (x*.804, y*.804, h+.724), (x*.631, y*.631, h+.548)], .095, 8)
            drum(p, CAST, foot, Z, h+.136, h+.233, .152, 10)
            drum(p, STEEL, foot, Z, h+.214, h+.264, .133, 10)
    slant = (-1.18, -1.217, 0.667)
    d = unit((-0.627, -0.937, -0.248))
    drum(p, "verdigris", slant, d, 0, 1.054, 0.322, 12)
    for s in (0.23, 0.938):
        drum(p, CAST, slant, d, s, s+0.078, 0.341, 12)
    drum(p, STEEL, slant, d, 1.054, 1.185, 0.321, 12, 0.222)
    drum(p, RUST, slant, d, 1.185, 1.204, 0.086, 8)
    # Tissue drapes off the dome, folds around the service hardware and plunges
    # back into the plinth. Each route clears a different set of moving parts.
    tendril(p, SKIN, [(-1.265, -1.09, 1.49), (-1.389, -1.421, 1.233),
                      (-1.582, -1.629, 1.081), (-1.737, -1.755, .855),
                      (-1.935, -1.859, .684), (-2.009, -1.843, .412),
                      (-1.916, -1.823, .125)], .244)
    tendril(p, ROOT, [(1.145, -1.042, 1.36), (1.161, -1.425, 1.28),
                      (1.015, -1.659, 1.117), (1.068, -1.849, .852),
                      (1.252, -1.952, .588), (1.393, -1.845, .539)], .245)
    tendril(p, SKIN, [(-1.598, -.617, 1.52), (-1.841, -.827, 1.5),
                      (-2.084, -.844, 1.339), (-2.21, -.691, 1.197),
                      (-2.227, -.498, 1.147), (-2.169, -.227, .956)], .225)
    tendril(p, ROOT, [(1.392, -.361, 1.37), (1.649, -.706, 1.561),
                      (1.92, -.819, 1.469), (2.103, -.863, 1.286),
                      (2.244, -1.06, 1.054), (2.261, -1.401, .76),
                      (2.079, -1.665, .674)], .24)
    tendril(p, ROOT, [(-.49, 1.421, 1.78), (-.599, 1.677, 1.754),
                      (-.453, 1.896, 1.591), (-.247, 2.061, 1.574),
                      (.056, 2.102, 1.651), (.338, 2.007, 1.483)], .209)
    tendril(p, SKIN, [(1.228, .813, 1.68), (1.506, .929, 1.858),
                      (1.631, 1.166, 1.891), (1.495, 1.395, 1.759),
                      (1.292, 1.47, 1.492)], .213)
    # Braided trunk lines loop out to the side pumps and down to the front.
    p.pipe("rubber", [(-1.581, .072, 1.563), (-1.921, .068, 1.571),
                      (-2.205, .123, 1.404), (-2.31, .38, 1.398),
                      (-2.289, .831, 1.537), (-2.119, 1.235, 1.254)], .118, 8)
    p.pipe("rubber", [(1.634, -.277, 1.585), (1.968, -.561, 1.638),
                      (2.235, -.683, 1.565), (2.312, -.842, 1.289),
                      (2.329, -.994, .629), (2.187, -1.157, .347),
                      (1.91, -1.517, .347)], .127, 8)
    for i, x in enumerate((-.293, -.062, .241, .425)):
        y = -1.918 - .026*i
        p.pipe(RUST if i%2 else "rubber",
               [(x, -1.454, 1.292), (x, y+.184, 1.079),
                (x+.054, y, .88), (x+.02, y, .598),
                (x-.132, y, .461), (x-.198, y, .259),
                (x-.198, -1.83, .153)], .044, 6)


def build_biolab():
    model = Model("biolab", seconds=2.667, bake_ao=True)
    dome(model)
    pump(model)
    sampler(model)
    cooler(model)
    services(model.body)
    armouring(model.body)
    culture(model.body)
    return model


def validate():
    gap = STEP - STROKE/5 - 0.18
    guide_gap = 0.44 - 0.16 - 0.15
    engagement = 0.78 - STROKE - 0.44 - 0.09
    assert min(gap, guide_gap, engagement) > 0
    for i in range(161):
        t = i/160
        if 0 < _spin(t) < tau:
            assert _probe(t) == 0
        assert 0 <= _pressure(t) <= 1
    return dict(pleat_gap=gap, guide_gap=guide_gap, guide_engagement=engagement)
