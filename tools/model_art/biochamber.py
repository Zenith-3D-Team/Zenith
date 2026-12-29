"""A pressure vessel, open fermenter and circulating pump on a 3 x 3 skid.

Build in Z up with the gauges facing south (-Y). All fluid sockets terminate
at the tile boundary. Keep the glass opaque for instanced, depth-tested draws.
"""
from math import cos, pi, sin, tau

from fittings import coupling, section
from forge import Model, O, X, Y, Z, add, basis, cross, mul, sub, unit


CAST = "bio_pewter"
STEEL = "rustic_steel"
BODY = "bio_armor"
BROTH = "bio_vat"
LIGHT = "bio_pulp_glow"
VAT = (-.49, -.132, 0.)
POOL = (.706, .516, 0.)
PORTS = tuple((x, side) for side in (1, -1) for x in (-1., 1.))
FAN_AXIS = unit((.54, -.50, .70))
FAN = (.639, -.416, 1.167)


def at(pos, axis, distance):
    return add(pos, mul(axis, distance))


def band(p, mat, pos, axis, lo, hi, radius, n=10, end=None, closed=True):
    p.cyl(mat, at(pos, axis, lo), at(pos, axis, hi), radius, n, end, caps=closed)


def cast_pipe(p, points, radius, joints=(), n=7):
    """Swept tube with shared bend normals and a raised weathered socket."""
    directions = [unit(sub(b, a)) for a, b in zip(points, points[1:])]
    u, v = basis(directions[0])
    for i, pos in enumerate(points):
        direction = unit(add(directions[max(i-1, 0)], directions[min(i, len(directions)-1)]))
        v = unit(cross(direction, u))
        u = cross(v, direction)
        normals = [add(mul(u, cos(j*tau/n)), mul(v, sin(j*tau/n))) for j in range(n)]
        ring = [at(pos, w, radius) for w in normals]
        if i:
            for j in range(n):
                p.face(CAST, [last[j-1], last[j], ring[j], ring[j-1]],
                       [(0, 0), (1, 0), (1, 1), (0, 1)],
                       [prev[j-1], prev[j], normals[j], normals[j-1]])
        last, prev = ring, normals
    for i in joints:
        direction = unit(sub(points[i+1], points[i-1]))
        band(p, "rustic_copper", points[i], direction, -.035, .035, radius*1.24, 7)


def foundation(p, profile):
    height, outer, inner, _, _ = section(profile, False)
    p.box("black", (0., 0., .072), (2.43, 2.37, .144), .06)
    for x, sign in PORTS:
        coupling(p, (x, sign*1.5), (0, sign), profile)
        # Start inside the lip, preserving the profile's bore and cap recess.
        p.cyl("iron", (x, sign*1.335, height), (x, sign*.75, .425), .78*inner, 10, .77*outer, caps=False)
        p.box(CAST, (x, sign*1.19, .14), (.32, .44, .28))
    band(p, "patina", VAT, Z, .077, .387, .924, 16, .894)
    band(p, CAST, VAT, Z, .382, .492, .937, 18, .844)
    band(p, BODY, VAT, Z, .485, .915, .814, 16, .703, closed=False)
    band(p, "rubber", VAT, Z, .878, .971, .727, 16, .692)
    # Curved saddle plates wrap around the lower rim between the feeds.
    for phase in (-2.665, -1.44, 2.98):
        d = (cos(phase), sin(phase), 0.)
        pos = add(at(VAT, d, .854), (0., 0., .403))
        p.box(BODY, pos, (.198, .324, .784), .058, (0., -.105, phase))
        for h in (-.214, .214):
            band(p, STEEL, at(pos, Z, h), d, .07-h*.10, .124-h*.10, .033, 4)


def meniscus(angle):
    return .033*sin(3*angle+.7) + .018*sin(6*angle)


