"""Round five-tile casting works. Z up, +Y north, tapping floor to the south."""
from math import cos, pi, sin, tau

from fittings import coupling, section
import finish
from forge import GLB, Model, O, Y, Z, add, mul
from mechanisms import check_gear_mesh, corrugated_hose, curved_pipe, dome, gear_wheel


DURATION = 128 / (.16 * 60)  # prototype frames at nominal working speed
MOD = .028
N_PIN, N_WHL = 12, 24
CENTRES = .5 * MOD * (N_PIN + N_WHL)
PIN_POS = (1.96, -1.76, .86)
WHL_POS = (1.96, -1.76 + CENTRES, .86)
LADLE_PIVOT = (1.264, -1.67, 1.785)
MOULD = (.492, -1.715, 1.282)
TIP = .46
RED, GREEN, CREAM = "rustic_firebrick", "rustic_sage", "rustic_ceramic"
RUST, CAST, COPPER = "rust_smooth", "rustic_cast", "rustic_copper"
STEEL, BRIGHT = "rustic_steel", "rustic_chrome"
YELLOW, BLUE = "rustic_yellow", "rustic_blue"


def _tube(p, mat, path, r, joint=False):
    curved_pipe(p, mat, path, r, 8 if r > .08 else 6, bend_r=max(.08, r*1.75),
                bend_steps=2, flanges=joint, flange_mat=CAST)


def _disc(p, mat, x, y, z, radius, n, tilt=0):
    # Flush insets need only the visible top skin.
    p.face(mat, [(x+radius*cos(a), y+radius*sin(a)*cos(tilt), z+radius*sin(a)*sin(tilt))
                 for a in (i*tau/n for i in range(n))])


def _plinth(p, profile):
    # A low hearth, raised circular curb and separate cast gearbox shoe.
    p.cyl("iron", O, (0,0,.153), 2.32, 24)
    p.cyl(RUST, (0,0,.153), (0,0,.586), 2.335, 24, caps=False)
    p.cyl("black", (0,0,.586), (0,0,.612), 2.255, 24)
    p.ring(CAST, (0,0,.573), (0,0,.736), 2.339, 2.211, 24)
    p.cyl(COPPER, (0,0,.696), (0,0,.736), 2.346, 24, caps=False)
    for i in range(8):
        a = i*tau/8
        p.box("iron", (2.348*cos(a), 2.348*sin(a), .389), (.107,.173,.52), rot=(0,0,a))
        p.box(STEEL, (2.286*cos(a), 2.286*sin(a), .749), (.158,.082,.039), rot=(0,0,a))
    p.box(RUST, (1.725,-1.575,.366), (1.235,1.24,.732), bevel=.119)
    p.box("black", (1.83,-1.458,.732), (.947,1.021,.045))
    p.box("iron", (1.841,-2.171,.374), (.58,.102,.377))
    p.box("grille", (1.841,-2.232,.374), (.43,.026,.259))
    # Segmented apron, blanked access covers and the small return below the
    # trunnion. Keep the four pairs of socket planes at the original height.
    for i in range(7):
        a = (i-3)*.274
        x,y = 2.324*sin(a), -2.324*cos(a)
        p.box(CAST, (x,y,.407), (.59,.116,.45), bevel=.028, rot=(0,0,a))
        p.box(STEEL, (x*1.03,y*1.03,.405), (.064,.044,.444), rot=(0,0,a))
    p.pipe(COPPER, [(1.684,-1.911,.667),(1.809,-2.301,.605),
                    (1.641,-2.381,.378),(1.343,-2.337,.391)], .062, 7)
    # The body uses a single picture for all directions. Flush sockets on the
    # two orthogonal axes meet the pipes even when the fluid recipe rotates.
    for s in (-1, 1):
        for offset in (-1, 1):
            for face, normal in (((offset, 2.5*s), (0,s)), ((2.5*s, offset), (s,0))):
                nx, ny = normal
                height, _, inner, count, _ = section(profile, nx != 0)
                x, y = face
                p.cyl("iron", (x-.65*nx,y-.65*ny,height), (x-.249*nx,y-.249*ny,height),
                      inner*.88, count, r2=inner*.70, caps=False)
                coupling(p, face, normal, profile, horizontal=nx != 0, flush=True)


