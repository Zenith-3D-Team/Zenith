"""Glazed research lab. Z up, +Y north, service panel on the south side."""
from itertools import combinations
from math import cos, dist, pi, sin, tau

from forge import Model, O, Z, add, cross, dot, geodesic_cap, mul, sub, unit

DURATION = 3.3  # Two 33-frame sprite cycles at one frame per three ticks.
RADIUS, RISE, SILL = 1.394, 1.335, .282
FRAME, LIGHT = "rustic_lab_frame", "lab_discharge"
AZIMUTH = -pi / 2 + .12
STEP = tau / 10


def _polar(a, radius, z, offset=0):
    return (radius*cos(a) - offset*sin(a), radius*sin(a) + offset*cos(a), z)


def _shell():
    points = []
    ids = {}
    faces = []
    for tri in geodesic_cap(AZIMUTH):
        for v in tri:
            if v not in ids:
                ids[v] = len(points)
                points.append((RADIUS*v[0], RADIUS*v[1], SILL + RISE*v[2]))
        faces.append(tuple(ids[v] for v in tri))
    edges = {tuple(sorted(pair)) for tri in faces for pair in combinations(tri, 2)}
    return points, faces, sorted(edges)


def _out(p):
    return unit((p[0]/RADIUS**2, p[1]/RADIUS**2, (p[2]-SILL)/RISE**2))


def _rail(p, a, b):
    # A single roll-formed section with two raised flanges and a rusty recessed seam.
    axis = unit(sub(b, a))
    side = unit(cross(axis, add(_out(a), _out(b))))
    up = cross(side, axis)
    profile = [(-.061, -.026, "black"), (-.061, .003, "rustic_steel"),
               (-.048, .023, FRAME), (-.022, .023, FRAME),
               (-.013, .011, "rustic_copper"), (.013, .011, "rustic_steel"),
               (.022, .023, FRAME), (.048, .023, FRAME),
               (.061, .003, "rustic_steel"), (.061, -.026, "black")]
    # The ends are enclosed in the joint collars.
    offsets = [add(mul(side, x), mul(up, z)) for x, z, _ in profile]
    for i, v in enumerate(offsets):
        u = offsets[i-1]
        p.face(profile[i-1][2], [add(a, u), add(a, v), add(b, v), add(b, u)],
               [(0, 0), (0, 1), (1, 1), (1, 0)])


def _dome(p):
    points, faces, edges = _shell()
    for i, j, k in faces:
        p.face("lab_smoke", [points[i], points[j], points[k]], [(0, 0), (1, 0), (.5, 1)])
    for i, j in edges:
        _rail(p, points[i], points[j])
    for i, pos in enumerate(points):
        up = _out(pos)
        n = sum(i in edge for edge in edges)
        feet = n == 4
        radius = .14 if feet else .104
        def along(h):
            return add(pos, mul(up, h))
        p.cyl("iron", along(-.058), along(.024), radius, max(6, n), radius*.92)
        p.cyl("rustic_steel" if feet else FRAME, along(.024), along(.043), radius*.92, 6, radius*.79)
        p.cyl("iron", along(.043), along(.054), .032, 6)
        if feet:
            _foot(p, pos, up)


def _foot(p, pos, up):
    # Load paths from the glazing down to the annular sole plate.
    across = cross(Z, up)
    def seat(r, x, z):
        return add(add(mul(up, r), mul(across, x)), mul(Z, z))
    for sign in (-1, 1):
        p.beam("rustic_steel", seat(1.431, .054*sign, SILL),
               seat(1.404, .182*sign, .081), .071, .073)
    p.beam("iron", seat(1.39, 0, .068), pos, .172, .119)
    p.cyl("rustic_chrome", seat(1.465, 0, .152), seat(1.485, 0, .152), .036, 6)


def _skirt(p):
    p.cyl("black", O, (0, 0, .077), 1.424, 30)
    p.cyl("iron", (0, 0, .077), (0, 0, .216), 1.38, 30, 1.354, caps=False)
    p.cyl("black", (0, 0, .216), (0, 0, .277), 1.354, 30)
    p.ring("rustic_steel", (0, 0, .277), (0, 0, .291), 1.31, 1.22, 30)
    for i in range(10):
        a = AZIMUTH + STEP*i
        def at(r, z, t=0):
            return _polar(a, r, z, t)
        rot = (0, 0, a)
        p.box("iron", at(1.366, .157), (.121, .43, .193), .014, rot)
        if i % 3 == 0:
            # Recessed service hatches and paired latches.
            p.box("rustic_steel", at(1.434, .161), (.028, .363, .145), .011, rot)
            for s in (-1, 1):
                p.box("black", at(1.457, .16, s*.129), (.025, .048, .095), rot=rot)
            p.box("rustic_copper", at(1.454, .154), (.018, .139, .039), rot=rot)
        else:
            p.box("black", at(1.431, .16), (.015, .375, .153), rot=rot)
            for z in (.109, .159, .209):
                p.box("rustic_steel", at(1.443, z), (.033, .321, .018), rot=(0, -.3, a))
        if i in (1, 4, 6, 9):
            p.cyl("rustic_red", at(1.367, .231, -.155), at(1.367, .231, .155), .081, 10)
            for sign in (-1, 1):
                p.cyl("iron", at(1.367, .231, sign*.09), at(1.367, .231, sign*.12), .09, 10)
                p.pipe("rustic_copper", [at(1.367, .231, sign*.15), at(1.367, .231, sign*.24),
                                        at(1.373, .17, sign*.27), at(1.379, .117, sign*.27)], .022, 6)

