"""Beam pump for the Foundry pack. Units are tiles, Blender axes, +Y north.

The electric motor turns an enclosed reducer. A through shaft carries opposed
counterweights and two crank pins. Solve the four-bar in XZ at each sample.
Twin links carry the load to a cross-pin on the tail of the walking beam.
At the well, a rolling pin in a straight slot runs a vertical crosshead instead
of a flexible cable, keeping every vertex on a rigid animated part. The four
outlet layouts keep this machinery fixed as in the local game references.
"""
from math import acos, atan2, cos, dist, hypot, pi, sin, tan, tau

from forge import Model
from fittings import coupling, section


# Saddle and crankshaft centres, local tail pin, crank throw, pitman length,
# lateral distance to the vertical well axis and common offset of the linkage.
S = (.075, 2.52)
C = (.90, 1.275)
T = (1.14, .19)
R = .263
L = 1.385
W = 1.315
Y = -.05
WELL = S[0] - W
AXIS = (0, -1, 0)  # positive rotation raises the east end
PERIOD = 40 / (60 * .5)  # 40 reference poses at half a frame per game tick
ZERO = (0, 0, 0)
START = -2 / 40  # The reference opens just before crank mid-stroke.


def point(xz, lateral=0):
    return (xz[0], Y + lateral, xz[1])


def linkage(t):
    """Upper/open branch of the two-circle intersection, continuous through TDC."""
    phase = tau * (t + START)
    pin = (C[0] + R * cos(phase), C[1] + R * sin(phase))
    dx, dz = pin[0] - S[0], pin[1] - S[1]
    d, arm = hypot(dx, dz), hypot(*T)
    beta = acos((d*d + arm*arm - L*L) / (2*d*arm))
    bearing = atan2(dz, dx) + beta
    angle = bearing - atan2(T[1], T[0])
    tail = S[0] + arm*cos(bearing), S[1] + arm*sin(bearing)
    lean = atan2(pin[0] - tail[0], tail[1] - pin[1])
    return pin, angle, lean, -W*tan(angle)


def _pitman(t):
    pin, _, lean, _ = linkage(t)
    return ((pin[0]-C[0], 0, pin[1]-C[1]), lean)


def _axle(p, mat, xz, y1, y2, r, n=10, caps=True):
    p.cyl(mat, point(xz, y1), point(xz, y2), r, n, caps=caps)


def _plate(p, mat, coords, y0, y1):
    p.prism(mat, [point(v, y0) for v in coords], (0, y1-y0, 0))


def _cranks(m):
    crank = m.part("BalancedCrank", pivot=point(C), axis=AXIS,
                   motion=lambda t: (ZERO, tau*(t+START)))
    links = m.part("TwinPitmans", pivot=point(C), axis=AXIS, motion=_pitman)
    x, z = C
    _axle(crank, "rustic_steel", C, -.38, .38, .087, 8, caps=False)
    for s in (-1, 1):
        # Eccentric discs made as annular sectors, opposite the pin.
        arc = [pi + i*.218 for i in range(-5, 6)]
        for r1, r2, mat, thick in ((.24, .458, "rustic_red", .065), (.458, .488, "rust_smooth", .055)):
            outline = [(x+r2*cos(a), z+r2*sin(a)) for a in arc]
            outline += [(x+r1*cos(a), z+r1*sin(a)) for a in reversed(arc)]
            _plate(crank, mat, outline, s*.309-thick, s*.309+thick)
        _plate(crank, "iron", [(x-.289, z-.178), (x+.276, z-.07), (x+.276, z+.07),
                               (x-.289, z+.178)], s*.309-.045, s*.309+.045)
        _axle(crank, "black", C, s*.353, s*.393, .127, 8)
        _axle(crank, "rustic_steel", C, s*.393, s*.404, .074, 6)
        for a in (-.66, .66):
            _axle(crank, "rustic_steel", (x-.352*cos(a), z+.352*sin(a)), s*.374, s*.393, .039, 6)
        _axle(crank, "rustic_chrome", (x+R, z), s*.29, s*.508, .046, 8, caps=False)
        # Two-sided load path through the cross pin. Cast eyes and end caps.
        y = s*.454
        links.box("rustic_green", point((x, z+L/2), y), (.091, .074, L-.069), .012)
        links.box("rustic_steel", point((x, z+L/2), y+s*.038), (.029, .01, L-.19))
        for h in (z, z+L):
            _axle(links, "iron", (x, h), y-.047, y+.047, .091)
            _axle(links, "rustic_brass", (x, h), s*.501, s*.51, .059, 8)
            _axle(links, "rustic_steel", (x, h), s*.51, s*.533, .039, 6)


