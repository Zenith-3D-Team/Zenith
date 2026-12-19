"""Tier 1 assembler. Electric pinion -> crank wheel -> horizontal closing die.

Blender coordinates. The open feed bed crosses the jaw gap from front to rear.
No material is simulated in the bed. Factorio owns all recipes and transfers.
"""
from math import acos, atan2, cos, dist, hypot, pi, radians, sin, sqrt, tan, tau

from forge import Model

MODULE = .032
PINION, WHEEL = 12, 24
R = WHEEL * MODULE / 2
CENTRES = (PINION + WHEEL) * MODULE / 2
X, Y = -.12, .04
MOTOR = X - CENTRES
CRANK, ROD = .14, .66
MAX_X = X + CRANK + ROD
DIE_X = MAX_X + .18
ZERO = (0., 0., 0.)
DURATION = 64 / 60


def linkage(t):
    """Displacement of crank journal, rod angle and slider along its guide."""
    theta = t * tau
    x, y = CRANK * cos(theta), CRANK * sin(theta)
    dx = sqrt(ROD ** 2 - y ** 2)
    return (x - CRANK, y, 0), atan2(-y, dx), x + dx - CRANK - ROD


def tooth(n):
    """Polygonal involute flank, 25 degree pressure angle for the small pinion.

    Sample at root, pitch and tip. Relieve the flank by 0.002 tiles per side
    for backlash and mesh/animation interpolation. Diameters share one module.
    """
    pressure = radians(25)
    pitch = n * MODULE / 2
    base = pitch * cos(pressure)
    out = []
    for r in (pitch - 1.25 * MODULE, pitch, pitch + MODULE):
        a = acos(min(1., base / r))
        angle = (pi / (2 * n) + tan(pressure) - pressure - (tan(a) - a)
                 - .002 / pitch)
        out.append((r, angle))
    return [(r, -a) for r, a in out] + out[::-1]


def profile(n, phase):
    return [(r * cos(i * tau / n + a + phase), r * sin(i * tau / n + a + phase))
            for i in range(n) for r, a in tooth(n)]