def _column(p, material, z1, z2, r1, r2=None, sides=12):
    p.cyl(material, (0, 0, z1), (0, 0, z2), r1, sides, r2)


def _ease(x):
    u = min(1.0, max(0.0, x))
    return u*u*(3 - 2*u)


def _scan(t):
    # Index between samples only with the lenses lifted. One full turn
    # brings all six flasks back to their starting cradles.
    step, u = divmod(t * 6, 1)
    angle = (step + _ease((u - .55)/.45)) * tau/6
    down = _ease(u/.18) - _ease((u - .32)/.18)
    return angle, -.136*down


def _mechanisms(m):
    p = m.body
    p.ring("rustic_steel", (0, 0, .277), (0, 0, .35), .826, .532, 24)
    _column(p, "iron", .277, .426, .451, .336)
    _column(p, "rustic_copper", .426, .67, .305, .205)
    _column(p, "black", .67, .765, .213)
    _column(p, LIGHT, .765, 1.182, .112)
    _column(p, "rustic_chrome", 1.182, 1.476, .112)
    _column(p, "iron", 1.476, 1.561, .125, .07)
    for z in (.804, .866, 1.374, 1.436):
        p.ring("rustic_copper", (0, 0, z), (0, 0, z+.025), .131, .109, 12)

    rotor = m.part("EmitterCarousel", axis=Z, motion=lambda t: (O, _scan(t)[0]))
    rotor.ring("iron", (0, 0, .35), (0, 0, .428), .841, .543, 24)
    for i in range(6):
        a = i*tau/6 + AZIMUTH
        def vial(z):
            return _polar(a, .692, z)
        rotor.cyl("rustic_steel", vial(.414), vial(.466), .139, 10)
        rotor.cyl(LIGHT, vial(.466), vial(.568), .119, 10, .107)
        rotor.cyl("lab_smoke", vial(.568), vial(.678), .107, 10, .047)
        rotor.cyl("rustic_chrome", vial(.678), vial(.735), .047, 8)
        rotor.ring(FRAME, vial(.724), vial(.748), .061, .036, 8)
        rotor.cyl("black", vial(.747), vial(.748), .036, 8)
        p.pipe("rustic_copper", [_polar(a,1.278,.271), _polar(a,1.142,.399),
                                 _polar(a,.949,.399), _polar(a,.894,.274)], .035, 6)

    collector = m.part("CollectorRing", axis=Z, motion=lambda t: ((0,0,_scan(t)[1]), 0))
    collector.ring("rustic_steel", (0, 0, 1.202), (0, 0, 1.323), .205, .122, 12)
    collector.ring("iron", (0, 0, 1.105), (0, 0, 1.158), .494, .443, 18)
    for i in range(3):
        a = tau*i/3 + AZIMUTH
        def at(r, z):
            return _polar(a, r, z)
        collector.beam(FRAME, at(.17,1.26), at(.692,1.043), .098, .064)
        collector.pipe("rustic_copper", [at(.17,1.31), at(.46,1.20), at(.692,1.105),
                                        at(.692,1.024)], .025, 6)
        collector.cyl("iron", at(.692,.956), at(.692,1.082), .103, 10, .092)
        collector.cyl(LIGHT, at(.692,.914), at(.692,.964), .089, 10, .098)
        collector.ring("rustic_copper", at(.692,.935), at(.692,.951), .103, .087, 10)
        for j in range(4):
            b = a + (j + .6)*tau/24
            collector.cyl(LIGHT, _polar(b,.472,1.161), _polar(b+tau/24,.472,1.161), .023, 6)


def build():
    m = Model("lab", seconds=DURATION)
    _skirt(m.body)
    _dome(m.body)
    _mechanisms(m)
    return m


def validate():
    points, faces, edges = _shell()
    assert len(faces) == 40 and len(edges) == 65 and len(points) == 26
    assert sum(abs(v[2] - SILL) < 1e-6 for v in points) == 10
    # Bound the full rotation of each part against every triangular pane.
    gaps = []
    for i, j, k in faces:
        a, b, c = points[i], points[j], points[k]
        n = unit(cross(sub(b, a), sub(c, a)))
        assert dot(n, _out(a)) > 0
        for radius, high in ((.85, .75), (.80, 1.09), (.51, 1.23), (.21, 1.323)):
            gaps.append(dot(n, a) - high*n[2] - radius*dist(n[:2], (0,0)))
    assert min(gaps) > .065, "rotating equipment too close to dome hardware"
    for i in range(601):
        angle, drop = _scan(i/600)
        assert .914 + drop > .748
        if drop < -1e-6:
            assert abs(sin(3*angle)) < 1e-8
    return dict(panes=len(faces), struts=len(edges), pane_clearance=min(gaps))