def froth(model):
    """Shallow bubbles in loose clusters just under the liquid surface.

    Two banks of gas rise from the pump strokes. Move the return stroke
    behind the opaque wall so bubbles break at the meniscus, never sink.
    """
    glow = model.part("anim_glow_biochamber")
    streams = {}
    for name,angle,lag in (("West", -2.52, 0.), ("East", -1.12, .5)):
        def rise(t, a=angle, delay=lag):
            phase = tau*(t-delay)
            height = .29*(1-cos(phase))
            # The radius increases toward the shoulder. Return inside
            # the shell after the last bubble meets the surface.
            dr = .033*height + .041*sin(phase) - .037
            return (dr*cos(a),dr*sin(a),height),0.
        streams[angle] = model.part("CultureGas"+name, pivot=VAT, motion=rise)
    for i, phase in enumerate((-2.52, -1.12, .445, 2.231)):
        for j in range(9):
            seed = 19*i + 27*j
            a = phase + .24*sin(seed)
            z = 1.814 + meniscus(a) + .046*cos(seed*3.6) - .532*(j/8)**4
            size = .033 + .016*cos(seed*5.14)
            moving = phase in streams and j in (0,2,5,6,8)
            if moving:
                z = 1.218+.048*cos(seed*3.6)+.033*sin(seed)
            r = .685 - .053*max(0., 1.67-z)
            n = (cos(a), sin(a), 0.)
            u = (-n[1], n[0], 0.)
            center = add(VAT, (r*n[0], r*n[1], z))
            dirs = [add(mul(u, cos(k*tau/6)), mul(Z, sin(k*tau/6))) for k in range(6)]
            rim = [at(center, d, size) for d in dirs]
            top = at(center, n, size*.44)
            lit = j in (1, 4, 7)
            for k in range(6):
                (streams[phase] if moving else glow if lit else model.body).face(
                    LIGHT if lit else "bio_glass", [rim[k-1], rim[k], top],
                    normals=[unit(add(n, dirs[k-1])), unit(add(n, dirs[k])), n])


def vessel(model):
    """Continuous glass shoulder. UVs span the full vessel, avoiding a vertical
    seam per facet. Two rings suggest a meniscus below the curved shoulder.
    """
    p = model.body
    profile = ((.862, .637), (1.19, .659), (1.67, .685), (1.848, .687),
               (1.887, .679), (1.959, .686), (2.105, .651), (2.219, .556),
               (2.317, .389), (2.363, .189), (2.364, .092))
    # (26, not 24: with 24 the client's simplifier finds no lighter level for the whole machine.)
    steps = 26
    rings = []
    for j, (z, r) in enumerate(profile):
        z0, r0 = profile[max(0, j-1)]
        z1, r1 = profile[min(j+1, len(profile)-1)]
        ring = []
        for i in range(steps+1):
            a = tau*i/steps
            x, y = cos(a), sin(a)
            wave = meniscus(a) if j in (3, 4) else 0.
            pos = add(VAT, (r*x, r*y, z+wave))
            normal = unit((x*(z1-z0), y*(z1-z0), r0-r1))
            ring.append((pos, (i/steps, (z-.85)/1.52), normal))
        rings.append(ring)
    for j, (low, high) in enumerate(zip(rings, rings[1:])):
        mat = BROTH if j < 3 else "bio_glass"
        for i in range(steps):
            p.face(mat, *zip(low[i], low[i+1], high[i+1], high[i]))
    froth(model)
    band(p, CAST, VAT, Z, 2.336, 2.415, .219, 14, .182)
    band(p, "patina", VAT, Z, 2.412, 2.525, .15, 12)
    band(p, "rustic_copper", VAT, Z, 2.512, 2.559, .178, 14)
    cast_pipe(p, [at(VAT, Z, 2.53), (-.48, -.06, 2.701), (-.406, .048, 2.81),
                  (-.28, .247, 2.86), (-.158, .425, 2.801), (-.107, .512, 2.664),
                  (-.101, .56, 2.385), (-.101, .56, 1.342), (-.215, .741, .754)], .117, (3, 6), 8)