def _beam(m):
    beam = m.part("WalkingBeam", pivot=point(S), axis=AXIS,
                  motion=lambda t: (ZERO, linkage(t)[1]))
    x, z = S
    end = x+T[0], z+T[1]
    # Built-up I-section with two thicknesses of paint and a worn upper flange.
    beam.box("green", point((x+.04, z+.236)), (2.28, .098, .244))
    for h in (.106, .369):
        beam.box("green", point((x+.04, z+h)), (2.295, .244, .041), .009)
    beam.box("rustic_yellow", point((x-.02, z+.392)), (2.152, .056, .009))
    for u in (-.924, -.47, .477, .988, 1.157):
        beam.box("green", point((x+u, z+.236)), (.042, .211, .223))
    _plate(beam, "green", [(x-.22, z+.32), (x+.22, z+.32), (x+.119, z-.045),
                           (x-.119, z-.045)], -.124, .124)
    _axle(beam, "iron", S, -.137, .137, .146, 12)
    _axle(beam, "rustic_steel", end, -.507, .507, .05, caps=False)
    for s in (-1, 1):
        _axle(beam, "rustic_green", end, s*.041, s*.175, .103, 8)
        _axle(beam, "rustic_brass", end, s*.175, s*.20, .083, 8)
    # A tapered head with an actual through-slot for the crosshead roller.
    for poly in (
            [(-1.503, .058), (-.999, .058), (-.999, .398), (-1.298, .50), (-1.469, .455)],
            [(-1.503, -.058), (-1.474, -.498), (-1.26, -.498), (-.999, -.058)],
            [(-1.503, -.058), (-1.448, -.058), (-1.448, .058), (-1.503, .058)],
            [(-1.252, -.058), (-.999, -.058), (-.999, .058), (-1.252, .058)]):
        _plate(beam, "green", [(x+u, z+v) for u, v in poly], -.135, .135)
    for s in (-1, 1):
        # Front and back flanges clamp the webs to the main beam.
        for u in (-.876, -.495, .468, .941):
            _axle(beam, "rust_smooth", (x+u,z+.234), s*.049, s*.065, .041, 7)
            _axle(beam, "iron", (x+u,z+.234), s*.065, s*.077, .022, 6)
        for h in (-.297, .279):
            _axle(beam, "iron", (x-1.354, z+h), s*.135, s*.147, .069, 8)
            _axle(beam, "rustic_steel", (x-1.354, z+h), s*.147, s*.16, .04, 6)
        beam.box("rustic_yellow", point((x-1.343, z+s*.083)), (.22, .279, .026))
    beam.box("green", point((x-1.318,z+.476)), (.257,.306,.069), .019)
    beam.box("rustic_yellow", point((x-1.318,z+.517)), (.207,.264,.014))
    for u in (-.072,.072):
        beam.cyl("rustic_steel", point((x-1.318+u,z+.524)),
                 point((x-1.318+u,z+.551)), .026, 6)
    return beam


def _rod(m):
    rod = m.part("GuidedCrosshead", pivot=point((WELL, S[1])),
                 motion=lambda t: ((0, 0, linkage(t)[3]), 0))
    z = S[1]
    # The pin rides on the slot faces, the fork straddles the cheeks.
    _axle(rod, "rustic_chrome", (WELL, z), -.225, .225, .055, caps=False)
    for s in (-1, 1):
        rod.cyl("rustic_chrome", point((WELL, z-.819), s*.2), point((WELL,z),s*.2), .025, 8)
        for h in (-.767, -.117):
            rod.cyl("green", point((WELL,z+h),s*.2), point((WELL,z+h+.071),s*.2), .042, 8)
        _axle(rod, "iron", (WELL, z), s*.171, s*.233, .076)
        _axle(rod, "rustic_brass", (WELL, z), s*.233, s*.257, .043, 6)
    rod.box("iron", point((WELL, z-.819)), (.115, .473, .091), .014)
    rod.cyl("rustic_steel", point((WELL, z-.92)), point((WELL, z-.857)), .068, 8)
    rod.cyl("rustic_chrome", point((WELL, .306)), point((WELL, z-.92)), .036, 8, caps=False)


