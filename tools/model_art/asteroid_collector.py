"""Orbital chain winch and overboard catcher, +Y outboard and Z up."""
from math import cos, sin, tau

from forge import Model, O, X, Y, Z, add, basis, mul, unit
from power_grid import _bellows_hose, _cubic_curve


# Arm rest transforms are shared with the client's native collector solver.
COLLECTOR_HEAD_REST = (.02, 1.50, 1.15)
COLLECTOR_LINK_REST = (.02, 1.47, .50)
COLLECTOR_LINK_NAMES = "abcdefghijklmnopqrstuvwx"


def _stud(b, p, axis=Z):
    b.cyl("rustic_cast", add(p, mul(axis, -.009)), add(p, mul(axis, .024)), .027, 5, r2=.023)


def _casting(b, p, axis, steps, n=8):
    """Short coaxial sections, listed from the bearing out to the spindle."""
    for distance, radius, mat in steps:
        end = add(p, mul(axis, distance))
        b.cyl(mat, p, end, radius, n)
        p = end


def _base(b):
    footprint = [(-1.4, -1.13), (-1.18, -1.4), (.96, -1.4), (1.4, -.97),
                 (1.4, 1.09), (1.11, 1.4), (-1.17, 1.4), (-1.4, 1.14)]
    b.prism("iron", [(x, y, 0) for x, y in footprint], (0, 0, .16))
    b.box("black", (0, -.04, .28), (2.28, 2.52, .28), bevel=.09)
    for sx in (-1, 1):
        for y in (-1., .04, 1.):
            x = sx*1.255
            b.box("rustic_steel", (x, y, .128), (.375, .41, .19))
            _stud(b, (x, y, .222))
        b.box("iron", (.912*sx, .18, .59), (.494, 2.21, .85), bevel=.1)
        b.beam("rustic_steel", (.66*sx, -1.265, .29), (.66*sx, -.68, 1.62), .121, .174)
    # Casing over the stowed links, below the chain fairlead.
    b.box("iron", (0, 1.27, .5), (1.23, 1.02, .69), bevel=.074)
    b.box("black", (0, 1.345, 1.12), (.76, .116, .51), bevel=.051)
    for z in (.93, 1.365):
        b.cyl("steel", (-.44, 1.41, z), (.44, 1.41, z), .064, 10)
        for sx in (-1, 1):
            b.cyl("rustic_cast", (.39*sx, 1.41, z), (.49*sx, 1.41, z), .108, 8)


def _chute(b):
    # Hollow scoop on the outboard edge. End plating turns under the deck.
    side = [(.75, .13), (1.42, .13), (1.93, -.36), (2.34, -.42),
            (2.34, -1.77), (1.99, -2.37), (1.29, -2.644), (.75, -2.46)]
    for s in (-1, 1):
        b.prism("iron", [(.772*s, y, z) for y, z in side], (.098*s, 0, 0))
        for (y1, z1), (y2, z2) in zip(side, side[1:]):
            b.beam("rustic_steel", (.826*s, y1, z1), (.826*s, y2, z2), .117, .061, up=X)
        x = .896*s
        b.box("rust_smooth", (x, 1.29, -1.06), (.087, .916, .74), bevel=.034)
        for j in range(4):
            for i in range(3):
                b.face("black", [(.941*s, 1.+.2*j+.065*cos(k*tau/6),
                                  -.86-.197*i+s*.065*sin(k*tau/6)) for k in range(6)])
        b.beam("rustic_steel", (x, 1.29, -.45), (x, 2.19, -.7), .23, .091, up=X)
        b.cyl("rustic_cast", (x, 1.09, -1.83), (x, 1.93, -1.83), .178, 10)
        b.pipe("hose_crimson", [(x, 1.24, -1.78), (x, 1.58, -2.12),
                                (x, 1.83, -2.18), (x, 2.17, -1.79), (x, 2.17, -.63)], .073, 7)
    b.box("black", (0, .82, -1.1), (1.62, .225, 2.41))
    b.prism("iron", [(-.81, y, z) for y, z in
            ((.75, -2.11), (2.33, -1.45), (2.33, -1.76), (1.98, -2.36),
             (1.29, -2.65), (.75, -2.45))], (1.62, 0, 0))
    b.box("rustic_steel", (0, 2.297, -1.26), (1.66, .152, .962), bevel=.069)
    b.box("steel", (0, 2.301, -.788), (1.7, .152, .105), bevel=.032)
    for x in (-.64, -.317, 0, .317, .64):
        _stud(b, (x, 2.373, -.974), Y)
    for sx in (-1, 1):
        b.beam("iron", (.51*sx, 2.377, -1.49), (.58*sx, 2.377, -.958), .141, .06, up=Y)
        b.cyl("rustic_cast", (.78*sx, 1.46, -.07), (.78*sx, 1.84, -.83), .106, 8)
    b.cyl("rustic_cast", (-.78, 1.161, -.6), (.78, 1.161, -.6), .309, 12)
    for i in range(8):
        b.cyl("iron", (-.71+.186*i, 1.161, -.6), (-.616+.186*i, 1.161, -.6), .351, 8)