def _stack(p):
    # Tapered, riveted refractory jacket. A deep split between courses leaves
    # a visible orange tap slot on the south side without lighting the shell.
    x, y = -.138, -.37
    p.cyl("iron", (x,y,.596), (x,y,.88), .763, 16, r2=.736, caps=False)
    p.cyl(RED, (x,y,.88), (x,y,1.688), .729, 16, r2=.684, caps=False)
    p.cyl("black", (x,y,1.688), (x,y,1.791), .638, 16, caps=False)
    p.box("molten", (x-.073,y-.637,1.74), (.406,.052,.072))
    p.cyl(RED, (x,y,1.791), (x,y,3.038), .695, 16, r2=.521, caps=False)
    for z, radius in ((.872,.757), (1.674,.696), (1.79,.707), (2.32,.631), (2.94,.56)):
        p.cyl(CAST, (x,y,z-.022), (x,y,z+.022), radius, 16)
    for i in range(5):
        a = tau*i/5
        def at(r, z):
            return x+r*cos(a), y+r*sin(a), z
        p.beam(RUST, at(.73,.9), at(.68,1.68), .042,.037)
        p.beam(RUST, at(.693,1.79), at(.519,3.01), .045,.037)
        for r, z in ((.723,.997), (.698,1.593), (.684,1.872), (.621,2.335), (.555,2.842)):
            p.box(STEEL, at(r,z), (.055,.109,.05), rot=(0,0,a))
    p.pipe(COPPER, [(x+.807*cos(a*tau/14), y+.807*sin(a*tau/14), .937) for a in range(15)], .056, 5)
    for s in (-1,1):
        _tube(p, CAST, [(x+s*.8,y,.937), (x+s*.8,y,1.301), (x+s*.671,y,1.352)], .06)
    p.cyl("iron", (x,y,2.997), (x,y,3.081), .538, 14)
    p.ring(STEEL, (x,y,3.08), (x,y,3.15), .52,.359, 14)
    p.cyl("molten", (x,y,3.08), (x,y,3.101), .36, 14)
    for i in range(6):
        a = tau*i/6
        p.box("iron", (x+.462*cos(a),y+.462*sin(a),3.155), (.175,.04,.067),rot=(0,0,a))
    p.box(CAST,(x-.094,y,3.158),(.39,.731,.103))
    p.box("grille",(x-.094,y,3.204),(.29,.561,.039))


def _feed(p):
    # Open ore skip alongside the flue. Side plates follow the two rollers,
    # with a curved sheet-metal hood on the outboard half.
    p.box("iron", (.76,.332,2.677), (1.19,1.236,.312), bevel=.042)
    for y in (-.138,.771):
        p.cyl(CAST, (.233,y,2.869), (1.397,y,2.869), .248, 9)
        p.cyl(RED, (1.347,y,2.869), (1.425,y,2.869), .221, 9)
        p.cyl(STEEL, (1.41,y,2.869), (1.481,y,2.869), .084, 8)
    p.box("black", (.731,.313,3.044), (1.112,1.002,.104))
    for i in range(7):
        p.box(CAST, (.718,-.11+i*.143,3.111), (1.051,.085,.044))
    for x in (.213,1.276):
        p.box(RED, (x,.315,3.085), (.067,1.145,.361))
    for i in range(4):
        for j in range(3):
            x, y = .361+i*.146+.042*sin(j*4+i), .01+j*.253+.07*cos(i+j)
            p.box(STEEL if i%3 else RUST, (x,y,3.189+.032*cos(j*i)), (.162,.195,.157),
                  rot=(.38*i,.78*j,i-j))
    p.prism(RED, [(.91,y,z) for y,z in ((-.279,3.204),(-.238,3.333),(-.134,3.396),
            (.796,3.396),(.934,3.351),(.999,3.206),(.923,3.206),(.801,3.32),(-.097,3.32),
            (-.208,3.204))], (.528,0,0))
    for x in (.963,1.371):
        p.box(CAST, (x,.332,3.401), (.032,1.005,.026))
        for j in range(4):
            _disc(p, BRIGHT, x, -.065+j*.257, 3.416, .024, 6)
    _tube(p, BLUE, [(1.438,-.123,2.871),(1.483,-.267,2.844),(1.46,-.267,2.49),
                    (.934,-.358,2.419)], .036)
    for y in (-.211, .873):
        p.beam(CAST, (.581,y,1.366), (1.343,y,2.619), .13,.145)
        p.beam(STEEL, (1.494,y,1.596), (1.26,y,2.678), .069,.078)


