"""Fulgora electromagnetic plant. Z up, north along +Y, one unit per tile.

The fixed coolant manifold encloses a geared turntable. All of the magnet's
wiring travels with its yoke. The inner electrode carrier turns independently.
"""
from math import cos, hypot, pi, sin, tau

from fittings import coupling, section
from forge import Model, O, Z
from mechanisms import check_gear_mesh, dome, gear_wheel

DURATION = 3.0
TURNS_ROTOR = 1
TURNS_PIN = -2
MOD = 0.026
N_PIN, N_WHL = 12, 24
CENTRES = 0.5 * MOD * (N_PIN + N_WHL)
PIT_C = (0.0, -0.24)
PIN_POS = (PIT_C[0], PIT_C[1] - CENTRES, 0.34)
WHL_POS = (PIT_C[0], PIT_C[1], 0.34)
PORTS = (((-2, -.5), (-1, 0)), ((2, .5), (1, 0)),
         ((.5, -2), (0, -1)), ((-.5, 2), (0, 1)))


def _casting(part, mat, sections):
    """Loft octagonal armour plates through (x, y, z, width, depth) sections."""
    previous = None
    for x, y, z, width, depth in sections:
        u, v = width / 2, depth / 2
        k = .36 * min(u, v)
        rim = [(x + i, y + j, z) for i, j in (
            (u, k-v), (u, v-k), (u-k, v), (k-u, v),
            (-u, v-k), (-u, k-v), (k-u, -v), (u-k, -v))]
        if previous is None:
            part.face(mat, rim[::-1])
        else:
            for i in range(8):
                part.face(mat, [previous[i-1], previous[i], rim[i], rim[i-1]])
        previous = rim
    part.face(mat, previous)


def _stack(part, x, y, z, radius, profile, segs=10):
    """A turned part with shared edges between its tapered courses."""
    for height, r, mat in profile:
        part.cyl(mat, (x, y, z), (x, y, height), radius, segs, r2=r, caps=False)
        z, radius = height, r
    part.face(mat, [(x + radius*cos(tau*i/segs), y + radius*sin(tau*i/segs), z)
                    for i in range(segs)])