def _hood(b):
    # A rolled upper shroud, with a low service panel in the middle and a
    # separate flared nose. One UV island per curved panel avoids rust stripes.
    arch = [(-.73, .53), (-.73, 1.32), (-.68, 1.59), (-.556, 1.747), (-.34, 1.818),
            (0, 1.85), (.34, 1.818), (.556, 1.747), (.68, 1.59), (.73, 1.32), (.73, .53)]

    def station(y, width, lift):
        return [(x*width, y, z+lift) for x, z in arch]

    sections = [(-.563, .948, -.083), (-.492, 1.01, 0), (-.43, 1.01, 0),
                (-.391, .981, -.036), (.49, .981, -.036), (.51, 1.035, .028),
                (.586, 1.035, .028), (1.21, .962, -.047), (1.3, .962, -.047),
                (1.39, .893, -.126)]
    panels = ("iron", "rustic_steel", "rustic_cast", "collector_shell",
              "iron", "rustic_steel", "collector_shell", "rustic_cast", "rustic_steel")
    for i, mat in enumerate(panels):
        a, c = (station(*seg) for seg in sections[i:i+2])
        for j in range(10):
            u0, u1 = j/10, (j+1)/10
            b.face(mat, [a[j], a[j+1], c[j+1], c[j]], [(u0, 0), (u1, 0), (u1, 1), (u0, 1)])
    b.face("iron", station(*sections[0])[::-1])
    b.face("black", station(*sections[-1]))
    for index in (1, 5, 7):
        y, width, lift = sections[index]
        for sign in (-1, 1):
            for x, z, slope in ((.174, 1.834, .08), (.445, 1.782, .31), (.616, 1.671, .74)):
                _stud(b, (sign*x*width, y+.027, z+lift), unit((slope*sign, 0, 1-slope)))
    b.box("rustic_steel", (.035, .048, 1.819), (.674, .779, .117), bevel=.043)
    b.box("collector_shell", (.035, .048, 1.878), (.554, .691, .036), bevel=.014)
    for sx in (-1, 1):
        b.box("collector_shell",(.534*sx,-.182,1.728),(.193,.388,.041),
              rot=(0,.43*sx,0))
        for y in (-.207, .293):
            _stud(b, (.035+sx*.304, y, 1.87))
    for i, mat in enumerate(("rustic_red", "green")):
        b.pipe(mat, [(-.12, .29-.07*i, 1.804), (-.384, .29-.07*i, 1.82),
                     (-.613, .178-.07*i, 1.709), (-.745, .204-.07*i, 1.56),
                     (-.845, .14-.07*i, 1.06)], .021, 6)


def _bevel_gear(m, name, axis, phase, turns):
    """Equal bevels share one apex. At 45 degrees the pitch radius equals
    the distance from that apex. Clock side teeth into the vertical gaps."""
    apex = (0,-1.041,.871)
    q = m.part(name,pivot=apex,axis=axis,motion=lambda t:(O,turns*tau*t))
    u,v = basis(axis)
    def at(r):
        return add(apex,mul(axis,r))
    q.cyl("iron",at(.22),at(.375),.201,12,r2=.344)
    q.cyl("rustic_cast",at(.374),at(.524),.131,8)
    for k in range(12):
        a = k*tau/12 + phase
        d = add(mul(u,cos(a)),mul(v,sin(a)))
        # Side clearance at the small end limits the tooth width.
        q.beam("steel",add(at(.225),mul(d,.218)),add(at(.372),mul(d,.36)),
               .047,.055,up=d)


