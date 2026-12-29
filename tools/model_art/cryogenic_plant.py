"""Aquilo pressure plant, in tiles with +Y north and Z up."""
from math import cos, pi, sin, tau

from fittings import coupling, section
from forge import Model, O, X, Y, Z, add, basis, cross, mul, rotate, sub, unit
from mechanisms import check_gear_mesh, gear_wheel
from power_grid import _cubic_curve


def _stud(b, p, normal=Z, r=.029, mat="rustic_cast"):
    b.cyl(mat, add(p, mul(normal, -.012)), add(p, mul(normal, .027)), r, 5, r2=.84*r)


def _turned(b, p, axis, profile, n=12):
    """Turn a stepped casting, omitting hidden end faces between steps."""
    start, radius = profile[0]
    for end, r, mat in profile[1:]:
        if mat == "cryo_enamel" and axis == Z:
            # Keep the enamel grain continuous over the curved shell.
            for i in range(n):
                a, c = i*tau/n, (i+1)*tau/n
                strip = [(a, radius, start), (c, radius, start), (c, r, end), (a, r, end)]
                b.face(mat, [add(p, (cos(t)*s, sin(t)*s, z)) for t, s, z in strip],
                       uv=[(.5+.47*cos(t)*s/profile[0][1], .5+.47*sin(t)*s/profile[0][1])
                           for t, s, z in strip],
                       normals=[unit((cos(t)*(end-start), sin(t)*(end-start), radius-r))
                                for t, _, _ in strip])
        else:
            b.cyl(mat, add(p, mul(axis, start)), add(p, mul(axis, end)), radius, n, r2=r,
                  caps=False)
        start, radius = end, r


def _chassis(b, profile):
    h, _, throat, _, _ = section(profile, False)
    for side in (-1, 1):
        for x in (-2, 0, 2):
            coupling(b, (x, side*2.5), (0, side), profile)
            b.cyl("iron", (x, side*2.31, h), (x, side*1.29, h), throat*.89, 12, r2=.37)
            b.cyl("cryo_enamel", (x, side*2.19, h), (x, side*1.77, h), throat, 12,
                  r2=min(.4, h-.008))
            b.box("iron", (x, side*2.07, h*.39), (.46, .45, h*.78))
    # A clipped plinth leaves room for the lower ring of manifolds and feet.
    footprint = [(-2.18, -1.01), (-1.22, -2.13), (.96, -2.13), (2.15, -1.28),
                 (2.24, .89), (1.32, 2.13), (-1.24, 2.13), (-2.18, 1.09)]
    b.prism("iron", [(x, y, 0) for x, y in footprint], (0, 0, .26))
    _turned(b, (0, 0, 0), Z, [(.11, 2.09), (.27, 2.17, "rustic_steel"),
            (.34, 2.17, "iron"), (.4, 2.14, "rustic_cast"), (.83, 2.1, "cryo_enamel"),
            (1.05, 1.93, "cryo_enamel"), (1.45, 1.42, "cryo_enamel"),
            (1.52, 1.27, "rustic_steel"), (1.53, .91, "iron")], 24)
    for i in range(24):
        a = (i+.5)*tau/24
        _stud(b, (1.48*cos(a), 1.48*sin(a), 1.36), (.64*cos(a), .64*sin(a), .77))


def _porthole(b, center, direction):
    """Four wraparound viewport panels with bolted lips on the pressure bell."""
    # Each row follows the narrowing shoulder of the bell. The raised gasket and
    # splayed polished rim keep glass behind the edge at grazing angles.
    rows = [(1.075, 1.82), (1.168, 1.87), (1.158, 1.97), (1.128, 1.99),
            (1.091, 2.24), (.994, 2.46), (1.013, 2.49), (.962, 2.58), (.854, 2.60)]
    mats = ("iron", "rustic_lab_frame", "rustic_cast", "cryo_glass",
            "cryo_glass", "rustic_cast", "rustic_lab_frame", "iron")
    offsets = [-.647, -.575, -.29, 0, .29, .575, .647]

    def at(a, r, z):
        return add(center, (r*cos(a), r*sin(a), z))

    for j, (r, z) in enumerate(rows[:-1]):
        r1, z1 = rows[j+1]
        for k in range(len(offsets)-1):
            a, a1 = (direction+q for q in offsets[k:k+2])
            mat = "rustic_lab_frame" if k in (0, 5) and 1 <= j <= 6 else mats[j]
            uv = None
            if mat == "cryo_glass":
                uv = [((u-1)/4, (v-3)/2) for u, v in ((k, j), (k+1, j), (k+1, j+1), (k, j+1))]
            b.face(mat, [at(a, r, z), at(a1, r, z), at(a1, r1, z1), at(a, r1, z1)],
                   uv=uv,
                   normals=[unit((cos(angle)*(z1-z), sin(angle)*(z1-z), r-r1))
                            for angle in (a, a1, a1, a)])
    for end in (0, -1):
        a = direction+offsets[end]
        for (r, z), (r1, z1) in zip(rows, rows[1:]):
            pts = [at(a, r, z), at(a, r1, z1), at(a, r1-.11, z1), at(a, r-.11, z)]
            b.face("iron", pts if end == 0 else pts[::-1])
    for da in (-.603, -.29, 0, .29, .603):
        a = direction+da
        _stud(b, at(a, 1.159, 1.92), (cos(a), sin(a), .06))
        _stud(b, at(a, .974, 2.535), (.86*cos(a), .86*sin(a), .5))