def _static_base(b, profile):
    # Two independent races. Only the outer shoes touch the high sliding rail.
    x, y = PIT_C
    b.cyl("black", (0, 0, 0), (0, 0, .16), 1.85, 32, r2=1.79)
    b.cyl("iron", (x, y, .15), (x, y, .25), 1.34, 28)
    b.cyl("black", (x, y, .24), (x, y, .277), 1.02, 28)
    b.ring("rustic_steel", (x, y, .245), (x, y, .37), 1.27, .97, 32)
    b.ring("black", (x, y, .368), (x, y, .385), 1.21, 1.03, 32)
    for i in range(32):
        a = tau * i / 32
        b.box("iron", (1.254*cos(a), y+1.254*sin(a), .329), (.08, .11, .125), rot=(0, 0, a))
    # Quarter runs of lagged coolant hose, each seated in a radial valve body.
    for (px, py), normal in PORTS:
        nx, ny = normal
        height, outer, bore, _, _ = section(profile, horizontal=bool(nx))
        coupling(b, (px, py), normal, profile, horizontal=bool(nx), flush=True)
        inner = (px-.379*nx, py-.379*ny, height)
        end = (px-.23*nx, py-.23*ny, height)
        b.cyl("rustic_steel", inner, end, outer*.72, 12, r2=bore*.8)
        b.cyl("iron", (px-.437*nx, py-.437*ny, height), inner, outer*.75, 12)
        b.box("black", (px-.37*nx, py-.37*ny, .216), (.39, .39, .35), bevel=.035)
        pts = []
        for i in range(13):
            a = .38 + i * .114
            u, v = 1.71*cos(a), 1.71*sin(a)
            pts.append((nx*u-ny*v, ny*u+nx*v, .26))
        b.pipe("rust_smooth", pts, .138, 7)
        for i, (a, c) in enumerate(zip(pts, pts[1:])):
            # Short tapered raised ribs. Only their outside is visible.
            j = 2 if i in (2, 9) else 1
            start = tuple((p+q)*.5 - (q-p)*.11*j for p, q in zip(a, c))
            stop = tuple((p+q)*.5 + (q-p)*.11*j for p, q in zip(a, c))
            b.cyl("iron" if j == 2 else "rustic_copper", start, stop, .156, 7)

    # The ends of the corrugated runs terminate in cast, bolted ferrules.
    for angle in (3.91, 4.32, 5.56, 5.99):
        u, v = cos(angle), sin(angle)
        b.box("iron", (1.71*u, 1.71*v, .285), (.395, .132, .33),
              bevel=.022, rot=(0, 0, angle))
        for r in (1.592, 1.838):
            b.cyl("rustic_steel", (u*r, v*r, .445), (u*r, v*r, .469), .037, 5)
    # Capacitors, cable duct, cooling fins and the north pressure bottle stay
    # outside the swept radius of the two moving feet.
    for x, y, top in ((-1.58, .14, .67), (-1.54, .64, .55), (-1.36, -1.13, .51)):
        _stack(b, x, y, .145, .222, [
            (.365, .238, "iron"), (top, .218, "rustic_brass"), (top+.042, .19, "rustic_steel"),
            (top+.052, .105, "black"), (top+.087, .085, "rustic_copper")])
    b.box("black", (-1.03, 1.24, .39), (.75, .45, .46), bevel=.047, rot=(0, 0, .52))
    for i in range(-3, 4):
        b.box("rustic_steel", (-1.03+.078*i, 1.24+.044*i, .644),
              (.043, .40, .125), rot=(0, 0, .52))
    for i in range(3):
        b.pipe("fulgora_blue", [(-1.48-i*.06, .57, .52), (-1.39-i*.06, .92, .58),
                                (-1.24-i*.05, 1.13, .55)], .033, 5)
    b.box("iron", (.45, 1.44, .29), (.92, .52, .29), bevel=.06)
    b.cyl("fulgora_cream", (-.09, 1.48, .55), (.9, 1.48, .55), .245, 12)
    for x in (.03, .44, .80):
        b.cyl("iron", (x-.049, 1.48, .55), (x+.049, 1.48, .55), .264, 10)
    b.pipe("rustic_copper", [(.83, 1.48, .55), (1.13, 1.42, .53), (1.41, 1.12, .35),
                             (1.58, .66, .47)], .119, 7)
    b.cyl("rustic_green", (1.61, -.77, .43), (1.61, .125, .43), .237, 12)
    for v in (-.72, -.125):
        b.cyl("iron", (1.61, v-.055, .43), (1.61, v+.055, .43), .25, 10)
    b.pipe("rustic_brass", [(1.61, -.69, .43), (1.50, -.93, .4),
                            (1.23, -1.17, .29)], .084, 7)
    # Strapped bottle with a brass regulator and red return line.
    b.cyl("rustic_steel", (1.61, -.406, .43), (1.61, -.34, .43), .262, 10)
    b.cyl("rustic_brass", (1.61, -.375, .607), (1.61, -.375, .756), .097, 8)
    b.pipe("rustic_red", [(1.61, -.375, .742), (1.61, -.375, .803),
                          (1.76, -.176, .692), (1.72, .202, .583)], .035, 6)


def _drive(m):
    pin = m.part("DrivePinion", pivot=PIN_POS, axis=Z,
                 motion=lambda t: (O, pi/N_PIN + TURNS_PIN*tau*t))
    rotor = m.part("RotorTurret", pivot=WHL_POS, axis=Z,
                   motion=lambda t: (O, TURNS_ROTOR*tau*t))
    for part, centre, teeth, bore, spokes in ((pin, PIN_POS, N_PIN, .06, 0),
                                              (rotor, WHL_POS, N_WHL, .18, 6)):
        gear_wheel(part, centre, Z, teeth, MOD, .07, bore, spokes=spokes,
                   rim_mat="rustic_steel", face_mat="black", hub_mat="iron")
        x, y, _ = centre
        part.cyl("steel", (x, y, .277), (x, y, .402), bore*.61, 8)
    x, y = PIT_C
    rotor.cyl("black", (x, y, .394), (x, y, .477), .376, 12)
    rotor.cyl("iron", (x, y, .47), (x, y, .514), .311, 8)
    for i in range(8):
        a = i*tau/8
        rotor.cyl("steel", (x+.25*cos(a), y+.25*sin(a), .51),
                  (x+.25*cos(a), y+.25*sin(a), .538), .034, 5)
    for s in (-1, 1):
        rotor.beam("iron", (x, y, .47), (s*.96, y, .47), .30, .094)
        rotor.box("black", (s*1.09, y, .425), (.20, .45, .08))
        _casting(rotor, "fulgora_blue", [
            (.923*s, y, .43, .52, .73), (.928*s, y, .498, .575, .77),
            (.92*s, y, .735, .533, .698), (.89*s, y, .822, .425, .565)])
        for off in (-.14, 0, .14):
            rotor.box("black", (1.201*s, y+off, .583), (.023, .074, .124))
        rotor.box("rustic_blue", (s*.929, y-.373, .578), (.295, .071, .153), bevel=.016)
        for xoff in (-.097, .097):
            xx = s*(.929+xoff)
            rotor.cyl("steel", (xx, y-.408, .579), (xx, y-.423, .579), .026, 5)
    return rotor