def _hot_blast(p):
    # Centred exhaust cap under Zenith's plume anchor, with a sloping bypass
    # manifold and insulated twin ascenders projecting over the charging deck.
    x = .029
    for y in (-.882,.593):
        _tube(p, CAST, [(1.29,y,1.896),(1.301,y,2.543), (x,y,2.543),
                        (x,y,3.774)], .165, True)
        p.cyl(CREAM, (x,y,2.88), (x,y,3.562), .181, 7, r2=.155, caps=False)
        for z in (2.848,3.267,3.571):
            p.cyl(CAST, (x,y,z), (x,y,z+.039), .189, 7)
    p.cyl(CREAM, (x,-.878,3.675), (x,.724,3.675), .194, 9)
    for y in (-.822,-.155,.519,.693):
        p.cyl(CAST, (x,y,3.675), (x,y+.061,3.675), .212, 9)
    p.ring("iron", (x,.59,3.776), (x,.59,3.926), .153,.102, 7)
    p.cyl("black", (x,.59,3.858), (x,.59,3.872), .104, 7)
    # The insulated header slopes up across the charge hood, with a small
    # copper return riding its straps.
    a, b = (-.19,.516,3.581), (1.084,1.045,3.905)
    p.cyl(CREAM, a, b, .17, 9)
    p.pipe(COPPER, [(.023,.44,3.764),(.22,.599,3.885),(1.03,.95,4.067),
                    (1.157,1.091,3.923),(1.16,1.079,3.356)], .035, 6)
    _tube(p, COPPER, [b, (1.103,1.049,3.586), (1.104,.853,2.612)], .046)
    for t in (.28,.79,.96):
        collar = add(mul(a,1-t),mul(b,t))
        p.cyl(CAST, collar, add(collar,(.046,.019,.012)), .185, 9)
    for y in (-.867,.545):
        p.beam(STEEL, (-.222,y,2.983),(-.222,y,3.724),.037,.046)
        p.beam(STEEL, (-.222,y,3.724),(.202,y,3.724),.043,.044)
    _tube(p, COPPER, [(-.211,-.856,3.71),(-.211,.46,3.838),(.249,.456,3.838),
                      (.33,.395,3.431)], .03)


def _rear(p):
    # Twin service receivers carry the supply lines down to the two back ports.
    # Keep the gap underneath the charging deck open around the cross-bracing.
    for x in (-.661,.513):
        y = 1.438
        p.cyl("iron", (x,y,.581), (x,y,.784), .418, 9)
        p.cyl(GREEN,(x,y,.784),(x,y,1.569),.382, 9, caps=False)
        dome(p, GREEN,(x,y,1.569),.382,.231, 9,2)
        for z in (.97,1.529):
            p.cyl(CAST,(x,y,z),(x,y,z+.045),.409, 9)
        p.cyl(STEEL, (x,y,1.723), (x,y,1.867), .103,8)
        _tube(p, COPPER, [(x,y,1.832),(x,1.971,1.832),(.946*x/.638,1.965,.531)], .066)
        p.box("iron", (x,1.83,1.235), (.253,.043,.388))
        p.box("grille", (x,1.857,1.235), (.172,.026,.266))
    _tube(p, CAST, [(-1.616,1.492,1.625), (-1.616,1.799,1.625),
                    (-1.105,1.799,1.521), (-.771,1.418,1.414)], .108)
    p.box(STEEL, (-1.656,1.512,1.191), (.764,.051,.597))
    p.box("grille", (-1.656,1.551,1.191), (.664,.052,.489))
    p.box("grille", (-2.242,.853,1.334), (.075,.646,.441))
    p.box("iron", (-1.83,1.021,.478), (.761,.929,.497))
    p.box(GREEN, (.036,.763,1.306), (.659,.565,1.444))
    p.beam(RUST,(-.166,.886,1.907),(.35,.671,2.584),.118,.124)
    _tube(p, COPPER, [(-.314,.772,1.639), (-.748,.801,1.677),
                      (-.796,.831,2.033),(-.518,.07,2.455)], .049)