def _pressure_bell(b):
    center = (-.21, .22, 0)
    _turned(b, center, Z, [(1.27, 1.12), (1.46, 1.18, "iron"), (1.54, 1.18, "rustic_steel"),
            (1.83, 1.09, "cryo_enamel"), (2.13, 1.072, "cryo_enamel"),
            (2.42, .955, "cryo_enamel"), (2.62, .84, "cryo_enamel"),
            (2.78, .68, "cryo_enamel"), (2.90, .42, "cryo_enamel"),
            (2.93, .28, "rustic_cast"), (2.97, .3, "rustic_lab_frame"),
            (3.02, .16, "rustic_lab_frame")], 24)
    for k in range(4):
        _porthole(b, center, -.45*pi + k*pi/2)
    for i in range(8):
        a = i*pi/4
        _stud(b, add(center, (.25*cos(a), .25*sin(a), 2.985)), r=.032)
        _stud(b, add(center, (.62*cos(a), .62*sin(a), 2.8)), (.4*cos(a), .4*sin(a), .91))
    # Crown pipe and coupling straps.
    crown = [(-.21, .22, 2.98), (-.21, .22, 3.15), (-.15, .31, 3.24),
             (.2, .75, 3.24), (.33, .93, 3.16), (.48, 1.16, 2.95), (.48, 1.16, 2.1)]
    b.pipe("steel", crown, .156, 12)
    for i in (0, 2, 3, 5):
        b.cyl("rustic_cast", crown[i], add(crown[i], mul(unit(sub(crown[i+1], crown[i])), .074)),
              .18, 12)
    for j, mat in enumerate(("rustic_red", "green")):
        a = -.70*pi+.059*j
        b.pipe(mat, [add(center, (r*cos(a), r*sin(a), z)) for r, z in
                     ((.42, 2.84), (.47, 2.94), (.75, 2.82), (1., 2.5), (1.13, 2.2),
                      (1.16, 1.76), (1.24, 1.4))], .024, 5)
    b.pipe("rustic_steel", [(-.43, -.19, 2.81), (-.43, -.24, 2.94), (-.08, -.22, 2.96),
                           (.19, 0, 2.99), (.19, .37, 2.83)], .061, 7)


def _compressor(b):
    # Diagonal induction barrel across the west shoulder, with a dogleg at the foot.
    base = (-1.94, -1.91, 1.02)
    axis = unit((.57, .68, .53))
    b.cyl("iron", (-1.94, -1.91, .18), base, .47, 14)
    _turned(b, base, axis, [(-.05, .21), (.03, .47, "rustic_lab_frame"),
            (.22, .47, "rustic_lab_frame"), (.26, .48, "rustic_cast"),
            (.33, .48, "rustic_steel"), (.39, .43, "steel"),
            (1.15, .43, "iron"), (1.16, .46, "rustic_cast"),
            (1.24, .46, "rustic_lab_frame"), (1.26, .36, "steel"),
            (1.35, .32, "rustic_steel"), (1.36, .26, "iron"),
            (1.75, .26, "cryo_enamel"), (1.83, .255, "rustic_steel"),
            (1.85, .145, "iron"), (2.17, .145, "rustic_steel")], 14)
    b.cyl("rustic_steel", add(base, mul(axis, -.08)), add(base, mul(axis, .04)), .28, 12)
    b.pipe("rustic_lab_frame", [(-2.08, -1.96, .81), (-2.09, -1.96, 1.19),
                               (-1.96, -1.86, 1.31), (-1.77, -1.72, 1.32)], .229, 10)
    u, v = basis(axis)
    for k in range(-2, 3):
        n = add(mul(u, sin(k*.54)), mul(v, cos(k*.54)))
        for distance, radius in ((.172, .465), (1.2, .458)):
            _stud(b, add(base, add(mul(axis, distance), mul(n, radius))), n, .036)
    for side in (-1, 1):
        p = (-1.94+side*.34, -1.90-side*.14, 1.03)
        b.cyl("rustic_cast", p, add(p, mul(axis, .22)), .105, 8)
    for i in range(3):
        y = -.97+.22*i
        b.pipe("steel", [(-1.35, y, 1.08), (-1.54, y, 1.47), (-1.49, y+.16, 1.6),
                        (-1.26, y+.23, 1.79), (-1.11, y+.22, 1.79)], .075, 8)
        b.cyl("rustic_cast", (-1.3, y+.23, 1.79), (-1.19, y+.23, 1.79), .107, 8)


