"""A tracked, twin-rail bucket drill with a geared cutter and traveling carriage."""
from math import cos, pi, sin, tau

from fittings import coupling
from forge import Model, X, Z
from mechanisms import check_gear_mesh, gear_wheel


# North-facing, in Forge tiles. The bore visits y=+0.30 and -0.90.
CENTER = -.30
TRAVEL = .60
GEAR_Z = 3.15


# Two bores, 180 working frames and 50 travel frames apiece at 0.5.
PERIOD = 2*230/30
LIFT = .39


def _ease(u):
    u = min(1., max(0.,u))
    return u*u*(3-2*u)


def _cycle(t):
    # Frame zero is mid-traverse, as in the centred still. Complete the
    # withdrawal before rolling the trucks. Ease the spindle up to cutting
    # speed over the first 24 frames and back to rest over the last 24.
    f = t*460+205
    half = int(f//230)
    f %= 230
    side = 1 if half%2 else -1
    y = side*TRAVEL*(1-2*_ease((f-180)/50))
    lift = LIFT*(1-_ease(f/24)+_ease((f-156)/24))
    run = min(f,180)
    if run < 24:
        run = run*run/48
    elif run > 156:
        run = 156-(180-run)**2/48
    else:
        run -= 12
    angle = tau*6*(half+run/156-1)
    return y,lift,angle,f


def _stroke(t):
    return _cycle(t)[:2]


def _bolt(p, x, y, z, size=.046):
    cap = [(x+size*cos(a*pi/3), y+size*sin(a*pi/3), z+.034) for a in range(6)]
    p.cyl("gunmetal", (x,y,z), (x,y,z+.034), size, 6, caps=False)
    p.face("steel", cap)


def _rails(b, profile):
    for side in (-1, 1):
        # Through-pipe sockets stay on the fixed frame. Keep the deck clear in front of the flange.
        for face, normal in (((2.5*side,1.), (side,0)), ((side,-2.5), (0,-1))):
            coupling(b, face, normal, profile, horizontal=bool(normal[0]))
            def neck(depth, z=.50):
                return (face[0]-normal[0]*depth, face[1]-normal[1]*depth, z)
            b.cyl("iron", neck(.16), neck(.52), .28, 12)
            b.box("charcoal", neck(.24,.15), (.34,.34,.30))
        b.pipe("iron", [(side,-2.03,.50),(1.20*side,-1.93,.50),(side*1.60,-1.90,.48)], .14, 8)
        # Open ladder frame with paired rails, replaceable racks and clipped end shoes.
        for x in (1.53,2.27):
            b.box("black", (side*x,-.10,.13), (.19,4.37,.26))
            b.box("rustic_steel", (side*x,-.10,.43), (.15,4.30,.41))
            b.box("gunmetal", (side*x,-.10,.66), (.17,4.30,.06))
            for j in range(16):
                y = -1.99+.25*j
                b.box("iron", (side*x,y,.717), (.139,.093,.057), rot=(0,0,side*.22))
        for j in range(7):
            b.box("iron", (side*1.90,-2.1+j*.65,.23), (.73,.12,.16))
        for y in (-2.09,1.91):
            b.box("rustic_steel", (side*1.90,y,.42), (.87,.43,.68), .068)
            b.box("rustic_red", (side*1.90,y,.82), (.83,.38,.14), .028)
            for x in (1.63,2.17):
                _bolt(b,side*x,y,.887)
        # Clipped outer corner shoes and dark rail liners match the open U frame.
        b.beam("rustic_steel", (side*2.33,-1.95,.42),(side*1.95,-2.392,.42),.295,.83)
        b.beam("black", (side*2.26,-2.08,.18),(side*2.26,1.64,.18),.24,.32)
        b.beam("iron", (side*1.49,-2.357,.32),(side*1.97,-2.357,.32),.169,.601)
        # Diagonal shoulders feed the headstock beam, leaving a clear lane for the bridge.
        b.beam("rustic_red", (side*2.24,1.61,.86),(side*1.47,2.09,1.13),.235,.36)
        b.cyl("iron",(side*1.32,2.07,.34),(side*1.32,2.07,1.09),.19,8)
        b.box("iron", (side*1.31,2.04,.20), (.39,.41,.40),.04)
    b.box("rustic_red", (0,2.09,1.03), (3.12,.39,.4),.054)
    b.box("red", (0,2.09,1.22), (3.09,.37,.09),.024)
    b.pipe("blue", [(-1.86,1.85,.76),(-1.42,1.91,.87),(-.64,1.87,.91),
            (.61,1.87,.87),(1.43,1.88,.94),(1.85,1.97,.74)], .032,5)
    # Open hopper and inclined discharge tray on the north edge.
    b.box("charcoal",(0,1.98,.63),(1.02,.57,.59),.04)
    b.box("black",(0,1.81,.953),(.76,.40,.11))
    for side in (-1,1):
        b.box("rustic_steel",(side*.42,1.74,1.08),(.09,.37,.35))
        b.box("rustic_steel",(side*.408,2.23,.51),(.106,.45,.39),rot=(-.24,0,0))
    b.box("rustic_steel",(0,1.597,1.08),(.92,.092,.35))
    b.box("iron",(0,2.25,.345),(.80,.47,.14),rot=(-.24,0,0))
    b.box("black",(0,2.27,.53),(.73,.06,.29))
    b.box("iron",(-.77,1.96,1.18),(.35,.27,.27),.036)
    b.box("lamp",(-.77,1.815,1.19),(.23,.044,.145))
    b.box("vent",(.78,1.87,1.09),(.39,.12,.21))


def _bridge(p):
    """Two wheel trucks and a braced cradle. Only the saddle translates along the rails."""
    y = CENTER
    for side in (-1,1):
        x = side*1.90
        p.box("iron",(x,y,1.04),(.64,1.44,.34),.055)
        p.box("rustic_red",(x,y,1.21),(.66,1.24,.14),.03)
        for dy in (-.34,.34):
            # Wheel guards leave the rack centreline exposed fore and aft.
            p.cyl("black",(side*1.48,y+dy,.966),(side*2.31,y+dy,.966),.219,12)
            p.cyl("gunmetal",(side*2.30,y+dy,.966),(side*2.37,y+dy,.966),.143,8)
            p.beam("rustic_steel",(side*2.11,y+dy,1.18),(side*1.62,y+dy,1.92),.32,.23)
            p.beam("rustic_steel",(side*1.69,y+dy,1.89),(side*.70,y+dy,1.89),.28,.28)
            p.box("iron",(side*1.61,y+dy,1.90),(.30,.33,.32),.026)
            _bolt(p,side*1.61,y+dy,2.06)
            p.pipe("hose_crimson",[(side*.91,y+dy,2.36),(side*1.14,y+dy,2.13),
                   (side*1.69,y+dy,2.12),(side*2.12,y+dy,1.65),(side*2.16,y+dy,1.22)], .065,7)
            p.box("rustic_olive",(side*1.39,y+dy,2.12),(.32,.17,.14),.026)
        p.box("rustic_steel",(side*1.78,y,1.45),(.31,1.17,.27))
        p.box("rustic_red",(side*1.095,y,2.08),(.24,.63,.72),.054)
        p.cyl("gunmetal",(side*.93,y,2.37),(side*1.245,y,2.37),.20,10)
        p.cyl("steel",(side*1.24,y,2.37),(side*1.29,y,2.37),.112,6)


def _casing(p):
    """Rolled red shell with a recessed top drive, bolted bearing bridge and cable harness."""
    y = CENTER
    # Revolve the profile in one continuous strip so the casting has rounded shoulders.
    contour = [(.34,1.69),(.85,1.69),(.99,1.82),(1.,2.15),(1.063,2.20),
               (1.063,2.49),(.983,2.58),(.914,2.58),(.914,2.65),(1.016,2.70),
               (1.03,2.88),(.955,3.05),(.804,3.20),(.698,3.20),(.698,3.058)]
    paints = ["iron","rustic_steel","rustic_red","iron","red","rustic_red","iron",
              "black","rustic_red","red","red","red","rustic_red","iron"]
    def at(r,a,z):
        return (r*cos(a), y+r*sin(a), z)
    count = 20
    for i in range(count):
        a,b = tau*i/count, tau*(i+1)/count
        for (r,z),(s,h),paint in zip(contour,contour[1:],paints):
            # Dark casting joints follow the same six ribs from skirt to crown.
            if i%4==0 and paint=="red":
                paint="rustic_red"
            p.face(paint,[at(r,a,z),at(r,b,z),at(s,b,h),at(s,a,h)])
    p.cyl("black",(0,y,3.025),(0,y,3.06),.706,24)
    p.ring("gunmetal",(0,y,1.61),(0,y,1.74),.39,.245,14)
    # Three short cover bridges seat the spindle without covering the pinion.
    for i in range(3):
        a=tau*(i+.5)/3
        p.beam("rustic_steel",at(.092,a,3.262),at(.797,a,3.262),.135,.074)
        p.box("rustic_red",at(.773,a,3.236),(.266,.25,.098),.021,rot=(0,0,a))
        _bolt(p,*at(.76,a,3.281),.044)
    p.cyl("gunmetal",(0,y,3.217),(0,y,3.321),.183,12)
    p.cyl("steel",(0,y,3.318),(0,y,3.385),.117,6)
    # One low-front electrical case opposite a taller motor box at the back.
    for side in (-1,1):
        x = side*.458
        yc = y-side*.914
        h = 2.31 if side>0 else 2.75
        p.box("rustic_red",(x,yc,h),(.68,.44,.71),.047)
        p.box("red",(x,yc,h+.36),(.67,.43,.085),.023)
        p.box("vent",(x,yc-side*.22,h),(.414,.064,.42))
        for dx in (-.23,.23):
            _bolt(p,x+dx,yc-side*.132,h+.40,.033)
    for turn in (-.85,1.76,3.92):
        p.pipe("hose_crimson",[at(.746,turn,3.17),at(.924,turn,3.27),
               at(1.051,turn+.064,3.15),at(1.12,turn+.12,2.90),
               at(1.118,turn+.26,2.42),at(.95,turn+.44,2.08)],.066,7)
        p.box("gunmetal",at(1.092,turn+.16,2.76),(.18,.168,.08),rot=(0,0,turn+.16))
    for i in range(6):
        _bolt(p,*at(.757,tau*i/6+.11,3.197),.033)
    p.pipe("blue",[(0,y,3.35),(-.13,y+.51,3.47),(-.38,y+.70,3.44),
                   (-.50,y+.82,3.37),(-.50,y+.91,3.12)],.035,5)
    p.pipe("green",[(.40,y-.98,2.68),(.903,y-.71,2.90),(1.065,y-.31,2.74),
                    (1.065,y-.127,2.378)],.037,5)


def _cutter(p):
    """Opposed cutting buckets on the sliding spline, with replaceable teeth."""
    y = CENTER
    p.cyl("gunmetal",(0,y,.59),(0,y,1.96),.218,12)
    p.cyl("charcoal",(0,y,.08),(0,y,1.205),.19,12,r2=.38)
    p.cyl("iron",(0,y,1.054),(0,y,1.201),.514,12,r2=.47)
    p.cyl("rustic_steel",(0,y,.012),(0,y,.23),.052,8,r2=.211)
    for side in (-1,1):
        # Raked cheeks flare away from the pilot. The cutting lips reach
        # the floor just after the pilot, well inside the pipe throats.
        def pt(r,dy,z):
            return (side*r,y+side*dy,z)
        for dy in (-.208,.208):
            p.beam("rustic_steel",pt(.24,dy,1.144),pt(.80,dy,.37),.147,.159)
            p.beam("iron",pt(.764,dy,.403),pt(1.05,dy,.207),.135,.137)
        p.prism("black",[pt(r,-.279,z) for r,z in
                ((.275,.925),(.481,1.03),(1.119,.369),(.985,.107),(.632,.169))],(0,.558*side,0))
        for j in range(3):
            r,z = .513+.245*j, .859-.317*j
            p.cyl("gunmetal",pt(r,-.328,z),pt(r,.328,z),.182,8)
            for k in range(4):
                a = k*pi/2+.16*j
                p.box("charcoal",pt(r+.15*cos(a),0,z+.15*sin(a)),
                      (.14,.474,.128),rot=(0,-a*side,0))
                p.box("fulgora_blue",pt(r+.177*cos(a),-.206,z+.177*sin(a)),
                      (.073,.166,.109),rot=(0,-a*side,0))
        p.beam("iron",pt(.442,.27,.38),pt(.995,.27,.144),.103,.133)


def _spoil(m, side):
    # The cutter gathers fragments at the floor. The last stroke carries
    # them up its inner ramp into the case. They return inside the hollow
    # spindle, fully occluded, while the bridge travels.
    def motion(t):
        y,lift,a,f = _cycle(t)
        load = _ease((f-133)/19)-_ease((f-165)/15)
        r = side*.819*load
        rise = 1.19*(_ease((f-153)/27)-_ease((f-182)/39))
        lead = side*.299*load
        return (r*cos(a)+lead*sin(a),y+r*sin(a)-lead*cos(a),lift+rise),a
    spoil = m.part("BucketLoad"+("L" if side<0 else "R"),pivot=(0,CENTER,.19),axis=Z,motion=motion)
    for j in range(4):
        spoil.box("rustic_olive" if j%2 else "hose_crimson",
                  ((j-1.5)*.057,CENTER-side*(.062+.07*(j%2)),.178+(j%3)*.054),
                  (.103,.118,.104),rot=(.42*j,.51,.24*j))


def build_big_mining_drill(profile="zenith"):
    m = Model("big-mining-drill", seconds=PERIOD, bake_ao=True)
    _rails(m.body,profile)
    carriage = m.part("DrillCarriage",pivot=(0,CENTER,1.89),
                      motion=lambda t: ((0,_stroke(t)[0],0),0))
    _bridge(carriage)
    _casing(carriage)
    # Both pitch circles have the same line of centres as the tooth-contact test.
    module = .026
    gap = .5*module*(12+24)
    check_gear_mesh(12,24,module,gap,-4,2,phase2=pi/24)
    hub = (0,CENTER,GEAR_Z)
    mount = (gap,CENTER,GEAR_Z)
    pinion = m.part("DrillDrivePinion", pivot=mount, axis=Z,
                    motion=lambda t: ((0,_stroke(t)[0],0),-2*_cycle(t)[2]))
    gear_wheel(pinion,mount,Z,12,module,.08,.05,spokes=0,
               rim_mat="steel",face_mat="gunmetal",hub_mat="iron")
    pinion.cyl("gunmetal",(gap,CENTER,3.049),(gap,CENTER,3.226),.049,8)
    head = m.part("DrillHead", pivot=hub, axis=Z,
                  motion=lambda t: ((0,_stroke(t)[0],0),_cycle(t)[2]))
    gear_wheel(head,hub,Z,24,module,.08,.164,spokes=5,phase=pi/24,
               rim_mat="steel",face_mat="gunmetal",hub_mat="iron")
    head.cyl("gunmetal",(0,CENTER,3.04),(0,CENTER,3.209),.070,10)
    cutter = m.part("DrillCutter", pivot=(0,CENTER,1.32), axis=Z,
                    motion=lambda t: ((0,*_stroke(t)),_cycle(t)[2]))
    _cutter(cutter)
    for side in (-1,1):
        _spoil(m,side)
    for i in range(921):
        y,lift,angle,f = _cycle(i/920)
        if abs(y) < TRAVEL-1e-6:
            assert lift == LIFT
        assert 0 <= lift <= LIFT and 1.201+lift < 1.61
    return m