def gear(p, x, n, phase, bore):
    """One rim segment per tooth, leaving functional through-spoke openings."""
    edge = [(x + dx, Y + dy) for dx, dy in profile(n, phase)]
    segments = len(edge) // n
    z, top = 1.00, 1.094
    # Keep a single brushed finish across the entire machined crown. Per-face
    # UVs would scatter corrosion along the fan triangles rather than the rim.
    def crown(points):
        size = (n+2)*MODULE
        p.face("rustic_steel", [(*q, top) for q in points],
               uv=[(.5+(u-x)/size, .5+(v-Y)/size) for u, v in points])

    for i in range(n):
        angle = phase + i * tau / n
        a, b = [(x + bore*cos(angle + u), Y + bore*sin(angle + u))
                for u in (-pi/n, pi/n)]
        f = edge[i*segments:(i+1)*segments]
        next_first = edge[(i+1)*segments % len(edge)]
        # Fan to inner edge. Root arc to the adjacent tooth straddles point b.
        for k, (q, s) in enumerate(zip(f, f[1:] + [next_first])):
            p.face("rustic_steel" if k == segments-1 else "rustic_chrome",
                   [(*q, z), (*s, z), (*s, top), (*q, top)])
            inner = a if k < segments//2 else b
            crown((inner, q, s))
            p.face("iron", [(*inner, z), (*s, z), (*q, z)])
        mid = f[segments//2]
        crown((a, mid, b))
        p.face("iron", [(*a, z), (*b, z), (*mid, z)])
        p.face("iron", [(*b, z), (*a, z), (*a, top), (*b, top)])


def axle(p, x, z, h, r, mat="iron", y=Y, n=10):
    p.cyl(mat, (x, y, z), (x, y, h), r, n)


def drive(m):
    stator = m.body
    for x, r in ((MOTOR, .199), (X, .133)):
        axle(stator, x, .66, .87, r)
        axle(stator, x, .87, .94, r+.013, "grey")
        axle(stator, x, .94, .985, .10, "rustic_brass")
        axle(stator, x, .985, 1.035, .052, "rustic_chrome")
    motor = m.part("pinion_12", pivot=(MOTOR, Y, 1.04),
                   motion=lambda t: (ZERO, -tau*t*WHEEL/PINION))
    gear(motor, MOTOR, PINION, pi/PINION, .07)
    axle(motor, MOTOR, 1.002, 1.123, .073, "rustic_brass")
    axle(motor, MOTOR, 1.123, 1.145, .044, "iron", n=6)
    motor.box("rustic_steel", (MOTOR, Y, 1.147), (.060, .013, .006))
    wheel = m.part("crank_wheel_24", pivot=(X, Y, 1.04),
                   motion=lambda t: (ZERO, tau*t))
    gear(wheel, X, WHEEL, 0, .274)
    axle(wheel, X, 1., 1.106, .09)
    axle(wheel, X, 1.106, 1.127, .064, "rustic_brass", n=6)
    for i in range(6):
        a = tau*i/6
        wheel.beam("rustic_steel", (X+.063*cos(a), Y+.063*sin(a), 1.048),
                   (X+.286*cos(a), Y+.286*sin(a), 1.048), .102 if not i else .055, .066)
    axle(wheel, X+CRANK, 1.015, 1.16, .062, "rustic_brass")
    pin(wheel, X+CRANK)


def pin(p, x):
    axle(p, x, 1.147, 1.264, .031, "rustic_chrome", n=8)
    axle(p, x, 1.264, 1.289, .044, "rustic_brass", n=6)


def tool(m):
    # A pair of plain ways captures the crosshead against the thrust of the die.
    p = m.body
    p.box("iron", (.56, Y, .794), (.475, .54, .265))
    p.box("black", (.55, Y, .942), (.459, .353, .031))
    for s in (-1, 1):
        y = Y + s*.195
        p.box("grey", (.56, y, 1.013), (.472, .123, .19), .015)
        p.box("rustic_chrome", (.56, y-s*.079, 1.023), (.469, .032, .129))
        p.box("rustic_brass", (.55, y, 1.116), (.41, .085, .018))
        for x in (.38, .72):
            axle(p, x, 1.124, 1.139, .027, n=6, y=y)
    p.box("iron", (DIE_X+.126, Y, .94), (.194, .49, .55), .025)
    p.box("rustic_chrome", (DIE_X+.015, Y, 1.052), (.03, .20, .197))
    for s in (-1, 1):
        p.box("rustic_brass", (DIE_X+.119, Y+s*.151, 1.224), (.154, .064, .031))
    slide = m.part("crosshead", pivot=(MAX_X, Y, 1.05),
                   motion=lambda t: ((linkage(t)[2], 0, 0), 0.))
    slide.box("rustic_steel", (MAX_X, Y, 1.054), (.154, .197, .19), .012)
    slide.box("rustic_chrome", (MAX_X+.122, Y, 1.052), (.096, .127, .122))
    slide.box("rustic_yellow", (MAX_X+.068, Y, 1.09), (.052, .187, .111))
    pin(slide, MAX_X)
    rod = m.part("connecting_rod", pivot=(X + CRANK, Y, 1.21),
                 motion=lambda t: linkage(t)[:2])
    rod.box("rustic_steel", (MAX_X-ROD*.5, Y, 1.21), (ROD-.086, .08, .069))
    rod.box("iron", (MAX_X-ROD*.5, Y, 1.246), (ROD-.17, .043, .006))
    for x in (X+CRANK, MAX_X):
        rod.ring("rustic_steel", (x, Y, 1.165), (x, Y, 1.256), .070, .033, n=10)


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


def shell(p):
    """Flared armored skirt over a dark plinth. The two corner shoulders step up."""
    def outline(r, corner):
        return [(r,-corner), (r,corner), (corner,r), (-corner,r),
                (-r,corner), (-r,-corner), (-corner,-r), (corner,-r)]

    lo, hi = outline(1.407, 1.09), outline(1.185, .936)
    p.prism("black", [(x, y, 0) for x, y in lo], (0, 0, .142))
    p.box("iron", (0, 0, .382), (2.175, 2.175, .565))
    for i in range(8):
        j = (i+1) % 8
        a, b = lo[i], lo[j]
        c, d = hi[i], hi[j]
        def at(u, v):
            return tuple((1-v)*((1-u)*a[k]+u*b[k])+v*((1-u)*c[k]+u*d[k])
                         for k in (0,1)) + (.142+v*.821,)
        dx, dy = b[0]-a[0], b[1]-a[1]
        length = hypot(dx, dy)
        nx, ny = dy/length, -dx/length
        slope = ((a[0]-c[0])*nx + (a[1]-c[1])*ny) / .821
        p.prism("iron", [at(0.,0.), at(1.,0.), at(1.,1.), at(0.,1.)],
                (-.188*nx, -.188*ny, -.188*slope))
        panels = 1 if i%2 else 4
        # Rivet pairs on the clipped corners. The service ladder sits on the SE one.
        bolts = [] if i == 7 else [(.24,.77), (.76,.285)]
        if panels == 4:
            bolts = [(u,v) for u in (.154,.846) for v in (.254,.792)]
            for j in range(1,4):
                ends = []
                for t in (.107,.945):
                    x,y,z = at(j/panels, t)
                    ends.append((x+.051*nx, y+.051*ny, z))
                p.beam("iron" if j%2 else "brown", *ends, .051, .038)
        for k in range(panels):
            left, right = (k+.024)/panels, (k+.976)/panels
            pts = [at(left,.15), at(right,.15), at(right,.895), at(left,.895)]
            color = "charcoal" if i%2 or (i in (0,4) and k == 3) else "grey"
            if k%2:
                pts = pts[2:] + pts[:2]
            p.prism(color, pts, (.045*nx,.045*ny,.045*slope))
            for u, v in bolts:
                fastener(p, at((k+u)/panels, v), (nx,ny,slope))
        p.beam("iron" if i%2 else "brown", at(0,.98), at(1,.98), .084, .08)
        p.beam("rust_smooth" if i%2 else "rustic_steel", at(0,.08), at(1,.08), .064, .045)


def auxiliaries(p):
    # Rear service panel above the motor contactor and oil header.
    p.box("grey", (-.63, .814, .97), (.762, .448, .618), .055)
    p.box("iron", (-.64, .789, 1.294), (.644, .331, .049))
    p.box("grille", (-.64, .784, 1.321), (.580, .281, .01))
    for x in (-.875, -.415):
        p.box("grey", (x, .795, 1.339), (.045, .343, .027))
    p.box("iron", (.719, .758, .929), (.564, .492, .54), .048)
    p.box("grey", (.703, .734, 1.216), (.506, .457, .062))
    p.box("charcoal", (.673, .7, 1.261), (.294, .257, .031))
    axle(p, .661, 1.275, 1.329, .095, "rustic_brass", .708, 8)
    axle(p, .661, 1.329, 1.355, .064, "lime", .708, 8)
    for y in (.683, .878):
        p.cyl("rustic_copper", (-.261, y, 1.105), (.47, y, 1.105), .047, n=8, caps=False)
        for x in (-.208, .389):
            p.cyl("rustic_brass", (x-.035, y, 1.105), (x+.035, y, 1.105), .073, n=6)
    p.box("black", (.084, .785, .79), (.662, .405, .269))
    p.box("grille", (.087, .788, .932), (.612, .29, .022))
    p.pipe("rustic_copper", [(-.84,.64,1.025), (-.84,.426,1.025),
                      (-.84,.331,.93), (-.84,.275,.799), (-.78,.164,.799)], .042, 8)
    # Drive-side cooling air intake and replaceable filter.
    p.box("brown", (-.654, -.68, .839), (.665,.594,.372), .036)
    axle(p, -.643, 1.024, 1.081, .279, "iron", -.671, 12)
    axle(p, -.643, 1.081, 1.097, .225, "black", -.671, 12)
    for i in range(-2, 3):
        length = 2*sqrt(.23**2-(i*.077)**2)
        p.box("rustic_steel", (-.643, -.671+i*.077, 1.109), (length, .037, .037),
              rot=(.45,0,0))
    p.box("iron", (.031, -.692, .796), (.683, .543, .272))
    p.box("grey", (.034, -.697, .949), (.591, .469, .074), .023)
    p.box("black", (-.041, -.658, .995), (.309, .213, .024))
    p.box("grille", (-.041, -.66, 1.011), (.277, .178, .01))
    for x in (.20, -.22):
        for y in (-.88,-.514):
            axle(p, x, .984, 1.016, .03, "rustic_steel", y, 6)
    # South entry and lateral guides. The die slides horizontally above the bed.
    p.box("black", (.803,-.545,.747), (.417,.906,.164))
    p.box("rustic_steel", (.805,-.606,.897), (.264,1.135,.112))
    p.box("iron", (.805,-1.075,.985), (.314,.184,.069))
    p.box("black", (.805,-1.082,1.02), (.194,.125,.005))
    for x in (.675,.939):
        p.box("rustic_yellow", (x,-.641,.966), (.049,.745,.094))
    p.box("charcoal", (.489,-.636,.796), (.195,.654,.267))
    p.box("rustic_hazard", (.464,-.648,.939), (.121,.527,.031))
    # Chamfered front-right gusset with three service rungs.
    for i in range(3):
        x = 1.246-i*.048
        p.box("rustic_steel", (x, -x, .348+i*.208), (.278,.078,.043), rot=(0,0,pi/4))


def build():
    m = Model("assembling-machine-1", seconds=DURATION)
    shell(m.body)
    auxiliaries(m.body)
    drive(m)
    tool(m)
    return m


def radial_gap(a, b, delta, angle):
    """Signed clearance of one polygon's teeth to the other's sampled flanks."""
    margin = 1.
    ca, sa = cos(angle), sin(angle)
    for x, y in a:
        u, v = delta+x*ca-y*sa, y*ca+x*sa
        if hypot(u, v) > b[0]:
            continue
        theta = atan2(v, u)
        span, offset, points = b[1:]
        local = (theta - offset + span/2) % span - span/2
        for (r, t), (s, w) in zip(points, points[1:]):
            if t <= local <= w:
                reach = r*s*sin(w-t) / (s*sin(w-local) + r*sin(local-t))
                margin = min(margin, hypot(u,v)-reach)
                break
    return margin


def envelope(n, offset):
    span = tau/n
    pts = tooth(n)
    ext = [(pts[-1][0], pts[-1][1]-span), *pts, (pts[0][0], pts[0][1]+span)]
    return (MODULE*(n/2+1)+.01, span, offset, ext)


def validate():
    pinion = profile(PINION, pi/PINION)
    wheel = profile(WHEEL, 0.)
    error, clearance = 0., 1.
    for i in range(721):
        t = i / 720
        a = tau*t
        b = -a*WHEEL/PINION
        (dx, dy, _), phi, slide = linkage(t)
        error = max(error, dist((X+CRANK+dx + ROD*cos(phi), dy+ROD*sin(phi)),
                                (MAX_X+slide, 0)))
        assert MAX_X+slide-.077 > X+R+MODULE
        assert 0.009 < DIE_X-(MAX_X+slide+.17) < .291
        # Express both sets of tooth vertices in the opposing gear's frame.
        clearance = min(clearance,
                        radial_gap(pinion, envelope(WHEEL, a), -CENTRES, b),
                        radial_gap(wheel, envelope(PINION, b+pi/PINION), CENTRES, a))
    assert error < 1e-9
    assert clearance > 0, clearance
    # Linear translation interpolation takes a chord between GLB samples.
    # The crank pin's arc departs from it by at most r * step² / 8.
    # The rod end has an even smaller bound because |d(phi)/d(theta)|
    # never exceeds CRANK / ROD. Account for the decagonal bore's flats.
    chord_error = CRANK * (tau / round(DURATION*60))**2 / 8
    bore_gap = .033*cos(pi/10) - .031
    assert chord_error < bore_gap
    return {"pin_chord_error_bound": chord_error, "bore_gap": bore_gap,
            "link_error": error, "min_tooth_radial_gap": clearance,
            "stroke": 2*CRANK, "pinion_turns": -WHEEL/PINION, "crank_turns": 1}