def fermenter(model):
    p = model.body
    band(p, BODY, POOL, Z, .109, .853, .617, 16, .735, closed=False)
    band(p, "patina", POOL, Z, .815, .955, .728, 16, closed=False)
    p.ring(CAST, at(POOL, Z, .928), at(POOL, Z, 1.047), .743, .643, 16)
    band(p, "moss", POOL, Z, .937, .972, .668, 16)
    # Rotor runs in the exposed nutrient bath. The cover and supply pipe stay fixed.
    rotor = model.part("BioAgitator", pivot=POOL, axis=Z, motion=lambda t: (O, tau*t))
    band(rotor, CAST, POOL, Z, .945, 1.197, .185, 10)
    for i in range(3):
        a = i*tau/3
        d = (cos(a), sin(a), 0.)
        arm = at(POOL, Z, .995)
        rotor.beam("patina", at(arm, d, .113), at(arm, d, .599), .058, .067)
        # The blade dips into the broth and sweeps the full radius of the vat.
        rotor.box(CAST,at(arm,d,.467),(.287,.043,.163),rot=(.19,0,a))
        band(rotor,STEEL,at(arm,d,.289),Z,.021,.049,.031,6)
        for j in range(6):
            pos = add(arm, ((.37+.09*(j%3))*cos(a+.28+j*.23),
                            (.37+.09*(j%3))*sin(a+.28+j*.23), -.025))
            # Low asymmetrical islands of pulp catch light as the impeller turns.
            rotor.cyl("olive" if j%2 else BROTH, pos, at(pos, Z, .037+.036*sin(i+j)**2),
                      .093 if j%2 else .073, 6, 0., caps=False)
    band(p, "patina", POOL, Z, 1.117, 1.263, .302, 12, .268)
    band(p, CAST, POOL, Z, 1.262, 1.384, .281, 12, .119)
    cast_pipe(p, [at(POOL, Z, 1.352), (.706, .516, 1.52), (.755, .488, 1.62),
                  (.883, .412, 1.651), (1.096, .244, 1.582), (1.207, .154, 1.413),
                  (1.207, .11, 1.019)], .078, (1, 4))
    # Narrow rear supply header anchored behind the tall neck.
    band(p, BODY, (-.953, .855, 0.), Z, .12, .924, .399, 12)
    band(p, CAST, (-.953, .855, 0.), Z, .884, .971, .421, 12, .376)
    cast_pipe(p, [(-.958, .857, .916), (-.914, .911, 1.114), (-.76, .959, 1.172),
                  (-.306, .966, 1.172), (.063, .879, 1.141), (.144, .805, .992)], .071, (3,))


def fan(model):
    """A diagonal blower embedded into a tapered olive shroud."""
    p = model.body
    band(p, BODY, (.498, -.262, 0.), Z, .157, .819, .493, 12, .421)
    band(p, BODY, FAN, FAN_AXIS, -.489, -.072, .469, 14, .346, closed=False)
    band(p, "black", FAN, FAN_AXIS, -.081, -.054, .295, 14)
    p.ring(CAST, at(FAN, FAN_AXIS, -.089), at(FAN, FAN_AXIS, .044), .341, .279, 14)
    rotor = model.part("BioFan", pivot=FAN, axis=FAN_AXIS, motion=lambda t: (O, 2*tau*t))
    band(rotor, CAST, FAN, FAN_AXIS, -.086, .041, .065, 9)
    u, v = basis(FAN_AXIS)
    for i in range(4):
        d = add(mul(u, cos(i*pi/2)), mul(v, sin(i*pi/2)))
        # Four pitched vanes push air along the inclined duct. Both faces
        # of each tapered vane stay behind the raised rim.
        tangent = cross(FAN_AXIS,d)
        root,tip = at(FAN,d,.047),at(FAN,d,.251)
        def edge(c,w):
            return add(at(c,tangent,w),mul(FAN_AXIS,.47*w-.008))
        rotor.prism(CAST,[edge(root,-.021),edge(tip,-.046),
                          edge(tip,.032),edge(root,.018)],mul(FAN_AXIS,.013))
    band(rotor, "rustic_copper", FAN, FAN_AXIS, .038, .055, .044, 6)


def receiver(p):
    """Horizontal accumulator drum with a capped inspection hatch and two feet."""
    pos = (.836, -.956, .489)
    # Pale retaining bands cross the horizontal drum, with a bolted
    # round access plate facing the return line.
    for dx in (-.333,.321):
        band(p, "rustic_copper",pos,X,dx-.035,dx+.035,.365,12,closed=False)
        p.box("patina",at(pos,X,dx),(.084,.729,.092))
    for k in range(6):
        a = tau*k/6
        stud = add(pos,(.127*cos(a),0,.127*sin(a)))
        band(p, "rustic_copper",stud,Y,-.401,-.369,.022,5)
    for x in (.508, 1.144):
        p.box("patina", (x, -.984, .147), (.1, .564, .294))
    band(p, CAST, pos, X, -.56, .535, .344, 12, closed=False)
    for s in (-1, 1):
        d = mul(X, s)
        band(p, "patina", pos, d, .465, .532, .372, 12)
        band(p, CAST, pos, d, .532, .633, .355, 12, .252)
    band(p, "patina", pos, Y, -.371, -.285, .162, 10)
    band(p, STEEL, pos, Y, -.392, -.361, .122, 10)
    cast_pipe(p, [(.375, -.273, .674), (.332, -.554, .857), (.381, -.776, .942),
                  (.504, -.968, .929), (.632, -1.014, .781)], .116, (1, 3))