def _separator(p):
    # Caged green cyclone, a smaller sight-glass vessel and maintenance steps.
    x, y = 1.764, 1.435
    p.cyl("iron", (x,y,0), (x,y,.747), .476, 11)
    p.cyl(GREEN, (x,y,.738), (x,y,2.383), .367, 11, caps=False)
    p.cyl(GREEN, (x,y,2.383), (x,y,2.702), .364, 11,r2=.162, caps=False)
    p.ring(CAST, (x,y,2.673), (x,y,2.811), .189,.136, 9)
    p.cyl("black", (x,y,2.719), (x,y,2.733), .14, 9)
    for z in (.912,1.839,2.377):
        p.cyl(STEEL,(x,y,z-.036),(x,y,z+.036),.43, 11)
    for i in range(6):
        a = i*tau/6
        pt = (x+.399*cos(a), y+.399*sin(a))
        p.beam("iron", (*pt,.796), (*pt,2.426), .051,.059)
        p.beam(CAST, (*pt,2.426), (x+.17*cos(a),y+.17*sin(a),2.721), .055,.061)
    _tube(p, BLUE, [(x,y+.166,2.741), (x,y+.367,2.761), (x,y+.41,1.595)], .035)
    _tube(p, CAST, [(x,y,1.393),(.492,y,1.393),(.492,.458,1.633)], .132)
    p.box(GREEN, (1.531,.178,.822), (1.292,1.301,.883),bevel=.062)
    p.cyl(CREAM, (1.959,.246,1.12), (1.959,.246,2.136), .283, 9, caps=False)
    dome(p, CAST, (1.959,.246,2.136), .281,.139, 9,3)
    p.box("iron", (1.95,-.031,1.7), (.125,.046,.628))
    p.box(GREEN, (1.95,-.062,1.7), (.077,.033,.499))
    corrugated_hose(p, CAST, [(1.959,.246,2.219), (1.883,.316,2.408),
                              (1.629,.316,2.427), (1.412,.446,2.165)], .072, 6, .15, YELLOW)
    for i in range(4):
        x = 1.501+i*.221
        p.beam(STEEL, (x,-.85,.526), (x,.066,1.603-.134*i), .089,.146)
    p.box(RED, (1.416,-.571,1.664), (.559,.97,.189), bevel=.059,rot=(.55,0,0))
    p.box(STEEL,(1.416,-.362,1.932),(.372,.312,.048),rot=(.55,0,0))
    _tube(p, BLUE, [(1.436,-.355,1.933),(1.436,-.736,1.742),(1.436,-.819,1.592)], .032)
    p.cyl(CAST, (1.289,.584,1.186), (1.289,.584,2.354), .152, 7, caps=False)
    p.cyl(CAST, (1.306,-.858,1.489), (1.306,-.858,2.187), .139, 7)
    p.beam(RUST, (1.211,-.362,1.101), (1.211,-.824,1.46), .091,.101)
    _tube(p, BLUE, [(1.233,-.449,2.765),(.957,-.459,2.768),(.875,-.467,2.397),
                    (1.057,-.488,2.117),(1.32,-.564,2.123)], .034)