def _frame(p):
    x, z = S
    # Ground rails and two braced towers clear the flanges on the downstroke.
    for side in (-1, 1):
        y = .19 * side
        p.box("iron", point((.39, .075), side*.287), (1.71, .175, .15), .017)
        for a, b in ((-.351, -.046), (.46, .205)):
            p.box("rustic_steel", point((a, .184), side*.287), (.223, .21, .083))
            p.beam("rustic_green", point((a, .203), side*.287), point((b, z-.168), y), .119, .134)
        p.beam("rustic_green", point((-.27, .708), side*.265), point((.404, .708), side*.265), .069)
        p.beam("rustic_green", point((-.272, .708), side*.265), point((.286, 1.744), side*.214), .067)
        p.box("rustic_green", point((x, z-.155), y), (.405, .115, .318), .032)
        _axle(p, "rustic_green", S, y-.062, y+.062, .16, 12)
        _axle(p, "rustic_brass", S, side*.245, side*.268, .111)
        _axle(p, "black", S, side*.268, side*.292, .078, 8)
        _axle(p, "rustic_steel", S, side*.292, side*.314, .053, 6)
        for h in (.708,1.744):
            xx = -.272 if h < 1 else .286
            _axle(p, "rustic_brass", (xx,h), side*.226, side*.308, .051, 8)
        p.beam("green", point((-.264,.75),side*.265), point((.337,1.18),side*.245), .055)
    p.box("rustic_green", point((x, z-.342)), (.514, .544, .066), .014)
    p.box("rustic_yellow", point((x, z-.282), -.251), (.314, .02, .045))
    _axle(p, "rustic_steel", S, -.249, .249, .065, 8, caps=False)
    # Through-drive reducer, output above a coaxial electric motor on the back.
    x, z = C
    p.box("black", point((x, .198)), (.704, .697, .108), .02)
    p.box("rustic_green", point((x, .792)), (.571, .414, 1.144), .053)
    p.box("iron", point((x, 1.00)), (.618, .444, .059), .012)
    _axle(p, "rustic_green", C, -.218, .218, .25, 12)
    _axle(p, "iron", C, -.239, .239, .173)
    _axle(p, "iron", (x, .492), -.358, .63, .126)
    _axle(p, "rustic_steel", (x, .492), -.36, -.364, .083, 8)
    p.box("iron", point((x, .116), .881), (.598, .548, .232), .018)
    _axle(p, "rustic_green", (x, .492), .601, 1.049, .267, 12)
    for dy in (.634, .755, .879, 1.016):
        _axle(p, "iron", (x, .492), dy-.019, dy+.019, .286, 12)
    _axle(p, "grille", (x, .492), 1.049, 1.067, .252, 12)
    # Coupling and slotted cooling cover on the exposed motor end.
    _axle(p, "iron", (x,.492), -.384, -.364, .184, 12)
    for i in range(5):
        a = tau*i/5
        p.beam("rustic_green", point((x,.492),-.394),
               point((x+.154*cos(a),.492+.154*sin(a)),-.394), .035)
    _axle(p, "rustic_brass", (x,.492), -.415,-.391,.058,8)
    p.box("green", point((x,1.008),-.235), (.566,.045,.099), .012)
    for xx in (x-.217,x+.217):
        _axle(p, "iron", (xx,1.008), -.258,-.278,.026,6)
    p.box("rustic_red", point((x, .759), .86), (.355, .273, .143), .026)
    p.pipe("rubber", [(.738, .796, .769), (.52, .796, .769), (.52, .796, .172), (.52, .434, .03)], .029, 6)


def _wellhead(p):
    x = WELL
    # Well casing, tee, and packing gland conceal the rod at bottom dead centre.
    for a, b, r, mat in ((0, .21, .223, "iron"), (.21, .283, .241, "rustic_steel"), (.283, .874, .123, "rustic_green"),
                      (.449, .558, .165, "rustic_green"), (.799, .888, .158, "iron"), (.888, .985, .103, "rustic_brass")):
        p.ring(mat, point((x, a)), point((x, b)), r, .047, 10)
    for h in (.604,.684,.764):
        p.ring("iron", point((x,h)), point((x,h+.042)), .151,.116,10)
    for i in range(6):
        a = tau*i/6
        pos = x+.192*cos(a)
        p.cyl("rust_smooth", point((pos, .283), .192*sin(a)), point((pos, .322), .192*sin(a)), .032, 6)
    # Gauge and handwheel, mounted on a short service leg from the well tee.
    p.pipe("rustic_green", [(x, Y, .514), (-.797, Y, .514), (-.797, Y, .948)], .067)
    _axle(p, "iron", (-.797, .948), -.083, .071, .127)
    _axle(p, "rustic_enamel", (-.797, .948), -.087, -.083, .098)
    p.beam("black", (-.797, Y-.091, .948), (-.744, Y-.091, .995), .012)
    p.pipe("rustic_steel", [(-.797, Y, .599), (-.797, -.36, .599)], .034, 6)
    p.ring("rustic_red", (-.797, -.372, .599), (-.797, -.338, .599), .137, .112)
    for i in range(3):
        a = tau*i/3
        p.beam("rustic_red", (-.797, -.35, .599), (-.797+.12*cos(a), -.35, .599+.12*sin(a)), .025)