def _flux(m, rotor):
    # Orange wire cage around a recessed emitter. The three pickups ride an
    # independent sleeve on the spindle, leaving the winding visible between them.
    x, y = PIT_C
    _stack(rotor, x, y, .49, .16, [
        (.58, .16, "rustic_steel"), (.61, .061, "iron"), (.857, .061, "steel"),
        (.91, .132, "iron")])
    rotor.cyl("molten", (x, y, .891), (x, y, 1.157), .112, 9)
    for u, v, w in ((.064, .026, .061), (-.047, .036, .061), (.013, -.056, .054)):
        rotor.ring("copper", (x-u*.215, y-v*.215, 1.02-w*.215),
                   (x+u*.215, y+v*.215, 1.02+w*.215), .235, .205, 14)
        # Anchor each copper loop on its horizontal diameter.
        d = .222/hypot(u, v)
        rotor.cyl("rustic_copper", (x-v*d, y+u*d, 1.02), (x+v*d, y-u*d, 1.02), .013, 5)
    rotor.cyl("rustic_copper", (x, y, 1.135), (x, y, 1.205), .113, 8, r2=.047)
    rotor.cyl("steel", (x, y, 1.202), (x, y, 1.286), .035, 6, r2=.014)
    pods = m.part("FluxPods", pivot=(x, y, 1.02), axis=Z,
                  motion=lambda t: (O, -TURNS_ROTOR * tau * t))
    pods.ring("iron", (x, y, .612), (x, y, .704), .143, .068, 10)
    for i in range(3):
        a = tau*i/3+.4
        u, v = cos(a), sin(a)
        px, py = x+.426*u, y+.426*v
        pods.beam("rustic_steel", (x+.10*u, y+.10*v, .66), (px, py, .71), .082, .068)
        pods.cyl("iron", (px, py, .68), (px, py, 1.052), .055, 7)
        pods.cyl("rustic_steel", (px+.066*u, py+.066*v, 1.02), (px-.08*u, py-.08*v, 1.02), .116, 9, r2=.093)
        pods.cyl("arc", (px-.078*u, py-.078*v, 1.02), (px-.098*u, py-.098*v, 1.02), .057, 7)