def _hearth(m):
    p = m.body
    # Vented, red-clad oven with a cream heat shield and exposed casting rails.
    p.box(GREEN, (-1.639,.354,.62), (1.208,1.693,.749),bevel=.083)
    p.box(CAST, (-1.61,.84,1.361), (1.244,1.349,1.329), bevel=.12)
    p.box(RED, (-1.61,.824,1.947), (1.356,1.52,.459), bevel=.12)
    p.box(CREAM, (-2.318,.256,1.782), (.318,.863,.084), rot=(0,-.546,0))
    for x in (-2.215,-1.138):
        p.beam(CAST, (x,.114,.85), (x,.114,1.801), .106,.117)
        p.box(STEEL, (x,.114,1.044), (.152,.147,.089))
    p.box("black", (-1.652,.093,1.445), (.893,.165,.551))
    p.box("molten", (-1.652,.009,1.374), (.789,.029,.276))
    for i in range(5):
        p.box("iron", (-2.001+i*.174,-.016,1.425), (.052,.041,.425))
    p.box(RED, (-1.634,.052,1.978), (1.296,.416,.234), bevel=.041,rot=(.355,0,0))
    for i in range(6):
        x = -1.902+i*.151
        for j in range(2):
            y, z = -.075+.099*j, 2.057+.037*j
            _disc(p, 'black', x, y, z, .031, 6, .355)
    # Injector stack, colour-coded controls and the trunk line to the furnace.
    p.cyl(RED, (-1.682,.745,2.122), (-1.682,.745,2.275), .374, 9,r2=.31)
    p.cyl(CAST, (-1.682,.745,2.275), (-1.682,.745,2.638), .164, 7)
    p.cyl(STEEL, (-1.682,.745,2.605), (-1.682,.745,2.771), .132, 7)
    _tube(p, CAST, [(-1.682,.745,2.69),(-1.691,.745,2.876),
                    (-1.903,.745,2.873),(-2.049,.745,2.188)],.056)
    for i, mat in enumerate((GREEN,RED,YELLOW)):
        _tube(p, mat, [(-1.688,.539,2.234), (-2.156+i*.079,.492,2.187),(-2.158+i*.079,.074,2.157),
                       (-2.144+i*.079,-.041,1.671)], .032)
    p.box(GREEN,(-1.226,1.211,2.261),(.603,.597,.464),bevel=.056)
    p.box("grille",(-1.226,1.211,2.49),(.442,.313,.035))
    corrugated_hose(p, CAST, [(-1.084,1.129,2.319),(-.872,.856,2.248),
                              (-.641,.347,2.053),(-.514,.048,1.943)], .168,6,.187,"iron")
    p.box("black", (-1.514,-.365,.871), (1.058,1.087,.194))
    for x in (-1.965,-1.065):
        p.beam(STEEL,(x,.189,1.039),(x,-1.141,1.039),.079,.096)
    for i in range(5):
        y = -.073-i*.19
        p.cyl("iron", (-1.911,y,.981), (-1.105,y,.981), .074, 8, caps=False)
    plate = m.part("CastPlate", motion=lambda t: ((0, -.52*(.5-.5*cos(2*tau*t)), 0),0))
    plate.box(CAST, (-1.514,-.265,1.109), (.741,.571,.087), bevel=.022)
    plate.box(STEEL, (-1.514,-.265,1.165), (.577,.364,.074))


def _vent(p):
    x,y = -1.937,-1.82
    p.box(GREEN, (-1.676,-1.147,.712), (.936,.776,.883), bevel=.139)
    p.box("grille",(-1.667,-1.144,1.154),(.465,.303,.039))
    _tube(p, RED, [(-1.761,-1.121,1.164),(-2.213,-1.121,1.165),
                   (-2.314,-.441,1.107),(-2.143,-.132,1.043)], .034)
    p.cyl(RUST,(x,y,0),(x,y,.199),.451, 11)
    p.cyl(CREAM,(x,y,.199),(x,y,.853),.452, 11,r2=.422, caps=False)
    p.cyl(CAST,(x,y,.824),(x,y,.897),.447, 11)
    dome(p,CREAM,(x,y,.897),.417,.108, 11,2)
    p.cyl(COPPER,(x,y,.975),(x,y,1.071),.183, 9)
    for i in range(6):
        a = i*tau/6
        pt = (x+.115*cos(a), y+.115*sin(a))
        _disc(p, 'black', *pt, 1.073, .037, 7)
    corrugated_hose(p, CAST, [(x,y-.352,.545),(-1.916,-2.298,.503),(-1.643,-2.339,.518),
                              (-1.397,-2.141,.796),(-1.067,-1.818,1.018)], .115,6,.149,"iron")