def _corrugated(b, path, r, n):
    """Insulation rings with a hard crease down each valley and smooth cross-section."""
    tangent = unit(sub(path[1], path[0]))
    u, v = basis(tangent)
    for i, point in enumerate(path):
        tangent = unit(sub(path[min(i+1, len(path)-1)], path[max(0, i-1)]))
        v = unit(cross(tangent, u))
        u = cross(v, tangent)
        spokes = [add(mul(u, cos(tau*j/n)), mul(v, sin(tau*j/n))) for j in range(n)]
        ring = [add(point, mul(d, r*(1.13 if i % 2 else .92))) for d in spokes]
        if i:
            for j in range(n):
                points = [prev[j-1], prev[j], ring[j], ring[j-1]]
                slope = -.48 if i % 2 else .48
                b.face("cryo_bellows", points, [(j/n, i/len(path)), ((j+1)/n, i/len(path)),
                       ((j+1)/n, (i+1)/len(path)), (j/n, (i+1)/len(path))],
                       [unit(add(spokes[k], mul(tangent, slope))) for k in (j-1, j, j, j-1)])
        prev = ring


def _hoses(b):
    # The large insulation runs are continuous at elbows. Even sampling at the
    # join keeps the corrugation in phase all the way from flange to flange.
    a = _cubic_curve((-1.93, -2.01, .98), (-.81, -2.26, .9),
                     (-.73, -2.02, 1.19), (-.65, -1.71, 1.58), 26)
    c = _cubic_curve(a[-1], (-.57, -1.4, 1.97), (.07, -1.12, 1.89), (.34, -.78, 1.67), 26)
    _corrugated(b, a+c[1:], .205, 10)
    d = _cubic_curve((1.6, -1.13, 1.29), (2.31, -1.68, .81),
                     (2.37, -1.28, 1.48), (2.18, .21, 1.21), 34)
    _corrugated(b, d, .196, 9)
    for curve in (a, c[::-1], d, d[::-1]):
        b.cyl("rustic_cast", curve[0], curve[3], .25, 12)
    b.pipe("iron", [(.66, -.4, 1.83), (1.16, -.68, 1.73), (1.66, -1.19, 1.28)], .24, 12)
    b.cyl("steel", (1.4, -.93, 1.5), (1.53, -1.06, 1.38), .271, 12)
    b.pipe("steel", [(.43, -.77, 1.72), (.63, -.99, 1.69), (.83, -.98, 1.78),
                     (1.27, -.44, 1.75), (1.75, -.36, 1.48)], .073, 8)