def _flowline(p, facing, profile):
    # Facing-specific north/east/south/west output at the edge of the correct tile.
    routes = (
        [(-1.24, -.788), (-1.042, -1.012), (.416, -1.012), (1.15, -1.012),
         (1.351, -.811), (1.351, .997), (1.102, 1.246), (1, 1.246)],
        [(-1.24, -.879), (-1.119, -1), (-.6, -1), (.027, -1), (.66, -1), (1.246, -1)],
        [(-1.24, -.538), (-1, -.778), (-1, -1.246)],
        [(-1.24, .524), (-.964, .80), (-.964, 1), (-1.246, 1)])
    route = routes[facing]
    port, normal = route[-1], ((0, 1), (1, 0), (0, -1), (-1, 0))[facing]
    pts = [(WELL, Y, .503), (WELL, .39 if facing == 3 else -.407, .338)]
    pts.extend((a, b, .338) for a, b in route)
    p.pipe("iron", pts, .105, 8)
    for a, b in zip(pts, pts[1:]):
        if dist(a, b) < .325:
            continue
        for t in (.41, .502) if dist(a, b) < .8 else (.267, .746):
            p.cyl("rust_smooth", tuple(u+(v-u)*t for u, v in zip(a, b)),
                  tuple(u+(v-u)*(t+.082) for u, v in zip(a, b)), .139, 7)
    x, y = port
    horizontal = normal[0] != 0
    height, outer, bore, _, _ = section(profile, horizontal)
    # Back the reducer with a valve block. Its lid must stay behind the
    # throat even on the two west/east outlets next to the well and motor.
    width = max(.402, 1.56*bore)
    cap = height + .77*bore
    split = cap - .145
    dims = (.215, width) if horizontal else (width,.215)
    p.box("rustic_green", (x, y, split*.5), (*dims, split), .019)
    p.box("red", (x, y, split+.072), (*dims,.146), .016)
    p.box("iron", (x, y, cap+.022), (dims[0]*.73,dims[1]*.73,.045))
    for s in (-1, 1):
        u,v = (x,y+s*width*.27) if horizontal else (x+s*width*.27,y)
        p.cyl("rustic_brass", (u,v,cap+.044), (u,v,cap+.073), .037, 6)
    coupling(p, (x+.254*normal[0], y+.254*normal[1]), normal, profile, horizontal)
    # Independent support feet keep long horizontal runs off the ground.
    for a, b in route[1:-1:2]:
        p.box("iron", (a, b, .133), (.131, .125, .266))
    # Return lines follow the different routing on each base sprite.
    # Keep them outboard of the motor and below the walking mechanism.
    returns = (
        [(1,1.246), (-.246,1.246), (-.402,1.05), (-1.11,1.05), (WELL,.911)],
        [(1.132,-1), (1.326,-.76), (1.326,.86), (1.035,1.18), (-.917,1.18), (WELL,.873)],
        [(-1,-1.15), (-.62,-1.235), (1.03,-1.235), (1.335,-.96), (1.335,.91),
         (1.048,1.18), (-.911,1.18), (WELL,.873)],
        [(-1.137,1.), (-.881,1.19), (1.036,1.19), (1.332,.868), (1.332,-.952),
         (1.105,-1.236), (-.98,-1.236), (WELL,-1.018)])
    line = [(a,b,.443) for a,b in returns[facing]] + [(WELL,Y,.503)]
    p.pipe("iron", line, .093, 10)
    for a,b in zip(line,line[1:]):
        if dist(a,b) < .59:
            continue
        for t in (.173,.785):
            center = tuple(u+(v-u)*t for u,v in zip(a,b))
            end = tuple(u+(v-u)*.048/dist(a,b) for u,v in zip(center,b))
            p.cyl("rustic_steel", center, end, .134, 10)
        ax,ay = (a[0]+b[0])/2, (a[1]+b[1])/2
        p.box("iron", (ax,ay,.179), (.128,.128,.358))
    if facing == 0:
        p.pipe("iron", [(-.336,-1.012,.338), (-.459,-1.22,.283),
                        (-.776,-1.22,.283), (-.987,-1.304,.135)], .093, 8)
        p.cyl("rust_smooth", (-.987,-1.304,.041), (-.987,-1.304,.174), .115, 10)
    if facing == 3:
        # The west manifold leaves the south side clear for two transverse
        # hold-downs at the tower and gearbox, outboard of the crank sweep.
        for x in (-.348, .90):
            p.box("iron", (x, -.557, .052), (.177, .521, .104))
            p.cyl("rustic_steel", (x, -.738, .104), (x, -.738, .145), .05, 6)