def _moulds(m):
    p = m.body
    p.beam(CAST,(-.874,-1.588,.645),(.883,-2.081,.645),.165,.081)
    p.beam(CAST,(-.798,-2.082,.645),(.818,-1.467,.645),.165,.081)
    for x, yaw, full in ((-.819,-.28,False), (.492,.23,True)):
        y = -1.715
        def pos(dx,dy,z):
            return x+dx*cos(yaw)-dy*sin(yaw), y+dx*sin(yaw)+dy*cos(yaw), z
        rot = (0,0,yaw)
        p.box(CAST,(x,y,.804),(.754,.748,.401),bevel=.055,rot=rot)
        p.box(CREAM,(x,y,1.052),(.682,.661,.376),bevel=.071,rot=rot)
        p.box("grille",pos(0,-.328,1.06),(.452,.032,.149),rot=rot)
        p.box(CAST,(x,y,1.215),(.646,.634,.096),bevel=.042,rot=rot)
        p.box(CREAM,(x,y,1.253),(.562,.535,.049),bevel=.018,rot=rot)
        _disc(p, 'iron', x, y, 1.279, .23, 12)
        _disc(p, "black", x, y, 1.282, .16, 12)
        p.ring(STEEL, (x,y,1.278), (x,y,1.31), .207,.164, 12)
        if full:
            pool = m.part("FreshCasting", pivot=MOULD, motion=_fill)
            pool.cyl("molten", (x,y,1.251), (x,y,1.272), .157, 12)
        for sign in (-1,1):
            p.cyl("iron",pos(.322*sign,0,1.009),pos(.409*sign,0,1.009),.179, 7)
            p.cyl(COPPER,pos(.401*sign,0,1.009),pos(.445*sign,0,1.009),.124, 7)


def _ramp(t, start, end):
    f = min(1.,max(0.,(t-start)/(end-start)))
    return f*f*(3-2*f)


def _tilt(t):
    # Rest upright under the feed, swing out, hold the tap, then refill.
    return -.61 + (.61+TIP)*(_ramp(t,.09,.35)-_ramp(t,.612,.84))


def _lip(t):
    a = _tilt(t)
    return add(LADLE_PIVOT, (-.719*cos(a)-.015*sin(a), 0, .015*cos(a)-.719*sin(a)))


def _pour(t):
    # At cut-off the tail drops into the mould before the ladle swings back.
    return add(_lip(t), (0,0,-.259*(_ramp(t,.582,.611)-_ramp(t,.62,.66)))), 0


def _flow(t):
    # Extend from the lip, then thin and break off. At rest this shrinks
    # to a positive scale inside the lip, never through a mirrored pose.
    width = .001 + .999*(_ramp(t,.35,.374)-_ramp(t,.576,.609))
    length = .001 + .999*(_ramp(t,.35,.377)-_ramp(t,.611,.618))
    return width, length, width


def _fill(t):
    return (0,0,.032*(_ramp(t,.377,.435)-_ramp(t,.75,.924))), 0


class _Foundry(Model):
    """One extra glTF scale track for the changing free length of the pour."""
    def save(self, path):
        grid = finish.GRID
        indices = {int(grid*u)+grid*int(grid*v) for part in self.parts
                   for vertices,_ in part.groups.values() for _,_,(u,v) in vertices}
        glb = GLB(tuple(sorted(indices)))
        frames = round(self.seconds*60)
        times = glb.array([(i*self.seconds/frames,) for i in range(frames+1)])
        for part in self.parts:
            glb.part(part,times,frames,part is self.body)
            if part.name == "PourStream":
                keys = [_flow(i/frames) for i in range(frames+1)]
                glb.doc["nodes"][-1]["scale"] = keys[0]
                glb.clip["channels"].append(dict(sampler=len(glb.clip["samplers"]),
                    target=dict(node=len(glb.doc["nodes"])-1,path="scale")))
                glb.clip["samplers"].append(dict(input=times,output=glb.array(keys),interpolation="LINEAR"))
        glb.save(path)