def _drive_bay(m):
    b = m.body
    b.box("black", (0, -.6, .913), (1.18, .083, 1.227), bevel=.032)
    for sx in (-1, 1):
        b.box("rustic_steel", (.578*sx, -.946, .901), (.102, .484, 1.323), bevel=.027)
        b.cyl("rustic_cast", (.52*sx, -1.041, .871), (.802*sx, -1.041, .871), .289, 12)
        _bevel_gear(m,"WinchLeft" if sx<0 else "WinchRight",(sx,0,0),tau/24,1)
        for z in (.401, 1.281):
            b.beam("rustic_steel", (.558*sx, -1.176, z), (.31*sx, -1.251, z), .102, .112)
    b.cyl("iron", (0, -1.041, .283), (0, -1.041, 1.665), .112, 10)
    b.box("rustic_steel", (0, -.92, 1.695), (.417, .345, .156), bevel=.036)
    b.box("steel", (0, -.64, 1.681), (.412, .29, .1))
    _bevel_gear(m,"WinchInput",(0,0,-1),0,-1)
    _bevel_gear(m,"WinchReturn",Z,0,-1)
    for z in (1.34, 1.627):
        b.box("rustic_steel", (0, -.962, z), (1.125, .237, .149), bevel=.03)
        for sx in (-1, 1):
            b.box("iron", (.533*sx, -.813, z), (.113, .605, .187), bevel=.021)
            _stud(b, (.389*sx, -1.081, z), (0, -1, 0))
    b.cyl("iron", (-.685, -.87, 1.435), (.685, -.87, 1.435), .113, 10)
    for x in (-.11,0,.11):
        b.cyl("rustic_cast",(x-.043,-.87,1.435),(x+.043,-.87,1.435),.138,8)
    b.pipe("rustic_steel", [(-.68, -1.16, .404), (-.522, -1.304, .357),
                            (.497, -1.304, .357), (.648, -1.119, .47)], .041, 7)


def _pivots(b):
    for s in (-1, 1):
        axis = (s, 0, 0)
        # A big geared trunnion and a pair of smaller guides on each cheek.
        for y, z, r in ((.782, .767, .392), (-.418, .599, .239), (-.838, .62, .165)):
            _casting(b, (1.035*s, y, z), axis,
                     [(.185, r, "iron"), (.048, .91*r, "rustic_steel"), (.019, .614*r, "black"),
                      (.061, .429*r, "brass"), (.035, .282*r, "steel")], 12 if r > .35 else 8)
        b.beam("rustic_steel", (1.228*s, -.91, .621), (1.228*s, -.402, .61), .26, .062, up=X)
        b.beam("rustic_steel", (1.255*s, .848, .685), (1.255*s, 1.52, -.126), .2, .087, up=X)
        b.beam("iron", (1.243*s, 1.52, -.126), (.825*s, 1.676, -.486), .162, .128)
        # Twin optical horns and slotted guards flank the fairlead.
        b.box("iron", (.947*s, 1.018, 1.042), (.385, .509, .547), bevel=.067)
        _casting(b, (.946*s, .832, 1.321), Y,
                 [(.21, .158, "collector_shell"), (.061, .183, "iron"),
                  (.11, .144, "rustic_steel"), (.046, .115, "brass"), (.048, .088, "black"),
                  (.022, .051, "rustic_chrome")])
        for k in (-1, 1):
            b.beam("collector_shell", ((.981+.126*k)*s, 1.524, .904),
                   ((.981+.126*k)*s, 1.744, .403), .076, .073)
        for k in range(4):
            b.box("collector_shell", (.981*s, 1.521+.075*k, .912-.169*k),
                  (.306, .071, .068), rot=(.41, 0, 0))
        b.beam("iron", (.963*s, 1.254, .897), (.963*s, 1.54, .897), .287, .11)
        b.cyl("rustic_steel", (.87*s, 1.264, .692), (.879*s, 1.46, -.211), .103, 10)