def _coils(p):
    # The high-current side has a heavy jacket and a return bend. The opposite
    # pole carries an exposed winding, a thin feedthrough and a ceramic guard.
    y = PIT_C[1]
    for s in (-1, 1):
        x = s*.906
        _stack(p, x, y, .767, .23, [
            (.875, .261, "iron"), (.914, .197, "steel"), (1.09, .19, "rustic_brass"),
            (1.127, .212, "iron"), (1.37, .195, "rustic_copper"), (1.41, .246, "iron"),
            (1.586, .24, "rustic_steel"), (1.645, .214, "fulgora_blue")], 12)
        p.cyl("rustic_steel", (x, y+.146, 1.03), (x, y+.374, 1.03), .13, 9)
        _casting(p, "rustic_blue", [
            (x, y+.27, .684, .40, .211), (x, y+.357, 1.346, .31, .238),
            (x, y+.196, 1.722, .277, .236)])
        for i in range(3):
            p.box("iron", (x, y+.466, 1.29-i*.09), (.236, .059, .045))
        p.pipe("rustic_copper", [(x, y+.35, .896), (x*.79, y+.431, .96),
                                 (x*.71, y+.414, 1.27), (x*.81, y+.24, 1.516)], .051, 6)
    # Armoured overhead supply and insulated return to the opposite terminal.
    for off, mat in ((0, "black"), (.076, "rustic_copper")):
        p.pipe(mat, [(-.736-off, y+.242, 1.419), (-.723-off, y+.332, 1.631),
                     (-.524-off, y+.494, 1.882), (-.311-off, y+.493, 1.981)], .042, 6)
    for i in range(5):
        z = 1.132+i*.052
        p.cyl("copper", (-.906, y, z), (-.906, y, z+.031), .218, 12)
    _stack(p, -.982, y-.337, .693, .143, [
        (.913, .138, "rustic_brass"), (.968, .102, "iron"), (1.092, .105, "steel"),
        (1.281, .084, "rustic_copper"), (1.414, .103, "fulgora_cream"),
        (1.47, .119, "iron"), (1.583, .104, "fulgora_blue"), (1.643, .067, "steel")])
    for i in range(4):
        z = 1.111+i*.043
        p.cyl("copper", (-.982, y-.337, z), (-.982, y-.337, z+.024), .111, 9)
    p.pipe("rustic_brass", [(-.982, y-.337, 1.55), (-1.127, y-.276, 1.612),
                            (-1.19, y-.113, 1.855), (-1.03, y+.033, 2.112)], .049, 6)
    p.box("fulgora_cream", (-1.164, y, 1.61), (.095, .374, .479), bevel=.032, rot=(0, .16, 0))
    for i in range(3):
        p.box("black", (-1.217+i*.013, y, 1.557+i*.075), (.016, .226, .032), rot=(0, .16, 0))

    p.pipe("rustic_brass", [(.727, y-.062, 1.341), (.68, y-.224, 1.309),
                           (.777, y-.331, 1.241), (1.05, y-.331, 1.241),
                           (1.163, y-.244, 1.307), (1.143, y-.046, 1.399)], .094, 9)
    p.box("fulgora_blue", (.913, y-.24, 1.577), (.438, .258, .451), bevel=.048)
    p.box("fulgora_cream", (.876, y-.354, 1.59), (.292, .102, .288), bevel=.027)
    p.box("black", (.889, y-.406, 1.57), (.191, .019, .169))
    for i, mat in enumerate(("rustic_green", "rustic_red")):
        dx = i*.077
        p.pipe(mat, [(.847+dx, y-.41, 1.528), (.834+dx, y-.442, 1.618),
                     (.794+dx, y-.384, 1.751), (.811+dx, y-.269, 1.825)], .018, 5)
    p.cyl("iron", (1.036, y-.156, 1.512), (1.196, y-.156, 1.512), .152, 10)
    p.cyl("steel", (1.194, y-.156, 1.512), (1.213, y-.156, 1.512), .092, 8)


def _bridge(p, s):
    # A continuous box-section arm, with a separate spine, top armour and
    # recessed rails. The pole shoes face one another across the central slot.
    _casting(p, "fulgora_blue", [
        (.915*s, -.249, 1.531, .492, .559), (.92*s, -.232, 1.736, .587, .64),
        (.852*s, -.161, 1.988, .569, .661), (.724*s, -.032, 2.14, .487, .665),
        (.556*s, .028, 2.233, .474, .608), (.464*s, .052, 2.26, .407, .56)])
    p.beam("rustic_blue", (1.026*s, -.155, 1.764), (.547*s, .146, 2.222), .179, .188)
    p.pipe("black", [(.906*s, .154, 1.284), (.953*s, .246, 1.64),
                     (.843*s, .317, 1.955), (.572*s, .366, 2.135), (.356*s, .354, 2.135)], .073, 7)
    p.pipe("rustic_red" if s > 0 else "rustic_green", [
        (1.157*s, -.044, 1.646), (1.091*s, .148, 1.99),
        (.821*s, .276, 2.207), (.446*s, .268, 2.297)], .024, 5)
    p.box("rustic_blue", (.871*s, -.236, 1.997), (.33, .394, .144),
          bevel=.033, rot=(.15, .694*s, -.23*s))
    p.box("rustic_steel", (.889*s, -.235, 2.05), (.231, .294, .069),
          bevel=.015, rot=(.15, .694*s, -.23*s))
    p.beam("rustic_blue", (.941*s, -.563, 1.719), (.812*s, -.486, 2.014), .248, .068)
    for x, y, z in ((.985, -.526, 1.812), (.744, -.35, 2.124)):
        p.cyl("steel", (x*s, y+.06, z), (x*s, y-.032, z), .032, 6)
    # Inset access spine on each chamfer, with a brass end retainer.
    for u, v, z, pitch in ((.798, -.09, 2.175, .5), (.989, -.137, 2.04, .875)):
        p.box("rustic_blue", (s*u, v, z), (.252, .184, .074),
              bevel=.02, rot=(.0, s*pitch, -.065*s))
    p.box("iron", (s*.772, -.075, 2.216), (.181, .106, .041), rot=(0, .49*s, 0))
    p.box("rustic_brass", (s*.677, -.074, 2.266), (.042, .137, .048), rot=(0, .49*s, 0))
    # Backplate and a pair of shielded steel ties to the slotted ceramic jaws.
    _casting(p, "iron", [(.421*s, .104, 1.748, .418, .437),
                         (.37*s, .091, 1.852, .525, .552),
                         (.37*s, .091, 2.403, .534, .605)])
    for off in (-.141, .314):
        p.beam("rustic_steel", (.737*s, off-.084, 1.89), (.384*s, off, 1.825), .087, .103)
        p.cyl("rustic_copper", (.444*s, off, 1.773), (.444*s, off, 2.488), .037, 7)
    for i in range(4):
        z = 1.827+i*.159
        p.box("fulgora_cream", (.233*s, .075, z), (.376, .554, .116), bevel=.018)
        p.box("rustic_steel", (.086*s, .075, z), (.105, .411, .13))
        p.cyl("iron", (.206*s, -.196, z), (.206*s, -.219, z), .032, 6)
    p.box("fulgora_cream", (.377*s, .076, 2.448), (.571, .661, .181), bevel=.043)
    p.box("black", (.374*s, -.114, 2.532), (.332, .186, .033))
    for i in range(5):
        p.box("iron", ((.25+.061*i)*s, -.113, 2.553), (.021, .167, .027))
    p.box("rustic_steel", (.349*s, .174, 2.559), (.367, .354, .104), bevel=.018)
    for off in (-.09, .09):
        p.cyl("iron", ((.356+off)*s, .418, 1.952), ((.356+off)*s, .418, 2.412), .057, 7)
    p.box("fulgora_cream", (.363*s, .405, 2.012), (.331, .138, .097))
    p.box("fulgora_cream", (.363*s, .405, 2.332), (.331, .138, .097))