def circulation(model):
    p = model.body
    cast_pipe(p, [(-1.317, .476, .343), (-1.319, .302, .809), (-1.303, .082, 1.165),
                  (-1.29, -.247, 1.178), (-1.186, -.587, 1.154), (-.986, -.829, 1.098),
                  (-.68, -.938, 1.052), (-.36, -.968, 1.033), (-.21, -1.012, .962),
                  (-.128, -1.105, .794), (-.128, -1.105, .276)], .099, (3, 5, 7), 8)
    cast_pipe(p, [(-1.197, -.577, .547), (-1.147, -.758, .775), (-.88, -.966, .779),
                  (-.593, -1.023, .776), (-.304, -1.041, .74), (-.154, -1.081, .583)], .062, (2, 4))
    cast_pipe(p, [(-.924, -1.132, .428), (-.749, -1.231, .402), (-.485, -1.243, .403),
                  (-.148, -1.149, .431), (.393, -1.125, .464)], .113, (2,))
    cast_pipe(p, [(.284, -1.159, .561), (.196, -1.245, .583), (.029, -1.257, .675),
                  (.019, -1.151, .74), (.052, -.613, .781), (.295, -.316, .815)], .056, (3,))
    cast_pipe(p, [(1.296, -.107, .413), (1.296, -.107, .96), (1.284, -.149, 1.149),
                  (1.256, -.281, 1.241), (1.243, -.473, 1.222), (1.202, -.669, 1.092),
                  (1.174, -.803, .791)], .114, (2, 5))
    cast_pipe(p, [(1.182, -.5, 1.186), (1.02, -.632, 1.162), (.942, -.767, 1.032),
                  (.94, -1.137, .993), (.789, -1.273, .838), (.585, -1.302, .551),
                  (.366, -1.253, .463)], .049, (3,))
    # The bolted green elbow shield wraps round the west end of the feed.
    for i in range(5):
        a = -1.5+i*.30
        p.box(BODY,(-1.283+.16*cos(a),-.813+.16*sin(a),.695),
              (.112,.107,.376),rot=(0,-.12,a))
    for name, x, y, z, sign in (("BioBellowsW", -.128, -1.105, .584, 1),
                                ("BioBellowsE", 1.296, -.107, .681, -1)):
        axis = (x, y, z)
        band(p, BODY, axis, Z, .095-z, -.174, .172, 10)
        band(p, STEEL, axis, Z, -.181, .176, .112, 8, closed=False)
        piston = model.part(name, pivot=axis, axis=Z,
                            motion=lambda t, s=sign: ((0., 0., s*.055*sin(tau*t)), 0.))
        band(piston, "patina", axis, Z, -.101, .101, .163, 8, closed=False)
        for z in (-.096, .056):
            band(piston, BODY, axis, Z, z, z+.046, .183, 8)
    # Red shut-off wheel between the left saddle and the south return.
    tap = (-.362, -1.452, .408)
    band(p, CAST, tap, Y, .068, .274, .109, 8)
    band(p, STEEL, tap, Y, -.031, .126, .051, 8)
    p.ring("red", at(tap, Y, -.026), at(tap, Y, .028), .147, .104, 12)
    for a in (0, pi/3, 2*pi/3):
        p.beam("red", tap, add(tap, (.118*cos(2*a), 0., .118*sin(2*a))), .033)


def build_biochamber(profile="zenith"):
    model = Model("biochamber", seconds=64/45, bake_ao=True)
    foundation(model.body, profile)
    vessel(model)
    fermenter(model)
    fan(model)
    receiver(model.body)
    circulation(model)
    return model