def _reservoirs(m):
    b = m.body
    for x in (-1.83, 1.83):
        p = (x, 1.67, 0)
        h = 2.18 if x > 0 else 1.62
        _turned(b, p, Z, [(.05, .46), (.18, .54, "iron"), (h-.72, .51, "rustic_steel"),
                (h-.7, .55, "rustic_cast"), (h-.61, .55, "iron"),
                (h-.59, .5, "rustic_steel"), (h-.24, .49, "rustic_steel"),
                (h-.1, .437, "steel"), (h, .31, "rustic_steel"),
                (h+.038, .28, "rustic_cast"), (h+.1, .28, "rustic_lab_frame"),
                (h+.13, .225, "iron")], 14)
        b.cyl("black", (x, 1.67, h+.12), (x, 1.67, h+.29), .213, 12)
        b.cyl("rustic_lab_frame", (x, 1.67, h+.27), (x, 1.67, h+.36), .24, 12, r2=.2)
        for k in range(8):
            a = k*tau/8
            _stud(b, (x+.354*cos(a), 1.67+.354*sin(a), h-.027), (.52*cos(a), .52*sin(a), .85))
            b.cyl("rustic_steel", (x+.222*cos(a), 1.67+.222*sin(a), h+.09),
                  (x+.222*cos(a), 1.67+.222*sin(a), h+.28), .026, 5)
        b.cyl("iron", (x, 1.65, h-.51), (x*.29, 1.28, h-.51), .21, 10)
        b.pipe("rustic_cast", [(x+.44, 1.67, h-.21), (x+.51, 1.67, h-.22),
                               (x+.543, 1.67, h-.29), (x+.543, 1.67, .44),
                               (x+.4, 1.67, .36)], .039, 6)
    # Folded return over the western bottle, carried by the two end collars.
    b.pipe("steel", [(-2.08,1.46,1.57),(-2.08,1.46,1.969),(-1.99,1.52,2.047),
                     (-1.68,1.82,2.047),(-1.59,1.91,1.96),(-1.59,1.91,1.55)], .066, 7)
    b.box("rustic_blue", (-.15, 1.74, .93), (2.14, .84, 1.7), bevel=.12)
    b.cyl("iron", (.48, 1.34, 1.25), (.48, 1.34, 2.47), .382, 10)
    for z in (1.93, 2.36):
        b.cyl("rustic_cast", (.48, 1.34, z), (.48, 1.34, z+.062), .404, 10)
    for x in (-.92, -.75):
        b.pipe("rustic_steel", [(x, 1.12, 1.31), (x, 1.15, 1.87), (x, 1.31, 1.97),
                                (x, 1.96, 1.97), (x, 2.03, 1.76)], .068, 8)
    for i in range(6):
        b.box("black", (-.47, 2.167, .62+.17*i), (1.16, .06, .096))
    # Capsule-shaped gauge with external plumbing and a separate active fill.
    b.box("iron", (1.88, .13, .75), (.78, .87, 1.4), bevel=.16)
    b.box("rustic_lab_frame", (1.88, .02, 1.72), (.54, .64, 1.49), bevel=.205)
    b.box("iron", (1.88, -.302, 1.74), (.25, .07, .93), bevel=.03)
    m.part("anim_glow_cryo_gauge").box("cyan", (1.88, -.341, 1.75), (.082, .025, .73))
    for i in range(5):
        _stud(b, (2.149, .01, 1.26+i*.217), X)
    for z in (1.27, 2.11):
        b.cyl("rustic_cast", (1.88, -.24, z), (1.88, -.405, z), .13, 10)
        b.pipe("rustic_steel", [(1.88, -.4, z), (1.71, -.52, z), (1.4, -.38, z),
                                (1.1, .15, z), (.74, .21, z)], .079, 8)