def _ladle(m):
    p = m.body
    x,y,z = LADLE_PIVOT
    for s in (-1,1):
        v = y+s*.444
        p.beam(YELLOW, (x+.188,v,.696), (x,v,z), .124,.14)
        p.beam(CAST, (x+.433,v,.673), (x,v,z-.185), .094,.073)
        p.cyl("iron", (x,v-.071,z), (x,v+.071,z), .132, 7)
        p.cyl(STEEL, (x,v-.088,z), (x,v+.088,z), .081,8)
    _tube(p, BLUE, [(x,-2.183,z), (x+.163,-2.209,1.123), (x+.435,-2.129,.683)], .037)
    # Hollow ribbed casting pot on a north-south trunnion. A tapered lip
    # chases the receiving mould through a 0.46 radian forward stroke.
    q = m.part("PourLadle", pivot=LADLE_PIVOT, axis=Y, motion=lambda t: (O, -_tilt(t)))
    axis = (-sin(.886), 0, cos(.886))
    def at(d):
        return add(LADLE_PIVOT,mul(axis,d))
    q.cyl("iron", at(-.352), at(.205), .346, 14,r2=.394)
    q.ring(CREAM, at(.205), at(.376), .397,.307, 14)
    q.cyl("molten", at(.201), at(.246), .306, 14)
    for d in (-.269,-.15,-.031,.088,.171):
        q.cyl(CAST, at(d), at(d+.045), .391+.076*d, 14)
    q.cyl(STEEL, (x,y-.419,z), (x,y+.419,z), .073,8, caps=False)
    q.box(CREAM, (x-.575,y,z-.027), (.297,.269,.095), bevel=.019,rot=(0,-.061,0))
    for sign in (-1,1):
        q.box(STEEL, (x-.576,y+sign*.115,z+.037), (.295,.036,.077), rot=(0,-.061,0))
    # The channel is empty during refill. The hot surface rises through
    # its floor just before the stream starts, then drains back below it.
    def wet(t):
        h = -.029+.051*(_ramp(t,.31,.352)-_ramp(t,.561,.59))
        return add(LADLE_PIVOT,(-h*sin(_tilt(t)),0,h*cos(_tilt(t)))), -_tilt(t)
    channel = m.part("LadleChannel", axis=Y, motion=wet)
    channel.box("molten",(-.593,0,0),(.268,.139,.023),rot=(0,-.061,0))
    stream = m.part("PourStream", motion=_pour)
    stream.pipe("molten", [O, (-.058,-.021,-.051), (-.096,-.033,-.135),
                           (-.116,-.045,-.258)], .048, 8)


def _drive(m):
    for name, pos, n, bore, spokes, speed, phase in (
            ("FoundryPinion",PIN_POS,N_PIN,.063,3,-2,pi/N_PIN),
            ("FoundryBullGear",WHL_POS,N_WHL,.193,6,1,0)):
        x,y,z = pos
        m.body.cyl("iron", (x,y,.579), (x,y,z-.024), bore*.815,10, caps=False)
        gear = m.part(name, pivot=pos, axis=Z,
                      motion=lambda t, rate=speed, a=phase: (O, a+rate*tau*t))
        gear_wheel(gear,pos,Z,n,MOD,.077,bore,spokes=spokes,
                   rim_mat=STEEL,face_mat=CAST,hub_mat="iron")
        gear.cyl(BRIGHT, (x,y,z-.06), (x,y,z+.103), .044,8)


def build(profile="zenith"):
    m = _Foundry("foundry", seconds=DURATION, bake_ao=True)
    _plinth(m.body, profile)
    _stack(m.body)
    _feed(m.body)
    _hot_blast(m.body)
    _rear(m.body)
    _separator(m.body)
    _hearth(m)
    _vent(m.body)
    _moulds(m)
    _ladle(m)
    _drive(m)
    return m


def validate():
    prev = _pour(0)[0]
    for i in range(round(60*DURATION)+1):
        t = i/(60*DURATION)
        pos = _pour(t)[0]
        width, length, _ = _flow(t)
        assert min(width,length) > 0
        assert sum((a-b)**2 for a,b in zip(pos,prev)) < .023**2
        prev = pos
        if .377 <= t <= .604:
            assert pos[2]-.258*length < MOULD[2]
            assert abs(pos[0]-.116*width-MOULD[0])+.048*width < .164
        if t < .377:
            assert _fill(t)[0][2] == 0
    result = check_gear_mesh(N_PIN,N_WHL,MOD,CENTRES,-2,1,phase1=pi/N_PIN,phase2=0,samples=120)
    return {
        "gear_ratio": -N_PIN / N_WHL,
        "min_tooth_gap": result["min_tooth_gap"],
        "ladle_tilt_rad": TIP + .61,
        "plate_stroke_tiles": .52,
    }