def _yoke(p):
    _coils(p)
    for side in (-1, 1):
        _bridge(p, side)

    # Lightning comb on the left, spun metal terminal in a split band on the right.
    p.box("iron", (-.349, .174, 2.637), (.269, .275, .106), bevel=.019)
    for x, y, top in ((-.399, .219, 3.12), (-.297, .181, 2.977), (-.431, .111, 2.867)):
        _stack(p, x, y, 2.676, .051, [
            (2.744, .049, "rustic_steel"), (2.758, .023, "rustic_brass"),
            (top, .011, "rustic_copper")], 6)
    p.cyl("iron", (.349, .174, 2.576), (.349, .174, 2.717), .128, 10)
    for inv in (False, True):
        dome(p, "steel", (.349, .174, 2.77), .192, .175, 12, 3, invert=inv)
    p.ring("rustic_copper", (.349, .174, 2.742), (.349, .174, 2.792), .201, .184, 12)
    arc = [(.349+.193*cos(i*pi/9), .174, 2.77+.18*sin(i*pi/9)) for i in range(10)]
    p.pipe("iron", arc, .018, 5)


def build(profile="zenith"):
    m = Model("electromagnetic-plant", seconds=DURATION, bake_ao=True)
    _static_base(m.body, profile)
    rotor = _drive(m)
    _flux(m, rotor)
    _yoke(rotor)
    _check_clearances(m)
    return m


def _check_clearances(m):
    """Check the radial envelopes at the sliding rail and the pickup heads."""
    parts = {part.name: part for part in m.parts}

    def radii(part_name, lo, hi):
        part = parts[part_name]
        dx, dy, dz = part.pivot
        return [hypot(x+dx-PIT_C[0], -z+dy-PIT_C[1])
                for vertices, _ in part.groups.values() for (x, h, z), _, _ in vertices
                if lo <= h + dz <= hi]

    # The shoe sits at .385 on the track. Compare its outer corners to the
    # nearest static fitting and the moving pickups to the inside of each leg.
    track_gap = min(radii("body", .395, .96)) - max(radii("RotorTurret", .385, .96))
    pod_radius = max(radii("FluxPods", .60, 1.14))
    arch_radius = min(r for r in radii("RotorTurret", .60, 1.14) if r > .3)
    assert track_gap > .018, f"insufficient turntable clearance {track_gap}"
    assert arch_radius > pod_radius + .03, "pickup heads overlap the yoke"
    return {"flux_pod_clearance": arch_radius - pod_radius, "track_clearance": track_gap}


def validate():
    mesh = check_gear_mesh(N_PIN, N_WHL, MOD, CENTRES, TURNS_PIN, TURNS_ROTOR,
                           phase1=pi/N_PIN, phase2=0.0, samples=120)
    return {"gear_ratio": -N_PIN/N_WHL, "min_tooth_gap": mesh["min_tooth_gap"]}