def _service(m):
    b = m.body
    # The small inner gate retracts first. The whole front panel then
    # slides down behind the sill and stays open through the freeze cycle.
    tilt = (-.36, -.243, .08)
    p = (.914, -1.76, .836)

    def local(x, y, z):
        return add(p, rotate((x, y, z), tilt))

    b.box("black", p, (.91, .55, 1.24), bevel=.057, rot=tilt)
    for i in range(4):
        b.box("iron",local(0,-.281,-.36+.24*i),(.69,.018,.04),rot=tilt)
    for x in (-.43, .43):
        b.box("rustic_lab_frame", local(x, -.094, 0), (.095, .51, 1.36), bevel=.02, rot=tilt)
    def stroke(frame,start,stop):
        u = min(1.,max(0.,(frame-start)/(stop-start)))
        return u*u*(3-2*u)

    def gate(t):
        f = t*192
        return stroke(f,3,13)-stroke(f,29,42)

    def open_panel(t):
        f = t*192
        return stroke(f,44,70)-stroke(f,120,148)

    def shutter(t):
        return rotate((0,.006*open_panel(t),-.427*open_panel(t)),tilt),0

    drawer = m.part("CryoDrawer",pivot=p,motion=shutter)
    for z in (-.346,.346):
        drawer.box("rustic_steel", local(0,-.41,z), (.717,.117,.299), bevel=.026,rot=tilt)
        drawer.box("iron",local(0,-.473,z),(.32,.017,.129),rot=tilt)
    for x in (-.309,.309):
        drawer.box("rustic_cast",local(x,-.414,0),(.099,.094,.4),rot=tilt)
    insert = m.part("CryoGate",pivot=p,
                    motion=lambda t:(add(shutter(t)[0],rotate((0,0,.391*gate(t)),tilt)),0))
    insert.box("iron",local(0,-.322,0),(.526,.039,.39),rot=tilt)
    # The front cover travels behind the lower catch, not through the floor.
    b.box("rustic_lab_frame",local(0,-.494,-.495),(.781,.072,.102),rot=tilt)
    for i in range(193):
        t = i/192
        assert gate(t)*open_panel(t) == 0
        assert add(local(-.36,-.35,-.5),shutter(t)[0])[2] > 0
    b.box("rustic_lab_frame", local(0, -.186, .644), (.432, .277, .087), bevel=.019, rot=tilt)
    b.box("rustic_cast", local(0, -.186, .692), (.294, .161, .038), rot=tilt)
    b.pipe("steel", [(.21, -2.05, .56), (.14, -2.17, .92), (.19, -2.08, 1.24),
                     (.56, -1.78, 1.42), (.66, -1.48, 1.3)], .051, 7)
    for i, color in enumerate(("green", "rustic_red")):
        b.pipe(color, [(.14, -2.08, 1.11), (.11, -1.96, 1.32+.055*i),
                      (.42, -1.79, 1.31+.055*i), (.62, -1.48, 1.54+.055*i),
                      (.55, -1.36, 1.26)], .024, 5)
    b.box("cryo_enamel", (-1.89, .31, .85), (.94, 1.49, 1.47), bevel=.156)
    for i in range(5):
        b.box("black", (-1.89, .18+.139*i, 1.593), (.65, .08, .037))
    hatch = m.part("CryoHatch", pivot=(-1.89, .57, 1.67),
                   motion=lambda t: ((0, -.483*(stroke(t*192%96,5,38)-stroke(t*192%96,57,88)), 0), 0))
    hatch.box("cryo_enamel", (-1.89, .57, 1.66), (.83, .74, .1), bevel=.04)
    hatch.pipe("steel", [(-2.13, .57, 1.7), (-2.13, .57, 1.81),
                        (-1.65, .57, 1.81), (-1.65, .57, 1.7)], .052, 7)
    # Red three-spoke isolation handwheel on the middle south connection.
    b.cyl("iron",(0,-1.78,1.02),(0,-2.226,1.02),.22,10)
    b.cyl("steel",(0,-2.209,1.02),(0,-2.373,1.02),.061,8)
    b.ring("rustic_red",(0,-2.343,1.02),(0,-2.381,1.02),.151,.114,10)
    for i in range(3):
        a=i*tau/3
        b.beam("rustic_red",(0,-2.361,1.02),(.13*cos(a),-2.361,1.02+.13*sin(a)),.032,.03,up=Y)
    for x in (-2.29, -1.49):
        b.cyl("rustic_cast", (x, -.38, 1.607), (x, .97, 1.607), .034, 6)


def _drive(m):
    # Side-mounted, synchronised compressor drive on the east face.
    b = m.body
    b.box("rustic_blue", (1.83, -.73, .72), (.81, .81, 1.34), bevel=.12)
    module = .021
    distance = 18*module
    check_gear_mesh(12, 24, module, distance, -2, 1, phase2=pi/24)
    for name, teeth, z, turns, phase in (("CryoPinion", 12, .29, -2, 0),
                                         ("CryoFlywheel", 24, .29+distance, 1, pi/24)):
        pc = (2.31, -.69, z)
        b.cyl("iron", (2.12, -.69, z), (2.39, -.69, z), .045, 8)
        part = m.part(name, pivot=pc, axis=X, motion=lambda t, rev=turns: (O, rev*2*tau*t))
        gear_wheel(part, pc, X, teeth, module, .08, .12 if teeth == 24 else .042,
                   spokes=5 if teeth == 24 else 0, rim_mat="rustic_steel",
                   face_mat="rustic_blue", hub_mat="iron", phase=phase)


# (Counts of studs, hose steps and slats decide how light the client's far stages get: check
# client/tests/model_triangles_test.gd after a change.)
def build_cryogenic_plant(profile="zenith"):
    """5 x 5 Aquilo machine with a six-port manifold and a 6.4 second working cycle."""
    m = Model("cryogenic-plant", seconds=6.4, bake_ao=True)
    _chassis(m.body, profile)
    _pressure_bell(m.body)
    _compressor(m.body)
    _reservoirs(m)
    _hoses(m.body)
    _service(m)
    _drive(m)
    return m