def _service_loop(p):
    # Brass tees and handwheels between the well gland and the pressure gauge.
    p.pipe("rustic_steel", [(WELL,Y,.495), (WELL,-.603,.495), (-1.098,-.766,.495),
                            (-.677,-.766,.495), (-.546,-.612,.495), (-.546,.359,.495),
                            (-.69,.494,.495), (-.797,.494,.495), (-.797,Y,.514)], .071, 8)
    for x,y,h in ((-.677,-.766,.757), (-1.24,-.529,.729), (-.546,.28,.792)):
        p.cyl("rustic_brass", (x,y,.39), (x,y,.594), .114, 10)
        p.cyl("green", (x,y,.58), (x,y,h), .047, 8)
        p.ring("iron", (x,y,h), (x,y,h+.034), .111, .083, 10)
        for j in range(3):
            a = tau*j/3
            p.beam("rustic_steel", (x,y,h+.017), (x+.098*cos(a),y+.098*sin(a),h+.017), .023)
    p.pipe("rustic_brass", [(-.546,-.51,.495), (-.546,-.51,.24),
                            (-.546,-.766,.24), (-.677,-.766,.24), (-.677,-.766,.421)], .038, 6)
    for x in (-.626,-.862):
        p.cyl("iron", (x,-.766,.072), (x,-.766,.477), .051, 8)
        p.cyl("iron", (x,-.766,0), (x,-.766,.085), .092, 8)


def build(facing=0, profile="zenith"):
    m = Model("pumpjack"+("", "-east", "-south", "-west")[facing], seconds=PERIOD)
    _frame(m.body)
    _wellhead(m.body)
    _flowline(m.body, facing, profile)
    _service_loop(m.body)
    _cranks(m)
    _beam(m)
    _rod(m)
    return m


def validate():
    """Sweep all constraints, including the interpolated pose halfway between keys."""
    worst = sampled = 0
    stroke = []
    for i in range(1601):
        t = i/1600
        pin, angle, lean, dz = linkage(t)
        x, z = T
        end = S[0]+x*cos(angle)-z*sin(angle), S[1]+z*cos(angle)+x*sin(angle)
        eye = pin[0]-L*sin(lean), pin[1]+L*cos(lean)
        worst = max(worst, dist(end, eye), abs(dist(pin, end)-L))
        # The guide roller must stay within the slot. The polished stem never
        # exits the packing gland or bottoms out. Check both cheeks for clearance.
        slide = -W/cos(angle)
        assert -1.448+.055 < slide < -1.252-.055
        assert 0 < .306+dz < .888 and S[1]+dz-.92 > .985
        assert abs(-W*sin(angle)-dz*cos(angle)) < 1e-9
        stroke.append(dz)
        if i % 20 == 10:
            a, b = linkage(t-1/160), linkage(t+1/160)
            avg = [(u+v)/2 for u, v in zip(a[0], b[0])]
            sampled = max(sampled, dist(pin, avg), abs(dz-(a[3]+b[3])/2),
                          hypot(*T)*abs(angle-(a[1]+b[1])/2))
    assert worst < 1e-10 and sampled < .001
    assert .036 < .047*cos(pi/10)
    assert linkage(.25)[3] < linkage(0)[3] < linkage(.75)[3]
    return {"max_pitman_error":worst, "stroke":max(stroke)-min(stroke),
            "midkey_error":sampled, "min_insertion":.888-.306-max(stroke)}