def _services(b):
    # Paired slotted rear covers, flanking the open drive, of different widths.
    for s in (-1, 1):
        x = .99*s
        w = .342 if s < 0 else .56
        b.box("iron", (x, -.783, .99), (w, .99, .49), bevel=.086)
        for side in (-1, 1):
            b.box("rustic_steel", (x+side*(w/2-.03), -.752, 1.267), (.06, .936, .127))
        for k in range(6):
            b.box("rustic_steel", (x, -1.213+.174*k, 1.295), (w, .081, .077))
        b.cyl("rustic_cast", (x, -1.23, 1.082), (x, -1.356, 1.082), w*.36, 10)
        _casting(b, (x, -1.35, 1.082), (0, -1, 0),
                 [(.027, .291*w, "iron"), (.032, .162*w, "steel")], 8)
        b.cyl("iron", (1.052*s, -.479, .914), (1.239*s, -.479, .914), .129, 8)
        for y in (-.33, -.869):
            _stud(b, (x, y, 1.33))
    for i, mat in enumerate(("green", "rustic_red")):
        b.pipe(mat, [(-.691, -.179, 1.409+i*.063), (-.73, .071, 1.367+i*.063),
                     (-.919, .27, 1.036+i*.063), (-1.078, .11, .921+i*.063)], .017, 5)
    b.box("collector_shell", (1.023, -.029, 1.212), (.367, .457, .341), bevel=.045)
    _casting(b, (1.023, -.029, 1.382), Z,
             [(.016, .122, "rustic_cast"), (.036, .078, "brass")], 8)
    a = _cubic_curve((.168, -1.251, .335), (1.25, -1.501, .482),
                     (1.47, -1.347, .384), (1.274, -.324, .862), 30)
    _bellows_hose(b, "iron", a, .117, segs=8, amp=.22)
    b.cyl("rustic_lab_frame", (.062, -1.273, .334), (.408, -1.301, .353), .185, 12)
    b.pipe("rustic_steel", [(-.985, -1.29, 1.083), (-.985, -1.343, .712),
                            (-.885, -1.342, .061), (-.716, -1.13, .061)], .059, 7)
    for sx in (-1, 1):
        path = _cubic_curve((.748*sx, .384, 1.255), (1.274*sx, .729, 1.374),
                            (1.497*sx, -.31, 1.02), (1.184*sx, -.469, .906), 16)
        _bellows_hose(b, "hose_crimson", path, .089, segs=7, amp=.21)
        b.cyl("iron", (.564*sx, .384, 1.255), (.804*sx, .384, 1.255), .156, 10)
        b.pipe("steel", [(.668*sx, -.273, 1.596), (.898*sx, -.293, 1.48),
                         (.894*sx, -.361, 1.364), (.923*sx, -.571, 1.027)], .079, 8)
    b.pipe("black", [(-1.296, .716, .916), (-1.385, .267, .703),
                     (-1.342, -.194, .987), (-1.12, -.413, 1.076)], .08, 8)


def _catcher(m):
    # Independent rigid meshes are driven by the streamed target and chain
    # length. The solver rotates the two fingers about the palm's hinge pins.
    p = COLLECTOR_HEAD_REST
    head = m.part("anim_reach_collector_head", pivot=p)
    head.box("collector_shell", add(p, (0, -.033, 0)), (.419, .293, .237), bevel=.051)
    head.box("iron", add(p, (0, -.063, -.112)), (.321, .239, .078))
    _casting(head, add(p, (0, .078, 0)), Y, [(.094, .101, "iron"), (.061, .087, "brass")], 8)
    head.cyl("steel", add(p, (0, .232, 0)), add(p, (0, .559, 0)), .07, 8, r2=.011)
    for side, sign in (("l", -1), ("r", 1)):
        pivot = add(p, (.17*sign, .05, 0))
        jaw = m.part("anim_reach_collector_claw_"+side, pivot=pivot)
        jaw.cyl("rustic_cast", add(pivot, (0, 0, -.092)), add(pivot, (0, 0, .096)), .074, 8)
        jaw.cyl("steel", add(pivot, (0, 0, .095)), add(pivot, (0, 0, .127)), .043, 6)
        points = [(.112, .066), (.217, .041), (.299, .283), (.258, .391),
                  (.061, .535), (.178, .334), (.191, .283)]
        jaw.prism("collector_shell", [add(p, (sign*x, y, -.058)) for x, y in points], (0, 0, .116))
        jaw.pipe("brass", [add(p, (sign*x, y, 0)) for x, y in
                            ((.115, .099), (.173, .287), (.164, .33), (.061, .51))], .024, 5)
        # Serrated yellow inner pads and paired hinge cheeks follow the
        # actual claw transforms rather than a separate opening animation.
        for k in range(3):
            x,y = .164-.029*k,.322+.051*k
            jaw.box("brass",add(p,(sign*x,y,.015)),(.054,.067,.123),rot=(0,0,.52*sign))
        head.cyl("rustic_steel",add(p,(.167*sign,.051,.088)),
                 add(p,(.167*sign,.051,.109)),.063,7)
    # 0.45-tile pin pitch, with thin overlapping end caps at full reach.
    p = COLLECTOR_LINK_REST
    for ch in COLLECTOR_LINK_NAMES:
        link = m.part("anim_reach_collector_link_"+ch, pivot=p)
        link.box("collector_shell", p, (.312, .347, .198))
        link.box("iron", add(p, (0, -.092, .095)), (.224, .119, .054))
        link.cyl("rustic_steel", add(p, (-.181, .211, 0)), add(p, (.181, .211, 0)), .073, 6)


def build_asteroid_collector():
    """Live 24-link arm. Only the exposed winch runs on the working clock."""
    # Sixteen frames at speed 3 advance one tooth of the 12-tooth drive.
    m = Model("asteroid-collector",seconds=12*16/(3*60),bake_ao=True)
    _base(m.body)
    _chute(m.body)
    _hood(m.body)
    _drive_bay(m)
    _pivots(m.body)
    _services(m.body)
    _catcher(m)
    return m
